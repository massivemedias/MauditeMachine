import Foundation

// Le filtre COLOR et les effets de la table Decks, faits comme sur une table club Pioneer / AlphaTheta (DJM-A9).
//
// Ce qui vient du manuel : gauche = passe-bas, droite = passe-haut, PARAMETER = résonance ; ECHO, SPIRAL (la hauteur
// bouge quand TIME change), REVERB (1 à 100 %), FLANGER, PHASER, TRANS (calé sur le tempo), CRUSH.
// Ce qui ne vient PAS du constructeur, parce qu'il ne le publie pas : les fréquences de coupure, la pente, la hauteur
// de la résonance et les dosages. Ces valeurs sont estimées, et regroupées dans DJTune pour être recalées sur des
// mesures d'une vraie table.
//
// Fichier sans dépendance à macOS : le banc tests/fxtest.swift le compile seul.

enum DJTune {
    // FILTER
    static let deadZone: Float = 0.02                      // cran central, de part et d'autre de 0.5
    static let lpOpen: Float = 20000, lpClosed: Float = 40 // passe-bas : du centre à la butée gauche
    static let hpOpen: Float = 20, hpClosed: Float = 10000 // passe-haut : du centre à la butée droite
    static let q1: Float = 0.5412, q2: Float = 1.3066      // Butterworth 24 dB/octave (résonance à zéro)
    static let resoRange: Float = 7.1                      // q2 multiplié par 7,1 à fond : environ +14 dB à la coupure
    // Effets
    static let lfoBeats = 8.0                              // FLANGER / PHASER : un cycle = 8 x TIME (1/2 = 4 temps)
    static let reverbRT: [Float] = [0.8, 1.3, 2.0, 3.0, 5.0, 8.0]   // secondes, selon TIME
}

/// Le filtre à un bouton d'une voie : 4 pôles, coupure lissée (aucun cran quand on tourne vite), stéréo.
struct DJFilter {
    private struct Stage {                                 // filtre d'état (TPT), stable quand la coupure bouge
        var a: (Float, Float) = (0, 0), b: (Float, Float) = (0, 0)
        init() {}
        /// Déjà en régime : un passe-bas ouvert part du son en cours, pas du silence (sinon un petit clic).
        init(_ l: Float, _ r: Float) { b = (l, r) }
        @inline(__always) mutating func run(_ x: Float, _ ch: Int, _ a1: Float, _ a2: Float, _ a3: Float, _ k: Float, _ high: Bool) -> Float {
            let i1 = ch == 0 ? a.0 : a.1, i2 = ch == 0 ? b.0 : b.1
            let v3 = x - i2, v1 = a1 * i1 + a2 * v3, v2 = i2 + a2 * i1 + a3 * v3
            if ch == 0 { a.0 = 2 * v1 - i1; b.0 = 2 * v2 - i2 } else { a.1 = 2 * v1 - i1; b.1 = 2 * v2 - i2 }
            return high ? x - k * v1 - v2 : v2
        }
    }
    private var sr: Float = 44100
    private var s1 = Stage(), s2 = Stage()
    private var pos: Float = 0, res: Float = 0.5, wet: Float = 0

    mutating func prepare(_ rate: Double) { sr = Float(rate); s1 = Stage(); s2 = Stage(); pos = 0; wet = 0 }

    /// Position du bouton (0...1) en -1 (passe-bas à fond) ... 0 (centre) ... +1 (passe-haut à fond).
    static func position(_ knob: Float) -> Float {
        let d = knob - 0.5, z = DJTune.deadZone
        if abs(d) <= z { return 0 }
        return (d > 0 ? d - z : d + z) / (0.5 - z)
    }
    static func cutoff(_ p: Float) -> Float {
        p < 0 ? DJTune.lpOpen * pow(DJTune.lpClosed / DJTune.lpOpen, -p) : DJTune.hpOpen * pow(DJTune.hpClosed / DJTune.hpOpen, p)
    }

