import SwiftUI
import AppKit
import AVFoundation

// Listes de morceaux façon collection Rekordbox (Mika, 21 déc.) :
// Aperçu (mini waveform) | Pochette | Titre | Artiste | Album | Genre | BPM | Note | Durée | Clé.
// L'aperçu reste dans les tons de la couleur d'interface et de sa couleur d'accompagnement (AccentTone.partner).

/// Une ligne de liste, quelle que soit la source (bibliothèque de Tuner, playlist Rekordbox, dossier).
struct TrackLine: Identifiable, Hashable {
    let id: String
    var path: String?          // nil = fichier introuvable
    var title: String          // "Artiste - Titre", comme dans le Finder de Mika
    var artist: String
    var album = ""
    var genre = ""
    var bpm: Double = 0
    var key = ""
    var rating = 0
    var duration: Double = 0
    var cues: [RBCue] = []
    var peaks: [Float]?
    var rgb: [UInt8]?
    var trackID: UUID?

    static func == (a: TrackLine, b: TrackLine) -> Bool {
        a.id == b.id && a.path == b.path && a.title == b.title && a.album == b.album && a.genre == b.genre
            && a.bpm == b.bpm && a.key == b.key && a.rating == b.rating && a.duration == b.duration
            && a.peaks?.count == b.peaks?.count && a.rgb?.count == b.rgb?.count
    }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// Morceau de la bibliothèque : infos de Rekordbox quand il y est, sinon grille de Tuner.
    @MainActor init(track t: Track) {
        id = t.id.uuidString
        path = t.path
        title = t.name
        artist = t.artist
        duration = t.duration
        peaks = t.peaks
        rgb = t.rgb
        trackID = t.id
        if let g = t.grid, g.count > 1 { bpm = g[1] }
        if let rb = RekordboxStore.shared.info(forPath: t.path) {
            album = rb.album; genre = rb.genre; key = rb.key; rating = rb.rating
            if rb.bpm > 0 { bpm = rb.bpm }
            cues = rb.cues ?? []
            if artist.isEmpty { artist = rb.artist }
        }
    }

    /// Ligne d'une playlist Rekordbox.
    @MainActor init(rekordbox r: RBRow) {
        id = r.id
        path = r.file
        title = r.info.name
        artist = r.info.artist
        album = r.info.album; genre = r.info.genre; key = r.info.key; rating = r.info.rating
        bpm = r.info.bpm
        duration = r.info.duration
        cues = r.info.cues ?? []
        if let f = r.file, let t = Library.shared.track(atPath: f) {
            peaks = t.peaks; rgb = t.rgb; trackID = t.id
            if duration == 0 { duration = t.duration }
            if bpm == 0, let g = t.grid, g.count > 1 { bpm = g[1] }
        }
    }

    var bpmText: String {
        guard bpm > 0 else { return "" }
        return String(format: "%.2f", bpm)
    }
}

// MARK: - Tableau

struct TrackTable<MenuContent: View>: View {
    let lines: [TrackLine]
    @Binding var selection: Set<String>
    /// Double-clic : la ligne, et l'ordre trié par Mika (nil = ordre de la liste reçue).
    let onOpen: (TrackLine, [TrackLine]?) -> Void
    var onSort: () -> Void = {}
    @ViewBuilder let menu: (Set<String>) -> MenuContent

    @ObservedObject private var meta = TrackMetaStore.shared
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var appearance: Appearance
    @State private var sortOrder = [KeyPathComparator(\TrackLine.title)]
    @State private var sorted = false

    private var resolved: [TrackLine] {
        let filled = lines.map { meta.fill($0) }
        return sorted ? filled.sorted(using: sortOrder) : filled
    }

