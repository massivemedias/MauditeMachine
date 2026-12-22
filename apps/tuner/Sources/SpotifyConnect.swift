import Foundation
import AppKit
import SwiftUI
import CryptoKit

// Connexion Spotify par Chrome (OAuth PKCE, sans secret) + pilotage de l'app Spotify par AppleScript.
// La connexion ne sert qu'à lire les sorties des artistes suivis ; la lecture passe par l'app Spotify
// (pas de DRM à contourner, pas besoin de Premium pour l'API de lecture).

struct SpotifyRelease: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var artist: String
    var date: String
    var type: String
    var image: String?
    var uri: String
}

@MainActor
final class SpotifyAuth: ObservableObject {
    static let shared = SpotifyAuth()
    static let scheme = "tuner-login"
    static let redirect = "tuner-login://spotify"

    @Published var clientID: String = UserDefaults.standard.string(forKey: "sp.clientID") ?? "" {
        didSet { UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sp.clientID") }
    }
    @Published private(set) var connected = UserDefaults.standard.string(forKey: "sp.refresh") != nil
    @Published var message = ""
    @Published var releases: [SpotifyRelease] = []
    @Published var loading = false

    private var verifier = ""
    private var state = ""
    private let d = UserDefaults.standard

    init() { loadCache() }

    // MARK: Connexion

    func login() {
        let cid = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cid.isEmpty else { message = "Colle d'abord ton Client ID."; return }
        verifier = Self.random(64)
        state = Self.random(16)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            .init(name: "client_id", value: cid),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: Self.redirect),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "state", value: state),
            .init(name: "scope", value: "user-follow-read user-read-playback-state user-read-currently-playing user-library-read")
        ]
        guard let url = c.url else { return }
        message = "Connecte-toi dans Chrome, puis clique « Ouvrir Tuner »."
        Self.openInChrome(url)
    }

    func handleCallback(_ url: URL) async {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func q(_ k: String) -> String? { items.first { $0.name == k }?.value }
        if let e = q("error") { message = "Spotify a refusé la connexion (\(e))."; return }
        guard let code = q("code"), q("state") == state, !verifier.isEmpty else { message = "Connexion expirée, recommence."; return }
        let ok = await token([
            "grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect,
            "client_id": clientID, "code_verifier": verifier
        ])
        verifier = ""
        if ok {
            message = ""
            await refreshReleases(force: true)
        }
    }

    func logout() {
        for k in ["sp.access", "sp.refresh", "sp.expiry"] { d.removeObject(forKey: k) }
        connected = false
        releases = []
    }

    /// Échange ou rafraîchit le jeton. Le jeton de rafraîchissement est gardé : on ne se déconnecte jamais tout seul.
    private func token(_ form: [String: String]) async -> Bool {
        var r = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = form.map { "\($0.key)=\($0.value.formEncoded)" }.joined(separator: "&").data(using: .utf8)
        guard let (data, resp) = try? await URLSession.shared.data(for: r) else {
            message = "Pas de réseau."; return false
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = j["access_token"] as? String else {
            if code == 400 || code == 401 {
                // Jeton révoqué (mot de passe changé, accès retiré) : seule vraie raison de se reconnecter.
                if form["grant_type"] == "refresh_token" { logout(); message = "Spotify demande de te reconnecter." }
                else { message = "Connexion refusée. Vérifie le Client ID et l'adresse de redirection." }
            }
            return false
        }
        d.set(access, forKey: "sp.access")
        if let rt = j["refresh_token"] as? String { d.set(rt, forKey: "sp.refresh") }
        d.set(Date().addingTimeInterval(Double(j["expires_in"] as? Int ?? 3600) - 60), forKey: "sp.expiry")
        connected = true
        return true
    }

    private func accessToken() async -> String? {
        if let a = d.string(forKey: "sp.access"), let exp = d.object(forKey: "sp.expiry") as? Date, exp > Date() { return a }
        guard let rt = d.string(forKey: "sp.refresh") else { return nil }
        guard await token(["grant_type": "refresh_token", "refresh_token": rt, "client_id": clientID]) else { return nil }
        return d.string(forKey: "sp.access")
    }

    private func get(_ path: String) async -> [String: Any]? {
        for _ in 0..<3 {
            guard let tok = await accessToken() else { return nil }
            let url = path.hasPrefix("http") ? URL(string: path)! : URL(string: "https://api.spotify.com/v1" + path)!
            var r = URLRequest(url: url)
            r.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            guard let (data, resp) = try? await URLSession.shared.data(for: r), let h = resp as? HTTPURLResponse else { return nil }
            if h.statusCode == 429 {
                let wait = Double(h.value(forHTTPHeaderField: "Retry-After") ?? "2") ?? 2
                try? await Task.sleep(nanoseconds: UInt64(min(wait, 10) * 1_000_000_000))
                continue
            }
            if h.statusCode == 401 { d.removeObject(forKey: "sp.expiry"); continue }
            guard h.statusCode == 200 else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        return nil
    }

    // MARK: Nouveautés des artistes suivis

    func refreshReleases(force: Bool = false) async {
        guard connected, !loading else { return }
        if !force, let at = d.object(forKey: "sp.releasesAt") as? Date, Date().timeIntervalSince(at) < 6 * 3600, !releases.isEmpty { return }
        loading = true
        defer { loading = false }
        var artists: [String] = []
        var next: String? = "/me/following?type=artist&limit=50"
        while let n = next, artists.count < 1000 {
            guard let j = await get(n), let a = j["artists"] as? [String: Any] else { break }
            artists += (a["items"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            next = a["next"] as? String
        }
        if artists.isEmpty { message = "Aucun artiste suivi trouvé sur ton compte Spotify."; return }

        let limit = Calendar.current.date(byAdding: .day, value: -120, to: Date())!
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        let cutoff = f.string(from: limit)
        var found: [String: SpotifyRelease] = [:]
        var i = 0
        while i < artists.count {
            let chunk = Array(artists[i..<min(i + 6, artists.count)])
            i += 6
            let lists = await withTaskGroup(of: [SpotifyRelease].self) { g -> [[SpotifyRelease]] in
                for id in chunk {
                    g.addTask { await self.albums(of: id, after: cutoff) }
                }
                var all: [[SpotifyRelease]] = []
                for await r in g { all.append(r) }
                return all
            }
            for r in lists.joined() { found[r.id] = r }
        }
        releases = found.values.sorted { $0.date > $1.date }
        d.set(Date(), forKey: "sp.releasesAt")
        saveCache()
    }

    private func albums(of artist: String, after cutoff: String) async -> [SpotifyRelease] {
        guard let j = await get("/artists/\(artist)/albums?include_groups=album,single&limit=10"),
              let items = j["items"] as? [[String: Any]] else { return [] }
        return items.compactMap { a in
            guard let id = a["id"] as? String, let date = a["release_date"] as? String,
                  (a["release_date_precision"] as? String) == "day", date >= cutoff else { return nil }
            let names = (a["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            let imgs = (a["images"] as? [[String: Any]] ?? [])
            let img = (imgs.first(where: { ($0["width"] as? Int ?? 0) <= 320 && ($0["width"] as? Int ?? 0) >= 200 }) ?? imgs.first)?["url"] as? String
            return SpotifyRelease(id: id, name: a["name"] as? String ?? "", artist: names.joined(separator: ", "),
                                  date: date, type: a["album_type"] as? String ?? "", image: img,
                                  uri: a["uri"] as? String ?? "spotify:album:\(id)")
        }
    }

    private var cacheURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tuner")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("spotify-releases.json")
    }
    private func saveCache() { try? JSONEncoder().encode(releases).write(to: cacheURL) }
    private func loadCache() {
        if let data = try? Data(contentsOf: cacheURL), let r = try? JSONDecoder().decode([SpotifyRelease].self, from: data) { releases = r }
    }

    // MARK: Outils

    static func openInChrome(_ url: URL) {
        if let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
            NSWorkspace.shared.open([url], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private static func random(_ n: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<n).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

private extension String {
    var formEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}

/// Pilote l'app Spotify du Mac (AppleScript) et remonte le morceau en cours dans la barre de Tuner.
@MainActor
final class SpotifyApp {
    static let shared = SpotifyApp()
    private static let bundleID = "com.spotify.client"
    private var timer: Timer?
    private(set) var lastPlaying = false

    /// Tuner pilote l'app Spotify du Mac (sans compte ni clé) quand c'est elle qui joue en dernier.
    var isSource = false
    var isDriving: Bool { isSource && isRunning }
    var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty }
    var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) != nil }

    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in SpotifyApp.shared.pollIfDue() }
        }
        timer?.tolerance = 0.3
    }

    func start() { _ = timer }

    @discardableResult
    private func run(_ script: String) -> String? {
        guard isRunning else { return nil }
        // scripts compilés une seule fois (le sondage de chaque seconde recompilait tout à chaque fois)
        // si Spotify ne répond plus, on n'attend pas (par défaut macOS attend 2 minutes, Tuner figé pendant ce temps)
        let source = "with timeout of 2 seconds\ntell application \"Spotify\"\n\(script)\nend tell\nend timeout"
        let s: NSAppleScript
        if let c = compiled[source] { s = c } else {
            guard let n = NSAppleScript(source: source) else { return nil }
            var cerr: NSDictionary?
            n.compileAndReturnError(&cerr)
            if compiled.count > 40 { compiled.removeAll() }
            compiled[source] = n
            s = n
        }
        var err: NSDictionary?
        let out: NSAppleEventDescriptor? = s.executeAndReturnError(&err)
        if err != nil { quietUntil = Date().addingTimeInterval(15) }      // pas de réponse : on le laisse tranquille
        return err == nil ? out?.stringValue : nil
    }
    private var quietUntil = Date.distantPast, polls = 0

    /// Chaque seconde quand Spotify joue, toutes les 3 secondes sinon.
    private func pollIfDue() {
        polls += 1
        guard Date() > quietUntil, lastPlaying || polls % 3 == 0 else { return }
        poll()
    }
    private var compiled: [String: NSAppleScript] = [:]

    private func poll() {
        guard isRunning, isSource || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID || lastPlaying || probe() else { return }
        let s = """
        set st to player state as string
        if st is "stopped" then return "stopped"
        set t to current track
        set au to ""
        try
            set au to artwork url of t
        end try
        return st & linefeed & (name of t) & linefeed & (artist of t) & linefeed & ((duration of t) as string) & linefeed & ((player position) as string) & linefeed & au
        """
        guard let out = run(s) else { return }
        let parts = out.components(separatedBy: "\n")
        guard parts.count >= 5 else { return }
        func num(_ x: String) -> Double { Double(x.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0 }
        let playing = parts[0] == "playing"
        lastPlaying = playing
        if playing { isSource = true }
        guard isSource else { return }
        Player.shared.webUpdate(WebNow(service: .spotify, title: parts[1], artist: parts[2], playing: playing,
                                       time: num(parts[4]), duration: num(parts[3]) / 1000,
                                       art: parts.count > 5 ? parts[5].trimmingCharacters(in: .whitespaces) : ""))
    }

    func control(_ c: WebStore.Command) {
        switch c {
        case .toggle: run("playpause")
        case .pause: run("pause")
        case .next: run("next track")
        case .previous: run("previous track")
        case .seek(let f):
            run("set d to (duration of current track) / 1000\nset player position to (d * \(String(format: "%.4f", f)))")
        }
        poll()
    }

    /// Coup d'oeil léger toutes les 6 s : l'app Spotify s'est-elle mise à jouer ?
    private var probeTick = 0
    private func probe() -> Bool {
        probeTick += 1
        guard probeTick % 2 == 0 else { return false }
        return run("return player state as string") == "playing"
    }

    /// Volume de Tuner appliqué à l'app Spotify (0 à 100).
    private var lastVolume = -1
    func setVolume(_ v: Double) {
        let n = Int((v * 100).rounded())
        guard n != lastVolume, isDriving else { return }
        lastVolume = n
        run("set sound volume to \(n)")
    }

    func pauseIfPlaying() { if isDriving && lastPlaying { run("pause"); lastPlaying = false } }

    /// Lance un album ou un single dans l'app Spotify (l'ouvre au besoin).
    func play(_ uri: String) {
        isSource = true
        WebStore.shared.control(.youtube, .pause)
        if isRunning {
            run("play track \"\(uri)\"")
        } else if let u = URL(string: uri) {
            NSWorkspace.shared.open(u)
            Task { @MainActor in
                for _ in 0..<20 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if isRunning { try? await Task.sleep(nanoseconds: 1_500_000_000); run("play track \"\(uri)\""); break }
                }
            }
        }
    }
}

/// Onglet Spotify : les sorties récentes des artistes suivis (lues par l'API), lecture dans l'app Spotify.
struct SpotifyPane: View {
    @ObservedObject private var auth = SpotifyAuth.shared
    @State private var showWeb = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PageTitle("SPOTIFY", size: 14)
                Spacer()
                if auth.connected && !showWeb {
                    Button { Task { await auth.refreshReleases(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                        .help("Recharger les nouveautés").disabled(auth.loading)
                }
                Picker("", selection: $showWeb) {
                    Text("Lecteur").tag(true)
                    Text("Nouveautés").tag(false)
                }
                .pickerStyle(.segmented).frame(width: 190).labelsHidden()
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Theme.panel)
            if showWeb {
                WebHost(service: .spotify).id("spotify-web")
            } else if auth.connected {
                releasesView
            } else {
                SpotifySetup()
            }
        }
        .task { SpotifyApp.shared.start(); await auth.refreshReleases() }
    }

    private var releasesView: some View {
        ScrollView {
            if !SpotifyApp.shared.isInstalled {
                Text("Installe l'app Spotify sur ton Mac pour jouer ces sorties depuis Tuner.")
                    .foregroundStyle(Theme.muted).padding(.top, 12)
            }
            if auth.releases.isEmpty {
                VStack(spacing: 10) {
                    if auth.loading { ProgressView() }
                    Text(auth.loading ? "Je cherche les sorties de tes artistes..." : (auth.message.isEmpty ? "Aucune sortie dans les 4 derniers mois." : auth.message))
                        .foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity).padding(.top, 80)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 18)], spacing: 22) {
                    ForEach(auth.releases) { r in ReleaseCard(release: r) }
                }
                .padding(20)
            }
        }
    }
}

