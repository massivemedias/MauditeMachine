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
        .defaultSize(width: 1280, height: 820)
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
    // Palette des faces MM-RYTM / MM-ARP (v3.css)
    static let red = Color(red: 1.0, green: 0.239, blue: 0.18)        // #FF3D2E, touche allumée
    static let yellow = Color(red: 1.0, green: 0.851, blue: 0.0)      // #FFD900, LED / sélection
    static let accent = red
    static let bg = Color(red: 0.067, green: 0.067, blue: 0.071)
    static let panel = Color(red: 0.09, green: 0.09, blue: 0.094)
    static let card = Color(red: 0.11, green: 0.11, blue: 0.118)
    static let selected = Color(red: 0.17, green: 0.17, blue: 0.18)
    static let muted = Color(red: 0.63, green: 0.63, blue: 0.63)
    static let label = Color(red: 0.86, green: 0.86, blue: 0.86)
    static let barIdle = Color(red: 0.2, green: 0.2, blue: 0.21)
}
