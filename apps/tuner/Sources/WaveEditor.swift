import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Sélection dans l'éditeur, en échantillons [a, b).
struct EdSel: Equatable {
    var a: Int
    var b: Int
    var len: Int { b - a }
}

/// Editor (ex-éditeur de wave) : ouvrir un morceau local ou enregistrer ce que joue le Mac, choisir une boucle calée
/// sur les temps, isoler rythmique / basse / voix / mélodie, écouter en boucle et exporter en WAV.
@MainActor
final class EditorModel: ObservableObject {
    static let shared = EditorModel()

    @Published var title = ""
    /// le fichier ouvert (la ligne allumée dans la musique locale)
    @Published var sourceURL: URL?
    @Published private(set) var clip: Clip?
    @Published private(set) var summary = WaveSummary()
    @Published private(set) var stems: Stems?
    @Published private(set) var stemSummaries: [WaveSummary] = []
    /// Début des parties isolées dans le morceau (isolation faite sur une sélection).
    @Published private(set) var stemOffset = 0
    @Published var stemOn: [Bool] = [true, true, true, true]
    @Published var separating: Double?
    /// Étape de l'isolation en cours ("Téléchargement du modèle IA", "Isolation IA"...).
    @Published var sepStage = ""
    /// Parties obtenues par l'IA (Demucs) plutôt que par le traitement du signal.
    @Published private(set) var stemsAI = false
    @Published var bpm: Double?
    @Published var firstBeat: Double = 0
    @Published var snap = true
    @Published var loop = true
    @Published var fade = true
    @Published var selection: EdSel?
    @Published var viewStart = 0
    @Published var viewEnd = 1
    /// Zoom vertical (amplitude) : 1 = 0 dBFS en haut ; plus grand pour voir les passages calmes ou le détail d'un master fort.
    @Published var vzoom: Double = 1
    /// Gauche et droite sur deux lignes (comme Ableton), sinon un seul canal.
    @Published var stereo = UserDefaults.standard.object(forKey: "editorStereo") as? Bool ?? true {
        didSet { UserDefaults.standard.set(stereo, forKey: "editorStereo") }
    }
    @Published var playhead = 0
    @Published private(set) var playing = false
    @Published var message = ""
    @Published var askPrivacy = false
    @Published var exports: [URL] = []
    @Published private(set) var loading = false
    @Published private(set) var recording = false
    @Published var recSeconds = 0.0
    @Published var recLevel: Float = 0

    private var clipID = UUID()
    /// Change à chaque isolation lancée ou arrêtée : un résultat périmé est ignoré.
    private var sepID = UUID()
    /// Passage en cours d'isolation, et touches à remettre une fois fini.
    private var sepRange: Range<Int>?
    private var sepKeep: [Bool] = [true, true, true, true]
    private var sepRunning = false
    private lazy var engine = AVAudioEngine()
    private lazy var node = AVAudioPlayerNode()
    /// Sortie coupée quelques secondes après l'arrêt (avant, elle tournait jusqu'à la fermeture de Tuner).
    private var rest: DispatchWorkItem?
    private var watching: NSObjectProtocol?
    private var connectedRate = 0.0
    private var timer: Timer?
    // lecture en cours : premier segment [playFrom, playEnd) puis boucle [loopA, loopB) répétée
    private var playFrom = 0, playEnd = 0, loopA = 0, loopB = 0, looping = false
    private let recorder = SystemRecorder()
    private var recTimer: Timer?
    private var recTitle = ""

    var sampleRate: Double { clip?.sampleRate ?? 44_100 }
    var count: Int { clip?.count ?? 0 }
    var beatLen: Double? { bpm.map { 60 / $0 * sampleRate } }

    // MARK: Ouvrir

    func open(url: URL, title: String? = nil, at seconds: Double = 0) {
        stop()
        sourceURL = url
        loading = true
        message = ""
        let name = title ?? url.deletingPathExtension().lastPathComponent
        Task.detached(priority: .userInitiated) {
            do {
                let c = try Clip.load(url)
                let s = WaveSummary(l: c.l, r: c.r, detailed: true, sampleRate: c.sampleRate)
                await MainActor.run { EditorModel.shared.setClip(c, summary: s, title: name, at: seconds) }
            } catch {
                await MainActor.run {
                    EditorModel.shared.loading = false
                    EditorModel.shared.message = error.localizedDescription
                }
            }
        }
    }

