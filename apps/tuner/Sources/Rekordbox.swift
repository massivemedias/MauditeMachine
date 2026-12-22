import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Données

/// Un morceau des playlists Rekordbox, avec les infos d'analyse de Rekordbox (BPM, tonalité).
struct RBTrack: Codable, Hashable {
    var path: String?          // chemin relatif au dossier Rekordbox (ex. "Indie Dance/Artiste - Titre.aiff")
    var orig: String           // chemin d'origine dans Rekordbox
    var title: String
    var artist: String
    var bpm: Double = 0
    var key: String = ""
    var genre: String = ""
    var duration: Double = 0
    var rating: Int = 0
    var comment: String = ""
    var year: Int = 0
    var album: String = ""
    var label: String = ""
    var cues: [RBCue]? = nil
    /// La grille de Rekordbox (fichier ANLZ) : [premier temps en s, BPM exact, numéro de ce temps dans la mesure 1-4]
    var grid: [Double]? = nil

    var fileName: String { ((path ?? orig) as NSString).lastPathComponent }
    var format: String { (fileName as NSString).pathExtension.uppercased() }
    var name: String {
        let a = artist.trimmingCharacters(in: .whitespaces)
        // "1 CC Artiste - Titre", "2 mm ..." : numéro et repère de Mika devant le titre, jamais affichés
        var t = cleanMix(title)
        if let r = t.range(of: #"^\s*\d+\s+[A-Za-z]{1,3}\s+(?=.+ - )"#, options: .regularExpression) { t.removeSubrange(r) }
        if a.isEmpty || t.lowercased().hasPrefix(a.lowercased() + " - ") { return t.isEmpty ? cleanMix((fileName as NSString).deletingPathExtension) : t }
        return "\(a) - \(t)"
    }
}

/// Hot cue (num 0 à 7 = A à H) ou mémoire (num -1), en secondes ; end = boucle.
struct RBCue: Codable, Hashable {
    var t: Double
    var num: Int
    var end: Double? = nil
    var name: String? = nil
}

struct RBPlaylist: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var tracks: [String]       // clés de RBData.tracks, dans l'ordre
}

struct RBData: Codable {
    var version = 1
    var source = ""
    var tracks: [String: RBTrack] = [:]
    var playlists: [RBPlaylist] = []
}

/// Une ligne de playlist : le morceau Rekordbox et le fichier retrouvé sur le Mac (nil = introuvable).
struct RBRow: Identifiable, Hashable {
    let id: String             // position + clé, une même piste peut revenir deux fois
    let key: String
    let number: Int
    let info: RBTrack
    let file: String?
}

// MARK: - Retrouver un fichier

/// Cherche le fichier d'un morceau Rekordbox ; sans état partagé, donc utilisable hors du fil principal.
struct RBLocator {
    let root: String?
    let byName: [String: [String]]
    let byStem: [String: [String]]
    let libStems: [String: String]

    /// Le fichier sur ce Mac : chemin relatif, ancien chemin, puis même nom de fichier (dossier Rekordbox, puis bibliothèque de Tuner).
    func resolve(_ t: RBTrack) -> String? {
        let fm = FileManager.default
        if let r = root, let rel = t.path {
            let p = (r as NSString).appendingPathComponent(rel)
            if fm.fileExists(atPath: p) { return p }
        }
        if fm.fileExists(atPath: t.orig) { return t.orig }
        // même chemin sous le dossier personnel de ce Mac (/Users/mauditemachine -> /Users/mika)
        let parts = t.orig.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count > 2, parts[0] == "Users" {
            let p = (NSHomeDirectory() as NSString).appendingPathComponent(parts.dropFirst(2).joined(separator: "/"))
            if fm.fileExists(atPath: p) { return p }
        }
        let genre = RekordboxStore.norm(((t.orig as NSString).deletingLastPathComponent as NSString).lastPathComponent)
        func pick(_ c: [String]) -> String? {
            c.first { RekordboxStore.norm(($0 as NSString).deletingLastPathComponent).hasSuffix("/" + genre) } ?? c.first
        }
        if let c = byName[RekordboxStore.norm(t.fileName)], let p = pick(c) { return p }
        if let c = byStem[RekordboxStore.stem(t.fileName)], let p = pick(c) { return p }
        // nom refait à partir de "Artiste - Titre" de Rekordbox
        if !t.artist.isEmpty, let c = byStem[RekordboxStore.stem(t.artist + " - " + t.title + ".x")], let p = pick(c) { return p }
        let st = RekordboxStore.stem(t.fileName)
        return libStems[st]
    }
}

