import SwiftUI
import AppKit

// Noms d'artistes cliquables (Mika, 21 déc.) : un clic sur un artiste, dans la barre du bas ou dans une liste,
// ouvre sa page : tous ses morceaux dans Tuner, puis des morceaux conseillés (même genre, BPM proche,
// clé compatible en Camelot, collaborateurs, même dossier).

/// Navigation vers une page d'artiste depuis n'importe où (ContentView écoute).
@MainActor
final class Nav: ObservableObject {
    static let shared = Nav()
    @Published var artist: String?
    /// Change à chaque retour demandé à la page principale (Musique locale).
    @Published var home = 0
    func goHome() {
        AppMode.shared.decks = false
        AppMode.shared.editor = false
        home += 1
    }
    func openArtist(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        AppMode.shared.decks = false
        AppMode.shared.editor = false
        artist = n
    }
}

enum ArtistNames {
    /// Séparateurs entre artistes : "A, B", "A & B", "A feat. B", "A x B", "A vs B"...
    private static let separators = [", ", " & ", " feat. ", " feat ", " ft. ", " ft ", " featuring ", " x ", " X ", " vs. ", " vs ", " Vs ", " + ", " / ", "; "]

    /// Le texte découpé en morceaux : (texte, est un nom d'artiste).
    static func segments(_ s: String) -> [(text: String, isName: Bool)] {
        var out: [(String, Bool)] = []
        var rest = Substring(s)
        while !rest.isEmpty {
            var best: Range<Substring.Index>?
            for sep in separators {
                if let r = rest.range(of: sep, options: .caseInsensitive), best == nil || r.lowerBound < best!.lowerBound { best = r }
            }
            guard let r = best else { break }
            let name = rest[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { out.append((name, true)) }
            out.append((String(rest[r]), false))
            rest = rest[r.upperBound...]
        }
        let last = rest.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty { out.append((last, true)) }
        return out
    }

    static func split(_ s: String) -> [String] { segments(s).filter(\.isName).map(\.text) }

    static func norm(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "the ", with: "")
            .filter { $0.isLetter || $0.isNumber }
    }

    /// L'artiste d'un morceau : le tag, sinon la partie avant " - " du nom.
    static func of(_ t: Track) -> String {
        let a = t.artist.trimmingCharacters(in: .whitespaces)
        return a.isEmpty ? Track.split(t.name).artist : a
    }

    /// "Artiste - Titre" découpé en (artiste, titre) pour l'affichage.
    static func splitName(_ name: String, artist: String) -> (artist: String, title: String) {
        let a = artist.trimmingCharacters(in: .whitespaces)
        if !a.isEmpty, name.lowercased().hasPrefix(a.lowercased() + " - ") {
            return (String(name.prefix(a.count)), String(name.dropFirst(a.count + 3)))
        }
        let s = Track.split(name)
        return s.artist.isEmpty ? ("", name) : (s.artist, s.title)
    }
}

/// Les noms d'artistes en liens : chaque nom est cliquable séparément ("Darlyn Vlys", "Haptic").
struct ArtistLinks: View {
    let artists: String
    var font: Font = .jak(12, .semibold)
    var color: Color = Theme.label
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(ArtistNames.segments(artists).enumerated()), id: \.offset) { _, seg in
                if seg.isName {
                    ArtistLink(name: seg.text, font: font, color: color)
                } else {
                    Text(seg.text).font(font).foregroundStyle(color.opacity(0.55)).fixedSize()
                }
            }
        }
        .lineLimit(1)
    }
}

