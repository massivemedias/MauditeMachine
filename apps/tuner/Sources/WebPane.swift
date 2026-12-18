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
    /// Pages de connexion du service lui-même.
    func isLoginPage(_ url: URL) -> Bool {
        let h = url.host?.lowercased() ?? "", p = url.path.lowercased()
        switch self {
        case .spotify: return h == "accounts.spotify.com" || h == "challenge.spotify.com"
        case .youtube: return h == "accounts.google.com"
        case .soundcloud: return h.hasPrefix("secure.") || h.hasPrefix("api-auth.") || p.contains("signin")
        case .bandcamp: return p.contains("login")
        }
    }
    /// Une page du service où l'on est normalement connecté (pour sauvegarder la session).
    func isOwnPage(_ url: URL) -> Bool {
        let h = url.host?.lowercased() ?? ""
        let own: String
        switch self { case .spotify: own = "open.spotify.com"; case .youtube: own = "music.youtube.com"
                      case .soundcloud: own = "soundcloud.com"; case .bandcamp: own = "bandcamp.com" }
        return (h == own || h.hasSuffix("." + own)) && !isLoginPage(url)
    }
    /// Page à recharger quand une connexion Facebook / Google s'est arrêtée chez eux.
    var loginReturn: URL {
        switch self {
        case .spotify: URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2Fcontent-feed")!
        default: home
        }
    }
}

/// Facebook ou Google laissés sur leur propre accueil au lieu de revenir au service.
private func strandedOnProvider(_ url: URL) -> Bool {
    let h = url.host?.lowercased() ?? "", p = url.path.lowercased()
    if h == "facebook.com" || h.hasSuffix(".facebook.com") {
        return ["", "/", "/home.php", "/index.php", "/me", "/feed"].contains(p) || p.hasPrefix("/?")
    }
    if h == "myaccount.google.com" { return true }
    if h == "www.google.com" || h == "google.com" { return p == "/" || p.isEmpty }
    return false
}

