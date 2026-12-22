import Foundation
import AppKit
import AVFoundation

enum MediaKind: String, Codable { case audio, video }

/// Grille des temps : tempo constant et position d'un temps 1 (comme Rekordbox).
struct BeatGrid: Hashable, Sendable {
    var bpm: Double
    var first: Double
    /// Vient de Rekordbox (exacte sur un fichier sans perte), pas de l'analyse de Tuner.
    var rekordbox = false
    static let maxDuration = 1200.0          // au-delà (mixtapes), pas d'analyse de grille
    var beat: Double { 60 / bpm }

    /// La grille d'un fichier : celle réglée à la main dans Decks, puis celle de Rekordbox (exacte), sinon l'analyse de Tuner.
    /// Decks demande `manual: false` : il garde la grille d'origine pour RESET et pose lui-même le réglage à la main.
    @MainActor static func forPath(_ path: String, manual: Bool = true) -> BeatGrid? {
        if manual, let g = DeckAnalysisCache.shared.entry(path)?.grid, g.count == 2, g[1] > 0 { return BeatGrid(bpm: g[1], first: g[0]) }
        if let g = RekordboxStore.shared.grid(forPath: path) { return g }
        if let a = Library.shared.track(atPath: path)?.grid, a.count >= 2, a[1] > 0 { return BeatGrid(bpm: a[1], first: a[0]) }
        return nil
    }
}

struct Track: Identifiable, Codable, Hashable {
    var id = UUID()
    var path: String
    var title: String
    var artist: String
    var duration: Double
    var kind: MediaKind
    var format: String
    var peaks: [Float]?
    /// Couleur de chaque barre façon Rekordbox RGB : graves = rouge, médiums = vert, aigus = bleu (3 octets par barre).
    var rgb: [UInt8]?
    var analyzed = false
    /// La grille de l'analyse de Tuner : [premier temps 1 en secondes, BPM] (morceaux de moins de 20 min).
    var grid: [Double]?
    /// Tonalité trouvée par l'analyse de Tuner, en Camelot ("8A") ; "" = analysé sans résultat, nil = jamais cherché.
    var key: String?
    /// Clé encore jamais cherchée (Mika, 21 déc. : toute la bibliothèque est analysée, sauf ce que Rekordbox connaît déjà).
    var needsKey: Bool { kind == .audio && key == nil && duration < BeatGrid.maxDuration }
    /// À (ré)analyser : jamais analysé, audio sans couleurs (ancienne analyse) ou morceau sans grille.
    var needsAnalysis: Bool {
        !analyzed || (kind == .audio && (rgb == nil || (grid == nil && duration < BeatGrid.maxDuration)))
    }
    var url: URL { URL(fileURLWithPath: path) }
    var folder: String { (path as NSString).deletingLastPathComponent }
    var durationText: String { duration > 0 ? formatTime(duration) : "" }
    /// "Artiste - Titre", comme dans le Finder de Mika.
    /// "Artiste - Titre", sans répéter l'artiste quand le titre le contient déjà ("Artiste - Artiste - Titre").
    var name: String {
        let a = artist.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return cleanMix(title) }
        var t = cleanMix(title)
        while t.lowercased().hasPrefix(a.lowercased() + " - ") { t = String(t.dropFirst(a.count + 3)) }
        if t.contains(" - ") { return t }  // le titre porte déjà son propre "Artiste - Titre"
        return "\(a) - \(t)"
    }

    init(path: String, title: String, artist: String, duration: Double, kind: MediaKind, format: String, peaks: [Float]?) {
        self.path = path; self.title = title; self.artist = artist; self.duration = duration
        self.kind = kind; self.format = format; self.peaks = peaks
    }

    /// Le nom de fichier "Artiste - Titre" sert tant que les métadonnées sont vides.
    static func split(_ filename: String) -> (artist: String, title: String) {
        if let r = filename.range(of: " - ") {
            return (String(filename[..<r.lowerBound]).trimmingCharacters(in: .whitespaces),
                    String(filename[r.upperBound...]).trimmingCharacters(in: .whitespaces))
        }
        return ("", filename)
    }

    // Peaks stockés en base64 de 0 à 255 : fichier de bibliothèque léger même avec des milliers de morceaux.
    enum CodingKeys: String, CodingKey { case id, path, title, artist, duration, kind, format, peaks8, rgb9, analyzed, grid, key }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        path = try c.decode(String.self, forKey: .path)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        duration = try c.decode(Double.self, forKey: .duration)
        kind = try c.decode(MediaKind.self, forKey: .kind)
        format = try c.decode(String.self, forKey: .format)
        analyzed = (try? c.decode(Bool.self, forKey: .analyzed)) ?? false
        if let b = try? c.decode(String.self, forKey: .peaks8), let data = Data(base64Encoded: b) {
            peaks = data.map { Float($0) / 255 }
        }
        if let b = try? c.decode(String.self, forKey: .rgb9), let data = Data(base64Encoded: b) { rgb = [UInt8](data) }
        grid = try? c.decode([Double].self, forKey: .grid)
        key = try? c.decode(String.self, forKey: .key)
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(path, forKey: .path); try c.encode(title, forKey: .title)
        // un seul nombre infini ou invalide ferait échouer la sauvegarde de toute la bibliothèque
        try c.encode(artist, forKey: .artist); try c.encode(duration.isFinite ? duration : 0, forKey: .duration); try c.encode(kind, forKey: .kind)
        try c.encode(format, forKey: .format); try c.encode(analyzed, forKey: .analyzed)
        if let p = peaks { try c.encode(Data(p.map { UInt8(max(0, min(255, $0.isFinite ? $0 * 255 : 0))) }).base64EncodedString(), forKey: .peaks8) }
        if let r = rgb { try c.encode(Data(r).base64EncodedString(), forKey: .rgb9) }
        if let g = grid, g.allSatisfy(\.isFinite) { try c.encode(g, forKey: .grid) }
        if let k = key { try c.encode(k, forKey: .key) }
    }
}

