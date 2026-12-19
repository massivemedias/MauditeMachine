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
    private var memory: [String: NSImage] = [:]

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
        if let im = memory[path] { current = im; return }
        current = nil
        Task.detached(priority: .userInitiated) {
            let data = await Covers.find(path: path, artist: artist, title: title, online: true)
            await MainActor.run {
                guard let data, let im = NSImage(data: data) else { return }
                self.memory[path] = im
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
            for p in rb.data.playlists {
                for r in rb.rows(p) {
                    if let f = r.file, !done.contains(f), seen.insert(f).inserted { items.append((f, r.info.artist, r.info.title)) }
                }
            }
            guard !items.isEmpty else { return }
            scanning = true; scanTotal = items.count; scanDone = 0
            Task.detached(priority: .background) {
                for (path, artist, title) in items {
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
        DispatchQueue.global(qos: .utility).async {
            if let d = try? JSONEncoder().encode(list) { try? d.write(to: url, options: .atomic) }
        }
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

// MARK: - Écriture de la pochette dans les tags (ID3 : MP3, AIFF, WAV)

enum TagWriter {
    /// Écrit la pochette ; garde l'original en secours tant que le fichier écrit n'est pas vérifié.
    static func write(cover jpg: Data, to url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".tuner-\(UUID().uuidString).\(ext)")
        let ok: Bool
        switch ext {
        case "mp3": ok = writeMP3(url, tmp, jpg)
        case "aif", "aiff": ok = writeIFF(url, tmp, jpg, big: true)
        case "wav": ok = writeIFF(url, tmp, jpg, big: false)
        default: ok = false
        }
        guard ok else { try? fm.removeItem(at: tmp); return false }
        // vérification : le fichier écrit doit se lire, avoir la même durée et la pochette
        let before = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.processingFormat.sampleRate } ?? -1
        let after = (try? AVAudioFile(forReading: tmp)).map { Double($0.length) / $0.processingFormat.sampleRate } ?? -2
        guard before > 0, abs(before - after) < 0.5 else { try? fm.removeItem(at: tmp); return false }
        do {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
            return true
        } catch {
            try? fm.removeItem(at: tmp)
            return false
        }
    }

    // ID3

    static func syncsafe(_ n: Int) -> [UInt8] { [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)] }
    static func be32(_ n: Int) -> [UInt8] { [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)] }
    static func le32(_ n: Int) -> [UInt8] { [UInt8(n & 0xFF), UInt8((n >> 8) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 24) & 0xFF)] }
    static func readSyncsafe(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) << 21 | Int(b[i + 1]) << 14 | Int(b[i + 2]) << 7 | Int(b[i + 3]) }
    static func readBE(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }

    static func apic(_ jpg: Data, version: UInt8) -> [UInt8] {
        var body: [UInt8] = [0x00] + Array("image/jpeg".utf8) + [0x00, 0x03, 0x00]
        body += [UInt8](jpg)
        let size = version == 4 ? syncsafe(body.count) : be32(body.count)
        return Array("APIC".utf8) + size + [0x00, 0x00] + body
    }

    /// Un tag ID3 complet avec la pochette, en gardant les autres frames du tag existant.
    /// nil si le tag existant est d'un genre qu'on ne sait pas réécrire sans risque.
    static func tag(merging old: [UInt8]?, jpg: Data) -> [UInt8]? {
        var version: UInt8 = 3
        var frames: [UInt8] = []
        if let b = old, b.count >= 10, b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 {
            version = b[3]
            let flags = b[5]
            guard version == 3 || version == 4, flags & 0xC0 == 0 else { return nil }   // désynchronisation / en-tête étendu
            let end = min(b.count, 10 + readSyncsafe(b, 6))
            var p = 10
            while p + 10 <= end {
                if b[p] == 0 { break }
                let size = version == 4 ? readSyncsafe(b, p + 4) : readBE(b, p + 4)
                guard size >= 0, p + 10 + size <= end else { return nil }
                let id = String(bytes: b[p..<p + 4], encoding: .ascii) ?? ""
                if id != "APIC" { frames += b[p..<p + 10 + size] }
                p += 10 + size
            }
        }
        frames += apic(jpg, version: version)
        let padding = [UInt8](repeating: 0, count: 1024)
        return Array("ID3".utf8) + [version, 0x00, 0x00] + syncsafe(frames.count + padding.count) + frames + padding
    }

    static func copy(_ src: FileHandle, from: UInt64, length: UInt64?, to out: FileHandle) throws {
        try src.seek(toOffset: from)
        var left = length ?? UInt64.max
        while left > 0 {
            let n = Int(min(left, 4 << 20))
            guard let d = try src.read(upToCount: n), !d.isEmpty else { break }
            out.write(d)
            if length != nil { left -= UInt64(d.count) }
        }
    }

    static func writeMP3(_ url: URL, _ tmp: URL, _ jpg: Data) -> Bool {
        guard let src = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? src.close() }
        guard let head = try? src.read(upToCount: 10), head.count == 10 else { return false }
        let h = [UInt8](head)
        var old: [UInt8]? = nil
        var audioStart: UInt64 = 0
        if h[0] == 0x49, h[1] == 0x44, h[2] == 0x33 {
            let size = readSyncsafe(h, 6)
            let footer = (h[5] & 0x10) != 0 ? 10 : 0
            try? src.seek(toOffset: 0)
            guard let all = try? src.read(upToCount: 10 + size), all.count == 10 + size else { return false }
            old = [UInt8](all)
            audioStart = UInt64(10 + size + footer)
        }
        guard let tag = tag(merging: old, jpg: jpg) else { return false }
        guard FileManager.default.createFile(atPath: tmp.path, contents: Data(tag)),
              let out = try? FileHandle(forWritingTo: tmp) else { return false }
        defer { try? out.close() }
        do {
            try out.seekToEnd()
            try copy(src, from: audioStart, length: nil, to: out)
            return true
        } catch { return false }
    }

    /// AIFF (FORM, gros-boutiste) et WAV (RIFF, petit-boutiste) : chunk "ID3 " / "id3 " remplacé ou ajouté.
    static func writeIFF(_ url: URL, _ tmp: URL, _ jpg: Data, big: Bool) -> Bool {
        guard let src = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? src.close() }
        guard let head = try? src.read(upToCount: 12), head.count == 12 else { return false }
        let h = [UInt8](head)
        let magic = String(bytes: h[0..<4], encoding: .ascii)
        guard magic == (big ? "FORM" : "RIFF") else { return false }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
        var chunks: [(id: String, off: UInt64, size: UInt64)] = []
        var p: UInt64 = 12
        var old: [UInt8]? = nil
        while p + 8 <= fileSize {
            try? src.seek(toOffset: p)
            guard let ch = try? src.read(upToCount: 8), ch.count == 8 else { break }
            let c = [UInt8](ch)
            let id = String(bytes: c[0..<4], encoding: .ascii) ?? "????"
            let size = UInt64(big ? readBE(c, 4) : (Int(c[4]) | Int(c[5]) << 8 | Int(c[6]) << 16 | Int(c[7]) << 24))
            if id.lowercased() == "id3 " {
                if old == nil, size < 50_000_000, let d = try? src.read(upToCount: Int(size)) { old = [UInt8](d) }
            } else {
                chunks.append((id, p, size))
            }
            p += 8 + size + (size & 1)
        }
        guard !chunks.isEmpty, let tag = tag(merging: old, jpg: jpg) else { return false }
        var tagChunk = Array((big ? "ID3 " : "id3 ").utf8) + (big ? be32(tag.count) : le32(tag.count)) + tag
        if tag.count & 1 == 1 { tagChunk.append(0) }
        var body: UInt64 = 4   // "AIFF" / "WAVE"
        for c in chunks { body += 8 + c.size + (c.size & 1) }
        body += UInt64(tagChunk.count)
        guard body < UInt64(UInt32.max) else { return false }
        var header = Array(h[0..<4]) + (big ? be32(Int(body)) : le32(Int(body))) + Array(h[8..<12])
        guard FileManager.default.createFile(atPath: tmp.path, contents: Data(header)),
              let out = try? FileHandle(forWritingTo: tmp) else { return false }
        header = []
        defer { try? out.close() }
        do {
            try out.seekToEnd()
            for c in chunks {
                let len = 8 + c.size + (c.size & 1)
                try copy(src, from: c.off, length: min(len, fileSize - c.off), to: out)
                if c.off + len > fileSize { out.write(Data([0])) }   // octet de bourrage manquant
            }
            out.write(Data(tagChunk))
            return true
        } catch { return false }
    }
}
