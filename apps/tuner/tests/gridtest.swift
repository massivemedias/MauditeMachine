import Foundation

// Banc de la grille : kicks synthétiques à un tempo et un premier temps connus (avec basse sur les
// contretemps et charleys), l'analyse doit retrouver le tempo et poser le temps sur l'attaque du kick.
@main
struct GridTest {
    static func make(bpm: Double, first: Double, seconds: Double, sr: Double) -> [Float] {
        let n = Int(seconds * sr)
        var x = [Float](repeating: 0, count: n)
        let beat = 60 / bpm
        var seed: UInt32 = 1
        func noise() -> Float { seed = seed &* 1664525 &+ 1013904223; return Float(Int32(bitPattern: seed)) / Float(Int32.max) }
        var t = first, k = 0
        while t < seconds - 1 {
            let s0 = Int(t * sr)
            for i in 0..<Int(0.25 * sr) where s0 + i < n {           // kick : 120 Hz -> 50 Hz, déclin
                let tt = Double(i) / sr
                let f = 50 + 70 * exp(-tt * 40)
                x[s0 + i] += Float(sin(2 * .pi * f * tt) * exp(-tt * 9)) * 0.9
            }
            let off = Int((t + beat / 2) * sr)
            for i in 0..<Int(0.18 * sr) where off + i < n {          // basse sur le contretemps
                let tt = Double(i) / sr
                x[off + i] += Float(sin(2 * .pi * 82 * tt) * min(1, tt * 60) * exp(-tt * 6)) * 0.5
            }
            for i in 0..<Int(0.04 * sr) where off + i < n {          // charley
                x[off + i] += noise() * Float(exp(-Double(i) / sr * 90)) * 0.25
            }
            k += 1; t = first + Double(k) * beat
        }
        return x
    }

    static func main() {
        let sr = 11025.0
        var fails = 0
        for (bpm, first) in [(125.0, 0.300), (122.0, 0.050), (128.0, 0.421), (118.0, 0.0)] {
            let x = make(bpm: bpm, first: first, seconds: 150, sr: sr)
            let r = DeckAnalysis.analyse(decimated: x, sr: sr)
            let beat = 60 / bpm
            var e = (r.firstBeat - first).truncatingRemainder(dividingBy: beat)
            if e > beat / 2 { e -= beat }; if e < -beat / 2 { e += beat }
            let ok = abs(r.bpm - bpm) < 0.03 && abs(e) < 0.012
            print(String(format: "%@ bpm %.2f -> %.3f, premier temps %.3f -> %.3f (écart %.1f ms)", ok ? "OK  " : "RATE", bpm, r.bpm, first, r.firstBeat, e * 1000))
            if !ok { fails += 1 }
        }
        exit(fails == 0 ? 0 : 1)
    }
}
