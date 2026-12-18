import Foundation
import AVFoundation
import os

// MM-DECKS dans Tuner : le moteur du VST3 (plugin/mm-decks/src : Deck, Dsp, Looper, Analysis) porté en Swift.
// Deux platines, la table A / B (gain, EQ à coupure, filtre, fader), 7 effets, le LOOPER, REC DECK / REC MIX.
// Tout l'état est gardé par un seul verrou, pris par le fil audio le temps d'un bloc.

// MARK: - Morceau en mémoire

final class DeckTrack: @unchecked Sendable {
    static let waveRate = 150.0
    let left: UnsafeMutablePointer<Int16>
    let right: UnsafeMutablePointer<Int16>
    let count: Int
    let sampleRate: Double
    let path: String
    let title: String
    let bpm: Double
    let firstBeat: Double
    let key: String
    /// 4 octets par tranche (crête, basses, médiums, aigus), waveRate tranches par seconde
    let wave: [UInt8]

    init(left: UnsafeMutablePointer<Int16>, right: UnsafeMutablePointer<Int16>, count: Int, sampleRate: Double,
         path: String, title: String, bpm: Double, firstBeat: Double, key: String, wave: [UInt8]) {
        self.left = left; self.right = right; self.count = count; self.sampleRate = sampleRate
        self.path = path; self.title = title; self.bpm = bpm; self.firstBeat = firstBeat; self.key = key; self.wave = wave
    }
    deinit { left.deallocate(); right.deallocate() }

    var lengthSec: Double { Double(count) / sampleRate }
    var beatSec: Double { bpm > 0 ? 60 / bpm : 0.5 }
    var waveBins: Int { wave.count / 4 }

    /// Décode le fichier (16 bits stéréo), fabrique la forme d'onde et analyse tempo et tonalité.
    static func decode(path: String, title: String) throws -> DeckTrack {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let fmt = file.processingFormat
        let total = Int(file.length)
        guard total > 16 else { throw EditorError.read }
        let chans = Int(fmt.channelCount)
        let l = UnsafeMutablePointer<Int16>.allocate(capacity: total)
        let r = UnsafeMutablePointer<Int16>.allocate(capacity: total)
        var mono = [Float](); mono.reserveCapacity(total)
        var wb = WaveBuilder(sampleRate: fmt.sampleRate)
        let chunk: AVAudioFrameCount = 1 << 16
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { l.deallocate(); r.deallocate(); throw EditorError.read }
        var at = 0
        while file.framePosition < file.length && at < total {
            do { try file.read(into: buf, frameCount: chunk) } catch { break }
            let n = min(Int(buf.frameLength), total - at)
            if n == 0 { break }
            guard let d = buf.floatChannelData else { break }
            let a = d[0], b = d[chans > 1 ? 1 : 0]
            for i in 0..<n {
                let x = max(-1, min(1, a[i])), y = max(-1, min(1, b[i]))
                l[at + i] = Int16(x * 32767)
                r[at + i] = Int16(y * 32767)
                let m = (x + y) * 0.5
                mono.append(m)
                wb.add(m)
            }
            at += n
        }
        if at < total {
            (l + at).initialize(repeating: 0, count: total - at)
            (r + at).initialize(repeating: 0, count: total - at)
        }
        let res = DeckAnalysis.analyse(mono, sampleRate: fmt.sampleRate)
        return DeckTrack(left: l, right: r, count: total, sampleRate: fmt.sampleRate, path: path, title: title,
                         bpm: res.bpm, firstBeat: res.firstBeat, key: res.key, wave: wb.bytes())
    }
}

/// La forme d'onde de l'écran : par tranche, la crête et les basses (< 200 Hz), médiums et aigus (> 3 kHz).
struct WaveBuilder {
    let per: Int
    let aLo: Float, aHi: Float
    var lo: Float = 0, lp3: Float = 0, pk: Float = 0, bl: Float = 0, bm: Float = 0, bh: Float = 0
    var count = 0
    var v: [Float] = []

    init(sampleRate sr: Double) {
        per = max(1, Int((sr / DeckTrack.waveRate).rounded()))
        aLo = 1 - exp(-2 * .pi * 200 / Float(sr))
        aHi = 1 - exp(-2 * .pi * 3000 / Float(sr))
    }
    mutating func add(_ x: Float) {
        lo += aLo * (x - lo)
        lp3 += aHi * (x - lp3)
        let hi = x - lp3, mid = lp3 - lo
        pk = max(pk, abs(x)); bl = max(bl, abs(lo)); bm = max(bm, abs(mid)); bh = max(bh, abs(hi))
        count += 1
        if count >= per { flush() }
    }
    mutating func flush() {
        v.append(contentsOf: [pk, bl, bm, bh])
        pk = 0; bl = 0; bm = 0; bh = 0; count = 0
    }
    mutating func bytes() -> [UInt8] {
        if count > 0 { flush() }
        var top: [Float] = [1e-4, 1e-4, 1e-4, 1e-4]
        for i in 0..<v.count { top[i % 4] = max(top[i % 4], v[i]) }
        return v.enumerated().map { i, x in UInt8(max(0, min(255, (sqrt(max(0, min(1, x / top[i % 4]))) * 255).rounded()))) }
    }
}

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
        var r = Result()
        guard mono.count >= Int(sampleRate * 4), sampleRate > 0 else { return r }
        // ramené vers ~11 kHz
        let dec = max(1, Int((sampleRate / 11025).rounded()))
        let sr = sampleRate / Double(dec)
        var x = [Float](repeating: 0, count: mono.count / dec)
        for i in 0..<x.count {
            var s: Float = 0
            for k in 0..<dec { s += mono[i * dec + k] }
            x[i] = s / Float(dec)
        }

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
            r.firstBeat = t0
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

    /// Tonalités compatibles (même numéro, +/- 1, relative) : le filtre KEYS.
    static func compatible(_ a: String, _ b: String) -> Bool {
        guard a.count >= 2, b.count >= 2, let na = Int(a.dropLast()), let nb = Int(b.dropLast()) else { return false }
        if na == nb { return true }
        if a.last != b.last { return false }
        let d = (na - nb + 12) % 12
        return d == 1 || d == 11
    }
}

