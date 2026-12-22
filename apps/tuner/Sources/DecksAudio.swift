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
    /// Le grid : modifiable à la main (touche GRID de l'écran), sous le verrou du moteur.
    private(set) var bpm: Double
    private(set) var firstBeat: Double
    /// Le grid d'origine (Rekordbox ou analyse), pour RESET.
    let autoBpm: Double, autoFirst: Double
    private(set) var manualGrid = false
    let key: String
    /// 4 octets par tranche (crête, basses, médiums, aigus), waveRate tranches par seconde
    let wave: [UInt8]
    /// Le premier temps tel que posé jusqu'au build 92 (souvent 20 à 60 ms trop tard) : sert à recaler les HOT CUES gardés.
    let oldFirstBeat: Double

    init(left: UnsafeMutablePointer<Int16>, right: UnsafeMutablePointer<Int16>, count: Int, sampleRate: Double,
         path: String, title: String, bpm: Double, firstBeat: Double, key: String, wave: [UInt8], oldFirstBeat: Double? = nil) {
        self.left = left; self.right = right; self.count = count; self.sampleRate = sampleRate
        self.path = path; self.title = title; self.bpm = bpm; self.firstBeat = firstBeat; self.key = key; self.wave = wave
        self.oldFirstBeat = oldFirstBeat ?? firstBeat
        autoBpm = bpm; autoFirst = firstBeat
    }

    /// Pose un grid réglé à la main ; `first` est ramené dans la première mesure (toujours un temps 1).
    func setGrid(bpm b: Double, first f: Double) {
        guard b >= 40, b <= 250, f.isFinite else { return }
        let bar = 240 / b, m = fmod(f, bar)
        bpm = b; firstBeat = m < 0 ? m + bar : m; manualGrid = true
    }
    func resetGrid() { bpm = autoBpm; firstBeat = autoFirst; manualGrid = false }
    deinit { left.deallocate(); right.deallocate() }

    var lengthSec: Double { Double(count) / sampleRate }
    var beatSec: Double { bpm > 0 ? 60 / bpm : 0.5 }
    var waveBins: Int { wave.count / 4 }

    /// Décode le fichier (16 bits stéréo), fabrique la forme d'onde et analyse tempo et tonalité.
    static func decode(path: String, title: String, grid: BeatGrid? = nil) throws -> DeckTrack {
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
        // la grille de Rekordbox (ou celle de l'analyse de Tuner) prime : le premier temps y est un temps 1
        let bpm = grid?.bpm ?? res.bpm
        var first = grid?.first ?? res.firstBeat
        // Le grid de Rekordbox est exact sur un fichier sans perte : on n'y touche pas. Un MP3 / M4A n'est pas décodé
        // au même endroit par Rekordbox (25 ou 50 ms d'écart), et l'analyse de Tuner tombe un peu tard : là, le grid
        // est posé sur le début net du kick.
        var oldFirst = first
        if bpm > 0 {
            if grid != nil { oldFirst = DeckTrack.onKick(mono, sampleRate: fmt.sampleRate, bpm: bpm, first: first) }
            first = DeckTrack.gridStart(mono, sampleRate: fmt.sampleRate, bpm: bpm, first: first, path: path, rekordbox: grid?.rekordbox ?? false)
        }
        return DeckTrack(left: l, right: r, count: total, sampleRate: fmt.sampleRate, path: path, title: title,
                         bpm: bpm, firstBeat: first, key: res.key, wave: wb.bytes(), oldFirstBeat: oldFirst)
    }
}

extension DeckTrack {
    static func gridStart(_ mono: [Float], sampleRate: Double, bpm: Double, first: Double, path: String, rekordbox: Bool) -> Double {
        let lossless = ["aiff", "aif", "wav", "flac"].contains((path as NSString).pathExtension.lowercased())
        if rekordbox && lossless { return first }
        let t = DeckAnalysis.kickStart(mono, sr: sampleRate, bpm: bpm, near: first, lo: rekordbox ? -65 : -80, hi: rekordbox ? 65 : 20)
        return t ?? first
    }

    /// Un HOT CUE gardé (secondes) posé pile sur l'ancien grid passe sur le même temps du nouveau ; les autres ne bougent pas.
    func movedCue(_ c: Double) -> Double {
        let d = firstBeat - oldFirstBeat
        guard c >= 0, bpm > 0, abs(d) > 0.006 else { return c }
        let k = (c - oldFirstBeat) / beatSec
        guard abs(k - k.rounded()) * beatSec < 0.002 else { return c }
        return max(0, c + d)
    }

