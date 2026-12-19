import Foundation
import AVFoundation

/// Isolation par IA : Demucs v4 (hybrid transformer, Meta, MIT) exécuté par tuner-demucs, embarqué dans l'app
/// (Contents/MacOS/tuner-demucs, compilé depuis demucs.cpp par la CI). Modèle htdemucs 4 sources (81 Mo),
/// téléchargé une fois dans ~/Library/Application Support/Tuner/models.
/// Sorties : rythmique (drums), basse (bass), voix (vocals), mélodie (other). Bien plus propre que le DSP :
/// la voix ne garde plus les synthés au centre, la basse ne garde plus le kick, la rythmique ne garde plus les attaques.
enum AISeparator {
    static let modelName = "ggml-model-htdemucs-4s-f16.bin"
    static let modelURL = URL(string: "https://github.com/massivemedias/MauditeMachine/releases/download/tuner-models/\(modelName)")!
    static let modelBytes: Int64 = 80_000_000

    enum Stage { case download(Double), separate(Double) }

    enum Failure: LocalizedError {
        case noBinary, download(String), process(String)
        var errorDescription: String? {
            switch self {
            case .noBinary: "Moteur IA absent de l'app."
            case .download(let s): "Téléchargement du modèle IA impossible (\(s))."
            case .process(let s): "Isolation IA impossible (\(s))."
            }
        }
    }

    static var modelsDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tuner/models", isDirectory: true)
    }
    static var localModel: URL { modelsDir.appendingPathComponent(modelName) }
    static var binary: URL? {
        guard let u = Bundle.main.url(forAuxiliaryExecutable: "tuner-demucs"),
              FileManager.default.isExecutableFile(atPath: u.path) else { return nil }
        return u
    }
    static var available: Bool { binary != nil }
    static var modelReady: Bool {
        let s = (try? FileManager.default.attributesOfItem(atPath: localModel.path)[.size] as? Int64) ?? 0
        return s > 40_000_000
    }

    /// Processus en cours (pour l'arrêter si on ouvre un autre morceau).
    private static let running = Running()

    static func cancel() { running.cancel() }
    /// Processus tuner-demucs en cours (compteur CPU, pause de l'analyse en fond).
    nonisolated static var runningPID: Int32? { running.pid }

    // MARK: Modèle

    static func ensureModel(progress: @escaping @Sendable (Double) -> Void) async throws {
        if modelReady { return }
        try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        let tmp: URL = try await withCheckedThrowingContinuation { cont in
            let task = URLSession.shared.downloadTask(with: modelURL) { url, resp, err in
                if let err { cont.resume(throwing: Failure.download(err.localizedDescription)); return }
                guard let url, (resp as? HTTPURLResponse)?.statusCode == 200 else {
                    cont.resume(throwing: Failure.download("HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")); return
                }
                // le fichier temporaire disparaît au retour du bloc : on le déplace tout de suite
                let keep = modelsDir.appendingPathComponent(modelName + ".part")
                try? FileManager.default.removeItem(at: keep)
                do { try FileManager.default.moveItem(at: url, to: keep); cont.resume(returning: keep) }
                catch { cont.resume(throwing: Failure.download(error.localizedDescription)) }
            }
            Watch.shared.keep(task.progress.observe(\.fractionCompleted) { p, _ in progress(p.fractionCompleted) })
            task.resume()
        }
        Watch.shared.clear()
        try? FileManager.default.removeItem(at: localModel)
        try FileManager.default.moveItem(at: tmp, to: localModel)
        guard modelReady else {
            try? FileManager.default.removeItem(at: localModel)
            throw Failure.download("fichier incomplet")
        }
    }

    // MARK: Isolation

    static func run(l: [Float], r: [Float], sampleRate sr: Double, stage: @escaping @Sendable (Stage) -> Void) async throws -> Stems {
        guard let bin = binary else { throw Failure.noBinary }
        try await ensureModel { stage(.download($0)) }
        stage(.separate(0))

        // Demucs travaille à 44,1 kHz
        let rate = 44_100.0
        let (il, ir) = sr == rate ? (l, r) : try Resample.run(l: l, r: r, from: sr, to: rate)
        let n = il.count

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("tuner-demucs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let input = work.appendingPathComponent("in.f32")
        var inter = [Float](repeating: 0, count: n * 2)
        for i in 0..<n { inter[2 * i] = il[i]; inter[2 * i + 1] = ir[i] }
        try inter.withUnsafeBytes { try Data($0).write(to: input) }
        inter = []

        let p = Process()
        p.executableURL = bin
        let threads = threadCount(seconds: Double(n) / rate)
        p.arguments = [localModel.path, input.path, work.path, String(threads)]
        var env = ProcessInfo.processInfo.environment
        // plusieurs segments en parallèle : un seul fil BLAS chacun. Un seul segment (boucle courte) : Accelerate
        // peut répartir ses calculs (banc CI : 33 s au lieu de 39 s pour 8 s de son)
        if threads > 1 { env["VECLIB_MAXIMUM_THREADS"] = "1" }
        env["OMP_NUM_THREADS"] = "1"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let buffer = LineBuffer()
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            for line in buffer.feed(d) {
                if line.hasPrefix("P "), let v = Double(line.dropFirst(2)) { stage(.separate(v)) }
            }
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            p.terminationHandler = { proc in
                out.fileHandleForReading.readabilityHandler = nil
                if proc.terminationStatus == 0 { cont.resume() }
                else {
                    let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                        .split(separator: "\n").last.map(String.init) ?? "code \(proc.terminationStatus)"
                    cont.resume(throwing: Failure.process(proc.terminationReason == .uncaughtSignal ? "arrêtée" : msg))
                }
            }
            do {
                running.set(p)
                try p.run()
            } catch { cont.resume(throwing: Failure.process(error.localizedDescription)) }
        }
        running.clear(p)

        // ordre de Tuner : rythmique, basse, voix, mélodie
        var resL = [[Float]](), resR = [[Float]](), energy = [Float]()
        for name in ["drums", "bass", "vocals", "other"] {
            let d = try Data(contentsOf: work.appendingPathComponent(name + ".f32"))
            guard d.count == n * 2 * MemoryLayout<Float>.size else { throw Failure.process("sortie incomplète") }
            var a = [Float](repeating: 0, count: n), b = a
            d.withUnsafeBytes { raw in
                let f = raw.bindMemory(to: Float.self)
                for i in 0..<n { a[i] = f[2 * i]; b[i] = f[2 * i + 1] }
            }
            if sr != rate { (a, b) = try Resample.run(l: a, r: b, from: rate, to: sr, count: l.count) }
            var e: Float = 0
            for i in 0..<a.count { e += a[i] * a[i] + b[i] * b[i] }
            resL.append(a); resR.append(b); energy.append(e)
        }
        let tot = max(1e-12, energy.reduce(0, +))
        stage(.separate(1))
        return Stems(l: resL, r: resR, share: energy.map { $0 / tot })
    }

    /// Segments calculés en parallèle : un par cœur performance, au plus un par tranche de 6 s.
    private static func threadCount(seconds: Double) -> Int {
        var perf: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &perf, &size, nil, 0) != 0 || perf <= 0 {
            perf = Int32(max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
        }
        return max(1, min(Int(perf), Int(seconds / 6)))
    }
}

