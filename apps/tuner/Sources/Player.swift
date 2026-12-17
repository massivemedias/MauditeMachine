import Foundation
import AppKit
import SwiftUI

struct NowPlaying: Equatable {
    var title: String
    var subtitle: String
    var url: URL
    var isLive: Bool
    var trackID: UUID?
    var radioID: UUID?
    var kind: MediaKind
}

@MainActor
final class Player: ObservableObject {
    static let shared = Player()

    @Published var now: NowPlaying?
    @Published var isPlaying = false
    @Published var time: Double = 0
    @Published var duration: Double = 0
    @Published var volume: Double = 0.8
    @Published var shuffle = false
    @Published var repeatAll = false
    @Published var peaks: [Float]?
    @Published var liveInfo: String = ""
    @Published var hasVideo = false

    /// Surface vidéo partagée (VLC dessine dedans).
    let videoView: NSView = {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.black.cgColor
        return v
    }()

    private let vlc = VLCMediaPlayer()
    private var queue: [Track] = []
    private var index = 0
    private var timer: Timer?
    private var endedHandled = false

    var progress: Double { duration > 0 ? min(1, time / duration) : 0 }

    init() {
        vlc.drawable = videoView
        setVolume(volume)
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    // MARK: Lecture

    func play(tracks: [Track], start: Track) {
        queue = tracks
        index = tracks.firstIndex(of: start) ?? 0
        if shuffle { reshuffleKeepingCurrent() }
        load(queue[index])
    }

    func play(radio: Radio) {
        guard let url = URL(string: radio.url) else { return }
        queue = []
        peaks = nil
        liveInfo = ""
        now = NowPlaying(title: radio.name, subtitle: radio.note.isEmpty ? "Radio" : radio.note, url: url,
                         isLive: true, trackID: nil, radioID: radio.id, kind: .audio)
        start(url)
    }

    private func load(_ t: Track) {
        peaks = t.peaks
        liveInfo = ""
        duration = t.duration
        now = NowPlaying(title: t.title, subtitle: [t.artist, t.format].filter { !$0.isEmpty }.joined(separator: " · "),
                         url: t.url, isLive: false, trackID: t.id, radioID: nil, kind: t.kind)
        start(t.url)
    }

    private func start(_ url: URL) {
        endedHandled = false
        time = 0
        vlc.media = VLCMedia(url: url)
        vlc.play()
        isPlaying = true
    }

    func togglePlay() {
        guard now != nil else {
            let lib = Library.shared
            if let first = lib.audioTracks.first { play(tracks: lib.audioTracks, start: first) }
            return
        }
        if vlc.isPlaying { vlc.pause(); isPlaying = false }
        else {
            if vlc.state == .ended || vlc.state == .stopped || vlc.state == .error, let n = now { start(n.url) }
            else { vlc.play() }
            isPlaying = true
        }
    }

    func next() {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count { index += 1 }
        else if repeatAll { index = 0 }
        else { vlc.stop(); isPlaying = false; return }
        load(queue[index])
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if time > 3 { seek(to: 0); return }
        index = max(0, index - 1)
        load(queue[index])
    }

    func seek(to fraction: Double) {
        guard let n = now, !n.isLive else { return }
        vlc.position = Float(fraction)
        time = fraction * duration
    }

    func setVolume(_ v: Double) {
        volume = v
        let a: VLCAudio? = vlc.audio
        a?.volume = Int32((v * 100).rounded())
    }

    func toggleShuffle() {
        shuffle.toggle()
        if shuffle { reshuffleKeepingCurrent() }
    }

    private func reshuffleKeepingCurrent() {
        guard !queue.isEmpty else { return }
        let cur = queue[index]
        var rest = queue; rest.remove(at: index); rest.shuffle()
        queue = [cur] + rest; index = 0
    }

    func refreshPeaks(for t: Track) {
        if now?.trackID == t.id {
            peaks = t.peaks
            if duration == 0 { duration = t.duration }
            now?.title = t.title
            now?.subtitle = [t.artist, t.format].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        if let i = queue.firstIndex(where: { $0.id == t.id }) { queue[i] = t }
    }

    // MARK: Boucle

    private func tick() {
        guard now != nil else { return }
        let vt: VLCTime? = vlc.time
        let ms = Double(vt?.intValue ?? 0)
        if ms > 0 { time = ms / 1000 }
        let cur: VLCMedia? = vlc.media
        let len: VLCTime? = cur?.length
        if let l = len, l.intValue > 0 { duration = Double(l.intValue) / 1000 }
        hasVideo = vlc.hasVideoOut
        let playing = vlc.isPlaying
        if playing != isPlaying && vlc.state != .opening && vlc.state != .buffering { isPlaying = playing }
        if now?.isLive == true, let media = cur {
            let raw: String? = media.metadata(forKey: VLCMetaInformationNowPlaying)
            let info = raw ?? ""
            if info != liveInfo { liveInfo = info }
        }
        if vlc.state == .ended && !endedHandled {
            endedHandled = true
            if now?.isLive == true { isPlaying = false } else { next() }
        }
    }
}
