import AppKit
import SwiftUI

/// Double-clic sur la barre du haut : agrandit la fenêtre à tout l'écran utile,
/// ou la ramène à sa taille d'avant si elle est déjà agrandie (Mika, 21 déc.).
/// Moniteur local plutôt qu'un geste SwiftUI : le haut de la barre est couvert par la barre de titre
/// invisible du système, qui garde les clics pour elle.
@MainActor
enum HeaderZoom {
    fileprivate static weak var bar: NSView?
    fileprivate static let controls = NSHashTable<NSView>.weakObjects()
    /// Le nom "Tuner" : simple clic pris ici aussi, la barre de titre du système en garderait une partie.
    fileprivate static weak var home: NSView?
    fileprivate static var homeAction: (() -> Void)?
    private static var homeArmed = false
    private static var monitor: Any?
    private static var armed = false
    private static let savedKey = "windowFrameBeforeZoom"

    fileprivate static func setup() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { e in
            // les événements souris arrivent sur le fil principal
            return MainActor.assumeIsolated { () -> NSEvent? in
                if e.type == .leftMouseDown {
                    homeArmed = onHome(e)
                    if homeArmed { armed = false; return nil }
                    armed = e.clickCount == 2 && onBar(e)
                    return armed ? nil : e
                }
                if homeArmed {
                    homeArmed = false
                    if onHome(e) { e.window?.makeKeyAndOrderFront(nil); homeAction?() }
                    return nil
                }
                guard armed else { return e }
                armed = false
                if let w = bar?.window { toggle(w) }
                return nil
            }
        }
    }

    private static func onHome(_ e: NSEvent) -> Bool {
        guard let home, let w = home.window, e.window === w, w.attachedSheet == nil else { return false }
        return home.bounds.contains(home.convert(e.locationInWindow, from: nil))
    }

    /// Dans la barre, mais ni sur une touche, ni sur la recherche, ni sur les trois ronds de la fenêtre.
    private static func onBar(_ e: NSEvent) -> Bool {
        guard let bar, let w = bar.window, e.window === w, w.attachedSheet == nil else { return false }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { w.standardWindowButton($0) }
        func inside(_ v: NSView) -> Bool { v.bounds.contains(v.convert(e.locationInWindow, from: nil)) }
        return inside(bar) && !buttons.contains(where: inside)
            && !controls.allObjects.contains { $0.window === w && inside($0) }
    }

    private static func toggle(_ w: NSWindow) {
        if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil); return }
        guard let vis = (w.screen ?? NSScreen.main)?.visibleFrame else { return }
        if !isFull(w.frame, vis) {
            UserDefaults.standard.set(NSStringFromRect(w.frame), forKey: savedKey)
            w.setFrame(vis, display: true, animate: true)
            return
        }
        var f = NSRectFromString(UserDefaults.standard.string(forKey: savedKey) ?? "")
        // jamais agrandie par nous (ou écran plus petit depuis) : une taille normale
        if f.isEmpty || f.width > vis.width || f.height > vis.height || isFull(f, vis) {
            f.size = NSSize(width: min(1280, vis.width * 0.8), height: min(820, vis.height * 0.8))
            f.origin = NSPoint(x: vis.midX - f.width / 2, y: vis.midY - f.height / 2)
        }
        // toujours entière sur l'écran où elle se trouve
        f.origin.x = max(vis.minX, min(f.minX, vis.maxX - f.width))
        f.origin.y = max(vis.minY, min(f.minY, vis.maxY - f.height))
        w.setFrame(f, display: true, animate: true)
    }

    /// Agrandie, à quelques points près (macOS peut laisser une petite marge).
    private static func isFull(_ f: NSRect, _ vis: NSRect) -> Bool {
        abs(f.minX - vis.minX) < 12 && abs(f.maxX - vis.maxX) < 12 && abs(f.minY - vis.minY) < 12 && abs(f.maxY - vis.maxY) < 12
    }
}

/// Repère invisible : la barre elle-même, ou une commande de la barre où le double-clic ne doit rien agrandir.
private struct HeaderZoomMarker: NSViewRepresentable {
    let isBar: Bool
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        if isBar { HeaderZoom.bar = v; HeaderZoom.setup() } else { HeaderZoom.controls.add(v) }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

/// Repère du nom "Tuner" (retour à la page principale).
private struct HeaderHomeMarker: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        HeaderZoom.home = v; HeaderZoom.homeAction = action; HeaderZoom.setup()
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

extension View {
    func headerHome(_ action: @escaping () -> Void) -> some View { background(HeaderHomeMarker(action: action)) }
    func headerZoomBar() -> some View { background(HeaderZoomMarker(isBar: true)) }
    func headerControl() -> some View { background(HeaderZoomMarker(isBar: false)) }
}
