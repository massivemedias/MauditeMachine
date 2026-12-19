import AppKit
import WebKit

/// Barre d'espace = Lecture / Pause, partout dans Tuner, une seule fois par pression.
/// Avant, la touche passait aussi au site web ou à la touche qui avait le focus :
/// la lecture partait puis se coupait aussitôt. On l'intercepte ici avant tout le monde.
@MainActor
enum SpaceKey {
    private static var monitor: Any?

    static func setup() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard e.keyCode == 49 else { return e }
            let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
            guard mods.isEmpty else { return e }
            // les événements clavier arrivent sur le fil principal
            return MainActor.assumeIsolated { () -> NSEvent? in
                if typing(in: e.window ?? NSApp.keyWindow) { return e }
                if !e.isARepeat { toggle() }   // touche maintenue : une seule bascule
                return nil
            }
        }
    }

    /// Lecture / Pause selon l'écran : Editor, MM-DECKS (dernière platine) ou lecteur.
    static func toggle() {
        if AppMode.shared.editor { EditorModel.shared.togglePlay() }
        else if AppMode.shared.decks { DecksUI.spaceKey() }
        else { Player.shared.togglePlay() }
    }

    /// Un champ de texte a le focus : l'espace reste un espace.
    private static func typing(in w: NSWindow?) -> Bool {
        guard let r = w?.firstResponder else { return false }
        if let t = r as? NSText, t.isEditable { return true }
        var v = r as? NSView
        while let cur = v {
            if let wv = cur as? WKWebView { return WebStore.shared.wantsSpace(wv) }
            v = cur.superview
        }
        return false
    }
}