/// Changement de fréquence d'échantillonnage (AVAudioConverter, qualité max).
enum Resample {
    static func run(l: [Float], r: [Float], from: Double, to: Double, count: Int? = nil) throws -> ([Float], [Float]) {
        guard let fi = AVAudioFormat(standardFormatWithSampleRate: from, channels: 2),
              let fo = AVAudioFormat(standardFormatWithSampleRate: to, channels: 2),
              let conv = AVAudioConverter(from: fi, to: fo),
              let ib = AVAudioPCMBuffer(pcmFormat: fi, frameCapacity: AVAudioFrameCount(l.count)) else { throw EditorError.read }
        conv.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        conv.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        ib.frameLength = AVAudioFrameCount(l.count)
        l.withUnsafeBufferPointer { ib.floatChannelData![0].update(from: $0.baseAddress!, count: l.count) }
        r.withUnsafeBufferPointer { ib.floatChannelData![1].update(from: $0.baseAddress!, count: r.count) }
        let want = count ?? Int((Double(l.count) * to / from).rounded())
        let chunk: AVAudioFrameCount = 1 << 16
        guard let ob = AVAudioPCMBuffer(pcmFormat: fo, frameCapacity: chunk) else { throw EditorError.read }
        let fed = LineBuffer()
        var a = [Float](), b = [Float]()
        a.reserveCapacity(want + 4096); b.reserveCapacity(want + 4096)
        while true {
            var error: NSError?
            ob.frameLength = 0
            let status = conv.convert(to: ob, error: &error) { _, st in
                if fed.flag { st.pointee = .endOfStream; return nil }
                fed.flag = true; st.pointee = .haveData; return ib
            }
            if status == .error { throw error ?? EditorError.read }
            let got = Int(ob.frameLength)
            if got > 0 {
                a.append(contentsOf: UnsafeBufferPointer(start: ob.floatChannelData![0], count: got))
                b.append(contentsOf: UnsafeBufferPointer(start: ob.floatChannelData![1], count: got))
            }
            if status == .endOfStream || (got == 0 && fed.flag) { break }
        }
        if a.count > want { a.removeLast(a.count - want); b.removeLast(b.count - want) }
        if a.count < want { a += [Float](repeating: 0, count: want - a.count); b += [Float](repeating: 0, count: want - b.count) }
        return (a, b)
    }
}

/// Garde l'observateur d'avancement du téléchargement en vie.
private final class Watch: @unchecked Sendable {
    static let shared = Watch()
    private var obs: NSKeyValueObservation?
    func keep(_ o: NSKeyValueObservation) { obs = o }
    func clear() { obs = nil }
}

/// Lignes de la sortie du moteur (lues par morceaux), et drapeau partagé avec les blocs.
private final class LineBuffer: @unchecked Sendable {
    private var data = Data()
    var flag = false
    func feed(_ d: Data) -> [String] {
        data.append(d)
        var lines = [String]()
        while let nl = data.firstIndex(of: 0x0A) {
            lines.append(String(decoding: data[data.startIndex..<nl], as: UTF8.self))
            data.removeSubrange(data.startIndex...nl)
        }
        return lines
    }
}

/// Processus du moteur en cours.
private final class Running: @unchecked Sendable {
    private let lock = NSLock()
    private var p: Process?
    func set(_ x: Process) { lock.lock(); p = x; lock.unlock() }
    func clear(_ x: Process) { lock.lock(); if p === x { p = nil }; lock.unlock() }
    var pid: Int32? {
        lock.lock(); defer { lock.unlock() }
        guard let p, p.isRunning else { return nil }
        return p.processIdentifier
    }
    func cancel() {
        lock.lock(); let x = p; p = nil; lock.unlock()
        if let x, x.isRunning { x.terminate() }
    }
}