    var body: some View {
        let rows = resolved
        let playing = player.now?.url.path
        let tone = appearance.key
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Aperçu") { l in
                PreviewCell(line: l, tone: tone).frame(height: 20)
            }
            .width(min: 110, ideal: 170, max: 260)
            TableColumn("") { l in CoverThumb(path: l.path) }
                .width(24)
            TableColumn("Titre", value: \.title) { l in
                Text(l.title).lineLimit(1)
                    .foregroundStyle(l.path == nil ? Theme.muted.opacity(0.5) : (l.path == playing ? Theme.yellow : Theme.label))
                    .strikethrough(l.path == nil, color: Theme.muted.opacity(0.5))
                    .help(l.path ?? "Introuvable")
                    .onAppear { if let p = l.path { meta.request(p) } }
                    .draggable(l.trackID?.uuidString ?? (l.path ?? ""))
            }
            .width(min: 140, ideal: 280)
            TableColumn("Artiste", value: \.artist) { l in cell(l.artist, l, playing) }
                .width(min: 70, ideal: 150)
            TableColumn("Album", value: \.album) { l in cell(l.album, l, playing) }
                .width(min: 60, ideal: 130)
            TableColumn("Genre", value: \.genre) { l in cell(l.genre, l, playing) }
                .width(min: 60, ideal: 110)
            TableColumn("BPM", value: \.bpm) { l in
                cell(l.bpmText, l, playing).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(60)
            TableColumn("Note", value: \.rating) { l in
                Stars(rating: l.rating) { n in
                    guard let p = l.path else { return }
                    let v = n == l.rating ? 0 : n
                    meta.setRating(p, v)
                    RekordboxStore.shared.setRating(forPath: p, v)
                }
            }
            .width(78)
            TableColumn("Durée", value: \.duration) { l in
                cell(l.duration > 0 ? formatTime(l.duration) : "", l, playing).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(54)
            TableColumn("Clé", value: \.key) { l in cell(l.key, l, playing) }
                .width(44)
        }
        .tableStyle(.bordered(alternatesRowBackgrounds: true))
        .font(.system(size: 13))
        .environment(\.defaultMinListRowHeight, 24)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .onChange(of: sortOrder) { _ in
            sorted = true
            onSort()
        }
        .onChange(of: player.shuffle) { on in if on { sorted = false } }   // l'aléatoire reprend l'ordre de lecture
        .contextMenu(forSelectionType: String.self) { ids in
            menu(ids)
        } primaryAction: { ids in
            guard let id = ids.first, let l = rows.first(where: { $0.id == id }) else { return }
            onOpen(l, sorted ? rows : nil)
        }
    }

    private func cell(_ s: String, _ l: TrackLine, _ playing: String?) -> some View {
        Text(s).lineLimit(1).monospacedDigit()
            .foregroundStyle(l.path == nil ? Theme.muted.opacity(0.5) : (l.path == playing ? Theme.yellow : Theme.label.opacity(0.92)))
    }
}

/// Cinq étoiles cliquables (re-cliquer la note en cours l'enlève).
struct Stars: View {
    let rating: Int
    let set: (Int) -> Void
    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { i in
                Image(systemName: i <= rating ? "star.fill" : "star")
                    .font(.system(size: 10))
                    .foregroundStyle(i <= rating ? Theme.label : Theme.muted.opacity(0.55))
                    .contentShape(Rectangle())
                    .onTapGesture { set(i) }
            }
        }
    }
}

// MARK: - Aperçu

/// Mini waveform façon aperçu Rekordbox (barres posées en bas), dans les tons de la couleur de Tuner
/// et de sa couleur d'accompagnement, avec les hot cues en petits drapeaux.
struct PreviewCell: View {
    let line: TrackLine
    let tone: String
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let p = line.peaks, !p.isEmpty, let im = PreviewWave.image(key: line.id, peaks: p, rgb: line.rgb, tone: tone) {
                    Image(decorative: im, scale: 2).resizable().interpolation(.medium)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                if line.duration > 0 {
                    ForEach(Array(line.cues.filter { $0.num >= 0 }.enumerated()), id: \.offset) { _, c in
                        let m = CueMark(id: 0, fraction: 0, num: c.num, loop: c.end != nil)
                        Text(m.letter).font(.system(size: 7, weight: .heavy)).foregroundStyle(.black)
                            .frame(width: 8, height: 8)
                            .background(RoundedRectangle(cornerRadius: 1.5).fill(m.color))
                            .offset(x: min(geo.size.width - 8, max(0, CGFloat(c.t / line.duration) * geo.size.width - 4)), y: 0)
                    }
                }
            }
        }
        .padding(.vertical, 1)
    }
}

enum PreviewWave {
    static let columns = 150
    private static let cache: NSCache<NSString, CGImage> = { let c = NSCache<NSString, CGImage>(); c.countLimit = 4000; return c }()