    /// L'ancien calage (jusqu'au build 92) : le premier temps décalé de 60 ms au plus sur la montée des graves.
    static func onKick(_ mono: [Float], sampleRate: Double, bpm: Double, first: Double) -> Double {
        let dec = max(1, Int((sampleRate / 11025).rounded()))
        let sr = sampleRate / Double(dec)
        var x = [Float](repeating: 0, count: mono.count / dec)
        for i in 0..<x.count {
            var s: Float = 0
            for k in 0..<dec { s += mono[i * dec + k] }
            x[i] = s / Float(dec)
        }
        guard let t = DeckAnalysis.attack(x, sr: sr, bpm: bpm) else { return first }
        let p = 60 / bpm
        var d = fmod(t - first, p)
        if d > p / 2 { d -= p }
        if d < -p / 2 { d += p }
        return abs(d) <= 0.06 ? first + d : first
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
    /// La platine vient d'être lancée : le moteur regarde si l'autre joue en SYNC.
    var launched = false
    /// KEY SYNC (comme les CDJ) : la platine prend la tonalité du MASTER, tempo gardé (Master Tempo).
    var keySync = false
    /// Réglés par le moteur à chaque bloc : demi-tons appliqués, rapport de hauteur du son (1 = rien),
    /// correction fine de la vitesse qui garde la phase sur le MASTER.
    var keySemis = 0, keyRatio = 1.0, phaseTrim = 0.0
    /// Départ calé sur le grid : images de sortie à attendre avant de partir (-1 = aucun départ en attente).
    var startIn = -1
    /// Décalage gardé sur le MASTER (secondes) : un coup de BEND / jog en SYNC est retenu, comme à l'oreille.
    var syncOffset = 0.0
    var nudging = false
    var bend = 0
    var jogPending = 0.0
    var sample: (l: [Float], r: [Float])?
    var sampleSr = 44100.0
    var samplePos = -1.0
    var lastRate = 1.0
    var hot = [Double](repeating: -1, count: 4)
    private var hostSr = 44100.0, bendSm = 0.0, jogSpeed = 0.0
    // KEY SYNC : deux grains en fondu (Hann, 50 %), centrés sur la position réelle (aucun retard sur le grid)
    private var gSrc = [0.0, 0.0], gAge = [0, 0], gOn = [false, false]
    private var gLen = 2048, gNext = 0

    func setTrack(_ t: DeckTrack?) {
        playing = false; cuePreview = false
        loopStart = -1; loopEnd = -1; loopBeatsActive = 0
        track = t
        hot = [-1, -1, -1, -1]
        cuePos = 0; pendingSeek = 0
        startIn = -1; alignRequest = false; launched = false
        syncOffset = 0; nudging = false          // le calage à l'oreille valait pour le morceau d'avant
        loading = false
    }

    func setPlaying(_ b: Bool) {
        guard track != nil else { return }
        cuePreview = false
        if b && !playing { launched = true; if syncOn { alignRequest = true } }   // départ en SYNC : calé sur le grid du MASTER
        if !b { startIn = -1; alignRequest = false; launched = false }
        playing = b
    }
    func togglePlay() { setPlaying(!playing) }

    func snap(_ t: DeckTrack, _ p: Double) -> Double {
        guard t.bpm > 0 else { return p }
        let beat = t.beatSec * t.sampleRate, first = t.firstBeat * t.sampleRate
        let k = ((p - first) / beat).rounded()
        let s = first + k * beat
        return abs(s - p) < beat * 0.25 && s >= 0 ? s : p
    }

    /// Le temps du grid le plus proche, toujours (HOT CUE) ; sans tempo connu, la position telle quelle.
    func nearestBeat(_ t: DeckTrack, _ p: Double) -> Double {
        guard t.bpm > 0 else { return p }
        let beat = t.beatSec * t.sampleRate, first = t.firstBeat * t.sampleRate
        var s = first + ((p - first) / beat).rounded() * beat
        if s < 0 { s += beat }
        if s > Double(t.count - 1) { s -= beat }
        return max(0, s)
    }

    func cueDown() {
        guard let t = track else { return }
        if playing && !cuePreview { playing = false; startIn = -1; pendingSeek = cuePos; return }
        if abs(pos - cuePos) < t.sampleRate * 0.02 { cuePreview = true; playing = true }
        else { let c = snap(t, pos); cuePos = c; pendingSeek = c }
    }
    func cueUp() {
        if cuePreview { cuePreview = false; playing = false; pendingSeek = cuePos }
    }

    func hotCuePress(_ i: Int) {
        guard let t = track, i >= 0, i < 4 else { return }
        let h = hot[i]
        if h < 0 { hot[i] = nearestBeat(t, nextPos); return }
        if loopStart >= 0 && (h < loopStart || h >= loopEnd) { loopStart = -1; loopEnd = -1; loopBeatsActive = 0 }
        if !playing { launched = true }
        pendingSeek = h; cuePreview = false; playing = true
        if syncOn { alignRequest = true }   // HOT CUE en SYNC : part calé sur le grid du MASTER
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
    /// Où la platine va lire au prochain bloc (un saut demandé compte déjà).
    var nextPos: Double { pendingSeek >= 0 ? pendingSeek : pos }
    /// Position dans la mesure (4 temps), 0 = le temps 1 de la grille.
    func barPhase(at p: Double? = nil) -> Double {
        guard let t = track, t.bpm > 0 else { return -1 }
        let bar = 4 * t.beatSec * t.sampleRate
        let ph = fmod(((p ?? pos) - t.firstBeat * t.sampleRate) / bar, 1)
        return ph < 0 ? ph + 1 : ph
    }
    /// SYNC : cale la platine sur la mesure du MASTER (temps 1 sur temps 1), au plus court.
    func alignBar(_ phase: Double) {
        guard let t = track, t.bpm > 0, phase >= 0 else { return }
        let bar = 4 * t.beatSec * t.sampleRate
        let from = nextPos
        var d = phase - barPhase(at: from)
        if d > 0.5 { d -= 1 }
        if d < -0.5 { d += 1 }
        var to = from + d * bar
        if to < 0 { to += bar }
        pendingSeek = max(0, min(Double(t.count - 1), to))
    }
    func alignTo(_ phase: Double) {
        guard let t = track, t.bpm > 0, phase >= 0 else { return }
        let beat = t.beatSec * t.sampleRate
        var d = phase - beatPhase()
        if d > 0.5 { d -= 1 }
        if d < -0.5 { d += 1 }
        pendingSeek = max(0, pos + d * beat)
    }

    func prepare(_ sr: Double) {
        hostSr = sr; bendSm = 0; jogSpeed = 0
        gLen = max(512, Int(sr * 0.05)) & ~1
        gOn = [false, false]; gNext = 0
    }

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
        // départ calé : la platine attend le bon temps du MASTER, à l'image près
        var i0 = 0
        if !isPlaying { startIn = -1 }
        if startIn >= 0 {
            let w = min(n, startIn)
            startIn -= w
            if startIn > 0 { pos = p; lastRate = 0; return }
            startIn = -1; i0 = w
        }
        let shift = isPlaying && abs(keyRatio - 1) > 1e-4
        if !shift { gOn[0] = false; gOn[1] = false; gNext = 0 }
        let half = gLen / 2
        for i in i0..<n {
            bendSm += 0.0008 * (bendTarget - bendSm)
            let inc = isPlaying ? base * pf * (1 + bendSm) + jogInc : jogSpeed
            if abs(inc) < 1e-9 && !isPlaying { break }
            if shift {
                // KEY SYNC : chaque grain lit à la vitesse de la nouvelle hauteur, centré sur la position du tempo
                let incP = inc * keyRatio
                if gNext <= 0 {
                    let g = !gOn[0] ? 0 : (!gOn[1] ? 1 : (gAge[0] > gAge[1] ? 0 : 1))
                    gSrc[g] = p + Double(half) * (inc - incP); gAge[g] = 0; gOn[g] = true
                    gNext = half
                }
                gNext -= 1
                var l: Float = 0, r: Float = 0
                for g in 0..<2 where gOn[g] {
                    let w = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(gAge[g]) / Double(gLen)))
                    let q = gSrc[g] + Double(gAge[g]) * incP
                    if q >= 0 && q < Double(len) { l += hermite(t.left, len, q) * w; r += hermite(t.right, len, q) * w }
                    gAge[g] += 1
                    if gAge[g] >= gLen { gOn[g] = false }
                }
                L[i] = l; R[i] = r
            } else if p >= 0 && p < Double(len) {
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

// MARK: - Enregistreur (REC DECK, REC MIX) : WAV 32 bits flottant, à la fréquence du moteur, sans conversion
// (copie exacte du mix interne, aucune perte, les crêtes au-dessus de 0 dBFS sont gardées).
// REC MIX va sur le Bureau, REC DECK dans ~/Music/MM-DECKS.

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
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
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
    // table au démarrage, d'après la capture de Mika : GAIN vers 9 h 30 (-6,7 dB), faders en haut, EQ et FILTER au centre
    static let gainStart: Float = 0.22, faderStart: Float = 1
    var gain: [Float] = [MixerParams.gainStart, MixerParams.gainStart], hi: [Float] = [0.5, 0.5], mid: [Float] = [0.5, 0.5], low: [Float] = [0.5, 0.5]
    var filter: [Float] = [0.5, 0.5], fader: [Float] = [MixerParams.faderStart, MixerParams.faderStart]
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
    /// La platine MASTER du SYNC (comme les CDJ) : -1 = aucune. Les platines en SYNC suivent son tempo et son grid.
    var master = -1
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

    /// Banc (tests/synctest.swift) : prépare et rend sans carte son.
    func prepareOffline(_ rate: Double) {
        sr = rate
        locked {
            for d in decks { d.prepare(rate) }
            for i in 0..<2 { strips[i].prepare(rate) }
            fx.prepare(rate)
            looper.prepare(rate)
        }
    }
    func renderOffline(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) { render(l, r, n) }

    /// Arrête les platines (une autre source de Tuner démarre).
    func stopAll() {
        locked { for d in decks { d.playing = false; d.cuePreview = false } }
    }

    var anyPlaying: Bool { locked { decks.contains { $0.playing } } }

    func pitchFactor(_ d: Int) -> Double {
        isFollower(d) ? 1 + syncPitch[d] * DecksEngine.pitchRange : 1 + Double(params.pitch[d]) * DecksEngine.pitchRange
    }

    /// La platine suit le MASTER (SYNC allumé et ce n'est pas elle le MASTER).
    func isFollower(_ d: Int) -> Bool {
        master >= 0 && master != d && decks[d].syncOn && (decks[d].track?.bpm ?? 0) > 0 && (decks[master].track?.bpm ?? 0) > 0
    }

    /// Donne le MASTER à une platine (touche MASTER, ou le MASTER s'arrête et l'autre joue). Sous le verrou.
    func setMaster(_ d: Int) {
        guard d >= 0, d < 2, (decks[d].track?.bpm ?? 0) > 0, d != master else { return }
        // elle garde le tempo qu'elle avait en suivant
        if isFollower(d) { params.pitch[d] = Float(max(-1, min(1, syncPitch[d]))) }
        master = d
    }

    /// Règles des CDJ : le MASTER reste tant qu'il joue ; s'il s'arrête (ou se vide) pendant que l'autre joue,
    /// l'autre devient MASTER ; sans MASTER, la première platine qui joue le devient.
    private func updateMaster() {
        let ok = decks.map { ($0.track?.bpm ?? 0) > 0 }
        if master >= 0 && !ok[master] { master = -1 }
        if master >= 0 {
            let o = 1 - master
            if !decks[master].playing && decks[o].playing && ok[o] { setMaster(o) }
            return
        }
        let order = [0, 1]
        if let d = order.first(where: { ok[$0] && decks[$0].playing && !decks[$0].syncOn })
            ?? order.first(where: { ok[$0] && decks[$0].playing })
            ?? order.first(where: { ok[$0] && !decks[$0].syncOn })
            ?? order.first(where: { ok[$0] }) { master = d }
    }

    /// Numéro Camelot (1-12) d'une clé "8A" / "11B".
    static func camelotNumber(_ k: String) -> Int? {
        guard let n = Int(k.filter(\.isNumber)), (1...12).contains(n) else { return nil }
        return n
    }
    /// La clé jouée après un décalage de demi-tons (un demi-ton = 7 crans sur la roue Camelot).
    static func shiftedKey(_ k: String, _ semis: Int) -> String {
        guard semis != 0, let n = camelotNumber(k), let l = k.last, l == "A" || l == "B" else { return k }
        let m = (((n - 1) + 7 * semis) % 12 + 12) % 12 + 1
        return "\(m)\(l)"
    }

    /// SYNC (tempo + grid) et KEY SYNC, une fois par rendu, sous le verrou.
    private func runSync() {
        // Une platine lancée pendant que l'autre joue avec SYNC allumé entre en SYNC toute seule, même si sa
        // touche était éteinte : sinon elle partait n'importe où (la platine en SYNC est alors le MASTER).
        for d in 0..<2 where decks[d].launched {
            decks[d].launched = false
            let o = decks[1 - d]
            if !decks[d].syncOn && decks[d].playing && o.playing && o.syncOn { decks[d].syncOn = true; decks[d].alignRequest = true }
        }
        updateMaster()
        let range = DecksEngine.pitchRange
        for d in 0..<2 {
            let deck = decks[d]
            deck.phaseTrim = 0
            guard isFollower(d), let t = deck.track else {
                syncPitch[d] = Double(params.pitch[d])
                deck.syncOffset = 0; deck.nudging = false
                if !deck.syncOn || master == d { deck.alignRequest = false }
                continue
            }
            let m = decks[master], mt = m.track!
            let mpf = 1 + Double(params.pitch[master]) * range
            // tempo : celui du MASTER (moitié / double si les BPM sont du simple au double)
            var ratio = mt.bpm * mpf / t.bpm, mult = 1.0
            while ratio > 1.45 { ratio /= 2; mult *= 2 }
            while ratio < 0.69 { ratio *= 2; mult /= 2 }
            syncPitch[d] = (ratio - 1) / range
            guard m.playing, m.startIn < 0, mult == 1 else { continue }
            guard deck.playing else { deck.alignRequest = false; continue }
            let barOut = 4 * mt.beatSec / mpf * sr          // une mesure du MASTER, en images de sortie
            // la place visée dans la mesure : celle du MASTER, plus le décalage retenu à l'oreille
            let mPh = fmod(m.barPhase() + deck.syncOffset * sr / barOut + 2, 1)
            if deck.alignRequest {
                deck.alignRequest = false
                // départ calé sur le grid : si le MASTER arrive sur la même place de la mesure dans moins d'un
                // demi-temps, on l'attend (départ pile sur le temps) ; sinon on part tout de suite, en phase.
                let ahead = fmod(deck.barPhase(at: deck.nextPos) - mPh + 2, 1)
                if ahead * 4 <= 0.5 { deck.startIn = Int((ahead * barOut).rounded()) }
                else { deck.alignBar(mPh) }
                continue
            }
            if deck.jogHeld || deck.bend != 0 { deck.nudging = true; continue }
            guard deck.startIn < 0, !deck.cuePreview, deck.pendingSeek < 0 else { continue }
            // garde la phase : écart ramené vers zéro par une correction fine de la vitesse.
            // En boucle (LOOP 1, 2 temps...), seule la phase du temps compte et on ne saute jamais hors de la boucle.
            let looping = deck.loopStart >= 0 && deck.loopEnd > deck.loopStart
            let unit = looping ? barOut / 4 : barOut
            var e = looping ? deck.beatPhase() - fmod(m.beatPhase() + deck.syncOffset * sr / unit + 2, 1) : deck.barPhase() - mPh
            if e > 0.5 { e -= 1 }
            if e < -0.5 { e += 1 }
            if deck.nudging {
                // fin du BEND / jog : l'écart que l'oreille a choisi devient le nouveau calage
                deck.nudging = false
                let off = deck.syncOffset + e * unit / sr
                if abs(off) < 0.08 { deck.syncOffset = off; continue }
            }
            if !looping && abs(e) > 1.0 / 16 { deck.alignBar(mPh); continue }   // saut (clic sur la forme d'onde...) : recalé net
            let eSec = e * unit / sr
            deck.phaseTrim = max(-0.02, min(0.02, -eSec * 0.9))
        }
        // KEY SYNC : la tonalité du MASTER (relatives majeure/mineure = même numéro Camelot), Master Tempo
        for d in 0..<2 {
            let deck = decks[d]
            guard deck.keySync, deck.track != nil else { deck.keySemis = 0; deck.keyRatio = 1; continue }
            var semis = 0
            if master >= 0, master != d, let a = DecksEngine.camelotNumber(deck.track?.key ?? ""),
               let b = DecksEngine.camelotNumber(decks[master].track?.key ?? "") {
                let mShift = Int((12 * log2(pitchFactor(master))).rounded())
                var s = (((b - a) * 7 + mShift) % 12 + 12) % 12
                if s > 6 { s -= 12 }
                semis = s
            }
            deck.keySemis = semis
            deck.keyRatio = pow(2, Double(semis) / 12) / pitchFactor(d)
        }
    }

    // MARK: Grid à la main (touche GRID), sous le verrou

    enum GridEdit { case shift(Double), oneHere, bpm(Double), reset }
    func editGrid(_ d: Int, _ e: GridEdit) {
        guard let t = decks[d].track, t.bpm > 0 else { return }
        switch e {
        case .shift(let s): t.setGrid(bpm: t.bpm, first: t.firstBeat + s)
        case .oneHere: t.setGrid(bpm: t.bpm, first: decks[d].nextPos / t.sampleRate)
        case .bpm(let b): t.setGrid(bpm: ((t.bpm + b) * 10000).rounded() / 10000, first: t.firstBeat)
        case .reset: t.resetGrid()
        }
        for k in decks { k.syncOffset = 0; k.nudging = false }   // le nouveau grid fait foi
    }

    private func render(_ outL: UnsafeMutablePointer<Float>, _ outR: UnsafeMutablePointer<Float>, _ total: Int) {
        os_unfair_lock_lock(lockPtr); defer { os_unfair_lock_unlock(lockPtr) }
        runSync()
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
                decks[d].render(L, R, n, pitch: pitchFactor(d) * (1 + decks[d].phaseTrim))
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

    func load(_ d: Int, path: String, title: String, grid: BeatGrid? = nil) {
        locked { decks[d].loading = true; decks[d].error = "" }
        Task.detached(priority: .userInitiated) {
            do {
                let t = try DeckTrack.decode(path: path, title: title, grid: grid)
                let saved = DeckAnalysisCache.shared.cues(for: path)
                var cues = saved
                // un grid réglé à la main prime sur tout, et ses HOT CUES ne bougent plus
                if let g = DeckAnalysisCache.shared.entry(path)?.grid, g.count == 2 { t.setGrid(bpm: g[1], first: g[0]) }
                else { cues = saved.map { t.movedCue($0) } }
                DeckAnalysisCache.shared.store(path: path, bpm: t.bpm, key: t.key)
                if cues != saved { DeckAnalysisCache.shared.storeCues(path: path, cues: cues) }
                DecksEngine.shared.locked {
                    let deck = DecksEngine.shared.decks[d]
                    deck.setTrack(t)
                    for k in DecksEngine.shared.decks { k.syncOffset = 0; k.nudging = false }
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

    /// Garde le grid réglé à la main (ou l'oublie après RESET).
    func rememberGrid(_ d: Int) {
        var path: String?, grid: [Double]?, bpm = 0.0
        locked {
            guard let t = decks[d].track else { return }
            path = t.path; bpm = t.bpm
            if t.manualGrid { grid = [t.firstBeat, t.bpm] }
        }
        if let path { DeckAnalysisCache.shared.storeGrid(path: path, grid: grid, bpm: bpm) }
    }

    // MARK: Enregistrements

    static var recordingsFolder: URL {
        let base = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("MM-DECKS", isDirectory: true)
    }

    /// REC MIX : directement sur le Bureau (Mika).
    static var mixFolder: URL {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    private func newRecordingURL(_ what: String) -> URL {
        let dir = what == "MIX" ? DecksEngine.mixFolder : DecksEngine.recordingsFolder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH'h'mm'm'ss"
        return dir.appendingPathComponent("MM-DECKS \(what) \(df.string(from: Date())).wav")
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
    struct Entry: Codable { var bpm: Double; var key: String; var cues: [Double]?; var grid: [Double]? }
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
    func storeGrid(path: String, grid: [Double]?, bpm: Double) {
        lock.lock(); var e = map[path] ?? Entry(bpm: 0, key: "", cues: nil); e.grid = grid; e.bpm = bpm; map[path] = e; lock.unlock()
        save()
    }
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
