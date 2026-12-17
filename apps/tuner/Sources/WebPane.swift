import SwiftUI
import WebKit

enum WebService: String, CaseIterable, Identifiable {
    case spotify, youtube, bandcamp
    var id: String { rawValue }
    var title: String {
        switch self { case .spotify: "Spotify"; case .youtube: "YouTube"; case .bandcamp: "Bandcamp" }
    }
    var icon: String {
        switch self { case .spotify: "headphones"; case .youtube: "play.rectangle"; case .bandcamp: "opticaldisc" }
    }
    var home: URL {
        switch self {
        case .spotify: URL(string: "https://open.spotify.com/")!
        case .youtube: URL(string: "https://www.youtube.com/")!
        case .bandcamp: URL(string: "https://mauditemachine.bandcamp.com/")!
        }
    }
}

/// Garde une vue web par service : la lecture continue quand on change d'onglet.
/// Gère aussi les fenêtres de connexion (Google, Facebook, Apple...) que les sites ouvrent en popup.
@MainActor
final class WebStore: NSObject, WKUIDelegate, WKNavigationDelegate, NSWindowDelegate {
    static let shared = WebStore()
    private var views: [WebService: WKWebView] = [:]
    private var popups: [NSWindow] = []

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 720), configuration: configuration)
        popup.customUserAgent = webView.customUserAgent
        popup.uiDelegate = self
        popup.navigationDelegate = self
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 720),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Connexion"
        w.contentView = popup
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        w.makeKeyAndOrderFront(nil)
        popups.append(w)
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let w = popups.first(where: { $0.contentView === webView }) { w.close() }
    }

    func windowWillClose(_ notification: Notification) {
        if let w = notification.object as? NSWindow { popups.removeAll { $0 === w } }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert(); a.messageText = message; a.runModal(); completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = message; a.addButton(withTitle: "OK"); a.addButton(withTitle: "Annuler")
        completionHandler(a.runModal() == .alertFirstButtonReturn)
    }

    /// Ouvre la page courante dans Safari (secours si une connexion refuse la vue intégrée).
    func openInSafari(_ s: WebService) {
        if let url = views[s]?.url ?? Optional(s.home) { NSWorkspace.shared.open(url) }
    }

    func view(for s: WebService) -> WKWebView {
        if let v = views[s] { return v }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.isElementFullscreenEnabled = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.uiDelegate = self
        v.navigationDelegate = self
        v.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15"
        v.allowsBackForwardNavigationGestures = true
        v.setValue(false, forKey: "drawsBackground")
        v.load(URLRequest(url: s.home))
        views[s] = v
        return v
    }
}

struct WebPane: View {
    let service: WebService
    @State private var reloadTick = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(service.title.uppercased()).font(.system(size: 16, weight: .bold)).tracking(3)
                Spacer()
                Button { WebStore.shared.view(for: service).goBack() } label: { Image(systemName: "chevron.left") }
                    .help("Retour")
                Button { WebStore.shared.view(for: service).goForward() } label: { Image(systemName: "chevron.right") }
                    .help("Suivant")
                Button { WebStore.shared.view(for: service).reload() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Recharger")
                Button { WebStore.shared.view(for: service).load(URLRequest(url: service.home)) } label: { Image(systemName: "house") }
                    .help("Accueil")
                Button { WebStore.shared.openInSafari(service) } label: { Image(systemName: "safari") }
                    .help("Ouvrir dans Safari")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Theme.panel)
            WebHost(service: service).id(service)
        }
    }
}

struct WebHost: NSViewRepresentable {
    let service: WebService
    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        if WebStore.shared.view(for: service).superview !== nsView { attach(to: nsView) }
    }
    private func attach(to container: NSView) {
        let web = WebStore.shared.view(for: service)
        web.removeFromSuperview()
        web.frame = container.bounds
        web.autoresizingMask = [.width, .height]
        container.addSubview(web)
    }
}