// MARK: - Magasin

@MainActor
final class RekordboxStore: ObservableObject {
    static let shared = RekordboxStore()

    @Published var data = RBData() { didSet { infoIndexCount = -1; generation &+= 1 } }
    /// Change à chaque modification de la collection : clé des caches de listes.
    private(set) var generation = 0
    @Published var root: String?               // dossier Rekordbox de Mika (Google Drive)
    @Published var indexed = 0                 // fichiers trouvés dans ce dossier
    @Published var expanded = true

    private var byName: [String: [String]] = [:]   // nom de fichier normalisé -> chemins absolus
    private var byStem: [String: [String]] = [:]
    private var cache: [String: String] = [:]      // clé du morceau -> fichier retrouvé ("" = introuvable)
    private var infoIndex: [String: RBTrack] = [:]   // nom de fichier normalisé -> infos Rekordbox
    private var infoIndexCount = -1

    private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tuner", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("rekordbox.json")
    }()

    init() {
        expanded = UserDefaults.standard.object(forKey: "rbExpanded") as? Bool ?? true
        // dossier choisi, sinon celui trouvé la dernière fois ; vérifié ensuite en tâche de fond
        root = UserDefaults.standard.string(forKey: "rbRoot") ?? UserDefaults.standard.string(forKey: "rbRootFound")
        if let d = try? Data(contentsOf: fileURL), let rb = try? JSONDecoder().decode(RBData.self, from: d) {
            data = rb
        }
        loadSeed()
    }

    /// Tuner-Rekordbox.json (Google Drive), lu et comparé hors du fil principal : Drive peut mettre des secondes
    /// à répondre, et l'app restait figée au lancement. Ensuite, inventaire du dossier (rescan).
    private func loadSeed() {
        let local = data
        Task.detached(priority: .userInitiated) {
            let root = UserDefaults.standard.string(forKey: "rbRoot") ?? RekordboxStore.findRoot()
            var seed: RBData?
            var grids: [String: [Double]] = [:]
            var moved: [String: (orig: String, path: String?)] = [:]
            if let r = root, let d = try? Data(contentsOf: URL(fileURLWithPath: r).appendingPathComponent("Tuner-Rekordbox.json")) {
                seed = try? JSONDecoder().decode(RBData.self, from: d)
            }
            if let rb = seed, !local.playlists.isEmpty {
                let fm = FileManager.default
                for (k, t) in rb.tracks {
                    guard let cur = local.tracks[k] else { continue }
                    // grilles de Rekordbox ajoutées depuis : on les reprend
                    if cur.grid == nil, let g = t.grid { grids[k] = g }
                    // morceaux retrouvés depuis : on reprend leur chemin, sans toucher aux playlists
                    if cur.orig != t.orig || cur.path != t.path, t.path != nil || fm.fileExists(atPath: t.orig),
                       cur.path == nil || !fm.fileExists(atPath: cur.orig) {
                        moved[k] = (t.orig, t.path)
                    }
                }
            }
            let rb = seed, g = grids, m = moved
            await MainActor.run {
                if self.root != root { self.root = root }
                if let root { UserDefaults.standard.set(root, forKey: "rbRootFound") }
                if let rb, self.data.playlists.isEmpty {
                    // première fois : les playlists reconstruites depuis la sauvegarde Rekordbox
                    self.data = rb; self.save()
                } else if !g.isEmpty || !m.isEmpty {
                    var d = self.data
                    for (k, x) in g { d.tracks[k]?.grid = x }
                    for (k, x) in m { d.tracks[k]?.orig = x.orig; d.tracks[k]?.path = x.path; self.cache[k] = nil }
                    self.data = d; self.save()
                }
                self.rescan()
            }
        }
    }

    /// Le dossier "Maudite Machine/Rekordbox" dans Google Drive, quel que soit le compte du Mac.
    nonisolated static func findRoot() -> String? {
        let fm = FileManager.default
        let cloud = (NSHomeDirectory() as NSString).appendingPathComponent("Library/CloudStorage")
        let drives = ((try? fm.contentsOfDirectory(atPath: cloud)) ?? []).filter { $0.hasPrefix("GoogleDrive") }
        for d in drives {
            for sub in ["My Drive/Maudite Machine/Rekordbox", "Mon disque/Maudite Machine/Rekordbox"] {
                let p = (cloud as NSString).appendingPathComponent(d + "/" + sub)
                if fm.fileExists(atPath: p) { return p }
            }
        }
        return nil
    }

    func chooseRoot() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false
        p.prompt = "Choisir"
        p.message = "Le dossier où sont rangés les morceaux Rekordbox"
        if let r = root { p.directoryURL = URL(fileURLWithPath: r) }
        guard p.runModal() == .OK, let u = p.url else { return }
        root = u.path
        UserDefaults.standard.set(u.path, forKey: "rbRoot")
        rescan()
    }

    func toggleExpanded() {
        expanded.toggle()
        UserDefaults.standard.set(expanded, forKey: "rbExpanded")
    }

    func save() {
        let d = data, url = fileURL
        DispatchQueue.global(qos: .utility).async {
            if let j = try? JSONEncoder().encode(d) { try? j.write(to: url, options: .atomic) }
        }
    }

    // MARK: Retrouver les fichiers

    nonisolated static func norm(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
    nonisolated static func stem(_ s: String) -> String {
        var base = ((s as NSString).lastPathComponent as NSString).deletingPathExtension
        // "(Original Mix)", "(Extended Mix)", "(Original)" : souvent retirés du nom de fichier après coup
        for suffix in ["original mix", "extended mix", "original", "extended", "radio edit"] {
            for (o, c) in [("(", ")"), ("[", "]")] {
                if let r = base.range(of: o + suffix + c, options: [.caseInsensitive, .diacriticInsensitive]) { base.removeSubrange(r) }
            }
        }
        let folded = base.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII })
    }

    /// Vrai quand chaque morceau Rekordbox a été cherché sur le Mac (fait en tâche de fond).
    private(set) var ready = false
    private var libStems: [String: String] = [:]   // nom normalisé -> fichier de la bibliothèque de Tuner
    private var libCount = -1

    /// Liste les fichiers audio du dossier Rekordbox (sans les lire : rien n'est téléchargé de Drive),
    /// puis retrouve d'avance chaque morceau : avant, cette recherche figeait l'app quelques secondes après le lancement.
    func rescan() {
        let r = root
        ready = false
        Task.detached(priority: .utility) {
            let (n, s, count) = r.map { RekordboxStore.scan($0) } ?? ([:], [:], 0)
            let (tracks, paths) = await MainActor.run { (self.data.tracks, Library.shared.tracks.map(\.path)) }
            let stems = RekordboxStore.stems(paths)
            let finder = RBLocator(root: r, byName: n, byStem: s, libStems: stems)
            var c: [String: String] = [:]
            for (k, t) in tracks { c[k] = finder.resolve(t) ?? "" }
            let found = c
            await MainActor.run {
                guard self.root == r else { return }      // dossier changé entre-temps : l'autre passage prend le relais
                self.byName = n; self.byStem = s; self.indexed = count
                self.libStems = stems; self.libCount = paths.count
                // un fichier retrouvé entre-temps (Spotlight) est gardé
                self.cache = found.merging(self.cache) { new, old in new.isEmpty ? old : new }
                self.ready = true
                self.objectWillChange.send()
            }
        }
    }

    nonisolated static func stems(_ paths: [String]) -> [String: String] {
        var m: [String: String] = [:]
        for p in paths { let k = stem(p); if m[k] == nil { m[k] = p } }
        return m
    }

    nonisolated static func scan(_ r: String) -> ([String: [String]], [String: [String]], Int) {
        var n: [String: [String]] = [:], s: [String: [String]] = [:], count = 0
        guard let en = FileManager.default.enumerator(at: URL(fileURLWithPath: r), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return (n, s, 0) }
        while let u = en.nextObject() as? URL {
            if u.lastPathComponent == "RekordBox Backup" { en.skipDescendants(); continue }
            guard audioExtensions.contains(u.pathExtension.lowercased()) else { continue }
            n[norm(u.lastPathComponent), default: []].append(u.path)
            s[stem(u.lastPathComponent), default: []].append(u.path)
            count += 1
        }
        return (n, s, count)
    }

    private func resolve(_ t: RBTrack) -> String? {
        let lib = Library.shared.tracks
        if libCount != lib.count { libStems = Self.stems(lib.map(\.path)); libCount = lib.count }
        return RBLocator(root: root, byName: byName, byStem: byStem, libStems: libStems).resolve(t)
    }

    func rows(_ p: RBPlaylist) -> [RBRow] {
        p.tracks.enumerated().compactMap { i, k in
            guard let t = data.tracks[k] else { return nil }
            let f: String?
            if let c = cache[k] { f = c.isEmpty ? nil : c } else { f = resolve(t); cache[k] = f ?? "" }
            return RBRow(id: "\(i):\(k)", key: k, number: i + 1, info: t, file: f)
        }
    }

    /// Les infos Rekordbox d'un fichier de la bibliothèque (par son nom de fichier), pour les colonnes des listes.
    func info(forPath path: String) -> RBTrack? {
        if infoIndexCount != data.tracks.count {
            var m: [String: RBTrack] = [:]
            for t in data.tracks.values {
                let n = Self.norm(t.fileName)
                // en double : on garde celui qui a le plus d'infos
                if let old = m[n], old.bpm > 0, !old.genre.isEmpty { continue }
                m[n] = t
            }
            infoIndex = m
            infoIndexCount = data.tracks.count
        }
        return infoIndex[Self.norm((path as NSString).lastPathComponent)]
    }

    /// Note (0 à 5 étoiles) donnée dans les listes de Tuner : reprise dans l'export Rekordbox.
    func setRating(forPath path: String, _ r: Int) {
        let n = Self.norm((path as NSString).lastPathComponent)
        var changed = false
        for (k, t) in data.tracks where Self.norm(t.fileName) == n && t.rating != r {
            data.tracks[k]?.rating = r; changed = true
        }
        if changed {
            infoIndex[n]?.rating = r     // l'index reste valable : pas de reconstruction de toute la collection
            save()
        }
    }

    /// Les cues Rekordbox d'un fichier (par son nom), vide si ce n'est pas un morceau Rekordbox.
    func cues(forPath path: String) -> [RBCue] {
        let n = Self.norm((path as NSString).lastPathComponent)
        let cands = data.tracks.filter { Self.norm($0.value.fileName) == n && !($0.value.cues ?? []).isEmpty }
        if cands.count <= 1 { return cands.first?.value.cues ?? [] }
        return (cands.first { resolve($0.value) == path } ?? cands.first!).value.cues ?? []
    }

    /// La grille Rekordbox d'un fichier (temps 1 réel, même si le premier temps de Rekordbox est un 2, 3 ou 4).
    func grid(forPath path: String) -> BeatGrid? {
        let n = Self.norm((path as NSString).lastPathComponent)
        let cands = data.tracks.filter { $0.value.grid != nil && Self.norm($0.value.fileName) == n }
        guard let pick = cands.count <= 1 ? cands.first : (cands.first { resolve($0.value) == path } ?? cands.first),
              let g = pick.value.grid, g.count >= 2, g[1] > 0 else { return nil }
        let beat = 60 / g[1], num = g.count > 2 ? Int(g[2]) : 1
        return BeatGrid(bpm: g[1], first: g[0] + Double((5 - num) % 4) * beat, rekordbox: true)
    }

    // MARK: Retrouver les introuvables partout sur le Mac (Spotlight)

    @Published var searching = false
    private var searched = Set<String>()

    /// Cherche avec Spotlight chaque morceau d'une playlist encore introuvable, et retient le chemin trouvé.
    func findMissing() {
        guard !searching else { return }
        let used = Set(data.playlists.flatMap(\.tracks))
        let todo = used.compactMap { k -> (String, RBTrack)? in
            guard !searched.contains(k), let t = data.tracks[k], rows(for: k, t) == nil else { return nil }
            return (k, t)
        }
        guard !todo.isEmpty else { return }
        searching = true
        Task.detached(priority: .utility) {
            var found: [String: String] = [:]
            for (k, t) in todo {
                if let p = RekordboxStore.spotlight(t) { found[k] = p }
            }
            await MainActor.run {
                for (k, _) in todo { self.searched.insert(k) }
                for (k, p) in found { self.data.tracks[k]?.orig = p; self.cache[k] = p }
                self.searching = false
                if !found.isEmpty { self.save() }
                self.objectWillChange.send()
            }
        }
    }

    private func rows(for k: String, _ t: RBTrack) -> String? {
        if let c = cache[k] { return c.isEmpty ? nil : c }
        let f = resolve(t); cache[k] = f ?? ""; return f
    }

    /// mdfind -name sur le titre, puis on garde le fichier audio dont le nom colle le mieux.
    nonisolated static func spotlight(_ t: RBTrack) -> String? {
        let fileStem = stem(t.fileName)
        var queries = [(t.fileName as NSString).deletingPathExtension]
        let title = t.title.trimmingCharacters(in: .whitespaces)
        if !title.isEmpty { queries.append(title) }
        var best: (score: Int, path: String)?
        for q in queries {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
            p.arguments = ["-name", q]
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { continue }
            let out = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            for line in (String(data: out, encoding: .utf8) ?? "").split(separator: "\n").map(String.init) {
                let ext = (line as NSString).pathExtension.lowercased()
                guard audioExtensions.contains(ext), !line.contains("/.Trash/"), !line.contains("RekordBox Backup") else { continue }
                let st = stem(line)
                var score = 0
                if st == fileStem { score = 100 }
                else if !title.isEmpty, st.contains(stem(title)) {
                    score = 40
                    if !t.artist.isEmpty, st.contains(stem(t.artist)) { score += 20 }
                    if line.contains("/Bounce/") { score += 5 }
                } else { continue }
                if ext == (t.fileName as NSString).pathExtension.lowercased() { score += 10 }
                if best == nil || score > best!.score { best = (score, line) }
            }
            if let b = best, b.score >= 100 { break }
        }
        return best.map(\.path)
    }

    func playlist(_ id: String) -> RBPlaylist? { data.playlists.first { $0.id == id } }

    // MARK: Modifier

    @discardableResult
    func newPlaylist(_ name: String) -> RBPlaylist {
        let p = RBPlaylist(id: UUID().uuidString, name: name.isEmpty ? "Nouvelle playlist" : name, tracks: [])
        data.playlists.insert(p, at: 0); save(); return p
    }
    func rename(_ id: String, _ name: String) {
        guard let i = data.playlists.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        data.playlists[i].name = name; save()
    }
    func delete(_ id: String) { data.playlists.removeAll { $0.id == id }; save() }
    func remove(rows: Set<String>, from id: String) {
        guard let i = data.playlists.firstIndex(where: { $0.id == id }) else { return }
        let positions = Set(rows.compactMap { Int($0.split(separator: ":").first ?? "") })
        data.playlists[i].tracks = data.playlists[i].tracks.enumerated().filter { !positions.contains($0.offset) }.map(\.element)
        save()
    }
    func move(_ id: String, from: IndexSet, to: Int) {
        guard let i = data.playlists.firstIndex(where: { $0.id == id }) else { return }
        data.playlists[i].tracks.move(fromOffsets: from, toOffset: to); save()
    }
    /// Ajoute des morceaux de Tuner (glissés ou par le menu) à une playlist Rekordbox.
    func add(libraryTracks ids: [UUID], to id: String) {
        guard let i = data.playlists.firstIndex(where: { $0.id == id }) else { return }
        for tid in ids {
            guard let t = Library.shared.track(tid) else { continue }
            let key = existingKey(for: t.path) ?? {
                let k = "t-" + t.id.uuidString
                var rel: String?
                if let r = root, t.path.hasPrefix(r + "/") { rel = String(t.path.dropFirst(r.count + 1)) }
                data.tracks[k] = RBTrack(path: rel, orig: t.path, title: t.title, artist: t.artist, duration: t.duration)
                return k
            }()
            data.playlists[i].tracks.append(key)
        }
        save()
    }
    private func existingKey(for path: String) -> String? {
        let n = Self.norm((path as NSString).lastPathComponent)
        return data.tracks.first { Self.norm($0.value.fileName) == n && resolve($0.value) == path }?.key
    }

    /// Les morceaux de la playlist dans la bibliothèque de Tuner (créés au besoin, analysés quand on les écoute).
    func libraryTracks(_ rows: [RBRow]) -> [Track] {
        Library.shared.ensureTracks(rows.compactMap { r in
            r.file.map { (path: $0, title: r.info.title, artist: r.info.artist, duration: r.info.duration) }
        })
    }

    // MARK: Importer un export XML de Rekordbox (Fichier > Exporter la collection au format xml)

    func importXMLPanel() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.xml, .json]
        p.prompt = "Importer"
        p.message = "rekordbox.xml (Fichier > Exporter la collection) ou Tuner-Rekordbox.json"
        guard p.runModal() == .OK, let u = p.url, let d = try? Data(contentsOf: u) else { return }
        if u.pathExtension.lowercased() == "json", let rb = try? JSONDecoder().decode(RBData.self, from: d) {
            merge(rb)
        } else if let rb = RekordboxXML.parse(d, root: root) {
            merge(rb)
        }
    }

    /// Remplace les playlists du même nom, garde celles créées dans Tuner.
    private func merge(_ rb: RBData) {
        for (k, v) in rb.tracks { data.tracks[k] = v }
        let names = Set(rb.playlists.map { $0.name })
        data.playlists.removeAll { names.contains($0.name) }
        data.playlists.append(contentsOf: rb.playlists)
        save()
    }
}


