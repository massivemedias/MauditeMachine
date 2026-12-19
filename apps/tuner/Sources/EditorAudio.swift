import Foundation
import AVFoundation
import Accelerate

/// Son stéréo en mémoire (float, non entrelacé) : ce que l'éditeur de wave affiche, joue, découpe et exporte.
struct Clip {
    var l: [Float]
    var r: [Float]
    var sampleRate: Double
    var count: Int { l.count }
    var seconds: Double { Double(count) / sampleRate }

    /// Lit un fichier audio entier (WAV, AIFF, MP3, M4A, FLAC, ALAC, CAF). Mono = copié sur les deux côtés.
    static func load(_ url: URL) throws -> Clip {
        let file = try AVAudioFile(forReading: url)
        let fmt = file.processingFormat
        let total = Int(file.length)
        let chans = Int(fmt.channelCount)
        var l = [Float](); l.reserveCapacity(total)
        var r = [Float](); r.reserveCapacity(total)
        let chunk: AVAudioFrameCount = 1 << 16
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { throw EditorError.read }
        while file.framePosition < file.length {
            try file.read(into: buf, frameCount: chunk)
            let n = Int(buf.frameLength)
            if n == 0 { break }
            guard let d = buf.floatChannelData else { throw EditorError.read }
            l.append(contentsOf: UnsafeBufferPointer(start: d[0], count: n))
            r.append(contentsOf: UnsafeBufferPointer(start: d[chans > 1 ? 1 : 0], count: n))
        }
        guard !l.isEmpty else { throw EditorError.read }
        return Clip(l: l, r: r, sampleRate: fmt.sampleRate)
    }

    /// Écrit un WAV 24 bits.
    static func writeWAV(l: ArraySlice<Float>, r: ArraySlice<Float>, sampleRate: Double, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { throw EditorError.write }
        let n = l.count
        let step = 1 << 16
        var i = 0
        while i < n {
            let m = min(step, n - i)
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(m)), let d = buf.floatChannelData else { throw EditorError.write }
            for k in 0..<m {
                d[0][k] = max(-1, min(1, l[l.startIndex + i + k]))
                d[1][k] = max(-1, min(1, r[r.startIndex + i + k]))
            }
            buf.frameLength = AVAudioFrameCount(m)
            try file.write(from: buf)
            i += m
        }
    }
}

enum EditorError: LocalizedError {
    case read, write, tooLong
    var errorDescription: String? {
        switch self {
        case .read: "Fichier illisible par l'éditeur (formats : WAV, AIFF, MP3, M4A, FLAC, ALAC)."
        case .write: "Écriture du fichier impossible."
        case .tooLong: "Trop long pour l'isolation : sélectionne un passage de moins de 8 minutes."
        }
    }
}

/// Résumé de la forme d'onde (crête par bloc de 256 échantillons), pour dessiner vite à tous les zooms.
struct WaveSummary {
    static let block = 256
    /// Blocs de la vue d'ensemble : 16 blocs fins chacun, pour dessiner vite le morceau entier.
    static let coarse = 16
    var peaks: [Float] = []
    /// Détail pour l'Editor (vides pour les parties isolées) : min / max signés par canal, RMS, couleur des bandes.
    var minL: [Float] = [], maxL: [Float] = [], minR: [Float] = [], maxR: [Float] = []
    var rms: [Float] = []
    /// Couleur façon Rekordbox par bloc : graves (rouge), médiums (vert), aigus (bleu), 0...1.
    var lo: [Float] = [], mid: [Float] = [], hi: [Float] = []
    /// Même chose regroupée par 16 blocs.
    var cMinL: [Float] = [], cMaxL: [Float] = [], cMinR: [Float] = [], cMaxR: [Float] = [], cRms: [Float] = []
    var cLo: [Float] = [], cMid: [Float] = [], cHi: [Float] = []
    var detailed: Bool { !rms.isEmpty }

