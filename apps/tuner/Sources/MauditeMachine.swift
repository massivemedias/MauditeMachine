import SwiftUI
import AppKit
import WebKit

/// Une sortie de Maudite Machine (track ou mixtape), lue dans Resources/mm-releases.json
/// (même source que les pages /tracks/ et /mixtapes/ du site : src/v2/data/discography.json et mixtapes.json).
struct MMRelease: Identifiable, Codable, Hashable {
    var id: String
    var kind: String          // "track" ou "mixtape"
    var title: String
    var meta: String          // "Original", "Limbos LP", "Remix", "Mixtape 39"
    var year: Int
    var soundcloud: String?
    var bandcamp: String?
    var cover: String?        // Resources/mm/<cover>.jpg
    var duration: String?     // mixtapes : "1:29:33"
    var isMixtape: Bool { kind == "mixtape" }
}

/// La playlist MAUDITE MACHINE : tracks sorties + mixtapes. Joue le fichier local s'il est dans Tuner,
/// sinon SoundCloud (Bandcamp pour les deux morceaux absents de SoundCloud), et enchaîne elle-même les morceaux.
@MainActor
final class MMCatalog: ObservableObject {
    static let shared = MMCatalog()

    let tracks: [MMRelease]
    let mixtapes: [MMRelease]
    /// Sortie en cours (surlignée dans la liste), nil quand la playlist ne joue pas.
    @Published private(set) var currentID: String?
    private(set) var active = false
    private var queue: [MMRelease] = []
    private var index = 0
    /// Onglet web qui joue la sortie en cours (nil = fichier local).
    private var webService: WebService?
    private var expectedPath = ""
    private var sawExpected = false
    private var nearEnd = false
    private var startedAt = Date.distantPast
    private var autoplayGen = 0
    private var coverCache: [String: NSImage] = [:]

    private init() {
        struct File: Codable { var tracks: [MMRelease]; var mixtapes: [MMRelease] }
        if let u = Bundle.main.url(forResource: "mm-releases", withExtension: "json"),
           let d = try? Data(contentsOf: u), let f = try? JSONDecoder().decode(File.self, from: d) {
            tracks = f.tracks; mixtapes = f.mixtapes
        } else { tracks = []; mixtapes = [] }
    }

    func cover(_ r: MMRelease) -> NSImage? {
        guard let c = r.cover else { return nil }
        if let im = coverCache[c] { return im }
        guard let u = Bundle.main.url(forResource: c, withExtension: "jpg", subdirectory: "mm"),
              let im = NSImage(contentsOf: u) else { return nil }
        coverCache[c] = im
        return im
    }

    // MARK: Fichier local

