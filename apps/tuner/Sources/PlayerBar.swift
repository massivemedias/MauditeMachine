import SwiftUI

struct PlayerBar: View {
    @EnvironmentObject var player: Player

    var body: some View {
        VStack(spacing: 10) {
            Group {
                if let n = player.now, n.isLive {
                    LiveBars(active: player.isPlaying)
                } else if let p = player.peaks, !p.isEmpty {
                    WaveformView(peaks: p, progress: player.progress) { player.seek(to: $0) }
                } else {
                    SimpleProgress(progress: player.progress) { player.seek(to: $0) }
                }
            }
            .frame(height: 56)

            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(Theme.selected)
                    Text("MM").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.accent)
                }
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.now?.title ?? "Rien en lecture").fontWeight(.semibold).lineLimit(1)
                    Text(subtitle).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
                .frame(width: 260, alignment: .leading)

                Text(player.now?.isLive == true ? "EN DIRECT" : formatTime(player.time))
                    .monospacedDigit().foregroundStyle(player.now?.isLive == true ? Theme.accent : Theme.muted)
                    .font(.system(size: 12, weight: player.now?.isLive == true ? .semibold : .regular))
                    .frame(width: 70, alignment: .leading)

                Spacer()
                HStack(spacing: 14) {
                    iconButton("shuffle", label: "Aléatoire", on: player.shuffle) { player.toggleShuffle() }
                    iconButton("backward.end.fill", label: "Précédent") { player.previous() }
                    Button { player.togglePlay() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Theme.bg)
                            .frame(width: 52, height: 52)
                            .background(Circle().fill(Theme.accent))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Lecture")
                    iconButton("forward.end.fill", label: "Suivant") { player.next() }
                    iconButton("repeat", label: "Répéter", on: player.repeatAll) { player.repeatAll.toggle() }
                }
                Spacer()

                Text(player.now?.isLive == true ? "" : formatTime(player.duration))
                    .monospacedDigit().foregroundStyle(Theme.muted).font(.system(size: 12))
                    .frame(width: 70, alignment: .trailing)
                HStack(spacing: 8) {
                    Image(systemName: player.volume == 0 ? "speaker.slash" : "speaker.wave.2").foregroundStyle(Theme.muted)
                    Slider(value: Binding(get: { player.volume }, set: { player.setVolume($0) }), in: 0...1)
                        .frame(width: 120)
                        .accessibilityLabel("Volume")
                }
                .frame(width: 260, alignment: .trailing)
            }
        }
        .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 14)
        .background(Theme.panel)
    }

    private var subtitle: String {
        guard let n = player.now else { return "Glisse un fichier pour commencer" }
        if n.isLive, !player.liveInfo.isEmpty { return player.liveInfo }
        return n.subtitle
    }

    private func iconButton(_ name: String, label: String, on: Bool? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: on == nil ? 18 : 15, weight: .semibold))
                .foregroundStyle(on == true ? Theme.accent : (on == false ? Theme.muted : Color.primary))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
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
            .gesture(DragGesture(minimumDistance: 0).onEnded { v in onSeek(max(0, min(1, v.location.x / geo.size.width))) })
        }
    }
}

/// Barres animées pour les radios en direct.
struct LiveBars: View {
    let active: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.08, paused: !active)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                let n = 120, gap: CGFloat = 2
                let w = (geo.size.width - gap * CGFloat(n - 1)) / CGFloat(n)
                HStack(alignment: .center, spacing: gap) {
                    ForEach(0..<n, id: \.self) { i in
                        let v = active ? 0.25 + 0.6 * abs(sin(Double(i) * 0.37 + t * 2.1) * cos(Double(i) * 0.11 - t * 1.3)) : 0.15
                        RoundedRectangle(cornerRadius: 2)
                            .fill(active ? Theme.accent.opacity(0.55) : Theme.barIdle)
                            .frame(width: w, height: max(3, geo.size.height * v))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }
}
