import SwiftUI
import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    /// Sauvegarde les connexions web (cookies) avant de quitter.
    private var quitting = false
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitting = false
        Library.shared.saveIfPending()
        TrackMetaStore.shared.saveIfPending()
        DecksEngine.shared.finishRecordings()
        DeckAnalysisCache.shared.flush()
        Disk.queue.sync {}      // les sauvegardes en cours se terminent
        Task { @MainActor in await WebStore.shared.saveCookies(); self.finishQuit() }
        // un minuteur de la boucle d'événements : il passe même si la file principale est occupée à quitter
        let t = Timer(timeInterval: 2, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.finishQuit() } }
        RunLoop.main.add(t, forMode: .common)
        return .terminateLater
    }
    private func finishQuit() {
        guard !quitting else { return }
        quitting = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }
    /// Retour de la connexion Spotify faite dans Chrome (tuner-login://spotify?code=...).
    /// Capté ici avant SwiftUI, pour ne pas ouvrir une deuxième fenêtre.
    func applicationWillFinishLaunching(_ notification: Notification) { installURLHandler(); freeSearchField() }
    func applicationDidFinishLaunching(_ notification: Notification) {
        installURLHandler()   // reposé après SwiftUI, qui installe aussi le sien
        SpotifyApp.shared.start()
        WebStore.shared.prepareCookies()
    }
    /// À l'ouverture, macOS pose le curseur dans Rechercher : la barre d'espace y écrivait au lieu de lancer la lecture,
    /// et ce curseur qui clignote faisait travailler l'affichage sans arrêt. Le champ attend maintenant un clic.
    private var firstKey: NSObjectProtocol?
    private func freeSearchField() {
        firstKey = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let w = NSApp.keyWindow else { return }
                if let o = self.firstKey { NotificationCenter.default.removeObserver(o); self.firstKey = nil }
                for s in [0.0, 0.3] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + s) {
                        guard let t = w.firstResponder as? NSTextView, t.isFieldEditor, t.string.isEmpty else { return }
                        w.makeFirstResponder(nil)
                    }
                }
            }
        }
    }
    private func installURLHandler() {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }
    @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue, let url = URL(string: s) else { return }
        if url.scheme == SpotifyAuth.scheme {
            Task { @MainActor in
                NSApp.activate(ignoringOtherApps: true)
                await SpotifyAuth.shared.handleCallback(url)
            }
        } else if url.isFileURL {
            Library.shared.importURLs([url], playFirst: true)
        }
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        Library.shared.importURLs(urls, playFirst: true)
    }
}

@main
struct TunerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    // l'App n'observe pas la bibliothèque ni le lecteur (chaque changement réévaluait toute la scène)
    private let library = Library.shared
    private let player = Player.shared
    @StateObject private var appearance = Appearance.shared

    init() { FA.register() }   // polices Font Awesome avant le premier dessin

    var body: some Scene {
        WindowGroup("Tuner") {
            ContentView()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(appearance)
                .preferredColorScheme(.dark)
                .font(.jak(13))   // Plus Jakarta Sans partout (Mika, 21 déc.)
                .frame(minWidth: 980, minHeight: 620)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Ouvrir des fichiers ou un dossier...") { library.openPanel() }
                    .keyboardShortcut("o")
            }
            CommandMenu("Lecture") {
                // la barre d'espace est gérée par SpaceKey (une seule bascule, sans passer par le site web)
                PlayPauseCommand()
                InfoCommand()
                Button("Suivant") { player.next() }
                    .keyboardShortcut(.rightArrow, modifiers: [.command])
                Button("Précédent") { player.previous() }
                    .keyboardShortcut(.leftArrow, modifiers: [.command])
                Divider()
                Button("Volume +") { player.setVolume(min(1, player.volume + 0.1)) }
                    .keyboardShortcut(.upArrow, modifiers: [.command])
                Button("Volume -") { player.setVolume(max(0, player.volume - 0.1)) }
                    .keyboardShortcut(.downArrow, modifiers: [.command])
            }
        }
        Window("Infos du morceau", id: "info") {
            InfoWindow().environmentObject(player).preferredColorScheme(.dark).font(.jak(13))
        }
        .windowResizability(.contentSize)
        Settings {
            ColorSettings().environmentObject(appearance).preferredColorScheme(.dark).font(.jak(13)).padding(24).frame(width: 460)
        }
    }
}

