import AppKit
import Foundation
import AVFoundation
import SwiftUI

enum Waveform {
    static let bars = 600

    struct Analysis { var peaks: [Float]; var rgb: [UInt8]; var bpm = 0.0; var first = 0.0; var key = ""; var analysedKey = false }

    /// Analyse complète façon Rekordbox : crête par barre + énergie des graves, médiums et aigus (couleur RGB).
    static func analyze(_ url: URL, count: Int) -> Analysis? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let total = file.length
        guard total > 0 else { return nil }
        let fmt = file.processingFormat
        let sr = Float(fmt.sampleRate)
        let perBin = max(1, Int(total) / count)
        let chunk: AVAudioFrameCount = 65536
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { return nil }
        var peak = [Float](repeating: 0, count: count)
        var lo = [Float](repeating: 0, count: count), mi = lo, hi = lo, sq = lo, cnt = lo
        // filtres à un pôle : graves < 200 Hz, médiums 200 Hz - 2,5 kHz, aigus au-dessus
        let a1 = 1 - exp(-2 * Float.pi * 200 / sr), a2 = 1 - exp(-2 * Float.pi * 2500 / sr)
        var l1: Float = 0, l2: Float = 0, l1b: Float = 0
        var frameIndex = 0
        let chans = Int(fmt.channelCount)
        // grille : le même passage remplit un signal mono à ~11 kHz pour l'analyse du tempo (morceaux < 20 min)
        let wantGrid = Double(total) / fmt.sampleRate < BeatGrid.maxDuration
        let dec = max(1, Int((fmt.sampleRate / 11025).rounded()))
        var x = [Float](); if wantGrid { x.reserveCapacity(Int(total) / dec + 1) }
        var dAcc: Float = 0, dN = 0
        while file.framePosition < total {
            do { try file.read(into: buf, frameCount: chunk) } catch { break }
            let n = Int(buf.frameLength)
            if n == 0 { break }
            guard let data = buf.floatChannelData else { break }
            for i in 0..<n {
                var v: Float = 0, m: Float = 0
                for c in 0..<chans { let x = data[c][i]; m += x; v = max(v, abs(x)) }
                m /= Float(chans)
                if wantGrid { dAcc += m; dN += 1; if dN == dec { x.append(dAcc / Float(dec)); dAcc = 0; dN = 0 } }
                l1 += a1 * (m - l1); l1b += a1 * (l1 - l1b)     // passe-bas 2 pôles pour des graves nets
                l2 += a2 * (m - l2)
                let bin = min(count - 1, (frameIndex + i) / perBin)
                if v > peak[bin] { peak[bin] = v }
                sq[bin] += m * m; cnt[bin] += 1
                lo[bin] += l1b * l1b
                mi[bin] += (l2 - l1b) * (l2 - l1b)
                hi[bin] += (m - l2) * (m - l2)
            }
            frameIndex += n
        }
        let mx = peak.max() ?? 0
        guard mx > 0 else { return nil }
        // poids : les aigus ont bien moins d'énergie, on les remonte pour que les charleys se voient
        var rgb = [UInt8](repeating: 0, count: count * 3)
        for b in 0..<count {
            let r = sqrt(lo[b]) * 1.0, g = sqrt(mi[b]) * 1.25, bl = sqrt(hi[b]) * 3.2
            let top = max(r, g, bl, 1e-9)
            rgb[b * 3] = UInt8(max(0, min(255, pow(r / top, 0.9) * 255)))
            rgb[b * 3 + 1] = UInt8(max(0, min(255, pow(g / top, 0.9) * 255)))
            rgb[b * 3 + 2] = UInt8(max(0, min(255, pow(bl / top, 0.9) * 255)))
        }
        // hauteur = niveau RMS (comme Rekordbox) : les breaks et les drops se lisent, pas un bloc plein
        let rms = (0..<count).map { cnt[$0] > 0 ? sqrt(sq[$0] / cnt[$0]) : 0 }
        let rmax = max(rms.max() ?? 0, 1e-9)
        var out = Analysis(peaks: rms.map { pow($0 / rmax, 1.4) }, rgb: rgb)
        if wantGrid {
            let r = DeckAnalysis.analyse(decimated: x, sr: fmt.sampleRate / Double(dec))
            out.bpm = r.bpm; out.first = r.firstBeat
            out.key = r.key; out.analysedKey = true
        }
        return out
    }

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
struct WaveformView: View, Equatable {
    /// Comparée sans la fermeture : avec .equatable(), le dessin n'est refait que si la waveform ou la position changent.
    nonisolated static func == (a: WaveformView, b: WaveformView) -> Bool {
        a.progress == b.progress && a.cues == b.cues && a.peaks == b.peaks && a.rgb == b.rgb
    }
    let peaks: [Float]
    var rgb: [UInt8]? = nil
    var cues: [CueMark] = []
    let progress: Double
    var onSeek: (Double) -> Void