// MARK: - DSP (Dsp.h)

@inline(__always) func dbToGain(_ db: Float) -> Float { db <= -79 ? 0 : pow(10, db / 20) }
func eqKnobToDb(_ v: Float) -> Float {
    if v >= 0.5 { return (v - 0.5) * 12 }
    if v <= 0.02 { return -80 }
    return -40 * pow((0.5 - v) / 0.48, 1.6)
}
func gainKnobToDb(_ v: Float) -> Float { (v - 0.5) * 24 }
func faderToGain(_ v: Float) -> Float { v <= 0 ? 0 : pow(v, 2.2) }
func masterKnobToGain(_ v: Float) -> Float {
    v <= 0 ? 0 : dbToGain(v >= 0.8 ? (v - 0.8) * 20 : -60 * pow((0.8 - v) / 0.8, 1.5))
}

struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    var z1: (Float, Float) = (0, 0), z2: (Float, Float) = (0, 0)

    mutating func reset() { z1 = (0, 0); z2 = (0, 0) }
    private mutating func set(_ nb0: Double, _ nb1: Double, _ nb2: Double, _ na1: Double, _ na2: Double) {
        b0 = Float(nb0); b1 = Float(nb1); b2 = Float(nb2); a1 = Float(na1); a2 = Float(na2)
    }
    mutating func setPeak(_ sr: Double, _ f: Double, _ q: Double, _ db: Double) {
        let A = pow(10, db / 40), w = 2 * Double.pi * f / sr, al = sin(w) / (2 * q), a0 = 1 + al / A
        set((1 + al * A) / a0, (-2 * cos(w)) / a0, (1 - al * A) / a0, (-2 * cos(w)) / a0, (1 - al / A) / a0)
    }
    mutating func setLowPass(_ sr: Double, _ f: Double, _ q: Double) {
        let w = 2 * Double.pi * f / sr, al = sin(w) / (2 * q), c = cos(w), a0 = 1 + al
        set((1 - c) / 2 / a0, (1 - c) / a0, (1 - c) / 2 / a0, -2 * c / a0, (1 - al) / a0)
    }
    mutating func setHighPass(_ sr: Double, _ f: Double, _ q: Double) {
        let w = 2 * Double.pi * f / sr, al = sin(w) / (2 * q), c = cos(w), a0 = 1 + al
        set((1 + c) / 2 / a0, -(1 + c) / a0, (1 + c) / 2 / a0, -2 * c / a0, (1 - al) / a0)
    }
    mutating func setShelf(_ sr: Double, _ f: Double, _ db: Double, low: Bool) {
        let A = pow(10, db / 40), w = 2 * Double.pi * f / sr, c = cos(w)
        let al = sin(w) / 2 * sqrt(2.0), sA = 2 * sqrt(A) * al
        if low {
            let a0 = (A + 1) + (A - 1) * c + sA
            set(A * ((A + 1) - (A - 1) * c + sA) / a0, 2 * A * ((A - 1) - (A + 1) * c) / a0, A * ((A + 1) - (A - 1) * c - sA) / a0,
                -2 * ((A - 1) + (A + 1) * c) / a0, ((A + 1) + (A - 1) * c - sA) / a0)
        } else {
            let a0 = (A + 1) - (A - 1) * c + sA
            set(A * ((A + 1) + (A - 1) * c + sA) / a0, -2 * A * ((A - 1) + (A + 1) * c) / a0, A * ((A + 1) + (A - 1) * c - sA) / a0,
                2 * ((A - 1) - (A + 1) * c) / a0, ((A + 1) - (A - 1) * c - sA) / a0)
        }
    }
    @inline(__always) mutating func process(_ x: Float, _ ch: Int) -> Float {
        if ch == 0 {
            let y = b0 * x + z1.0
            z1.0 = b1 * x - a1 * y + z2.0
            z2.0 = b2 * x - a2 * y
            return y
        }
        let y = b0 * x + z1.1
        z1.1 = b1 * x - a1 * y + z2.1
        z2.1 = b2 * x - a2 * y
        return y
    }
}

/// Une voie de la table : gain, EQ 3 bandes à coupure totale, filtre bipolaire, fader, crête.
struct ChannelStrip {
    var sr = 44100.0
    var low = Biquad(), mid = Biquad(), high = Biquad(), filt = Biquad()
    var lastLow: Float = 99, lastMid: Float = 99, lastHigh: Float = 99, lastFilt: Float = 99
    var gainSm: Float = 1, faderSm: Float = 1
    var peakL: Float = 0, peakR: Float = 0

    mutating func prepare(_ s: Double) {
        sr = s
        low.reset(); mid.reset(); high.reset(); filt.reset()
        lastLow = 99; lastMid = 99; lastHigh = 99; lastFilt = 99
    }

    mutating func process(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int,
                          gain: Float, hi: Float, mid midK: Float, low lowK: Float, filter: Float, fader: Float) {
        if lowK != lastLow { low.setShelf(sr, 220, Double(eqKnobToDb(lowK)), low: true); lastLow = lowK }
        if midK != lastMid { mid.setPeak(sr, 1000, 0.7, Double(eqKnobToDb(midK))); lastMid = midK }
        if hi != lastHigh { high.setShelf(sr, 3200, Double(eqKnobToDb(hi)), low: false); lastHigh = hi }
        let filterOn = abs(filter - 0.5) > 0.02
        if filterOn && filter != lastFilt {
            if filter < 0.5 { filt.setLowPass(sr, 80 * pow(250, Double(filter) / 0.48), 1.1) }
            else { filt.setHighPass(sr, 20 * pow(400, (Double(filter) - 0.52) / 0.48), 1.1) }
            lastFilt = filter
        }
        if !filterOn { lastFilt = 99; filt.reset() }
        let gT = dbToGain(gainKnobToDb(gain)), fT = faderToGain(fader)
        var pL: Float = 0, pR: Float = 0
        for i in 0..<n {
            gainSm += 0.002 * (gT - gainSm)
            faderSm += 0.002 * (fT - faderSm)
            var l = L[i] * gainSm, r = R[i] * gainSm
            l = high.process(mid.process(low.process(l, 0), 0), 0)
            r = high.process(mid.process(low.process(r, 1), 1), 1)
            if filterOn { l = filt.process(l, 0); r = filt.process(r, 1) }
            l *= faderSm; r *= faderSm
            L[i] = l; R[i] = r
            pL = max(pL, abs(l)); pR = max(pR, abs(r))
        }
        peakL = pL; peakR = pR
    }
}