    func openPanel() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.audio]
        p.allowsMultipleSelection = false
        if p.runModal() == .OK, let u = p.url { open(url: u) }
    }

    /// Le morceau local qui joue dans Tuner, à la position où il en est.
    func openNowPlaying() {
        let pl = Player.shared
        if pl.web != nil {
            message = "Le son des sites ne se lit pas directement : lance le morceau puis appuie sur REC pour l'enregistrer."
            return
        }
        guard let n = pl.now, !n.isLive, n.kind == .audio else {
            message = "Aucun morceau local en lecture."
            return
        }
        open(url: n.url, title: n.title, at: pl.time)
    }

    private func setClip(_ c: Clip, summary s: WaveSummary, title name: String, at seconds: Double) {
        clipID = UUID()
        AISeparator.cancel()
        followWork?.cancel()
        sepRange = nil
        sepRunning = false
        separating = nil
        sepStage = ""
        clip = c
        summary = s
        stems = nil
        stemSummaries = []
        stemOn = [true, true, true, true]
        selection = nil
        viewStart = 0
        viewEnd = max(1, c.count)
        vzoom = 1
        playhead = max(0, min(c.count - 1, Int(seconds * c.sampleRate)))
        title = name
        loading = false
        bpm = nil
        firstBeat = 0
        // la grille de Rekordbox ou de l'analyse de Tuner, si le morceau en a une
        if let u = sourceURL, let g = BeatGrid.forPath(u.path) {
            bpm = g.bpm
            firstBeat = g.first.truncatingRemainder(dividingBy: 4 * g.beat)
            return
        }
        let id = clipID
        Task.detached(priority: .utility) {
            let r = BeatDetector.detect(c)
            await MainActor.run {
                let m = EditorModel.shared
                guard m.clipID == id, let r else { return }
                m.bpm = r.bpm
                m.firstBeat = r.firstBeat
            }
        }
    }

    // MARK: Grille et sélection

    func snapped(_ f: Int) -> Int {
        guard snap, let bl = beatLen, bl > 1 else { return max(0, min(count, f)) }
        let o = firstBeat * sampleRate
        let k = ((Double(f) - o) / bl).rounded()
        return max(0, min(count, Int((o + k * bl).rounded())))
    }

    /// Boucle de n mesures (4 temps) à partir du début de la sélection ou de la tête de lecture.
    func setBars(_ n: Double) {
        guard clip != nil else { return }
        guard let bl = beatLen else { message = "Tempo pas encore détecté."; return }
        let a = selection?.a ?? snapped(playhead)
        let b = min(count, a + Int((n * 4 * bl).rounded()))
        guard b > a else { return }
        selection = EdSel(a: a, b: b)
        if a < viewStart || b > viewEnd { zoomToSelection() }
        selectionChanged()
    }

    func scaleSelection(_ k: Double) {
        guard let s = selection else { return }
        let b = min(count, s.a + max(64, Int((Double(s.len) * k).rounded())))
        selection = EdSel(a: s.a, b: b)
        selectionChanged()
    }

    /// Décale la boucle d'un temps (ou d'un dixième de seconde sans tempo).
    func nudge(_ dir: Int) {
        guard let s = selection else { return }
        let step = Int((beatLen ?? sampleRate / 10).rounded()) * dir
        let a = max(0, min(count - s.len, s.a + step))
        selection = EdSel(a: a, b: a + s.len)
        selectionChanged()
    }

    func selectionChanged() {
        if let s = selection, s.len < 64 { selection = nil }
        if playing { restart(from: selection?.a ?? currentFrame()) }
        followLoop()
    }

    /// Les parties isolées suivent la boucle : si la nouvelle boucle sort du passage déjà isolé,
    /// on isole la nouvelle (après un court temps de pause, pour ne pas relancer à chaque cran), en gardant les touches.
    private var followWork: Task<Void, Never>?
    private func followLoop() {
        followWork?.cancel()
        guard stems != nil || sepRunning, let c = clip, let s = selection, Double(s.len) > c.sampleRate else { return }
        if sepRunning, let r = sepRange, s.a >= r.lowerBound, s.b <= r.upperBound { return }
        if !sepRunning, let st = stems, s.a >= stemOffset, s.b <= stemOffset + st.l[0].count { return }
        let keep = stems != nil ? stemOn : sepKeep
        followWork = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, let self, self.clip != nil else { return }
            self.separate(restartKeeping: keep)
        }
    }

    func click(at f: Int) {
        playhead = max(0, min(count - 1, f))
        if let s = selection, f < s.a || f >= s.b { selection = nil }
        if playing { restart(from: playhead) }
    }

    var selectionText: String {
        guard let s = selection else { return "Glisse sur la wave pour choisir une boucle" }
        let secs = Double(s.len) / sampleRate
        var t = String(format: "%@ - %@  ·  %.3f s", clock(s.a), clock(s.b), secs)
        if let bl = beatLen {
            let beats = Double(s.len) / bl
            if abs(beats - beats.rounded()) < 0.03 {
                let bt = Int(beats.rounded())
                t += bt % 4 == 0 ? "  ·  \(bt / 4) mesure\(bt / 4 > 1 ? "s" : "")" : "  ·  \(bt) temps"
            } else {
                t += String(format: "  ·  %.2f temps", beats)
            }
        }
        return t
    }

    func clock(_ f: Int) -> String {
        let s = Double(f) / sampleRate
        let m = Int(s) / 60
        return String(format: "%d:%06.3f", m, s - Double(m * 60))
    }

    // MARK: Zoom

    /// Plus petite fenêtre : 24 échantillons, chaque échantillon se voit.
    static let minSpan = 24

    func zoom(_ k: Double, around center: Int? = nil) {
        guard count > 0 else { return }
        let c = center ?? (selection.map { ($0.a + $0.b) / 2 } ?? playhead)
        let span = max(Self.minSpan, min(count, Int(Double(viewEnd - viewStart) * k)))
        var a = c - span / 2
        a = max(0, min(count - span, a))
        viewStart = a
        viewEnd = a + span
    }

    /// Zoom qui garde fixe l'échantillon sous la souris (à la fraction fx de la largeur).
    func zoom(_ k: Double, anchor f: Int, at fx: Double) {
        guard count > 0 else { return }
        let span = max(Self.minSpan, min(count, Int((Double(viewEnd - viewStart) * k).rounded())))
        let a = max(0, min(count - span, f - Int(Double(span) * fx)))
        viewStart = a
        viewEnd = a + span
    }

    /// Déplacer la vue de d échantillons.
    func pan(by d: Int) {
        let span = viewEnd - viewStart
        let a = max(0, min(count - span, viewStart + d))
        viewStart = a
        viewEnd = a + span
    }

    func setVZoom(_ v: Double) { vzoom = max(1, min(32, v)) }

    /// Molette / trackpad sur la wave : haut-bas = zoom autour de la souris, gauche-droite (ou Maj) = défiler,
    /// Option + haut-bas = zoom vertical.
    func scroll(dx: CGFloat, dy: CGFloat, precise: Bool, shift: Bool, option: Bool, x: CGFloat, width: CGFloat) {
        guard count > 0, width > 1 else { return }
        let span = Double(viewEnd - viewStart)
        let fx = Double(max(0, min(1, x / width)))
        let sens = precise ? 0.012 : 0.12
        if option {
            setVZoom(vzoom * exp(Double(dy) * sens))
            return
        }
        if shift || abs(dx) > abs(dy) {
            let d = shift && abs(dx) < abs(dy) ? dy : dx
            pan(by: -Int((Double(d) * (precise ? 1 : 10) * span / Double(width)).rounded()))
            return
        }
        let f = viewStart + Int(fx * span)
        zoom(exp(-Double(dy) * sens), anchor: f, at: fx)
    }

    func zoomToSelection() {
        guard let s = selection else { return }
        let pad = max(256, s.len / 8)
        viewStart = max(0, s.a - pad)
        viewEnd = min(count, s.b + pad)
    }

    func zoomAll() { viewStart = 0; viewEnd = max(1, count) }

    func pan(toCenter f: Int) {
        let span = viewEnd - viewStart
        let a = max(0, min(count - span, f - span / 2))
        viewStart = a
        viewEnd = a + span
    }

    // MARK: Isolation des parties

    func separate(restartKeeping keep: [Bool]? = nil) {
        guard let c = clip else { return }
        if sepRunning, keep != nil {
            AISeparator.cancel()
            sepID = UUID()
            sepRunning = false
        }
        if sepRunning {
            // deuxième pression : arrêter
            AISeparator.cancel()
            sepID = UUID()
            sepRunning = false
            sepRange = nil
            separating = nil
            sepStage = ""
            message = "Isolation arrêtée."
            return
        }
        var range = 0..<c.count
        if let s = selection, Double(s.len) > c.sampleRate { range = s.a..<s.b }
        if Double(range.count) / c.sampleRate > Separator.maxSeconds {
            message = EditorError.tooLong.localizedDescription
            return
        }
        followWork?.cancel()
        sepRunning = true
        sepRange = range
        sepKeep = keep ?? [true, true, true, true]
        let keepOn = sepKeep
        separating = 0
        sepStage = AISeparator.modelReady ? "Isolation IA" : "Téléchargement du modèle IA (80 Mo, une seule fois)"
        message = ""
        sepID = UUID()
        let id = clipID, sid = sepID
        let l = Array(c.l[range]), r = Array(c.r[range]), sr = c.sampleRate
        // l'IA calcule par tranches de 7,8 s : une boucle courte est isolée avec le son autour (même durée de calcul,
        // le modèle entend le contexte et sépare mieux), puis recoupée
        let want = Int(8 * sr)
        let pad = max(Int(sr), (want - range.count) / 2)
        let ctx = max(0, range.lowerBound - pad)..<min(c.count, range.upperBound + pad)
        let cl = Array(c.l[ctx]), cr = Array(c.r[ctx]), cut = (range.lowerBound - ctx.lowerBound)..<(range.upperBound - ctx.lowerBound)
        Task.detached(priority: .userInitiated) {
            @Sendable func show(_ stage: String, _ p: Double) {
                Task { @MainActor in
                    let m = EditorModel.shared
                    if m.sepRunning && m.clipID == id && m.sepID == sid { m.sepStage = stage; m.separating = p }
                }
            }
            var st: Stems
            var ai = false
            var note = ""
            do {
                let full = try await AISeparator.run(l: cl, r: cr, sampleRate: sr) { stage in
                    switch stage {
                    case .download(let p): show("Téléchargement du modèle IA (80 Mo, une seule fois)", p)
                    case .separate(let p): show("Isolation IA", p)
                    }
                }
                st = full.cropped(cut)
                ai = true
            } catch {
                // arrêtée par l'utilisateur ou autre morceau ouvert : rien à faire
                let gone = await MainActor.run { EditorModel.shared.clipID != id || EditorModel.shared.sepID != sid }
                if gone { return }
                note = (error.localizedDescription) + " Isolation sans IA à la place."
                show("Isolation (sans IA)", 0)
                st = Separator.run(l: l, r: r, sampleRate: sr) { p in show("Isolation (sans IA)", p) }
            }
            let sums = (0..<StemKind.allCases.count).map { WaveSummary(l: st.l[$0], r: st.r[$0]) }
            let result = st, usedAI = ai, msg = note
            await MainActor.run {
                let m = EditorModel.shared
                guard m.clipID == id, m.sepID == sid else { return }
                m.sepRunning = false
                m.separating = nil
                m.sepStage = ""
                m.stems = result
                m.stemsAI = usedAI
                m.stemOffset = range.lowerBound
                m.stemSummaries = sums
                m.stemOn = keepOn
                m.sepRange = nil
                if !msg.isEmpty { m.message = msg }
                if m.playing { m.restart(from: m.currentFrame()) }
            }
        }
    }

    func toggleStem(_ i: Int, solo: Bool) {
        if solo {
            let only = stemOn.enumerated().allSatisfy { $0.offset == i ? $0.element : !$0.element }
            stemOn = only ? [true, true, true, true] : (0..<4).map { $0 == i }
        } else {
            stemOn[i].toggle()
        }
        if playing { restart(from: currentFrame()) }
    }

    /// Le son à jouer ou exporter sur [range) : le morceau, ou la somme des parties allumées.
    func mix(_ range: Range<Int>, only: Int? = nil) -> ([Float], [Float]) {
        guard let c = clip else { return ([], []) }
        let lo = max(0, range.lowerBound), hi = min(c.count, range.upperBound)
        guard hi > lo else { return ([], []) }
        var on = stemOn
        if let o = only { on = (0..<4).map { $0 == o } }
        guard let st = stems, on.contains(false) || only != nil else {
            return (Array(c.l[lo..<hi]), Array(c.r[lo..<hi]))
        }
        var l = [Float](repeating: 0, count: hi - lo), r = l
        let sl = st.l[0].count
        for i in lo..<hi {
            let j = i - stemOffset
            if j >= 0 && j < sl {
                var a: Float = 0, b: Float = 0
                for s in 0..<4 where on[s] { a += st.l[s][j]; b += st.r[s][j] }
                l[i - lo] = a; r[i - lo] = b
            } else {
                l[i - lo] = only == nil ? c.l[i] : 0
                r[i - lo] = only == nil ? c.r[i] : 0
            }
        }
        return (l, r)
    }

    /// La boucle telle qu'elle sera jouée et exportée : la fin fondue dans ce qui précède le début (8 ms),
    /// pour que le raccord soit inaudible.
    func loopAudio(_ s: EdSel, only: Int? = nil) -> ([Float], [Float]) {
        var (l, r) = mix(s.a..<s.b, only: only)
        let xf = min(Int(0.008 * sampleRate), s.len / 4, s.a)
        if fade, xf > 8 {
            let (pl, pr) = mix((s.a - xf)..<s.a, only: only)
            let n = l.count
            for i in 0..<xf {
                let g = Float(i + 1) / Float(xf + 1)          // 0 -> 1 vers la fin
                let k = n - xf + i
                l[k] = l[k] * (1 - g) + pl[i] * g
                r[k] = r[k] * (1 - g) + pr[i] * g
            }
        }
        return (l, r)
    }

    // MARK: Lecture

    func togglePlay() { playing ? stop() : play() }

    func play() {
        guard clip != nil else { return }
        restart(from: playhead)
    }

    private func restart(from start: Int) {
        guard let c = clip else { return }
        Player.shared.pauseForEditor()
        DecksEngine.shared.stopAll()
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: c.sampleRate, channels: 2) else { return }
        rest?.cancel(); rest = nil
        if watching == nil {
            // casque branché, carte son changée : macOS arrête la sortie, la lecture reprend au même endroit
            watching = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
                Task { @MainActor in
                    let m = EditorModel.shared
                    if m.playing, !m.engine.isRunning { m.restart(from: m.playhead) }
                }
            }
        }
        if connectedRate != c.sampleRate {
            engine.stop()
            if connectedRate == 0 { engine.attach(node) } else { engine.disconnectNodeOutput(node) }
            engine.connect(node, to: engine.mainMixerNode, format: fmt)
            connectedRate = c.sampleRate
        }
        engine.mainMixerNode.outputVolume = Float(Player.shared.volume)
        if !engine.isRunning {
            do { try engine.start() } catch { message = "Sortie audio indisponible : \(error.localizedDescription)"; return }
        }
        node.stop()
        let sel = selection
        looping = loop && (sel?.len ?? 0) > 256
        var from = start
        if looping, let s = sel, from < s.a || from >= s.b { from = s.a }
        let end = looping ? sel!.b : c.count
        if from >= end - 32 { from = looping ? sel!.a : 0 }
        playFrom = from; playEnd = end
        if looping, let s = sel {
            loopA = s.a; loopB = s.b
            let (ll, lr) = loopAudio(s)
            // premier passage : de la tête de lecture à la fin de la boucle (avec le même raccord)
            let off = from - s.a
            if off > 0, let first = buffer(Array(ll[off...]), Array(lr[off...]), fmt) {
                node.scheduleBuffer(first, completionHandler: nil)   // premier passage : de la tête à la fin de la boucle
                playFrom = from; playEnd = s.b
            } else {
                playFrom = s.a; playEnd = s.a
            }
            if let lb = buffer(ll, lr, fmt) { node.scheduleBuffer(lb, at: nil, options: .loops, completionHandler: nil) }
        } else {
            let (l, r) = mix(from..<end)
            if let b = buffer(l, r, fmt) { node.scheduleBuffer(b, completionHandler: nil) }
        }
        node.play()
        playing = true
        playhead = from
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in
            Task { @MainActor in EditorModel.shared.tick() }
        }
    }

    private func buffer(_ l: [Float], _ r: [Float], _ fmt: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !l.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(l.count)),
              let d = b.floatChannelData else { return nil }
        l.withUnsafeBufferPointer { d[0].update(from: $0.baseAddress!, count: l.count) }
        r.withUnsafeBufferPointer { d[1].update(from: $0.baseAddress!, count: r.count) }
        b.frameLength = AVAudioFrameCount(l.count)
        return b
    }

    private func elapsed() -> Int? {
        guard let nt = node.lastRenderTime, let pt = node.playerTime(forNodeTime: nt) else { return nil }
        return max(0, Int(pt.sampleTime))
    }

    func currentFrame() -> Int {
        guard playing, let e = elapsed() else { return playhead }
        let firstLen = playEnd - playFrom
        if !looping { return min(count, playFrom + e) }
        if e < firstLen { return playFrom + e }
        let ll = max(1, loopB - loopA)
        return loopA + (e - firstLen) % ll
    }

    private func tick() {
        guard playing else { return }
        let f = currentFrame()
        if !looping && f >= playEnd - 1 { stop(); playhead = 0; return }
        playhead = f
        // la vue suit la lecture
        if f > viewEnd || f < viewStart, viewEnd - viewStart < count { pan(toCenter: f + (viewEnd - viewStart) / 3) }
        engine.mainMixerNode.outputVolume = Float(Player.shared.volume)
    }

    func stop() {
        guard playing else { return }
        playhead = currentFrame()
        node.stop()
        playing = false
        timer?.invalidate(); timer = nil
        let w = DispatchWorkItem { Task { @MainActor in
            let m = EditorModel.shared
            if !m.playing { m.engine.stop() }
        } }
        rest?.cancel(); rest = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: w)
    }

    // MARK: Export

    static var loopsFolder: URL {
        let base = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("Tuner/Loops", isDirectory: true)
    }
    static var recordingsFolder: URL {
        let base = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("Tuner/Enregistrements", isDirectory: true)
    }

    private func safe(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "Tuner" : String(t.prefix(120))
    }

    /// Exporte la boucle (son entendu) ou chaque partie isolée dans un WAV à part.
    func export(separately: Bool) {
        guard let c = clip else { return }
        guard let s = selection else { message = "Choisis d'abord une boucle (glisse sur la wave ou touche 1, 2, 4, 8, 16)."; return }
        let dir = Self.loopsFolder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var base = safe(title)
        if let b = bpm { base += String(format: " - %g BPM", (b * 10).rounded() / 10) }
        if let bl = beatLen {
            let beats = Double(s.len) / bl
            if abs(beats - beats.rounded()) < 0.03 {
                let bt = Int(beats.rounded())
                base += bt % 4 == 0 ? " - \(bt / 4) mes" : " - \(bt) temps"
            }
        }
        var jobs: [(String, Int?)] = []
        if separately, let st = stems {
            for k in StemKind.allCases where st.share[k.rawValue] > 0.005 { jobs.append((" - " + k.title.capitalized, k.rawValue)) }
        } else {
            let on = stemOn.contains(false) && stems != nil
            let suffix = on ? " - " + StemKind.allCases.filter { stemOn[$0.rawValue] }.map { $0.title.capitalized }.joined(separator: "+") : ""
            jobs.append((suffix, nil))
        }
        var made: [URL] = []
        for (suffix, only) in jobs {
            var url = dir.appendingPathComponent(base + suffix + ".wav")
            var k = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = dir.appendingPathComponent(base + suffix + " (\(k)).wav"); k += 1
            }
            let (l, r) = loopAudio(s, only: only)
            do {
                try Clip.writeWAV(l: l[...], r: r[...], sampleRate: c.sampleRate, to: url)
                made.append(url)
            } catch {
                message = "Export impossible : \(error.localizedDescription)"
            }
        }
        if !made.isEmpty {
            exports.insert(contentsOf: made, at: 0)
            if exports.count > 12 { exports.removeLast(exports.count - 12) }
            message = made.count == 1 ? "Exporté : \(made[0].lastPathComponent)" : "\(made.count) fichiers exportés dans Musique > Tuner > Loops"
        }
    }

    // MARK: Enregistrer le son du Mac

    func toggleRecord() {
        if recording {
            recTimer?.invalidate(); recTimer = nil
            Task {
                let c = await recorder.stop()
                recording = false
                recLevel = 0
                guard c.count > Int(c.sampleRate / 2) else { message = "Rien n'a été enregistré (aucun son ?)."; return }
                let dir = Self.recordingsFolder
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH'h'mm"
                let name = recTitle.isEmpty ? "Enregistrement " + df.string(from: Date()) : recTitle
                let url = dir.appendingPathComponent(safe(name) + " (" + df.string(from: Date()) + ").wav")
                let s = WaveSummary(l: c.l, r: c.r, detailed: true, sampleRate: c.sampleRate)
                sourceURL = url
                setClip(c, summary: s, title: name, at: 0)
                let l = c.l, r = c.r, sr = c.sampleRate
                Task.detached(priority: .utility) { try? Clip.writeWAV(l: l[...], r: r[...], sampleRate: sr, to: url) }
                message = "Enregistré (\(formatTime(c.seconds))), copie dans Musique > Tuner > Enregistrements."
            }
        } else {
            stop()
            if let w = Player.shared.web { recTitle = w.artist.isEmpty ? w.title : "\(w.artist) - \(w.title)" }
            else { recTitle = "" }
            message = ""
            Task {
                do {
                    try await recorder.start()
                    recording = true
                    askPrivacy = false
                    recTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                        Task { @MainActor in
                            let m = EditorModel.shared
                            let st = m.recorder.status()
                            m.recSeconds = st.seconds
                            m.recLevel = st.level
                            if st.seconds >= SystemRecorder.maxSeconds { m.toggleRecord() }
                        }
                    }
                } catch {
                    askPrivacy = true
                    message = "Autorise Tuner dans Réglages Système > Confidentialité et sécurité > Enregistrement de l'écran et de l'audio système, puis relance Tuner. (\(error.localizedDescription))"
                }
            }
        }
    }
}

