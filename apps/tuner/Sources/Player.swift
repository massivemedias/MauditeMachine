import Foundation
import AppKit
import SwiftUI

/// Ce que joue un onglet web (lu par le script injecté : mediaSession + élément audio/vidéo).
struct WebNow: Equatable {
    var service: WebService
    var title: String
    var artist: String
    var playing: Bool
    var time: Double
    var duration: Double
    /// Pochette (URL https) du morceau en cours, vide si inconnue.
    var art: String = ""
    /// Adresse directe du fichier audio quand le site en expose une (Bandcamp), sinon vide.
    var src: String = ""
    /// Lien de la page du morceau (SoundCloud), pour lire sa waveform.
    var link: String = ""
}

struct NowPlaying: Equatable {
    var title: String
    var subtitle: String
    var url: URL
    var isLive: Bool
    var trackID: UUID?
    var radioID: UUID?
    var kind: MediaKind
}

/// Volume à part : tourner le knob ne redessine que le knob (avant, toute la fenêtre et les listes suivaient).
@MainActor
final class VolumeState: ObservableObject {
    static let shared = VolumeState()
    @Published var value: Double = 0.8
}

/// Ce que les listes ont besoin de savoir du lecteur (morceau en cours, aléatoire), sans le reste :
/// la pause, le temps, le volume ou la waveform ne redessinent plus les listes de milliers de morceaux.
@MainActor
final class NowState: ObservableObject {
    static let shared = NowState()
    @Published var now: NowPlaying?
    @Published var shuffle = true      // Mika : morceaux mélangés par défaut
    @Published var shuffleSeed: UInt64 = 0
}

/// Temps de lecture à part : seul le bas de l'écran se redessine 10 fois par seconde, pas les listes.
@MainActor
final class PlayClock: ObservableObject {
    static let shared = PlayClock()
    @Published var time: Double = 0
    @Published var duration: Double = 0
}

@MainActor
final class Player: ObservableObject {
    static let shared = Player()

