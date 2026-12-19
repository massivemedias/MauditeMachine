import SwiftUI

/// Musique locale : tous les morceaux "Artiste - Titre" (chaque dossier est une playlist dans la barre de gauche).
struct LocalMusicView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
    @Binding var search: String
    @ObservedObject private var covers = Covers.shared
    @State private var path: String?          // dossier ouvert (nil = racine)
    @State private var selection = Set<String>()
    @Environment(\.openWindow) private var openWindow

    private enum Row: Identifiable, Hashable {
        case folder(String)
        case track(Track)
        var id: String {
            switch self { case .folder(let p): return "f:" + p; case .track(let t): return "t:" + t.id.uuidString }
        }
    }

    /// Les dossiers de premier niveau : si un seul dossier a été ajouté, on montre directement ses sous-dossiers.
    private var topFolders: [String] {
        if library.roots.count == 1, let r = library.roots.first { return subfolders(of: r) }
        return library.roots
    }

    private var current: String? {
        if path == nil, library.roots.count == 1 { return library.roots.first }
        return path
    }

    private func subfolders(of dir: String) -> [String] {
        let prefix = dir + "/"
        var set = Set<String>()
        for t in library.audioTracks where t.path.hasPrefix(prefix) {
            let rest = t.path.dropFirst(prefix.count)
            if let slash = rest.firstIndex(of: "/") { set.insert(prefix + rest[..<slash]) }
        }
        return set.sorted { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
    }

    private func tracks(in dir: String) -> [Track] {
        library.audioTracks.filter { $0.folder == dir }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var rows: [Row] {
        if !search.isEmpty {
            return library.audioTracks
                .filter { $0.name.localizedCaseInsensitiveContains(search) }
                .prefix(2000).map { Row.track($0) }
        }
        if path == nil {
            // première page : tous les morceaux ; les dossiers sont dans la barre de gauche, sous Playlists
            return library.sortedAudioTracks.map { Row.track($0) }
        }
        guard let dir = current else { return [] }
        return subfolders(of: dir).map { Row.folder($0) } + tracks(in: dir).map { Row.track($0) }
    }

    /// Morceaux dans l'ordre normal : c'est la liste donnée au lecteur, qui la mélange lui-même.
    private var shownTracks: [Track] {
        rows.compactMap { if case .track(let t) = $0 { return t } else { return nil } }
    }

    /// Ce qu'on affiche : en aléatoire, les morceaux dans l'ordre où ils vont jouer (dossiers en tête).
    private var displayRows: [Row] {
        let base = rows
        guard player.shuffle else { return base }
        let folders = base.filter { if case .folder = $0 { return true } else { return false } }
        let tracks = player.shuffled(base.compactMap { if case .track(let t) = $0 { return t } else { return nil } })
        return folders + tracks.map { Row.track($0) }
    }

    var body: some View {
        let list = displayRows
        VStack(alignment: .leading, spacing: 0) {
            header
            if library.tracks.isEmpty {
                EmptyState(text: "Glisse tes dossiers de musique ici, ou fais Cmd + O.\nChaque dossier devient une playlist.")
            } else {
                List(selection: $selection) {
                    ForEach(list) { row in
                        switch row {
                        case .folder(let p):
                            HStack(spacing: 10) {
                                Image(systemName: "folder.fill").foregroundStyle(Color(red: 0.45, green: 0.72, blue: 0.96))
                                Text((p as NSString).lastPathComponent).font(.system(size: 14))
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(Theme.muted)
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                            .tag(row.id)
                        case .track(let t):
                            TrackRow(track: t, playing: player.now?.trackID == t.id)
                                .tag(row.id)
                                .draggable(t.id.uuidString)
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: String.self) { ids in
                    menu(ids)
                } primaryAction: { ids in
                    open(ids.first, in: list)
                }
            }
        }
        .onChange(of: path) { _ in selection = [] }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            if path != nil {
                Button { goUp() } label: { Image(systemName: "chevron.left").font(.system(size: 13, weight: .bold)) }
                    .buttonStyle(HardwareKeyStyle(width: 40, height: 32, corner: 6))
                    .help("Dossier parent")
            }
            PageTitle(title, size: 14)
            Spacer()
            if covers.scanning {
                Text("Pochettes \(covers.scanDone) / \(covers.scanTotal)").foregroundStyle(Theme.muted)
                    .help("Tuner cherche les pochettes manquantes et les écrit dans les tags (\(covers.written) ajoutée(s))")
            }
            if library.importing > 0 {
                ProgressView().controlSize(.small)
                Text("Analyse : \(library.importing) fichier(s)").foregroundStyle(Theme.muted)
            } else {
                Text("\(library.audioTracks.count) morceaux").foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 10)
    }

    private var title: String {
        if !search.isEmpty { return "RECHERCHE" }
        guard let p = path else { return "MUSIQUE LOCALE" }
        return (p as NSString).lastPathComponent.uppercased()
    }

    private func goUp() {
        guard let p = path else { return }
        let parent = (p as NSString).deletingLastPathComponent
        let isTop = library.roots.contains(p) || (library.roots.count == 1 && library.roots[0] == parent)
        path = isTop ? nil : parent
    }

    private func open(_ id: String?, in list: [Row]) {
        guard let id, let row = list.first(where: { $0.id == id }) else { return }
        switch row {
        case .folder(let p): path = p
        case .track(let t): player.play(tracks: shownTracks, start: t)
        }
    }

    @ViewBuilder private func menu(_ ids: Set<String>) -> some View {
        let tids = ids.compactMap { $0.hasPrefix("t:") ? UUID(uuidString: String($0.dropFirst(2))) : nil }
        let fids = ids.compactMap { $0.hasPrefix("f:") ? String($0.dropFirst(2)) : nil }
        if let f = fids.first {
            Button("Ouvrir") { path = f }
            Button("Tout lire") {
                let all = library.audioTracks.filter { $0.path.hasPrefix(f + "/") }
                    .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                if let first = all.first { player.play(tracks: all, start: first) }
            }
            Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f)]) }
            if library.roots.contains(f) {
                Divider()
                Button("Retirer ce dossier de Tuner", role: .destructive) { library.removeRoot(f) }
            }
        }
        if !tids.isEmpty {
            if let t = library.track(tids[0]) {
                Button("Lire") { player.play(tracks: shownTracks, start: t) }
                Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([t.url]) }
                Button("Ouvrir dans l'Editor") { EditorModel.shared.open(url: t.url, title: t.name); AppMode.shared.openEditor() }
            }
            Menu("Ajouter à la playlist") {
                ForEach(library.playlists) { p in Button(p.name) { library.add(tids, to: p.id) } }
                Divider()
                Button("Nouvelle playlist") { let p = library.newPlaylist("Nouvelle playlist"); library.add(tids, to: p.id) }
            }
            Divider()
            Button("Retirer de Tuner", role: .destructive) { library.remove(Set(tids)) }
        }
    }
}