// MARK: - Vues

/// Rythmique, basse, voix, mélodie : quatre nuances de la couleur de Tuner.
private var stemColors: [Color] { [AccentTone.color(0.5), AccentTone.color(0.12), AccentTone.color(1.0), AccentTone.color(0.75)] }

/// Touche de l'éditeur : icône Font Awesome (ou texte court), infobulle.
private struct EdKey<L: View>: View {
    let help: String
    var lit = false
    var width: CGFloat = 40
    var height: CGFloat = 32
    let action: () -> Void
    @ViewBuilder let label: () -> L
    var body: some View {
        Button(action: action, label: label)
            .buttonStyle(HardwareKeyStyle(lit: lit, width: width, height: height, corner: 6))
            .help(help)
            .accessibilityLabel(help)
    }
}

struct WaveEditorView: View {
    @ObservedObject private var m = EditorModel.shared
    @EnvironmentObject var appearance: Appearance
    @State private var dropOn = false
    /// Dans la fenêtre de Tuner : seul le menu de gauche de Tuner reste, pas de colonne de morceaux (Mika, 19 dec).
    var embedded = false

    var body: some View {
        HStack(spacing: 0) {
            if !embedded {
                EditorLibrary(showSources: true).frame(width: 280)
                Rectangle().fill(Color.black).frame(width: 1)
            }
            editor
        }
        .background(Theme.bg)
    }

