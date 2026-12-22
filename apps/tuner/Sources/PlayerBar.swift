import SwiftUI

struct PlayerBar: View {
    // La barre n'observe PAS le temps de lecture : seuls la waveform (BarWave) et le compteur (BarTime)
    // se redessinent pendant la lecture, et seul le knob suit le volume (VolumeKnob).
    @EnvironmentObject var player: Player
    @EnvironmentObject var appearance: Appearance
    @State private var bigCover = false
    private let coverSide: CGFloat = 104

    var body: some View {
        // knob à droite sur toute la hauteur : la barre ne fait plus que la waveform + une rangée de touches
        HStack(alignment: .center, spacing: 16) {
        // pochette à gauche sur toute la hauteur ; clic = en grand
        Button { bigCover = true } label: {
            if let w = player.web { Artwork(url: w.art, side: coverSide) } else { CoverSquare(side: coverSide) }
        }
        .buttonStyle(.plain)
        .help("Voir la pochette en grand")
        .popover(isPresented: $bigCover, arrowEdge: .top) { BigCover(webArt: player.web?.art) }
        VStack(spacing: 8) {
            BarWave()
            .frame(height: 38)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(ScreenGlass(radius: 8))

            HStack(alignment: .center, spacing: 12) {
                // écran : titre, artistes cliquables, temps. Plus de boîte noire (Mika, 21 déc.) :
                // le texte est posé sur la plaque, en Barlow Semi Condensed (22 déc.)
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading.title).font(.barlow(16)).foregroundStyle(Color.white.opacity(0.95)).lineLimit(1)
                        .help(heading.title)
                    HStack(spacing: 0) {
                        if !heading.artist.isEmpty {
                            ArtistLinks(artists: heading.artist, font: .barlow(13.5), color: appearance.accent)
                                .layoutPriority(1)
                            if !subtitle.isEmpty {
                                Text("  ·  ").font(.barlow(12.5, bold: false)).foregroundStyle(Theme.muted.opacity(0.6))
                            }
                        }
                        Text(subtitle).font(.barlow(12.5, bold: false)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    BarTime()
                }
                .padding(.leading, 4)
                .frame(width: 300, alignment: .leading)

                Spacer(minLength: 8)
                HStack(alignment: .center, spacing: 12) {
                    LabeledKey(legend: "Aléatoire", led: player.shuffle, width: 40, height: 40, round: true, action: { player.toggleShuffle() }) {
                        FAGlyph(code: FAI.shuffle)
                    }
                    LabeledKey(legend: player.repeatMode.help + " (clic : mode suivant)", lit: player.repeatMode != .auto, width: 40, height: 40, round: true,
                               action: { player.cycleRepeat() }) {
                        RepeatGlyph(mode: player.repeatMode)
                    }
                    LabeledKey(legend: "Précédent", width: 40, height: 40, round: true, action: { player.previous() }) {
                        FAGlyph(code: FAI.previous, size: 12)
                    }
                    PlayKey(playing: player.playingNow, action: { player.togglePlay() }, size: 60)
                        .padding(.vertical, -10).padding(.horizontal, 6)
                    LabeledKey(legend: "Suivant", width: 40, height: 40, round: true, action: { player.next() }) {
                        FAGlyph(code: FAI.next, size: 12)
                    }
                }
                Spacer(minLength: 8)


            }
        }
            VolumeKnob()
                .padding(.vertical, -8)
        }
        .padding(.horizontal, 26).padding(.top, 10).padding(.bottom, 10)
        .background(DeckPlate())
    }

    /// Titre et artistes séparés : les artistes deviennent des liens vers leur page.
    private var heading: (artist: String, title: String) {
        if let w = player.web { return (w.artist, w.title) }
        guard let n = player.now else { return ("", "RIEN EN LECTURE") }
        if let id = n.trackID, let t = Library.shared.track(id) {
            let a = ArtistNames.of(t)
            let parts = ArtistNames.splitName(t.name, artist: a)
            return (parts.artist, parts.title)
        }
        return ("", n.title)
    }

    private var subtitle: String {
        if let w = player.web { return w.service.title }
        guard let n = player.now else { return "Glisse un fichier pour commencer" }
        if n.isLive, !player.liveInfo.isEmpty { return player.liveInfo }
        return n.subtitle
    }
}

/// Waveform de la barre : la seule partie (avec le compteur) qui suit le temps de lecture.
/// La position est arrondie au 1/1500 : la waveform n'est redessinée que quand la tête de lecture bouge à l'écran.
private struct BarWave: View {
    @EnvironmentObject var player: Player
    @ObservedObject private var clock = PlayClock.shared