    static func image(key: String, peaks: [Float], rgb: [UInt8]?, tone: String) -> CGImage? {
        let k = "\(key)|\(tone)|\(peaks.count)|\(rgb?.count ?? 0)" as NSString
        if let im = cache.object(forKey: k) { return im }
        guard let im = render(peaks: peaks, rgb: rgb) else { return nil }
        cache.setObject(im, forKey: k)
        return im
    }

    /// Couleur d'une colonne : graves = ton profond de la couleur, médiums = la couleur, aigus = couleur d'accompagnement.
    static func color(_ t: CGFloat, base: (r: CGFloat, g: CGFloat, b: CGFloat), partner: (r: CGFloat, g: CGFloat, b: CGFloat)) -> (CGFloat, CGFloat, CGFloat) {
        if t < 0.5 {
            let k = 0.55 + t * 0.9        // 0,55 à 1 de la couleur
            return (base.r * k, base.g * k, base.b * k)
        }
        let k = min(1, (t - 0.5) * 2)
        return (base.r + (partner.r - base.r) * k, base.g + (partner.g - base.g) * k, base.b + (partner.b - base.b) * k)
    }

    private static func render(peaks: [Float], rgb: [UInt8]?) -> CGImage? {
        let n = peaks.count, C = columns, W = C * 2, H = 40
        guard n > 0, let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let base = AccentTone.base()
        let pc = NSColor(cgColor: AccentTone.partner())?.usingColorSpace(.sRGB) ?? .white
        let partner = (r: pc.redComponent, g: pc.greenComponent, b: pc.blueComponent)
        let hasRGB = (rgb?.count ?? 0) >= n * 3
        for c in 0..<C {
            let a = c * n / C, b = max(a + 1, (c + 1) * n / C)
            var peak: Float = 0, sum: Float = 0
            var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0
            for i in a..<min(b, n) {
                peak = max(peak, peaks[i]); sum += peaks[i]
                if hasRGB, let x = rgb { r += CGFloat(x[i * 3]); g += CGFloat(x[i * 3 + 1]); bl += CGFloat(x[i * 3 + 2]) }
            }
            let avg = sum / Float(max(1, min(b, n) - a))
            let t: CGFloat = hasRGB ? min(1, (g * 0.5 + bl) / max(1, r + g + bl) * 1.4) : CGFloat(0.3 + peak * 0.5)
            let col = color(t, base: base, partner: partner)
            let h = max(1, CGFloat(peak) * CGFloat(H))
            // contour : la crête, plus sombre ; corps : la moyenne, pleine couleur (relief comme Rekordbox)
            ctx.setFillColor(red: col.0 * 0.6, green: col.1 * 0.6, blue: col.2 * 0.6, alpha: 1)
            ctx.fill(CGRect(x: CGFloat(c * 2), y: 0, width: 2, height: h))
            let hb = max(1, CGFloat(avg) * CGFloat(H) * 0.92)
            ctx.setFillColor(red: col.0, green: col.1, blue: col.2, alpha: 1)
            ctx.fill(CGRect(x: CGFloat(c * 2), y: 0, width: 2, height: hb))
        }
        return ctx.makeImage()
    }
}

// MARK: - Pochette

struct CoverThumb: View {
    let path: String?
    @State private var image: NSImage?
    private static let memory: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 600; return c }()

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2).fill(Theme.card)
            if let image { Image(nsImage: image).resizable().interpolation(.medium).aspectRatio(contentMode: .fill) }
        }
        .frame(width: 20, height: 20)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .task(id: path) {
            guard let path else { image = nil; return }
            if let im = Self.memory.object(forKey: path as NSString) { image = im; return }
            image = nil
            let im: NSImage? = await Task.detached(priority: .utility) {
                let cache = Covers.cacheURL(path)
                var data = try? Data(contentsOf: cache)
                if data == nil, FileManager.default.fileExists(atPath: path) {
                    data = await Covers.find(path: path, artist: "", title: "", online: false)
                }
                guard let data, let full = NSImage(data: data) else { return nil }
                let small = NSImage(size: NSSize(width: 40, height: 40))
                small.lockFocus()
                full.draw(in: NSRect(x: 0, y: 0, width: 40, height: 40))
                small.unlockFocus()
                return small
            }.value
            if let im { Self.memory.setObject(im, forKey: path as NSString) }
            if !Task.isCancelled { image = im }
        }
    }
}

// MARK: - Infos lues dans les tags (album, genre, tonalité) et notes de Mika