    @Published var now: NowPlaying? { didSet { if NowState.shared.now != now { NowState.shared.now = now } } }
    @Published var isPlaying = false
    private let clock = PlayClock.shared
    var time: Double {
        get { clock.time }
        set { if abs(clock.time - newValue) > 0.04 { clock.time = newValue } }
    }
    var duration: Double {
        get { clock.duration }
        set { if clock.duration != newValue { clock.duration = newValue } }
    }
    var volume: Double { VolumeState.shared.value }
    /// Aléatoire actif au lancement (Mika : par défaut, les morceaux sont mélangés).
    @Published var shuffle = true { didSet { if NowState.shared.shuffle != shuffle { NowState.shared.shuffle = shuffle } } }
    /// Tirage du mode aléatoire : chaque pression en refait un. Les listes affichent les morceaux dans
    /// l'ordre de lecture (ce qu'on voit = ce qui joue), et la lecture suit ce même ordre.
    @Published private(set) var shuffleSeed = UInt64.random(in: 0...UInt64.max) {
        didSet { NowState.shared.shuffleSeed = shuffleSeed }
    }
    /// Touche à icône qui fait défiler les trois modes : lecture automatique (fin de liste = suite de la
    /// bibliothèque mélangée), répéter la liste, répéter le morceau.
    enum RepeatMode: String { case auto, all, one
        var next: RepeatMode { self == .auto ? .all : self == .all ? .one : .auto }
        var help: String { self == .auto ? "Lecture automatique" : self == .all ? "Répéter la liste" : "Répéter le morceau" }
    }
    @Published var repeatMode: RepeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "repeatMode") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeatMode") }
    }
    func cycleRepeat() { repeatMode = repeatMode.next }
    @Published var peaks: [Float]?
    @Published var rgb: [UInt8]?
    /// Cues Rekordbox du morceau (hot cues et mémoires), en secondes.
    @Published var cues: [RBCue] = []
    @Published var liveInfo: String = ""
    @Published var hasVideo = false
    /// Source active : un onglet web (Spotify, YouTube Music, Bandcamp) plutôt que VLC.
    @Published var web: WebNow?
    /// Waveform du morceau web : la vraie (Bandcamp, SoundCloud) ou une forme fixe propre au morceau.
    @Published var webPeaks: [Float]?
    private var webPeaksKey = ""
    private var webPeakCache: [String: [Float]] = [:]
    private var webSeekLast = Date.distantPast
    private var webSeekPending: Double?

    /// Surface vidéo partagée (VLC dessine dedans).
    let videoView: NSView = {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.black.cgColor
        return v
    }()

    private let vlc = VLCMediaPlayer()
    private var queue: [Track] = []
    /// La liste dans son ordre normal (celui de l'écran sans aléatoire) : sert à revenir en arrière.
    private var baseQueue: [Track] = []
    private var index = 0
    private var timer: Timer?
    private var tickEvery = 0.0, tickedAt = ProcessInfo.processInfo.systemUptime
    private var endedHandled = false
    // Fin d'un morceau : VLC ne dit pas « terminé », il se met en pause tout seul sur la dernière seconde.
    // On la reconnaît donc à une pause que personne n'a demandée.
    private var held = false            // pause demandée (par Mika, un site, Decks, l'Editor)
    private var orderedAt = 0.0         // dernier ordre de lecture donné à VLC
    private var playedAt = -1.0         // dernier battement où VLC jouait vraiment
    private var quietTicks = 0
    private var seekTarget: Double = 0
    private var seekHoldUntil = Date.distantPast
    private var lastSeek = Date.distantPast
    private var pendingSeek: Double?
    private var seekScheduled = false

    var progress: Double {
        return duration > 0 ? min(1, time / duration) : 0
    }
    var playingNow: Bool { web?.playing ?? isPlaying }

    init() {
        vlc.drawable = videoView
        let a: VLCAudio? = vlc.audio
        a?.volume = Int32((volume * 100).rounded())
        NowState.shared.shuffleSeed = shuffleSeed
        pace(0.5)
        Task { @MainActor in MediaKeys.setup(); SpaceKey.setup() }   // touches lecture / suivant / précédent du clavier
    }

    /// 10 fois par seconde pendant la lecture (temps à la seconde, tête de lecture), 2 fois en pause ou fenêtre cachée.
    private func pace(_ every: TimeInterval) {
        guard every != tickEvery else { return }
        tickEvery = every
        timer?.invalidate()
        let t = Timer(timeInterval: every, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        t.tolerance = every * 0.2
        RunLoop.main.add(t, forMode: .default)
        timer = t
    }

    // MARK: Lecture

    func play(tracks: [Track], start: Track) {
        MMCatalog.shared.release()
        baseQueue = tracks
        queue = shuffled(tracks)
        index = queue.firstIndex(of: start) ?? 0
        guard queue.indices.contains(index) else { return }
        load(queue[index])
    }

    func play(radio: Radio) {
        guard let url = URL(string: radio.url) else { return }
        MMCatalog.shared.release()
        web = nil
        queue = []; baseQueue = []
        peaks = nil
        Covers.shared.show(path: nil, artist: "", title: "")
        liveInfo = ""
        now = NowPlaying(title: radio.name, subtitle: radio.note.isEmpty ? "Radio" : radio.note, url: url,
                         isLive: true, trackID: nil, radioID: radio.id, kind: .audio)
        start(url)
    }

    /// Un fichier local de la playlist MAUDITE MACHINE (c'est elle qui enchaîne les morceaux).
    func playFromMM(_ t: Track) {
        queue = [t]; baseQueue = [t]; index = 0
        load(t)
    }

    /// La playlist MAUDITE MACHINE passe sur un site : le fichier local et les autres sons se taisent.
    func stopLocalForWeb() {
        if vlc.isPlaying { hold() }
        isPlaying = false
        EditorModel.shared.stop()
        DecksEngine.shared.stopAll()
        SpotifyApp.shared.pauseIfPlaying()
    }

    private func load(_ t: Track) {
        peaks = t.peaks
        rgb = t.rgb
        cues = RekordboxStore.shared.cues(forPath: t.path)
        Covers.shared.show(path: t.kind == .audio ? t.path : nil, artist: t.artist, title: t.title)
        if t.needsAnalysis { Library.shared.prioritize(t.id) }
        web = nil
        liveInfo = ""
        duration = t.duration
        now = NowPlaying(title: t.name, subtitle: [(t.folder as NSString).lastPathComponent, t.format].filter { !$0.isEmpty }.joined(separator: " · "),
                         url: t.url, isLive: false, trackID: t.id, radioID: nil, kind: t.kind)
        start(t.url)
    }

    private func start(_ url: URL) {
        EditorModel.shared.stop()
        DecksEngine.shared.stopAll()
        WebStore.shared.pauseAll()
        web = nil
        endedHandled = false
        time = 0
        vlc.media = VLCMedia(url: url)
        roll()
        isPlaying = true
    }

    /// Seuls endroits où VLC reçoit l'ordre de jouer ou de se taire (voir la fin de morceau dans tick).
    private func roll() {
        held = false
        quietTicks = 0
        orderedAt = ProcessInfo.processInfo.systemUptime
        vlc.play()
    }
    private func hold() {
        held = true
        vlc.pause()
        isPlaying = false
    }

    /// Appelé par l'onglet web chaque seconde.
    /// Un seul son à la fois : la source qui vient de démarrer prend la main, les autres sont mises en pause.
    private var webWasPlaying: [WebService: Bool] = [:]

    func webUpdate(_ w: WebNow) {
        MMCatalog.shared.webTick(w)
        let was = webWasPlaying[w.service] ?? false
        webWasPlaying[w.service] = w.playing
        let started = w.playing && !was
        if let cur = web, cur.service != w.service {
            guard started else {
                // ancienne source qui joue encore : on la coupe
                if w.playing { WebStore.shared.control(w.service, .pause) }
                return
            }
            WebStore.shared.pauseAll(except: w.service)
        } else if web == nil {
            guard w.playing else { return }
            WebStore.shared.pauseAll(except: w.service)
        }
        if w.playing, vlc.isPlaying { hold() }
        if started { EditorModel.shared.stop(); DecksEngine.shared.stopAll() }
        var key = w; key.time = 0; key.duration = 0
        if web != key { web = key }
        duration = w.duration
        // juste après un clic dans la barre, on garde la position demandée le temps que le site suive
        if Date() < seekHoldUntil && abs(w.time - seekTarget) > 2 {
        } else {
            seekHoldUntil = .distantPast
            // le temps avance en douceur entre deux lectures de la page ; on ne recale que s'il dérive
            if abs(clock.time - w.time) > 1.2 || !w.playing { time = w.time }
        }
        loadWebPeaks(w)
    }

    private func loadWebPeaks(_ w: WebNow) {
        let key = "\(w.service.rawValue)|\(w.artist)|\(w.title)"
        guard !w.title.isEmpty, key != webPeaksKey else { return }
        webPeaksKey = key
        if let c = webPeakCache[key] { webPeaks = c; return }
        webPeaks = WebWave.shape(seed: key)
        Task { [weak self] in
            guard let p = await WebWave.real(for: w) else { return }
            await MainActor.run {
                guard let self else { return }
                self.webPeakCache[key] = p
                if self.webPeaksKey == key { self.webPeaks = p }
            }
        }
    }

    /// Avance dans un morceau web : affichage et ordre au site tout de suite, une seule fois par position
    /// (un clic = un seul ordre ; pendant un glissé, au plus un ordre toutes les 0,25 s).
    private var webSeekSent = -1.0
    private func webSeek(_ s: WebService, _ fraction: Double) {
        let f = max(0, min(1, fraction))
        if duration > 0 {
            seekTarget = f * duration
            clock.time = seekTarget
            seekHoldUntil = Date().addingTimeInterval(2.5)
        }
        guard abs(f - webSeekSent) > 0.003 else { return }
        if Date().timeIntervalSince(webSeekLast) >= 0.25 {
            webSeekLast = Date(); webSeekPending = nil; webSeekSent = f
            WebStore.shared.control(s, .seek(f))
        } else {
            let first = webSeekPending == nil
            webSeekPending = f
            if first {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 260_000_000)
                    guard let self, let p = self.webSeekPending else { return }
                    self.webSeekPending = nil
                    guard abs(p - self.webSeekSent) > 0.003 else { return }
                    self.webSeekLast = Date(); self.webSeekSent = p
                    WebStore.shared.control(s, .seek(p))
                }
            }
        }
    }

    func togglePlay() {
        if let w = web { WebStore.shared.control(w.service, .toggle); return }
        guard now != nil else {
            let lib = Library.shared
            let all = lib.sortedAudioTracks
            if let first = shuffled(all).first { play(tracks: all, start: first) }
            return
        }
        if vlc.isPlaying { hold() }
        else {
            if vlc.state == .ended || vlc.state == .stopped || vlc.state == .error, let n = now { start(n.url) }
            else { EditorModel.shared.stop(); DecksEngine.shared.stopAll(); WebStore.shared.pauseAll(); roll() }
            isPlaying = true
        }
    }

    func next() {
        if MMCatalog.shared.active { MMCatalog.shared.next(); return }
        if let w = web { WebStore.shared.control(w.service, .next); return }
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count { index += 1 }
        else if repeatMode == .all { index = 0 }
        else if repeatMode == .auto, extendQueue() { index += 1 }
        else { held = true; vlc.stop(); isPlaying = false; return }
        load(queue[index])
    }

    /// Fin de liste en lecture automatique : ajoute le reste de la bibliothèque (même type, mélangé),
    /// ou la bibliothèque entière une fois que tout est passé.
    private func extendQueue() -> Bool {
        guard let cur = queue.indices.contains(index) ? queue[index] : nil else { return false }
        let lib = Library.shared
        let pool = cur.kind == .video ? lib.videoTracks : lib.audioTracks
        let seen = Set(queue.map(\.id))
        var more = pool.filter { !seen.contains($0.id) }.shuffled()
        // toute la bibliothèque est déjà passée (ou la liste était la bibliothèque) : un nouveau tour, la musique ne s'arrête pas
        if more.isEmpty { more = pool.filter { $0.id != cur.id }.shuffled() }
        guard !more.isEmpty else { return false }
        queue += more
        baseQueue += more
        return true
    }

    func previous() {
        if MMCatalog.shared.active {
            if web == nil, time > 3 { seek(to: 0) } else { MMCatalog.shared.previous() }
            return
        }
        if let w = web { WebStore.shared.control(w.service, .previous); return }
        guard !queue.isEmpty else { return }
        if time > 3 { seek(to: 0); return }
        index = max(0, index - 1)
        load(queue[index])
    }

    /// Avance au point voulu dès que le morceau est chargé (écoute rapide depuis l'aperçu des listes).
    func seekWhenReady(path: String, fraction: Double) {
        Task { @MainActor in
            for _ in 0..<60 {
                if now?.url.path == path, web == nil, duration > 0 { seek(to: fraction); return }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    func seek(to fraction: Double) {
        if let w = web { webSeek(w.service, fraction); return }
        guard let n = now, !n.isLive else { return }
        let f = max(0, min(1, fraction))
        // Affichage tout de suite, sans attendre VLC ; le tick ignore l'ancienne position le temps que VLC suive.
        let target = f * duration
        clock.time = target
        seekTarget = target
        seekHoldUntil = Date().addingTimeInterval(0.8)
        let stamp = Date()
        if stamp.timeIntervalSince(lastSeek) >= 0.04 {
            pendingSeek = nil
            lastSeek = stamp
            applySeek(f)
        } else {
            pendingSeek = f
            if !seekScheduled {
                seekScheduled = true
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 40_000_000)
                    guard let self else { return }
                    self.seekScheduled = false
                    if let p = self.pendingSeek { self.pendingSeek = nil; self.lastSeek = Date(); self.applySeek(p) }
                }
            }
        }
    }

    private func applySeek(_ f: Double) {
        if duration > 0 {
            vlc.time = VLCTime(int: Int32((f * duration * 1000).rounded()))
        } else {
            vlc.position = Float(f)
        }
    }

    /// L'éditeur de wave prend la main : tout le reste se tait (un seul son à la fois).
    func pauseForEditor() {
        if vlc.isPlaying { hold() }
        WebStore.shared.pauseAll()
        SpotifyApp.shared.pauseIfPlaying()
    }

    func setVolume(_ v: Double) {
        let v = max(0, min(1, v))
        let vs = VolumeState.shared
        if vs.value != v { vs.value = v }
        let n = Int32((v * 100).rounded())
        if n != lastVLCVolume {
            lastVLCVolume = n
            let a: VLCAudio? = vlc.audio
            a?.volume = n
        }
        scheduleVolumeOut()
    }

    /// Onglets web (JavaScript dans chaque page) et app Spotify (AppleScript) : au plus ~8 fois par seconde
    /// pendant qu'on tourne le knob, la dernière valeur part toujours. Avant : à chaque pixel de souris.
    private var lastVLCVolume: Int32 = -1
    private var volumeOutPending = false
    private var lastVolumeOut = Date.distantPast
    private func scheduleVolumeOut() {
        guard !volumeOutPending else { return }
        volumeOutPending = true
        let wait = max(0, 0.12 - Date().timeIntervalSince(lastVolumeOut))
        Task { @MainActor [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard let self else { return }
            self.volumeOutPending = false
            self.lastVolumeOut = Date()
            let v = self.volume
            WebStore.shared.setVolume(v)          // onglets web
            SpotifyApp.shared.setVolume(v)        // app Spotify du Mac
        }
    }

    /// Aléatoire : nouveau tirage à chaque activation. Le morceau en cours continue ; la suite prend
    /// l'ordre mélangé affiché dans la liste. En désactivant, on revient à l'ordre normal, à partir du morceau en cours.
    func toggleShuffle() {
        if !shuffle { shuffleSeed = UInt64.random(in: 0...UInt64.max) }
        shuffle.toggle()
        guard !queue.isEmpty else { return }
        let cur = queue.indices.contains(index) ? queue[index] : nil
        queue = shuffled(baseQueue)
        index = cur.flatMap { c in queue.firstIndex(of: c) } ?? 0
    }

    /// Clé de tirage d'un morceau (stable pour un tirage donné).
    func shuffleKey(_ id: UUID) -> Int {
        var h = Hasher()
        h.combine(shuffleSeed)
        h.combine(id)
        return h.finalize()
    }

    /// La liste dans l'ordre du tirage en cours (inchangée si l'aléatoire est coupé).
    func shuffled(_ list: [Track]) -> [Track] {
        guard shuffle else { return list }
        return list.map { (shuffleKey($0.id), $0) }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    func refreshPeaks(for t: Track) {
        if now?.trackID == t.id {
            peaks = t.peaks
            rgb = t.rgb
            if duration == 0 { duration = t.duration }
            now?.title = t.name
            now?.subtitle = [(t.folder as NSString).lastPathComponent, t.format].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        if let i = queue.firstIndex(where: { $0.id == t.id }) { queue[i] = t }
    }

    // MARK: Boucle

    private func tick() {
        let at = ProcessInfo.processInfo.systemUptime, dt = min(1, max(0, at - tickedAt))
        tickedAt = at
        defer { pace(playingNow && NSApp?.occlusionState.contains(.visible) != false ? 0.1 : 0.5) }
        if let w = web {
            if w.playing, duration > 0, clock.time < duration { clock.time = min(duration, clock.time + dt) }
            return
        }
        guard now != nil else { return }
        let vt: VLCTime? = vlc.time
        let ms = Double(vt?.intValue ?? 0)
        if ms > 0 {
            let t = ms / 1000
            if Date() < seekHoldUntil && abs(t - seekTarget) > 0.6 {
                // VLC n'a pas encore rejoint la position demandée : on garde l'affichage là où on a cliqué.
            } else {
                seekHoldUntil = .distantPast
                if time != t { time = t }       // en pause, rien à redessiner
            }
        }
        let cur: VLCMedia? = vlc.media
        let len: VLCTime? = cur?.length
        if let l = len, l.intValue > 0, duration != Double(l.intValue) / 1000 { duration = Double(l.intValue) / 1000 }
        let hv = vlc.hasVideoOut
        if hv != hasVideo { hasVideo = hv }
        let playing = vlc.isPlaying
        if playing { playedAt = at }
        if playing != isPlaying && vlc.state != .opening && vlc.state != .buffering { isPlaying = playing }
        if now?.isLive == true, let media = cur {
            let raw: String? = media.metadata(forKey: VLCMetaInformationNowPlaying)
            let info = raw ?? ""
            if info != liveInfo { liveInfo = info }
        }
        // fin du morceau : silence que personne n'a demandé, après avoir vraiment joué depuis le dernier ordre
        // (juste après un ordre, VLC annonce encore l'état d'avant). Loin de la fin affichée (durée mal estimée
        // d'un MP3), on attend trois battements pour en être sûr.
        let state = vlc.state
        let quiet = !playing && !held && (state == .paused || state == .stopped || state == .ended)
        quietTicks = quiet ? quietTicks + 1 : 0
        let nearEnd = duration > 0 && time >= duration - 2
        // Reprise après une pause dans la dernière seconde : VLC a déjà tout lu, il se remet en pause aussitôt
        // sans jamais « jouer ». Là, un court délai après l'ordre suffit.
        let reachedEnd = quiet && (playedAt > orderedAt ? nearEnd || state == .ended || quietTicks >= 3
                                                        : (nearEnd && at - orderedAt > 0.6) || (state == .ended && at - orderedAt > 2))
        if reachedEnd && !endedHandled {
            endedHandled = true
            if now?.isLive == true { isPlaying = false }
            else if repeatMode == .one, let n = now { start(n.url) }
            else { next() }
        }
    }
}