    mutating func process(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, knob: Float, reso: Float) {
        let target = DJFilter.position(knob)
        if target == 0 && abs(pos) < 0.0005 {
            if wet != 0 { s1 = Stage(); s2 = Stage(); wet = 0 }
            pos = 0; res = reso
            return
        }
        let slew = 1 - exp(-4 / (0.006 * sr))
        var i = 0
        while i < n {
            let end = min(n, i + 4)
            let before = pos
            pos += slew * (target - pos); res += slew * (reso - res)
            if (before < 0) != (pos < 0) {                 // passage par le centre : on repart d'un filtre transparent
                s1 = pos < 0 ? Stage(L[i], R[i]) : Stage(); s2 = s1; wet = 0
            }
            let high = pos > 0, m = abs(pos)
            let g = tan(Float.pi * min(DJFilter.cutoff(pos), sr * 0.45) / sr)
            let k1 = 1 / DJTune.q1, k2 = 1 / (DJTune.q2 * pow(DJTune.resoRange, res * min(1, m / 0.15)))
            let a1 = 1 / (1 + g * (g + k1)), a2 = g * a1, a3 = g * a2
            let c1 = 1 / (1 + g * (g + k2)), c2 = g * c1, c3 = g * c2
            let wT = min(1, m / 0.03), wMax = 1 / (0.004 * sr)
            let wStep = max(-wMax, min(wMax, (wT - wet) / Float(end - i)))
            while i < end {
                wet += wStep
                let l = s2.run(s1.run(L[i], 0, a1, a2, a3, k1, high), 0, c1, c2, c3, k2, high)
                let r = s2.run(s1.run(R[i], 1, a1, a2, a3, k1, high), 1, c1, c2, c3, k2, high)
                L[i] += wet * (l - L[i]); R[i] += wet * (r - R[i])
                i += 1
            }
        }
    }
}

/// Ligne à retard (taille en puissance de 2).
final class FxLine {
    private let p: UnsafeMutablePointer<Float>, size: Int, mask: Int
    private var w = 0
    init(_ need: Int) {
        var s = 16
        while s < need + 8 { s *= 2 }
        size = s; mask = s - 1
        p = .allocate(capacity: s); p.initialize(repeating: 0, count: s)
    }
    deinit { p.deallocate() }
    var maxDelay: Int { size - 8 }
    func clear() { p.update(repeating: 0, count: size) }
    @inline(__always) func write(_ x: Float) { p[w] = x; w = (w + 1) & mask }
    /// 1 = le dernier échantillon écrit.
    @inline(__always) func tap(_ d: Int) -> Float { p[(w - d) & mask] }
    @inline(__always) func read(_ d: Float) -> Float {     // interpolation d'Hermite, d >= 2
        let i = Int(d), f = d - Float(i)
        if f == 0 { return tap(i) }
        let a = tap(i - 1), b = tap(i), c = tap(i + 1), e = tap(i + 2)
        let c1 = 0.5 * (c - a), c2 = a - 2.5 * b + 2 * c - 0.5 * e, c3 = 0.5 * (e - a) + 1.5 * (b - c)
        return ((c3 * f + c2) * f + c1) * f + b
    }
    /// Passe-tout (diffusion).
    @inline(__always) func allpass(_ x: Float, _ d: Int, _ g: Float) -> Float {
        let z = tap(d), v = x - g * z
        write(v)
        return z + g * v
    }
}

/// REVERB : réseau de 8 retards (matrice de Hadamard), diffusion à l'entrée, légère modulation.
struct DJReverb {
    private static let ms: [Float] = [29.7, 37.1, 41.1, 43.7, 53.3, 61.1, 71.9, 79.3]
    private var sr: Float = 44100
    private var line: [FxLine] = [], dif: [FxLine] = [], pre: [FxLine] = []
    private var len = [Float](repeating: 0, count: 8), del = [Float](repeating: 0, count: 8), gain = [Float](repeating: 0, count: 8)
    private var damp = [Float](repeating: 0, count: 8), v = [Float](repeating: 0, count: 8)
    private var difLen = [Int](repeating: 1, count: 8)
    private var hpL: Float = 0, hpR: Float = 0, ph: Float = 0, rt: Float = 0, norm: Float = 1