    private static func norm(_ s: String) -> String {
        cleanMix(s).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    private var localCache: [String: UUID] = [:]
    private var localCacheCount = -1

    /// Le morceau de la bibliothèque qui correspond à la sortie ("Maudite Machine - Voodoo", "Mixtape 39"...).
    /// Calculé une seule fois par état de la bibliothèque (la liste reste fluide).
    func local(_ r: MMRelease) -> Track? {
        let lib = Library.shared
        if lib.tracks.count != localCacheCount { rebuildLocal() }
        guard let id = localCache[r.id] else { return nil }
        return lib.track(id)
    }

    private func rebuildLocal() {
        let lib = Library.shared
        localCacheCount = lib.tracks.count
        localCache = [:]
        let mm = "mauditemachine"
        // une seule passe : les morceaux de Maudite Machine de la bibliothèque, noms déjà normalisés
        let mine: [(t: Track, title: String, name: String)] = lib.audioTracks.compactMap { (t: Track) -> (t: Track, title: String, name: String)? in
            let name = MMCatalog.norm(t.name)
            guard name.contains(mm) || MMCatalog.norm(t.artist).contains(mm) else { return nil }
            return (t, MMCatalog.norm(t.title), name)
        }
        guard !mine.isEmpty else { return }
        for r in tracks {
            let want = MMCatalog.norm(r.title)
            guard !want.isEmpty else { continue }
            if let m = mine.first(where: { $0.title == want || $0.name == mm + want || $0.title == mm + want }) {
                localCache[r.id] = m.t.id
            }
        }
        for r in mixtapes {
            let num = r.meta.filter(\.isNumber)
            if let m = mine.first(where: { $0.t.duration > 1200 &&
                ($0.name.contains("mixtape" + num) || $0.name.contains("mixtape0" + num) || $0.name.contains(MMCatalog.norm(r.title))) }) {
                localCache[r.id] = m.t.id
            }
        }
    }

    // MARK: Lecture

    func play(_ r: MMRelease, in list: [MMRelease]) {
        queue = list
        index = list.firstIndex(of: r) ?? 0
        if Player.shared.shuffle {
            var rest = list; rest.removeAll { $0 == r }; rest.shuffle()
            queue = [r] + rest; index = 0
        }
        active = true
        playCurrent()
    }

    private func playCurrent() {
        guard queue.indices.contains(index) else { release(); return }
        let r = queue[index]
        currentID = r.id
        nearEnd = false; sawExpected = false; startedAt = Date()
        if let t = local(r) {
            webService = nil
            Player.shared.playFromMM(t)
            return
        }
        let s: WebService, link: String
        if let sc = r.soundcloud, !sc.isEmpty { s = .soundcloud; link = sc }
        else if let bc = r.bandcamp, !bc.isEmpty { s = .bandcamp; link = bc }
        else { next(); return }
        guard let url = URL(string: link) else { next(); return }
        webService = s
        expectedPath = url.path.lowercased()
        Player.shared.stopLocalForWeb()
        autoplayGen += 1
        WebStore.shared.openAndPlay(url, in: s, gen: autoplayGen) { [weak self] g in self?.autoplayGen == g && self?.sawExpected == false }
    }

    func next() {
        guard active, !queue.isEmpty else { return }
        index = index + 1 < queue.count ? index + 1 : 0
        playCurrent()
    }

    func previous() {
        guard active, !queue.isEmpty else { return }
        index = index > 0 ? index - 1 : queue.count - 1
        playCurrent()
    }

    /// Autre chose lancé ailleurs dans Tuner : la playlist rend la main.
    func release() {
        active = false
        webService = nil
        autoplayGen += 1
        if currentID != nil { currentID = nil }
    }

    /// Fin du morceau web : on le rejoue en mode "répéter le morceau", sinon on passe au suivant.
    private func ended() {
        if Player.shared.repeatMode == .one { playCurrent() } else { next() }
    }

    /// Chaque lecture d'un onglet web : repère la fin du morceau, ou SoundCloud qui enchaîne autre chose.
    func webTick(_ w: WebNow) {
        guard active else { return }
        // juste après un changement de morceau, l'ancienne source peut encore se dire « en lecture »
        if Date().timeIntervalSince(startedAt) < 3, w.service != webService { return }
        guard let s = webService else {
            if w.playing { release() }   // un site démarre pendant un fichier local de la playlist
            return
        }
        if w.service != s { if w.playing { release() }; return }
        let path = (URL(string: w.link, relativeTo: URL(string: "https://soundcloud.com"))?.path ?? "").lowercased()
        // le premier son qui démarre après le chargement est le nôtre (même si SoundCloud a redirigé l'adresse)
        if s == .soundcloud, !sawExpected, w.playing, !path.isEmpty, Date().timeIntervalSince(startedAt) > 2.5 { expectedPath = path }
        let isExpected: Bool
        if s == .soundcloud { isExpected = !path.isEmpty && path == expectedPath }
        else { isExpected = w.playing || sawExpected }   // Bandcamp : la page chargée est la bonne
        if isExpected {
            if w.playing { sawExpected = true }
            if w.playing, w.duration > 0 { nearEnd = w.time >= w.duration - 5 }
            // fin : arrêté au bout, ou revenu à zéro juste après la fin (Bandcamp)
            if sawExpected, !w.playing, w.duration > 0, w.time >= w.duration - 1.5 || (nearEnd && w.time < 2) {
                nearEnd = false; ended()
            }
        } else if sawExpected, s == .soundcloud, !path.isEmpty {
            // SoundCloud est passé au morceau suivant de sa propre file : on reprend la nôtre
            if nearEnd { ended() } else { release() }
        } else if !sawExpected, Date().timeIntervalSince(startedAt) > 25 {
            next()   // lien mort ou lecture refusée : on saute
        }
    }
}

extension WebStore {
    /// Charge la page d'une sortie dans l'onglet du site et clique sa touche lecture dès qu'elle est là.
    func openAndPlay(_ url: URL, in s: WebService, gen: Int, stillWanted: @escaping @MainActor (Int) -> Bool) {
        let v = view(for: s)
        if v.superview == nil, v.frame.width < 10 { v.frame = NSRect(x: 0, y: 0, width: 1280, height: 820) }
        v.load(URLRequest(url: url))
        let js: String
        switch s {
        case .soundcloud: js = """
            (function(){
              var b = document.querySelector('.fullHero__foreground .playButton, .soundTitle__playButton .sc-button-play, .listenEngagement .sc-button-play');
              if (!b) return 'wait';
              if (b.classList.contains('playing') || b.classList.contains('sc-button-pause')) return 'ok';
              b.click(); return 'clicked';
            })();
            """
        default: js = """
            (function(){
              var b = document.querySelector('.inline_player .playbutton, .playbutton');
              if (!b) return 'wait';
              if (b.classList.contains('playing')) return 'ok';
              b.click(); return 'clicked';
            })();
            """
        }
        Task { @MainActor in
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard stillWanted(gen) else { return }
                let r = try? await v.evaluateJavaScript(js) as? String
                if r == "ok" { return }
                if r == "clicked" { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            }
        }
    }
}

// MARK: Vue

struct MauditeMachineView: View {
    @ObservedObject private var mm = MMCatalog.shared
    @EnvironmentObject var player: Player
    @EnvironmentObject var library: Library
    @Binding var search: String
    @State private var selection = Set<String>()

