import SwiftUI
import AppKit
import AVFoundation

// Listes de morceaux façon collection Rekordbox (Mika, 21 déc.) :
// Pochette | Aperçu (mini waveform, clic = écoute rapide) | Titre | Genre | BPM | Note | Durée | Clé (Camelot : 8A, 11B...).
// Mika (21 déc.) : pas d'Artiste ni d'Album, note en simple texte (les 5 étoiles cliquables ramaient).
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
        key = t.key ?? ""
        if let rb = RekordboxStore.shared.info(forPath: t.path) {
            album = rb.album; genre = rb.genre; rating = rb.rating
            if !rb.key.isEmpty { key = rb.key }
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
            if key.isEmpty, let k = t.key { key = k }
        }
    }

    /// Tri des clés dans l'ordre de la roue Camelot : 1A, 1B, 2A... 12B (sans clé à la fin).
    var keyOrder: Int {
        guard let n = Int(key.dropLast()) else { return 99 }
        return n * 2 + (key.hasSuffix("B") ? 1 : 0)
    }
    var stars: String { rating > 0 ? String(repeating: "★", count: min(5, rating)) : "" }

    var bpmText: String {
        guard bpm > 0 else { return "" }
        return String(format: "%.2f", bpm)
    }
}

// MARK: - Tableau

/// Décide quand la liste repart d'un tableau neuf. SwiftUI applique un nouvel ordre ligne par ligne : mélanger, trier
/// ou changer de dossier avec des milliers de morceaux figeait Tuner plus d'une minute (22 déc., 64 s mesurées).
/// Un petit changement (morceau ajouté ou retiré) garde le tableau, donc la position de défilement.
@MainActor
final class TableEpoch {
    private var ids: [String] = []
    private var value = 0
    static let limit = 60

    func version(for rows: [TrackLine]) -> Int {
        let old = ids, n = rows.count, m = min(old.count, n)
        var a = 0
        while a < m, old[a] == rows[a].id { a += 1 }
        if a == n, a == old.count { return value }          // rien n'a bougé
        var b = 0
        while b < m - a, old[old.count - 1 - b] == rows[n - 1 - b].id { b += 1 }
        if max(old.count, n) - a - b > Self.limit { value += 1 }
        ids = rows.map(\.id)
        return value
    }
}

struct TrackTable<MenuContent: View>: View {
    let lines: [TrackLine]
    @Binding var selection: Set<String>
    /// Double-clic : la ligne, et l'ordre trié par Mika (nil = ordre de la liste reçue).
    let onOpen: (TrackLine, [TrackLine]?) -> Void
    var onSort: () -> Void = {}
    /// Clé des données (bibliothèque, recherche, aléatoire) : même clé = lignes déjà prêtes, rien n'est refait
    /// quand on sélectionne une ligne ou que le morceau en cours change.
    var dataKey: String? = nil
    @ViewBuilder let menu: (Set<String>) -> MenuContent

    @ObservedObject private var meta = TrackMetaStore.shared
    private var player: Player { Player.shared }
    /// Seulement le morceau en cours et l'aléatoire : le volume, le temps ou la pause ne redessinent pas la liste.
    @ObservedObject private var nowState = NowState.shared
    @EnvironmentObject private var appearance: Appearance
    @Environment(\.openWindow) private var openWindow
    @State private var sortOrder = [KeyPathComparator(\TrackLine.title)]
    @State private var sorted = false

    @State private var memo = LineMemo()
    @State private var epoch = TableEpoch()

    private var resolved: [TrackLine] {
        guard let k = dataKey else { return compute() }
        let full = "\(k)|\(meta.tick)|\(sorted)|\(sortOrder)"
        if memo.key == full { return memo.rows }
        let r = compute()
        memo.key = full; memo.rows = r
        return r
    }
    private func compute() -> [TrackLine] {
        let filled = lines.map { meta.fill($0) }
        return sorted ? filled.sorted(using: sortOrder) : filled
    }

