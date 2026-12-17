import SwiftUI
import AVFoundation

/// Mesures techniques d'un fichier : format, niveaux, sonie (ITU-R BS.1770-4 / EBU R128).
struct AudioReport {
    var codec = "-"
    var sampleRate: Double = 0
    var bitDepth: Int = 0
    var channels: Int = 0
    var bitrateKbps: Double = 0
    var fileSize: Int64 = 0
    var duration: Double = 0
    var peakDB: Double = -.infinity
    var truePeakDB: Double = -.infinity
    var rmsDB: Double = -.infinity
    var integratedLUFS: Double = -.infinity
    var shortTermMaxLUFS: Double = -.infinity
    var momentaryMaxLUFS: Double = -.infinity
    var lra: Double = 0
    var dcOffset: Double = 0
    var clippedSamples = 0
    var video: String?
    var note: String?
}

enum AudioAnalyzer {
    static func analyze(_ url: URL) async -> AudioReport {
        var r = AudioReport()
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), let size = attrs[.size] as? NSNumber {
            r.fileSize = size.int64Value
        }
        let asset = AVURLAsset(url: url)
        if let tracks = try? await asset.load(.tracks) {
            for t in tracks {
                if t.mediaType == .video {
                    let size = (try? await t.load(.naturalSize)) ?? .zero
                    let fps = (try? await t.load(.nominalFrameRate)) ?? 0
                    var codec = ""
                    if let descs = try? await t.load(.formatDescriptions), let d = descs.first {
                        codec = fourCC(CMFormatDescriptionGetMediaSubType(d))
                    }
                    r.video = "\(Int(size.width)) x \(Int(size.height)) · \(String(format: "%.2f", fps)) i/s · \(codec)"
                }
                if t.mediaType == .audio, let descs = try? await t.load(.formatDescriptions), let d = descs.first,
                   let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
                    r.codec = codecName(asbd.mFormatID)
                    if asbd.mBitsPerChannel > 0 { r.bitDepth = Int(asbd.mBitsPerChannel) }
                }
            }
        }
        guard let file = try? AVAudioFile(forReading: url) else {
            r.note = "Format non lisible par l'analyseur (lecture OK via VLC). Infos limitées."
            if let d = try? await asset.load(.duration), d.isNumeric { r.duration = d.seconds }
            if r.duration > 0 { r.bitrateKbps = Double(r.fileSize) * 8 / r.duration / 1000 }
            return r
        }
        let ff = file.fileFormat
        r.sampleRate = ff.sampleRate
        r.channels = Int(ff.channelCount)
        if r.bitDepth == 0 { r.bitDepth = Int(ff.streamDescription.pointee.mBitsPerChannel) }
        if r.codec == "-" { r.codec = codecName(ff.streamDescription.pointee.mFormatID) }
        r.duration = Double(file.length) / ff.sampleRate
        if r.duration > 0 { r.bitrateKbps = Double(r.fileSize) * 8 / r.duration / 1000 }
        measure(file, into: &r)
        return r
    }

    private struct Biquad {
        var b0, b1, b2, a1, a2: Double
        var z1 = 0.0, z2 = 0.0
        mutating func run(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    /// Filtres K de BS.1770 pour n'importe quelle fréquence (mêmes formules que libebur128).
    private static func kFilters(_ fs: Double) -> (Biquad, Biquad) {
        var f0 = 1681.974450955533, G = 3.999843853973347, Q = 0.7071752369554196
        var K = tan(Double.pi * f0 / fs)
        let Vh = pow(10, G / 20), Vb = pow(Vh, 0.4996667741545416)
        var a0 = 1 + K / Q + K * K
        let shelf = Biquad(b0: (Vh + Vb * K / Q + K * K) / a0, b1: 2 * (K * K - Vh) / a0, b2: (Vh - Vb * K / Q + K * K) / a0,
                           a1: 2 * (K * K - 1) / a0, a2: (1 - K / Q + K * K) / a0)
        f0 = 38.13547087602444; Q = 0.5003270373238773; G = 0
        K = tan(Double.pi * f0 / fs)
        a0 = 1 + K / Q + K * K
        let hp = Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (K * K - 1) / a0, a2: (1 - K / Q + K * K) / a0)
        _ = G
        return (shelf, hp)
    }

    private static func measure(_ file: AVAudioFile, into r: inout AudioReport) {
        let fs = file.processingFormat.sampleRate
        let chans = Int(file.processingFormat.channelCount)
        let seg = max(1, Int(fs / 10))           // tranches de 100 ms
        var filters = (0..<chans).map { _ in kFilters(fs) }
        var segEnergy: [Double] = []              // somme pondérée des carrés filtrés par tranche
        var acc = 0.0, inSeg = 0
        var peak: Float = 0, sumSq = 0.0, sum = 0.0, count = 0, clipped = 0
        var tp: Double = 0
        // crête vraie : sur-échantillonnage x4 par sinc fenêtré (12 points), comme un mesureur dBTP
        let taps = 12, half = taps / 2
        var hist = [[Double]](repeating: [Double](repeating: 0, count: taps), count: chans)
        var hpos = 0
        let phases: [[Double]] = (1...3).map { k in
            let frac = Double(k) / 4
            return (0..<taps).map { j in
                let x = Double(j - half + 1) - frac   // position relative à l'échantillon interpolé
                let sinc = x == 0 ? 1 : sin(Double.pi * x) / (Double.pi * x)
                let w = 0.5 + 0.5 * cos(Double.pi * x / Double(half + 1))
                return sinc * w
            }
        }

        let chunk: AVAudioFrameCount = 65536
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { return }
        file.framePosition = 0
        while file.framePosition < file.length {
            do { try file.read(into: buf, frameCount: chunk) } catch { break }
            let n = Int(buf.frameLength)
            if n == 0 { break }
            guard let data = buf.floatChannelData else { break }
            for i in 0..<n {
                var e = 0.0
                for c in 0..<chans {
                    let x = data[c][i]
                    let ax = abs(x)
                    if ax > peak { peak = ax }
                    if ax >= 0.9999 { clipped += 1 }
                    let xd = Double(x)
                    hist[c][hpos] = xd
                    do {
                        for ph in phases {
                            var y = 0.0
                            for j in 0..<taps { y += ph[j] * hist[c][(hpos + 1 + j) % taps] }
                            if abs(y) > tp { tp = abs(y) }
                        }
                    }
                    sumSq += xd * xd; sum += xd
                    let k1 = filters[c].0.run(xd)
                    let k2 = filters[c].1.run(k1)
                    e += k2 * k2 * (c >= 3 ? 1.41 : 1.0)
                }
                count += 1
                hpos = (hpos + 1) % taps
                acc += e; inSeg += 1
                if inSeg == seg { segEnergy.append(acc / Double(seg)); acc = 0; inSeg = 0 }
            }
        }
        guard count > 0 else { return }
        r.peakDB = 20 * log10(Double(max(peak, 1e-9)))
        r.truePeakDB = 20 * log10(max(tp, Double(peak), 1e-9))
        r.rmsDB = 10 * log10(max(sumSq / Double(count * chans), 1e-18))
        r.dcOffset = sum / Double(count * chans)
        r.clippedSamples = clipped

        func lufs(_ z: Double) -> Double { -0.691 + 10 * log10(max(z, 1e-18)) }
        func blocks(_ len: Int) -> [Double] {
            guard segEnergy.count >= len else { return segEnergy.isEmpty ? [] : [segEnergy.reduce(0, +) / Double(segEnergy.count)] }
            var out: [Double] = [], run = segEnergy[0..<len].reduce(0, +)
            out.append(run / Double(len))
            for i in len..<segEnergy.count { run += segEnergy[i] - segEnergy[i - len]; out.append(run / Double(len)) }
            return out
        }
        // Intégrée : blocs de 400 ms (pas de 100 ms), porte absolue -70, relative -10
        let m = blocks(4)
        r.momentaryMaxLUFS = m.map(lufs).max() ?? -.infinity
        let abs1 = m.filter { lufs($0) > -70 }
        if !abs1.isEmpty {
            let rel = lufs(abs1.reduce(0, +) / Double(abs1.count)) - 10
            let gated = abs1.filter { lufs($0) > rel }
            if !gated.isEmpty { r.integratedLUFS = lufs(gated.reduce(0, +) / Double(gated.count)) }
        }
        // Court terme (3 s) et LRA (porte -70 / -20, percentiles 10-95)
        let st = blocks(30)
        r.shortTermMaxLUFS = st.map(lufs).max() ?? -.infinity
        let stAbs = st.filter { lufs($0) > -70 }
        if !stAbs.isEmpty {
            let rel = lufs(stAbs.reduce(0, +) / Double(stAbs.count)) - 20
            let v = stAbs.map(lufs).filter { $0 > rel }.sorted()
            if v.count > 1 {
                let lo = v[Int(Double(v.count - 1) * 0.10)], hi = v[Int(Double(v.count - 1) * 0.95)]
                r.lra = hi - lo
            }
        }
    }

    private static func codecName(_ id: AudioFormatID) -> String {
        switch id {
        case kAudioFormatLinearPCM: return "PCM"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return "AAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatOpus: return "Opus"
        case kAudioFormatAC3: return "AC-3"
        default: return fourCC(id)
        }
    }

    static func fourCC(_ v: UInt32) -> String {
        let bytes = [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "\(v)"
    }
}

struct TrackInfoView: View {
    let now: NowPlaying
    @State private var report: AudioReport?
    @EnvironmentObject var player: Player

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("INFO").font(.system(size: 14, weight: .bold)).tracking(3)
                Spacer()
                Text(now.isLive ? "FLUX" : (now.url.pathExtension.uppercased())).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.yellow)
            }
            Text(now.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
            if now.isLive {
                group("Flux") {
                    row("URL", now.url.absoluteString)
                    row("En ce moment", player.liveInfo.isEmpty ? "-" : player.liveInfo)
                }
            } else if let r = report {
                group("Fichier") {
                    row("Codec", r.codec)
                    row("Échantillonnage", r.sampleRate > 0 ? String(format: "%.1f kHz", r.sampleRate / 1000) : "-")
                    row("Résolution", r.bitDepth > 0 ? "\(r.bitDepth) bits" : "-")
                    row("Canaux", r.channels == 1 ? "Mono" : (r.channels == 2 ? "Stéréo" : (r.channels > 0 ? "\(r.channels)" : "-")))
                    row("Débit", r.bitrateKbps > 0 ? String(format: "%.0f kb/s", r.bitrateKbps) : "-")
                    row("Taille", ByteCountFormatter.string(fromByteCount: r.fileSize, countStyle: .file))
                    row("Durée", formatTime(r.duration))
                    if let v = r.video { row("Vidéo", v) }
                }
                if r.sampleRate > 0 {
                    group("Niveaux") {
                        row("Crête source", db(r.peakDB, "dBFS"))
                        row("Crête vraie (x4)", db(r.truePeakDB, "dBTP"))
                        row("RMS", db(r.rmsDB, "dBFS"))
                        row("Échantillons écrêtés", "\(r.clippedSamples)")
                        row("Offset DC", String(format: "%.5f", r.dcOffset))
                    }
                    group("Sonie (EBU R128)") {
                        row("LUFS intégré", db(r.integratedLUFS, "LUFS"), strong: true)
                        row("Court terme max", db(r.shortTermMaxLUFS, "LUFS"))
                        row("Momentané max", db(r.momentaryMaxLUFS, "LUFS"))
                        row("Plage (LRA)", String(format: "%.1f LU", r.lra))
                        row("PLR (crête - sonie)", r.integratedLUFS.isFinite ? String(format: "%.1f dB", r.truePeakDB - r.integratedLUFS) : "-")
                    }
                }
                if let note = r.note { Text(note).font(.caption).foregroundStyle(Theme.muted) }
                Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([now.url]) }
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Analyse du fichier...").foregroundStyle(Theme.muted) }
            }
        }
        .padding(20)
        .frame(width: 380)
        .task(id: now.url) {
            guard !now.isLive else { return }
            report = nil
            let url = now.url
            report = await Task.detached(priority: .userInitiated) { await AudioAnalyzer.analyze(url) }.value
        }
    }

    private func db(_ v: Double, _ unit: String) -> String { v.isFinite ? String(format: "%.1f %@", v, unit) : "-" }

    @ViewBuilder private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.system(size: 10, weight: .bold)).tracking(1.5).foregroundStyle(Theme.muted)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.55)))
    }

    private func row(_ k: String, _ v: String, strong: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(Theme.muted)
            Spacer(minLength: 12)
            Text(v).monospacedDigit().fontWeight(strong ? .bold : .medium)
                .foregroundStyle(strong ? Theme.yellow : Color.primary)
                .multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.system(size: 12))
    }
}
