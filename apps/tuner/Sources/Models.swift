import Foundation
import AppKit
import AVFoundation

enum MediaKind: String, Codable { case audio, video }

struct Track: Identifiable, Codable, Hashable {
    var id = UUID()
    var path: String
    var title: String
    var artist: String
    var duration: Double
    var kind: MediaKind
    var format: String
    var peaks: [Float]?
    var url: URL { URL(fileURLWithPath: path) }
    var durationText: String { formatTime(duration) }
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
}

func formatTime(_ s: Double) -> String {
    guard s.isFinite, s > 0 else { return "0:00" }
    let t = Int(s.rounded())
    let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

let audioExtensions: Set<String> = ["mp3","wav","aif","aiff","flac","m4a","aac","alac","ogg","oga","opus","wma","ape","wv","caf","mka","dsf","dff"]
let videoExtensions: Set<String> = ["mp4","m4v","mov","mkv","avi","webm","wmv","flv","mpg","mpeg","ts","m2ts","3gp","ogv","vob","mxf"]

@MainActor
final class Library: ObservableObject {
    static let shared = Library()

    @Published var tracks: [Track] = []
    @Published var playlists: [Playlist] = []
    @Published var radios: [Radio] = []
    @Published var importing = 0

    private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tuner", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.json")
    }()

    init() {
        if let data = try? Data(contentsOf: fileURL),
           let lib = try? JSONDecoder().decode(LibraryData.self, from: data) {
            tracks = lib.tracks; playlists = lib.playlists; radios = lib.radios
        } else {
            radios = [
                Radio(name: "NTS 1", url: "https://stream-relay-geo.ntslive.net/stream", note: "Londres"),
                Radio(name: "NTS 2", url: "https://stream-relay-geo.ntslive.net/stream2", note: "Londres"),
                Radio(name: "FIP", url: "https://icecast.radiofrance.fr/fip-hifi.aac", note: "Paris")
            ]
        }
    }

    func save() {
        let lib = LibraryData(tracks: tracks, playlists: playlists, radios: radios)
        if let data = try? JSONEncoder().encode(lib) { try? data.write(to: fileURL, options: .atomic) }
    }

    var audioTracks: [Track] { tracks.filter { $0.kind == .audio } }
    var videoTracks: [Track] { tracks.filter { $0.kind == .video } }
    func track(_ id: UUID) -> Track? { tracks.first { $0.id == id } }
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

    func importURLs(_ urls: [URL], playFirst: Bool) {
        var files: [URL] = []
        for u in urls { files.append(contentsOf: expand(u)) }
        let known = Set(tracks.map { $0.path })
        var firstID: UUID?
        for f in files {
            if known.contains(f.path) {
                if firstID == nil { firstID = tracks.first { $0.path == f.path }?.id }
                continue
            }
            let ext = f.pathExtension.lowercased()
            let kind: MediaKind = videoExtensions.contains(ext) ? .video : .audio
            let t = Track(path: f.path, title: f.deletingPathExtension().lastPathComponent,
                          artist: "", duration: 0, kind: kind, format: ext.uppercased(), peaks: nil)
            tracks.append(t)
            if firstID == nil { firstID = t.id }
            analyze(t)
        }
        save()
        if playFirst, let id = firstID, let t = track(id) {
            Player.shared.play(tracks: t.kind == .video ? videoTracks : audioTracks, start: t)
        }
    }

    private func expand(_ url: URL) -> [URL] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue { return isMedia(url) ? [url] : [] }
        var out: [URL] = []
        if let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let f as URL in en where isMedia(f) { out.append(f) }
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func isMedia(_ u: URL) -> Bool {
        let e = u.pathExtension.lowercased()
        return audioExtensions.contains(e) || videoExtensions.contains(e)
    }

    private func analyze(_ t: Track) {
        importing += 1
        let id = t.id, url = t.url, kind = t.kind
        Task.detached(priority: .utility) {
            let meta = await MediaInfo.read(url)
            let peaks = kind == .audio ? Waveform.peaks(for: url, count: 240) : nil
            await MainActor.run {
                if let i = self.tracks.firstIndex(where: { $0.id == id }) {
                    if let ti = meta.title, !ti.isEmpty { self.tracks[i].title = ti }
                    if let ar = meta.artist { self.tracks[i].artist = ar }
                    if meta.duration > 0 { self.tracks[i].duration = meta.duration }
                    self.tracks[i].peaks = peaks
                    Player.shared.refreshPeaks(for: self.tracks[i])
                }
                self.importing -= 1
                if self.importing == 0 { self.save() }
            }
        }
    }

    func remove(_ ids: Set<UUID>) {
        tracks.removeAll { ids.contains($0.id) }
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