    mutating func prepare(_ rate: Double) {
        sr = Float(rate)
        len = DJReverb.ms.map { ($0 * sr / 1000).rounded() }
        line = len.map { FxLine(Int($0) + 32) }
        difLen = [142, 107, 379, 277, 151, 113, 367, 283].map { Int(Float($0) * sr / 44100) }
        dif = difLen.map { FxLine($0 + 4) }
        pre = [FxLine(Int(sr * 0.02)), FxLine(Int(sr * 0.02))]
        damp = [Float](repeating: 0, count: 8); hpL = 0; hpR = 0; rt = 0
    }
    mutating func clear() {
        for l in line + dif + pre { l.clear() }
        for j in 0..<8 { damp[j] = 0 }
        hpL = 0; hpR = 0
    }
    /// Son mouillé seul, en place.
    mutating func process(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, seconds: Float) {
        guard !line.isEmpty else { return }
        if seconds != rt {
            rt = seconds
            var e: Float = 0
            for j in 0..<8 { gain[j] = pow(10, -3 * len[j] / (sr * rt)); e += gain[j] * gain[j] / 8 }
            norm = sqrt(1 - e)                             // même volume, réverbe courte ou longue
        }
        let hp = 2 * Float.pi * 120 / sr, lp = 1 - exp(-2 * Float.pi * 6500 / sr), pd = Int(sr * 0.012), h: Float = 0.35355339
        var i = 0
        while i < n {
            let end = min(n, i + 16)
            ph += 16 * 0.6 / sr
            if ph >= 1 { ph -= 1 }
            for j in 0..<8 { del[j] = len[j] + 6 + 5 * sin(2 * .pi * (ph + Float(j) / 8)) }
            while i < end {
                hpL += hp * (L[i] - hpL); hpR += hp * (R[i] - hpR)
                pre[0].write(L[i] - hpL); pre[1].write(R[i] - hpR)
                var xl = pre[0].tap(pd), xr = pre[1].tap(pd)
                for j in 0..<4 {
                    xl = dif[j].allpass(xl, difLen[j], j < 2 ? 0.7 : 0.6)
                    xr = dif[4 + j].allpass(xr, difLen[4 + j], j < 2 ? 0.7 : 0.6)
                }
                for j in 0..<8 {
                    damp[j] += lp * (line[j].read(del[j]) - damp[j])
                    v[j] = damp[j] * gain[j]
                }
                let oL = v[0] - v[2] + v[4] - v[6], oR = v[1] - v[3] + v[5] - v[7]
                var s = 1
                while s < 8 {                              // Hadamard 8 x 8
                    var b = 0
                    while b < 8 {
                        for k in b..<(b + s) { let p = v[k], q = v[k + s]; v[k] = p + q; v[k + s] = p - q }
                        b += 2 * s
                    }
                    s *= 2
                }
                for j in 0..<8 { line[j].write(v[j] * h + (j & 1 == 0 ? xl : xr) * 0.5) }
                L[i] = oL * norm; R[i] = oR * norm
                i += 1
            }
        }
    }
}

/// Les 7 effets de la table, un bouton LEVEL/DEPTH chacun, tous sur le même TIME.
struct FxRack {
    static let names = ["CRUSH", "PHASER", "FLANGER", "TRANS", "ECHO", "SPIRAL", "REVERB"]
    static let count = 7
    /// Le tempo vu par les effets. `beat` = place dans la mesure (0...4) au début du bloc, ou -1.
    struct Clock { var beats = 0.5, timeIndex = 1, beatSec = 0.5, beat = -1.0 }

    private var sr = 44100.0, f: Float = 44100
    private var amt = [Float](repeating: 0, count: 7)      // réglages lissés
    // CRUSH
    private var hold: (Float, Float) = (0, 0), holdPh: Float = 1
    // PHASER, FLANGER
    private var ap = [Float](repeating: 0, count: 16), phFb: (Float, Float) = (0, 0), phPh = 0.0
    private var fl: [FxLine] = [], flFb: (Float, Float) = (0, 0), flPh = 0.0
    // TRANS
    private var trPh = 0.0, trGain: Float = 1
    // ECHO
    private var ec: [FxLine] = [], ecD: Float = 0, ecOld: Float = 0, ecX: Float = 1, ecFb: Float = 0.5, ecTail = 0
    private var ecLp: (Float, Float) = (0, 0), ecHp: (Float, Float) = (0, 0)
    // SPIRAL
    private var sp: [FxLine] = [], spDif: [FxLine] = [], spLen = [1, 1, 1, 1], spD: Float = 0, spFb: Float = 0.6, spTail = 0
    private var spLp: (Float, Float) = (0, 0), spHp: (Float, Float) = (0, 0)
    // REVERB
    private var rev = DJReverb(), rvTail = 0
    private var wetL = [Float](repeating: 0, count: 1024), wetR = [Float](repeating: 0, count: 1024)