    init() {}
    init(l: [Float], r: [Float], detailed: Bool = false, sampleRate: Double = 44_100) {
        let n = l.count
        let blocks = (n + Self.block - 1) / Self.block
        var out = [Float](repeating: 0, count: blocks)
        l.withUnsafeBufferPointer { lp in
            r.withUnsafeBufferPointer { rp in
                for b in 0..<blocks {
                    let s = b * Self.block, e = min(n, s + Self.block)
                    var ml: Float = 0, mr: Float = 0
                    vDSP_maxmgv(lp.baseAddress! + s, 1, &ml, vDSP_Length(e - s))
                    vDSP_maxmgv(rp.baseAddress! + s, 1, &mr, vDSP_Length(e - s))
                    out[b] = max(ml, mr)
                }
            }
        }
        peaks = out
        guard detailed, blocks > 0 else { return }

        var mnL = [Float](repeating: 0, count: blocks), mxL = mnL, mnR = mnL, mxR = mnL, rm = mnL
        var eLo = mnL, eMid = mnL, eHi = mnL
        let sr = Float(sampleRate)
        // mêmes filtres que la waveform RGB de Tuner : graves < 200 Hz, médiums 200 Hz - 2,5 kHz, aigus au-dessus
        let a1 = 1 - exp(-2 * Float.pi * 200 / sr), a2 = 1 - exp(-2 * Float.pi * 2500 / sr)
        var l1: Float = 0, l1b: Float = 0, l2: Float = 0
        l.withUnsafeBufferPointer { lp in
            r.withUnsafeBufferPointer { rp in
                for b in 0..<blocks {
                    let s = b * Self.block, e = min(n, s + Self.block), len = vDSP_Length(e - s)
                    vDSP_minv(lp.baseAddress! + s, 1, &mnL[b], len)
                    vDSP_maxv(lp.baseAddress! + s, 1, &mxL[b], len)
                    vDSP_minv(rp.baseAddress! + s, 1, &mnR[b], len)
                    vDSP_maxv(rp.baseAddress! + s, 1, &mxR[b], len)
                    var sq: Float = 0, lo: Float = 0, mi: Float = 0, hi: Float = 0
                    for i in s..<e {
                        let m = (lp[i] + rp[i]) * 0.5
                        sq += m * m
                        l1 += a1 * (m - l1); l1b += a1 * (l1 - l1b)
                        l2 += a2 * (m - l2)
                        lo += l1b * l1b
                        mi += (l2 - l1b) * (l2 - l1b)
                        hi += (m - l2) * (m - l2)
                    }
                    let k = Float(e - s)
                    rm[b] = sqrt(sq / k)
                    eLo[b] = lo; eMid[b] = mi; eHi[b] = hi
                }
            }
        }
        minL = mnL; maxL = mxL; minR = mnR; maxR = mxR; rms = rm
        (lo, mid, hi) = Self.colors(eLo, eMid, eHi)

        // niveau grossier
        let cb = (blocks + Self.coarse - 1) / Self.coarse
        var c0 = [Float](repeating: 0, count: cb), c1 = c0, c2 = c0, c3 = c0, c4 = c0
        var sLo = c0, sMid = c0, sHi = c0
        for i in 0..<cb {
            let s = i * Self.coarse, e = min(blocks, s + Self.coarse)
            var a: Float = 1, bb: Float = -1, c: Float = 1, d: Float = -1, q: Float = 0
            for j in s..<e {
                a = min(a, mnL[j]); bb = max(bb, mxL[j]); c = min(c, mnR[j]); d = max(d, mxR[j]); q += rm[j] * rm[j]
                sLo[i] += eLo[j]; sMid[i] += eMid[j]; sHi[i] += eHi[j]
            }
            c0[i] = a; c1[i] = bb; c2[i] = c; c3[i] = d; c4[i] = sqrt(q / Float(e - s))
        }
        cMinL = c0; cMaxL = c1; cMinR = c2; cMaxR = c3; cRms = c4
        (cLo, cMid, cHi) = Self.colors(sLo, sMid, sHi)
    }