struct ReleaseCard: View {
    let release: SpotifyRelease
    @State private var hover = false
    var body: some View {
        Button { SpotifyApp.shared.play(release.uri) } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    AsyncImage(url: release.image.flatMap(URL.init(string:))) { img in
                        img.resizable().aspectRatio(1, contentMode: .fill)
                    } placeholder: { Rectangle().fill(Color(white: 0.1)) }
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    if hover {
                        Image(systemName: "play.fill").font(.jak(28)).foregroundStyle(.white)
                            .padding(16).background(Circle().fill(Theme.red))
                    }
                }
                Text(release.name).font(.jak(13, .semibold)).lineLimit(1)
                Text(release.artist).font(.jak(12)).foregroundStyle(Theme.label).lineLimit(1)
                Text("\(release.type == "single" ? "Single" : "Album") · \(release.date)")
                    .font(.jak(10)).foregroundStyle(Theme.muted)
            }
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Jouer dans Spotify")
    }
}

/// Première connexion : clé gratuite + connexion dans Chrome.
struct SpotifySetup: View {
    @ObservedObject private var auth = SpotifyAuth.shared
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Connecter Spotify").font(.jak(22, .bold))
                Text("Une seule fois. Tu restes connecté ensuite.").foregroundStyle(Theme.muted)
                step(1, "Ouvre le tableau de bord développeur de Spotify et clique « Create app ».") {
                    Button("Ouvrir dans Chrome") { SpotifyAuth.openInChrome(URL(string: "https://developer.spotify.com/dashboard")!) }
                }
                step(2, "Dans « Redirect URIs », colle cette adresse, puis coche « Web API » et sauvegarde :") {
                    HStack {
                        Text(SpotifyAuth.redirect).font(.jak(13).monospacedDigit()).textSelection(.enabled)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color(white: 0.1)))
                        Button("Copier") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(SpotifyAuth.redirect, forType: .string)
                        }
                    }
                }
                step(3, "Copie le « Client ID » de ton app et colle-le ici :") {
                    TextField("Client ID", text: $auth.clientID).textFieldStyle(.roundedBorder).frame(width: 360)
                }
                step(4, "Connecte-toi dans Chrome, puis accepte d'ouvrir Tuner.") {
                    Button("Se connecter avec Chrome") { auth.login() }
                        .buttonStyle(.borderedProminent)
                        .disabled(auth.clientID.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if !auth.message.isEmpty { Text(auth.message).foregroundStyle(Theme.yellow) }
            }
            .padding(28)
            .frame(maxWidth: 640, alignment: .leading)
        }
    }

    private func step<V: View>(_ n: Int, _ text: String, @ViewBuilder _ content: () -> V) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.jak(13, .bold)).frame(width: 24, height: 24)
                .background(Circle().fill(Theme.red)).foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                content()
            }
        }
    }
}
