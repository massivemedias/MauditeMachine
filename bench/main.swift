import AppKit
import SwiftUI
import AVFoundation

// Banc de la face Decks : captures et mesure CPU (ancienne et nouvelle version, mêmes scènes)
let mode = ProcessInfo.processInfo.environment["BENCH"] ?? ""
let args: [String] = mode.isEmpty ? CommandLine.arguments : ["Tuner", "new", "/tmp/out", mode]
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
/// CPU sans la sonde du fil principal (elle coute 2 a 3 % a elle seule).
@MainActor func still(_ name: String, _ sec: Double) async {
    let w0 = server(), c0 = cpu(), t0 = CACurrentMediaTime()
    await wait(sec)
    let dt = CACurrentMediaTime() - t0, c1 = cpu(), w1 = server()
    print(String(format: "%@ | %@ : app %.1f %% d'un coeur, WindowServer %.1f %%", tag, name, (c1 - c0) / dt * 100, (w1 - w0) / dt * 100))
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


/// L'app entiere : import, lecture, Decks, gestes au hasard, fermeture. Volume a zero.
#if NEWFACE
func write(_ path: String, bpm: Double, seconds: Double) {
    let sr = 44100.0, n = Int(seconds * sr)
    let set: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sr, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                              AVLinearPCMIsBigEndianKey: true, AVLinearPCMIsFloatKey: false]
    guard let f = try? AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: set, commonFormat: .pcmFormatFloat32, interleaved: false),
          let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(n)) else { return }
    b.frameLength = AVAudioFrameCount(n)
    let beat = 60 / bpm
    for i in 0..<n {
        let t = Double(i) / sr, p = fmod(t, beat)
        let kick: Double = exp(-p * 14) * sin(345.575 * p), tone: Double = sin(1382.3 * t)
        let v = Float(0.5 * kick + 0.05 * tone)
        b.floatChannelData![0][i] = v; b.floatChannelData![1][i] = v
    }
    try? f.write(from: b)
}
@MainActor func find<T: NSView>(_ v: NSView?, _ t: T.Type) -> T? {
    guard let v else { return nil }
    if let m = v as? T { return m }
    for s in v.subviews { if let m = find(s, t) { return m } }
    return nil
}
@MainActor func bigWindow() -> NSWindow? { NSApp.windows.filter { $0.isVisible && $0.contentView != nil && $0.frame.width > 700 }.first }
@MainActor func pic(_ name: String) { if let w = bigWindow() { _ = shell("screencapture -x -o -l\(w.windowNumber) \(out)/new-\(name).png 2>&1 || screencapture -x \(out)/new-\(name).png") } }
@MainActor func appTest(_ second: Bool) async {
    let lib = Library.shared, pl = Player.shared, eng = DecksEngine.shared
    let t9 = CACurrentMediaTime()
    for _ in 0..<80 where bigWindow() == nil { await wait(0.25) }
    win = bigWindow()
    check(win != nil, String(format: "la fenetre s'ouvre en %.1f s", CACurrentMediaTime() - t9))
    guard win != nil else {
        print("active", NSApp.isActive, "politique", NSApp.activationPolicy().rawValue)
        for w in NSApp.windows { print("fenetre", type(of: w), w.title, w.frame, "visible", w.isVisible) }
        exit(3)
    }
    await wait(3)
    pl.setVolume(0); eng.locked { eng.params.master = 0 }
    let dir = "/tmp/Musique/Été"
    if second {
        let fr = win.firstResponder
        print("premier repondeur", fr.map { String(describing: type(of: $0)) } ?? "aucun", "cle", win.isKeyWindow, "active", NSApp.isActive)
        check(!(fr is NSTextView), "le champ Rechercher ne prend pas le curseur au lancement")
        check(lib.tracks.count == 24 && lib.roots.count == 1, "relance : \(lib.tracks.count) morceaux, \(lib.roots.count) dossier retrouves")
        check(lib.tracks.allSatisfy { $0.duration > 10 }, "relance : durees gardees")
        let vp = lib.tracks.first { $0.path.contains("Voodoo") }?.path ?? "-"
        check(DeckAnalysisCache.shared.entry(vp) != nil, "relance : tempo et cle gardes")
        for k in 0..<3 { await still("repos vrai \(k)", 6) }
        func space() async {
            for t in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49) { NSApp.postEvent(e, atStart: false) }
            }
            await wait(2)
        }
        await space(); check(pl.isPlaying && pl.time > 0.5, String(format: "barre d'espace au lancement : lecture, %.1f s", pl.time))
        await still("un morceau joue", 6)
        func title() -> String { let n: NowPlaying? = pl.now; guard let n else { return "-" }; return n.title }
        func plays() -> Bool { let t: Double = pl.time; guard pl.isPlaying else { return false }; return t > 0.3 }
        var okNext: Int = 0
        var seen: [String] = [title()]
        for _ in 0..<14 {
            pl.seek(to: 0.5); await wait(0.4)
            let before: String = title()
            pl.next(); await wait(1.4)
            let after: String = title()
            if after != before, plays(), pl.time < 5 { okNext += 1 } else { print("suivant rate :", before, after, pl.isPlaying, pl.time) }
            seen.append(after)
        }
        let kinds: Int = Set<String>(seen).count
        print("suivant : bons", okNext, "morceaux differents", kinds)
        check(okNext == 14 && kinds == 15, "14 fois suivant")
        for _ in 0..<6 { pl.next(); await wait(0.05) }
        await wait(2)
        check(plays(), "6 suivants tres vite")
        pl.shuffle = false
        let all: [Track] = lib.sortedAudioTracks
        let lastTrack: Track = all[all.count - 1]
        pl.play(tracks: all, start: lastTrack); await wait(1.5)
        let last: String = title()
        pl.next(); await wait(1.5)
        print("dernier puis suivant :", last, title())
        check(plays() && title() != last, "dernier de la liste puis suivant")
        pl.play(tracks: all, start: lastTrack); await wait(1.5)
        pl.seek(to: 0.97); await wait(6)
        print("fin naturelle :", title(), pl.time)
        check(plays() && title() != last, "fin naturelle du dernier morceau")
        pl.play(tracks: all, start: all[3]); await wait(1.2)
        let same: String = title()
        for _ in 0..<12 { pl.togglePlay(); await wait(0.13); pl.togglePlay(); await wait(0.21) }
        await wait(1)
        check(plays() && title() == same, "12 pauses et reprises rapides : meme morceau")
        pl.seek(to: 0.97); await wait(0.35); pl.togglePlay(); await wait(2.5)
        check(!pl.isPlaying && title() == same, "pause demandee pres de la fin : reste en pause")
        pl.togglePlay(); await wait(3)
        check(plays() && title() != same, "reprise pres de la fin : le suivant part")
        await space(); check(!pl.isPlaying, "barre d'espace : pause")
        await still("pause", 6)
        print("fin", CACurrentMediaTime())
        NSApp.terminate(nil); return
    }
    lib.importURLs([URL(fileURLWithPath: dir)], playFirst: false)
    for _ in 0..<60 where lib.tracks.count < 24 || lib.importing > 0 { await wait(0.5) }
    check(lib.tracks.count == 24, "import : \(lib.tracks.count) morceaux, reste \(lib.importing)")
    check(lib.matching("VOODOO").count == 1, "recherche")
    await wait(2); pic("app-liste")
    guard let a = lib.tracks.first(where: { $0.path.contains("Voodoo") }), let b = lib.tracks.first(where: { $0.path.contains("Abyss") }) else { check(false, "morceaux"); exit(3) }
    pl.play(tracks: lib.sortedAudioTracks, start: a); await wait(2)
    let t0 = pl.time; await wait(2)
    check(pl.isPlaying && pl.time > t0 + 1, String(format: "lecture : %.1f s -> %.1f s", t0, pl.time))
    await measure("app, un morceau joue", 6)
    pl.seek(to: 0.5); await wait(1); pl.next(); await wait(1.5)
    check(pl.isPlaying, "morceau suivant"); pl.togglePlay(); await wait(0.5)
    check(!pl.isPlaying, "pause")
    await measure("app au repos", 6)
    // Decks
    AppMode.shared.decks = true; await wait(1.5)
    eng.load(0, path: a.path, title: a.name); eng.load(0, path: b.path, title: b.name); await wait(4)
    check(eng.locked { eng.decks[0].track?.path } == b.path, "deux clics rapides : le dernier morceau gagne")
    eng.load(1, path: "/tmp/Musique/absent.aiff", title: "absent"); await wait(0.7)
    check(eng.locked { eng.decks[1].error } == "FILE NOT FOUND", "fichier introuvable : " + eng.locked { eng.decks[1].error })
    eng.load(1, path: a.path, title: a.name); await wait(3)
    DecksUI.lastDeck = 0; DecksUI.spaceKey(); DecksUI.lastDeck = 1; DecksUI.spaceKey(); await wait(1)
    let p0 = eng.locked { eng.decks[1].positionSec }; await wait(1); let p1 = eng.locked { eng.decks[1].positionSec }
    check(p1 - p0 > 0.7, String(format: "platine B avance : %.2f s en 1 s", p1 - p0))
    await measure("app, Decks, deux platines", 6); pic("app-decks")
    // gestes au hasard, partout sauf l'ecran (le Finder et le selecteur de fichiers s'y ouvrent)
    face = find(win.contentView, DecksFaceView.self); check(face != nil, "face trouvee")
    if face != nil {
        var s: UInt64 = 20261222
        func r(_ k: Double) -> Double {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            let u: Double = Double(s >> 40) / 16777216.0
            return u * k
        }
        func ev(_ t: NSEvent.EventType, _ p: NSPoint, _ m: NSEvent.ModifierFlags) {
            guard let e = NSEvent.mouseEvent(with: t, location: face.convert(p, to: nil), modifierFlags: m, timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: r(1) < 0.15 ? 2 : 1, pressure: 1) else { return }
            switch t { case .leftMouseDown: face.mouseDown(with: e); case .leftMouseDragged: face.mouseDragged(with: e); default: face.mouseUp(with: e) }
        }
        let t = CACurrentMediaTime()
        for k in 0..<1500 {
            let mixer = r(1) < 0.4
            var x: Double = 604, y: Double = 0
            if mixer { x += r(620); y = r(945) } else { x = r(1) < 0.5 ? 16.0 : 1232.0; x += r(580); y = 460; y += r(480) }
            let q: NSPoint = pt(x, y)
            var py: CGFloat = q.y
            if face.isFlipped { py = face.bounds.height - q.y }
            let p = NSPoint(x: q.x, y: py)
            var m: NSEvent.ModifierFlags = []
            if r(1) < 0.1 { m = .shift }
            ev(.leftMouseDown, p, m)
            let moves = Int(r(5))
            for _ in 0..<moves {
                let dx: Double = r(80) - 40, dy: Double = r(160) - 80
                ev(.leftMouseDragged, NSPoint(x: Double(p.x) + dx, y: Double(p.y) + dy), m)
            }
            ev(.leftMouseUp, p, m)
            if k % 100 == 0 { eng.load(Int(r(2)), path: r(1) < 0.5 ? a.path : b.path, title: "x") }
            if k % 250 == 0 { AppMode.shared.decks = false; await wait(0.05); AppMode.shared.decks = true; await wait(0.3); face = find(win.contentView, DecksFaceView.self); if face == nil { check(false, "face perdue"); break } }
            if k % 60 == 0 { let w: Double = 1000 + r(700), h: Double = 640 + r(360); win.setContentSize(NSSize(width: w, height: h)) }
            await wait(0.004)
        }
        print(String(format: "1500 gestes au hasard en %.1f s", CACurrentMediaTime() - t))
        await wait(1); pic("app-gestes")
        let bad = eng.locked { eng.masterMeters[0].isFinite && eng.masterMeters[1].isFinite }
        check(bad, "son toujours propre")
    }
    AppMode.shared.decks = false; await wait(0.5); AppMode.shared.openEditor(); await wait(1.5); pic("app-editor"); AppMode.shared.editor = false
    await wait(1); await measure("app au repos, Decks ferme", 6)
    NSApp.terminate(nil)
}
/// Colonne de gauche : de vrais clics sur Editor et Decks, et retour.
@MainActor func sideTest() async {
    let lib = Library.shared, mode = AppMode.shared
    for _ in 0..<80 where bigWindow() == nil { await wait(0.25) }
    win = bigWindow(); Player.shared.setVolume(0)
    lib.importURLs([URL(fileURLWithPath: "/tmp/Musique/Été")], playFirst: false)
    for _ in 0..<60 where lib.tracks.count < 24 || lib.importing > 0 { await wait(0.5) }
    await wait(2)
    func side() -> NSTableView? {
        func all(_ v: NSView?) -> [NSTableView] { guard let v else { return [] }; var o: [NSTableView] = []; if let t = v as? NSTableView { o.append(t) }; for s in v.subviews { o += all(s) }; return o }
        return all(win.contentView).first { let r = $0.convert($0.bounds, to: nil); return r.minX < 60 && r.width < 320 }
    }
    func click(_ row: Int) async {
        guard let t = side() else { check(false, "colonne trouvee"); return }
        let r = t.convert(t.rect(ofRow: row), to: nil), p = NSPoint(x: r.minX + 70, y: r.midY)
        for k in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: k, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
        }
        await wait(1.5)
    }
    func here() -> Int { side()?.selectedRow ?? -1 }
    print("lignes", side()?.numberOfRows ?? -1, "choisie", here())
    check(here() == 1, "au depart : Musique locale"); pic("col-depart")
    await click(4); print("editor", mode.editor, "decks", mode.decks, "ligne", here())
    check(mode.editor && !mode.decks && here() == 4, "clic Editor : ouvert et allume"); pic("col-editor")
    await click(2); print("editor", mode.editor, "ligne", here())
    check(!mode.editor && here() == 2, "clic Radios : l'Editor se ferme")
    await click(5); print("editor", mode.editor, "decks", mode.decks)
    check(mode.decks && !mode.editor, "clic Decks : ouvert"); pic("col-decks")
    mode.decks = false; await wait(1.5); print("retour ligne", here())
    check(here() == 2, "retour de Decks : la meme liste (Radios)")
    await click(5); check(mode.decks, "clic Decks une deuxieme fois"); mode.decks = false; await wait(1.5)
    await click(4); mode.editor = false; await wait(1); print("fermer editor, ligne", here())
    check(here() == 1, "Editor ferme : Musique locale")
    await click(4); await click(5); check(mode.decks && !mode.editor, "de l'Editor a Decks")
    Nav.shared.goHome(); await wait(1.5); check(!mode.decks && here() == 1, "clic sur Tuner : Musique locale")
    for _ in 0..<15 { await click(4); await click(1) }
    check(!mode.editor && here() == 1, "15 allers-retours Editor"); pic("col-fin")
    let q = Timer(timeInterval: 0.1, repeats: false) { _ in MainActor.assumeIsolated { NSApp.terminate(nil) } }
    RunLoop.main.add(q, forMode: .common)
}
if args.contains("app") || args.contains("app2") || args.contains("colonne") {
    if !args.contains("app2") {
        try? FileManager.default.createDirectory(atPath: "/tmp/Musique/Été", withIntermediateDirectories: true)
        let real = (try? JSONSerialization.jsonObject(with: Data(contentsOf: Bundle.main.url(forResource: "mm-releases", withExtension: "json")!))) as? [String: Any]
        let rows: [[String: Any]] = (real?["tracks"] as? [[String: Any]]) ?? []
        var names: [String] = []
        for row in rows { if let t = row["title"] as? String, t != "Voodoo", t != "Abyss", !names.contains(t) { names.append(t) } }
        for (i, raw) in names.prefix(22).enumerated() {
            let n = raw.replacingOccurrences(of: "/", with: "-")
            write("/tmp/Musique/Été/Maudite Machine - \(n).aiff", bpm: 118 + Double(i), seconds: 40) }
        write("/tmp/Musique/Été/Maudite Machine - Voodoo.aiff", bpm: 124, seconds: 90); write("/tmp/Musique/Été/Maudite Machine - Abyss.aiff", bpm: 121.5, seconds: 90)
        var k = 0
        while ((try? FileManager.default.contentsOfDirectory(atPath: "/tmp/Musique/Été").count) ?? 24) < 24 { k += 1; write("/tmp/Musique/Été/Maudite Machine - Essai \(k).aiff", bpm: 120, seconds: 30) }
    }
    let second = args.contains("app2")
    let idle = args.contains("colonne")
    Task { @MainActor in if idle { await sideTest() } else { await appTest(second) } }
    TunerApp.main()
}
#endif

let app = NSApplication.shared
app.setActivationPolicy(.regular)
FA.register()
Task { @MainActor in
    await wait(0.5)
    if args.contains("audio") { await audio() } else { await scenes() }
    print(tag, "fini"); exit(0)
}
app.run()
