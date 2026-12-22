import SwiftUI
import UniformTypeIdentifiers

enum Pane: Hashable {
    case music, videos, radios
    case editor, decks
    case web(WebService)
    case playlist(UUID)
    case folder(String)
    case rekordbox(String)
    case maudite
    case artist(String)
}

struct ContentView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var appearance: Appearance
    @State private var section: Pane? = .music
    @State private var search = ""
    @State private var newPlaylistName = ""
    @State private var askNewPlaylist = false
    @State private var dropTargeted = false

    @ObservedObject private var mode = AppMode.shared
    @ObservedObject private var usb = USBExportModel.shared
    @ObservedObject private var nav = Nav.shared

    var body: some View {
        VStack(spacing: 0) {
            TunerHeader(search: $search)
            if mode.decks {
                // MM-DECKS dans la fenêtre de Tuner, à la place des listes (Mika)
                DecksWindowView()
            } else {
                NavigationSplitView {
                    sidebar
                } detail: {
                    Group {
                        if mode.editor { WaveEditorView(embedded: true) } else { detail }
                    }
                    .background(Theme.bg)
                }
                .toolbar(.hidden)
                .id(appearance.key)
                PlayerBar()
                    .id(appearance.key)
            }
        }
        .tint(appearance.accent)
        .ignoresSafeArea(.container, edges: .top)
        .background(Theme.bg)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            handleDrop(providers); return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14).fill(Theme.yellow.opacity(0.06))
                    .overlay(Text("DÉPOSE POUR AJOUTER À TUNER").font(.jak(15, .bold)).tracking(3).foregroundStyle(Theme.yellow))
                    .padding(8).allowsHitTesting(false)
            }
        }
        .onAppear { Covers.shared.startScan() }
        .onChange(of: section) { s in if s != nil, s != .editor { mode.editor = false } }
        // clic sur un nom d'artiste (barre du bas ou liste) : sa page
        .onChange(of: nav.artist) { a in
            guard let a else { return }
            section = .artist(a)
            nav.artist = nil
        }
        // clic sur "Tuner" dans l'en-tête : la page principale
        .onChange(of: nav.home) { _ in section = .music }
        // éditeur ouvert : Editor est allumé à gauche, un clic sur une autre entrée ramène à Tuner
        .onChange(of: mode.editor) { on in if on { section = .editor } else if section == .editor || section == nil { section = .music } }
        .sheet(isPresented: $usb.shown) { USBExportSheet().environmentObject(appearance) }
        .alert("Nouvelle playlist", isPresented: $askNewPlaylist) {
            TextField("Nom", text: $newPlaylistName)
            Button("Créer") {
                let p = library.newPlaylist(newPlaylistName)
                newPlaylistName = ""
                section = .playlist(p.id)
            }
            Button("Annuler", role: .cancel) { newPlaylistName = "" }
        }
    }

    /// Un clic à gauche. Decks prend toute la fenêtre : il n'est jamais « la liste choisie », on retrouve la même en revenant.
    private var picked: Binding<Pane?> {
        Binding(get: { section }, set: { p in
            switch p {
            case .editor: mode.openEditor(); section = .editor
            case .decks: mode.editor = false; mode.decks = true
            default: section = p
            }
        })
    }

    private var sidebar: some View {
        List(selection: picked) {
            SwiftUI.Section("Bibliothèque") {
                SideLabel(title: "Musique locale", glyph: .music).tag(Pane.music)
                SideLabel(title: "Radios", glyph: .radio).tag(Pane.radios)
            }
            // Editor et Decks directement dans la colonne (Mika, 22 déc.), plus dans le menu hamburger
            SwiftUI.Section("Outils") {
                SideLabel(title: "Editor", glyph: .editor).tag(Pane.editor)
                SideLabel(title: "Decks", glyph: .decks).tag(Pane.decks)
            }
            SwiftUI.Section("Web") {
                ForEach(WebService.allCases) { s in
                    SideLabel(title: s.title, glyph: s.glyph).tag(Pane.web(s))
                }
            }
            SwiftUI.Section {
                RekordboxSidebarSection(section: $section)
                MMSideLabel().tag(Pane.maudite)
                ForEach(library.folderPlaylists, id: \.self) { f in
                    SideLabel(title: (f as NSString).lastPathComponent, glyph: .folder).tag(Pane.folder(f))
                        .contextMenu {
                            Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f)]) }
                            if library.roots.contains(f) {
                                Button("Retirer ce dossier de Tuner", role: .destructive) {
                                    if section == .folder(f) { section = .music }
                                    library.removeRoot(f)
                                }
                            }
                        }
                }
                ForEach(library.playlists) { p in
                    SideLabel(title: p.name, glyph: .playlist).tag(Pane.playlist(p.id))
                        .contextMenu {
                            Button("Supprimer la playlist", role: .destructive) {
                                if section == .playlist(p.id) { section = .music }
                                library.deletePlaylist(p.id)
                            }
                        }
                        .dropDestination(for: String.self) { items, _ in
                            library.add(items.compactMap(UUID.init(uuidString:)), to: p.id); return true
                        }
                }
            } header: {
                HStack {
                    Text("Playlists")
                    Spacer()
                    Button { askNewPlaylist = true } label: { Image(systemName: "plus") }
                        .buttonStyle(.plain).foregroundStyle(Theme.yellow)
                        .help("Nouvelle playlist")
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
    }

    @ViewBuilder private var detail: some View {
        switch section ?? .music {
        case .music, .editor, .decks:
            LocalMusicView(search: $search)
        case .videos:
            VideosView(search: $search)
        case .radios:
            RadiosView()
        case .web(let s):
            WebPane(service: s)
        case .folder(let f):
            TrackListView(title: (f as NSString).lastPathComponent, tracks: library.tracks(inFolder: f), playlistID: nil, search: $search)
        case .rekordbox(let id):
            RekordboxPlaylistView(id: id, search: $search)
        case .maudite:
            MauditeMachineView(search: $search)
        case .artist(let name):
            ArtistView(name: name, search: $search)
        case .playlist(let id):
            if let p = library.playlists.first(where: { $0.id == id }) {
                TrackListView(title: p.name, tracks: library.tracks(in: p), playlistID: id, search: $search)
            } else {
                Text("Playlist introuvable").foregroundStyle(Theme.muted)
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        for pr in providers {
            _ = pr.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in Library.shared.importURLs([url], playFirst: false) } }
            }
        }
    }
}

