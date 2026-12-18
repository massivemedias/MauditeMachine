import Foundation
import AVFoundation
import ScreenCaptureKit
import CoreMedia

/// Enregistre le son qui sort du Mac (Spotify, YouTube, SoundCloud, onglets de Tuner...) avec ScreenCaptureKit.
/// Demande une fois l'autorisation « Enregistrement de l'écran et de l'audio système ».
final class SystemRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let sampleRate = 48_000.0
    static let maxSeconds = 20.0 * 60

    private var stream: SCStream?
    private let lock = NSLock()
    private var l: [Float] = []
    private var r: [Float] = []
    private var level: Float = 0
    private let queue = DispatchQueue(label: "tuner.recorder.audio")

    func start() async throws {
        lock.lock(); l = []; r = []; level = 0; lock.unlock()
        l.reserveCapacity(Int(Self.sampleRate * 60 * 5))
        r.reserveCapacity(Int(Self.sampleRate * 60 * 5))
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw RecorderError.noDisplay }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.sampleRate = Int(Self.sampleRate)
        cfg.channelCount = 2
        cfg.excludesCurrentProcessAudio = false
        // l'image ne sert pas : la plus petite possible
        cfg.width = 2
        cfg.height = 2
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        cfg.queueDepth = 3
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
    }

    /// Arrête et rend le son enregistré.
    func stop() async -> Clip {
        if let s = stream { try? await s.stopCapture() }
        stream = nil
        lock.lock(); defer { lock.unlock() }
        let c = Clip(l: l, r: r, sampleRate: Self.sampleRate)
        l = []; r = []
        return c
    }

    var isRecording: Bool { stream != nil }

    /// Durée enregistrée (s) et niveau de crête récent (0...1).
    func status() -> (seconds: Double, level: Float) {
        lock.lock(); defer { lock.unlock() }
        let v = level; level *= 0.6
        return (Double(l.count) / Self.sampleRate, v)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sb.isValid,
              let asbd = sb.formatDescription?.audioStreamBasicDescription else { return }
        let frames = sb.numSamples
        guard frames > 0 else { return }
        let nonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        guard isFloat else { return }
        try? sb.withAudioBufferList { abl, _ in
            var a = [Float](repeating: 0, count: frames), b = [Float](repeating: 0, count: frames)
            if nonInterleaved {
                guard abl.count > 0, let p0 = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return }
                let p1 = abl.count > 1 ? (abl[1].mData?.assumingMemoryBound(to: Float.self) ?? p0) : p0
                for i in 0..<frames { a[i] = p0[i]; b[i] = p1[i] }
            } else {
                guard abl.count > 0, let p = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return }
                let ch = max(1, Int(asbd.mChannelsPerFrame))
                for i in 0..<frames { a[i] = p[i * ch]; b[i] = p[i * ch + (ch > 1 ? 1 : 0)] }
            }
            var peak: Float = 0
            for i in 0..<frames { peak = max(peak, abs(a[i]), abs(b[i])) }
            lock.lock()
            if Double(l.count) < Self.maxSeconds * Self.sampleRate {
                l.append(contentsOf: a); r.append(contentsOf: b)
            }
            level = max(level, peak)
            lock.unlock()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        self.stream = nil
    }
}

enum RecorderError: LocalizedError {
    case noDisplay
    var errorDescription: String? { "Aucun écran trouvé pour la capture du son." }
}