    private var editor: some View {
        VStack(spacing: 0) {
            topBar
            if m.clip == nil {
                empty
            } else {
                VStack(spacing: 8) {
                    OverviewStrip().frame(height: 34)
                    MainWave().frame(minHeight: 200)
                    if !m.stemSummaries.isEmpty { StemLanes().frame(height: 4 * 24 + 3 * 3) }
                }
                .padding(.horizontal, 16).padding(.top, 10)
                controls
            }
            if !m.message.isEmpty {
                HStack(spacing: 10) {
                    Text(m.message).font(.jak(11)).foregroundStyle(Theme.label).lineLimit(2)
                    if m.askPrivacy {
                        Button("Ouvrir les réglages") {
                            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(u) }
                        }
                    }
                    Spacer()
                    Button { m.message = "" } label: { FAGlyph(code: FAI.close, size: 10) }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Color.black.opacity(0.5))
            }
        }
        .background(Theme.bg)
        .tint(appearance.accent)
        .onDrop(of: [.fileURL], isTargeted: $dropOn) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in EditorModel.shared.open(url: url) } }
            }
            return true
        }
        .overlay {
            if dropOn {
                RoundedRectangle(cornerRadius: 12).stroke(Theme.yellow, lineWidth: 2).padding(6).allowsHitTesting(false)
            }
        }
        .onDisappear { m.stop() }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            FAGlyph(code: FAI.wave, size: 15).foregroundStyle(appearance.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.clip == nil ? "EDITOR" : m.title).font(.jak(13, .bold)).lineLimit(1)
                if let c = m.clip {
                    Text("\(formatTime(c.seconds))  ·  \(String(format: "%g", c.sampleRate / 1000)) kHz" + (m.bpm.map { String(format: "  ·  %.2f BPM", $0) } ?? "  ·  tempo en cours..."))
                        .font(.jak(10)).foregroundStyle(Theme.muted)
                }
            }
            if m.loading { ProgressView().controlSize(.small) }
            Spacer()
            EdKey(help: "Ouvrir un fichier audio", width: 40, action: { m.openPanel() }) { FAGlyph(code: FAI.open) }
            EdKey(help: "Ouvrir le morceau local en lecture", width: 40, action: { m.openNowPlaying() }) { FAGlyph(code: FAI.music) }
            if m.recording {
                HStack(spacing: 6) {
                    Text(formatTime(m.recSeconds)).monospacedDigit().font(.jak(11, .bold)).foregroundStyle(Theme.red)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.barIdle)
                            Capsule().fill(m.recLevel > 0.98 ? Color.red : Theme.yellow).frame(width: g.size.width * CGFloat(min(1, m.recLevel)))
                        }
                    }
                    .frame(width: 60, height: 5)
                }
            }
            EdKey(help: m.recording ? "Arrêter l'enregistrement et l'ouvrir ici" : "Enregistrer le son du Mac (Spotify, YouTube, SoundCloud...)",
                  lit: m.recording, width: 48, action: { m.toggleRecord() }) {
                FAGlyph(code: m.recording ? FAI.stop : FAI.record, size: 12)
                    .foregroundStyle(m.recording ? Color.white : Theme.red)
            }
            Button { m.stop(); AppMode.shared.editor = false } label: { FAGlyph(code: FAI.close, size: 13) }
                .buttonStyle(HardwareKeyStyle(width: 40, height: 32, corner: 6))
                .keyboardShortcut(.cancelAction)
                .help("Fermer l'éditeur (Échap)")
                .accessibilityLabel("Fermer l'éditeur")
        }
        .padding(.horizontal, 16).frame(height: 52)
        .background(Color(white: 0.035))
    }

    private var empty: some View {
        VStack(spacing: 14) {
            FAGlyph(code: FAI.wave, size: 40).foregroundStyle(appearance.accent)
            Text(embedded ? "Clic droit sur un morceau dans Tuner > Ouvrir dans l'Editor, ou glisse un fichier audio ici." : "Choisis un morceau à gauche, ou glisse un fichier audio ici.")
                .foregroundStyle(Theme.label)
            Text("Pour Spotify, YouTube ou SoundCloud : lance le morceau, appuie sur REC (rond rouge en haut), puis à nouveau pour arrêter.\nL'enregistrement s'ouvre ici, prêt à découper.")
                .font(.jak(11)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("OUVRIR") { m.openPanel() }.buttonStyle(HardwareKeyStyle(width: 110, height: 38))
                Button("REC") { m.toggleRecord() }.buttonStyle(HardwareKeyStyle(lit: m.recording, width: 110, height: 38))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            // transport, tempo, longueur de boucle, zoom
            HStack(spacing: 8) {
                PlayKey(playing: m.playing, action: { m.togglePlay() }, size: 40)
                EdKey(help: "Lire la sélection en boucle", lit: m.loop, action: { m.loop.toggle(); m.selectionChanged() }) { FAGlyph(code: FAI.loop) }
                EdKey(help: "Caler la sélection sur les temps", lit: m.snap, action: { m.snap.toggle() }) { FAGlyph(code: FAI.magnet) }
                Divider().frame(height: 26)
                bpmBox
                Divider().frame(height: 26)
                ForEach([1.0, 2, 4, 8, 16], id: \.self) { n in
                    EdKey(help: "Boucle de \(Int(n)) mesure\(n > 1 ? "s" : "")", width: 32, action: { m.setBars(n) }) {
                        Text("\(Int(n))").font(.jak(12, .bold))
                    }
                }
                EdKey(help: "Boucle deux fois plus courte", width: 34, action: { m.scaleSelection(0.5) }) { Text("÷2").font(.jak(11, .bold)) }
                EdKey(help: "Boucle deux fois plus longue", width: 34, action: { m.scaleSelection(2) }) { Text("×2").font(.jak(11, .bold)) }
                EdKey(help: "Décaler la boucle d'un temps vers la gauche", width: 30, action: { m.nudge(-1) }) { FAGlyph(code: FAI.previous, size: 11) }
                EdKey(help: "Décaler la boucle d'un temps vers la droite", width: 30, action: { m.nudge(1) }) { FAGlyph(code: FAI.next, size: 11) }
                Spacer(minLength: 8)
                EdKey(help: "Gauche et droite sur deux lignes", lit: m.stereo, width: 38, action: { m.stereo.toggle() }) {
                    Text("L/R").font(.jak(10, .bold))
                }
                EdKey(help: "Zoom vertical : agrandir la hauteur de la wave (Option + molette)", lit: m.vzoom > 1.01, width: 34,
                      action: { m.setVZoom(m.vzoom * 2) }) { FAGlyph(code: FAI.expand, size: 11).rotationEffect(.degrees(45)) }
                    .contextMenu { Button("Hauteur normale") { m.setVZoom(1) } }
                EdKey(help: "Hauteur normale", width: 30, action: { m.setVZoom(1) }) { Text("1:1").font(.jak(9, .bold)) }
                Divider().frame(height: 26)
                EdKey(help: "Zoom avant (⌘+, molette ou pince sur la wave)", width: 34, action: { m.zoom(0.5) }) { FAGlyph(code: FAI.zoomIn, size: 12) }
                    .keyboardShortcut("=", modifiers: .command)
                EdKey(help: "Zoom arrière (⌘-)", width: 34, action: { m.zoom(2) }) { FAGlyph(code: FAI.zoomOut, size: 12) }
                    .keyboardShortcut("-", modifiers: .command)
                EdKey(help: "Zoom sur la sélection", width: 34, action: { m.zoomToSelection() }) { FAGlyph(code: FAI.arrows, size: 12) }
                EdKey(help: "Tout le morceau (⌘0)", width: 34, action: { m.zoomAll() }) { FAGlyph(code: FAI.expand, size: 12) }
                    .keyboardShortcut("0", modifiers: .command)
            }
            Text(m.selectionText).font(.jak(11, .semibold)).monospacedDigit().foregroundStyle(Theme.muted)

            // isolation des parties
            HStack(spacing: 8) {
                EdKey(help: m.separating != nil ? "Arrêter l'isolation" : m.selection != nil ? "Isoler les parties de la sélection (IA Demucs)" : "Isoler les parties du morceau, jusqu'à 8 min (IA Demucs)",
                      lit: m.separating != nil, width: 44, action: { m.separate() }) { FAGlyph(code: FAI.magic) }
                if let p = m.separating {
                    ProgressView(value: p).frame(width: 160)
                    Text("\(m.sepStage)... \(Int(p * 100)) %").font(.jak(11)).foregroundStyle(Theme.muted)
                } else if let st = m.stems {
                    ForEach(StemKind.allCases) { k in
                        StemKey(kind: k, on: m.stemOn[k.rawValue], share: st.share[k.rawValue], color: stemColors[k.rawValue]) { solo in
                            m.toggleStem(k.rawValue, solo: solo)
                        }
                    }
                    Text((m.stemsAI ? "IA  ·  " : "") + "Clic : couper / remettre  ·  Option + clic : solo").font(.jak(10)).foregroundStyle(Theme.muted)
                } else {
                    Text("Isoler rythmique, basse, voix et mélodie" + (m.selection != nil ? " de la sélection" : ""))
                        .font(.jak(11)).foregroundStyle(Theme.muted)
                }
                Spacer()
            }

            // export
            HStack(spacing: 8) {
                EdKey(help: "Exporter la boucle en WAV (ce que tu entends)", lit: false, width: 44, action: { m.export(separately: false) }) { FAGlyph(code: FAI.download) }
                if m.stems != nil {
                    EdKey(help: "Exporter chaque partie de la boucle dans un WAV à part", width: 44, action: { m.export(separately: true) }) { FAGlyph(code: FAI.cut) }
                }
                EdKey(help: "Raccord de boucle fondu (8 ms) : aucun clic au bouclage", lit: m.fade, width: 44, action: { m.fade.toggle(); m.selectionChanged() }) {
                    Text("XF").font(.jak(10, .bold))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(m.exports, id: \.self) { u in ExportChip(url: u) }
                    }
                }
                Button { NSWorkspace.shared.open(EditorModel.loopsFolder) } label: { FAGlyph(code: FAI.open, size: 12) }
                    .buttonStyle(.plain).foregroundStyle(Theme.muted).help("Ouvrir le dossier des loops")
            }
        }
        .padding(16)
    }

    private var bpmBox: some View {
        HStack(spacing: 4) {
            Text(m.bpm.map { String(format: "%.2f", $0) } ?? "---").font(.jak(13, .bold)).monospacedDigit()
                .frame(width: 58, alignment: .trailing)
            Text("BPM").font(.jak(9, .bold)).foregroundStyle(Theme.muted)
            VStack(spacing: 2) {
                Button("+") { m.bpm = m.bpm.map { $0 + (NSEvent.modifierFlags.contains(.shift) ? 1 : 0.01) } }
                Button("-") { m.bpm = m.bpm.map { max(40, $0 - (NSEvent.modifierFlags.contains(.shift) ? 1 : 0.01)) } }
            }
            .buttonStyle(.plain).font(.jak(10, .bold)).foregroundStyle(Theme.label)
            .help("Ajuster le tempo (Maj : par 1 BPM)")
            EdKey(help: "Tempo divisé par deux", width: 30, height: 26, action: { m.bpm = m.bpm.map { $0 / 2 } }) { Text("½").font(.jak(11, .bold)) }
            EdKey(help: "Tempo doublé", width: 30, height: 26, action: { m.bpm = m.bpm.map { $0 * 2 } }) { Text("2×").font(.jak(10, .bold)) }
            EdKey(help: "Placer le premier temps à la tête de lecture", width: 30, height: 26, action: {
                m.firstBeat = Double(m.playhead) / m.sampleRate
            }) { Text("1").font(.jak(11, .heavy)) }
        }
    }
}

