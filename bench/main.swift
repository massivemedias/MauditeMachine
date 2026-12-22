import AppKit
import SwiftUI
import AVFoundation

// Banc de la face Decks : captures et mesure CPU (ancienne et nouvelle version, mêmes scènes)
let args = CommandLine.arguments
let tag = args.count > 1 ? args[1] : "x"
let out = args.count > 2 ? args[2] : "/tmp/bench"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
setvbuf(stdout, nil, _IONBF, 0)

func cpu() -> Double {
    var u = rusage(); getrusage(RUSAGE_SELF, &u)
    return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
}
func shell(_ c: String) -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/bash"); p.arguments = ["-c", c]
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    try? p.run(); let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
func server() -> Double {
    let t = shell("ps -A -o time=,comm= | grep WindowServer | head -1 | awk '{print $1}'").split(separator: ":").compactMap { Double($0) }
    return t.reduce(0) { $0 * 60 + $1 }
}
/// Attente du fil principal (ms) : ce que ressent la souris.
final class Lag: @unchecked Sendable {
    let lock = NSLock(); var v: [Double] = []; var on = true
    func start() {
        Thread.detachNewThread { [self] in
            while on {
                let t = CACurrentMediaTime()
                DispatchQueue.main.async { let d = (CACurrentMediaTime() - t) * 1000; self.lock.lock(); self.v.append(d); self.lock.unlock() }
                usleep(7000)
            }
        }
    }
    func stop() -> String {
        on = false; lock.lock(); defer { lock.unlock() }
        let s = v.sorted(); guard s.count > 10 else { return "?" }
        return String(format: "attente fil principal : moyenne %.1f ms, 95 %% %.1f ms, max %.1f ms", s.reduce(0, +) / Double(s.count), s[Int(Double(s.count) * 0.95)], s.last!)
    }
}
func track(_ title: String, bpm: Double, first: Double, key: String, minutes: Double, seed: UInt64) -> DeckTrack {
    let sr = 44100.0, n = Int(minutes * 60 * sr)
    let l = UnsafeMutablePointer<Int16>.allocate(capacity: n), r = UnsafeMutablePointer<Int16>.allocate(capacity: n)
    let beat = 60 / bpm
    for i in 0..<n {
        let t = Double(i) / sr - first, p = t < 0 ? 1 : fmod(t, beat)
        let v = Int16(14000 * exp(-p * 14) * sin(2 * .pi * 55 * p) + 1500 * sin(2 * .pi * 220 * t))
        l[i] = v; r[i] = v
    }
    let bins = Int(minutes * 60 * DeckTrack.waveRate)
    var w = [UInt8](repeating: 0, count: bins * 4), s = seed
    func rnd() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 40) / Double(1 << 24) }
    for b in 0..<bins {
        let t = Double(b) / DeckTrack.waveRate, p = max(0, fmod(t - first + beat * 100, beat)), part = Int(t / 32) % 4
        let low = part == 2 ? 0.15 : exp(-p * 9), mid = 0.35 + 0.3 * rnd(), hi = abs(p - beat / 2) < 0.03 ? 0.9 : 0.2 + 0.25 * rnd()
        w[b * 4] = 200; w[b * 4 + 1] = UInt8(low * 240); w[b * 4 + 2] = UInt8(mid * 230); w[b * 4 + 3] = UInt8(hi * 200)
    }
    return DeckTrack(left: l, right: r, count: n, sampleRate: sr, path: "/tmp/\(seed).aiff", title: title, bpm: bpm, firstBeat: first, key: key, wave: w)
}