    mutating func prepare(_ s: Double) {
        self = FxRack()
        sr = s; f = Float(s)
        ec = [FxLine(Int(s * 6.1)), FxLine(Int(s * 6.1))]
        sp = [FxLine(Int(s * 6.1)), FxLine(Int(s * 6.1))]
        spLen = [0.0131, 0.0297, 0.0149, 0.0271].map { Int($0 * s) }
        spDif = spLen.map { FxLine($0 + 4) }
        fl = [FxLine(Int(s * 0.02)), FxLine(Int(s * 0.02))]
        rev.prepare(s)
    }

    mutating func process(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ target: [Float], _ clock: Clock) {
        guard n <= wetL.count, !ec.isEmpty, target.count >= FxRack.count else { return }
        let sm = 1 - exp(-1 / (0.008 * f))                 // 8 ms : pas de grésillement quand on tourne un bouton
        let timeSec = clock.beats * clock.beatSec
        func on(_ i: Int) -> Bool { target[i] > 0.001 || amt[i] > 0.0005 }

        if on(0) { crush(L, R, n, target[0], sm) } else { amt[0] = 0 }
        if on(1) { phaser(L, R, n, target[1], sm, timeSec) } else if amt[1] != 0 { amt[1] = 0; phFb = (0, 0); for j in 0..<16 { ap[j] = 0 } }
        if on(2) { flanger(L, R, n, target[2], sm, timeSec) } else if amt[2] != 0 { amt[2] = 0; flFb = (0, 0); fl[0].clear(); fl[1].clear() }
        if on(3) { trans(L, R, n, target[3], sm, clock) } else { amt[3] = 0; trGain = 1; trPh = 0 }
        if on(4) || ecTail > 0 { echo(L, R, n, target[4], sm, timeSec) }
        if on(5) || spTail > 0 { spiral(L, R, n, target[5], sm, timeSec) }
        if on(6) || rvTail > 0 { reverb(L, R, n, target[6], sm, clock.timeIndex) }
    }

    // CRUSH : saturation, réduction de la fréquence d'échantillonnage et des bits, sans son direct mélangé
    private mutating func crush(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ t: Float, _ sm: Float) {
        let a0 = amt[0], drive = 1 + 5 * a0, comp = 1 / pow(drive, 0.8)
        let levels = pow(2, 15 - 10.5 * a0), step = 44100 * pow(2600 / 44100, a0) / f
        for i in 0..<n {
            amt[0] += sm * (t - amt[0])
            holdPh += step
            if holdPh >= 1 {
                holdPh -= Float(Int(holdPh))
                hold = ((tanh(L[i] * drive) * levels).rounded() / levels * comp, (tanh(R[i] * drive) * levels).rounded() / levels * comp)
            }
            let w = min(1, amt[0] * 6)
            L[i] += w * (hold.0 - L[i]); R[i] += w * (hold.1 - R[i])
        }
    }

    // PHASER : 8 passe-tout balayés, réinjection
    private mutating func phaser(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ t: Float, _ sm: Float, _ sec: Double) {
        let inc = 1 / max(0.05, sec * DJTune.lfoBeats) / sr
        ap.withUnsafeMutableBufferPointer { z in
            var i = 0
            while i < n {
                let end = min(n, i + 16)
                phPh += inc * Double(end - i)
                if phPh >= 1 { phPh -= 1 }
                let lfo = Float(0.5 - 0.5 * cos(2 * Double.pi * phPh))
                let g = tan(Float.pi * (200 * pow(25, lfo)) / f), c = (g - 1) / (g + 1)
                while i < end {
                    amt[1] += sm * (t - amt[1])
                    let a = amt[1], fb = 0.6 * a
                    var l = L[i] + fb * phFb.0, r = R[i] + fb * phFb.1
                    for j in 0..<8 {
                        let yl = c * l + z[j]; z[j] = l - c * yl; l = yl
                        let yr = c * r + z[8 + j]; z[8 + j] = r - c * yr; r = yr
                    }
                    phFb = (l, r)
                    let k = 1 / (1 + 0.45 * a)
                    L[i] = (L[i] + a * l) * k; R[i] = (R[i] + a * r) * k
                    i += 1
                }
            }
        }
    }