/// Touche d'une partie isolée, avec sa part dans le morceau.
private struct StemKey: View {
    let kind: StemKind
    let on: Bool
    let share: Float
    let color: Color
    let action: (Bool) -> Void
    var body: some View {
        Button { action(NSEvent.modifierFlags.contains(.option)) } label: {
            HStack(spacing: 6) {
                FAGlyph(code: kind.glyph, size: 12).foregroundStyle(on ? color : Theme.muted)
                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.title).font(.jak(9, .bold)).tracking(1)
                    Text(share < 0.01 ? "peu présent" : "\(Int((share * 100).rounded())) %")
                        .font(.jak(8, .semibold)).tracking(0).foregroundStyle(Theme.muted)
                }
            }
            .opacity(on ? 1 : 0.45)
        }
        .buttonStyle(HardwareKeyStyle(lit: false, width: 104, height: 34, corner: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).fill(color.opacity(on ? 0.14 : 0)).allowsHitTesting(false))
        .help("\(kind.title.capitalized) : clic pour couper ou remettre, Option + clic pour l'écouter seule")
    }
}

/// Fichier exporté : glisse-le dans Ableton ou le Finder.
private struct ExportChip: View {
    let url: URL
    var body: some View {
        HStack(spacing: 5) {
            FAGlyph(code: FAI.wave, size: 10).foregroundStyle(Theme.yellow)
            Text(url.deletingPathExtension().lastPathComponent).font(.jak(10, .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.13)))
        .frame(maxWidth: 260)
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .onTapGesture(count: 2) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        .help("Glisse ce fichier dans Ableton ; double-clic : le montrer dans le Finder")
    }
}