@MainActor var win: NSWindow!
@MainActor var face: DecksFaceView!
@MainActor func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
@MainActor func shot(_ name: String) async {
    let p = "\(out)/\(tag)-\(name).png"
    let r = shell("screencapture -x -o -l\(win.windowNumber) \(p)")
    if !r.isEmpty { print("screencapture :", r) }
    let b = face.bounds
    if let l = face.layer, let c = CGContext(data: nil, width: Int(b.width) * 2, height: Int(b.height) * 2, bitsPerComponent: 8, bytesPerRow: 0,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        c.scaleBy(x: 2, y: 2)
        if l.contentsAreFlipped() { c.translateBy(x: 0, y: b.height); c.scaleBy(x: 1, y: -1) }
        l.render(in: c)
        if let i = c.makeImage() { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(out)/\(tag)-\(name)-layer.png")) }
    }
}
@MainActor func measure(_ name: String, _ sec: Double, _ each: (@MainActor () -> Void)? = nil) async {
    // ps bloque le fil principal : il est lance hors de la mesure
    let w0 = server(), c0 = cpu(), t0 = CACurrentMediaTime()
    let lag = Lag(); lag.start()
    if let each { while CACurrentMediaTime() - t0 < sec { each(); await wait(0.008) } } else { await wait(sec) }
    let dt = CACurrentMediaTime() - t0, wait = lag.stop(), c1 = cpu(), w1 = server()
    print(String(format: "%@ | %@ : app %.1f %% d'un coeur, WindowServer %.1f %% | %@", tag, name, (c1 - c0) / dt * 100, (w1 - w0) / dt * 100, wait))
}
let W = 1600.0, H = 1000.0
@MainActor func pt(_ x: Double, _ y: Double) -> NSPoint {
    let b = face.bounds, sc = min(b.width / 1828, b.height / 945), extra = b.height / b.width > 945.0 / 1828 ? b.height / sc - 945 : 0
    let band = extra >= 110 ? (min(extra, 380) * 2).rounded() / 2 : 0
    let ox = (b.width - 1828 * sc) / 2, oy = (b.height - (945 + band) * sc) / 2
    return NSPoint(x: ox + x * sc, y: b.height - (oy + (y + band) * sc))
}
@MainActor func mouse(_ t: NSEvent.EventType, _ p: NSPoint) {
    guard let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
    switch t { case .leftMouseDown: face.mouseDown(with: e); case .leftMouseDragged: face.mouseDragged(with: e); default: face.mouseUp(with: e) }
}
@MainActor func click(_ x: Double, _ y: Double) async { mouse(.leftMouseDown, pt(x, y)); await wait(0.05); mouse(.leftMouseUp, pt(x, y)); await wait(0.05) }
@MainActor func check(_ ok: Bool, _ m: String) { print((ok ? "OK   " : "FAIL ") + tag + " " + m) }

@MainActor func scenes() async {
    let eng = DecksEngine.shared
    eng.prepareOffline(44100)
    win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H), styleMask: [.borderless], backing: .buffered, defer: false)
    face = DecksFaceView()
    face.frame = NSRect(x: 0, y: 0, width: W, height: H); face.autoresizingMask = [.width, .height]
    win.contentView!.wantsLayer = true
    win.contentView!.addSubview(face)
    win.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    await wait(1.5)
    print(tag, "fenetre", win.frame, "echelle", win.backingScaleFactor, "visible", win.occlusionState.contains(.visible), "ecran", NSScreen.main?.frame ?? .zero)
    await shot("vide")
    let a = track("Maudite Machine - Voodoo", bpm: 124, first: 0.31, key: "7B", minutes: 6, seed: 11)
    let b = track("Maudite Machine - Abyss", bpm: 121.5, first: 0.12, key: "6A", minutes: 5, seed: 29)
    eng.locked {
        eng.decks[0].setTrack(a); eng.decks[1].setTrack(b)
        eng.decks[0].pendingSeek = 61.37 * 44100; eng.decks[1].pendingSeek = 95.02 * 44100
        eng.decks[0].cuePos = 60 * 44100; eng.decks[1].cuePos = 0.12 * 44100
        eng.decks[0].hot = [58.0 * 44100, 62.5 * 44100, -1, 200 * 44100]; eng.decks[1].hot = [-1, 93.4 * 44100, -1, -1]
    }
    // le moteur, au rythme d'une carte son
    let L = UnsafeMutablePointer<Float>.allocate(capacity: 512), R = UnsafeMutablePointer<Float>.allocate(capacity: 512)
    final class Flag: @unchecked Sendable { var on = true }
    let run = Flag()
    Thread.detachNewThread {
        var next = CACurrentMediaTime()
        while run.on {
            eng.renderOffline(L, R, 512)
            next += 512 / 44100.0
            let d = next - CACurrentMediaTime()
            if d > 0 { usleep(UInt32(d * 1e6)) } else { next = CACurrentMediaTime() }
        }
    }
    await wait(0.3)
    eng.locked { eng.decks[0].loopStart = 63 * 44100; eng.decks[0].loopEnd = 65 * 44100; eng.decks[0].loopBeatsActive = 4 }
    await wait(1.2)
    await shot("pause")
    await wait(2)
    await measure("au repos, deux morceaux charges", 10)
    // les gestes
    eng.locked { eng.decks[0].loopStart = -1; eng.decks[0].loopEnd = -1; eng.decks[0].loopBeatsActive = 0 }
    let g0 = eng.params.gain[0]
    mouse(.leftMouseDown, pt(714, 304)); for i in 0..<20 { mouse(.leftMouseDragged, pt(714, 304 - Double(i) * 3)); await wait(0.01) }; mouse(.leftMouseUp, pt(714, 247))
    check(eng.params.gain[0] > g0 + 0.2, "glisser GAIN A : \(g0) -> \(eng.params.gain[0])")
    await click(98, 825); check(eng.decks[0].playing, "PLAY A")
    await click(1232 + 82, 825); check(eng.decks[1].playing, "PLAY B")
    await click(1232 + 166 + 38, 897); check(eng.decks[1].syncOn, "SYNC B")
    await wait(2)
    await measure("deux platines jouent", 12)
    await shot("lecture")
    let p0 = eng.locked { eng.decks[0].positionSec }; await wait(1); let p1 = eng.locked { eng.decks[0].positionSec }
    check(abs(p1 - p0 - 1) < 0.15, String(format: "la platine avance : %.2f s en 1 s", p1 - p0))
    var k = 0.0
    mouse(.leftMouseDown, pt(714, 645))
    await measure("deux platines jouent, un knob tourne", 6) { k += 1; mouse(.leftMouseDragged, pt(714, 645 + 40 * sin(k / 12))) }
    mouse(.leftMouseUp, pt(714, 645))
    // la liste
    let real = (try? JSONSerialization.jsonObject(with: Data(contentsOf: Bundle.main.url(forResource: "mm-releases", withExtension: "json")!))) as? [String: Any]
    let names = ((real?["tracks"] as? [[String: Any]]) ?? []).compactMap { $0["title"] as? String }
    var lib: [Track] = []
    for i in 0..<1800 {
        var t = Track(path: "/tmp/Musique/\(i).aiff", title: names.isEmpty ? "?" : names[i % names.count], artist: "Maudite Machine", duration: 300, kind: .audio, format: "AIFF", peaks: nil)
        t.analyzed = true; t.grid = [0, 0]; t.rgb = []; t.key = ""
        lib.append(t)
    }
    Library.shared.tracks = lib
    await click(16 + 34 + 38, 83)
    await wait(0.6)
    await shot("liste")
    await measure("liste ouverte, deux platines jouent", 5)
    await click(16 + 474 + 37, 71)       // DONE
    await wait(0.4)
    for (w, h, n) in [(1280.0, 662.0, "petit"), (1000.0, 1000.0, "haut"), (1600.0, 1000.0, "retour")] {
        win.setContentSize(NSSize(width: w, height: h)); await wait(1); await shot(n)
    }
    eng.locked { for d in eng.decks { d.setPlaying(false) } }
    win.orderOut(nil); await wait(3)
    await measure("fenetre cachee, rien ne joue", 6)
    run.on = false
}