/// Une ligne de morceau : "Artiste - Titre", BPM de la grille, format, durée, mini waveform.
struct TrackRow: View {
    let track: Track
    let playing: Bool
    private var bpmText: String {
        guard let g = track.grid, g.count > 1, g[1] > 0 else { return "" }
        return abs(g[1] - g[1].rounded()) < 0.05 ? String(Int(g[1].rounded())) : String(format: "%.1f", g[1])
    }
    var body: some View {
        HStack(spacing: 12) {
            Text(track.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                .foregroundStyle(playing ? Theme.yellow : Color.primary)
            Spacer(minLength: 12)
            if let p = track.peaks {
                Canvas { ctx, size in drawBars(ctx, size: size, peaks: stride(from: 0, to: p.count, by: 4).map { p[$0] }, progress: 0) }
                    .frame(width: 90, height: 16)
                    .opacity(0.8)
            }
            Text(bpmText).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.muted).frame(width: 44, alignment: .trailing)
            Text(track.format).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted).frame(width: 40, alignment: .leading)
            Text(track.durationText).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.muted).frame(width: 52, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }
}


extension Library {
    /// Les dossiers de musique, montrés comme des playlists : si un seul dossier a été ajouté, ses sous-dossiers.
    var folderPlaylists: [String] {
        let tops: [String]
        if roots.count == 1, let r = roots.first {
            let prefix = r + "/"
            var set = Set<String>()
            for t in audioTracks where t.path.hasPrefix(prefix) {
                let rest = t.path.dropFirst(prefix.count)
                if let slash = rest.firstIndex(of: "/") { set.insert(prefix + rest[..<slash]) }
            }
            tops = Array(set)
        } else {
            tops = roots
        }
        return tops.sorted { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
    }

    /// Tous les morceaux d'un dossier et de ses sous-dossiers, dans l'ordre du Finder.
    func tracks(inFolder f: String) -> [Track] {
        audioTracks.filter { $0.path.hasPrefix(f + "/") }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