    private func filtered(_ l: [MMRelease]) -> [MMRelease] {
        guard !search.isEmpty else { return l }
        return l.filter { $0.title.localizedCaseInsensitiveContains(search) || $0.meta.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        let tracks = filtered(mm.tracks), mixes = filtered(mm.mixtapes)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                PageTitle("Maudite Machine", size: 14)
                Spacer()
                Text("\(mm.tracks.count) tracks · \(mm.mixtapes.count) mixtapes").foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 10)
            List(selection: $selection) {
                if !tracks.isEmpty {
                    SwiftUI.Section { rows(tracks) } header: { PageTitle("Tracks", size: 11).foregroundStyle(Theme.muted) }
                }
                if !mixes.isEmpty {
                    SwiftUI.Section { rows(mixes) } header: { PageTitle("Mixtapes", size: 11).foregroundStyle(Theme.muted) }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: String.self) { ids in
                menu(ids)
            } primaryAction: { ids in
                if let id = ids.first { play(id) }
            }
        }
    }

    @ViewBuilder private func rows(_ list: [MMRelease]) -> some View {
        ForEach(list) { r in
            MMRow(release: r, cover: mm.cover(r), local: mm.local(r),
                  playing: mm.currentID == r.id)
                .tag(r.id)
        }
    }

    private func find(_ id: String) -> (MMRelease, [MMRelease])? {
        if let r = mm.tracks.first(where: { $0.id == id }) { return (r, filtered(mm.tracks)) }
        if let r = mm.mixtapes.first(where: { $0.id == id }) { return (r, filtered(mm.mixtapes)) }
        return nil
    }

    private func play(_ id: String) {
        guard let f = find(id) else { return }
        mm.play(f.0, in: f.1)
    }

    @ViewBuilder private func menu(_ ids: Set<String>) -> some View {
        if let id = ids.first, let r = find(id)?.0 {
            Button("Lire") { play(id) }
            if let s = r.soundcloud, let u = URL(string: s) {
                Button("Ouvrir sur SoundCloud") { NSWorkspace.shared.open(u) }
            }
            if let b = r.bandcamp, let u = URL(string: b) {
                Button("Ouvrir sur Bandcamp") { NSWorkspace.shared.open(u) }
            }
            if let t = mm.local(r) {
                Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([t.url]) }
            }
        }
    }
}

struct MMRow: View {
    let release: MMRelease
    let cover: NSImage?
    let local: Track?
    let playing: Bool

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let c = cover { Image(nsImage: c).resizable().interpolation(.high).aspectRatio(contentMode: .fill) }
                else { Theme.card }
            }
            .frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 3))
            VStack(alignment: .leading, spacing: 1) {
                Text(release.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    .foregroundStyle(playing ? Theme.yellow : Color.primary)
                Text("\(release.meta) · \(String(release.year))").font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 12)
            source
            Text(local?.durationText ?? release.duration ?? "").font(.system(size: 12)).monospacedDigit()
                .foregroundStyle(Theme.muted).frame(width: 60, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    /// D'où vient le son : fichier du Mac, SoundCloud ou Bandcamp.
    @ViewBuilder private var source: some View {
        if local != nil {
            FAIcon(glyph: .music, size: 11).help("Fichier sur ce Mac")
        } else if release.soundcloud != nil {
            FAIcon(glyph: .soundcloud, size: 12).help("Joué depuis SoundCloud")
        } else {
            FAIcon(glyph: .bandcamp, size: 12).help("Joué depuis Bandcamp")
        }
    }
}

/// Entrée MAUDITE MACHINE de la barre de gauche : le logo M dans la couleur d'accent.
struct MMSideLabel: View {
    @EnvironmentObject var appearance: Appearance
    var body: some View {
        Label {
            Text("Maudite Machine")
        } icon: {
            Asset.image("mm-mark").renderingMode(.template).resizable().interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(appearance.accent)
                .frame(width: 15, height: 13)
                .frame(width: 22, alignment: .center)
        }
    }
}
