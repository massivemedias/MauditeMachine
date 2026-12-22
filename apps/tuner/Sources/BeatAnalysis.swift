import Foundation

// MARK: - Analyse (Analysis.cpp) : tempo au 1/100 de BPM, phase de la grille, tonalité Camelot

enum DeckAnalysis {
    struct Result { var bpm = 0.0; var firstBeat = 0.0; var key = "" }

    private static func fft(_ re: inout [Double], _ im: inout [Double]) {
        let n = re.count
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var len = 2
        while len <= n {
            let ang = -2 * Double.pi / Double(len)
            let wr = cos(ang), wi = sin(ang)
            var i = 0
            while i < n {
                var cr = 1.0, ci = 0.0
                for k in 0..<(len / 2) {
                    let a = i + k, b = i + k + len / 2
                    let vr = re[b] * cr - im[b] * ci, vi = re[b] * ci + im[b] * cr
                    re[b] = re[a] - vr; im[b] = im[a] - vi
                    re[a] += vr; im[a] += vi
                    let t = cr * wr - ci * wi; ci = cr * wi + ci * wr; cr = t
                }
                i += len
            }
            len <<= 1
        }
    }

    static let majorCamelot = [8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1]
    static let minorCamelot = [5, 12, 7, 2, 9, 4, 11, 6, 1, 8, 3, 10]
    static let majorProfile = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    static let minorProfile = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    private static func correlate(_ chroma: [Double], _ profile: [Double], _ tonic: Int) -> Double {
        let ma = chroma.reduce(0, +) / 12, mb = profile.reduce(0, +) / 12
        var num = 0.0, da = 0.0, db = 0.0
        for i in 0..<12 {
            let a = chroma[(i + tonic) % 12] - ma, b = profile[i] - mb
            num += a * b; da += a * a; db += b * b
        }
        return da > 0 && db > 0 ? num / sqrt(da * db) : 0
    }

    static func analyse(_ mono: [Float], sampleRate: Double) -> Result {
        guard mono.count >= Int(sampleRate * 4), sampleRate > 0 else { return Result() }
        // ramené vers ~11 kHz
        let dec = max(1, Int((sampleRate / 11025).rounded()))
        let sr = sampleRate / Double(dec)
        var x = [Float](repeating: 0, count: mono.count / dec)
        for i in 0..<x.count {
            var s: Float = 0
            for k in 0..<dec { s += mono[i * dec + k] }
            x[i] = s / Float(dec)
        }
        return analyse(decimated: x, sr: sr)
    }