// MARK: - Lecture d'un rekordbox.xml

enum RekordboxXML {
    static func parse(_ d: Data, root: String?) -> RBData? {
        let h = Handler(root: root)
        let p = XMLParser(data: d)
        p.delegate = h
        guard p.parse() else { return nil }
        var out = RBData(); out.source = "rekordbox.xml"
        out.tracks = h.tracks
        out.playlists = h.playlists
        return out
    }

    final class Handler: NSObject, XMLParserDelegate {
        let root: String?
        var tracks: [String: RBTrack] = [:]
        var playlists: [RBPlaylist] = []
        var inCollection = false
        var current: RBPlaylist?
        init(root: String?) { self.root = root }

        func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            switch el {
            case "COLLECTION": inCollection = true
            case "TRACK" where inCollection:
                guard let id = a["TrackID"], let loc = a["Location"],
                      let path = URL(string: loc)?.path.removingPercentEncoding ?? URL(string: loc)?.path else { return }
                var rel: String?
                if let r = root, path.hasPrefix(r + "/") { rel = String(path.dropFirst(r.count + 1)) }
                else {
                    // dossier de genre : "…/Rekordbox/Indie Dance/x.aiff" -> "Indie Dance/x.aiff"
                    let parts = path.split(separator: "/").map(String.init)
                    if let i = parts.lastIndex(where: { $0.lowercased() == "rekordbox" }), i < parts.count - 1 {
                        rel = parts[(i + 1)...].joined(separator: "/")
                    }
                }
                tracks["x" + id] = RBTrack(path: rel, orig: path, title: a["Name"] ?? "", artist: a["Artist"] ?? "",
                                           bpm: Double(a["AverageBpm"] ?? "") ?? 0, key: a["Tonality"] ?? "",
                                           genre: a["Genre"] ?? "", duration: Double(a["TotalTime"] ?? "") ?? 0,
                                           rating: (Int(a["Rating"] ?? "") ?? 0) / 51, comment: a["Comments"] ?? "",
                                           year: Int(a["Year"] ?? "") ?? 0, album: a["Album"] ?? "", label: a["Label"] ?? "")
            case "NODE" where a["Type"] == "1":
                current = RBPlaylist(id: "x" + UUID().uuidString, name: a["Name"] ?? "Playlist", tracks: [])
            case "TRACK" where current != nil:
                if let k = a["Key"] { current?.tracks.append("x" + k) }
            default: break
            }
        }
        func parser(_ parser: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName: String?) {
            if el == "COLLECTION" { inCollection = false }
            if el == "NODE", let c = current {
                if !c.tracks.isEmpty { playlists.append(c) }
                current = nil
            }
        }
    }
}

