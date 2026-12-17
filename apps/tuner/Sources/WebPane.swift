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
@MainActor
final class WebStore {
    static let shared = WebStore()
    private var views: [WebService: WKWebView] = [:]

    func view(for s: WebService) -> WKWebView {
        if let v = views[s] { return v }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.isElementFullscreenEnabled = true
        let v = WKWebView(frame: .zero, configuration: cfg)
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
