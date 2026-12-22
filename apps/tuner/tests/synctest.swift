import Foundation

// Banc du SYNC de MM-DECKS (façon CDJ) : MASTER, départ calé sur le grid, phase gardée, KEY SYNC.
// Compilé avec DecksAudio.swift + BeatAnalysis.swift (BeatGrid et EditorError remplacés ici).

struct BeatGrid { var bpm: Double; var first: Double; var rekordbox = false }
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

        // 5. Grid : Rekordbox + sans perte = intact ; MP3 décalé de 25 / 50 ms ou analyse en retard = sur le début du kick
        do {
            let bpm = 125.0, real = 0.483, n = Int(60 * sr)
            var mono = [Float](repeating: 0, count: n)
            var t = real
            while t < 59 {                                       // clic du kick, puis son corps, plus fort, 50 ms après
                let s = Int(t * sr)
                for i in 0..<Int(0.22 * sr) {
                    let tt = Double(i) / sr
                    let body = min(1, 0.45 + max(0, tt - 0.045) * 60)
                    mono[s + i] = Float(sin(2 * .pi * (50 + 90 * exp(-tt * 45)) * tt + 1.2) * body * exp(-tt * 9))
                }
                t += 60 / bpm
            }
            func g(_ first: Double, _ path: String, _ rb: Bool) -> Double {
                DeckTrack.gridStart(mono, sampleRate: sr, bpm: bpm, first: first, path: path, rekordbox: rb)
            }
            check(g(real + 0.01, "/a/x.AIFF", true) == real + 0.01, "grid de Rekordbox intact sur un AIFF")
            for off in [0.051, 0.025, 0.0, -0.025] {
                let e = (g(real + off, "/a/x.mp3", true) - real) * 1000
                check(abs(e) < 5, String(format: "MP3 décalé de %.0f ms : grid à %.1f ms du kick", off * 1000, e))
            }
            let e = (g(real + 0.04, "/a/x.wav", false) - real) * 1000
            check(abs(e) < 5, String(format: "analyse 40 ms en retard : grid à %.1f ms du kick", e))
        }

        // 6. HOT CUE : toujours sur le temps du grid le plus proche de la tête de lecture ; anciens cues recalés
        do {
            let d = DeckCore(), t = track(bpm: 125, first: 0.003, key: "7B")
            d.setTrack(t); d.pendingSeek = -1
            var worst = 0.0
            for (i, p) in [0.483, 1.17, 10.0, 20.31].enumerated() {
                d.pos = p * sr; d.hotCuePress(i)
                let k = (d.hotCueSec(i) - 0.003) / 0.48
                worst = max(worst, abs(k - k.rounded()) * 480)
                check(abs(d.hotCueSec(i) - p) <= 0.2401, String(format: "HOT CUE %d : tête %.3f s, posé à %.3f s", i + 1, p, d.hotCueSec(i)))
            }
            check(worst < 0.01, "HOT CUES pile sur le grid")
            d.setTrack(track(bpm: 125, first: 0.3, key: "7B")); d.pendingSeek = -1
            d.pos = 0; d.hotCuePress(0)
            check(abs(d.hotCueSec(0) - 0.3) < 0.001, "HOT CUE avant le premier temps : sur le premier temps")
            let m = DeckTrack(left: .allocate(capacity: 1), right: .allocate(capacity: 1), count: 1, sampleRate: sr, path: "", title: "",
                              bpm: 125, firstBeat: 0.003, key: "", wave: [], oldFirstBeat: 0.0429)
            check(abs(m.movedCue(0.5229) - 0.483) < 0.0005, "ancien HOT CUE 40 ms trop tard : recalé")
            check(m.movedCue(m.movedCue(0.5229)) == m.movedCue(0.5229) && m.movedCue(0.7) == 0.7 && m.movedCue(-1) == -1, "recalé une seule fois, les autres intacts")
        }

        // 6. SYNC allumé sur B seulement (elle suit A, puis devient MASTER quand A s'arrête) : A relancée entre en SYNC
        do {
            var worst = 0.0
            for k in 0..<8 {
                let e = DecksEngine()
                e.prepareOffline(sr)
                e.locked {
                    e.decks[0].setTrack(track(bpm: 122, first: 0.004, key: "9A"))
                    e.decks[1].setTrack(track(bpm: 127, first: 0.12, key: "4A"))
                    e.decks[1].syncOn = true
                    e.decks[0].setPlaying(true)
                }
                run(e, 1)
                e.locked { e.decks[1].setPlaying(true) }
                run(e, 2)
                e.locked { e.decks[0].setPlaying(false); e.decks[0].pendingSeek = (0.004 + 8 * 60 / 122.0) * sr }
                run(e, 1 + Double(k) * 0.13)
                e.locked { e.decks[0].setPlaying(true) }
                run(e, 1)
                run(e, 3) { worst = max(worst, abs(errMs(e, 1))) }
                if k == 0 {
                    check(e.master == 1 && e.decks[0].syncOn, "A relancée entre en SYNC sur B")
                    check(abs(e.pitchFactor(1) * 127 - 122) < 0.01, "B garde 122 BPM")
                }
            }
            check(worst < 1.0, String(format: "A relancée : pire écart %.3f ms", worst))
        }

        // 7. Un calage à l'oreille ne passe pas au morceau suivant
        do {
            let e = DecksEngine()
            e.prepareOffline(sr)
            e.locked {
                e.decks[0].setTrack(track(bpm: 126, first: 0.37, key: "7B"))
                e.decks[1].setTrack(track(bpm: 124, first: 0.12, key: "6A"))
                e.decks[1].syncOn = true
                e.decks[0].setPlaying(true); e.decks[1].setPlaying(true)
            }
            run(e, 2)
            e.locked { e.decks[1].bend = 1 }
            run(e, 0.3)
            e.locked { e.decks[1].bend = 0 }
            run(e, 1)
            check(abs(e.decks[1].syncOffset) > 0.003, "calage à l'oreille retenu")
            e.locked { e.decks[1].setTrack(track(bpm: 125, first: 0.2, key: "6A")); e.decks[1].setPlaying(true) }
            run(e, 2)
            check(abs(errMs(e, 0)) < 1.0, String(format: "morceau suivant sans l'ancien calage : %.3f ms", errMs(e, 0)))
        }

        // 8. Grid réglé à la main : décalage, temps 1, tempo, RESET, et la platine en SYNC suit
        do {
            let e = DecksEngine()
            e.prepareOffline(sr)
            e.locked {
                e.decks[0].setTrack(track(bpm: 126, first: 0.37, key: "7B"))
                e.decks[1].setTrack(track(bpm: 124, first: 0.12, key: "6A"))
                e.decks[1].syncOn = true
                e.decks[0].setPlaying(true); e.decks[1].setPlaying(true)
            }
            run(e, 2)
            let t = e.decks[1].track!
            e.locked { e.editGrid(1, .shift(0.02)) }
            check(abs(t.firstBeat - 0.14) < 1e-6 && t.manualGrid, "grid décalé de 20 ms")
            run(e, 6)
            check(abs(errMs(e, 0)) < 1.0, String(format: "SYNC sur le grid décalé : %.3f ms", errMs(e, 0)))
            e.locked { e.editGrid(1, .oneHere) }
            let ph = e.decks[1].barPhase()
            check(min(ph, 1 - ph) < 1e-6, "1 HERE : temps 1 sous la tête de lecture")
            e.locked { e.editGrid(1, .bpm(0.01)) }
            check(abs(t.bpm - 124.01) < 1e-6, "BPM + 0,01")
            e.locked { e.editGrid(1, .reset) }
            check(t.bpm == 124 && t.firstBeat == 0.12 && !t.manualGrid, "RESET : grid d'origine")
        }

        if failed { print("ÉCHEC"); exit(1) }
        print("Tout est bon")
    }
}