/// Les cues d'un morceau dans la liste : pastilles A à H en couleur, nombre de cues mémoire.
struct CueChips: View {
    let cues: [RBCue]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(cues.filter { $0.num >= 0 }.sorted { $0.num < $1.num }.enumerated()), id: \.offset) { _, c in
                let m = CueMark(id: 0, fraction: 0, num: c.num, loop: c.end != nil)
                Text(m.letter).font(.jak(9, .heavy)).foregroundStyle(.black)
                    .frame(width: 13, height: 13)
                    .background(RoundedRectangle(cornerRadius: 3).fill(m.color))
                    .help("\(m.help) : \(formatTime(c.t))")
            }
            let mem = cues.filter { $0.num < 0 }.count
            if mem > 0 {
                Text("\(mem)").font(.jak(9, .bold)).foregroundStyle(Theme.red)
                    .help("\(mem) cue(s) mémoire")
            }
        }
    }
}

// MARK: - Icône

/// Icône Rekordbox dessinée : disque, sillon et bras, dans la couleur d'accent.
struct RekordboxIcon: View {
    var size: CGFloat = 15
    @EnvironmentObject var appearance: Appearance
    var body: some View {
        Canvas { ctx, s in
            let c = CGPoint(x: s.width / 2, y: s.height / 2)
            let r = min(s.width, s.height) / 2
            let col = appearance.accent
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r + 0.8, y: c.y - r + 0.8, width: 2 * r - 1.6, height: 2 * r - 1.6)), with: .color(col), lineWidth: 1.6)
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r * 0.55, y: c.y - r * 0.55, width: r * 1.1, height: r * 1.1)), with: .color(col.opacity(0.55)), lineWidth: 1)
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r * 0.22, y: c.y - r * 0.22, width: r * 0.44, height: r * 0.44)), with: .color(col))
        }
        .frame(width: size, height: size)
        .frame(width: size + 7)
    }
}

