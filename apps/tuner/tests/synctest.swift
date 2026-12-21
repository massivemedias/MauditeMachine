import Foundation

// Banc du SYNC de MM-DECKS (façon CDJ) : MASTER, départ calé sur le grid, phase gardée, KEY SYNC.
// Compilé avec DecksAudio.swift + BeatAnalysis.swift (BeatGrid et EditorError remplacés ici).

struct BeatGrid { var bpm: Double; var first: Double }
enum EditorError: Error { case read, write, tooLong }

@main
struct SyncTest {
    static let sr = 44100.0
    static var failed = false
    static func check(_ ok: Bool, _ msg: String) {
        print((ok ? "OK   " : "FAIL ") + msg)
        if !ok { failed = true }
    }

    /// Morceau synthétique : clic à chaque temps de la grille (ou une sinusoïde), 60 s.
    static func track(bpm: Double, first: Double, key: String, sine: Double = 0) -> DeckTrack {
        let n = Int(60 * sr)
        let l = UnsafeMutablePointer<Int16>.allocate(capacity: n); l.initialize(repeating: 0, count: n)
        let r = UnsafeMutablePointer<Int16>.allocate(capacity: n); r.initialize(repeating: 0, count: n)
        if sine > 0 {
            for i in 0..<n { let v = Int16(12000 * sin(2 * .pi * sine * Double(i) / sr)); l[i] = v; r[i] = v }
        } else {
            var t = first
            while t < 59 { let i = Int(t * sr); for k in 0..<40 { l[i + k] = 20000; r[i + k] = 20000 }; t += 60 / bpm }
        }
        return DeckTrack(left: l, right: r, count: n, sampleRate: sr, path: "/tmp/x", title: "x", bpm: bpm, firstBeat: first, key: key, wave: [])
    }

    static let L = UnsafeMutablePointer<Float>.allocate(capacity: 4096)
    static let R = UnsafeMutablePointer<Float>.allocate(capacity: 4096)
    static func run(_ e: DecksEngine, _ sec: Double, _ each: (() -> Void)? = nil) {
        var left = Int(sec * sr)
        while left > 0 { let n = min(512, left); e.renderOffline(L, R, n); left -= n; each?() }
    }
    /// Écart de phase B - A en millisecondes (mesure du MASTER).
    static func errMs(_ e: DecksEngine, _ m: Int) -> Double {
        let a = e.decks[m], b = e.decks[1 - m]
        var d = b.barPhase() - a.barPhase()
        if d > 0.5 { d -= 1 }
        if d < -0.5 { d += 1 }
        return d * 4 * a.track!.beatSec / e.pitchFactor(m) * 1000
    }