    var body: some View {
        let rows = resolved
        let version = epoch.version(for: rows)
        let playing = player.now?.url.path
        let tone = appearance.key
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            // pochettes tout à gauche (Mika, 21 déc.)
            TableColumn("") { l in CoverThumb(path: l.path) }
                .width(24)
            TableColumn("Aperçu") { l in
                PreviewCell(line: l, tone: tone) { f in preview(l, f, rows) }.frame(height: 20)
            }
            .width(min: 110, ideal: 170, max: 260)
            TableColumn("Titre", value: \.title) { l in
                TitleCell(line: l, color: l.path == nil ? Theme.muted.opacity(0.5) : (l.path == playing ? Theme.yellow : Theme.label))
                    .help(l.path ?? "Introuvable")
                    .onAppear { if let p = l.path { meta.request(p) } }
                    .draggable(l.trackID?.uuidString ?? (l.path ?? ""))
            }
            .width(min: 160, ideal: 420)
            TableColumn("Genre", value: \.genre) { l in cell(l.genre, l, playing) }
                .width(min: 60, ideal: 110)
            TableColumn("BPM", value: \.bpm) { l in
                cell(l.bpmText, l, playing).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(60)
            TableColumn("Note", value: \.rating) { l in
                StarCell(rating: l.rating) { n in rate([l.id], n == l.rating ? 0 : n, rows) }
            }
            .width(78)
            TableColumn("Durée", value: \.duration) { l in
                cell(l.duration > 0 ? formatTime(l.duration) : "", l, playing).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(54)
            TableColumn("Clé", value: \.keyOrder) { l in cell(l.key, l, playing) }
                .width(44)
        }
        // gros changement d'ordre ou de liste = tableau neuf. Posé avant les autres modificateurs :
        // les onChange plus bas doivent survivre au changement de tableau
        .id(version)
        .tableStyle(.bordered(alternatesRowBackgrounds: true))
        .font(.jak(13))
        .environment(\.defaultMinListRowHeight, 24)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .onChange(of: sortOrder) { _ in
            sorted = true
            onSort()
        }
        .onChange(of: player.shuffle) { on in if on { sorted = false } }
        // touches 1 à 5 (0 = aucune) : notent les morceaux sélectionnés quand la liste a le focus
        .onAppear { RatingKeys.shared.handler = { n in rate(selection, n, rows); return !selection.isEmpty } }
        .onChange(of: selection) { _ in RatingKeys.shared.handler = { n in rate(selection, n, rows); return !selection.isEmpty } }   // l'aléatoire reprend l'ordre de lecture
        .contextMenu(forSelectionType: String.self) { ids in
            // Mika (21 déc.) : les infos du morceau au clic droit, plus dans le menu hamburger
            if let id = ids.first, let l = rows.first(where: { $0.id == id }), let p = l.path {
                Button("Infos du morceau") {
                    InfoTarget.shared.title = l.title
                    InfoTarget.shared.path = p
                    openWindow(id: "info")
                }
                Divider()
            }
            menu(ids)
            if let id = ids.first, let l = rows.first(where: { $0.id == id }) {
                let names = ArtistNames.split(ArtistNames.splitName(l.title, artist: l.artist).artist)
                if !names.isEmpty {
                    Divider()
                    ForEach(names, id: \.self) { n in Button("Voir l'artiste \(n)") { Nav.shared.openArtist(n) } }
                }
            }
            Divider()
            Menu("Note") {
                ForEach((0...5).reversed(), id: \.self) { n in
                    Button(n == 0 ? "Aucune" : String(repeating: "★", count: n)) { rate(ids, n, rows) }
                }
            }
        } primaryAction: { ids in
            guard let id = ids.first, let l = rows.first(where: { $0.id == id }) else { return }
            onOpen(l, sorted ? rows : nil)
        }
    }

    /// Clic sur l'aperçu = écoute rapide (Mika, 21 déc.) : lance le morceau à l'endroit cliqué.
    private func preview(_ l: TrackLine, _ f: Double, _ rows: [TrackLine]) {
        guard let p = l.path else { return }
        if player.now?.url.path != p || player.web != nil { onOpen(l, sorted ? rows : nil) }
        player.seekWhenReady(path: p, fraction: f)
    }

    /// Note de Mika (clic droit > Note), gardée dans Tuner et reprise dans Rekordbox.
    private func rate(_ ids: Set<String>, _ n: Int, _ rows: [TrackLine]) {
        for l in rows where ids.contains(l.id) {
            guard let p = l.path else { continue }
            meta.setRating(p, n)
            RekordboxStore.shared.setRating(forPath: p, n)
        }
    }

    private func cell(_ s: String, _ l: TrackLine, _ playing: String?) -> some View {
        Text(s).lineLimit(1).monospacedDigit()
            .foregroundStyle(l.path == nil ? Theme.muted.opacity(0.5) : (l.path == playing ? Theme.yellow : Theme.label.opacity(0.92)))
    }
}

/// Titre "Artiste - Titre" en texte simple.
struct TitleCell: View {
    let line: TrackLine
    let color: Color
    var body: some View {
        // Mika (21 déc.) : pas de liens d'artistes dans les listes, texte simple (clic droit > Voir l'artiste)
        Text(line.title).lineLimit(1).foregroundStyle(color)
            .strikethrough(line.path == nil, color: Theme.muted.opacity(0.5))
    }
}

// MARK: - Aperçu

/// Mini waveform façon aperçu Rekordbox (barres posées en bas), dans les tons de la couleur de Tuner
/// et de sa couleur d'accompagnement, avec les hot cues en petits drapeaux.
struct PreviewCell: View {
    let line: TrackLine
    let tone: String
    var onClick: ((Double) -> Void)? = nil
    @State private var hover = false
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
                        Text(m.letter).font(.jak(7, .heavy)).foregroundStyle(.black)
                            .frame(width: 8, height: 8)
                            .background(RoundedRectangle(cornerRadius: 1.5).fill(m.color))
                            .offset(x: min(geo.size.width - 8, max(0, CGFloat(c.t / line.duration) * geo.size.width - 4)), y: 0)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                guard let onClick, line.path != nil else { return }
                onClick(max(0, min(0.995, Double(v.location.x / max(1, geo.size.width)))))
            })
        }
        .padding(.vertical, 1)
        .brightness(hover && onClick != nil && line.path != nil ? 0.12 : 0)
        .onHover { h in
            hover = h
            guard onClick != nil, line.path != nil else { return }
            if h { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .help(line.path == nil ? "" : "Clic : écouter à partir d'ici")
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
    /// Morceaux sans pochette : le fichier n'est pas relu à chaque fois que la ligne repasse à l'écran (5 minutes).
    private static var missing: [String: Date] = [:]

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
            let tags = Self.missing[path].map { Date().timeIntervalSince($0) > 300 } ?? true
            let small: CGImage? = await Task.detached(priority: .utility) {
                var data = try? Data(contentsOf: Covers.cacheURL(path))
                if data == nil, tags { data = await Covers.find(path: path, artist: "", title: "", online: false) }
                guard let data, let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(src, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: 80] as CFDictionary)
            }.value
            let im = small.map { NSImage(cgImage: $0, size: NSSize(width: 40, height: 40)) }
            if let im { Self.memory.setObject(im, forKey: path as NSString); Self.missing[path] = nil } else if tags { Self.missing[path] = Date() }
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
    private var saveGen = 0, dirty = false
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
        var o = l
        guard let p = l.path else { o.key = Camelot.of(o.key); return o }
        if let e = map[p] {
            if o.album.isEmpty { o.album = e.album }
            if o.genre.isEmpty { o.genre = e.genre }
            if let r = e.rating { o.rating = r }
        }
        if o.key.isEmpty, let d = DeckAnalysisCache.shared.entry(p), !d.key.isEmpty { o.key = d.key }
        if o.key.isEmpty, let e = map[p] { o.key = e.key }    // tags du fichier en dernier recours
        o.key = Camelot.of(o.key)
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
        dirty = true
        let gen = saveGen
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard gen == self.saveGen else { return }
            let m = self.map, u = self.url
            self.dirty = false
            Disk.queue.async { Disk.save(m, to: u) }
        }
    }
    /// En quittant : une note mise à l'instant n'est pas perdue.
    func saveIfPending() {
        guard dirty else { return }
        dirty = false; saveGen += 1
        let m = map, u = url
        Disk.queue.async { Disk.save(m, to: u) }
    }
}

