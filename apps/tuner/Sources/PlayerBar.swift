import SwiftUI

struct PlayerBar: View {
    @EnvironmentObject var player: Player
    @ObservedObject private var clock = PlayClock.shared
    @State private var showInfo = false

    var body: some View {
        // knob à droite sur toute la hauteur : la barre ne fait plus que la waveform + une rangée de touches
        HStack(alignment: .center, spacing: 16) {
        VStack(spacing: 8) {
            Group {
                if let w = player.web, let p = player.webPeaks, clock.duration > 0 {
                    WaveformView(peaks: p, progress: player.progress) { player.seek(to: $0) }
                        .opacity(w.playing ? 1 : 0.7)
                } else if let w = player.web {
                    LiveBars(active: w.playing, progress: clock.duration > 0 ? player.progress : nil) { player.seek(to: $0) }
                } else if let n = player.now, n.isLive {
                    LiveBars(active: player.isPlaying)
                } else if let p = player.peaks, !p.isEmpty {
                    WaveformView(peaks: p, progress: player.progress) { player.seek(to: $0) }
                } else {
                    SimpleProgress(progress: player.progress) { player.seek(to: $0) }
                }
            }
            .frame(height: 38)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.75)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.06), lineWidth: 1))

            HStack(alignment: .center, spacing: 12) {
                if let w = player.web { Artwork(url: w.art) }
                // écran : titre / temps, façon écran MM-RYTM
                VStack(alignment: .leading, spacing: 3) {
                    Text(titleLine).font(.system(size: 12, weight: .bold)).lineLimit(1)
                    Text(subtitle).font(.system(size: 10)).foregroundStyle(Theme.muted).lineLimit(1)
                    HStack(spacing: 8) {
                        if player.web != nil {
                            Text(formatTime(clock.time)).monospacedDigit()
                            if clock.duration > 0 {
                                Text("/").foregroundStyle(Theme.muted)
                                Text(formatTime(clock.duration)).monospacedDigit().foregroundStyle(Theme.muted)
                            }
                        } else if player.now?.isLive == true {
                            Text("EN DIRECT").font(.system(size: 11, weight: .bold)).tracking(1.5).foregroundStyle(Theme.red)
                        } else {
                            Text(formatTime(player.time)).monospacedDigit()
                            Text("/").foregroundStyle(Theme.muted)
                            Text(formatTime(player.duration)).monospacedDigit().foregroundStyle(Theme.muted)
                        }
                    }
                    .font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .frame(width: 280, height: 50, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.85)))

                Spacer(minLength: 8)
                HStack(alignment: .center, spacing: 8) {
                    LabeledKey(legend: "Aléatoire", led: player.shuffle, width: 44, height: 32, action: { player.toggleShuffle() }) {
                        Text("SHUF")
                    }
                    LabeledKey(legend: "Précédent", width: 44, height: 32, action: { player.previous() }) {
                        Image(systemName: "backward.end").font(.system(size: 12, weight: .semibold))
                    }
                    PlayKey(playing: player.playingNow, action: { player.togglePlay() }, size: 44)
                        .padding(.vertical, -6)
                    LabeledKey(legend: "Suivant", width: 44, height: 32, action: { player.next() }) {
                        Image(systemName: "forward.end").font(.system(size: 12, weight: .semibold))
                    }
                    LabeledKey(legend: "Lecture automatique", led: player.autoPlay, width: 44, height: 32, action: { player.autoPlay.toggle() }) {
                        Text("AUTO")
                    }
                    LabeledKey(legend: "Répéter", led: player.repeatAll, width: 44, height: 32, action: { player.repeatAll.toggle() }) {
                        Text("RPT")
                    }
                }
                Spacer(minLength: 8)

                LabeledKey(legend: "Info", led: showInfo, width: 36, height: 32, action: { showInfo.toggle() }) {
                    Image(systemName: "info").font(.system(size: 12, weight: .bold))
                }
                .disabled(player.now == nil || player.web != nil)
                .popover(isPresented: $showInfo, arrowEdge: .top) {
                    if let n = player.now { TrackInfoView(now: n).environmentObject(player) }
                }
                .keyboardShortcut("i", modifiers: [.command])

            }
        }
            Knob(value: Binding(get: { player.volume }, set: { player.setVolume($0) }), size: 87, legend: "Main Volume")
        }
        .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 8)
        .background(BrushedPanel())
    }

    private var titleLine: String {
        if let w = player.web { return w.artist.isEmpty ? w.title : "\(w.artist) - \(w.title)" }
        return player.now?.title ?? "RIEN EN LECTURE"
    }

    private var subtitle: String {
        if let w = player.web { return w.service.title }
        guard let n = player.now else { return "Glisse un fichier pour commencer" }
        if n.isLive, !player.liveInfo.isEmpty { return player.liveInfo }
        return n.subtitle
    }
}

/// Pochette du morceau web ou Spotify, à gauche de l'écran.
struct Artwork: View {
    let url: String
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.85))
            if let u = URL(string: url), u.scheme == "https" {
                AsyncImage(url: u) { img in img.resizable().scaledToFill() } placeholder: { Color.clear }
            } else {
                Image(systemName: "music.note").font(.system(size: 20)).foregroundStyle(Theme.muted)
            }
        }
        .frame(width: 50, height: 50)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct SimpleProgress: View {
    let progress: Double
    var onSeek: (Double) -> Void
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.barIdle).frame(height: 4)
                Capsule().fill(Theme.accent).frame(width: geo.size.width * progress, height: 4)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in onSeek(max(0, min(1, v.location.x / geo.size.width))) }
                .onEnded { v in onSeek(max(0, min(1, v.location.x / geo.size.width))) })
        }
    }
}

/// Barres animées pour les radios et le web (le son de ces sources n'est pas lisible par l'app).
struct LiveBars: View {
    let active: Bool
    var progress: Double? = nil
    var onSeek: ((Double) -> Void)? = nil
    var body: some View {
        GeometryReader { geo in
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let n = 320
                var peaks = [Float](repeating: 0.12, count: n)
                if active {
                    for i in 0..<n {
                        let x = Double(i)
                        let a: Double = sin(x * 0.19 + t * 2.1)
                        let b: Double = cos(x * 0.053 - t * 1.3)
                        let c: Double = sin(x * 1.7 + t * 5)
                        let v: Double = 0.2 + 0.65 * abs(a * b) + 0.1 * abs(c)
                        peaks[i] = Float(v)
                    }
                }
                drawBars(ctx, size: size, peaks: peaks, progress: progress ?? (active ? 1 : 0),
                         played: Theme.red.opacity(progress == nil ? 0.6 : 1))
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onEnded { v in
            if let onSeek, progress != nil { onSeek(max(0, min(1, v.location.x / max(1, geo.size.width)))) }
        })
        }
    }
}
