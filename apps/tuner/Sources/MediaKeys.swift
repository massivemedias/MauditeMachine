import Foundation
import MediaPlayer

/// Les touches du clavier du Mac (lecture / pause, suivant, précédent) et le centre de contrôle pilotent Tuner.
/// macOS les envoie à l'app qui publie un morceau « en cours » : on publie donc le morceau de Tuner.
@MainActor
enum MediaKeys {
    private static var timer: Timer?
    private static var lastKey = "", lastTime = 0.0, lastAt = Date.distantPast, lastPlaying = false

    static func setup() {
        let c = MPRemoteCommandCenter.shared()
        c.togglePlayPauseCommand.addTarget { _ in run { toggle() }; return .success }
        c.playCommand.addTarget { _ in run { if !playing { toggle() } }; return .success }
        c.pauseCommand.addTarget { _ in run { if playing { toggle() } }; return .success }
        c.nextTrackCommand.addTarget { _ in run { if !AppMode.shared.decks { Player.shared.next() } }; return .success }
        c.previousTrackCommand.addTarget { _ in run { if !AppMode.shared.decks { Player.shared.previous() } }; return .success }
        c.changePlaybackPositionCommand.addTarget { e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let pos = e.positionTime
            run {
                let p = Player.shared
                if p.duration > 0 { p.seek(to: max(0, min(1, pos / p.duration))) }
            }
            return .success
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in run { update() } }
        timer?.tolerance = 0.3
        update()
    }

    nonisolated private static func run(_ f: @escaping @MainActor @Sendable () -> Void) {
        Task { @MainActor in f() }
    }

    private static var playing: Bool { AppMode.shared.decks ? DecksEngine.shared.anyPlaying : Player.shared.playingNow }

    private static func toggle() {
        SpaceKey.toggle()
    }

    private static func update() {
        let p = Player.shared, playing = Self.playing
        // Decks : le morceau de la platine qui joue, sans temps (il peut être calé, bouclé, poussé). Avant, le temps figé
        // du lecteur faisait republier la même chose toutes les 2 secondes.
        let deck = AppMode.shared.decks ? DecksEngine.shared.playingTitle : nil
        let time = AppMode.shared.decks ? 0 : p.time, duration = AppMode.shared.decks ? 0 : p.duration
        var info: [String: Any] = [:]
        if let deck {
            let cut = deck.range(of: " - ")
            info[MPMediaItemPropertyTitle] = cut.map { String(deck[$0.upperBound...]) } ?? deck
            info[MPMediaItemPropertyArtist] = cut.map { String(deck[..<$0.lowerBound]) } ?? "Decks"
        } else if AppMode.shared.decks {
            info[MPMediaItemPropertyTitle] = "Decks"
        } else if let n = p.now {
            info[MPMediaItemPropertyTitle] = n.title
            info[MPMediaItemPropertyArtist] = n.subtitle
        } else if let w = p.web {
            info[MPMediaItemPropertyTitle] = w.title
            info[MPMediaItemPropertyArtist] = w.artist
        } else {
            info[MPMediaItemPropertyTitle] = "Tuner"
        }
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = time
        }
        info[MPNowPlayingInfoPropertyPlaybackRate] = playing ? 1.0 : 0.0
        // macOS fait avancer le temps tout seul : on ne republie que si quelque chose change vraiment
        // (morceau, lecture/pause, saut dans le morceau), pas chaque seconde
        let key = "\(info[MPMediaItemPropertyTitle] ?? "")|\(info[MPMediaItemPropertyArtist] ?? "")|\(Int(duration))|\(playing)"
        let now = Date()
        let expected = lastTime + (lastPlaying ? now.timeIntervalSince(lastAt) : 0)
        if key == lastKey, AppMode.shared.decks || abs(expected - time) < 1.5 { return }
        lastKey = key; lastTime = time; lastAt = now; lastPlaying = playing
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = playing ? .playing : .paused
    }
}