    // FLANGER : retard de 0,3 à 8 ms balayé en exponentielle, réinjection
    private mutating func flanger(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ t: Float, _ sm: Float, _ sec: Double) {
        let inc = 1 / max(0.05, sec * DJTune.lfoBeats) / sr
        let a0 = fl[0], a1 = fl[1]
        func delay(_ p: Double) -> Float { 0.0003 * pow(8 / 0.3, Float(0.5 + 0.5 * cos(2 * Double.pi * p))) * f }
        var i = 0
        while i < n {
            let end = min(n, i + 16)
            var d = delay(flPh)
            flPh += inc * Double(end - i)
            if flPh >= 1 { flPh -= 1 }
            let dStep = (delay(flPh) - d) / Float(end - i)
            while i < end {
                amt[2] += sm * (t - amt[2])
                let a = amt[2], fb = 0.72 * a
                a0.write(L[i] + fb * flFb.0); a1.write(R[i] + fb * flFb.1)
                let l = a0.read(d + 2), r = a1.read(d + 2)
                flFb = (l, r)
                let k = 1 / (1 + 0.5 * a)
                L[i] = (L[i] + a * l) * k; R[i] = (R[i] + a * r) * k
                d += dStep; i += 1
            }
        }
    }

    // TRANS : coupe calée sur le grid du morceau. LEVEL = profondeur, puis durée de la coupe
    private mutating func trans(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ t: Float, _ sm: Float, _ c: Clock) {
        if c.beat >= 0 { trPh = (c.beat / c.beats).truncatingRemainder(dividingBy: 1) }
        let inc = 1 / max(1, c.beats * c.beatSec * sr), gs = 1 - exp(-1 / (0.0015 * f))
        for i in 0..<n {
            amt[3] += sm * (t - amt[3])
            let a = amt[3], open = Double(a <= 0.66 ? 0.5 : 0.5 - 0.45 * (a - 0.66))
            trGain += gs * ((trPh < open ? 1 : 1 - min(1, a * 1.5)) - trGain)
            L[i] *= trGain; R[i] *= trGain
            trPh += inc
            if trPh >= 1 { trPh -= 1 }
        }
    }

    // ECHO : répétitions nettes, qui continuent quand on coupe la voie. TIME change sans faire glisser la hauteur
    private mutating func echo(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ t: Float, _ sm: Float, _ sec: Double) {
        let l0 = ec[0], l1 = ec[1]
        let want = Float(max(64, min(Double(l0.maxDelay), sec * sr))).rounded()
        if ecD == 0 { ecD = want; ecOld = want }
        if t > 0.001 { ecFb = 0.45 + 0.3 * t }
        if ecX >= 1 && abs(want - ecD) > 0.03 * ecD { ecOld = ecD; ecD = want; ecX = 0 }
        let lp = 1 - exp(-2 * Float.pi * 9000 / f), hp = 2 * Float.pi * 70 / f, xStep = 1 / (0.03 * f)
        for i in 0..<n {
            amt[4] += sm * (t - amt[4])
            var el: Float, er: Float
            if ecX < 1 {
                el = l0.read(ecOld) * (1 - ecX) + l0.read(ecD) * ecX
                er = l1.read(ecOld) * (1 - ecX) + l1.read(ecD) * ecX
                ecX = min(1, ecX + xStep)
            } else {
                // le pitch bouge un peu le tempo : le retard suit sans saut
                if ecD != want { ecD = abs(want - ecD) < 0.02 ? want : ecD + 0.0004 * (want - ecD) }
                el = l0.read(ecD); er = l1.read(ecD)
            }
            ecLp.0 += lp * (el - ecLp.0); ecLp.1 += lp * (er - ecLp.1)
            ecHp.0 += hp * (ecLp.0 - ecHp.0); ecHp.1 += hp * (ecLp.1 - ecHp.1)
            l0.write(L[i] * amt[4] + (ecLp.0 - ecHp.0) * ecFb)
            l1.write(R[i] * amt[4] + (ecLp.1 - ecHp.1) * ecFb)
            L[i] += el * 0.9; R[i] += er * 0.9
        }
        ecTail = t > 0.001 ? Int(sr * max(4, sec * 16)) : ecTail - n
        if ecTail <= 0 && t <= 0.001 { ecTail = 0; amt[4] = 0; l0.clear(); l1.clear(); ecLp = (0, 0); ecHp = (0, 0); ecD = 0; ecX = 1 }
    }

