import SwiftUI

struct PlayerBar: View {
    @EnvironmentObject var player: Player
    @State private var showInfo = false

    var body: some View {
        VStack(spacing: 12) {
            Group {
                if let n = player.now, n.isLive {
                    LiveBars(active: player.isPlaying)
                } else if let p = player.peaks, !p.isEmpty {
                    WaveformView(peaks: p, progress: player.progress) { player.seek(to: $0) }
                } else {
                    SimpleProgress(progress: player.progress) { player.seek(to: $0) }
                }
            }
            .frame(height: 54)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.75)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.06), lineWidth: 1))

            HStack(alignment: .top, spacing: 14) {
                // écran : titre / temps, façon écran MM-RYTM
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.now?.title ?? "RIEN EN LECTURE").font(.system(size: 14, weight: .bold)).lineLimit(1)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                    HStack(spacing: 8) {
                        if player.now?.isLive == true {
                            Text("EN DIRECT").font(.system(size: 11, weight: .bold)).tracking(1.5).foregroundStyle(Theme.red)
                        } else {
                            Text(formatTime(player.time)).monospacedDigit()
                            Text("/").foregroundStyle(Theme.muted)
                            Text(formatTime(player.duration)).monospacedDigit().foregroundStyle(Theme.muted)
                        }
                    }
                    .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(width: 300, height: 64, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.85)))

                Spacer(minLength: 8)
                HStack(alignment: .top, spacing: 10) {
                    LabeledKey(legend: "Aléatoire", led: player.shuffle, width: 58, height: 44, action: { player.toggleShuffle() }) {
                        Text("SHUF")
                    }
                    LabeledKey(legend: "Précédent", width: 58, height: 44, action: { player.previous() }) {
                        Image(systemName: "backward.end").font(.system(size: 15, weight: .semibold))
                    }
                    PlayKey(playing: player.isPlaying, action: { player.togglePlay() })
                        .padding(.top, -8)
                    LabeledKey(legend: "Suivant", width: 58, height: 44, action: { player.next() }) {
                        Image(systemName: "forward.end").font(.system(size: 15, weight: .semibold))
                    }
                    LabeledKey(legend: "Répéter", led: player.repeatAll, width: 58, height: 44, action: { player.repeatAll.toggle() }) {
                        Text("RPT")
                    }
                }
                Spacer(minLength: 8)

                LabeledKey(legend: "Info", led: showInfo, width: 46, height: 44, action: { showInfo.toggle() }) {
                    Image(systemName: "info").font(.system(size: 15, weight: .bold))
                }
                .disabled(player.now == nil)
                .popover(isPresented: $showInfo, arrowEdge: .top) {
                    if let n = player.now { TrackInfoView(now: n).environmentObject(player) }
                }
                .keyboardShortcut("i", modifiers: [.command])

                Knob(value: Binding(get: { player.volume }, set: { player.setVolume($0) }), size: 58, legend: "Main Volume")
                    .frame(width: 240, alignment: .trailing)
            }
        }
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 12)
        .background(BrushedPanel())
    }

    private var subtitle: String {
        guard let n = player.now else { return "Glisse un fichier pour commencer" }
        if n.isLive, !player.liveInfo.isEmpty { return player.liveInfo }
        return n.subtitle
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
                            .fill(active ? Theme.red.opacity(0.6) : Theme.barIdle)
                            .frame(width: w, height: max(3, geo.size.height * v))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }
}