/// Vue d'ensemble du morceau : la zone affichée, la boucle et la tête de lecture. Glisser = se déplacer.
private struct OverviewStrip: View {
    @ObservedObject private var m = EditorModel.shared
    var body: some View {
        GeometryReader { g in
            Canvas { ctx, size in
                guard m.count > 0 else { return }
                let w = Int(size.width), total = Double(m.count)
                var p = Path()
                var colored: [Int: Path] = [:]
                for x in 0..<w {
                    let a = Int(Double(x) / Double(w) * total), b = Int(Double(x + 1) / Double(w) * total)
                    if let col = m.summary.column(a, max(b, a + 1)) {
                        // vue d'ensemble : niveau RMS en couleur, comme la waveform de Tuner
                        let h = CGFloat(min(1, col.rms * 2.2)) * size.height * 0.9
                        let k = MainWave.key(col.r, col.g, col.b)
                        colored[k, default: Path()].addRect(CGRect(x: CGFloat(x), y: (size.height - h) / 2, width: 1, height: max(1, h)))
                    } else {
                        let h = CGFloat(m.summary.peak(a, b, raw: nil)) * size.height * 0.9
                        p.addRect(CGRect(x: CGFloat(x), y: (size.height - h) / 2, width: 1, height: max(1, h)))
                    }
                }
                ctx.fill(p, with: .color(Theme.red.opacity(0.45)))
                for (k, path) in colored { ctx.fill(path, with: .color(MainWave.color(k, 0.75))) }
                func X(_ f: Int) -> CGFloat { CGFloat(Double(f) / total) * size.width }
                if let s = m.selection {
                    ctx.fill(Path(CGRect(x: X(s.a), y: 0, width: max(1, X(s.b) - X(s.a)), height: size.height)), with: .color(Theme.yellow.opacity(0.35)))
                }
                let vr = CGRect(x: X(m.viewStart), y: 0.5, width: max(2, X(m.viewEnd) - X(m.viewStart)), height: size.height - 1)
                ctx.stroke(Path(roundedRect: vr, cornerRadius: 3), with: .color(Theme.red), lineWidth: 1.5)
                ctx.fill(Path(CGRect(x: X(m.playhead), y: 0, width: 1.5, height: size.height)), with: .color(.white))
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.7)))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                m.pan(toCenter: Int(Double(max(0, min(g.size.width, v.location.x))) / Double(g.size.width) * Double(m.count)))
            })
        }
    }
}

/// Où est la souris sur la wave (lu par le moniteur de molette, hors SwiftUI).
private var waveHover: (x: CGFloat, w: CGFloat)?

/// La wave zoomable : glisser = choisir la boucle (bords déplaçables), clic = tête de lecture,
/// molette ou pincer = zoom autour de la souris, gauche-droite = défiler, Option + molette = zoom vertical.
private struct MainWave: View {
    @ObservedObject private var m = EditorModel.shared
    private enum Drag { case new(Int), edgeA, edgeB }
    @State private var drag: Drag?
    @State private var pinchBase: (span: Int, f: Int, fx: Double)?
    @State private var monitor: Any?

