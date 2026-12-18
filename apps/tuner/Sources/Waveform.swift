import Foundation
import AVFoundation
import SwiftUI

enum Waveform {
    /// Peaks normalisés 0...1, calculés avec AVAudioFile (WAV, AIFF, MP3, M4A, FLAC, ALAC, CAF).
    static func peaks(for url: URL, count: Int) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let total = file.length
        guard total > 0 else { return nil }
        let fmt = file.processingFormat
        let perBin = max(1, Int(total) / count)
        let chunk: AVAudioFrameCount = 65536
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { return nil }
        var out = [Float](repeating: 0, count: count)
        var frameIndex = 0
        while file.framePosition < total {
            do { try file.read(into: buf, frameCount: chunk) } catch { break }
            let n = Int(buf.frameLength)
            if n == 0 { break }
            guard let data = buf.floatChannelData else { break }
            let chans = Int(fmt.channelCount)
            for i in 0..<n {
                var v: Float = 0
                for c in 0..<chans { v = max(v, abs(data[c][i])) }
                let bin = min(count - 1, (frameIndex + i) / perBin)
                if v > out[bin] { out[bin] = v }
            }
            frameIndex += n
        }
        let mx = out.max() ?? 0
        guard mx > 0 else { return nil }
        return out.map { pow($0 / mx, 0.8) }
    }
}

/// Waveform en barres dessinée d'un seul coup (Canvas) : fluide même à 320 barres.
struct WaveformView: View {
    let peaks: [Float]
    let progress: Double
    var onSeek: (Double) -> Void

    @State private var hover: Double?

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                drawBars(ctx, size: size, peaks: peaks, progress: progress, hover: hover)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase { hover = max(0, min(1, p.x / geo.size.width)) } else { hover = nil }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in onSeek(max(0, min(1, v.location.x / geo.size.width))) }
                .onEnded { v in onSeek(max(0, min(1, v.location.x / geo.size.width))) })
        }
        .accessibilityLabel("Forme d'onde, clique pour te déplacer")
    }
}

func drawBars(_ ctx: GraphicsContext, size: CGSize, peaks: [Float], progress: Double, hover: Double? = nil, played: Color = Theme.red, idle: Color = Theme.barIdle) {
    let n = peaks.count
    guard n > 0 else { return }
    let gap: CGFloat = n > 260 ? 1.5 : 2
    let w = max(1, (size.width - gap * CGFloat(n - 1)) / CGFloat(n))
    var p1 = Path(), p2 = Path(), p3 = Path()
    for i in 0..<n {
        let pos = Double(i) / Double(max(1, n - 1))
        let h = max(3, CGFloat(peaks[i]) * size.height)
        let r = CGRect(x: CGFloat(i) * (w + gap), y: size.height - h, width: w, height: h)
        let rr = Path(roundedRect: r, cornerRadius: min(1.5, w / 2))
        if pos <= progress { p1.addPath(rr) }
        else if let hv = hover, pos <= hv { p2.addPath(rr) }
        else { p3.addPath(rr) }
    }
    ctx.fill(p3, with: .color(idle))
    ctx.fill(p2, with: .color(played.opacity(0.35)))
    ctx.fill(p1, with: .color(played))
}

/// Waveform des morceaux joués dans un onglet web.
enum WebWave {
    static let bars = 320

    /// Forme fixe propre à chaque morceau, quand le site ne donne pas accès au son (Spotify, YouTube Music).
    static func shape(seed: String) -> [Float] {
        var h: UInt64 = 1469598103934665603
        for b in seed.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        func rnd() -> Double { h = h &* 6364136223846793005 &+ 1442695040888963407; return Double(h >> 11) / Double(1 << 53) }
        let a = 0.08 + rnd() * 0.1, b = 0.02 + rnd() * 0.03, ph = rnd() * 6
        var out = [Float](repeating: 0, count: bars)
        var smooth = 0.5
        for i in 0..<bars {
            let x = Double(i)
            let env = min(1, x / 12) * min(1, Double(bars - i) / 18)       // intro / fin
            let body = 0.55 + 0.25 * sin(x * b + ph) + 0.12 * sin(x * a * 3 + ph * 2)
            smooth = smooth * 0.55 + rnd() * 0.45
            out[i] = Float(max(0.06, min(1, env * (body * 0.75 + smooth * 0.35))))
        }
        return out
    }

    /// La vraie waveform : fichier audio direct (Bandcamp) ou données de SoundCloud.
    static func real(for w: WebNow) async -> [Float]? {
        if let u = URL(string: w.src), u.scheme?.hasPrefix("http") == true { return await fromFile(u) }
        if w.service == .soundcloud, !w.link.isEmpty { return await soundcloud(w.link) }
        return nil
    }

    private static func fromFile(_ u: URL) async -> [Float]? {
        guard let res = try? await URLSession.shared.download(from: u) else { return nil }
        let tmp = res.0
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("tuner-web-\(UUID().uuidString).mp3")
        defer { try? FileManager.default.removeItem(at: dest) }
        guard (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil else { return nil }
        return await Task.detached(priority: .utility) { Waveform.peaks(for: dest, count: bars) }.value
    }

    private static func soundcloud(_ link: String) async -> [Float]? {
        let page = link.hasPrefix("http") ? link : "https://soundcloud.com" + (link.hasPrefix("/") ? "" : "/") + link
        guard let pu = URL(string: page.components(separatedBy: "?")[0]),
              let res = try? await URLSession.shared.data(from: pu),
              let html = String(data: res.0, encoding: .utf8),
              let r = html.range(of: #""waveform_url":"([^"]+)""#, options: .regularExpression) else { return nil }
        var wurl = String(html[r]).replacingOccurrences(of: "\"waveform_url\":\"", with: "")
        wurl = String(wurl.dropLast()).replacingOccurrences(of: "\\u002F", with: "/").replacingOccurrences(of: "\\/", with: "/")
        if wurl.hasSuffix(".png") {
            wurl = wurl.replacingOccurrences(of: "w1.sndcdn.com", with: "wis.sndcdn.com").replacingOccurrences(of: ".png", with: ".json")
        }
        guard let wu = URL(string: wurl), let jres = try? await URLSession.shared.data(from: wu),
              let obj = try? JSONSerialization.jsonObject(with: jres.0) as? [String: Any],
              let samples = (obj["samples"] as? [NSNumber])?.map({ $0.doubleValue }), !samples.isEmpty else { return nil }
        var out = [Float](repeating: 0, count: bars)
        for (i, v) in samples.enumerated() {
            let bin = min(bars - 1, i * bars / samples.count)
            out[bin] = max(out[bin], Float(v))
        }
        let mx = out.max() ?? 0
        guard mx > 0 else { return nil }
        return out.map { max(0.04, $0 / mx) }
    }
}
