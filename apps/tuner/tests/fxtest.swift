import Foundation

// Banc du filtre COLOR et des effets de Decks (DecksFX.swift, seul fichier nécessaire, tourne aussi sous Linux).

@main
struct FxTest {
    static let sr = 44100.0
    static var failed = false
    static func check(_ ok: Bool, _ msg: String) { print((ok ? "OK   " : "FAIL ") + msg); if !ok { failed = true } }
    static func db(_ x: Double) -> Double { 20 * log10(max(x, 1e-9)) }
    static func rms(_ x: ArraySlice<Float>) -> Double { sqrt(x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, x.count))) }
    static func peak(_ x: ArraySlice<Float>) -> Double { Double(x.reduce(Float(0)) { max($0, abs($1)) }) }

    static func filtered(_ x: [Float], reso: Float, _ knob: (Double) -> Float) -> [Float] {
        var l = x, r = x, f = DJFilter(); f.prepare(sr)
        l.withUnsafeMutableBufferPointer { a in r.withUnsafeMutableBufferPointer { b in
            var i = 0
            while i < a.count { let n = min(512, a.count - i); f.process(a.baseAddress! + i, b.baseAddress! + i, n, knob: knob(Double(i) / sr), reso: reso); i += n }
        } }
        return l
    }
    static func sine(_ hz: Double, _ sec: Double, _ amp: Double = 0.25) -> [Float] { (0..<Int(sec * sr)).map { Float(amp * sin(2 * .pi * hz * Double($0) / sr)) } }
    /// Gain du filtre à une fréquence, en dB.
    static func gain(_ hz: Double, _ knob: Float, _ reso: Float) -> Double {
        let x = sine(hz, 1), y = filtered(x, reso: reso) { _ in knob }
        return db(rms(y[22050...]) / rms(x[22050...]))
    }

    static var clock = FxRack.Clock()
    static func fx(_ x: [Float], _ y: [Float]? = nil, _ set: (Double) -> [Float]) -> ([Float], [Float]) {
        var l = x, r = y ?? x, k = FxRack(); k.prepare(sr)
        l.withUnsafeMutableBufferPointer { a in r.withUnsafeMutableBufferPointer { b in
            var i = 0
            while i < a.count {
                let n = min(512, a.count - i)
                var c = clock
                c.beat = (Double(i) / sr / c.beatSec).truncatingRemainder(dividingBy: 4)
                k.process(a.baseAddress! + i, b.baseAddress! + i, n, set(Double(i) / sr), c); i += n
            }
        } }
        return (l, r)
    }
    static func one(_ i: Int, _ v: Float) -> [Float] { var a = [Float](repeating: 0, count: 7); a[i] = v; return a }

    static func main() {
        // 1. FILTER
        let noise: [Float] = { var s: UInt64 = 7; return (0..<Int(4 * sr)).map { _ in s = s &* 6364136223846793005 &+ 1442695040888963407; return (Float(s >> 40) / Float(1 << 24) - 0.5) * 0.4 } }()
        check(filtered(noise, reso: 0.5) { _ in 0.5 } == noise, "bouton au centre : son intact, bit pour bit")
        for (name, knob) in [("passe-bas", Float(0.25)), ("passe-haut", Float(0.75))] {
            let fc = Double(DJFilter.cutoff(DJFilter.position(knob))), low = knob < 0.5
            let slope = gain(low ? fc * 2 : fc / 2, knob, 0) - gain(low ? fc * 4 : fc / 4, knob, 0)
            check(abs(gain(fc, knob, 0) + 3) < 0.5, String(format: "%@ : coupure %.0f Hz, %.1f dB", name, fc, gain(fc, knob, 0)))
            check(abs(slope - 24) < 1.5, String(format: "%@ : pente %.1f dB par octave", name, slope))
            check(abs(gain(low ? fc / 8 : fc * 8, knob, 0.5)) < 0.3, "\(name) : le reste du son garde son niveau")
            print(String(format: "     résonance 0 / 50 / 100 %% : %.1f / %.1f / %.1f dB", gain(fc, knob, 0), gain(fc, knob, 0.5), gain(fc, knob, 1)))
        }
        check(db(rms(filtered(noise, reso: 0.5) { _ in 0 }[44100...]) / rms(noise[44100...])) < -20, "butée gauche : presque plus rien")
        check(gain(60, 1, 0.5) < -80, "butée droite : plus de basses")
        // le bouton tourné vite sur un son de 100 Hz (passe-bas ouvert) ne doit pas grésiller
        let sweep = filtered(sine(100, 2), reso: 0.5) { 0.5 - 0.2 * Float(0.5 - 0.5 * cos(2 * .pi * 2 * $0)) }
        var jump: Float = 0
        for i in 2..<sweep.count { jump = max(jump, abs(sweep[i] - 2 * sweep[i - 1] + sweep[i - 2])) }
        check(jump < 0.0001, String(format: "bouton tourné vite : pas de cran (%.6f)", jump))
        let wild = filtered(noise, reso: 1) { Float(0.5 + 0.5 * sin(2 * .pi * 9 * $0)) }
        check(peak(wild[...]) < 2.5 && wild.allSatisfy { $0.isFinite }, String(format: "résonance à fond, bouton secoué : stable (crête %.2f)", peak(wild[...])))

        // 2. Effets : à zéro, le son est intact ; à fond, volume raisonnable
        check(fx(noise) { _ in one(0, 0) }.0 == noise, "tous les effets à zéro : son intact, bit pour bit")
        clock = FxRack.Clock(beats: 0.5, timeIndex: 1, beatSec: 60 / 124.0, beat: 0)
        for i in 0..<7 {
            for v: Float in [0.5, 1] {
                let y = fx(noise) { _ in one(i, v) }.0
                let d = db(rms(y[88200...]) / rms(noise[88200...]))
                check(y.allSatisfy { $0.isFinite } && d < 6 && d > -7, String(format: "%@ à %.0f %% : %+.1f dB", FxRack.names[i], v * 100, d))
            }
        }
        // 3. ECHO : répétitions à la bonne place, et qui continuent quand on coupe
        var click = [Float](repeating: 0, count: Int(4 * sr)); for k in 0..<30 { click[k + 3000] = 0.8 }
        let d = Int((0.5 * clock.beatSec * sr).rounded())
        let e = fx(click) { $0 < 0.1 ? one(4, 0.8) : one(4, 0) }.0
        let first = (d + 2000..<d + 4000).max { abs(e[$0]) < abs(e[$1]) }!
        check(abs(first - 3000 - d) <= 40, String(format: "ECHO 1/2 : 1re répétition à %.1f ms (attendu %.1f)", Double(first - 3000) / sr * 1000, Double(d) / sr * 1000))
        let r2 = peak(e[(2 * d + 2500)..<(2 * d + 4000)]), r3 = peak(e[(3 * d + 2500)..<(3 * d + 4000)])
        check(r2 > 0.1 && r3 > 0.05 && r3 < r2, String(format: "ECHO coupé : les répétitions continuent (%.2f, %.2f)", r2, r3))
        // 4. SPIRAL à fond longtemps : borné, puis s'éteint
        let long = noise + noise + noise + [Float](repeating: 0, count: Int(20 * sr))
        let s = fx(long) { $0 < 12 ? one(5, 1) : one(5, 0) }.0
        check(peak(s[...]) < 3 && rms(s[(s.count - 44100)...]) < 0.001, String(format: "SPIRAL à fond 12 s : crête %.2f, éteint ensuite", peak(s[...])))
        // 5. TRANS : ouvert puis coupé, pile sur le temps
        clock.beats = 1
        let tr = fx([Float](repeating: 0.5, count: Int(4 * sr))) { _ in one(3, 0.6) }.0
        let b = clock.beatSec * sr
        func at(_ x: Double) -> Float { tr[Int(x * b)] }
        check(at(2.1) > 0.49 && at(2.45) > 0.49 && at(2.55) < 0.06 && at(2.95) < 0.06 && at(3.05) > 0.49, "TRANS 1 : ouvert sur le temps, coupé sur le contretemps")
        // 6. REVERB : durée selon TIME, stéréo
        for (i, want) in DJTune.reverbRT.enumerated() where want <= 3 {
            clock.timeIndex = i
            let burst = Array(noise[0..<8820]) + [Float](repeating: 0, count: Int(6 * sr))
            let (l, r) = fx(burst) { _ in one(6, 1) }
            func lev(_ t: Double) -> Double { db(rms(l[Int(t * sr)..<Int((t + 0.1) * sr)])) }
            let t1 = 0.35, t2 = 0.35 + Double(want) * 0.4, rt = 60 * (t2 - t1) / (lev(t1) - lev(t2))
            check(rt > Double(want) * 0.5 && rt < Double(want) * 1.2, String(format: "REVERB %d : s'éteint en %.1f s (graves et médiums : %.1f)", i, rt, want))
            var c = 0.0, p = 0.0, q = 0.0
            for j in 13230..<30000 { c += Double(l[j] * r[j]); p += Double(l[j] * l[j]); q += Double(r[j] * r[j]) }
            if i == 1 { check(abs(c / sqrt(p * q)) < 0.4, String(format: "REVERB : large en stéréo (corrélation %.2f)", c / sqrt(p * q))) }
        }
        // 7. Coût
        let t0 = Date(); _ = fx(noise + noise + noise) { _ in [Float](repeating: 0.6, count: 7) }
        print(String(format: "     les 7 effets ensemble : %.1f %% d'un cœur", Date().timeIntervalSince(t0) / 12 * 100))
        let t1 = Date(); _ = filtered(noise + noise + noise, reso: 0.5) { _ in 0.3 }
        print(String(format: "     un filtre : %.2f %% d'un cœur", Date().timeIntervalSince(t1) / 12 * 100))
        if failed { print("ÉCHEC"); exit(1) }
        print("Tout est bon")
    }
}