/// La réverbe de la table : Freeverb (comme juce::Reverb), 8 filtres en peigne et 4 passe-tout par côté.
struct Freeverb {
    private var combL: [[Float]] = [], combR: [[Float]] = []
    private var combPos = [Int](repeating: 0, count: 8), combLast = [Float](repeating: 0, count: 16)
    private var apL: [[Float]] = [], apR: [[Float]] = []
    private var apPos = [Int](repeating: 0, count: 4)
    var feedback: Float = 0.86 * 0.28 + 0.7
    var damp: Float = 0.45 * 0.4

    mutating func prepare(_ sr: Double) {
        let k = sr / 44100
        let combs = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617], aps = [556, 441, 341, 225]
        combL = combs.map { [Float](repeating: 0, count: max(1, Int(Double($0) * k))) }
        combR = combs.map { [Float](repeating: 0, count: max(1, Int(Double($0 + 23) * k))) }
        apL = aps.map { [Float](repeating: 0, count: max(1, Int(Double($0) * k))) }
        apR = aps.map { [Float](repeating: 0, count: max(1, Int(Double($0 + 23) * k))) }
        combPos = [Int](repeating: 0, count: 8); apPos = [Int](repeating: 0, count: 4)
        combLast = [Float](repeating: 0, count: 16)
    }

    /// Mouillé seul, en place (largeur 1, wet 1, dry 0).
    mutating func process(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int) {
        guard !combL.isEmpty else { return }
        let gain: Float = 0.015, wet: Float = 3   // wet1 = 0.5 * 3 * (1 + 1), wet2 = 0
        for i in 0..<n {
            let input = (L[i] + R[i]) * gain
            var oL: Float = 0, oR: Float = 0
            for j in 0..<8 {
                let p = combPos[j]
                // la même position pour L et R, chacun dans sa longueur
                let pl = p % combL[j].count, pr = p % combR[j].count
                let yl = combL[j][pl]
                combLast[j] = yl * (1 - damp) + combLast[j] * damp
                combL[j][pl] = input + combLast[j] * feedback
                oL += yl
                let yr = combR[j][pr]
                combLast[8 + j] = yr * (1 - damp) + combLast[8 + j] * damp
                combR[j][pr] = input + combLast[8 + j] * feedback
                oR += yr
                combPos[j] = p + 1 >= combL[j].count * combR[j].count ? 0 : p + 1
            }
            for j in 0..<4 {
                let p = apPos[j]
                let pl = p % apL[j].count, pr = p % apR[j].count
                let bl = apL[j][pl]; apL[j][pl] = oL + bl * 0.5; oL = bl - oL
                let br = apR[j][pr]; apR[j][pr] = oR + br * 0.5; oR = br - oR
                apPos[j] = p + 1 >= apL[j].count * apR[j].count ? 0 : p + 1
            }
            L[i] = oL * wet
            R[i] = oR * wet
        }
    }
}

/// Les 7 effets de la table : OVERDRIVE, CRUSH, CHORUS, FLANGER, TRANS, DUB ECHO, REVERB.
struct FxRack {
    static let count = 7
    var sr = 44100.0
    var echoL: [Float] = [], echoR: [Float] = [], modL: [Float] = [], modR: [Float] = []
    var wetL = [Float](repeating: 0, count: 1024), wetR = [Float](repeating: 0, count: 1024)
    var echoPos = 0, modPos = 0, echoTail = 0, reverbTail = 0, crushCount = 0
    var crushHold: (Float, Float) = (0, 0), flFb: (Float, Float) = (0, 0), transGain: Float = 1
    var chPh = 0.0, flPh = 0.0, phase = 0.0
    var echoLp = Biquad(), echoHp = Biquad()
    var reverb = Freeverb()

    mutating func prepare(_ s: Double) {
        sr = s
        let maxDelay = Int(sr * 4.2) + 8
        echoL = [Float](repeating: 0, count: maxDelay); echoR = echoL
        let mod = Int(sr * 0.05) + 8
        modL = [Float](repeating: 0, count: mod); modR = modL
        echoPos = 0; modPos = 0
        reverb.prepare(sr)
        echoLp.setLowPass(sr, 2600, 0.6); echoHp.setHighPass(sr, 180, 0.6)
        echoLp.reset(); echoHp.reset()
        crushHold = (0, 0); crushCount = 0; phase = 0; transGain = 1
    }

    private func read(_ b: [Float], _ pos: Int, _ delay: Float) -> Float {
        let size = b.count
        var rp = Float(pos) - delay
        while rp < 0 { rp += Float(size) }
        let i0 = Int(rp), fr = rp - Float(i0)
        return b[i0 % size] * (1 - fr) + b[(i0 + 1) % size] * fr
    }

