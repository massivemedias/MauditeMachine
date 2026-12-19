import SwiftUI
import UniformTypeIdentifiers

enum Pane: Hashable {
    case music, videos, radios
    case web(WebService)
    case playlist(UUID)
    case folder(String)
    case rekordbox(String)
    case maudite
}

struct ContentView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
    @EnvironmentObject var appearance: Appearance
    @State private var section: Pane? = .music
    @State private var search = ""
    @State private var newPlaylistName = ""
    @State private var askNewPlaylist = false
    @State private var dropTargeted = false

    @ObservedObject private var mode = AppMode.shared
    @ObservedObject private var usb = USBExportModel.shared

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
                    .overlay(Text("DÉPOSE POUR AJOUTER À TUNER").font(.title3.weight(.bold)).tracking(3).foregroundStyle(Theme.yellow))
                    .padding(8).allowsHitTesting(false)
            }
        }
        .onAppear { Covers.shared.startScan() }
        .onChange(of: section) { s in if s != nil { mode.editor = false } }
        // éditeur ouvert : aucune entrée sélectionnée à gauche, un clic sur n'importe laquelle ramène à Tuner
        .onChange(of: mode.editor) { on in if on { section = nil } else if section == nil { section = .music } }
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

    private var sidebar: some View {
        List(selection: $section) {
            SwiftUI.Section("Bibliothèque") {
                SideLabel(title: "Musique locale", glyph: .music).tag(Pane.music)
                SideLabel(title: "Radios", glyph: .radio).tag(Pane.radios)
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
        case .music:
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
    @EnvironmentObject var player: Player
    let title: String
    let tracks: [Track]
    let playlistID: UUID?
    @Binding var search: String
    @State private var selection = Set<UUID>()
    @State private var sortOrder = [KeyPathComparator(\Track.name)]
    @Environment(\.openWindow) private var openWindow
    @State private var sorted = false

    private var shown: [Track] {
        var list = tracks
        if !search.isEmpty {
            list = list.filter { $0.name.localizedCaseInsensitiveContains(search) }
        }
        return sorted ? list.sorted(using: sortOrder) : list
    }
    /// En aléatoire, la liste montre l'ordre de lecture.
    private var displayed: [Track] { player.shuffled(shown) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                PageTitle(title, size: 14)
                Spacer()
                if library.importing > 0 {
                    ProgressView().controlSize(.small)
                    Text("Analyse de \(library.importing) fichier(s)").foregroundStyle(Theme.muted)
                } else {
                    Text("\(tracks.count) morceaux · glisse des fichiers ou un dossier ici").foregroundStyle(Theme.muted)
                }
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)

            if tracks.isEmpty {
                EmptyState(text: playlistID == nil
                           ? "Glisse tes fichiers ou dossiers audio ici, ou fais Cmd + O."
                           : "Playlist vide. Clic droit sur un morceau > Ajouter à la playlist, ou glisse-le sur son nom.")
            } else {
                Table(displayed, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("Artiste - Titre", value: \.name) { t in
                        Text(t.name).fontWeight(.medium).lineLimit(1)
                            .foregroundStyle(player.now?.trackID == t.id ? Theme.yellow : .primary)
                            .draggable(t.id.uuidString)
                    }
                    TableColumn("Format", value: \.format) { t in Text(t.format).font(.caption).foregroundStyle(.secondary) }
                        .width(56)
                    TableColumn("Durée", value: \.duration) { t in
                        Text(t.durationText).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .width(60)
                }
                .onChange(of: sortOrder) { _ in
                    sorted = true
                    if player.shuffle { player.toggleShuffle() }   // trier une colonne = revenir à l'ordre
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    menu(for: ids)
                } primaryAction: { ids in
                    if let id = ids.first, let t = tracks.first(where: { $0.id == id }) {
                        player.play(tracks: shown, start: t)
                    }
                }
                .scrollContentBackground(.hidden)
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
            Image(systemName: "waveform").font(.system(size: 44)).foregroundStyle(Theme.red)
            Text(text).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            Button("AJOUTER") { Library.shared.openPanel() }
                .buttonStyle(HardwareKeyStyle(width: 110, height: 40))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct VideosView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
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