    /// Énergies des bandes -> couleur (les aigus ont bien moins d'énergie : on les remonte, comme Waveform.analyze).
    private static func colors(_ lo: [Float], _ mi: [Float], _ hi: [Float]) -> ([Float], [Float], [Float]) {
        var r = lo, g = mi, b = hi
        for i in 0..<lo.count {
            let x = sqrt(lo[i]), y = sqrt(mi[i]) * 1.25, z = sqrt(hi[i]) * 3.2
            let top = max(x, y, z, 1e-9)
            r[i] = pow(x / top, 0.9); g[i] = pow(y / top, 0.9); b[i] = pow(z / top, 0.9)
        }
        return (r, g, b)
    }

    /// Crête entre deux positions (en échantillons), en lisant le résumé ou les échantillons bruts au fort zoom.
    func peak(_ a: Int, _ b: Int, raw: (l: [Float], r: [Float])?) -> Float {
        guard b > a else { return 0 }
        if b - a < Self.block, let raw {
            var m: Float = 0
            let e = min(b, raw.l.count)
            var i = max(0, a)
            while i < e { m = max(m, abs(raw.l[i]), abs(raw.r[i])); i += 1 }
            return m
        }
        let s = max(0, a / Self.block), e = min(peaks.count, max(s + 1, (b + Self.block - 1) / Self.block))
        guard s < e else { return 0 }
        var m: Float = 0
        for i in s..<e where peaks[i] > m { m = peaks[i] }
        return m
    }

    /// Une colonne de l'Editor : min / max de chaque canal, RMS et couleur, entre deux positions (en échantillons).
    struct Column { var minL: Float, maxL: Float, minR: Float, maxR: Float, rms: Float, r: Float, g: Float, b: Float }

    func column(_ a: Int, _ b: Int) -> Column? {
        guard detailed, b > a else { return nil }
        let blocks = rms.count
        var s = max(0, a / Self.block), e = min(blocks, max(s + 1, (b + Self.block - 1) / Self.block))
        guard s < e else { return nil }
        // beaucoup de blocs par colonne : niveau grossier
        if e - s >= Self.coarse * 2 {
            s /= Self.coarse; e = min(cRms.count, max(s + 1, (e + Self.coarse - 1) / Self.coarse))
            return Self.reduce(s, e, cMinL, cMaxL, cMinR, cMaxR, cRms, cLo, cMid, cHi)
        }
        return Self.reduce(s, e, minL, maxL, minR, maxR, rms, lo, mid, hi)
    }

    private static func reduce(_ s: Int, _ e: Int, _ mnL: [Float], _ mxL: [Float], _ mnR: [Float], _ mxR: [Float],
                               _ rm: [Float], _ lo: [Float], _ mi: [Float], _ hi: [Float]) -> Column {
        var c = Column(minL: 1, maxL: -1, minR: 1, maxR: -1, rms: 0, r: 0, g: 0, b: 0)
        var q: Float = 0
        for i in s..<e {
            c.minL = min(c.minL, mnL[i]); c.maxL = max(c.maxL, mxL[i])
            c.minR = min(c.minR, mnR[i]); c.maxR = max(c.maxR, mxR[i])
            q += rm[i] * rm[i]
            c.r += lo[i]; c.g += mi[i]; c.b += hi[i]
        }
        let k = Float(e - s)
        c.rms = sqrt(q / k); c.r /= k; c.g /= k; c.b /= k
        return c
    }
}

/// Tempo et grille des temps : enveloppe d'attaques (énergie, graves renforcés) puis peigne sur tout le morceau.
enum BeatDetector {
    struct Result { var bpm: Double; var firstBeat: Double }