    /// Le signal déjà ramené vers ~11 kHz (mono), à la fréquence sr.
    static func analyse(decimated x: [Float], sr: Double) -> Result {
        var r = Result()
        guard x.count >= Int(sr * 4), sr > 0 else { return r }

        // tempo : flux spectral (log), trames de 1024, pas de 256
        let N = 1024, hop = 256
        let frames = (x.count - N) / hop
        if frames > 64 {
            let win = (0..<N).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(N - 1)) }
            var prev = [Double](repeating: 0, count: N / 2)
            var onset = [Double](repeating: 0, count: frames), lowOnset = onset
            let lowBins = max(2, Int(160.0 * Double(N) / sr))
            var re = [Double](repeating: 0, count: N), im = re
            for f in 0..<frames {
                for i in 0..<N { re[i] = Double(x[f * hop + i]) * win[i]; im[i] = 0 }
                fft(&re, &im)
                var flux = 0.0, lowFlux = 0.0
                for k in 1..<(N / 2) {
                    let m = log1p(100 * sqrt(re[k] * re[k] + im[k] * im[k]))
                    let dd = max(0, m - prev[k])
                    flux += dd
                    if k <= lowBins { lowFlux += dd }
                    prev[k] = m
                }
                onset[f] = flux; lowOnset[f] = lowFlux
            }
            let fr = sr / Double(hop)
            let w = Int(fr)
            func detrend(_ o: [Double]) -> [Double] {
                var out = [Double](repeating: 0, count: frames)
                var acc = 0.0
                for i in 0..<frames {
                    acc += o[i]
                    if i >= w { acc -= o[i - w] }
                    out[i] = max(0, o[i] - acc / Double(min(i + 1, w)))
                }
                return out
            }
            let lowDet = detrend(lowOnset), det = detrend(onset)
            func coef(_ sig: [Double], _ hz: Double) -> (Double, Double) {
                let ang = -2 * Double.pi * hz / fr
                let sr0 = cos(ang), si0 = sin(ang)
                var rr = 1.0, ri = 0.0, sr1 = 0.0, si1 = 0.0
                sig.withUnsafeBufferPointer { s in
                    for i in 0..<frames {
                        sr1 += s[i] * rr; si1 += s[i] * ri
                        let t = rr * sr0 - ri * si0; ri = rr * si0 + ri * sr0; rr = t
                        if i & 1023 == 1023 { let m = sqrt(rr * rr + ri * ri); rr /= m; ri /= m }
                    }
                }
                return (sr1, si1)
            }
            func mag(_ c: (Double, Double)) -> Double { sqrt(c.0 * c.0 + c.1 * c.1) }
            var best = -1.0, bestBpm = 0.0
            var bpm = 85.0
            while bpm <= 175 {
                let hz = bpm / 60
                let score = mag(coef(det, hz)) + 0.5 * mag(coef(det, hz * 2)) + 0.35 * mag(coef(det, hz / 2))
                if score > best { best = score; bestBpm = bpm }
                bpm += 0.05
            }
            var fine = bestBpm, fineBest = -1.0
            bpm = bestBpm - 0.06
            while bpm <= bestBpm + 0.06 {
                let s = mag(coef(det, bpm / 60))
                if s > fineBest { fineBest = s; fine = bpm }
                bpm += 0.005
            }
            if abs(fine - fine.rounded()) < 0.08 { fine = fine.rounded() }
            r.bpm = fine
            let lowEnergy = lowDet.reduce(0, +)
            let s = lowEnergy > 1e-6 ? coef(lowDet, fine / 60) : coef(det, fine / 60)
            let period = 60 / fine
            let latency = Double(N) / 2 / sr
            var t0 = -atan2(s.1, s.0) / (2 * Double.pi * (fine / 60)) + latency
            t0 = fmod(t0, period)
            if t0 < 0 { t0 += period }
            r.firstBeat = attack(x, sr: sr, bpm: fine) ?? t0
        }

        // tonalité : chroma de 65 Hz à 2 kHz, trames de 8192
        let K = 8192
        if x.count > K * 4 {
            var chroma = [Double](repeating: 0, count: 12)
            var re = [Double](repeating: 0, count: K), im = re
            let kmin = Int(65.0 * Double(K) / sr), kmax = Int(2000.0 * Double(K) / sr)
            var start = 0
            while start + K < x.count {
                for i in 0..<K { re[i] = Double(x[start + i]) * (0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(K - 1))); im[i] = 0 }
                fft(&re, &im)
                for k in kmin...kmax {
                    let hz = Double(k) * sr / Double(K)
                    let pc = ((Int((12 * log2(hz / 440)).rounded()) % 12) + 12 + 9) % 12
                    chroma[pc] += sqrt(sqrt(re[k] * re[k] + im[k] * im[k]))
                }
                start += K / 2
            }
            var best = -2.0
            for t in 0..<12 {
                let ma = correlate(chroma, majorProfile, t), mi = correlate(chroma, minorProfile, t)
                if ma > best { best = ma; r.key = "\(majorCamelot[t])B" }
                if mi > best { best = mi; r.key = "\(minorCamelot[t])A" }
            }
        }
        return r
    }

    /// Le premier temps posé sur l'attaque du kick, comme Rekordbox : graves < 200 Hz sans déphasage,
    /// montée de l'enveloppe sur 20 ms repliée sur un temps (moyenne de tous les temps), puis le début
    /// de cette montée (10 %). Essai sur 25 morceaux de Mika : à moins de 10 ms de Rekordbox pour la plupart.
    static func attack(_ x: [Float], sr: Double, bpm: Double) -> Double? {
        let n = x.count, per = 60 / bpm * sr, beat = Int(per)
        guard bpm > 0, n > Int(per * 8), beat > 8 else { return nil }
        let a = Float(1 - exp(-2 * Double.pi * 200 / sr))
        var y = x
        for _ in 0..<2 {                                   // aller puis retour : phase nulle
            var s1: Float = 0, s2: Float = 0
            for i in 0..<n { s1 += a * (y[i] - s1); s2 += a * (s1 - s2); y[i] = s2 }
            s1 = 0; s2 = 0
            for i in stride(from: n - 1, through: 0, by: -1) { s1 += a * (y[i] - s1); s2 += a * (s1 - s2); y[i] = s2 }
        }
        // enveloppe : moyenne glissante de |y| sur 2 ms
        let L = max(1, Int(0.002 * sr))
        var env = [Float](repeating: 0, count: n)
        var acc: Float = 0
        for i in 0..<n {
            acc += abs(y[i]); if i >= L { acc -= abs(y[i - L]) }
            env[i] = acc / Float(min(i + 1, L))
        }
        let w = max(1, Int(0.020 * sr))
        let beats = Int((Double(n - w - beat - 2)) / per)
        guard beats > 8 else { return nil }
        var rise = [Double](repeating: 0, count: beat), g = rise
        for k in 0..<beats {
            let base = Int(Double(k) * per)
            for o in 0..<beat {
                let e = env[base + o]
                g[o] += Double(e)
                rise[o] += Double(env[base + o + w] - e)
            }
        }
        var o = 0
        for i in 1..<beat where rise[i] > rise[o] { o = i }
        let lo = g[o]
        var hi = lo
        for i in o..<(o + 2 * w) { hi = max(hi, g[i % beat]) }
        let lvl = lo + 0.1 * (hi - lo)
        var q = o, steps = 0
        while g[(q + 1) % beat] < lvl && steps < 2 * w { q += 1; steps += 1 }
        var t = Double(q % beat) / sr - 0.004               // écart moyen mesuré face à Rekordbox
        let p = 60 / bpm
        t = fmod(t, p); if t < 0 { t += p }
        return t
    }

    /// Le début net du kick autour d'un premier temps approché : enveloppe pleine bande par ms, chaque temps ramené
    /// à la même force, repliée sur le grid, puis la première montée franche (45 % de la plus forte) entre lo et hi
    /// (ms). `attack` se laisse tirer 20 à 60 ms trop tard par le corps du kick ou la basse. Essai sur 102 morceaux
    /// sans perte de Mika, en partant de `attack` : 82 % à moins de 5 ms du grid de Rekordbox (10 % sans).
    static func kickStart(_ x: [Float], sr: Double, bpm: Double, near first: Double, lo: Int, hi: Int) -> Double? {
        let h = sr / 1000, m = Int(Double(x.count) / h)
        guard bpm > 0, hi > lo, m > 4000 else { return nil }
        var env = [Double](repeating: 0, count: m), top = 0.0
        x.withUnsafeBufferPointer { s in
            for j in 0..<m {
                let a = Int(Double(j) * h), b = min(s.count, max(a + 1, Int(Double(j + 1) * h)))
                var e = 0.0
                for i in a..<b { e += Double(s[i]) * Double(s[i]) }
                env[j] = sqrt(e / Double(b - a)); top = max(top, env[j])
            }
        }
        guard top > 0 else { return nil }
        let pad = 10, from = lo - pad, w = hi - lo + 2 * pad + 1
        var prof = [Double](repeating: 0, count: w)
        var used = 0, at = first * 1000
        while at < Double(m - hi - pad - 2) {
            let b = Int(at.rounded()) + from
            at += 60000 / bpm
            if b < 0 { continue }
            var mx = 0.0
            for i in 0..<w { mx = max(mx, env[b + i]) }
            if mx <= 0.05 * top { continue }                // passage sans rien : ne compte pas
            for i in 0..<w { prof[i] += env[b + i] / mx }
            used += 1
        }
        guard used > 8 else { return nil }
        var rise = [Double](repeating: 0, count: w)
        for j in pad..<(w - pad) {
            rise[j] = (prof[j + 1] + prof[j + 2] + prof[j + 3] + prof[j + 4]
                       - prof[j - 1] - prof[j - 2] - prof[j - 3] - prof[j - 4]) / Double(4 * used)
        }
        let best = rise.max() ?? 0
        guard best > 0.03 else { return nil }                // pas de kick net : on ne touche à rien
        for j in pad..<(w - pad) where rise[j] >= 0.45 * best && rise[j] >= rise[j - 1] && rise[j] >= rise[j + 1] {
            return first + Double(from + j) / 1000
        }
        return nil
    }

    /// Tonalités compatibles (même numéro, +/- 1, relative) : le filtre KEYS.
    static func compatible(_ a: String, _ b: String) -> Bool {
        guard a.count >= 2, b.count >= 2, let na = Int(a.dropLast()), let nb = Int(b.dropLast()) else { return false }
        if na == nb { return true }
        if a.last != b.last { return false }
        let d = (na - nb + 12) % 12
        return d == 1 || d == 11
    }
}