/// Nouvelle version : la vraie sortie audio s'arrete au repos et repart (volume a zero).
@MainActor func audio() async {
#if NEWFACE
    let eng = DecksEngine.shared
    let probe = AVAudioEngine()
    let dev = probe.outputNode.outputFormat(forBus: 0)
    withExtendedLifetime(probe) {}
    print("sortie de cette machine :", dev)
    eng.locked { eng.params.master = 0 }
    print("fenetre")
    win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = NSHostingView(rootView: AnyView(DecksWindowView()))
    win.makeKeyAndOrderFront(nil)
    await wait(1.5)
    let t = track("Maudite Machine - Voodoo", bpm: 124, first: 0.31, key: "7B", minutes: 3, seed: 11)
    eng.locked { eng.decks[0].setTrack(t) }
    func moves(_ m: String) async {
        let a = eng.locked { eng.decks[0].positionSec }; await wait(2); let b = eng.locked { eng.decks[0].positionSec }
        check(abs(b - a - 2) < 0.3, m + String(format: " : %.2f s en 2 s", b - a))
    }
    DecksUI.lastDeck = 0
    print("espace")
    DecksUI.spaceKey(); await wait(0.6); await moves("espace lance la platine")
    DecksUI.spaceKey(); await wait(0.3)
    win.contentView = NSHostingView(rootView: AnyView(Color.black))      // Decks ferme : la sortie s'endort apres 3 s
    await wait(6)
    await measure("Decks ferme, sortie endormie", 5)
    win.contentView = NSHostingView(rootView: AnyView(DecksWindowView()))
    await wait(1)
    DecksUI.spaceKey(); await wait(0.6); await moves("la sortie se reveille et la platine repart")
    eng.toggleRec(eng.recMix, name: "MIX"); await wait(3); eng.toggleRec(eng.recMix, name: "MIX"); await wait(1.5)
    if let u = eng.lastRecording, let f = try? AVAudioFile(forReading: u) {
        let s = Double(f.length) / f.processingFormat.sampleRate
        check(abs(s - 3) < 0.5, String(format: "REC MIX : %.2f s ecrites", s)); try? FileManager.default.removeItem(at: u)
    } else { check(false, "REC MIX : aucun fichier") }
    DecksUI.spaceKey()
    // l'Editor : la sortie s'arrete apres la lecture
#endif
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
FA.register()
Task { @MainActor in
    await wait(0.5)
    if args.contains("audio") { await audio() } else { await scenes() }
    print(tag, "fini"); exit(0)
}
app.run()
