import SwiftUI
import AppKit

/// Export des playlists Rekordbox vers une clé USB pour les CDJ.
/// 1. Clé CDJ : Tuner écrit rekordbox.xml (playlists, BPM, tonalités, hot cues) et rekordbox (gratuit, mode Export)
///    écrit la clé au format Pioneer officiel : la seule façon garantie sur CDJ-3000 et autres platines.
/// 2. Secours : copie des fichiers en dossiers numérotés, lisibles par n'importe quelle platine en mode dossier.
@MainActor
final class USBExportModel: ObservableObject {
    static let shared = USBExportModel()

    struct Volume: Identifiable, Hashable { let id: URL; let name: String; let free: Int64; let format: String }

    @Published var shown = false
    @Published var selected = Set<String>()
    @Published var volumes: [Volume] = []
    @Published var volume: URL?
    @Published var busy = false
    @Published var progress = 0.0
    @Published var status = ""
    @Published var xmlWritten: URL?
    private var cancelled = false

    static var xmlURL: URL {
        let dir = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appendingPathComponent("Tuner", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("rekordbox.xml")
    }

    func present(playlists: [String]) {
        selected = Set(playlists)
        status = ""; progress = 0; xmlWritten = nil
        refreshVolumes()
        shown = true
    }

    func refreshVolumes() {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey,
                                      .volumeAvailableCapacityKey, .volumeLocalizedFormatDescriptionKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        volumes = urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: Set(keys)), u.path != "/",
                  (v.volumeIsRemovable ?? false) || (v.volumeIsEjectable ?? false) || !(v.volumeIsInternal ?? true) else { return nil }
            return Volume(id: u, name: v.volumeName ?? u.lastPathComponent, free: Int64(v.volumeAvailableCapacity ?? 0),
                          format: v.volumeLocalizedFormatDescription ?? "")
        }
        if volume == nil || !volumes.contains(where: { $0.id == volume }) { volume = volumes.first?.id }
    }

    // MARK: rekordbox.xml

    /// Écrit ~/Music/Tuner/rekordbox.xml avec les playlists choisies (toutes si aucune).
    @discardableResult
    func writeXML() -> URL? {
        let rb = RekordboxStore.shared
        let lists = rb.data.playlists.filter { selected.isEmpty || selected.contains($0.id) }
        var ids: [String: Int] = [:]
        var col = ""
        var nodes = ""
        var missing = 0
        for p in lists {
            var keys: [Int] = []
            for r in rb.rows(p) {
                guard let f = r.file else { missing += 1; continue }
                if let id = ids[f] { keys.append(id); continue }
                let id = ids.count + 1
                ids[f] = id; keys.append(id)
                col += Self.trackXML(id: id, file: f, t: r.info)
            }
            nodes += "      <NODE Name=\"\(Self.esc(p.name))\" Type=\"1\" KeyType=\"0\" Entries=\"\(keys.count)\">\n"
            nodes += keys.map { "        <TRACK Key=\"\($0)\"/>\n" }.joined()
            nodes += "      </NODE>\n"
        }
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DJ_PLAYLISTS Version="1.0.0">
          <PRODUCT Name="Tuner" Version="1.0" Company="Maudite Machine"/>
          <COLLECTION Entries="\(ids.count)">
        \(col)  </COLLECTION>
          <PLAYLISTS>
            <NODE Type="0" Name="ROOT" Count="1">
              <NODE Type="0" Name="Tuner" Count="\(lists.count)">
        \(nodes)      </NODE>
            </NODE>
          </PLAYLISTS>
        </DJ_PLAYLISTS>

        """
        do {
            try xml.data(using: .utf8)!.write(to: Self.xmlURL, options: .atomic)
            xmlWritten = Self.xmlURL
            status = "rekordbox.xml prêt : \(lists.count) playlist(s), \(ids.count) morceaux" + (missing > 0 ? ", \(missing) introuvable(s) laissé(s) de côté" : "")
            return Self.xmlURL
        } catch {
            status = "Impossible d'écrire rekordbox.xml : \(error.localizedDescription)"
            return nil
        }
    }

    private static func trackXML(id: Int, file: String, t: RBTrack) -> String {
        let ext = (file as NSString).pathExtension.lowercased()
        let kind = ["mp3": "MP3 File", "wav": "WAV File", "aif": "AIFF File", "aiff": "AIFF File", "m4a": "M4A File", "flac": "FLAC File"][ext] ?? "\(ext.uppercased()) File"
        var loc = URL(fileURLWithPath: file).absoluteString
        if loc.hasPrefix("file:///") { loc = "file://localhost/" + loc.dropFirst("file:///".count) }
        var a = "    <TRACK TrackID=\"\(id)\" Name=\"\(esc(t.title))\" Artist=\"\(esc(t.artist))\" Album=\"\(esc(t.album))\""
        a += " Genre=\"\(esc(t.genre))\" Kind=\"\(kind)\" TotalTime=\"\(Int(t.duration.rounded()))\""
        if t.year > 0 { a += " Year=\"\(t.year)\"" }
        if t.bpm > 0 { a += String(format: " AverageBpm=\"%.2f\"", t.bpm) }
        a += " Comments=\"\(esc(t.comment))\" Rating=\"\(max(0, min(5, t.rating)) * 51)\" Location=\"\(esc(loc))\""
        a += " Tonality=\"\(esc(t.key))\" Label=\"\(esc(t.label))\""
        let cues = t.cues ?? []
        if cues.isEmpty { return a + "/>\n" }
        a += ">\n"
        for c in cues {
            let type = c.end != nil ? 4 : 0
            a += String(format: "      <POSITION_MARK Name=\"%@\" Type=\"%d\" Start=\"%.3f\"", esc(c.name ?? ""), type, c.t)
            if let e = c.end { a += String(format: " End=\"%.3f\"", e) }
            a += " Num=\"\(c.num)\"/>\n"
        }
        return a + "    </TRACK>\n"
    }

    static func esc(_ s: String) -> String {
        var o = ""
        for ch in s.unicodeScalars {
            switch ch {
            case "&": o += "&amp;"
            case "<": o += "&lt;"
            case ">": o += "&gt;"
            case "\"": o += "&quot;"
            case "'": o += "&apos;"
            default:
                if ch.value < 0x20 && ch != "\t" { continue }
                o.unicodeScalars.append(ch)
            }
        }
        return o
    }

    /// Ouvre rekordbox (export vers la clé fait par rekordbox lui-même).
    func openRekordbox() {
        let ws = NSWorkspace.shared
        for bid in ["com.pioneerdj.rekordboxdj", "com.pioneerdj.rekordbox", "com.alphatheta.rekordbox"] {
            if let u = ws.urlForApplication(withBundleIdentifier: bid) {
                ws.openApplication(at: u, configuration: NSWorkspace.OpenConfiguration()); return
            }
        }
        let apps = (try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []
        for dir in apps where dir.lowercased().hasPrefix("rekordbox") {
            let inner = "/Applications/\(dir)/rekordbox.app"
            let path = FileManager.default.fileExists(atPath: inner) ? inner : "/Applications/\(dir)"
            ws.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration()); return
        }
        ws.open(URL(string: "https://rekordbox.com/en/download/")!)
    }

    // MARK: Copie de secours en dossiers

    func copyFolders() {
        guard let vol = volume else { status = "Branche une clé USB."; return }
        let rb = RekordboxStore.shared
        let lists = rb.data.playlists.filter { selected.contains($0.id) }
        guard !lists.isEmpty else { status = "Choisis au moins une playlist."; return }
        var jobs: [(src: URL, dst: URL)] = []
        var m3u: [(URL, String)] = []
        let base = vol.appendingPathComponent("TUNER", isDirectory: true)
        for p in lists {
            let dir = base.appendingPathComponent(Self.safe(p.name), isDirectory: true)
            var lines = ["#EXTM3U"]
            let rows = rb.rows(p).filter { $0.file != nil }
            for (i, r) in rows.enumerated() {
                let src = URL(fileURLWithPath: r.file!)
                let name = String(format: "%03d ", i + 1) + Self.safe(src.lastPathComponent)
                jobs.append((src, dir.appendingPathComponent(name)))
                lines.append("#EXTINF:\(Int(r.info.duration)),\(r.info.name)")
                lines.append(name)
            }
            m3u.append((dir.appendingPathComponent("\(Self.safe(p.name)).m3u8"), lines.joined(separator: "\n") + "\n"))
        }
        let need = jobs.reduce(Int64(0)) { $0 + Int64((try? $1.src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        if let v = volumes.first(where: { $0.id == vol }), need > v.free + 50_000_000 {
            status = "Pas assez de place sur la clé : \(Self.gb(need)) à copier, \(Self.gb(v.free)) libres."; return
        }
        busy = true; cancelled = false; progress = 0
        status = "Copie de \(jobs.count) morceaux…"
        let total = max(1, jobs.count)
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var errors: [String] = []
            for (i, j) in jobs.enumerated() {
                if await MainActor.run(body: { self.cancelled }) { break }
                do {
                    try fm.createDirectory(at: j.dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let s1 = (try? j.src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
                    let s2 = (try? j.dst.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -2
                    if s1 != s2 {
                        try? fm.removeItem(at: j.dst)
                        try fm.copyItem(at: j.src, to: j.dst)
                    }
                } catch {
                    errors.append(j.src.lastPathComponent)
                }
                await MainActor.run {
                    self.progress = Double(i + 1) / Double(total)
                    self.status = "Copie \(i + 1) / \(total) : \(j.src.lastPathComponent)"
                }
            }
            for (u, text) in m3u { try? text.data(using: .utf8)?.write(to: u, options: .atomic) }
            await MainActor.run {
                self.busy = false
                if self.cancelled { self.status = "Copie arrêtée." }
                else if errors.isEmpty { self.status = "Copie terminée : \(jobs.count) morceaux dans TUNER sur la clé." }
                else { self.status = "Terminé avec \(errors.count) erreur(s) : " + errors.prefix(3).joined(separator: ", ") }
            }
        }
    }

    func cancel() { cancelled = true }

    func eject() {
        guard let v = volume else { return }
        do { try NSWorkspace.shared.unmountAndEjectDevice(at: v); status = "Clé éjectée, tu peux la retirer."; volume = nil; refreshVolumes() }
        catch { status = "Éjection impossible : \(error.localizedDescription)" }
    }

    /// Noms compatibles FAT32 / exFAT.
    static func safe(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        var o = String(s.unicodeScalars.map { bad.contains($0) ? "_" : Character($0) })
        o = o.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if o.utf16.count > 200 { o = String(o.prefix(200)) }
        return o.isEmpty ? "_" : o
    }
    static func gb(_ b: Int64) -> String { String(format: "%.1f Go", Double(b) / 1_000_000_000) }
}

struct USBExportSheet: View {
    @ObservedObject var m = USBExportModel.shared
    @ObservedObject var rb = RekordboxStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                RekordboxIcon(size: 20)
                Text("EXPORT CLÉ USB").font(.system(size: 18, weight: .bold)).tracking(3)
                Spacer()
                Button { m.shown = false } label: { FAGlyph(code: FAI.close, size: 12) }
                    .buttonStyle(HardwareKeyStyle(width: 36, height: 30, corner: 6)).keyboardShortcut(.cancelAction)
            }

            HStack {
                Text("PLAYLISTS").font(.system(size: 11, weight: .bold)).tracking(2).foregroundStyle(Theme.muted)
                Spacer()
                Button("Tout") { m.selected = Set(rb.data.playlists.map(\.id)) }.buttonStyle(.plain).foregroundStyle(Theme.yellow)
                Button("Rien") { m.selected = [] }.buttonStyle(.plain).foregroundStyle(Theme.muted)
            }
            List(rb.data.playlists) { p in
                Toggle(isOn: Binding(get: { m.selected.contains(p.id) },
                                     set: { if $0 { m.selected.insert(p.id) } else { m.selected.remove(p.id) } })) {
                    HStack { Text(p.name); Spacer(); Text("\(p.tracks.count)").monospacedDigit().foregroundStyle(Theme.muted) }
                }
            }
            .frame(height: 210)
            .scrollContentBackground(.hidden).background(Theme.card).clipShape(RoundedRectangle(cornerRadius: 8))

            // 1. La clé pour les CDJ, écrite par rekordbox
            VStack(alignment: .leading, spacing: 8) {
                Text("CLÉ POUR CDJ-3000 ET PLATINES PIONEER").font(.system(size: 11, weight: .bold)).tracking(2).foregroundStyle(Theme.muted)
                Text("Tuner prépare tes playlists (BPM, tonalités, hot cues) et rekordbox écrit la clé au format Pioneer officiel. L'export USB de rekordbox est gratuit, sans abonnement.")
                    .font(.system(size: 12)).foregroundStyle(Theme.label).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("PRÉPARER") { if m.writeXML() != nil { m.openRekordbox() } }
                        .buttonStyle(HardwareKeyStyle(lit: true, width: 120, height: 36, corner: 6))
                        .disabled(m.busy)
                    if let x = m.xmlWritten {
                        Button("Voir le fichier") { NSWorkspace.shared.activateFileViewerSelecting([x]) }.buttonStyle(.plain).foregroundStyle(Theme.yellow)
                    }
                }
                Text("Dans rekordbox : Préférences > Avancé > Base de données > rekordbox xml > Bibliothèque importée = ~/Music/Tuner/rekordbox.xml, puis dans l'arbre « rekordbox xml > Tuner », clic droit sur une playlist > Exporter la playlist vers la clé.")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12).background(Theme.card).clipShape(RoundedRectangle(cornerRadius: 8))

            // 2. Secours en dossiers
            VStack(alignment: .leading, spacing: 8) {
                Text("COPIE DE SECOURS EN DOSSIERS").font(.system(size: 11, weight: .bold)).tracking(2).foregroundStyle(Theme.muted)
                HStack(spacing: 10) {
                    Picker("Clé", selection: $m.volume) {
                        if m.volumes.isEmpty { Text("Aucune clé branchée").tag(URL?.none) }
                        ForEach(m.volumes) { v in Text("\(v.name) · \(v.format) · \(USBExportModel.gb(v.free)) libres").tag(URL?.some(v.id)) }
                    }
                    .labelsHidden().frame(maxWidth: 320)
                    Button { m.refreshVolumes() } label: { FAGlyph(code: 0xf2f1, size: 11) }
                        .buttonStyle(HardwareKeyStyle(width: 36, height: 30, corner: 6)).help("Rechercher les clés")
                    Spacer()
                    if m.busy {
                        Button("STOP") { m.cancel() }.buttonStyle(HardwareKeyStyle(width: 70, height: 32, corner: 6))
                    } else {
                        Button("COPIER") { m.copyFolders() }.buttonStyle(HardwareKeyStyle(width: 80, height: 32, corner: 6)).disabled(m.volume == nil)
                        Button("ÉJECTER") { m.eject() }.buttonStyle(HardwareKeyStyle(width: 80, height: 32, corner: 6)).disabled(m.volume == nil)
                    }
                }
                Text("Les fichiers vont dans TUNER/<playlist>/ sur la clé, numérotés dans l'ordre, avec une playlist .m3u8. Lecture en mode dossier sur toutes les platines, sans hot cues.")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                if m.busy { ProgressView(value: m.progress).tint(Theme.red) }
            }
            .padding(12).background(Theme.card).clipShape(RoundedRectangle(cornerRadius: 8))

            if !m.status.isEmpty {
                Text(m.status).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.yellow).lineLimit(2)
            }
        }
        .padding(22)
        .frame(width: 600)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
    }
}