    // SPIRAL : écho diffusé qui s'accumule ; changer TIME fait glisser la hauteur, comme une bande
    private mutating func spiral(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ t: Float, _ sm: Float, _ sec: Double) {
        let l0 = sp[0], l1 = sp[1]
        let want = Float(max(64, min(Double(l0.maxDelay), sec * sr))).rounded()
        if spD == 0 { spD = want }
        if t > 0.001 { spFb = 0.55 + 0.35 * t }
        let glide = 1 - exp(-1 / (0.18 * f)), lp = 1 - exp(-2 * Float.pi * 7000 / f), hp = 2 * Float.pi * 110 / f
        for i in 0..<n {
            amt[5] += sm * (t - amt[5])
            if spD != want { spD = abs(want - spD) < 0.02 ? want : spD + max(-0.9, min(0.9, glide * (want - spD))) }
            let el = l0.read(spD), er = l1.read(spD)
            spLp.0 += lp * (el - spLp.0); spLp.1 += lp * (er - spLp.1)
            spHp.0 += hp * (spLp.0 - spHp.0); spHp.1 += hp * (spLp.1 - spHp.1)
            var x = L[i] * amt[5] + (spLp.0 - spHp.0) * spFb, y = R[i] * amt[5] + (spLp.1 - spHp.1) * spFb
            x = spDif[1].allpass(spDif[0].allpass(x, spLen[0], 0.5), spLen[1], 0.5)
            y = spDif[3].allpass(spDif[2].allpass(y, spLen[2], 0.5), spLen[3], 0.5)
            l0.write(2 * tanh(x * 0.5)); l1.write(2 * tanh(y * 0.5))   // la boucle ne peut pas s'emballer
            L[i] += el * 0.8; R[i] += er * 0.8
        }
        spTail = t > 0.001 ? Int(sr * max(6, sec * 32)) : spTail - n
        if spTail <= 0 && t <= 0.001 {
            spTail = 0; amt[5] = 0; spLp = (0, 0); spHp = (0, 0); spD = 0
            for x in sp + spDif { x.clear() }
        }
    }

    // REVERB : LEVEL monte la réverbe, puis baisse le son direct dans la 2e moitié
    private mutating func reverb(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ t: Float, _ sm: Float, _ time: Int) {
        let rt = DJTune.reverbRT[max(0, min(DJTune.reverbRT.count - 1, time))]
        wetL.withUnsafeMutableBufferPointer { a in
            wetR.withUnsafeMutableBufferPointer { b in
                let wl = a.baseAddress!, wr = b.baseAddress!
                for i in 0..<n {
                    amt[6] += sm * (t - amt[6])
                    let v = amt[6], dry = 1 - 0.8 * max(0, v * 2 - 1)
                    wl[i] = L[i] * v; wr[i] = R[i] * v
                    L[i] *= dry; R[i] *= dry
                }
                rev.process(wl, wr, n, seconds: rt)
                for i in 0..<n { L[i] += wl[i] * 1.5; R[i] += wr[i] * 1.5 }
            }
        }
        rvTail = t > 0.001 ? Int(sr * Double(rt) * 1.5) : rvTail - n
        if rvTail <= 0 && t <= 0.001 { rvTail = 0; amt[6] = 0; rev.clear() }
    }
}