    var body: some View {
        GeometryReader { g in
            Canvas { ctx, size in draw(ctx, size) }
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.8)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.06), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .onContinuousHover { ph in
                    switch ph {
                    case .active(let p): waveHover = (p.x, g.size.width)
                    case .ended: waveHover = nil
                    }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in changed(v, width: g.size.width) }
                    .onEnded { v in ended(v, width: g.size.width) })
                .simultaneousGesture(MagnificationGesture()
                    .onChanged { s in
                        if pinchBase == nil {
                            let fx = Double((waveHover?.x ?? g.size.width / 2) / max(1, g.size.width))
                            pinchBase = (m.viewEnd - m.viewStart, m.viewStart + Int(fx * Double(m.viewEnd - m.viewStart)), fx)
                        }
                        guard let b = pinchBase, b.span > 0 else { return }
                        let want = Double(b.span) / max(0.02, Double(s))
                        m.zoom(want / Double(m.viewEnd - m.viewStart), anchor: b.f, at: b.fx)
                    }
                    .onEnded { _ in pinchBase = nil })
        }
        .onAppear {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
                guard let h = waveHover else { return e }
                let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
                let precise = e.hasPreciseScrollingDeltas
                let shift = e.modifierFlags.contains(.shift), option = e.modifierFlags.contains(.option)
                Task { @MainActor in
                    EditorModel.shared.scroll(dx: dx, dy: dy, precise: precise, shift: shift, option: option, x: h.x, width: h.w)
                }
                return nil
            }
        }
        .onDisappear {
            if let mo = monitor { NSEvent.removeMonitor(mo) }
            monitor = nil
            waveHover = nil
        }
    }

    private func frame(_ x: CGFloat, _ w: CGFloat) -> Int {
        m.viewStart + Int(Double(max(0, min(w, x)) / max(1, w)) * Double(m.viewEnd - m.viewStart))
    }
    private func xOf(_ f: Int, _ w: CGFloat) -> CGFloat {
        CGFloat(Double(f - m.viewStart) / Double(max(1, m.viewEnd - m.viewStart))) * w
    }
    private func xOf(_ f: Double, _ w: CGFloat) -> CGFloat {
        CGFloat((f - Double(m.viewStart)) / Double(max(1, m.viewEnd - m.viewStart))) * w
    }

    private func changed(_ v: DragGesture.Value, width w: CGFloat) {
        if drag == nil {
            let sx = v.startLocation.x
            if let s = m.selection, abs(xOf(s.a, w) - sx) < 7 { drag = .edgeA }
            else if let s = m.selection, abs(xOf(s.b, w) - sx) < 7 { drag = .edgeB }
            else { drag = .new(m.snapped(frame(sx, w))) }
        }
        let f = m.snapped(frame(v.location.x, w))
        switch drag {
        case .edgeA?: if let s = m.selection { m.selection = EdSel(a: min(f, s.b - 64), b: s.b) }
        case .edgeB?: if let s = m.selection { m.selection = EdSel(a: s.a, b: max(f, s.a + 64)) }
        case .new(let anchor)?:
            guard abs(v.translation.width) > 3 else { return }
            m.selection = EdSel(a: min(anchor, f), b: max(anchor, f))
        case nil: break
        }
    }

    private func ended(_ v: DragGesture.Value, width w: CGFloat) {
        if case .new? = drag, abs(v.translation.width) <= 3 {
            m.click(at: frame(v.location.x, w))
        } else {
            m.selectionChanged()
        }
        drag = nil
    }

    /// Nuance d'une colonne dans les tons de la couleur de Tuner (comme la waveform de la barre) :
    /// graves = ton profond, médiums = la couleur, aigus = ton clair. 13 niveaux, pour peu de chemins à remplir.
    static func key(_ r: Float, _ g: Float, _ b: Float) -> Int {
        let t = (g * 0.5 + b) / max(0.0001, r + g + b)
        return max(0, min(12, Int((min(1, t * 1.4) * 12).rounded())))
    }
    static func color(_ k: Int, _ alpha: Double) -> Color { AccentTone.color(CGFloat(k) / 12).opacity(alpha) }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        guard let c = m.clip, m.viewEnd > m.viewStart else { return }
        let w = size.width, h = size.height
        let span = Double(m.viewEnd - m.viewStart)
        let spp = span / Double(w)
        let top: CGFloat = 16                       // bandeau des numéros de mesures / du temps

        // boucle
        if let s = m.selection {
            let x0 = xOf(s.a, w), x1 = xOf(s.b, w)
            ctx.fill(Path(CGRect(x: x0, y: 0, width: max(1, x1 - x0), height: h)), with: .color(Theme.yellow.opacity(0.10)))
            ctx.fill(Path(CGRect(x: x0 - 1, y: 0, width: 2, height: h)), with: .color(Theme.yellow))
            ctx.fill(Path(CGRect(x: x1 - 1, y: 0, width: 2, height: h)), with: .color(Theme.yellow))
        }

        // grille des temps (ou des secondes sans tempo)
        if let bl = m.beatLen, bl > 1 {
            let o = m.firstBeat * c.sampleRate
            var every = 1
            while Double(every) * bl / spp < 7 { every *= 2 }
            let k0 = Int(floor((Double(m.viewStart) - o) / bl))
            let k1 = Int(ceil((Double(m.viewEnd) - o) / bl))
            var beats = Path(), bars = Path()
            var k = k0 - ((k0 % every) + every) % every
            while k <= k1 {
                let x = xOf(o + Double(k) * bl, w)
                if x >= 0 && x <= w {
                    if k % 4 == 0 { bars.addRect(CGRect(x: x, y: 0, width: 1, height: h)) }
                    else { beats.addRect(CGRect(x: x, y: top, width: 1, height: h - top)) }
                    if k % 4 == 0 && (bl * 4 / spp > 34 || k % 16 == 0) {
                        ctx.draw(Text("\(k / 4 + 1)").font(.jak(9, .bold)).foregroundColor(Theme.muted),
                                 at: CGPoint(x: x + 3, y: 8), anchor: .leading)
                    } else if k % 4 != 0 && bl / spp > 40 {
                        ctx.draw(Text("\(k / 4 + 1).\(((k % 4) + 4) % 4 + 1)").font(.jak(8)).foregroundColor(Theme.muted.opacity(0.7)),
                                 at: CGPoint(x: x + 3, y: 8), anchor: .leading)
                    }
                }
                k += every
            }
            ctx.fill(beats, with: .color(Color.white.opacity(0.06)))
            ctx.fill(bars, with: .color(Color.white.opacity(0.16)))
        } else {
            let steps: [Double] = [0.001, 0.005, 0.01, 0.05, 0.1, 0.5, 1, 5, 10, 30, 60]
            let secPerPx = spp / c.sampleRate
            let st = steps.first { $0 / secPerPx > 70 } ?? 60
            var t = (Double(m.viewStart) / c.sampleRate / st).rounded(.down) * st
            var lines = Path()
            while t * c.sampleRate <= Double(m.viewEnd) {
                let x = xOf(t * c.sampleRate, w)
                if x >= 0 { lines.addRect(CGRect(x: x, y: 0, width: 1, height: h))
                    ctx.draw(Text(st < 1 ? String(format: "%.3f s", t) : formatTime(t)).font(.jak(8)).foregroundColor(Theme.muted),
                             at: CGPoint(x: x + 3, y: 8), anchor: .leading) }
                t += st
            }
            ctx.fill(lines, with: .color(Color.white.opacity(0.08)))
        }

        // lignes : gauche / droite, ou une seule
        let lanes: [(ch: Int, rect: CGRect)]
        let area = CGRect(x: 0, y: top, width: w, height: h - top - 4)
        if m.stereo {
            let hh = (area.height - 6) / 2
            lanes = [(0, CGRect(x: 0, y: area.minY, width: w, height: hh)),
                     (1, CGRect(x: 0, y: area.minY + hh + 6, width: w, height: hh))]
        } else {
            lanes = [(-1, area)]
        }
        let gain = CGFloat(m.vzoom)

        for lane in lanes {
            let mid = lane.rect.midY, half = lane.rect.height / 2
            func Y(_ v: Float) -> CGFloat { mid - max(-half, min(half, CGFloat(v) * half * gain)) }
            ctx.fill(Path(CGRect(x: 0, y: mid - 0.5, width: w, height: 1)), with: .color(Color.white.opacity(0.10)))
            if m.stereo {
                ctx.draw(Text(lane.ch == 0 ? "L" : "R").font(.jak(8, .bold)).foregroundColor(Theme.muted),
                         at: CGPoint(x: 5, y: lane.rect.minY + 6), anchor: .leading)
            }

            if spp <= 1.5 {
                // fort zoom : la vraie courbe, échantillon par échantillon
                let i0 = max(0, m.viewStart - 1), i1 = min(c.count - 1, m.viewEnd + 1)
                guard i1 > i0 else { continue }
                var line = Path(), dots = Path()
                let col = m.summary.column(i0, i0 + 1)
                let k = col.map { Self.key($0.r, $0.g, $0.b) } ?? 6
                for i in i0...i1 {
                    let v: Float = lane.ch == 0 ? c.l[i] : lane.ch == 1 ? c.r[i] : (c.l[i] + c.r[i]) * 0.5
                    let p = CGPoint(x: xOf(i, w), y: Y(v))
                    if i == i0 { line.move(to: p) } else { line.addLine(to: p) }
                    if spp < 0.25 { dots.addEllipse(in: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)) }
                }
                ctx.stroke(line, with: .color(Self.color(k, 1)), lineWidth: 1.4)
                if spp < 0.25 { ctx.fill(dots, with: .color(.white)) }
                continue
            }

            if spp <= 48 {
                // zoom moyen : un seul trait continu et lissé qui passe par le min et le max de chaque colonne,
                // dans l'ordre du temps (plus de bâtonnets de 1 px hachés, Mika : "plus net")
                let i0 = max(0, m.viewStart - 1), i1 = min(c.count - 1, m.viewEnd + 1)
                guard i1 > i0 else { continue }
                let mc = m.summary.column((i0 + i1) / 2, (i0 + i1) / 2 + 1)
                let k = mc.map { Self.key($0.r, $0.g, $0.b) } ?? 6
                var line = Path()
                var started = false
                func add(_ p: CGPoint) { if started { line.addLine(to: p) } else { line.move(to: p); started = true } }
                for x in -1...Int(w) + 1 {
                    let a = max(i0, m.viewStart + Int((Double(x) * spp).rounded(.down)))
                    let b = min(i1 + 1, max(a + 1, m.viewStart + Int((Double(x + 1) * spp).rounded(.down))))
                    guard a < b else { continue }
                    var mn: Float = 2, mx: Float = -2, imn = a, imx = a
                    for i in a..<b {
                        let v: Float = lane.ch == 0 ? c.l[i] : lane.ch == 1 ? c.r[i] : (c.l[i] + c.r[i]) * 0.5
                        if v < mn { mn = v; imn = i }
                        if v > mx { mx = v; imx = i }
                    }
                    let pMin = CGPoint(x: xOf(imn, w), y: Y(mn)), pMax = CGPoint(x: xOf(imx, w), y: Y(mx))
                    if imn == imx { add(pMin) }
                    else if imn < imx { add(pMin); add(pMax) }
                    else { add(pMax); add(pMin) }
                }
                ctx.stroke(line, with: .color(Self.color(k, 1)),
                           style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                continue
            }

            var outer: [Int: Path] = [:], inner: [Int: Path] = [:]
            var prevLo: CGFloat?, prevHi: CGFloat?
            let useRaw = spp < Double(WaveSummary.block)
            for x in 0..<Int(w) {
                let a = m.viewStart + Int(Double(x) * spp), b = max(a + 1, m.viewStart + Int(Double(x + 1) * spp))
                guard a < c.count else { break }
                var lo: Float = 0, hi: Float = 0, rms: Float = 0, kc = 6
                if let col = m.summary.column(a, b) {
                    kc = Self.key(col.r, col.g, col.b)
                    if !useRaw {
                        switch lane.ch {
                        case 0: lo = col.minL; hi = col.maxL
                        case 1: lo = col.minR; hi = col.maxR
                        default: lo = min(col.minL, col.minR); hi = max(col.maxL, col.maxR)
                        }
                        rms = col.rms
                    }
                }
                if useRaw {
                    // moins d'un bloc par colonne : on lit les échantillons
                    let e = min(c.count, b)
                    var mn: Float = 1, mx: Float = -1, q: Float = 0
                    for i in a..<e {
                        let v: Float = lane.ch == 0 ? c.l[i] : lane.ch == 1 ? c.r[i] : (c.l[i] + c.r[i]) * 0.5
                        mn = min(mn, v); mx = max(mx, v); q += v * v
                    }
                    lo = mn; hi = mx; rms = sqrt(q / Float(max(1, e - a)))
                }
                let y0 = Y(hi), y1 = Y(lo)
                // relie à la colonne d'avant : pas de trou entre deux colonnes sur une pente raide
                var e0 = y0, e1 = y1
                if let ph = prevHi, let pl = prevLo { e0 = min(e0, pl); e1 = max(e1, ph) }
                prevHi = y0; prevLo = y1
                outer[kc, default: Path()].addRect(CGRect(x: CGFloat(x), y: e0, width: 1, height: max(1, e1 - e0)))
                // corps RMS : ce qu'on entend, centré sur le milieu de la crête
                let c0 = (y0 + y1) / 2
                let rh = min(y1 - y0, CGFloat(rms) * half * gain * 2)
                if rh > 0.5 { inner[kc, default: Path()].addRect(CGRect(x: CGFloat(x), y: c0 - rh / 2, width: 1, height: rh)) }
            }
            for (k, p) in outer { ctx.fill(p, with: .color(Self.color(k, 0.45))) }
            for (k, p) in inner { ctx.fill(p, with: .color(Self.color(k, 1))) }
            // crête au-dessus de l'écran : repère en haut et en bas
            if gain > 1 {
                ctx.fill(Path(CGRect(x: 0, y: lane.rect.minY, width: w, height: 1)), with: .color(Theme.red.opacity(0.35)))
                ctx.fill(Path(CGRect(x: 0, y: lane.rect.maxY - 1, width: w, height: 1)), with: .color(Theme.red.opacity(0.35)))
            }
        }

        // tête de lecture
        let px = xOf(m.playhead, w)
        if px >= 0 && px <= w { ctx.fill(Path(CGRect(x: px - 0.75, y: 0, width: 1.5, height: h)), with: .color(.white)) }

        // échelle affichée
        let secs = span / c.sampleRate
        let zoomText = secs >= 1 ? String(format: "%.1f s", secs) : secs >= 0.01 ? String(format: "%.0f ms", secs * 1000) : "\(Int(span)) éch."
        ctx.draw(Text(zoomText + (m.vzoom > 1.01 ? String(format: "  ·  ×%.1f", m.vzoom) : ""))
                    .font(.jak(9, .semibold)).monospacedDigit().foregroundColor(Theme.muted),
                 at: CGPoint(x: w - 6, y: 8), anchor: .trailing)
    }
}