// MARK: - Barre de gauche : menu accordéon

struct RekordboxSidebarSection: View {
    @ObservedObject var rb = RekordboxStore.shared
    @Binding var section: Pane?
    @State private var renaming: RBPlaylist?
    @State private var newName = ""

    private var currentPlaylist: String? {
        if case .rekordbox(let id)? = section { return id }
        return nil
    }

    var body: some View {
        Group {
            // une ligne comme les autres playlists, avec la flèche de l'accordéon
            Label {
                HStack(spacing: 6) {
                    Text("Rekordbox")
                    Spacer(minLength: 4)
                    FAGlyph(code: rb.expanded ? 0xf078 : 0xf054, size: 9).foregroundStyle(Theme.muted)
                        .frame(width: 14)
                }
            } icon: { RekordboxIcon(size: 15) }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeOut(duration: 0.18)) { rb.toggleExpanded() } }
            .help("Ouvrir ou fermer les playlists Rekordbox (clic droit : USB, nouvelle playlist, import)")
            .contextMenu {
                Button("Exporter vers une clé USB…") { USBExportModel.shared.present(playlists: currentPlaylist.map { [$0] } ?? []) }
                Divider()
                Button("Nouvelle playlist Rekordbox") { let p = rb.newPlaylist("Nouvelle playlist"); if !rb.expanded { rb.toggleExpanded() }; section = .rekordbox(p.id); newName = p.name; renaming = p }
                Button("Importer rekordbox.xml…") { rb.importXMLPanel() }
                Button("Dossier des morceaux…") { rb.chooseRoot() }
            }