@MainActor
final class TrackMetaStore: ObservableObject {
    static let shared = TrackMetaStore()
    struct Entry: Codable { var album = ""; var genre = ""; var key = ""; var rating: Int?; var read = false }

    @Published private(set) var tick = 0
    private var map: [String: Entry] = [:]
    private var queue: [String] = []
    private var queued = Set<String>()
    private var running = false
    private var saveGen = 0
    private var publishPending = false

    private let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tuner", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("meta.json")
    }()

    init() {
        if let d = try? Data(contentsOf: url), let m = try? JSONDecoder().decode([String: Entry].self, from: d) { map = m }
    }

    /// Complète les cases vides d'une ligne (tags du fichier, tonalité de MM-DECKS) et applique la note de Mika.
    func fill(_ l: TrackLine) -> TrackLine {
        guard let p = l.path else { return l }
        var o = l
        if let e = map[p] {
            if o.album.isEmpty { o.album = e.album }
            if o.genre.isEmpty { o.genre = e.genre }
            if o.key.isEmpty { o.key = e.key }
            if let r = e.rating { o.rating = r }
        }
        if o.key.isEmpty, let d = DeckAnalysisCache.shared.entry(p), !d.key.isEmpty { o.key = d.key }
        return o
    }

    func setRating(_ path: String, _ r: Int) {
        var e = map[path] ?? Entry()
        e.rating = r
        map[path] = e
        tick += 1
        scheduleSave()
    }

    /// Lit les tags d'un fichier quand sa ligne s'affiche (jamais toute la bibliothèque d'avance : fichiers Drive).
    func request(_ path: String) {
        if map[path]?.read == true || queued.contains(path) { return }
        if RekordboxStore.shared.info(forPath: path) != nil { return }   // Rekordbox connaît déjà ses infos
        queued.insert(path)
        queue.append(path)
        pump()
    }

    private func pump() {
        guard !running, !queue.isEmpty, !BackgroundWork.paused else { return }
        running = true
        let batch = Array(queue.suffix(12)).reversed()   // les dernières lignes affichées d'abord
        queue.removeLast(min(12, queue.count))
        Task.detached(priority: .utility) {
            var out: [(String, Entry)] = []
            for p in batch { out.append((p, await TrackMetaStore.read(p))) }
            await MainActor.run {
                for (p, e) in out {
                    var x = self.map[p] ?? Entry()
                    x.album = e.album; x.genre = e.genre; x.key = e.key; x.read = true
                    self.map[p] = x
                    self.queued.remove(p)
                }
                self.running = false
                self.schedulePublish()
                self.scheduleSave()
                self.pump()
            }
        }
    }

    nonisolated static func read(_ path: String) async -> Entry {
        var e = Entry(read: true)
        guard FileManager.default.fileExists(atPath: path) else { return e }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        var items: [AVMetadataItem] = []
        if let m = try? await asset.load(.metadata) { items += m }
        if let c = try? await asset.load(.commonMetadata) { items += c }
        for it in items {
            let id = it.identifier?.rawValue ?? ""
            guard let v = try? await it.load(.stringValue) else { continue }
            let s = v.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty else { continue }
            if e.album.isEmpty, it.commonKey == .commonKeyAlbumName || id.hasSuffix("TALB") || id.hasSuffix("©alb") { e.album = s }
            if e.genre.isEmpty, id.hasSuffix("TCON") || id.hasSuffix("©gen") || id.hasSuffix("gnre") || id.lowercased().hasSuffix("genre") {
                // "(18)Techno" -> "Techno" ; un simple numéro ID3 est laissé de côté
                let g = s.replacingOccurrences(of: #"^\(\d+\)"#, with: "", options: .regularExpression)
                if !g.isEmpty, Int(g) == nil { e.genre = g }
            }
            if e.key.isEmpty, id.hasSuffix("TKEY") || id.lowercased().hasSuffix("initialkey") { e.key = s }
        }
        return e
    }

    private func schedulePublish() {
        guard !publishPending else { return }
        publishPending = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            self.publishPending = false
            self.tick += 1
        }
    }

    private func scheduleSave() {
        saveGen += 1
        let gen = saveGen
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard gen == self.saveGen else { return }
            let m = self.map, u = self.url
            DispatchQueue.global(qos: .utility).async { if let d = try? JSONEncoder().encode(m) { try? d.write(to: u, options: .atomic) } }
        }
    }
}