    static func detect(_ c: Clip) -> Result? {
        let hop = 512
        let n = c.count
        guard n > Int(c.sampleRate * 4) else { return nil }
        let frames = n / hop
        let a = Float(exp(-2 * Double.pi * 150 / c.sampleRate))   // passe-bas à 150 Hz pour le kick
        var lp: Float = 0
        var env = [Float](repeating: 0, count: frames)
        var prevE: Float = 0, prevL: Float = 0
        for f in 0..<frames {
            var e: Float = 0, el: Float = 0
            for i in (f * hop)..<min(n, f * hop + hop) {
                let m = (c.l[i] + c.r[i]) * 0.5
                lp = a * lp + (1 - a) * m
                e += m * m; el += lp * lp
            }
            let le = log(1 + 1000 * e), ll = log(1 + 1000 * el)
            env[f] = max(0, le - prevE) + 1.5 * max(0, ll - prevL)
            prevE = le; prevL = ll
        }
        // retire la moyenne glissante pour ne garder que les attaques
        let w = 16
        var smooth = env
        var acc: Float = 0
        for i in 0..<frames {
            acc += env[i]
            if i >= w { acc -= env[i - w] }
            smooth[i] = max(0, env[i] - acc / Float(min(i + 1, w)))
        }
        let fps = c.sampleRate / Double(hop)
        func score(_ bpm: Double) -> (Double, Double) {
            let period = fps * 60 / bpm
            var best = 0.0, bestPh = 0.0
            let steps = Int(period)
            for ph in 0..<max(1, steps) {
                var s = 0.0
                var t = Double(ph)
                while t < Double(frames - 1) {
                    let i = Int(t), fr = Float(t - Double(i))
                    s += Double(smooth[i] * (1 - fr) + smooth[i + 1] * fr)
                    t += period
                }
                if s > best { best = s; bestPh = Double(ph) }
            }
            return (best / (Double(frames) / period), bestPh)
        }
        var bestBpm = 120.0, bestScore = -1.0
        var bpm = 85.0
        while bpm <= 170 {
            let (s, _) = score(bpm)
            if s > bestScore { bestScore = s; bestBpm = bpm }
            bpm += 0.5
        }
        // affinage au centième autour du meilleur
        var fine = bestBpm, fineScore = bestScore
        var b = bestBpm - 0.6
        while b <= bestBpm + 0.6 {
            let (s, _) = score(b)
            if s > fineScore { fineScore = s; fine = b }
            b += 0.02
        }
        if abs(fine - fine.rounded()) < 0.12 { fine = fine.rounded() }
        let (_, ph) = score(fine)
        return Result(bpm: fine, firstBeat: ph * Double(hop) / c.sampleRate)
    }
}

/// Parties isolables d'un morceau.
enum StemKind: Int, CaseIterable, Identifiable {
    case drums, bass, voice, melody
    var id: Int { rawValue }
    var title: String { ["RYTHMIQUE", "BASSE", "VOIX", "MÉLODIE"][rawValue] }
    var glyph: UInt32 { [FAI.drum, FAI.guitar, FAI.microphone, FAI.music][rawValue] }
}

/// Résultat de l'isolation : 4 parties stéréo dont la somme redonne le morceau.
struct Stems {
    var l: [[Float]]
    var r: [[Float]]
    /// Part d'énergie de chaque partie (0...1) : ce qui est détecté dans le morceau.
    var share: [Float]

    /// Les parties sur [r) seulement (part d'énergie recalculée).
    func cropped(_ r: Range<Int>) -> Stems {
        let nl = l.map { Array($0[r]) }, nr = self.r.map { Array($0[r]) }
        var e = [Float]()
        for s in 0..<nl.count {
            var a: Float = 0, b: Float = 0
            vDSP_svesq(nl[s], 1, &a, vDSP_Length(r.count))
            vDSP_svesq(nr[s], 1, &b, vDSP_Length(r.count))
            e.append(a + b)
        }
        let tot = max(1e-12, e.reduce(0, +))
        return Stems(l: nl, r: nr, share: e.map { $0 / tot })
    }
}

/// Isolation des parties par traitement du signal (sans IA) :
/// - séparation harmonique / percussive (filtres médians sur le spectrogramme, Fitzgerald 2010) : la rythmique ;
/// - la partie harmonique sous ~150 Hz : la basse ;
/// - la partie harmonique au centre de l'image stéréo, entre 200 Hz et 7 kHz : la voix ;
/// - le reste harmonique : la mélodie (synthés, accords, guitares...).
/// Les masques font 1 au total : toutes les parties remises ensemble redonnent le son d'origine.
enum Separator {
    static let maxSeconds = 8.0 * 60

