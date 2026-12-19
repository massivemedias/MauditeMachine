import Foundation
import AVFoundation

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
