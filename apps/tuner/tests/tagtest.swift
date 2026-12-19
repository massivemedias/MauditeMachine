import Foundation
import AVFoundation

// Banc de TagWriter : écrit une pochette dans des MP3 / AIFF / WAV de test et vérifie
// que le son, la durée et les autres tags restent intacts (les fichiers DJ de Mika en dépendent).
@main
struct TagTest {
    static func meta(_ u: URL) async -> (art: Int, title: String?) {
        let a = AVURLAsset(url: u)
        var items: [AVMetadataItem] = []
        if let c = try? await a.load(.commonMetadata) { items = c }
        var art = 0, title: String?
        for it in items {
            if it.commonKey == .commonKeyArtwork, let d = try? await it.load(.dataValue) { art = d.count }
            if it.commonKey == .commonKeyTitle { title = try? await it.load(.stringValue) }
        }
        return (art, title)
    }
    static func dur(_ u: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: u) else { return -1 }
        return Double(f.length) / f.processingFormat.sampleRate
    }
    static func main() async {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let jpg = try! Data(contentsOf: dir.appendingPathComponent("cover.jpg"))
        let jpg2 = jpg + Data(count: 10)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tagtest-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        var fails = 0
        for name in ["t0.mp3", "t3.mp3", "t4.mp3", "t.aiff", "t-id3.aiff", "t.wav"] {
            let u = tmp.appendingPathComponent(name)
            try! FileManager.default.copyItem(at: dir.appendingPathComponent(name), to: u)
            let d0 = dur(u)
            let m0 = await meta(u)
            let ok1 = TagWriter.write(cover: jpg, to: u)
            let m1 = await meta(u)
            let size1 = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0
            let ok2 = TagWriter.write(cover: jpg2, to: u)   // remplace la pochette, ne l'ajoute pas deux fois
            let m2 = await meta(u)
            let size2 = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0
            let d2 = dur(u)
            var errs: [String] = []
            if !ok1 || !ok2 { errs.append("ecriture refusee") }
            if m1.art == 0 || m2.art == 0 { errs.append("pochette absente") }
            if abs(d0 - d2) > 0.01 || d0 <= 0 { errs.append("duree \(d0) -> \(d2)") }
            if m0.title != nil && m2.title != m0.title { errs.append("titre perdu \(m0.title ?? "") -> \(m2.title ?? "nil")") }
            if size2 - size1 > 64 { errs.append("taille \(size1) -> \(size2)") }
            print(errs.isEmpty ? "OK   \(name) art=\(m2.art) titre=\(m2.title ?? "-") duree=\(d2)" : "FAIL \(name): \(errs.joined(separator: ", "))")
            if !errs.isEmpty { fails += 1 }
        }
        exit(fails == 0 ? 0 : 1)
    }
}