struct ArtistLink: View {
    let name: String
    var font: Font = .jak(12, .semibold)
    var color: Color = Theme.label
    @State private var hover = false
    var body: some View {
        Text(name).font(font).underline(hover, color: Theme.accent.opacity(0.7))
            .foregroundStyle(hover ? Theme.accent : color)
            .lineLimit(1)
            .contentShape(Rectangle())
            .onHover { h in
                hover = h
                if h { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
            .onTapGesture { Nav.shared.openArtist(name) }
            .help("Voir tous les morceaux de \(name)")
    }
}

// MARK: - Page d'artiste

struct ArtistView: View {
    let name: String
    @Binding var search: String
    @EnvironmentObject var library: Library
    private var player: Player { Player.shared }
    @State private var own: [Track] = []
    @State private var recs: [Track] = []
    @State private var collabs: [String] = []
    @State private var selOwn = Set<String>()
    @State private var selRecs = Set<String>()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                PageTitle(name, size: 14)
                Text(own.count == 1 ? "1 morceau" : "\(own.count) morceaux").font(.jak(12)).foregroundStyle(Theme.muted)
                Spacer()
                if !own.isEmpty {
                    Button("TOUT LIRE") { player.play(tracks: own, start: own[0]) }
                        .buttonStyle(HardwareKeyStyle(width: 96, height: 30, corner: 6))
                }
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 6)
            if !collabs.isEmpty {
                HStack(spacing: 6) {
                    Text("Avec").font(.jak(12)).foregroundStyle(Theme.muted)
                    ForEach(collabs.prefix(8), id: \.self) { c in
                        ArtistLink(name: c, font: .jak(12, .semibold), color: Theme.label)
                        if c != collabs.prefix(8).last { Text("·").foregroundStyle(Theme.muted) }
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 6)
            }

            if own.isEmpty {
                Text("Aucun morceau de \(name) dans Tuner.").font(.jak(13)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 24).padding(.vertical, 14)
            } else {
                table(own, $selOwn)
                    .frame(height: min(CGFloat(own.count) * 24 + 30, 320))
            }

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                PageTitle("Conseillés", size: 14)
                Text("même genre, BPM proche, clé compatible").font(.jak(12)).foregroundStyle(Theme.muted)
                Spacer()
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 10)
            if recs.isEmpty {
                Text("Rien à conseiller pour l'instant.").font(.jak(13)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 24)
                Spacer()
            } else {
                table(recs, $selRecs)
            }
        }
        .task(id: name + "|\(library.tracks.count)") { compute() }
    }


    private func table(_ list: [Track], _ sel: Binding<Set<String>>) -> some View {
        let shown = search.isEmpty ? list : list.filter { $0.name.localizedCaseInsensitiveContains(search) }
        return TrackTable(lines: shown.map { TrackLine(track: $0) }, selection: sel, onOpen: { l, ordered in
            guard let t = shown.first(where: { $0.id.uuidString == l.id }) else { return }
            if let ordered {
                let byID = Dictionary(shown.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { a, _ in a })
                player.play(tracks: ordered.compactMap { byID[$0.id] }, start: t)
            } else {
                player.play(tracks: shown, start: t)
            }
        }, onSort: {}) { ids in
            if let id = ids.first, let t = shown.first(where: { $0.id.uuidString == id }) {
                Button("Lire") { player.play(tracks: shown, start: t) }
                Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([t.url]) }
            }
        }
    }

    // MARK: calcul

    private struct Feat { var genre: String; var folder: String; var bpm: Double; var key: String; var names: Set<String> }

    private func feat(_ t: Track) -> Feat {
        let l = TrackMetaStore.shared.fill(TrackLine(track: t))
        let genre = ArtistNames.norm(l.genre.isEmpty ? (t.folder as NSString).lastPathComponent : l.genre)
        return Feat(genre: genre, folder: t.folder, bpm: l.bpm, key: l.key,
                    names: Set(ArtistNames.split(ArtistNames.of(t)).map(ArtistNames.norm)))
    }

    private func compute() {
        let wanted = Set(ArtistNames.split(name).map(ArtistNames.norm)).filter { !$0.isEmpty }
        let all = library.audioTracks
        var mine: [Track] = [], others: [(Track, Feat)] = [], mineF: [Feat] = []
        var collab: [String: String] = [:]
        for t in all {
            let f = feat(t)
            if !f.names.isDisjoint(with: wanted) {
                mine.append(t); mineF.append(f)
                for n in ArtistNames.split(ArtistNames.of(t)) where !wanted.contains(ArtistNames.norm(n)) {
                    collab[ArtistNames.norm(n)] = n
                }
            } else {
                others.append((t, f))
            }
        }
        mine.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        own = mine
        collabs = collab.values.sorted()
        let collabSet = Set(collab.keys)

        // profil de l'artiste
        let genres = Set(mineF.map(\.genre).filter { !$0.isEmpty })
        let folders = Set(mineF.map(\.folder))
        let bpms = mineF.map(\.bpm).filter { $0 > 0 }
        let keys = Set(mineF.map(\.key).filter { !$0.isEmpty })

        var scored: [(Track, Double)] = []
        for (t, f) in others {
            var s = 0.0
            if !f.names.isDisjoint(with: collabSet) { s += 3 }
            if !f.genre.isEmpty, genres.contains(f.genre) { s += 2 }
            if folders.contains(f.folder) { s += 1 }
            if f.bpm > 0, !bpms.isEmpty {
                let d = bpms.map { bpmDistance($0, f.bpm) }.min() ?? 1
                if d < 0.03 { s += 2 } else if d < 0.06 { s += 1 }
            }
            if !f.key.isEmpty, !keys.isEmpty {
                let k = keys.map { keyScore($0, f.key) }.max() ?? 0
                s += k
            }
            if s >= 3 { scored.append((t, s)) }
        }
        scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.name.localizedStandardCompare($1.0.name) == .orderedAscending }
        // pas plus de 3 morceaux d'un même artiste, pour varier
        var perArtist: [String: Int] = [:]
        var out: [Track] = []
        for (t, _) in scored {
            let a = ArtistNames.norm(ArtistNames.of(t))
            if perArtist[a, default: 0] >= 3 { continue }
            perArtist[a, default: 0] += 1
            out.append(t)
            if out.count >= 40 { break }
        }
        recs = out
    }

    /// Écart relatif de tempo, en comptant le double et la moitié.
    private func bpmDistance(_ a: Double, _ b: Double) -> Double {
        [b, b * 2, b / 2].map { abs($0 / a - 1) }.min() ?? 1
    }

    /// Clés compatibles sur la roue Camelot : même clé 1.5, voisine ou relative 1.
    private func keyScore(_ a: String, _ b: String) -> Double {
        guard let na = Int(a.dropLast()), let nb = Int(b.dropLast()), let la = a.last, let lb = b.last else { return 0 }
        if na == nb && la == lb { return 1.5 }
        if na == nb { return 1 }
        let d = abs(na - nb)
        if la == lb && (d == 1 || d == 11) { return 1 }
        return 0
    }
}
