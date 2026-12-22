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
    var glyph: FA.Glyph {
        switch self { case .spotify: .spotify; case .youtube: .youtube; case .soundcloud: .soundcloud; case .bandcamp: .bandcamp }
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
    /// Un champ de texte du site a le focus (recherche, login) : la barre d'espace y tape un espace.
    private var editing: Set<WebService> = []

    /// Processus WebKit des sites ouverts (compteur CPU). Propriété privée lue seulement si elle existe.
    var processIDs: [Int32] {
        var out = Set<Int32>()
        let key = "_webProcessIdentifier"
        for v in views.values where v.responds(to: NSSelectorFromString(key)) {
            if let n = v.value(forKey: key) as? NSNumber, n.int32Value > 0 { out.insert(n.int32Value) }
        }
        return Array(out)
    }

    /// Barre d'espace : vrai si la vue web qui a le focus doit garder la touche (champ de saisie, popup de connexion).
    func wantsSpace(_ v: WKWebView) -> Bool {
        guard let s = views.first(where: { $0.value === v })?.key else { return true }
        return editing.contains(s)
    }

    /// Signale à Tuner si un champ éditable du site a le focus.
    private static let focusScript = """
    (function(){
      function ed(){ var e=document.activeElement; if(!e) return false;
        if(e.isContentEditable) return true;
        var t=(e.tagName||'').toLowerCase();
        if(t==='textarea'||t==='select') return true;
        if(t==='input'){ var y=(e.type||'text').toLowerCase(); return ['button','checkbox','radio','range','submit','reset','image','file','color'].indexOf(y)<0; }
        return false; }
      function send(){ try{ window.webkit.messageHandlers.tuner.postMessage({ edit: ed() }); }catch(e){} }
      document.addEventListener('focusin', send, true);
      document.addEventListener('focusout', function(){ setTimeout(send, 0); }, true);
    })();
    """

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
            let t = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
                Task { @MainActor in await CookieVault.save() }
            }
            t.tolerance = 15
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

    /// Le processus du site a planté ou manqué de mémoire : la page revient toute seule (avant : page blanche).
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let id = ObjectIdentifier(webView)
        if let t = revived[id], Date().timeIntervalSince(t) < 20 { return }     // pas de boucle si elle replante aussitôt
        revived[id] = Date()
        webView.reload()
    }
    private var revived: [ObjectIdentifier: Date] = [:]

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

    /// Masque la barre de lecture de chaque site : la barre du bas de Tuner la remplace.
    /// Elle reste dans la page (invisible), donc Tuner continue de la lire et de la piloter.
    private static let hideBarsCSS = """
    html.tuner-hide [data-testid=now-playing-bar], html.tuner-hide .Root__now-playing-bar {
      height: 0 !important; min-height: 0 !important; max-height: 0 !important; overflow: hidden !important;
      padding: 0 !important; margin: 0 !important; border: 0 !important; opacity: 0 !important; }
    html.tuner-hide ytmusic-player-bar, html.tuner-hide #player-bar-background {
      transform: translateY(160%) !important; opacity: 0 !important; pointer-events: none !important; }
    html.tuner-hide ytmusic-app-layout { --ytmusic-player-bar-height: 0px !important; }
    html.tuner-hide .playControls {
      transform: translateY(160%) !important; opacity: 0 !important; pointer-events: none !important; }
    """

    private static func hideBarsScript(_ on: Bool) -> String {
        let css = hideBarsCSS.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "`", with: "")
        return """
        (function(){
          var st = document.getElementById('tuner-hide-css');
          if (!st) { st = document.createElement('style'); st.id = 'tuner-hide-css'; st.textContent = `\(css)`; document.documentElement.appendChild(st); }
          document.documentElement.classList.toggle('tuner-hide', \(on ? "true" : "false"));
        })();
        """
    }

    /// Barres de lecture des sites cachées (réglage gardé).
    var hideSiteBars: Bool {
        get { UserDefaults.standard.object(forKey: "hideSiteBars") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "hideSiteBars")
            let js = WebStore.hideBarsScript(newValue)
            for wv in views.values { wv.evaluateJavaScript(js, completionHandler: nil) }
        }
    }

    /// Lit titre / artiste / pochette / temps deux fois par seconde : la barre de lecture de chaque site
    /// (Spotify, YouTube Music, SoundCloud, Bandcamp), sinon mediaSession et l'élément audio ou vidéo.
    private static let watcher = """
    (function(){
      if (window.__tuner) return; window.__tuner = 1;
      var host = location.hostname;
      function media(){
        var a = Array.from(document.querySelectorAll('video,audio'));
        (window.__tunerMedia || []).forEach(function(e){ if (a.indexOf(e) < 0) a.push(e); });
        return a;
      }
      function q(sel){ return document.querySelector(sel); }
      function txt(sel){ var e = q(sel); return e ? (e.textContent || '').trim() : ''; }
      function secs(t){
        if (!t) return 0; var n = t.replace('-', '').trim().split(':').map(Number);
        return n.reduce(function(a, b){ return a * 60 + (isNaN(b) ? 0 : b); }, 0);
      }
      function bg(e){ if (!e) return ''; var m = /url\\(["']?([^"')]+)["']?\\)/.exec(e.style.backgroundImage || ''); return m ? m[1] : ''; }
      // ce que montre la barre de lecture du site (champs vides = inconnus)
      function site(){
        var o = {};
        if (host.indexOf('spotify') >= 0) {
          var bar = q('[data-testid=now-playing-widget]'); if (!bar) return null;
          o.t = txt('[data-testid=context-item-info-title]'); o.a = txt('[data-testid=context-item-info-subtitles]');
          var img = bar.querySelector('img'); if (img) o.r = img.src;
          var dur = txt('[data-testid=playback-duration]');
          if (dur) { o.c = secs(txt('[data-testid=playback-position]')); o.d = secs(dur); o.dom = 1; }
          var pp = q('[data-testid=control-button-playpause]');
          if (pp) o.p = /pause/i.test(pp.getAttribute('aria-label') || '');
        } else if (host.indexOf('youtube') >= 0) {
          var yb = q('ytmusic-player-bar'); if (!yb) return null;
          o.t = txt('ytmusic-player-bar .title');
          o.a = (txt('ytmusic-player-bar .byline') || '').split('•')[0].trim();
          var yi = q('ytmusic-player-bar img.image') || q('ytmusic-player-bar img'); if (yi) o.r = yi.src;
          var ti = txt('ytmusic-player-bar .time-info');
          if (ti.indexOf('/') > 0) { var x = ti.split('/'); o.c = secs(x[0]); o.d = secs(x[1]); }
        } else if (host.indexOf('soundcloud') >= 0) {
          var tl = q('.playbackSoundBadge__titleLink'); if (!tl) return null;
          o.t = tl.getAttribute('title') || (tl.textContent || '').trim();
          var al = q('.playbackSoundBadge__lightLink'); if (al) o.a = al.getAttribute('title') || (al.textContent || '').trim();
          o.k = tl.getAttribute('href') || '';
          o.r = bg(q('.playbackSoundBadge span[style*=background-image]')).replace('-t50x50', '-t500x500');
          var sd = txt('.playbackTimeline__duration span[aria-hidden=true]');
          if (sd) { o.c = secs(txt('.playbackTimeline__timePassed span[aria-hidden=true]')); o.d = secs(sd); }
          var sp = q('.playControls__play'); if (sp) o.p = sp.classList.contains('playing');
        } else if (host.indexOf('bandcamp') >= 0) {
          o.t = txt('.track_info .title') || txt('.track_info .title-section .title');
          o.a = txt('#name-section h3 span a') || txt('#band-name-location .title') || txt('.bd-artist');
          var bi = q('#tralbumArt img'); if (bi) o.r = bi.src;
          var be = txt('.track_info .time_total');
          if (be) { o.c = secs(txt('.track_info .time_elapsed')); o.d = secs(be); }
          if (!o.t) return null;
        } else { return null; }
        return o;
      }
      // secours si la page refuse la feuille de style : styles posés directement sur les barres
      function hideBars(){
        var on = document.documentElement.classList.contains('tuner-hide');
        var rules = [
          ['[data-testid=now-playing-bar], .Root__now-playing-bar', { height: '0', 'min-height': '0', 'max-height': '0', overflow: 'hidden', padding: '0', opacity: '0' }],
          ['ytmusic-player-bar, #player-bar-background, .playControls', { transform: 'translateY(160%)', opacity: '0', 'pointer-events': 'none' }]
        ];
        rules.forEach(function(r){
          document.querySelectorAll(r[0]).forEach(function(e){
            // n'écrire que si l'état change (élément neuf ou bascule) : réécrire le style toutes les 0,5 s
            // relançait les calculs de mise en page du site, donc du processeur pour rien
            if (!!e.__tunerHid === on) return;
            e.__tunerHid = on;
            Object.keys(r[1]).forEach(function(k){
              if (on) e.style.setProperty(k, r[1][k], 'important'); else e.style.removeProperty(k);
            });
          });
        });
      }
      setInterval(function(){
        try {
          hideBars();
          var els = media();
          if (typeof window.__tunerVol === 'number') {
            els.forEach(function(e){ if (Math.abs(e.volume - window.__tunerVol) > 0.005) e.volume = window.__tunerVol; });
          }
          var el = els.find(function(e){ return !e.paused && !e.ended; }) || els.find(function(e){ return e.currentSrc || e.src; });
          var ms = navigator.mediaSession, m = ms && ms.metadata;
          var playing = !!(el && !el.paused && !el.ended) || (ms && ms.playbackState === 'playing');
          var t = m ? (m.title || '') : '', a = m ? (m.artist || '') : '', art = '', link = '';
          if (m && m.artwork && m.artwork.length) art = m.artwork[m.artwork.length - 1].src || '';
          var hasEl = !!(el && isFinite(el.duration) && el.duration > 0);
          var c = hasEl ? el.currentTime : 0, d = hasEl ? el.duration : 0;
          var src = (el && /^https?:/.test(el.currentSrc || '')) ? el.currentSrc : '';
          var o = site();
          if (o) {
            if (o.t) { t = o.t; a = o.a || a; }
            if (o.r) art = o.r;
            if (o.k) link = o.k;
            if (o.d && (o.dom || !hasEl)) { c = o.c; d = o.d; }
            if (typeof o.p === 'boolean') playing = o.p;
          }
          if (!t) t = document.title;
          // rien n'a changé (site en pause) : pas de message, Tuner ne redessine rien (un rappel toutes les 5 s)
          var msg = { t: t, a: a, p: playing, r: art, c: c, d: d, s: src, k: link }, key = JSON.stringify(msg), now = Date.now();
          if (key === window.__tunerLast && now - (window.__tunerSent || 0) < 5000) return;
          window.__tunerLast = key; window.__tunerSent = now;
          window.webkit.messageHandlers.tuner.postMessage(msg);
        } catch(e) {}
      }, 500);
    })();
    """

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let d = message.body as? [String: Any],
              let s = views.first(where: { $0.value.configuration.userContentController === ucc })?.key else { return }
        if let e = d["edit"] as? Bool { if e { editing.insert(s) } else { editing.remove(s) }; return }
        let w = WebNow(service: s, title: d["t"] as? String ?? "", artist: d["a"] as? String ?? "",
                       playing: d["p"] as? Bool ?? false, time: d["c"] as? Double ?? 0, duration: d["d"] as? Double ?? 0,
                       art: d["r"] as? String ?? "", src: d["s"] as? String ?? "", link: d["k"] as? String ?? "")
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
        case .pause: js = """
            (function(){
              var els = Array.from(document.querySelectorAll('video,audio')).concat(window.__tunerMedia || []);
              els.forEach(function(e){ e.pause(); });
              // si le site relance le son (ou joue autrement), on passe par sa propre touche pause
              setTimeout(function(){
                var b = document.querySelector('\(sel.toggle)');
                var still = els.some(function(e){ return !e.paused; }) || (navigator.mediaSession && navigator.mediaSession.playbackState === 'playing');
                if (b && /pause/i.test(b.getAttribute('aria-label') || b.getAttribute('title') || '')) still = true;
                if (\(s == .soundcloud ? "b && b.classList.contains('playing')" : "false")) still = true;
                if (still && b) b.click();
              }, 350);
            })();
            """
        case .next: js = "var b=document.querySelector('\(sel.next)'); if(b){b.click()}"
        case .previous: js = "var b=document.querySelector('\(sel.prev)'); if(b){b.click()}"
        case .seek(let f):
            switch s {
            case .spotify: js = """
                var r = document.querySelector('[data-testid=playback-progressbar] input[type=range]');
                if (r) {
                  var set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
                  set.call(r, String(Math.round((Number(r.max) || 0) * \(f))));
                  r.dispatchEvent(new Event('input', { bubbles: true })); r.dispatchEvent(new Event('change', { bubbles: true }));
                }
                """
            case .soundcloud: js = """
                var w = document.querySelector('.playbackTimeline__progressWrapper');
                if (w) {
                  var b = w.getBoundingClientRect(), x = b.left + b.width * \(f), y = b.top + b.height / 2;
                  ['mousedown', 'mouseup', 'click'].forEach(function(t){
                    w.dispatchEvent(new MouseEvent(t, { bubbles: true, cancelable: true, clientX: x, clientY: y, button: 0, view: window }));
                  });
                } else { var e = \(media); if (e && isFinite(e.duration)) { e.currentTime = e.duration * \(f); } }
                """
            default: js = "var e = \(media); if (e && isFinite(e.duration)) { e.currentTime = e.duration * \(f); }"
            }
        }
        v.evaluateJavaScript(js, completionHandler: nil)
    }

    /// Volume de Tuner appliqué aux sons des onglets web (repris à chaque nouveau morceau par le script).
    private(set) var volume: Double = 0.8
    func setVolume(_ v: Double) {
        guard abs(v - volume) > 0.0005 else { return }
        volume = v
        let js = "window.__tunerVol = \(String(format: "%.3f", v)); Array.from(document.querySelectorAll('video,audio')).concat(window.__tunerMedia||[]).forEach(function(e){ e.volume = window.__tunerVol; });"
        for wv in views.values { wv.evaluateJavaScript(js, completionHandler: nil) }
    }

    /// Coupe tous les sons web (et l'app Spotify), sauf la source donnée.
    func pauseAll(except keep: WebService? = nil) {
        for s in views.keys where s != keep && (s != .spotify || !SpotifyApp.shared.isDriving) { control(s, .pause) }
        if keep != .spotify { SpotifyApp.shared.pauseIfPlaying() }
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
        cfg.userContentController.addUserScript(WKUserScript(source: WebStore.hideBarsScript(hideSiteBars), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.addUserScript(WKUserScript(source: "window.__tunerVol = \(String(format: "%.3f", Player.shared.volume));", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.addUserScript(WKUserScript(source: WebStore.watcher, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        cfg.userContentController.addUserScript(WKUserScript(source: WebStore.focusScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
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
    @State private var hideBars = WebStore.shared.hideSiteBars

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PageTitle(service.title, size: 14)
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
                Button {
                    hideBars.toggle(); WebStore.shared.hideSiteBars = hideBars
                } label: { Image(systemName: hideBars ? "rectangle" : "rectangle.bottomhalf.inset.filled") }
                    .help(hideBars ? "Afficher la barre de lecture du site" : "Cacher la barre de lecture du site")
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
