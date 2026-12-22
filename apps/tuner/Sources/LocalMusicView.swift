import SwiftUI

/// Musique locale : tous les morceaux "Artiste - Titre" (chaque dossier est une playlist dans la barre de gauche).
struct LocalMusicView: View {
    @EnvironmentObject var library: Library
    private var player: Player { Player.shared }
    @ObservedObject private var nowState = NowState.shared
    @Binding var search: String
    @State private var selection = Set<String>()
    @State private var memo = LineMemo()

    /// Morceaux dans l'ordre normal : c'est la liste donnée au lecteur, qui la mélange lui-même.
    private var shownTracks: [Track] {
        if !search.isEmpty {
            return Array(library.matching(search).prefix(2000))
        }
        return library.sortedAudioTracks
    }

    var body: some View {
        // lignes gardées tant que la bibliothèque, la recherche et l'aléatoire ne changent pas :
        // cliquer une ligne ou changer de morceau ne refait plus des milliers de lignes
        let key = "\(library.generation)|\(RekordboxStore.shared.generation)|\(search)|\(nowState.shuffle)|\(nowState.shuffleSeed)"
        if memo.key != key {
            let b = shownTracks
            memo.tracks = b
            memo.rows = player.shuffled(b).map { TrackLine(track: $0) }   // en aléatoire : l'ordre où ils vont jouer
            memo.key = key
        }
        let base = memo.tracks
        return VStack(alignment: .leading, spacing: 0) {
            header
            if library.tracks.isEmpty {
                EmptyState(text: "Glisse tes dossiers de musique ici, ou fais Cmd + O.\nChaque dossier devient une playlist.")
            } else {
                TrackTable(lines: memo.rows, selection: $selection, onOpen: { l, ordered in
                    guard let id = l.trackID, let t = library.track(id) else { return }
                    if let ordered {
                        player.play(tracks: ordered.compactMap { l in l.trackID.flatMap { library.track($0) } }, start: t)
                    } else {
                        player.play(tracks: base, start: t)
                    }
                }, onSort: {
                    if player.shuffle { player.toggleShuffle() }
                }, dataKey: "local|" + key) { ids in
                    menu(ids, base: base)
                }
            }
        }
    }

    /// En-tête à part : la progression des pochettes et de l'analyse ne redessine pas toute la liste.
    private var header: some View { LocalMusicHeader(search: search) }

    @ViewBuilder private func menu(_ ids: Set<String>, base: [Track]) -> some View {
        let tids = ids.compactMap(UUID.init(uuidString:))
        if !tids.isEmpty {
            if let t = library.track(tids[0]) {
                Button("Lire") { player.play(tracks: base, start: t) }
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

/// Titre de la musique locale + progression (pochettes, analyse). Seule cette ligne suit les compteurs.
private struct LocalMusicHeader: View {
    let search: String
    @ObservedObject private var covers = Covers.shared
    @ObservedObject private var progress = LibraryProgress.shared
    @EnvironmentObject var library: Library
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PageTitle(search.isEmpty ? "MUSIQUE LOCALE" : "RECHERCHE", size: 14)
            Spacer()
            if covers.scanning {
                Text("Pochettes \(covers.scanDone) / \(covers.scanTotal)").foregroundStyle(Theme.muted)
                    .help("Tuner cherche les pochettes manquantes et les écrit dans les tags (\(covers.written) ajoutée(s))")
            }
            if progress.importing > 0 {
                ProgressView().controlSize(.small)
                Text("Analyse : \(progress.importing) fichier(s)").foregroundStyle(Theme.muted)
            } else {
                Text("Collection (\(library.audioTracks.count) morceaux)").foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 10)
    }
}
