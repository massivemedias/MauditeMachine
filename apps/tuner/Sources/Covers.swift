import SwiftUI
import AppKit
import AVFoundation

/// Pochettes carrées : celle des tags du fichier, sinon trouvée sur Internet (Deezer, puis iTunes)
/// et écrite dans les tags du morceau (MP3, AIFF, WAV). Scan de toute la bibliothèque en tâche de fond.
@MainActor
final class Covers: ObservableObject {
    static let shared = Covers()

    @Published var current: NSImage?
    @Published var currentPath: String?
    @Published var scanning = false
    @Published var scanDone = 0
    @Published var scanTotal = 0
    @Published var written = 0

    private var done: Set<String> = []
    private let memory: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 40; return c }()

    private static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tuner/covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private static var doneURL: URL { dir.appendingPathComponent("done.json") }

    init() {
        if let d = try? Data(contentsOf: Self.doneURL), let s = try? JSONDecoder().decode([String].self, from: d) { done = Set(s) }
    }

    nonisolated static func key(_ path: String) -> String {
        var h: UInt64 = 1469598103934665603
        for b in path.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return String(h, radix: 16)
    }
    nonisolated static func cacheURL(_ path: String) -> URL { dir.appendingPathComponent(key(path) + ".jpg") }

    // MARK: Morceau en cours

    func show(path: String?, artist: String, title: String) {
        currentPath = path
        guard let path else { current = nil; return }
        if let im = memory.object(forKey: path as NSString) { current = im; return }
        current = nil
        Task.detached(priority: .userInitiated) {
            let data = await Covers.find(path: path, artist: artist, title: title, online: true)
            await MainActor.run {
                guard let data, let im = NSImage(data: data) else { return }
                self.memory.setObject(im, forKey: path as NSString)
                if self.currentPath == path { self.current = im }
            }
        }
    }

    // MARK: Gros scan

    func startScan(delay: Double = 6) {
        guard !scanning else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            var items: [(String, String, String)] = []
            var seen = Set<String>()
            for t in Library.shared.audioTracks where !done.contains(t.path) && seen.insert(t.path).inserted {
                items.append((t.path, t.artist, t.title))
            }
            let rb = RekordboxStore.shared
            while !rb.ready { try? await Task.sleep(nanoseconds: 500_000_000) }   // fichiers cherchés en fond
            for p in rb.data.playlists {
                for r in rb.rows(p) {
                    if let f = r.file, !done.contains(f), seen.insert(f).inserted { items.append((f, r.info.artist, r.info.title)) }
                }
            }
            guard !items.isEmpty else { return }
            scanning = true; scanTotal = items.count; scanDone = 0
            Task.detached(priority: .background) {
                for (path, artist, title) in items {
                    while await MainActor.run(body: { BackgroundWork.holding }) {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                    }
                    let playing = await MainActor.run { Player.shared.now?.url.path == path }
                    if !playing {
                        _ = await Covers.find(path: path, artist: artist, title: title, online: true)
                    }
                    await MainActor.run {
                        self.scanDone += 1
                        if !playing { self.done.insert(path) }
                        if self.scanDone % 25 == 0 { self.saveDone() }
                    }
                }
                await MainActor.run { self.scanning = false; self.saveDone() }
            }
        }
    }

    private func saveDone() {
        let list = Array(done), url = Self.doneURL
        Disk.queue.async { Disk.save(list, to: url) }
    }

    // MARK: Recherche

    /// Cache, puis tags du fichier, puis Internet (et écriture dans les tags).
    nonisolated static func find(path: String, artist: String, title: String, online: Bool) async -> Data? {
        let cache = cacheURL(path)
        if let d = try? Data(contentsOf: cache) { return d }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        if let d = await embedded(url) {
            let small = square(d, side: 600) ?? d
            try? small.write(to: cache, options: .atomic)
            return small
        }
        guard online else { return nil }
        var a = artist, t = title
        if a.isEmpty || t.isEmpty {
            let s = Track.split(url.deletingPathExtension().lastPathComponent)
            if a.isEmpty { a = s.artist }
            if t.isEmpty { t = s.title }
        }
        if t.contains(" - "), let r = t.range(of: " - ") { if a.isEmpty { a = String(t[..<r.lowerBound]) }; t = String(t[r.upperBound...]) }
        t = cleanMix(t)
        guard !t.isEmpty else { return nil }
        var found = await deezer(artist: a, title: t)
        if found == nil { found = await itunes(artist: a, title: t) }
        guard let raw = found, let jpg = square(raw, side: 600) else { return nil }
        try? jpg.write(to: cache, options: .atomic)
        if TagWriter.write(cover: jpg, to: url) {
            await MainActor.run { Covers.shared.written += 1 }
        }
        return jpg
    }

    nonisolated static func embedded(_ url: URL) async -> Data? {
        let asset = AVURLAsset(url: url)
        var items: [AVMetadataItem] = []
        if let c = try? await asset.load(.commonMetadata) { items += c }
        if items.isEmpty, let m = try? await asset.load(.metadata) { items += m }
        for it in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork) {
            if let d = try? await it.load(.dataValue), d.count > 100 { return d }
        }
        for it in items where it.commonKey == .commonKeyArtwork {
            if let d = try? await it.load(.dataValue), d.count > 100 { return d }
        }
        return nil
    }

    // MARK: Internet

    nonisolated static func simple(_ s: String) -> String {
        let f = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return String(f.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
    /// Titre sans les parenthèses (remix, feat.) : pour comparer le cœur du titre.
    nonisolated static func core(_ s: String) -> String {
        var o = s
        while let r = o.range(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, options: .regularExpression) { o.removeSubrange(r) }
        return simple(o)
    }
    nonisolated static func firstArtist(_ a: String) -> String {
        let sep = a.components(separatedBy: CharacterSet(charactersIn: ",&")).first ?? a
        return simple(sep.replacingOccurrences(of: " feat. ", with: ",").components(separatedBy: ",").first ?? sep)
    }
    nonisolated static func matches(_ a: String, _ t: String, gotArtist: String, gotTitle: String) -> Bool {
        let fa = firstArtist(a), ct = core(t)
        let ga = simple(gotArtist), gt = core(gotTitle)
        let artistOK = fa.isEmpty || ga.contains(fa) || fa.contains(ga)
        let titleOK = !ct.isEmpty && (gt.contains(ct) || ct.contains(gt)) && !gt.isEmpty
        return artistOK && titleOK
    }

    nonisolated static func get(_ s: String) async -> Data? {
        guard let u = URL(string: s) else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 12)
        req.setValue("Tuner", forHTTPHeaderField: "User-Agent")
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }

    nonisolated static func deezer(artist: String, title: String) async -> Data? {
        try? await Task.sleep(nanoseconds: 150_000_000)   // 50 requêtes / 5 s chez Deezer
        let q = "\(artist) \(core(title).isEmpty ? title : title.replacingOccurrences(of: #"\s*\([^\)]*\)"#, with: "", options: .regularExpression))"
        guard let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let d = await get("https://api.deezer.com/search?limit=10&q=\(enc)"),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let list = obj["data"] as? [[String: Any]] else { return nil }
        for it in list {
            let ga = (it["artist"] as? [String: Any])?["name"] as? String ?? ""
            let gt = it["title"] as? String ?? ""
            guard matches(artist, title, gotArtist: ga, gotTitle: gt),
                  let cover = (it["album"] as? [String: Any])?["cover_xl"] as? String, !cover.isEmpty else { continue }
            if let img = await get(cover) { return img }
        }
        return nil
    }

    nonisolated static func itunes(artist: String, title: String) async -> Data? {
        try? await Task.sleep(nanoseconds: 3_000_000_000)  // iTunes : environ 20 requêtes par minute
        let q = "\(artist) \(title)"
        guard let enc = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let d = await get("https://itunes.apple.com/search?media=music&entity=song&limit=10&term=\(enc)"),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let list = obj["results"] as? [[String: Any]] else { return nil }
        for it in list {
            guard matches(artist, title, gotArtist: it["artistName"] as? String ?? "", gotTitle: it["trackName"] as? String ?? ""),
                  let art = it["artworkUrl100"] as? String else { continue }
            if let img = await get(art.replacingOccurrences(of: "100x100bb", with: "1000x1000bb")) { return img }
        }
        return nil
    }

    /// Recadre au carré, 600 px, JPEG.
    nonisolated static func square(_ data: Data, side: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = img.width, h = img.height, m = min(w, h)
        guard m > 0, let crop = img.cropping(to: CGRect(x: (w - m) / 2, y: (h - m) / 2, width: m, height: m)),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let out = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: 0.86])
    }
}

/// La pochette carrée de la barre du bas.
struct CoverSquare: View {
    @ObservedObject var covers = Covers.shared
    var side: CGFloat = 50
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.85))
            if let im = covers.current {
                Image(nsImage: im).resizable().interpolation(.high).scaledToFill()
            } else {
                FAGlyph(code: FAI.music, size: 18).foregroundStyle(Theme.muted)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