    static func main() {
        // 1. A joue (sans SYNC) = MASTER ; B en SYNC part sur son cue (un temps 1) à des moments variés
        var worstStart = 0.0, worstRun = 0.0, worstWait = 0.0
        for k in 0..<24 {
            let e = DecksEngine()
            e.prepareOffline(sr)
            e.locked {
                e.decks[0].setTrack(track(bpm: 126, first: 0.37, key: "7B"))
                e.decks[1].setTrack(track(bpm: 124, first: 0.12, key: "6A"))
                e.decks[1].syncOn = true
                e.decks[1].pendingSeek = (0.12 + 4 * 60 / 124.0) * sr   // cue sur le temps 1 de la 2e mesure
                e.decks[0].setPlaying(true)
            }
            run(e, 2.0 + Double(k) * 0.0731)
            e.locked { e.decks[1].setPlaying(true) }
            var started = -1.0, t = 0.0
            run(e, 6) {
                t += 512 / sr
                let b = e.decks[1]
                if started < 0 && b.startIn < 0 && b.lastRate > 0 { started = t; worstStart = max(worstStart, abs(errMs(e, 0))) }
                if started >= 0 { worstRun = max(worstRun, abs(errMs(e, 0))) }
            }
            worstWait = max(worstWait, started)
            if k == 0 { check(e.master == 0, "A est MASTER") }
            check(abs(e.pitchFactor(1) * 124 - 126) < 0.01, "B au tempo du MASTER (essai \(k))")
        }
        check(worstStart < 1.0, String(format: "départ calé sur le grid : pire écart %.3f ms", worstStart))
        check(worstRun < 1.0, String(format: "phase gardée pendant 6 s : pire écart %.3f ms", worstRun))
        check(worstWait < 60 / 126.0 / 2 + 0.03, String(format: "attente max %.3f s (au plus un demi-temps)", worstWait))

        // 2. Les deux en SYNC : A part d'abord (MASTER), puis B ; le MASTER change de tempo, B suit en phase
        do {
            let e = DecksEngine()
            e.prepareOffline(sr)
            e.locked {
                e.decks[0].setTrack(track(bpm: 122, first: 0.5, key: "8A"))
                e.decks[1].setTrack(track(bpm: 128, first: 0.2, key: "8A"))
                e.decks[0].syncOn = true; e.decks[1].syncOn = true
                e.decks[0].setPlaying(true)
            }
            run(e, 3.3)
            e.locked { e.decks[1].setPlaying(true) }
            run(e, 2)
            check(e.master == 0, "les deux en SYNC : la première qui joue reste MASTER")
            e.locked { e.params.pitch[0] = 0.3 }
            var worst = 0.0
            run(e, 1)
            run(e, 6) { worst = max(worst, abs(errMs(e, 0))) }
            check(abs(e.pitchFactor(1) * 128 - 122 * e.pitchFactor(0)) < 0.01, "B suit le tempo du MASTER changé")
            check(worst < 1.5, String(format: "phase après changement de tempo : pire écart %.3f ms", worst))
            // le MASTER s'arrête : B devient MASTER sans changer de tempo
            let before = e.pitchFactor(1) * 128
            e.locked { e.decks[0].setPlaying(false) }
            run(e, 0.1)
            check(e.master == 1, "MASTER passe à B quand A s'arrête")
            check(abs(e.pitchFactor(1) * 128 - before) < 0.05, "B garde son tempo en devenant MASTER")
        }

        // 3. KEY SYNC : B (6A) prend la tonalité de A (7B) : -5 demi-tons, tempo gardé
        do {
            let e = DecksEngine()
            e.prepareOffline(sr)
            e.locked {
                e.decks[0].setTrack(track(bpm: 126, first: 0.37, key: "7B"))
                e.decks[1].setTrack(track(bpm: 124, first: 0.12, key: "6A", sine: 440))
                e.decks[1].syncOn = true; e.decks[1].keySync = true
                e.decks[0].setPlaying(true)
                e.params.fader[0] = 0                // on n'écoute que B
            }
            run(e, 1)
            e.locked { e.decks[1].setPlaying(true) }
            run(e, 1)
            check(e.decks[1].keySemis == -5, "KEY SYNC : \(e.decks[1].keySemis) demi-tons (attendu -5)")
            check(DecksEngine.shiftedKey("6A", -5) == "7A", "clé affichée 6A -5 = 7A")
            // fréquence de B mesurée par passages à zéro sur 1 s
            var crossings = 0, last: Float = 0, n = 0
            while n < Int(sr) {
                e.renderOffline(L, R, 512)
                for i in 0..<512 { if last <= 0 && L[i] > 0 { crossings += 1 }; last = L[i] }
                n += 512
            }
            let f = Double(crossings) * sr / Double(n)
            let want = 440 * pow(2, -5.0 / 12)
            check(abs(f - want) < 4, String(format: "hauteur : %.1f Hz (attendu %.1f)", f, want))
        }

        // 4. Un coup de BEND en SYNC est gardé (calage à l'oreille), sans dérive ensuite
        do {
            let e = DecksEngine()
            e.prepareOffline(sr)
            e.locked {
                e.decks[0].setTrack(track(bpm: 126, first: 0.37, key: "7B"))
                e.decks[1].setTrack(track(bpm: 124, first: 0.12, key: "6A"))
                e.decks[1].syncOn = true
                e.decks[0].setPlaying(true)
            }
            run(e, 1.3)
            e.locked { e.decks[1].setPlaying(true) }
            run(e, 1)
            e.locked { e.decks[1].bend = 1 }
            run(e, 0.25)
            e.locked { e.decks[1].bend = 0 }
            run(e, 0.3)
            let kept = errMs(e, 0)
            var lo = 1e9, hi = -1e9
            run(e, 5) { let x = errMs(e, 0); lo = min(lo, x); hi = max(hi, x) }
            check(abs(kept) > 3, String(format: "BEND : écart choisi %.2f ms", kept))
            check(hi - lo < 1.0, String(format: "écart gardé ensuite (variation %.3f ms)", hi - lo))
        }

        // 5. Grid recalé sur l'attaque du kick (grid de Rekordbox / MP3 décalé de 25 ms)
        do {
            let t = track(bpm: 124, first: 0.12, key: "6A")
            var mono = [Float](repeating: 0, count: t.count)
            for i in 0..<t.count { mono[i] = Float(t.left[i]) / 32768 }
            let ref = DeckAnalysis.attack(stride(from: 0, to: mono.count - 3, by: 4).map { (mono[$0] + mono[$0 + 1] + mono[$0 + 2] + mono[$0 + 3]) / 4 }, sr: sr / 4, bpm: 124) ?? -1
            let a = DeckTrack.onKick(mono, sampleRate: sr, bpm: 124, first: 0.12 + 0.025)
            let b = DeckTrack.onKick(mono, sampleRate: sr, bpm: 124, first: 0.12 - 0.02)
            check(abs(a - b) < 0.0005 && abs(a - ref) < 0.0005, String(format: "grid recalé : %.4f et %.4f (kick %.4f)", a, b, ref))
        }

        if failed { print("ÉCHEC"); exit(1) }
        print("Tout est bon")
    }
}