            if rb.expanded {
                ForEach(rb.data.playlists) { p in
                    Label { Text(p.name).lineLimit(1) } icon: { FAIcon(glyph: .playlist, size: 12) }
                        .padding(.leading, 18)
                        .tag(Pane.rekordbox(p.id))
                        .contextMenu {
                            Button("Exporter vers une clé USB") { USBExportModel.shared.present(playlists: [p.id]) }
                            Button("Renommer") { newName = p.name; renaming = p }
                            Divider()
                            Button("Supprimer la playlist", role: .destructive) {
                                if section == .rekordbox(p.id) { section = .music }
                                rb.delete(p.id)
                            }
                        }
                        .dropDestination(for: String.self) { items, _ in
                            rb.add(libraryTracks: items.compactMap(UUID.init(uuidString:)), to: p.id); return true
                        }
                }
                if rb.data.playlists.isEmpty {
                    Button("Importer des playlists…") { rb.importXMLPanel() }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                        .padding(.leading, 18)
                }
            }
        }
        .alert("Nom de la playlist", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nom", text: $newName)
            Button("OK") { if let p = renaming { rb.rename(p.id, newName) }; renaming = nil }
            Button("Annuler", role: .cancel) { renaming = nil }
        }
    }
}

// MARK: - Playlist