    mutating func process(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ amt: [Float], timeSec: Double) {
        guard n <= wetL.count, !echoL.isEmpty else { return }
        if amt[0] > 0.001 {
            let a = amt[0], drive = 1 + a * 24, comp = 1 / tanh(drive * 0.5)
            for i in 0..<n {
                L[i] = L[i] * (1 - a) + a * tanh(L[i] * drive) * comp * 0.5
                R[i] = R[i] * (1 - a) + a * tanh(R[i] * drive) * comp * 0.5
            }
        }
        if amt[1] > 0.001 {
            let a = amt[1], levels = pow(2, 16 - a * 12), hold = 1 + Int(a * a * 23)
            for i in 0..<n {
                crushCount += 1
                if crushCount >= hold {
                    crushCount = 0
                    crushHold = ((L[i] * levels).rounded() / levels, (R[i] * levels).rounded() / levels)
                }
                L[i] = L[i] * (1 - a) + crushHold.0 * a
                R[i] = R[i] * (1 - a) + crushHold.1 * a
            }
        }
        if amt[2] > 0.001 || amt[3] > 0.001 {
            let size = modL.count
            let ac = amt[2], af = amt[3]
            let flangeHz = max(0.05, 1 / max(0.05, timeSec * 8))
            for i in 0..<n {
                let inL = L[i] + flFb.0 * 0.65 * af, inR = R[i] + flFb.1 * 0.65 * af
                modL[modPos] = inL; modR[modPos] = inR
                chPh += 0.8 / sr; flPh += flangeHz / sr
                if chPh >= 1 { chPh -= 1 }
                if flPh >= 1 { flPh -= 1 }
                let sL = Float(sin(2 * Double.pi * chPh)), sR = Float(sin(2 * Double.pi * (chPh + 0.25)))
                let dcL = Float(sr) * (0.014 + 0.004 * sL), dcR = Float(sr) * (0.014 + 0.004 * sR)
                let fl = Float(0.5 - 0.5 * cos(2 * Double.pi * flPh))
                let df = Float(sr) * (0.0008 + 0.0045 * fl)
                let cL = read(modL, modPos, dcL), cR = read(modR, modPos, dcR)
                let fL = read(modL, modPos, df), fR = read(modR, modPos, df)
                flFb = (fL, fR)
                let norm = 1 / (1 + 0.35 * ac + 0.5 * af)
                L[i] = (L[i] + 0.7 * ac * cL + af * fL) * norm
                R[i] = (R[i] + 0.7 * ac * cR + af * fR) * norm
                modPos = (modPos + 1) % size
            }
        }
        if amt[4] > 0.001 {
            let a = amt[4]
            let inc = 1 / max(0.01, timeSec * sr * 0.5)
            for i in 0..<n {
                phase += inc
                if phase >= 1 { phase -= 1 }
                let target: Float = phase < 0.5 ? 1 : 1 - a
                transGain += 0.01 * (target - transGain)
                L[i] *= transGain; R[i] *= transGain
            }
        } else { transGain = 1 }
        do {
            let a = amt[5]
            let size = echoL.count
            let d = max(1, min(size - 1, Int(timeSec * sr)))
            if a > 0.001 || echoTail > 0 {
                let fb = 0.35 + 0.5 * a
                for i in 0..<n {
                    let rp = (echoPos - d + size) % size
                    let eL = echoL[rp], eR = echoR[rp]
                    let fL = echoHp.process(echoLp.process(eL, 0), 0), fR = echoHp.process(echoLp.process(eR, 1), 1)
                    echoL[echoPos] = L[i] * a + fR * fb
                    echoR[echoPos] = R[i] * a + fL * fb
                    L[i] += eL * 0.8; R[i] += eR * 0.8
                    echoPos = (echoPos + 1) % size
                }
                echoTail = a > 0.001 ? Int(sr * 8) : max(0, echoTail - n)
            }
        }
        do {
            let a = amt[6]
            if a > 0.001 || reverbTail > 0 {
                wetL.withUnsafeMutableBufferPointer { wl in
                    wetR.withUnsafeMutableBufferPointer { wr in
                        let pl = wl.baseAddress!, pr = wr.baseAddress!
                        for i in 0..<n { pl[i] = L[i] * a; pr[i] = R[i] * a }
                        reverb.process(pl, pr, n)
                        for i in 0..<n { L[i] += pl[i] * 0.6; R[i] += pr[i] * 0.6 }
                    }
                }
                reverbTail = a > 0.001 ? Int(sr * 6) : max(0, reverbTail - n)
            }
        }
    }
}

// MARK: - LOOPER (Looper.h)

struct DeckLooper {
    enum State: Int { case empty, armed, recording, playing, stopped, overdub }
    enum Cmd { case rec, playStop, clear }
    var L: [Float] = [], R: [Float] = []
    var sr = 0.0
    var xf = 480, len = 0, pos = 0, recPos = 0, target = 0
    var state = State.empty
    var cmd: Cmd?
    var progress: Float = 0
    var lengthSec = 0.0

    mutating func prepare(_ s: Double) {
        if s != sr || L.isEmpty {
            sr = s
            L = [Float](repeating: 0, count: Int(sr * 40)); R = L
            state = .empty; len = 0
        }
        xf = max(16, Int(sr * 0.010))
    }

    private mutating func finish(_ length0: Int) {
        let length = max(xf * 2, length0)
        let extra = min(xf, recPos - length)
        if extra > 0 {
            for k in 0..<extra {
                let a = Float(k) / Float(extra)
                L[k] = L[k] * a + L[length + k] * (1 - a)
                R[k] = R[k] * a + R[length + k] * (1 - a)
            }
        }
        len = length
        pos = max(0, extra) % len
        lengthSec = Double(len) / sr
        state = .playing
    }