struct TrackListView: View {
    @EnvironmentObject var library: Library
    private var player: Player { Player.shared }
    @ObservedObject private var nowState = NowState.shared
    let title: String
    let tracks: [Track]
    let playlistID: UUID?
    @Binding var search: String
    @State private var selection = Set<String>()
    @State private var memo = LineMemo()
    @Environment(\.openWindow) private var openWindow

    private var shown: [Track] {
        let q = Library.folded(search.trimmingCharacters(in: .whitespaces))
        return q.isEmpty ? tracks : tracks.filter { Library.folded($0.name).contains(q) }
    }
    /// En aléatoire, la liste montre l'ordre de lecture.
    private var displayed: [Track] { player.shuffled(shown) }

    var body: some View {
        // lignes gardées tant que la liste, la recherche et l'aléatoire ne changent pas (sélection fluide)
        var h = Hasher()
        for t in tracks { h.combine(t.id) }
        let key = "\(library.generation)|\(RekordboxStore.shared.generation)|\(h.finalize())|\(search)|\(nowState.shuffle)|\(nowState.shuffleSeed)"
        if memo.key != key {
            memo.rows = displayed.map { TrackLine(track: $0) }
            memo.key = key
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                PageTitle(title, size: 14)
                Spacer()
                ImportStatus(idle: "\(tracks.count) morceaux · glisse des fichiers ou un dossier ici")
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)

            if tracks.isEmpty {
                EmptyState(text: playlistID == nil
                           ? "Glisse tes fichiers ou dossiers audio ici, ou fais Cmd + O."
                           : "Playlist vide. Clic droit sur un morceau > Ajouter à la playlist, ou glisse-le sur son nom.")
            } else {
                TrackTable(lines: memo.rows, selection: $selection, onOpen: { l, ordered in
                    guard let t = tracks.first(where: { $0.id.uuidString == l.id }) else { return }
                    if let ordered {
                        let byID = Dictionary(tracks.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { a, _ in a })
                        player.play(tracks: ordered.compactMap { byID[$0.id] }, start: t)
                    } else {
                        player.play(tracks: shown, start: t)
                    }
                }, onSort: {
                    if player.shuffle { player.toggleShuffle() }   // trier une colonne = revenir à l'ordre
                }, dataKey: "list|" + key) { ids in
                    menu(for: Set(ids.compactMap(UUID.init(uuidString:))))
                }
            }
        }
    }

    @ViewBuilder private func menu(for ids: Set<UUID>) -> some View {
        if let id = ids.first, let t = tracks.first(where: { $0.id == id }) {
            Button("Lire") { player.play(tracks: shown, start: t) }
        }
        Menu("Ajouter à la playlist") {
            ForEach(library.playlists) { p in
                Button(p.name) { library.add(Array(ids), to: p.id) }
            }
            Divider()
            Button("Nouvelle playlist") {
                let p = library.newPlaylist("Nouvelle playlist")
                library.add(Array(ids), to: p.id)
            }
        }
        if let id = ids.first, let t = tracks.first(where: { $0.id == id }) {
            Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([t.url]) }
            if t.kind == .audio {
                Button("Ouvrir dans l'Editor") { EditorModel.shared.open(url: t.url, title: t.name); AppMode.shared.openEditor() }
            }
        }
        Divider()
        if let pid = playlistID {
            Button("Retirer de la playlist") { library.removeFromPlaylist(ids, playlistID: pid) }
        } else {
            Button("Retirer de Tuner", role: .destructive) { library.remove(ids) }
        }
    }
}

