import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func application(_ application: NSApplication, open urls: [URL]) {
        Library.shared.importURLs(urls, playFirst: true)
    }
}

@main
struct TunerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var library = Library.shared
    @StateObject private var player = Player.shared

    var body: some Scene {
        WindowGroup("Tuner") {
            ContentView()
                .environmentObject(library)
                .environmentObject(player)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .frame(minWidth: 980, minHeight: 620)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Ouvrir des fichiers ou un dossier...") { library.openPanel() }
                    .keyboardShortcut("o")
            }
            CommandMenu("Lecture") {
                Button(player.isPlaying ? "Pause" : "Lecture") { player.togglePlay() }
                    .keyboardShortcut(.space, modifiers: [])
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
    }
}

enum Theme {
    static let accent = Color(red: 1.0, green: 0.478, blue: 0.18)
    static let bg = Color(red: 0.051, green: 0.051, blue: 0.059)
    static let panel = Color(red: 0.078, green: 0.078, blue: 0.09)
    static let card = Color(red: 0.083, green: 0.083, blue: 0.094)
    static let selected = Color(red: 0.149, green: 0.133, blue: 0.122)
    static let muted = Color(red: 0.54, green: 0.525, blue: 0.5)
    static let barIdle = Color(red: 0.23, green: 0.215, blue: 0.2)
}