/// Une ligne par partie isolée, dans sa couleur, alignée sur la wave.
private struct StemLanes: View {
    @ObservedObject private var m = EditorModel.shared
    var body: some View {
        VStack(spacing: 3) {
            ForEach(StemKind.allCases) { k in
                Canvas { ctx, size in lane(ctx, size, k.rawValue) }
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.6)))
                    .overlay(alignment: .leading) {
                        FAGlyph(code: k.glyph, size: 9).foregroundStyle(stemColors[k.rawValue].opacity(0.8)).padding(.leading, 5)
                    }
                    .opacity(m.stemOn[k.rawValue] ? 1 : 0.3)
                    .contentShape(Rectangle())
                    .onTapGesture { m.toggleStem(k.rawValue, solo: NSEvent.modifierFlags.contains(.option)) }
                    .help("\(k.title.capitalized) : clic pour couper ou remettre, Option + clic pour solo")
            }
        }
    }

    private func lane(_ ctx: GraphicsContext, _ size: CGSize, _ i: Int) {
        guard i < m.stemSummaries.count, m.viewEnd > m.viewStart else { return }
        let sum = m.stemSummaries[i]
        let w = size.width, h = size.height
        let spp = Double(m.viewEnd - m.viewStart) / Double(w)
        let total = m.summary.peaks.max() ?? 1
        var p = Path()
        for x in 0..<Int(w) {
            let a = m.viewStart + Int(Double(x) * spp) - m.stemOffset
            let b = m.viewStart + Int(Double(x + 1) * spp) - m.stemOffset
            guard b > 0 else { continue }
            let pk = CGFloat(min(1, sum.peak(max(0, a), max(b, a + 1), raw: nil) / max(0.0001, total)))
            if pk <= 0 { continue }
            let hh = max(1, pk * (h - 4))
            p.addRect(CGRect(x: CGFloat(x), y: (h - hh) / 2, width: 1, height: hh))
        }
        ctx.fill(p, with: .color(stemColors[i]))
    }
}


/// Ferme la fenêtre de Tuner qui porte ce titre.
@MainActor
func closeWindow(titled title: String) {
    NSApp.windows.first { $0.title == title }?.close()
}

/// Garde la fenêtre entière dans l'écran (barre de titre et boutons rouges toujours visibles).
struct WindowFitter: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window, let vis = (w.screen ?? NSScreen.main)?.visibleFrame else { return }
            var f = w.frame
            f.size.width = min(f.width, vis.width)
            f.size.height = min(f.height, vis.height)
            f.origin.x = max(vis.minX, min(f.minX, vis.maxX - f.width))
            f.origin.y = max(vis.minY, min(f.minY, vis.maxY - f.height))
            if f != w.frame { w.setFrame(f, display: true) }
        }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

/// La musique locale dans l'éditeur : tout, chaque dossier, chaque playlist ; un clic ouvre le morceau.
struct EditorLibrary: View {
    @ObservedObject private var library = Library.shared
    @ObservedObject private var m = EditorModel.shared
    @EnvironmentObject var appearance: Appearance
    @State private var source = "all"
    @State private var search = ""
    var showSources = true

    private var sources: [(id: String, name: String, glyph: FA.Glyph)] {
        [("all", "Toute la musique", .music)]
            + library.folderPlaylists.map { ("f:" + $0, ($0 as NSString).lastPathComponent, .folder) }
            + library.playlists.map { ("p:" + $0.id.uuidString, $0.name, .playlist) }
    }

    private var tracks: [Track] {
        var list: [Track]
        if source.hasPrefix("f:") { list = library.tracks(inFolder: String(source.dropFirst(2))) }
        else if source.hasPrefix("p:"), let id = UUID(uuidString: String(source.dropFirst(2))), let p = library.playlists.first(where: { $0.id == id }) {
            list = library.tracks(in: p).filter { $0.kind == .audio }
        } else {
            list = library.sortedAudioTracks
        }
        let q = search.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { list = list.filter { $0.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                FAGlyph(code: 0xf002, size: 11).foregroundStyle(Theme.muted)
                TextField("Rechercher", text: $search).textFieldStyle(.plain).font(.jak(12))
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(white: 0.1)))
            .padding(12)
            if showSources {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(sources, id: \.id) { s in
                        Button { source = s.id } label: {
                            HStack(spacing: 10) {
                                FAGlyph(code: s.glyph.code, size: 11).foregroundStyle(source == s.id ? appearance.accent : Theme.muted).frame(width: 16)
                                Text(s.name).font(.jak(12, source == s.id ? .semibold : .regular)).lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 10).frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 6).fill(source == s.id ? Color(white: 0.15) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
            }
            .frame(maxHeight: 220)
            Rectangle().fill(Color.black).frame(height: 1).padding(.top, 8)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(tracks) { t in
                        let on = m.sourceURL == t.url
                        Button { m.open(url: t.url, title: t.name) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.name).font(.jak(12, on ? .semibold : .regular)).lineLimit(1)
                                    .foregroundStyle(on ? appearance.accent : Theme.label)
                                Text([t.durationText, t.format].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                                    .font(.jak(10)).foregroundStyle(Theme.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color(white: 0.15) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Ouvrir dans l'éditeur")
                    }
                    if tracks.isEmpty {
                        Text(library.audioTracks.isEmpty ? "Ajoute un dossier de musique dans Tuner (menu hamburger)." : "Aucun morceau.")
                            .font(.jak(11)).foregroundStyle(Theme.muted).padding(12)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
            }
        }
        .background(Color(white: 0.055))
    }
}