    mutating func process(_ srcL: UnsafePointer<Float>, _ srcR: UnsafePointer<Float>, _ outL: UnsafeMutablePointer<Float>,
                          _ outR: UnsafeMutablePointer<Float>, _ n: Int, bars: Int, bpm: Double, toBeat: Double, level: Float) {
        guard !L.isEmpty else { return }
        if let c = cmd {
            cmd = nil
            switch c {
            case .rec:
                switch state {
                case .empty, .stopped:
                    state = .armed
                    target = max(xf * 4, min(L.count - xf - 1, Int((Double(bars * 4) * 60 / max(40, bpm) * sr).rounded())))
                case .armed: state = len > 0 ? .stopped : .empty
                case .recording: finish(recPos - xf)
                case .playing: state = .overdub
                case .overdub: state = .playing
                }
            case .playStop:
                switch state {
                case .playing, .overdub: state = .stopped
                case .stopped where len > 0: state = .playing; pos = 0
                case .recording: finish(recPos - xf)
                case .armed: state = len > 0 ? .stopped : .empty
                default: break
                }
            case .clear:
                state = .empty; len = 0; lengthSec = 0
            }
        }
        var i = 0
        if state == .armed {
            let start = toBeat < 0 ? 0 : Int(ceil(toBeat))
            if start >= n { return }
            i = max(0, start)
            state = .recording
            recPos = 0
        }
        if state == .recording {
            while i < n {
                L[recPos] = srcL[i]; R[recPos] = srcR[i]
                recPos += 1
                i += 1
                if recPos >= target + xf { finish(target); break }
            }
            progress = len > 0 ? Float(pos) / Float(len) : Float(recPos) / Float(max(1, target))
            if state != .playing { return }
        }
        if state == .playing || state == .overdub {
            let dub = state == .overdub
            while i < n {
                if dub { L[pos] += srcL[i]; R[pos] += srcR[i] }
                outL[i] += L[pos] * level
                outR[i] += R[pos] * level
                pos += 1
                if pos >= len { pos = 0 }
                i += 1
            }
            progress = Float(pos) / Float(max(1, len))
        }
    }
}

// MARK: - Une platine (Deck.cpp)

final class DeckCore {
    static let hotCues = 4
    static let secPerRev = 1.8

    var track: DeckTrack?
    var loading = false
    var error = ""
    var pos = 0.0
    var pendingSeek = -1.0
    var cuePos = 0.0
    var loopStart = -1.0, loopEnd = -1.0
    var loopBeatsActive = 0
    var playing = false, cuePreview = false, syncOn = false, jogHeld = false, alignRequest = false
    var bend = 0
    var jogPending = 0.0
    var sample: (l: [Float], r: [Float])?
    var sampleSr = 44100.0
    var samplePos = -1.0
    var lastRate = 1.0
    var hot = [Double](repeating: -1, count: 4)
    private var hostSr = 44100.0, bendSm = 0.0, jogSpeed = 0.0

    func setTrack(_ t: DeckTrack?) {
        playing = false; cuePreview = false
        loopStart = -1; loopEnd = -1; loopBeatsActive = 0
        track = t
        hot = [-1, -1, -1, -1]
        cuePos = 0; pendingSeek = 0
        loading = false
    }

    func setPlaying(_ b: Bool) { guard track != nil else { return }; cuePreview = false; playing = b }
    func togglePlay() { setPlaying(!playing) }

    func snap(_ t: DeckTrack, _ p: Double) -> Double {
        guard t.bpm > 0 else { return p }
        let beat = t.beatSec * t.sampleRate, first = t.firstBeat * t.sampleRate
        let k = ((p - first) / beat).rounded()
        let s = first + k * beat
        return abs(s - p) < beat * 0.25 && s >= 0 ? s : p
    }

    func cueDown() {
        guard let t = track else { return }
        if playing && !cuePreview { playing = false; pendingSeek = cuePos; return }
        if abs(pos - cuePos) < t.sampleRate * 0.02 { cuePreview = true; playing = true }
        else { let c = snap(t, pos); cuePos = c; pendingSeek = c }
    }
    func cueUp() {
        if cuePreview { cuePreview = false; playing = false; pendingSeek = cuePos }
    }

    func hotCuePress(_ i: Int) {
        guard let t = track, i >= 0, i < 4 else { return }
        let h = hot[i]
        if h < 0 { hot[i] = snap(t, pos); return }
        if loopStart >= 0 && (h < loopStart || h >= loopEnd) { loopStart = -1; loopEnd = -1; loopBeatsActive = 0 }
        pendingSeek = h; cuePreview = false; playing = true
    }
    func hotCueSec(_ i: Int) -> Double {
        guard let t = track, hot[i] >= 0 else { return -1 }
        return hot[i] / t.sampleRate
    }

    func loopBeats(_ beats: Int) {
        guard let t = track else { return }
        if loopBeatsActive == beats { loopStart = -1; loopEnd = -1; loopBeatsActive = 0; return }
        let beat = t.beatSec * t.sampleRate, first = t.firstBeat * t.sampleRate
        var start = pos
        if t.bpm > 0 { start = first + floor((pos - first) / beat) * beat }
        if loopBeatsActive > 0 && loopStart >= 0 { start = loopStart }
        loopStart = max(0, start)
        loopEnd = max(0, start) + Double(beats) * beat
        loopBeatsActive = beats
    }

    func seekSeconds(_ s: Double) {
        guard let t = track else { return }
        pendingSeek = max(0, min(Double(t.count - 1), s * t.sampleRate))
    }

    func captureSample() {
        guard let t = track else { return }
        let len = Int(min(Double(t.count), 4 * t.beatSec * t.sampleRate))
        guard len >= 16 else { return }
        let start = max(0, min(max(0, t.count - len), Int(pos)))
        var l = [Float](repeating: 0, count: len), r = l
        for i in 0..<len { l[i] = Float(t.left[start + i]) / 32768; r[i] = Float(t.right[start + i]) / 32768 }
        let fade = min(len / 4, 256)
        for i in 0..<fade {
            let g = Float(i) / Float(fade)
            l[i] *= g; r[i] *= g
            l[len - 1 - i] *= g; r[len - 1 - i] *= g
        }
        sampleSr = t.sampleRate
        sample = (l, r)
    }
    func playSample() { if sample != nil { samplePos = 0 } }

    var positionSec: Double { track.map { pos / $0.sampleRate } ?? 0 }
    func effectiveBpm(_ pf: Double) -> Double { (track?.bpm ?? 0) > 0 ? track!.bpm * pf : 0 }
    func beatPhase() -> Double {
        guard let t = track, t.bpm > 0 else { return -1 }
        let beat = t.beatSec * t.sampleRate
        let ph = fmod((pos - t.firstBeat * t.sampleRate) / beat, 1)
        return ph < 0 ? ph + 1 : ph
    }
    func alignTo(_ phase: Double) {
        guard let t = track, t.bpm > 0, phase >= 0 else { return }
        let beat = t.beatSec * t.sampleRate
        var d = phase - beatPhase()
        if d > 0.5 { d -= 1 }
        if d < -0.5 { d += 1 }
        pendingSeek = max(0, pos + d * beat)
    }