struct RekordboxPlaylistView: View {
    @ObservedObject var rb = RekordboxStore.shared
    private var player: Player { Player.shared }
    @Environment(\.openWindow) private var openWindow
    let id: String
    @Binding var search: String
    @State private var selection = Set<String>()

    var body: some View {
        if let p = rb.playlist(id) {
            let all = rb.rows(p)
            let rows = search.isEmpty ? all : all.filter { $0.info.name.localizedCaseInsensitiveContains(search) }
            let missing = all.filter { $0.file == nil }.count
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    RekordboxIcon(size: 18)
                    PageTitle(p.name, size: 14)
                    Spacer()
                    if rb.searching { ProgressView().controlSize(.small); Text("Recherche sur le Mac…").foregroundStyle(Theme.muted) }
                    Text(missing > 0 ? "\(all.count) morceaux · \(missing) introuvables" : "\(all.count) morceaux · \(formatTime(all.reduce(0) { $0 + $1.info.duration }))")
                        .foregroundStyle(Theme.muted)
                    Button { USBExportModel.shared.present(playlists: [p.id]) } label: {
                        HStack(spacing: 6) { FAGlyph(code: 0xf287, size: 12); Text("USB") }
                    }
                    .buttonStyle(HardwareKeyStyle(width: 70, height: 32, corner: 6))
                    .help("Exporter cette playlist vers une clé USB")
                }
                .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 10)