// MARK: - Clés en notation Camelot

/// Toutes les clés en Camelot (8A, 11B...), comme Mika les lit : "Am", "F#m", "Bbmaj", "A minor",
/// Open Key ("1m", "6d") ou déjà Camelot. Inconnu = vide.
enum Camelot {
    private static var cache: [String: String] = [:]
    private static let lock = NSLock()

    static func of(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return "" }
        lock.lock(); defer { lock.unlock() }
        if let c = cache[s] { return c }
        let c = convert(s)
        cache[s] = c
        return c
    }

    private static func convert(_ s: String) -> String {
        let u = s.uppercased().replacingOccurrences(of: " ", with: "")
        // déjà Camelot (8A) ou Open Key (1M / 6D)
        if let last = u.last, let n = Int(u.dropLast()), (1...12).contains(n) {
            if last == "A" || last == "B" { return "\(n)\(last)" }
            if last == "M" || last == "D" { return "\(((n - 1 + 7) % 12) + 1)\(last == "M" ? "A" : "B")" }
        }
        // notation musicale : note, altération, mode
        let notes: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
        var chars = Array(s.replacingOccurrences(of: " ", with: ""))
        guard let first = chars.first, let base = notes[Character(first.uppercased())] else { return "" }
        chars.removeFirst()
        var pc = base
        if let a = chars.first {
            if a == "#" || a == "♯" { pc += 1; chars.removeFirst() }
            else if a == "b" || a == "♭" { pc -= 1; chars.removeFirst() }
        }
        pc = (pc + 12) % 12
        let rest = String(chars).lowercased()
        let minor = rest.hasPrefix("m") && !rest.hasPrefix("maj")
        return minor ? "\(DeckAnalysis.minorCamelot[pc])A" : "\(DeckAnalysis.majorCamelot[pc])B"
    }
}