struct Playlist: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var trackIDs: [UUID] = []
}

struct Radio: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var url: String
    var note: String = ""
}

struct LibraryData: Codable {
    var tracks: [Track] = []
    var playlists: [Playlist] = []
    var radios: [Radio] = []
    var roots: [String]? = []
}

/// Mika ne veut jamais voir "(Original Mix)", "(Extended Mix)" et compagnie dans les titres.
func cleanMix(_ s: String) -> String {
    // appelée pour chaque morceau de chaque liste : la recherche complète ne se fait que s'il y a quelque chose à retirer
    let low = s.lowercased()
    guard low.contains("original") || low.contains("extended") else {
        return s.contains("  ") ? s.split(separator: " ").joined(separator: " ") : s.trimmingCharacters(in: .whitespaces)
    }
    guard s.contains("(") || s.contains("[") else { return s }
    var o = s
    for suffix in ["original mix", "extended mix", "original", "extended", "extended version", "original version"] {
        for (a, b) in [("(", ")"), ("[", "]")] {
            while let r = o.range(of: a + suffix + b, options: [.caseInsensitive, .diacriticInsensitive]) { o.removeSubrange(r) }
        }
    }
    while o.contains("  ") { o = o.replacingOccurrences(of: "  ", with: " ") }
    return o.trimmingCharacters(in: .whitespaces)
}