    func prepare(_ sr: Double) { hostSr = sr; bendSm = 0; jogSpeed = 0 }

    @inline(__always) private func hermite(_ d: UnsafeMutablePointer<Int16>, _ len: Int, _ p: Double) -> Float {
        let i = Int(p)
        let f = Float(p - Double(i))
        @inline(__always) func at(_ k: Int) -> Float { k >= 0 && k < len ? Float(d[k]) * (1 / 32768) : 0 }
        let y0 = at(i - 1), y1 = at(i), y2 = at(i + 1), y3 = at(i + 2)
        let c1 = 0.5 * (y2 - y0), c2 = y0 - 2.5 * y1 + 2 * y2 - 0.5 * y3, c3 = 0.5 * (y3 - y0) + 1.5 * (y1 - y2)
        return ((c3 * f + c2) * f + c1) * f + y1
    }
    @inline(__always) private func hermiteF(_ d: [Float], _ p: Double) -> Float {
        let len = d.count, i = Int(p)
        let f = Float(p - Double(i))
        @inline(__always) func at(_ k: Int) -> Float { k >= 0 && k < len ? d[k] : 0 }
        let y0 = at(i - 1), y1 = at(i), y2 = at(i + 1), y3 = at(i + 2)
        let c1 = 0.5 * (y2 - y0), c2 = y0 - 2.5 * y1 + 2 * y2 - 0.5 * y3, c3 = 0.5 * (y3 - y0) + 1.5 * (y1 - y2)
        return ((c3 * f + c2) * f + c1) * f + y1
    }

    func render(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, pitch pf: Double) {
        L.update(repeating: 0, count: n)
        R.update(repeating: 0, count: n)
        guard let t = track, t.count >= 4 else { jogPending = 0; return }
        let len = t.count
        var p = pendingSeek >= 0 ? pendingSeek : pos
        pendingSeek = -1
        let base = t.sampleRate / hostSr
        let jogFrames = jogPending * DeckCore.secPerRev * t.sampleRate
        jogPending = 0
        let isPlaying = playing
        let jogInc = jogFrames / Double(n)
        if !isPlaying { jogSpeed += 0.5 * (jogInc - jogSpeed) } else { jogSpeed = 0 }
        let bendTarget = 0.04 * Double(bend)
        let looping = loopStart >= 0 && loopEnd > loopStart
        var rate = 0.0
        for i in 0..<n {
            bendSm += 0.0008 * (bendTarget - bendSm)
            let inc = isPlaying ? base * pf * (1 + bendSm) + jogInc : jogSpeed
            if abs(inc) < 1e-9 && !isPlaying { break }
            if p >= 0 && p < Double(len) {
                L[i] = hermite(t.left, len, p)
                R[i] = hermite(t.right, len, p)
            }
            p += inc
            rate = inc / base
            if looping && p >= loopEnd { p -= loopEnd - loopStart }
            if p < 0 { p = 0 }
            if p >= Double(len - 1) { p = Double(len - 1); playing = false; break }
        }
        pos = p
        lastRate = rate
        if samplePos >= 0, let s = sample {
            var sp = samplePos
            let inc = (sampleSr / hostSr) * pf
            let sl = s.l.count
            var i = 0
            while i < n && sp >= 0 {
                L[i] += hermiteF(s.l, sp); R[i] += hermiteF(s.r, sp)
                sp += inc
                if sp >= Double(sl - 1) { sp = -1 }
                i += 1
            }
            samplePos = sp
        }
    }
}

// MARK: - Enregistreur (REC DECK, REC MIX) : WAV 24 bits dans ~/Music/MM-DECKS

final class DeckRecorder {
    private(set) var url: URL?
    private var pending: [Float] = []   // entrelacé, rempli par le fil audio
    private var file: AVAudioFile?
    private var started = Date()
    var active: Bool { url != nil }
    var elapsed: Double { active ? Date().timeIntervalSince(started) : 0 }

    func start(_ u: URL, sampleRate: Double) -> Bool {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ]
        guard let f = try? AVAudioFile(forWriting: u, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false) else { return false }
        file = f; url = u; started = Date(); pending = []
        pending.reserveCapacity(Int(sampleRate) * 4)
        return true
    }

    /// Fil audio (sous le verrou du moteur).
    func write(_ L: UnsafePointer<Float>, _ R: UnsafePointer<Float>, _ n: Int) {
        guard url != nil else { return }
        for i in 0..<n { pending.append(L[i]); pending.append(R[i]) }
    }

    /// Prend ce qui attend (sous le verrou), pour l'écrire hors du fil audio.
    func take() -> (AVAudioFile, [Float])? {
        guard let f = file, !pending.isEmpty else { return nil }
        let p = pending
        pending.removeAll(keepingCapacity: true)
        return (f, p)
    }

    func stop() -> (AVAudioFile, [Float], URL)? {
        guard let f = file, let u = url else { return nil }
        let p = pending
        pending = []; file = nil; url = nil
        return (f, p, u)
    }

    static func flush(_ f: AVAudioFile, _ p: [Float]) {
        let n = p.count / 2
        guard n > 0, let fmt = AVAudioFormat(standardFormatWithSampleRate: f.processingFormat.sampleRate, channels: 2),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)), let d = buf.floatChannelData else { return }
        for i in 0..<n { d[0][i] = p[2 * i]; d[1][i] = p[2 * i + 1] }
        buf.frameLength = AVAudioFrameCount(n)
        try? f.write(from: buf)
    }
}

// MARK: - Le moteur : les deux platines, la table, les effets, le LOOPER

