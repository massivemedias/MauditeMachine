import SwiftUI
import WebKit

enum WebService: String, CaseIterable, Identifiable {
    case spotify, youtube, soundcloud, bandcamp
    var id: String { rawValue }
    var title: String {
        switch self { case .spotify: "Spotify"; case .youtube: "YouTube Music"; case .soundcloud: "SoundCloud"; case .bandcamp: "Bandcamp" }
    }
    var icon: String {
        switch self { case .spotify: "headphones"; case .youtube: "play.rectangle"; case .soundcloud: "cloud"; case .bandcamp: "opticaldisc" }
    }
    var home: URL {
        switch self {
        case .spotify: URL(string: "https://open.spotify.com/content-feed")!   // nouveautés des artistes suivis
        case .youtube: URL(string: "https://music.youtube.com/")!
        case .soundcloud: URL(string: "https://soundcloud.com/discover")!
        case .bandcamp: URL(string: "https://bandcamp.com/")!
        }
    }
}

/// Garde une vue web par service : la lecture continue quand on change d'onglet.
/// Gère aussi les fenêtres de connexion (Google, Facebook, Apple...) que les sites ouvrent en popup.
@MainActor
final class WebStore: NSObject, WKUIDelegate, WKNavigationDelegate, NSWindowDelegate, WKScriptMessageHandler {
    static let shared = WebStore()
    private var views: [WebService: WKWebView] = [:]
    private var popups: [NSWindow] = []

    enum Command { case toggle, next, previous, seek(Double), pause }

    /// Lit titre / artiste (mediaSession) et l'état de l'élément audio ou vidéo, chaque seconde.
    private static let watcher = """
    (function(){
      if (window.__tuner) return; window.__tuner = 1;
      function media(){ return Array.from(document.querySelectorAll('video,audio')); }
      setInterval(function(){
        try {
          var els = media();
          var el = els.find(function(e){ return !e.paused && !e.ended; }) || els.find(function(e){ return e.currentSrc; });
          var m = navigator.mediaSession && navigator.mediaSession.metadata;
          var playing = !!(el && !el.paused && !el.ended);
          window.webkit.messageHandlers.tuner.postMessage({
            t: m ? (m.title || '') : document.title, a: m ? (m.artist || '') : '',
            p: playing, c: el ? el.currentTime : 0, d: (el && isFinite(el.duration)) ? el.duration : 0
          });
        } catch(e) {}
      }, 1000);
    })();
    """

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let d = message.body as? [String: Any],
              let s = views.first(where: { $0.value.configuration.userContentController === ucc })?.key else { return }
        let w = WebNow(service: s, title: d["t"] as? String ?? "", artist: d["a"] as? String ?? "",
                       playing: d["p"] as? Bool ?? false, time: d["c"] as? Double ?? 0, duration: d["d"] as? Double ?? 0)
        if s == .spotify, w.playing { SpotifyApp.shared.isSource = false }   // le lecteur web reprend la main
        if s == .spotify, SpotifyApp.shared.isDriving { return }
        Player.shared.webUpdate(w)
    }

    /// Boutons de chaque site, puis l'élément média en secours.
    func control(_ s: WebService, _ c: Command) {
        if s == .spotify, SpotifyApp.shared.isDriving { SpotifyApp.shared.control(c); return }
        guard let v = views[s] else { return }
        let sel: (toggle: String, next: String, prev: String)
        switch s {
        case .spotify: sel = ("[data-testid=control-button-playpause]", "[data-testid=control-button-skip-forward]", "[data-testid=control-button-skip-back]")
        case .youtube: sel = ("#play-pause-button", ".next-button", ".previous-button")
        case .soundcloud: sel = (".playControls__play", ".skipControl__next", ".skipControl__previous")
        case .bandcamp: sel = (".playbutton, .play-pause, .playpause", ".nextbutton, .next-track", ".prevbutton, .prev-track")
        }
        let media = "Array.from(document.querySelectorAll('video,audio')).find(function(e){return e.currentSrc;})"
        let js: String
        switch c {
        case .toggle: js = "var b=document.querySelector('\(sel.toggle)'); if(b){b.click()} else {var e=\(media); if(e){e.paused?e.play():e.pause()}}"
        case .pause: js = "Array.from(document.querySelectorAll('video,audio')).forEach(function(e){e.pause()})"
        case .next: js = "var b=document.querySelector('\(sel.next)'); if(b){b.click()}"
        case .previous: js = "var b=document.querySelector('\(sel.prev)'); if(b){b.click()}"
        case .seek(let f): js = "var e=\(media); if(e&&isFinite(e.duration)){e.currentTime=e.duration*\(f)}"
        }
        v.evaluateJavaScript(js, completionHandler: nil)
    }

    func pauseAll() {
        for s in views.keys where s != .spotify || !SpotifyApp.shared.isDriving { control(s, .pause) }
        SpotifyApp.shared.pauseIfPlaying()
    }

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
        cfg.userContentController.addUserScript(WKUserScript(source: WebStore.watcher, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        cfg.userContentController.add(self, name: "tuner")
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