/// Sauvegarde des cookies des sites web (Spotify, Facebook, Google...) dans
/// ~/Library/Application Support/Tuner/cookies.plist, remis au lancement :
/// la connexion survit à la fermeture de Tuner, même si WebKit ne l'a pas écrite à temps.
@MainActor
enum CookieVault {
    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tuner", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cookies.plist")
    }
    private static var store: WKHTTPCookieStore { WKWebsiteDataStore.default().httpCookieStore }

    static func save() async {
        let cookies = await store.allCookies()
        let year = Date().addingTimeInterval(365 * 86400)
        let list: [[String: Any]] = cookies.compactMap { c in
            guard let props = c.properties else { return nil }
            var d: [String: Any] = [:]
            for (k, v) in props {
                switch v {
                case let x as String: d[k.rawValue] = x
                case let x as Date: d[k.rawValue] = x
                case let x as NSNumber: d[k.rawValue] = x
                case let x as URL: d[k.rawValue] = x.absoluteString
                default: break
                }
            }
            // Cookie de session : on le garde un an, pour ne jamais être déconnecté.
            if c.expiresDate == nil { d[HTTPCookiePropertyKey.expires.rawValue] = year; d.removeValue(forKey: HTTPCookiePropertyKey.discard.rawValue) }
            return d
        }
        guard !list.isEmpty,
              let data = try? PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0) else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// Remet seulement les cookies absents (jamais par-dessus une valeur plus récente).
    static func restore() async {
        guard let data = try? Data(contentsOf: file),
              let list = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [[String: Any]] else { return }
        let existing = Set(await store.allCookies().map { "\($0.domain)|\($0.path)|\($0.name)" })
        for d in list {
            var props: [HTTPCookiePropertyKey: Any] = [:]
            for (k, v) in d { props[HTTPCookiePropertyKey(k)] = v }
            guard let c = HTTPCookie(properties: props) else { continue }
            if let e = c.expiresDate, e < Date() { continue }
            if existing.contains("\(c.domain)|\(c.path)|\(c.name)") { continue }
            await store.setCookie(c)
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
    private var popupOwner: [ObjectIdentifier: WebService] = [:]
    private var loginStarted: [WebService: Date] = [:]
    private var lastReturn: [WebService: Date] = [:]
    private var autoFacebook = false
    private var cookiesReady = false
    private var cookiesLoading = false
    private var pendingLoads: [(WKWebView, URL)] = []
    private var saveTask: Task<Void, Never>?

    private func service(of v: WKWebView) -> WebService? {
        views.first(where: { $0.value === v })?.key ?? popupOwner[ObjectIdentifier(v)]
    }

    /// Remet les cookies sauvegardés avant de charger le moindre site.
    func prepareCookies() {
        guard !cookiesReady, !cookiesLoading else { return }
        cookiesLoading = true
        Task { @MainActor in
            await CookieVault.restore()
            cookiesReady = true
            for (v, u) in pendingLoads { v.load(URLRequest(url: u)) }
            pendingLoads = []
            Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
                Task { @MainActor in await CookieVault.save() }
            }
        }
    }

    func saveCookies() async { if cookiesReady { await CookieVault.save() } }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { await saveCookies() }
        }
    }

    /// Une connexion par Facebook / Google qui reste coincée chez eux : on revient au service.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let s = service(of: webView), let url = webView.url else { return }
        if s.isLoginPage(url) {
            loginStarted[s] = Date()
            if s == .spotify, autoFacebook, webView === views[s] {
                autoFacebook = false
                // Facebook est maintenant connecté : on reclique "Continuer avec Facebook".
                let js = """
                (function(n){ function go(){ var b = document.querySelector('[data-testid=facebook-login]') ||
                  Array.from(document.querySelectorAll('button,a')).find(function(e){ return /facebook/i.test(e.textContent); });
                  if (b) { b.click(); } else if (n-- > 0) { setTimeout(go, 500); } } go(); })(20);
                """
                webView.evaluateJavaScript(js, completionHandler: nil)
            }
            return
        }
        if s.isOwnPage(url) { scheduleSave(); return }
        guard strandedOnProvider(url), let t = loginStarted[s], Date().timeIntervalSince(t) < 900 else { return }
        if let r = lastReturn[s], Date().timeIntervalSince(r) < 90 { return }   // pas de boucle
        lastReturn[s] = Date()
        loginStarted[s] = nil
        autoFacebook = s == .spotify && (url.host ?? "").contains("facebook")
        if let w = popups.first(where: { $0.contentView === webView }) {
            popupOwner.removeValue(forKey: ObjectIdentifier(webView)); w.close()
        }
        view(for: s).load(URLRequest(url: s.loginReturn))
    }

    enum Command { case toggle, next, previous, seek(Double), pause }

    /// Note chaque élément audio/vidéo qui joue, même hors de la page (Spotify en crée un détaché).
    private static let hook = """
    (function(){
      if (window.__tunerHook) return; window.__tunerHook = 1; window.__tunerMedia = [];
      var op = HTMLMediaElement.prototype.play;
      HTMLMediaElement.prototype.play = function(){
        if (window.__tunerMedia.indexOf(this) < 0) window.__tunerMedia.push(this);
        return op.apply(this, arguments);
      };
    })();
    """

    /// Lit titre / artiste / pochette / temps chaque seconde : barre de lecture de Spotify,
    /// sinon mediaSession et l'élément audio ou vidéo.
    private static let watcher = """
    (function(){
      if (window.__tuner) return; window.__tuner = 1;
      function media(){
        var a = Array.from(document.querySelectorAll('video,audio'));
        (window.__tunerMedia || []).forEach(function(e){ if (a.indexOf(e) < 0) a.push(e); });
        return a;
      }
      function q(sel){ return document.querySelector(sel); }
      function txt(sel){ var e = q(sel); return e ? (e.textContent || '').trim() : ''; }
      function secs(t){
        if (!t) return 0; var n = t.replace('-', '').split(':').map(Number);
        return n.reduce(function(a, b){ return a * 60 + (isNaN(b) ? 0 : b); }, 0);
      }
      setInterval(function(){
        try {
          var els = media();
          var el = els.find(function(e){ return !e.paused && !e.ended; }) || els.find(function(e){ return e.currentSrc || e.src; });
          var m = navigator.mediaSession && navigator.mediaSession.metadata;
          var playing = !!(el && !el.paused && !el.ended) || (navigator.mediaSession && navigator.mediaSession.playbackState === 'playing');
          var t = m ? (m.title || '') : '', a = m ? (m.artist || '') : '', art = '';
          if (m && m.artwork && m.artwork.length) art = m.artwork[m.artwork.length - 1].src || '';
          var c = el ? el.currentTime : 0, d = (el && isFinite(el.duration)) ? el.duration : 0;
          // Spotify : la barre « en cours » de la page fait foi
          var bar = q('[data-testid=now-playing-widget]');
          if (bar) {
            var bt = txt('[data-testid=context-item-info-title]'), ba = txt('[data-testid=context-item-info-subtitles]');
            if (bt) { t = bt; a = ba || a; }
            var img = bar.querySelector('img'); if (img && img.src) art = img.src;
            var pos = txt('[data-testid=playback-position]'), dur = txt('[data-testid=playback-duration]');
            if (dur) { c = secs(pos); d = secs(dur); }
            var pp = q('[data-testid=control-button-playpause]');
            if (pp) {
              var lab = (pp.getAttribute('aria-label') || '').toLowerCase();
              playing = /pause/.test(lab);
            }
          }
          if (!t) t = document.title;
          window.webkit.messageHandlers.tuner.postMessage({ t: t, a: a, p: playing, r: art, c: c, d: d });
        } catch(e) {}
      }, 1000);
    })();
    """

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let d = message.body as? [String: Any],
              let s = views.first(where: { $0.value.configuration.userContentController === ucc })?.key else { return }
        let w = WebNow(service: s, title: d["t"] as? String ?? "", artist: d["a"] as? String ?? "",
                       playing: d["p"] as? Bool ?? false, time: d["c"] as? Double ?? 0, duration: d["d"] as? Double ?? 0,
                       art: d["r"] as? String ?? "")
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
        let media = "Array.from(document.querySelectorAll('video,audio')).concat(window.__tunerMedia||[]).find(function(e){return e.currentSrc||e.src;})"
        let js: String
        switch c {
        case .toggle: js = "var b=document.querySelector('\(sel.toggle)'); if(b){b.click()} else {var e=\(media); if(e){e.paused?e.play():e.pause()}}"
        case .pause: js = "Array.from(document.querySelectorAll('video,audio')).concat(window.__tunerMedia||[]).forEach(function(e){e.pause()})"
        case .next: js = "var b=document.querySelector('\(sel.next)'); if(b){b.click()}"
        case .previous: js = "var b=document.querySelector('\(sel.prev)'); if(b){b.click()}"
        case .seek(let f): js = """
            var r = document.querySelector('[data-testid=playback-progressbar] input[type=range]');
            if (r) {
              var set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
              set.call(r, String(Math.round((Number(r.max) || 0) * \(f))));
              r.dispatchEvent(new Event('input', { bubbles: true })); r.dispatchEvent(new Event('change', { bubbles: true }));
            } else { var e = \(media); if (e && isFinite(e.duration)) { e.currentTime = e.duration * \(f); } }
            """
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
        if let s = service(of: webView) { popupOwner[ObjectIdentifier(popup)] = s }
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
        if let w = notification.object as? NSWindow {
            if let v = w.contentView as? WKWebView {
                let owner = popupOwner.removeValue(forKey: ObjectIdentifier(v))
                // Popup de connexion fermée : on recharge le service pour afficher la session.
                if let s = owner, let main = views[s], let u = main.url, s.isLoginPage(u) {
                    main.load(URLRequest(url: s.home))
                }
            }
            popups.removeAll { $0 === w }
            scheduleSave()
        }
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
        cfg.userContentController.addUserScript(WKUserScript(source: WebStore.hook, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.addUserScript(WKUserScript(source: WebStore.watcher, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        cfg.userContentController.add(self, name: "tuner")
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.uiDelegate = self
        v.navigationDelegate = self
        v.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15"
        v.allowsBackForwardNavigationGestures = true
        v.setValue(false, forKey: "drawsBackground")
        views[s] = v
        if cookiesReady { v.load(URLRequest(url: s.home)) } else { pendingLoads.append((v, s.home)); prepareCookies() }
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