struct MixerParams {
    var gain: [Float] = [0.5, 0.5], hi: [Float] = [0.5, 0.5], mid: [Float] = [0.5, 0.5], low: [Float] = [0.5, 0.5]
    var filter: [Float] = [0.5, 0.5], fader: [Float] = [0.8, 0.8]
    var master: Float = 0.8
    var fx: [Float] = [0, 0, 0, 0, 0, 0, 0]
    var fxTime = 1          // 1/4, 1/2, 3/4, 1, 2, 4 temps
    var fxTo = 4            // 2 = A, 3 = B, 4 = ALL
    var pitch: [Float] = [0, 0]   // -1...1 = -8 % ... +8 %
    var looperBars = 2      // 1, 2, 4, 8 mesures
    var looperLevel: Float = 0.8
}

final class DecksEngine: @unchecked Sendable {
    static let shared = DecksEngine()
    static let pitchRange = 0.08
    static let fxTimes = [0.25, 0.5, 0.75, 1.0, 2.0, 4.0]
    static let fxTimeNames = ["1/4", "1/2", "3/4", "1", "2", "4"]
    static let looperBarsValues = [1, 2, 4, 8]

    private let lockPtr: UnsafeMutablePointer<os_unfair_lock> = {
        let p = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        p.initialize(to: os_unfair_lock())
        return p
    }()
    @discardableResult
    func locked<T>(_ f: () -> T) -> T {
        os_unfair_lock_lock(lockPtr); defer { os_unfair_lock_unlock(lockPtr) }
        return f()
    }

    let decks = [DeckCore(), DeckCore()]
    var params = MixerParams()
    var looper = DeckLooper()
    var syncPitch: [Double] = [0, 0]
    var meters: [Float] = [0, 0, 0, 0]       // A L, A R, B L, B R
    var masterMeters: [Float] = [0, 0]
    var shownBpm = 120.0
    let recDeck = [DeckRecorder(), DeckRecorder()]
    let recMix = DeckRecorder()
    var lastRecording: URL?

    private var strips = [ChannelStrip(), ChannelStrip()]
    private var fx = FxRack()
    private var sr = 44100.0
    private static let block = 512
    private let buf: [UnsafeMutablePointer<Float>] = (0..<8).map { _ in
        let p = UnsafeMutablePointer<Float>.allocate(capacity: DecksEngine.block); p.initialize(repeating: 0, count: DecksEngine.block); return p
    }
    private var engine: AVAudioEngine?
    private var source: AVAudioSourceNode?
    private var writer: Timer?

    var isRunning: Bool { engine?.isRunning ?? false }