    static func run(l: [Float], r: [Float], sampleRate sr: Double, progress: @escaping @Sendable (Double) -> Void) -> Stems {
        let n = 2048, hop = 512, half = n / 2, bins = half + 1
        let log2n = vDSP_Length(11)
        let count = l.count
        let frames = (count + n) / hop + 1
        let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        defer { vDSP_destroy_fftsetup(setup) }

        var win = [Float](repeating: 0, count: n)
        for i in 0..<n { win[i] = 0.5 - 0.5 * cos(2 * .pi * Float(i) / Float(n)) }

        let frame = UnsafeMutablePointer<Float>.allocate(capacity: n); defer { frame.deallocate() }
        func forward(_ x: UnsafePointer<Float>, start: Int, re: UnsafeMutablePointer<Float>, im: UnsafeMutablePointer<Float>) {
            for i in 0..<n {
                let j = start + i
                frame[i] = (j >= 0 && j < count) ? x[j] * win[i] : 0
            }
            var sc = DSPSplitComplex(realp: re, imagp: im)
            frame.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                vDSP_ctoz(cp, 2, &sc, 1, vDSP_Length(half))
            }
            vDSP_fft_zrip(setup, &sc, 1, log2n, FFTDirection(FFT_FORWARD))
        }
        let invScale = 1 / Float(2 * n)
        func inverseAdd(re: UnsafeMutablePointer<Float>, im: UnsafeMutablePointer<Float>, start: Int, into out: UnsafeMutablePointer<Float>) {
            var sc = DSPSplitComplex(realp: re, imagp: im)
            vDSP_fft_zrip(setup, &sc, 1, log2n, FFTDirection(FFT_INVERSE))
            frame.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                vDSP_ztoc(&sc, 1, cp, 2, vDSP_Length(half))
            }
            for i in 0..<n {
                let j = start + i
                if j >= 0 && j < count { out[j] += frame[i] * win[i] * invScale }
            }
        }

        // 1) spectrogramme d'amplitude du centre (L+R), pour les masques
        let mag = UnsafeMutablePointer<Float>.allocate(capacity: frames * bins); defer { mag.deallocate() }
        let mid = UnsafeMutablePointer<Float>.allocate(capacity: count); defer { mid.deallocate() }
        let reA = UnsafeMutablePointer<Float>.allocate(capacity: half), imA = UnsafeMutablePointer<Float>.allocate(capacity: half)
        let reB = UnsafeMutablePointer<Float>.allocate(capacity: half), imB = UnsafeMutablePointer<Float>.allocate(capacity: half)
        let reT = UnsafeMutablePointer<Float>.allocate(capacity: half), imT = UnsafeMutablePointer<Float>.allocate(capacity: half)
        defer { [reA, imA, reB, imB, reT, imT].forEach { $0.deallocate() } }

        l.withUnsafeBufferPointer { lp in r.withUnsafeBufferPointer { rp in
            for i in 0..<count { mid[i] = (lp[i] + rp[i]) * 0.5 }
        } }
        for f in 0..<frames {
            forward(mid, start: f * hop - half, re: reA, im: imA)
            let row = mag + f * bins
            row[0] = abs(reA[0]); row[half] = abs(imA[0])
            for k in 1..<half { row[k] = sqrt(reA[k] * reA[k] + imA[k] * imA[k]) }
            if f % 512 == 0 { progress(0.25 * Double(f) / Double(frames)) }
        }

        // 2) masques par trame, application à L et R, reconstruction de chaque partie
        let stems = StemKind.allCases.count
        let outL = (0..<stems).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: count) }
        let outR = (0..<stems).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: count) }
        for p in outL + outR { p.initialize(repeating: 0, count: count) }
        defer { for p in outL + outR { p.deallocate() } }
        let wsum = UnsafeMutablePointer<Float>.allocate(capacity: count); wsum.initialize(repeating: 0, count: count)
        defer { wsum.deallocate() }

        let kt = 8, kf = 8                       // demi-largeurs des filtres médians (17 trames, 17 cases)
        var tmp = [Float](repeating: 0, count: 2 * max(kt, kf) + 1)
        func median(_ m: Int) -> Float {
            // tri par insertion : quelques dizaines de valeurs
            var i = 1
            while i < m {
                let v = tmp[i]; var j = i - 1
                while j >= 0 && tmp[j] > v { tmp[j + 1] = tmp[j]; j -= 1 }
                tmp[j + 1] = v; i += 1
            }
            return tmp[m / 2]
        }
        var mask = [[Float]](repeating: [Float](repeating: 0, count: bins), count: stems)
        let binHz = Float(sr) / Float(n)
        func ramp(_ x: Float, _ a: Float, _ b: Float) -> Float { max(0, min(1, (x - a) / (b - a))) }

        l.withUnsafeBufferPointer { lp in r.withUnsafeBufferPointer { rp in
            let L = lp.baseAddress!, R = rp.baseAddress!
            for f in 0..<frames {
                let start = f * hop - half
                forward(L, start: start, re: reA, im: imA)
                forward(R, start: start, re: reB, im: imB)
                let row = mag + f * bins
                for k in 0..<bins {
                    // médiane dans le temps (harmonique) et dans les fréquences (percussif)
                    var m = 0
                    for t in max(0, f - kt)...min(frames - 1, f + kt) { tmp[m] = mag[t * bins + k]; m += 1 }
                    let H = median(m)
                    m = 0
                    for q in max(0, k - kf)...min(bins - 1, k + kf) { tmp[m] = row[q]; m += 1 }
                    let P = median(m)
                    let h2 = H * H, p2 = P * P
                    let mh = h2 / (h2 + p2 + 1e-12)
                    let hz = Float(k) * binHz
                    let low = 1 - ramp(hz, 110, 220)
                    // centre de l'image stéréo : L et R presque identiques
                    let (lr, li, rr, ri): (Float, Float, Float, Float) = k == 0 ? (reA[0], 0, reB[0], 0)
                        : k == half ? (imA[0], 0, imB[0], 0) : (reA[k], imA[k], reB[k], imB[k])
                    let dl = sqrt((lr - rr) * (lr - rr) + (li - ri) * (li - ri))
                    let sm = sqrt(lr * lr + li * li) + sqrt(rr * rr + ri * ri) + 1e-12
                    let c = max(0, 1 - dl / sm)
                    let band = ramp(hz, 180, 260) * (1 - ramp(hz, 6500, 9500))
                    let bass = mh * low
                    let voice = mh * (1 - low) * band * c * c * c
                    mask[0][k] = 1 - mh
                    mask[1][k] = bass
                    mask[2][k] = voice
                    mask[3][k] = max(0, mh - bass - voice)
                }
                for s in 0..<stems {
                    let mk = mask[s]
                    for (re, im, out) in [(reA, imA, outL[s]), (reB, imB, outR[s])] {
                        reT[0] = re[0] * mk[0]; imT[0] = im[0] * mk[half]
                        for k in 1..<half { reT[k] = re[k] * mk[k]; imT[k] = im[k] * mk[k] }
                        inverseAdd(re: reT, im: imT, start: start, into: out)
                    }
                }
                for i in 0..<n {
                    let j = start + i
                    if j >= 0 && j < count { wsum[j] += win[i] * win[i] }
                }
                if f % 256 == 0 { progress(0.25 + 0.73 * Double(f) / Double(frames)) }
            }
        } }

        // 3) normalisation des fenêtres et part d'énergie de chaque partie
        var resL = [[Float]](), resR = [[Float]](), energy = [Float]()
        for s in 0..<stems {
            for i in 0..<count { let w = wsum[i]; if w > 1e-6 { outL[s][i] /= w; outR[s][i] /= w } }
            var e1: Float = 0, e2: Float = 0
            vDSP_svesq(outL[s], 1, &e1, vDSP_Length(count))
            vDSP_svesq(outR[s], 1, &e2, vDSP_Length(count))
            energy.append(e1 + e2)
            resL.append(Array(UnsafeBufferPointer(start: outL[s], count: count)))
            resR.append(Array(UnsafeBufferPointer(start: outR[s], count: count)))
        }
        let tot = max(1e-12, energy.reduce(0, +))
        progress(1)
        return Stems(l: resL, r: resR, share: energy.map { $0 / tot })
    }
}