struct EmptyState: View {
    let text: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform").font(.jak(44)).foregroundStyle(Theme.red)
            Text(text).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            Button("AJOUTER") { Library.shared.openPanel() }
                .buttonStyle(HardwareKeyStyle(width: 110, height: 40))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct VideosView: View {
    @EnvironmentObject var library: Library
    private var player: Player { Player.shared }
    @ObservedObject private var nowState = NowState.shared
    @Binding var search: String

    var body: some View {
        VStack(spacing: 0) {
            if player.now?.kind == .video {
                VideoSurface()
                    .aspectRatio(16/9, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
                    .onTapGesture(count: 2) { VideoSurface.toggleFullScreen() }
            }
            TrackListView(title: "Vidéos", tracks: library.videoTracks, playlistID: nil, search: $search)
        }
    }
}

struct VideoSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        let v = Player.shared.videoView
        v.removeFromSuperview()
        v.translatesAutoresizingMaskIntoConstraints = true
        v.autoresizingMask = [.width, .height]
        v.frame = container.bounds
        container.addSubview(v)
        return container
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
    static func toggleFullScreen() { NSApp.keyWindow?.toggleFullScreen(nil) }
}

/// « Analyse de n fichier(s) » ou le texte au repos : seule cette ligne suit le compteur d'analyse.
struct ImportStatus: View {
    let idle: String
    @ObservedObject private var progress = LibraryProgress.shared
    var body: some View {
        if progress.importing > 0 {
            ProgressView().controlSize(.small)
            Text("Analyse de \(progress.importing) fichier(s)").foregroundStyle(Theme.muted)
        } else {
            Text(idle).foregroundStyle(Theme.muted)
        }
    }
}