    /// Démarre la sortie audio (à l'ouverture de la fenêtre MM-DECKS).
    func start() {
        guard engine == nil else { if engine?.isRunning == false { try? engine?.start() }; return }
        let e = AVAudioEngine()
        let out = e.outputNode.outputFormat(forBus: 0)
        sr = out.sampleRate > 0 ? out.sampleRate : 44100
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2) else { return }
        locked {
            for d in decks { d.prepare(sr) }
            for i in 0..<2 { strips[i].prepare(sr) }
            fx.prepare(sr)
            looper.prepare(sr)
        }
        let src = AVAudioSourceNode(format: fmt) { [unowned self] _, _, frameCount, abl -> OSStatus in
            let list = UnsafeMutableAudioBufferListPointer(abl)
            let n = Int(frameCount)
            guard list.count >= 1, let l = list[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let r = list.count > 1 ? (list[1].mData?.assumingMemoryBound(to: Float.self) ?? l) : l
            self.render(l, r, n)
            return noErr
        }
        e.attach(src)
        e.connect(src, to: e.mainMixerNode, format: fmt)
        do { try e.start() } catch { return }
        engine = e; source = src
        writer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.flushRecordings() }
    }

    /// Arrête les platines (une autre source de Tuner démarre).
    func stopAll() {
        locked { for d in decks { d.playing = false; d.cuePreview = false } }
    }

    var anyPlaying: Bool { locked { decks.contains { $0.playing } } }

    func pitchFactor(_ d: Int) -> Double {
        decks[d].syncOn ? 1 + syncPitch[d] * DecksEngine.pitchRange : 1 + Double(params.pitch[d]) * DecksEngine.pitchRange
    }

    private func render(_ outL: UnsafeMutablePointer<Float>, _ outR: UnsafeMutablePointer<Float>, _ total: Int) {
        os_unfair_lock_lock(lockPtr); defer { os_unfair_lock_unlock(lockPtr) }
        // SYNC : la platine en SYNC suit l'autre
        for d in 0..<2 {
            let deck = decks[d]
            guard deck.syncOn, let t = deck.track, t.bpm > 0 else { continue }
            let other = decks[1 - d]
            let otherOk = (other.track?.bpm ?? 0) > 0
            let follow = otherOk && (!other.syncOn || (other.playing && !deck.playing))
            if follow, let ot = other.track {
                let of = other.syncOn ? 1 + syncPitch[1 - d] * DecksEngine.pitchRange : 1 + Double(params.pitch[1 - d]) * DecksEngine.pitchRange
                syncPitch[d] = (ot.bpm * of / t.bpm - 1) / DecksEngine.pitchRange
                let phase = other.playing ? other.beatPhase() : -1
                if deck.alignRequest { deck.alignRequest = false; if phase >= 0 && deck.playing { deck.alignTo(phase) } }
            } else if !follow && !other.syncOn {
                syncPitch[d] = Double(params.pitch[d])
            }
        }
        let p = params
        var offset = 0
        while offset < total {
            let n = min(DecksEngine.block, total - offset)
            // le tempo des effets et du LOOPER : la platine qui joue le plus fort
            var bpm = shownBpm, toBeat = -1.0, best: Float = 0
            for d in 0..<2 where decks[d].playing {
                let b = decks[d].effectiveBpm(pitchFactor(d))
                let lvl = faderToGain(p.fader[d]) + 0.001
                let ph = decks[d].beatPhase()
                if b > 0 && lvl > best {
                    best = lvl; bpm = b
                    toBeat = ph >= 0 ? (ph < 1e-6 ? 0 : (1 - ph)) * 60 / b * sr : -1
                }
            }
            shownBpm = bpm
            for d in 0..<2 {
                let L = buf[2 + d * 2], R = buf[3 + d * 2]
                decks[d].render(L, R, n, pitch: pitchFactor(d))
                recDeck[d].write(L, R, n)
            }
            let fxSec = DecksEngine.fxTimes[max(0, min(5, p.fxTime))] * 60 / max(40, bpm)
            for c in 0..<2 {
                let L = buf[2 + c * 2], R = buf[3 + c * 2]
                strips[c].process(L, R, n, gain: p.gain[c], hi: p.hi[c], mid: p.mid[c], low: p.low[c], filter: p.filter[c], fader: p.fader[c])
                if p.fxTo == c + 2 { fx.process(L, R, n, p.fx, timeSec: fxSec) }
                meters[c * 2] = strips[c].peakL; meters[c * 2 + 1] = strips[c].peakR
            }
            let mL = buf[0], mR = buf[1], cL = buf[6], cR = buf[7]
            for i in 0..<n {
                mL[i] = buf[2][i] + buf[4][i]
                mR[i] = buf[3][i] + buf[5][i]
            }
            if p.fxTo != 2 && p.fxTo != 3 { fx.process(mL, mR, n, p.fx, timeSec: fxSec) }
            cL.update(from: mL, count: n); cR.update(from: mR, count: n)
            looper.process(cL, cR, mL, mR, n, bars: DecksEngine.looperBarsValues[max(0, min(3, p.looperBars))], bpm: bpm, toBeat: toBeat,
                           level: masterKnobToGain(p.looperLevel))
            let mg = masterKnobToGain(p.master)
            var pkL: Float = 0, pkR: Float = 0
            let oL = outL + offset, oR = outR + offset
            for i in 0..<n {
                var l = mL[i] * mg, r = mR[i] * mg
                if abs(l) > 0.9 { l = (l > 0 ? 1 : -1) * (0.9 + 0.1 * tanh((abs(l) - 0.9) * 10)) }
                if abs(r) > 0.9 { r = (r > 0 ? 1 : -1) * (0.9 + 0.1 * tanh((abs(r) - 0.9) * 10)) }
                oL[i] = l; oR[i] = r
                pkL = max(pkL, abs(l)); pkR = max(pkR, abs(r))
            }
            masterMeters = [pkL, pkR]
            recMix.write(oL, oR, n)
            offset += n
        }
    }

    // MARK: Chargement

    func load(_ d: Int, path: String, title: String) {
        locked { decks[d].loading = true; decks[d].error = "" }
        Task.detached(priority: .userInitiated) {
            do {
                let t = try DeckTrack.decode(path: path, title: title)
                DeckAnalysisCache.shared.store(path: path, bpm: t.bpm, key: t.key)
                let cues = DeckAnalysisCache.shared.cues(for: path)
                DecksEngine.shared.locked {
                    let deck = DecksEngine.shared.decks[d]
                    deck.setTrack(t)
                    if t.bpm > 0 { deck.pendingSeek = 0 }
                    for i in 0..<4 where cues[i] >= 0 { deck.hot[i] = min(Double(t.count - 1), cues[i] * t.sampleRate) }
                }
            } catch {
                DecksEngine.shared.locked {
                    DecksEngine.shared.decks[d].loading = false
                    DecksEngine.shared.decks[d].error = "FORMAT NOT SUPPORTED"
                }
            }
        }
    }

    func rememberCues(_ d: Int) {
        let (path, cues) = locked { (decks[d].track?.path, (0..<4).map { decks[d].hotCueSec($0) }) }
        if let path { DeckAnalysisCache.shared.storeCues(path: path, cues: cues) }
    }

    // MARK: Enregistrements

    static var recordingsFolder: URL {
        let base = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("MM-DECKS", isDirectory: true)
    }

    private func newRecordingURL(_ what: String) -> URL {
        try? FileManager.default.createDirectory(at: DecksEngine.recordingsFolder, withIntermediateDirectories: true)
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH'h'mm'm'ss"
        return DecksEngine.recordingsFolder.appendingPathComponent("MM-DECKS \(what) \(df.string(from: Date())).wav")
    }

    func toggleRec(_ r: DeckRecorder, name: String) {
        if locked({ r.active }) {
            if let (f, p, u) = locked({ r.stop() }) {
                DispatchQueue.global(qos: .utility).async { DeckRecorder.flush(f, p) }
                lastRecording = u
            }
        } else {
            let u = newRecordingURL(name)
            let s = sr
            locked { _ = r.start(u, sampleRate: s) }
        }
    }

    private func flushRecordings() {
        let jobs = locked { ([recDeck[0], recDeck[1], recMix]).compactMap { $0.take() } }
        guard !jobs.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async { for (f, p) in jobs { DeckRecorder.flush(f, p) } }
    }
}

/// Tempo, tonalité et HOT CUES de chaque morceau, gardés entre les sessions.
final class DeckAnalysisCache: @unchecked Sendable {
    static let shared = DeckAnalysisCache()
    struct Entry: Codable { var bpm: Double; var key: String; var cues: [Double]? }
    private var map: [String: Entry] = [:]
    private let lock = NSLock()
    private let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tuner", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("decks.json")
    }()

    init() {
        if let d = try? Data(contentsOf: url), let m = try? JSONDecoder().decode([String: Entry].self, from: d) { map = m }
    }
    func entry(_ path: String) -> Entry? { lock.lock(); defer { lock.unlock() }; return map[path] }
    func store(path: String, bpm: Double, key: String) {
        lock.lock(); var e = map[path] ?? Entry(bpm: 0, key: "", cues: nil); e.bpm = bpm; e.key = key; map[path] = e; lock.unlock()
        save()
    }
    func cues(for path: String) -> [Double] { entry(path)?.cues ?? [-1, -1, -1, -1] }
    func storeCues(path: String, cues: [Double]) {
        lock.lock(); var e = map[path] ?? Entry(bpm: 0, key: "", cues: nil); e.cues = cues; map[path] = e; lock.unlock()
        save()
    }
    private func save() {
        lock.lock(); let m = map; lock.unlock()
        let u = url
        DispatchQueue.global(qos: .utility).async { if let d = try? JSONEncoder().encode(m) { try? d.write(to: u) } }
    }
}
