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