    @State private var hover: Double?

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                if let rgb, rgb.count == peaks.count * 3 {
                    drawRGB(ctx, size: size, peaks: peaks, rgb: rgb, progress: progress, hover: hover)
                } else {
                    drawBars(ctx, size: size, peaks: peaks, progress: progress, hover: hover)
                }
            }
            .overlay(alignment: .topLeading) {
                // hot cues (lettre en couleur) et cues mémoire (triangle rouge) ; clic = va au cue
                ForEach(cues) { c in
                    CueFlag(cue: c)
                        .offset(x: max(0, min(geo.size.width - 12, c.fraction * geo.size.width - 1)), y: -2)
                        .onTapGesture { onSeek(c.fraction) }
                        .help(c.help)
                }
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

func drawBars(_ ctx: GraphicsContext, size: CGSize, peaks: [Float], progress: Double, hover: Double? = nil, played: Color = Theme.red, idle: Color = Theme.red.opacity(0.22)) {
    let n = peaks.count
    guard n > 0 else { return }
    let gap: CGFloat = n > 260 ? 1.5 : 2
    let w = max(1, (size.width - gap * CGFloat(n - 1)) / CGFloat(n))
    var p1 = Path(), p2 = Path(), p3 = Path()
    for i in 0..<n {
        let pos = Double(i) / Double(max(1, n - 1))
        let h = max(3, CGFloat(peaks[i]) * size.height)
        let r = CGRect(x: CGFloat(i) * (w + gap), y: size.height - h, width: w, height: h)
        // barres fines : un simple rectangle (l'arrondi d'un demi-point ne se voit pas et coûte cher à dessiner)
        let rr = w < 3 ? Path(r) : Path(roundedRect: r, cornerRadius: min(1.5, w / 2))
        if pos <= progress { p1.addPath(rr) }
        else if let hv = hover, pos <= hv { p2.addPath(rr) }
        else { p3.addPath(rr) }
    }
    ctx.fill(p3, with: .color(idle))
    ctx.fill(p2, with: .color(played.opacity(0.35)))
    ctx.fill(p1, with: .color(played))
}

/// Un repère de cue sur la waveform.
struct CueMark: Identifiable, Equatable {
    let id: Int
    let fraction: Double
    let num: Int            // -1 = cue mémoire, 0...7 = hot cue A...H
    let loop: Bool
    var letter: String { num >= 0 ? String(UnicodeScalar(UInt8(65 + num % 26))) : "" }
    var help: String { num >= 0 ? "Hot cue \(letter)" + (loop ? " (boucle)" : "") : "Cue mémoire" }
    /// Couleurs par défaut des hot cues de Rekordbox (A vert, B vert, C vert... remplacées par une palette lisible).
    static let colors: [Color] = [
        Color(red: 0.16, green: 0.89, blue: 0.08), Color(red: 0.19, green: 0.35, blue: 1.0),
        Color(red: 1.0, green: 0.55, blue: 0.0), Color(red: 0.93, green: 0.18, blue: 0.75),
        Color(red: 0.0, green: 0.85, blue: 0.85), Color(red: 1.0, green: 0.85, blue: 0.0),
        Color(red: 0.6, green: 0.3, blue: 1.0), Color(red: 1.0, green: 0.2, blue: 0.2)
    ]
    var color: Color { num >= 0 ? Self.colors[num % 8] : Color(red: 1, green: 0.15, blue: 0.1) }
}

struct CueFlag: View {
    let cue: CueMark
    var body: some View {
        if cue.num >= 0 {
            VStack(spacing: 0) {
                Text(cue.letter).font(.jak(8, .heavy)).foregroundStyle(.black)
                    .frame(width: 11, height: 10)
                    .background(RoundedRectangle(cornerRadius: 2).fill(cue.color))
                Rectangle().fill(cue.color).frame(width: 1.5, height: 32)
            }
            .contentShape(Rectangle())
        } else {
            Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: 9, y: 0)); p.addLine(to: CGPoint(x: 4.5, y: 7)); p.closeSubpath() }
                .fill(cue.color).frame(width: 9, height: 7)
                .contentShape(Rectangle())
        }
    }
}

/// Waveform en couleurs façon Rekordbox RGB, rendue UNE fois en deux images (vive et sombre) :
/// à chaque image on ne fait que les poser, la partie jouée découpée à la tête de lecture (fluide).
enum RGBWave {
    private static var key = 0
    private static var images: (Image, Image)?