// MARK: - Note en étoiles

/// Cinq étoiles dans un seul texte (léger), toute la cellule est cliquable : l'étoile visée selon la position du clic.
/// Re-cliquer la note en cours l'enlève.
struct StarCell: View {
    let rating: Int
    let set: (Int) -> Void
    static let size: CGFloat = 12
    static let step: CGFloat = 13     // largeur d'une étoile, espacement compris

    var body: some View {
        let r = max(0, min(5, rating))
        (Text(String(repeating: "★", count: r)).foregroundColor(Theme.label)
         + Text(String(repeating: "★", count: 5 - r)).foregroundColor(Theme.muted.opacity(0.28)))
            .font(.system(size: Self.size))
            .kerning(Self.step - Self.size)
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { e in
                set(max(1, min(5, Int(e.location.x / Self.step) + 1)))
            })
            .help("Clic = note, touches 1 à 5 (0 = aucune) sur la sélection")
    }
}

/// Touches 0 à 5 sur la liste qui a le focus : notent la sélection (comme Rekordbox).
@MainActor
final class RatingKeys {
    static let shared = RatingKeys()
    var handler: ((Int) -> Bool)?
    private var monitor: Any?

    init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  let c = e.charactersIgnoringModifiers, c.count == 1, let n = Int(c), (0...5).contains(n),
                  NSApp.keyWindow?.firstResponder is NSTableView,
                  let h = RatingKeys.shared.handler else { return e }
            return h(n) ? nil : e
        }
    }
}

/// Cache de lignes gardé par une vue (classe : le remplir ne redessine rien).
final class LineMemo {
    var key = ""
    var rows: [TrackLine] = []
    var tracks: [Track] = []
}