func formatTime(_ s: Double) -> String {
    guard s.isFinite, s > 0 else { return "0:00" }
    let t = Int(s.rounded())
    let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

let audioExtensions: Set<String> = ["mp3","wav","aif","aiff","flac","m4a","aac","alac","ogg","oga","opus","wma","ape","wv","caf","mka","dsf","dff"]
let videoExtensions: Set<String> = ["mp4","m4v","mov","mkv","avi","webm","wmv","flv","mpg","mpeg","ts","m2ts","3gp","ogv","vob","mxf"]

/// Les sauvegardes passent par une seule file, dans l'ordre : jamais un ancien état écrit par-dessus un nouveau.
enum Disk {
    static let queue = DispatchQueue(label: "tuner.disk", qos: .utility)
    static func save<T: Encodable>(_ value: T, to url: URL) {
        do { try JSONEncoder().encode(value).write(to: url, options: .atomic) }
        catch { NSLog("Tuner : sauvegarde de %@ impossible (%@)", url.lastPathComponent, String(describing: error)) }
    }
}

@MainActor
final class Library: ObservableObject {
    static let shared = Library()

    @Published var tracks: [Track] = [] { didSet { audioCache = nil; sortedCache = nil; names = nil; folderCache = nil; insideCache = [:]; generation &+= 1 } }
    /// Change à chaque modification des morceaux : clé des caches de listes.
    private(set) var generation = 0
    private var audioCache: [Track]?
    private var sortedCache: [Track]?
    /// Noms prêts pour la recherche (sans majuscules ni accents), dossiers et leurs morceaux : refaits quand la bibliothèque change.
    private var names: [String]?
    private var folderCache: [String]?, insideCache: [String: [Track]] = [:]
    private var byID: [UUID: Int] = [:]
    @Published var playlists: [Playlist] = []
    @Published var radios: [Radio] = []
    @Published var roots: [String] = [] { didSet { folderCache = nil } }      // dossiers ajoutés (vue dossiers façon Finder)
    /// Fichiers restant à analyser : compteur à part (LibraryProgress), il ne redessine pas les listes.
    var importing: Int {
        get { LibraryProgress.shared.importing }
        set { if LibraryProgress.shared.importing != newValue { LibraryProgress.shared.importing = newValue } }
    }

    private var byPath: [String: Int] = [:]
    private var queue: [UUID] = []            // morceaux à analyser
    private var running = 0
    private var urgentID: UUID?
    private var results: [UUID: (MediaInfo.Meta, Waveform.Analysis?)] = [:]
    private var flushTimer: Timer?
    private var saveTimer: Timer?

    private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tuner", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.json")
    }()

    init() {
        if let data = try? Data(contentsOf: fileURL),
           let lib = try? JSONDecoder().decode(LibraryData.self, from: data) {
            tracks = lib.tracks; playlists = lib.playlists; radios = lib.radios; roots = lib.roots ?? []
        } else {
            // une bibliothèque illisible est mise de côté, jamais écrasée par une vide
            let kept = fileURL.deletingLastPathComponent().appendingPathComponent("library-illisible-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: fileURL, to: kept)
            radios = [
                Radio(name: "NTS 1", url: "https://stream-relay-geo.ntslive.net/stream", note: "Londres"),
                Radio(name: "NTS 2", url: "https://stream-relay-geo.ntslive.net/stream2", note: "Londres"),
                Radio(name: "FIP", url: "https://icecast.radiofrance.fr/fip-hifi.aac", note: "Paris")
            ]
        }
        // radios ajoutées après coup : une seule fois (si Mika la supprime, elle ne revient pas)
        let seeded = "seededRadios"
        var done = Set(UserDefaults.standard.stringArray(forKey: seeded) ?? [])
        let extra = [Radio(name: "L'Eko des Garrigues", url: "https://radio.ekodesgarrigues.com/eko-des-garrigues-256k.ogg",
                           note: "Montpellier")]
        for r in extra where !done.contains(r.url) {
            if !radios.contains(where: { $0.url == r.url }) { radios.append(r); save() }
            done.insert(r.url)
        }
        UserDefaults.standard.set(Array(done), forKey: seeded)
        // ancienne bibliothèque sans dossiers : on prend le dossier commun à tous les morceaux
        if roots.isEmpty, tracks.count > 1 {
            var common = tracks[0].folder.split(separator: "/").map(String.init)
            for t in tracks.dropFirst() {
                let parts = t.folder.split(separator: "/").map(String.init)
                var k = 0
                while k < min(common.count, parts.count), common[k] == parts[k] { k += 1 }
                common = Array(common.prefix(k))
            }
            if common.count > 2 { roots = ["/" + common.joined(separator: "/")] }
        }
        reindex()
        for t in tracks where needsWork(t) { queue.append(t.id) }
        importing = queue.count
        // résultats appliqués toutes les 2 s (le morceau écouté, lui, tout de suite) : chaque paquet redessine les listes
        // toutes les 6 s (avant 2) : chaque paquet redessine les listes et réécrit la bibliothèque
        flushTimer = Timer.scheduledTimer(withTimeInterval: 6.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.flush() }
        }
        flushTimer?.tolerance = 1.5
        pump()
    }

    private func reindex() {
        byPath = [:]; byID = [:]
        for (i, t) in tracks.enumerated() { byPath[t.path] = i; byID[t.id] = i }
    }

    /// Sauvegarde groupée, hors du fil principal.
    func save() { save(after: 1.0) }
    /// L'analyse en fond sauvegarde au plus toutes les 20 s (la bibliothèque entière, waveforms comprises,
    /// était réencodée en JSON à chaque paquet). Une sauvegarde déjà prévue plus tôt est gardée.
    private var saveDue = Date.distantFuture
    func save(after delay: TimeInterval) {
        let due = Date().addingTimeInterval(delay)
        if saveTimer?.isValid == true, saveDue <= due { return }
        saveTimer?.invalidate()
        saveDue = due
        saveTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.saveDue = .distantFuture; self?.saveNow() }
        }
    }
    /// En quittant : la sauvegarde en attente (analyse) est écrite tout de suite, sans attendre.
    func saveIfPending() {
        guard saveTimer?.isValid == true else { return }
        saveTimer?.invalidate(); saveDue = .distantFuture
        saveNow()
    }
    func saveNow() {
        let lib = LibraryData(tracks: tracks, playlists: playlists, radios: radios, roots: roots)
        let url = fileURL
        Disk.queue.async { Disk.save(lib, to: url) }
    }

    /// Gardés en cache : la liste et le tri ne sont refaits que quand la bibliothèque change (fluidité).
    var audioTracks: [Track] {
        if let c = audioCache { return c }
        let a = tracks.filter { $0.kind == .audio }
        audioCache = a; return a
    }
    var sortedAudioTracks: [Track] {
        if let c = sortedCache { return c }
        let keyed = audioTracks.map { ($0.name, $0) }
        let s = keyed.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }.map(\.1)
        sortedCache = s; return s
    }
    /// Les morceaux dont le nom contient ces mots, sans tenir compte des accents ni des majuscules.
    func matching(_ text: String) -> [Track] {
        let list = audioTracks
        let q = Self.folded(text.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return list }
        let n = names ?? list.map { Self.folded($0.name) }
        names = n
        return zip(list, n).compactMap { $1.contains(q) ? $0 : nil }
    }
    static func folded(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    /// Les dossiers de musique, montrés comme des playlists : si un seul dossier a été ajouté, ses sous-dossiers.
    var folderPlaylists: [String] {
        if let c = folderCache { return c }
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
        let s = tops.sorted { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
        folderCache = s; return s
    }

    /// Tous les morceaux d'un dossier et de ses sous-dossiers, dans l'ordre du Finder.
    func tracks(inFolder f: String) -> [Track] {
        if let c = insideCache[f] { return c }
        let s = audioTracks.filter { $0.path.hasPrefix(f + "/") }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        insideCache[f] = s; return s
    }

    var videoTracks: [Track] { tracks.filter { $0.kind == .video } }
    func track(_ id: UUID) -> Track? {
        if let i = byID[id], i < tracks.count, tracks[i].id == id { return tracks[i] }
        return tracks.first { $0.id == id }
    }
    func track(atPath p: String) -> Track? { byPath[p].map { tracks[$0] } }
    func tracks(in playlist: Playlist) -> [Track] { playlist.trackIDs.compactMap { track($0) } }

    // MARK: Import

    func openPanel() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.prompt = "Ajouter"
        if p.runModal() == .OK { importURLs(p.urls, playFirst: false) }
    }

    /// Un dossier peut être long à lire (Google Drive) : jamais sur le fil principal. `then` reçoit les fichiers trouvés,
    /// une fois les morceaux ajoutés.
    func importURLs(_ urls: [URL], playFirst: Bool, then: (@MainActor @Sendable ([URL]) -> Void)? = nil) {
        Task.detached(priority: .userInitiated) {
            var files: [URL] = [], folders: [String] = []
            for u in urls {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue { folders.append(u.path) }
                files.append(contentsOf: Library.expand(u))
            }
            let found = files, dirs = folders
            await MainActor.run {
                Library.shared.addFiles(found, folders: dirs, playFirst: playFirst)
                then?(found)
            }
        }
    }

    private func addFiles(_ files: [URL], folders: [String], playFirst: Bool) {
        for p in folders where !roots.contains(where: { p.hasPrefix($0 + "/") || p == $0 }) {
            roots.removeAll { $0.hasPrefix(p + "/") }
            roots.append(p)
            roots.sort { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
        }
        var firstID: UUID?
        var added: [Track] = []
        for f in files {
            if let t = track(atPath: f.path) {
                if firstID == nil { firstID = t.id }
                continue
            }
            let ext = f.pathExtension.lowercased()
            let kind: MediaKind = videoExtensions.contains(ext) ? .video : .audio
            let parts = Track.split(f.deletingPathExtension().lastPathComponent)
            let t = Track(path: f.path, title: parts.title, artist: parts.artist,
                          duration: 0, kind: kind, format: ext.uppercased(), peaks: nil)
            added.append(t)
            if firstID == nil { firstID = t.id }
        }
        if !added.isEmpty {
            tracks.append(contentsOf: added)
            reindex()
            queue.append(contentsOf: added.map(\.id))
            importing = queue.count + running
            pump()
        }
        save()
        if playFirst, let id = firstID, let t = track(id) {
            Player.shared.play(tracks: t.kind == .video ? videoTracks : audioTracks, start: t)
        }
    }

    nonisolated private static func expand(_ url: URL) -> [URL] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue { return isMedia(url) ? [url] : [] }
        var out: [URL] = []
        if let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let f as URL in en where isMedia(f) { out.append(f) }
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    nonisolated private static func isMedia(_ u: URL) -> Bool {
        let e = u.pathExtension.lowercased()
        return audioExtensions.contains(e) || videoExtensions.contains(e)
    }

    /// Analyse en tâche de fond, 2 fichiers à la fois, résultats appliqués par paquets (liste fluide).
    /// Priorité « arrière-plan » : sur Apple Silicon elle reste sur les cœurs économes (pas de ventilateur).
    /// En pause quand Mika le demande (compteur CPU) ou pendant l'isolation IA ; seul le morceau écouté passe.
    func pump() {
        // un seul fichier à la fois en fond (cœurs économes, Mac au calme) ; le morceau écouté passe en plus
        while let first = queue.first, running < (first == urgentID || Player.shared.now?.trackID == first ? 2 : 1) {
            if BackgroundWork.holding, let first = queue.first, first != urgentID, Player.shared.now?.trackID != first { return }
            let id = queue.removeFirst()
            guard let t = track(id), needsWork(t) else { continue }
            running += 1
            let url = t.url, kind = t.kind, keyOnly = !t.needsAnalysis
            let urgent = id == urgentID || Player.shared.now?.trackID == id
            Task.detached(priority: urgent ? .userInitiated : .background) {
                if keyOnly, !FileManager.default.fileExists(atPath: url.path) {
                    await MainActor.run { self.running -= 1; self.pump() }   // fichier absent : réessayé au prochain lancement
                    return
                }
                let meta = await MediaInfo.read(url)
                let peaks = kind == .audio ? Waveform.analyze(url, count: Waveform.bars) : nil
                await MainActor.run {
                    self.results[id] = (meta, peaks)
                    self.running -= 1
                    if Player.shared.now?.trackID == id { self.flush() }
                    self.pump()
                }
            }
        }
    }

    /// Analyse à faire : la normale, ou seulement la clé quand ni Rekordbox ni MM-DECKS ne la connaissent.
    func needsWork(_ t: Track) -> Bool {
        if t.needsAnalysis { return true }
        guard t.needsKey else { return false }
        if let rb = RekordboxStore.shared.info(forPath: t.path), !rb.key.isEmpty { return false }
        if let d = DeckAnalysisCache.shared.entry(t.path), !d.key.isEmpty { return false }
        return true   // l'existence du fichier est vérifiée dans pump(), hors du fil principal (Google Drive est lent)
    }

    /// Passe un morceau en tête de file (celui qu'on écoute).
    func prioritize(_ id: UUID) {
        guard let t = track(id), needsWork(t) else { return }
        queue.removeAll { $0 == id }
        queue.insert(id, at: 0)
        urgentID = id
        pump()
    }

    private func flush() {
        let pending = queue.count + running
        if importing != pending { importing = pending }
        guard !results.isEmpty else { return }
        var copy = tracks
        for (id, r) in results {
            guard let i = byID[id].flatMap({ $0 < copy.count && copy[$0].id == id ? $0 : nil }) ?? copy.firstIndex(where: { $0.id == id }) else { continue }
            let (meta, peaks) = r
            if let ti = meta.title, !ti.isEmpty, !(meta.artist ?? "").isEmpty || copy[i].artist.isEmpty { copy[i].title = ti }
            if let ar = meta.artist, !ar.isEmpty { copy[i].artist = ar }
            if meta.duration > 0 { copy[i].duration = meta.duration }
            if let a = peaks {
                copy[i].peaks = a.peaks; copy[i].rgb = a.rgb
                copy[i].grid = a.bpm > 0 ? [(a.first * 10000).rounded() / 10000, (a.bpm * 10000).rounded() / 10000] : [0, 0]
                if a.analysedKey { copy[i].key = a.key }
            } else if copy[i].peaks == nil { copy[i].peaks = nil }
            if copy[i].key == nil, peaks?.analysedKey != true { copy[i].key = "" }   // illisible : pas réessayé à chaque lancement
            copy[i].analyzed = true
            Player.shared.refreshPeaks(for: copy[i])
        }
        results = [:]
        tracks = copy
        save(after: 20)
    }

    /// Les morceaux de Tuner pour ces fichiers : ceux qui existent, sinon de nouveaux avec les infos de Rekordbox
    /// (analysés seulement quand on les écoute : rien n'est téléchargé de Drive d'avance).
    func ensureTracks(_ items: [(path: String, title: String, artist: String, duration: Double)]) -> [Track] {
        var out: [Track] = [], added: [Track] = []
        var seen: [String: Track] = [:]
        for it in items {
            if let t = track(atPath: it.path) ?? seen[it.path] { out.append(t); continue }
            var t = Track(path: it.path, title: it.title, artist: it.artist, duration: it.duration, kind: .audio,
                          format: (it.path as NSString).pathExtension.uppercased(), peaks: nil)
            if it.title.isEmpty {
                let s = Track.split(((it.path as NSString).lastPathComponent as NSString).deletingPathExtension)
                t.title = s.title; t.artist = s.artist
            }
            seen[it.path] = t; added.append(t); out.append(t)
        }
        if !added.isEmpty { tracks.append(contentsOf: added); reindex(); save() }
        return out
    }

    func remove(_ ids: Set<UUID>) {
        tracks.removeAll { ids.contains($0.id) }
        reindex()
        for i in playlists.indices { playlists[i].trackIDs.removeAll { ids.contains($0) } }
        save()
    }

    // MARK: Playlists & radios

    @discardableResult
    func newPlaylist(_ name: String) -> Playlist {
        let p = Playlist(name: name.isEmpty ? "Nouvelle playlist" : name)
        playlists.append(p); save(); return p
    }
    func add(_ ids: [UUID], to playlistID: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        for id in ids where !playlists[i].trackIDs.contains(id) { playlists[i].trackIDs.append(id) }
        save()
    }
    func removeFromPlaylist(_ ids: Set<UUID>, playlistID: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[i].trackIDs.removeAll { ids.contains($0) }; save()
    }
    func deletePlaylist(_ id: UUID) { playlists.removeAll { $0.id == id }; save() }
    func renamePlaylist(_ id: UUID, to name: String) {
        if let i = playlists.firstIndex(where: { $0.id == id }) { playlists[i].name = name; save() }
    }
    func addRadio(name: String, url: String, note: String) {
        radios.append(Radio(name: name, url: url.trimmingCharacters(in: .whitespacesAndNewlines), note: note)); save()
    }
    func deleteRadio(_ id: UUID) { radios.removeAll { $0.id == id }; save() }
    func removeRoot(_ path: String) {
        roots.removeAll { $0 == path }
        let gone = Set(tracks.filter { $0.path.hasPrefix(path + "/") }.map(\.id))
        remove(gone)
    }
}

enum MediaInfo {
    struct Meta { var title: String?; var artist: String?; var duration: Double }
    static func read(_ url: URL) async -> Meta {
        let asset = AVURLAsset(url: url)
        var m = Meta(title: nil, artist: nil, duration: 0)
        if let d = try? await asset.load(.duration), d.isNumeric { m.duration = d.seconds }
        if let items = try? await asset.load(.commonMetadata) {
            for it in items {
                guard let key = it.commonKey else { continue }
                let v = try? await it.load(.stringValue)
                if key == .commonKeyTitle { m.title = v }
                if key == .commonKeyArtist { m.artist = v }
            }
        }
        if m.duration == 0, let f = try? AVAudioFile(forReading: url) {
            m.duration = Double(f.length) / f.processingFormat.sampleRate
        }
        return m
    }
}

/// Compteur de l'analyse en cours : seuls les petits textes de progression l'observent.
@MainActor
final class LibraryProgress: ObservableObject {
    static let shared = LibraryProgress()
    @Published var importing = 0
}