    static func images(peaks: [Float], rgb: [UInt8]) -> (Image, Image)? {
        var k = peaks.count &* 31 &+ rgb.count &+ (UserDefaults.standard.string(forKey: "accentHex") ?? "").hashValue
        for i in stride(from: 0, to: rgb.count, by: 5) { k = k &* 131 &+ Int(rgb[i]) }
        for i in stride(from: 0, to: peaks.count, by: 7) { k = k &* 137 &+ Int(peaks[i] * 1000) }
        if k == key, let im = images { return im }
        guard let bright = render(peaks: peaks, rgb: rgb, lit: 1.0), let dim = render(peaks: peaks, rgb: rgb, lit: 0.45) else { return nil }
        key = k
        images = (Image(decorative: bright, scale: 1), Image(decorative: dim, scale: 1))
        return images
    }

    private static func render(peaks: [Float], rgb: [UInt8], lit: CGFloat) -> CGImage? {
        let n = peaks.count, W = n * 2, H = 96
        guard n > 0, let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let mid = CGFloat(H) / 2
        for i in 0..<n {
            let h = max(2, CGFloat(peaks[i]) * CGFloat(H))
            // le spectre (graves = rouge, aigus = bleu) devient une nuance de la couleur de Tuner :
            // graves = ton profond, médiums = la couleur, aigus = ton clair
            let r = CGFloat(rgb[i * 3]), g = CGFloat(rgb[i * 3 + 1]), b = CGFloat(rgb[i * 3 + 2])
            let t = (g * 0.5 + b) / max(1, r + g + b)
            let c = AccentTone.shade(min(1, t * 1.4))
            ctx.setFillColor(red: c.r * lit, green: c.g * lit, blue: c.b * lit, alpha: 1)
            ctx.fill(CGRect(x: CGFloat(i * 2), y: mid - h / 2, width: 2, height: h))
        }
        return ctx.makeImage()
    }
}

func drawRGB(_ ctx: GraphicsContext, size: CGSize, peaks: [Float], rgb: [UInt8], progress: Double, hover: Double? = nil) {
    guard let im = RGBWave.images(peaks: peaks, rgb: rgb) else { return }
    let (bright, dim) = im
    let full = CGRect(origin: .zero, size: size)
    ctx.draw(dim, in: full)
    let x = CGFloat(progress) * size.width
    var played = ctx
    played.clip(to: Path(CGRect(x: 0, y: 0, width: x, height: size.height)))
    played.draw(bright, in: full)
    if let hv = hover, CGFloat(hv) * size.width > x {
        var h = ctx
        h.opacity = 0.4
        h.clip(to: Path(CGRect(x: x, y: 0, width: CGFloat(hv) * size.width - x, height: size.height)))
        h.draw(bright, in: full)
    }
    ctx.fill(Path(CGRect(x: x - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(.white))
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


/// Nuances de la couleur d'interface choisie : toutes les waveforms restent dans ses tons.
enum AccentTone {
    static func base() -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let c = NSColor(Theme.red).usingColorSpace(.sRGB) ?? .orange
        return (c.redComponent, c.greenComponent, c.blueComponent)
    }
    /// 0 = ton profond, 0,5 = la couleur, 1 = ton clair.
    static func shade(_ t: CGFloat) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let a = base()
        if t < 0.5 {
            let k = 0.5 + t          // 0,5 à 1 de la couleur
            return (a.r * k, a.g * k, a.b * k)
        }
        let k = (t - 0.5) * 1.1      // vers le blanc, jusqu'à 55 %
        return (a.r + (1 - a.r) * k, a.g + (1 - a.g) * k, a.b + (1 - a.b) * k)
    }
    static func color(_ t: CGFloat) -> Color { let c = shade(t); return Color(red: c.r, green: c.g, blue: c.b) }
    /// La couleur d'accompagnement de la couleur d'interface (Mika) : mauve -> jaune, vert -> bleu,
    /// rouge -> fuchsia, orange -> orange plus clair.
    static func partner() -> CGColor {
        let c = NSColor(Theme.red).usingColorSpace(.sRGB) ?? .orange
        let h = c.hueComponent * 360, sat = c.saturationComponent
        func rgb(_ v: UInt32) -> CGColor {
            CGColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        if sat < 0.15 { return cg(0.8) }                       // gris / blanc : un ton plus clair
        switch h {
        case ..<14, 340...: return rgb(0xFF3DB4)               // rouge -> fuchsia
        case 14..<45: return cg(0.82)                          // orange -> orange plus clair
        case 45..<70: return rgb(0xFFB347)                     // jaune -> orange doux
        case 70..<170: return rgb(0x4DA3FF)                    // vert -> bleu
        case 170..<250: return rgb(0x5CF2C6)                   // bleu -> vert d'eau
        default: return rgb(0xFFD84D)                          // mauve / violet -> jaune
        }
    }
    static func cg(_ t: CGFloat) -> CGColor { let c = shade(t); return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1) }
}