/// Couleurs choisies par l'utilisateur (Réglages, Cmd + virgule, ou touche COUL).
@MainActor
final class Appearance: ObservableObject {
    static let shared = Appearance()
    static let defaultAccent = "FF3D2E"   // rouge des touches MM-RYTM
    static let defaultHighlight = "FFD900" // jaune des LED MM-RYTM
    static let presets: [(name: String, accent: String, highlight: String)] = [
        ("MM-RYTM", "FF3D2E", "FFD900"),
        ("Orange", "FF7A2E", "FFD900"),
        ("Acide", "B6FF2E", "FFFFFF"),
        ("Cyan", "2ED8FF", "FFD900"),
        ("Violet", "9B5CFF", "2ED8FF"),
        ("Rose", "FF2E8A", "FFD900"),
        ("Blanc", "F2F2F2", "FF3D2E")
    ]

    @Published var accentHex: String { didSet { UserDefaults.standard.set(accentHex, forKey: "accentHex") } }
    @Published var highlightHex: String { didSet { UserDefaults.standard.set(highlightHex, forKey: "highlightHex") } }

    init() {
        accentHex = UserDefaults.standard.string(forKey: "accentHex") ?? Appearance.defaultAccent
        highlightHex = UserDefaults.standard.string(forKey: "highlightHex") ?? Appearance.defaultHighlight
    }
    var accent: Color { Color(hex: accentHex) }
    var highlight: Color { Color(hex: highlightHex) }
    var key: String { accentHex + highlightHex }
}

extension Color {
    init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
    var hex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return String(format: "%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

enum Theme {
    // Palette des faces MM-RYTM / MM-ARP (v3.css), couleurs modifiables dans Réglages
    static var red: Color { Color(hex: UserDefaults.standard.string(forKey: "accentHex") ?? "FF3D2E") }        // touche allumée, waveform jouée
    static var yellow: Color { Color(hex: UserDefaults.standard.string(forKey: "highlightHex") ?? "FFD900") }  // LED, sélection
    static var accent: Color { red }
    static let bg = Color(red: 0.067, green: 0.067, blue: 0.071)
    static let panel = Color(red: 0.09, green: 0.09, blue: 0.094)
    static let card = Color(red: 0.11, green: 0.11, blue: 0.118)
    static let selected = Color(red: 0.17, green: 0.17, blue: 0.18)
    static let muted = Color(red: 0.63, green: 0.63, blue: 0.63)
    static let label = Color(red: 0.86, green: 0.86, blue: 0.86)
    static let barIdle = Color(red: 0.2, green: 0.2, blue: 0.21)
}


/// Cmd + I : les infos techniques du morceau (fenêtre ouverte aussi depuis le menu hamburger).
struct InfoCommand: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Infos du morceau") { InfoTarget.shared.path = nil; openWindow(id: "info") }.keyboardShortcut("i", modifiers: [.command])
    }
}

/// Morceau choisi par clic droit > Infos du morceau (nil = le morceau qui joue).
@MainActor
final class InfoTarget: ObservableObject {
    static let shared = InfoTarget()
    @Published var path: String?
    @Published var title = ""
}

struct InfoWindow: View {
    @EnvironmentObject var player: Player
    @ObservedObject private var target = InfoTarget.shared
    var body: some View {
        Group {
            if let p = target.path {
                let u = URL(fileURLWithPath: p)
                TrackInfoView(now: NowPlaying(title: target.title, subtitle: "", url: u, isLive: false,
                                              trackID: nil, radioID: nil, kind: .audio)).id(u)
            } else if let n = player.now, player.web == nil {
                TrackInfoView(now: n).id(n.url)
            } else {
                Text("Lance un morceau local pour voir ses infos.").foregroundStyle(Theme.muted).padding(40)
            }
        }
        .background(Theme.bg)
        .background(WindowFitter())
    }
}

/// Entrée Lecture / Pause du menu : seule à suivre l'état de lecture.
struct PlayPauseCommand: View {
    @ObservedObject private var player = Player.shared
    var body: some View {
        Button(player.isPlaying ? "Pause (espace)" : "Lecture (espace)") { SpaceKey.toggle() }
    }
}