                TrackTable(lines: rows.map { TrackLine(rekordbox: $0) }, selection: $selection, onOpen: { l, ordered in
                    guard let r = all.first(where: { $0.id == l.id }) else { return }
                    if let ordered {
                        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                        play(r, in: ordered.compactMap { byID[$0.id] })
                    } else {
                        play(r, in: all)
                    }
                }) { ids in menu(ids, rows: all, p: p) }
            }
            .onChange(of: id) { _ in selection = [] }
            .onAppear { if missing > 0 { rb.findMissing() } }
        } else {
            Text("Playlist introuvable").foregroundStyle(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func play(_ r: RBRow, in rows: [RBRow]) {
        guard r.file != nil else { return }
        let list = rb.libraryTracks(rows)
        if let start = list.first(where: { $0.path == r.file }) { player.play(tracks: list, start: start) }
    }

    @ViewBuilder private func menu(_ ids: Set<String>, rows: [RBRow], p: RBPlaylist) -> some View {
        if let first = ids.first, let r = rows.first(where: { $0.id == first }) {
            if let f = r.file {
                Button("Lire") { play(r, in: rows) }
                Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f)]) }
                Button("Ouvrir dans l'Editor") { EditorModel.shared.open(url: URL(fileURLWithPath: f), title: r.info.name); AppMode.shared.openEditor() }
            } else {
                Text("Introuvable : \(r.info.fileName)")
            }
        }
        Menu("Ajouter à une playlist Rekordbox") {
            ForEach(rb.data.playlists.filter { $0.id != p.id }) { q in
                Button(q.name) {
                    if let i = rb.data.playlists.firstIndex(where: { $0.id == q.id }) {
                        rb.data.playlists[i].tracks += rows.filter { ids.contains($0.id) }.map(\.key); rb.save()
                    }
                }
            }
        }
        Divider()
        Button("Retirer de la playlist", role: .destructive) { rb.remove(rows: ids, from: p.id); selection = [] }
    }
}