    var body: some View {
        let d = clock.duration
        let prog = d > 0 ? (min(1, max(0, clock.time / d)) * 1500).rounded(.down) / 1500 : 0
        Group {
            if let w = player.web, let p = player.webPeaks, d > 0 {
                WaveformView(peaks: p, progress: prog) { player.seek(to: $0) }
                    .equatable()
                    .opacity(w.playing ? 1 : 0.7)
            } else if let w = player.web {
                LiveBars(active: w.playing, progress: d > 0 ? prog : nil) { player.seek(to: $0) }
            } else if let n = player.now, n.isLive {
                LiveBars(active: player.isPlaying)
            } else if let p = player.peaks, !p.isEmpty {
                WaveformView(peaks: p, rgb: player.rgb, cues: cueMarks(d), progress: prog) { player.seek(to: $0) }
                    .equatable()
            } else {
                SimpleProgress(progress: prog) { player.seek(to: $0) }
            }
        }
    }

    private func cueMarks(_ d: Double) -> [CueMark] {
        guard d > 0 else { return [] }
        return player.cues.enumerated().map { i, c in CueMark(id: i, fraction: min(1, c.t / d), num: c.num, loop: c.end != nil) }
    }
}

/// Temps écoulé / durée : redessiné seulement quand la seconde affichée change.
private struct BarTime: View {
    @EnvironmentObject var player: Player
    @ObservedObject private var clock = PlayClock.shared
    @EnvironmentObject var appearance: Appearance
    var body: some View {
        BarTimeText(web: player.web != nil, live: player.now?.isLive == true,
                    time: Int(clock.time.isFinite ? clock.time : 0), duration: Int(clock.duration.isFinite ? clock.duration : 0), accent: appearance.accent)
            .equatable()
    }
}

private struct BarTimeText: View, Equatable {
    let web: Bool, live: Bool, time: Int, duration: Int
    let accent: Color
    var body: some View {
        HStack(spacing: 6) {
            if web {
                Text(formatTime(Double(time))).monospacedDigit()
                if duration > 0 {
                    Text("/").foregroundStyle(Theme.muted.opacity(0.6))
                    Text(formatTime(Double(duration))).monospacedDigit().foregroundStyle(Theme.muted)
                }
            } else if live {
                Text("EN DIRECT").font(.barlow(12.5)).tracking(1).foregroundStyle(accent)
            } else {
                Text(formatTime(Double(time))).monospacedDigit()
                Text("/").foregroundStyle(Theme.muted.opacity(0.6))
                Text(formatTime(Double(duration))).monospacedDigit().foregroundStyle(Theme.muted)
            }
        }
        .font(.barlow(13.5))
        .padding(.top, 2)
    }
}

/// Le knob de volume : seul à suivre le volume pendant qu'on le tourne.
struct VolumeKnob: View {
    @ObservedObject private var volume = VolumeState.shared
    var body: some View {
        Knob(value: Binding(get: { volume.value }, set: { Player.shared.setVolume($0) }), size: 122, legend: "Main Volume")
    }
}

/// Fond des écrans de la barre : verre fumé à peine teinté de la couleur de Tuner, au lieu du noir (Mika, 21 déc.).
struct ScreenGlass: View {
    var radius: CGFloat = 8
    @EnvironmentObject var appearance: Appearance
    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(LinearGradient(colors: [Color.white.opacity(0.07), Color.white.opacity(0.025)], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: radius).fill(appearance.accent.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(
                LinearGradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
    }
}

/// Pochette du morceau web ou Spotify, à gauche de l'écran.
struct Artwork: View {
    let url: String
    var side: CGFloat = 50
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Theme.card)
            if let u = URL(string: url), u.scheme == "https" {
                AsyncImage(url: u) { img in img.resizable().scaledToFill() } placeholder: { Color.clear }
            } else {
                FAGlyph(code: FAI.music, size: 18).foregroundStyle(Theme.muted)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// La pochette en grand (clic sur la pochette de la barre). Clic dedans ou Échap pour fermer.
struct BigCover: View {
    let webArt: String?
    @ObservedObject private var covers = Covers.shared
    @Environment(\.dismiss) private var dismiss
    private let side: CGFloat = 560
    var body: some View {
        ZStack {
            Color.black
            if let a = webArt, let u = URL(string: a), u.scheme == "https" {
                AsyncImage(url: u) { img in img.resizable().interpolation(.high).scaledToFit() } placeholder: { ProgressView() }
            } else if webArt == nil, let im = covers.current {
                Image(nsImage: im).resizable().interpolation(.high).scaledToFit()
            } else {
                FAGlyph(code: FAI.music, size: 60).foregroundStyle(Theme.muted)
            }
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
        .onTapGesture { dismiss() }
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
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !active)) { tl in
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
