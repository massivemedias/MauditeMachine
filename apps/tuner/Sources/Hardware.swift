import SwiftUI
import AppKit

/// Images du bundle (Resources/).
enum Asset {
    static func image(_ name: String) -> Image {
        if let ns = NSImage(named: name) { return Image(nsImage: ns) }
        return Image(systemName: "questionmark.square")
    }
    /// Les matières de MM-DECKS (Resources/decks).
    private static var deckCache: [String: NSImage] = [:]
    static func deck(_ name: String, _ ext: String = "png") -> Image {
        if let ns = deckCache[name] { return Image(nsImage: ns) }
        if let u = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "decks"), let ns = NSImage(contentsOf: u) {
            deckCache[name] = ns
            return Image(nsImage: ns)
        }
        return Image(systemName: "questionmark.square")
    }
}

/// La police des titres du site (Robot Radicals, sans accents : écrire en capitales sans accent).
enum Radicals {
    static func font(_ size: CGFloat) -> Font { .custom("RobotRadicals", size: size) }
    /// Capitales sans accents (la police n'en a pas).
    static func text(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive], locale: nil).uppercased()
    }
}

/// Titre de page : Plus Jakarta Sans grasse (Robot Radicals reste pour le menu hamburger).
struct PageTitle: View {
    let text: String
    var size: CGFloat = 24
    init(_ text: String, size: CGFloat = 24) { self.text = text; self.size = size }
    var body: some View {
        Text(text.uppercased()).font(.custom("PlusJakartaSans-ExtraBold", size: size)).tracking(0.5).lineLimit(1)
    }
}

/// La plaque d'alu noir de MM-DECKS, avec ses quatre vis.
struct DeckPlate: View {
    var body: some View {
        // la photo remplit la barre sans jamais en sortir (Color donne la taille, l'image est rognée dedans)
        Color(red: 0.045, green: 0.045, blue: 0.05)
            .overlay(Asset.deck("panel-mixer", "jpg").resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                .allowsHitTesting(false))   // l'image rognée déborde encore pour les clics : elle ne doit jamais les prendre
            .clipped()
            .allowsHitTesting(false)
        .overlay(alignment: .topLeading) { screw.padding(7) }
        .overlay(alignment: .topTrailing) { screw.padding(7) }
        .overlay(alignment: .bottomLeading) { screw.padding(7) }
        .overlay(alignment: .bottomTrailing) { screw.padding(7) }
    }
    private var screw: some View { Asset.deck("screw").resizable().frame(width: 14, height: 14) }
}

/// Fond aluminium brossé sombre des faces MM.
struct BrushedPanel: View {
    var body: some View {
        ZStack {
            Asset.image("alu-dark").resizable(resizingMode: .tile).opacity(0.9)
            LinearGradient(colors: [Color.black.opacity(0.15), Color.black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
        }
    }
}

/// Touche façon MM-DECKS : pad en caoutchouc, allumé à la couleur de Tuner (les images de DECK).
/// lit ou led = allumée.
struct HardwareKeyStyle: ButtonStyle {
    var lit = false
    var led: Bool? = nil
    var width: CGFloat = 64
    var height: CGFloat = 46
    var corner: CGFloat = 7
    /// Touche ronde (barre du lecteur) : width = height = le diamètre.
    var round = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let lit = self.lit || (led ?? false)
        let wide = width / height >= 1.6
        let kind = round ? "padrd" : wide ? "padmd" : "padsq"
        let bw: CGFloat = round ? 40 : wide ? 70 : 56, bh: CGFloat = 40
        let w = width + 16 * width / bw, h = height + 16 * height / bh
        return ZStack {
            Asset.deck(kind + "-off").resizable().interpolation(.high).frame(width: w, height: h).allowsHitTesting(false)
            if lit {
                Asset.deck(kind + "-lit").resizable().interpolation(.high).colorMultiply(Theme.red).frame(width: w, height: h).allowsHitTesting(false)
            }
            configuration.label
                .font(.jak(10, .bold))
                .tracking(1.2)
                .foregroundStyle(lit ? Color(red: 0.1, green: 0.06, blue: 0.03) : Color(red: 0.85, green: 0.82, blue: 0.78))
        }
        .frame(width: width, height: height)
        .brightness(pressed ? -0.07 : 0)
        .offset(y: pressed ? 1 : 0)
        .contentShape(RoundedRectangle(cornerRadius: round ? width / 2 : 0))
    }
}

/// Touche avec légende en dessous (comme "Ptn Mute", "Presets" sur MM-RYTM).
struct LabeledKey<Label: View>: View {
    let legend: String
    var lit = false
    var led: Bool? = nil
    var width: CGFloat = 64
    var height: CGFloat = 46
    var round = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        VStack(spacing: 6) {
            Button(action: action, label: label)
                .buttonStyle(HardwareKeyStyle(lit: lit, led: led, width: width, height: height, round: round))
                .accessibilityLabel(legend)
        }
        .help(legend)
    }
}

/// Bouton rotatif k1 (le même PNG que MM-ARP / MM-RYTM), sans anneau autour (Mika, 19 dec). Glisser vers le haut / bas.
struct Knob: View {
    @Binding var value: Double   // 0...1
    var size: CGFloat = 54
    var legend: String

    @State private var start: Double?

    // Géométrie du PNG k1 (ui.tsx) : 288x288, axe (142.1, 143.5), repère à 30.3° du haut.
    private let ref = 30.3

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Asset.image("k1").resizable().interpolation(.high)
                    .frame(width: size * 0.86, height: size * 0.86)
                    .rotationEffect(.degrees(-135 + 270 * value - ref), anchor: UnitPoint(x: 142.1 / 288, y: 143.5 / 288))
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if start == nil { start = value }
                    let fine = NSEvent.modifierFlags.contains(.shift) ? 10.0 : 1.0
                    value = max(0, min(1, (start ?? value) - Double(g.translation.height) / (180 * fine)))
                }
                .onEnded { _ in start = nil })
            .onTapGesture(count: 2) { value = 0.8 }
            .accessibilityElement()
            .accessibilityLabel(legend)
            .accessibilityValue("\(Int(value * 100)) %")
            .accessibilityAdjustableAction { dir in
                value = max(0, min(1, value + (dir == .increment ? 0.05 : -0.05)))
            }
        }
    }
}

/// En-tête : logotype MAUDITE MACHINE + "TUNER" espacé, comme l'en-tête de MM-RYTM.
/// Ce que montre la fenêtre de Tuner : la bibliothèque ou MM-DECKS.
@MainActor
final class AppMode: ObservableObject {
    static let shared = AppMode()
    @Published var decks = false
    /// Éditeur de wave dans la fenêtre de Tuner, à droite du menu de gauche (Mika, 19 dec).
    @Published var editor = false
    func openEditor() { decks = false; editor = true }
}

/// Le nom "Tuner" de l'en-tête : un clic ramène à la page principale, depuis Decks, l'Editor ou une liste (Mika, 22 déc.).
private struct HomeTitle: View {
    @EnvironmentObject var appearance: Appearance
    @State private var hover = false
    var body: some View {
        Button { Nav.shared.goHome() } label: {
            Text("Tuner").font(.jak(13, .bold)).foregroundStyle(appearance.accent)
                .brightness(hover ? 0.15 : 0)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Page principale de Tuner")
        .accessibilityLabel("Page principale de Tuner")
        .headerHome { Nav.shared.goHome() }
    }
}

struct TunerHeader: View {
    @Binding var search: String
    @ObservedObject private var mode = AppMode.shared
    @EnvironmentObject var appearance: Appearance
    @State private var showColors = false
    /// Le texte tapé ; la liste suit 0,15 s après la dernière lettre (chaque lettre refaisait tout le tableau).
    @State private var typed = ""
    var body: some View {
        HStack(spacing: 10) {
            Asset.image("mm-logo").resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(height: 17)
                .accessibilityLabel("Maudite Machine")
            HomeTitle()
            CPUBadge().headerControl()
            Spacer()
            if mode.decks {
                Button { mode.decks = false } label: { FAGlyph(code: FAI.close, size: 13) }
                    .buttonStyle(HardwareKeyStyle(width: 44, height: 30, corner: 6))
                    .help("Revenir à Tuner")
                    .accessibilityLabel("Revenir à Tuner")
                    .headerControl()
            }
            Button { showColors.toggle() } label: {
                FAGlyph(code: 0xf0c9, size: 13)
            }
                .buttonStyle(HardwareKeyStyle(width: 44, height: 30, corner: 6))
                .help("Paramètres")
                .accessibilityLabel("Paramètres")
                .headerControl()
                .popover(isPresented: $showColors, arrowEdge: .bottom) { SettingsMenu(close: { showColors = false }).environmentObject(appearance).frame(width: 340) }
            if !mode.decks {
            HStack(spacing: 6) {
                FAGlyph(code: 0xf002, size: 11).foregroundStyle(Theme.muted)
                TextField("Rechercher", text: $typed).textFieldStyle(.plain)
                    .onAppear { typed = search }
                    .onChange(of: search) { s in if s != typed { typed = s } }
                    .onSubmit { search = typed }
                    .task(id: typed) {
                        guard typed != search else { return }
                        if !typed.isEmpty { try? await Task.sleep(nanoseconds: 150_000_000) }
                        if !Task.isCancelled, typed != search { search = typed }
                    }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(white: 0.05)))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(white: 0.16), lineWidth: 1))
            .frame(width: 240)
            .headerControl()
            }
        }
        .padding(.leading, 86).padding(.trailing, 16)
        .frame(height: 46)
        .headerZoomBar()   // double-clic : agrandir / réduire la fenêtre
        .background(Color(white: 0.035))
    }
}


/// Grosse touche ronde LECTURE / PAUSE : le bouton rond chromé de DECK, anneau de LED à la couleur de Tuner, logo M au centre.
struct PlayKey: View {
    let playing: Bool
    let action: () -> Void
    var size: CGFloat = 60
    var body: some View {
        let r = size / 2
        let ring = r * 0.86 - 4.5 * size / 92
        Button(action: action) {
            ZStack {
                Asset.deck("round").resizable().interpolation(.high).frame(width: 108 * r / 44, height: 108 * r / 44).allowsHitTesting(false)
                if playing {
                    Circle().stroke(Theme.red, lineWidth: 2.4).frame(width: 2 * ring, height: 2 * ring)
                    Circle().stroke(Color.white.opacity(0.35), lineWidth: 0.7).frame(width: 2 * ring, height: 2 * ring)
                } else {
                    Circle().stroke(Theme.red.opacity(0.22), lineWidth: 2.4).frame(width: 2 * ring, height: 2 * ring)
                }
                Asset.image("mm-mark").resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: size * 0.4)
                    .opacity(playing ? 1 : 0.85)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(PressDown())
        .accessibilityLabel(playing ? "Pause" : "Lecture")
        .help(playing ? "Pause (espace)" : "Lecture (espace)")
    }
}

private struct PressDown: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.brightness(configuration.isPressed ? -0.07 : 0).offset(y: configuration.isPressed ? 1 : 0)
    }
}

/// Réglage des couleurs : préréglages + sélecteurs libres.
struct ColorSettings: View {
    @EnvironmentObject var appearance: Appearance
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageTitle("COULEURS", size: 14)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 10)], spacing: 10) {
                ForEach(Appearance.presets, id: \.name) { p in
                    Button {
                        appearance.accentHex = p.accent; appearance.highlightHex = p.highlight
                    } label: {
                        VStack(spacing: 6) {
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 4).fill(Color(hex: p.accent)).frame(width: 30, height: 20)
                                Circle().fill(Color(hex: p.highlight)).frame(width: 8, height: 8)
                            }
                            Text(p.name).font(.jak(10, .semibold))
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(appearance.accentHex == p.accent && appearance.highlightHex == p.highlight ? Color(white: 0.22) : Color(white: 0.11)))
                    }
                    .buttonStyle(.plain)
                }
            }
            ColorPicker("Touches allumées et waveform", selection: Binding(get: { appearance.accent }, set: { appearance.accentHex = $0.hex }), supportsOpacity: false)
            ColorPicker("LED et sélection", selection: Binding(get: { appearance.highlight }, set: { appearance.highlightHex = $0.hex }), supportsOpacity: false)
            Button("Revenir aux couleurs MM-RYTM") {
                appearance.accentHex = Appearance.defaultAccent; appearance.highlightHex = Appearance.defaultHighlight
            }
        }
    }
}


/// Police Plus Jakarta Sans (Medium, SemiBold, Bold, ExtraBold embarquées).
enum Jakarta {
    static func medium(_ s: CGFloat) -> Font { .custom("PlusJakartaSans-Medium", size: s) }
    static func semibold(_ s: CGFloat) -> Font { .custom("PlusJakartaSans-SemiBold", size: s) }
    static func bold(_ s: CGFloat) -> Font { .custom("PlusJakartaSans-Bold", size: s) }
    static func extrabold(_ s: CGFloat) -> Font { .custom("PlusJakartaSans-ExtraBold", size: s) }
    /// Nom PostScript pour une graisse (regular et medium = Medium, heavy et black = ExtraBold).
    static func name(_ w: Font.Weight) -> String {
        switch w {
        case .heavy, .black: return "PlusJakartaSans-ExtraBold"
        case .bold: return "PlusJakartaSans-Bold"
        case .semibold: return "PlusJakartaSans-SemiBold"
        default: return "PlusJakartaSans-Medium"
        }
    }
    static func nsName(_ w: NSFont.Weight) -> String {
        let r = w.rawValue
        return r >= NSFont.Weight.heavy.rawValue ? "PlusJakartaSans-ExtraBold" : r >= NSFont.Weight.bold.rawValue ? "PlusJakartaSans-Bold"
            : r >= NSFont.Weight.semibold.rawValue ? "PlusJakartaSans-SemiBold" : "PlusJakartaSans-Medium"
    }
}

extension Font {
    /// Plus Jakarta Sans partout dans Tuner (Mika, 21 déc.).
    static func jak(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font { .custom(Jakarta.name(weight), size: size) }
    /// Barlow Semi Condensed : seulement le bloc titre / artiste / temps de la barre du lecteur (Mika, 22 déc.).
    static func barlow(_ size: CGFloat, bold: Bool = true) -> Font { .custom(bold ? "BarlowSemiCondensed-SemiBold" : "BarlowSemiCondensed-Medium", size: size) }
}

/// Menu hamburger : fond encre, tout en Plus Jakarta Sans, lignes numérotées sobres,
/// survol = fond légèrement éclairci + texte dans la couleur de Tuner (jamais de barre sur un bord).
struct SettingsMenu: View {
    @ObservedObject private var library = Library.shared
    @ObservedObject private var player = Player.shared
    @EnvironmentObject var appearance: Appearance
    @Environment(\.openWindow) private var openWindow
    var close: () -> Void = {}

    static let ink = Color(red: 0.047, green: 0.043, blue: 0.035)
    static let line = Color.white.opacity(0.07)
    static let bone = Color(red: 0.965, green: 0.945, blue: 0.906)
    static let mute = Color(red: 0.55, green: 0.535, blue: 0.51)


    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 2) {
                    MenuRow(num: 1, title: AppMode.shared.editor ? "Retour à Tuner" : "Editor") { if AppMode.shared.editor { AppMode.shared.editor = false } else { AppMode.shared.openEditor() }; close() }
                    MenuRow(num: 2, title: AppMode.shared.decks ? "Retour à Tuner" : "Decks") { AppMode.shared.editor = false; AppMode.shared.decks.toggle(); close() }
                }
                .padding(.horizontal, 8)

                Rectangle().fill(Self.line).frame(height: 1).padding(.vertical, 14).padding(.horizontal, 20)

                label("Couleurs")
                HStack(spacing: 10) {
                    ForEach(Appearance.presets, id: \.name) { p in
                        let on = appearance.accentHex == p.accent && appearance.highlightHex == p.highlight
                        Button { appearance.accentHex = p.accent; appearance.highlightHex = p.highlight } label: {
                            Circle().fill(Color(hex: p.accent)).frame(width: 18, height: 18)
                                .padding(4)
                                .overlay(Circle().stroke(on ? Self.bone : .clear, lineWidth: 1.5))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(p.name)
                    }
                    // couleur libre : pastille arc-en-ciel, le sélecteur système est posé dessus, invisible
                    ZStack {
                        Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                            .frame(width: 18, height: 18)
                        ColorPicker("", selection: Binding(get: { appearance.accent }, set: { appearance.accentHex = $0.hex }), supportsOpacity: false)
                            .labelsHidden().opacity(0.02).frame(width: 26, height: 26).clipShape(Circle())
                    }
                    .frame(width: 26, height: 26)
                    .help("Couleur libre")
                }
                .padding(.horizontal, 20).padding(.top, 10)

                Rectangle().fill(Self.line).frame(height: 1).padding(.vertical, 14).padding(.horizontal, 20)

                label("Dossiers")
                VStack(alignment: .leading, spacing: 2) {
                    if library.roots.isEmpty {
                        Text("Aucun dossier pour l'instant.").font(Jakarta.medium(13)).foregroundStyle(Self.mute)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    ForEach(library.roots, id: \.self) { r in FolderRow(path: r) { library.removeRoot(r) } }
                    AddFolderRow { close(); library.openPanel() }
                }
                .padding(.horizontal, 8).padding(.top, 6)

                Text("Tuner by Maudite Machine  ·  build " + ((Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"))
                    .font(Jakarta.medium(10.5)).foregroundStyle(Self.mute.opacity(0.8))
                    .padding(.horizontal, 20).padding(.top, 16)
            }
            .padding(.vertical, 14)
        }
        .frame(maxHeight: 600)
        .background(Self.ink)
    }

    private func label(_ t: String) -> some View {
        Text(t.uppercased()).font(Jakarta.bold(10)).tracking(1.6).foregroundStyle(Self.mute)
            .padding(.horizontal, 20)
    }
}

/// Une ligne du menu : numéro discret, titre en Jakarta ; survol = fond éclairci + couleur de Tuner.
private struct MenuRow: View {
    let num: Int
    let title: String
    var shortcut: String? = nil
    var enabled = true
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(String(format: "%02d", num)).font(Jakarta.semibold(11)).monospacedDigit()
                    .foregroundStyle(hover && enabled ? Theme.red.opacity(0.8) : SettingsMenu.mute)
                    .frame(width: 18, alignment: .leading)
                Text(title).font(Jakarta.bold(16)).tracking(-0.2)
                    .foregroundStyle(!enabled ? SettingsMenu.mute.opacity(0.55) : (hover ? Theme.red : SettingsMenu.bone))
                Spacer(minLength: 0)
                if let shortcut {
                    Text(shortcut).font(Jakarta.medium(11)).foregroundStyle(SettingsMenu.mute.opacity(enabled ? 1 : 0.5))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hover && enabled ? 0.055 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

/// Un dossier suivi : nom, chemin parent en gris, "Retirer" au survol.
private struct FolderRow: View {
    let path: String
    let remove: () -> Void
    @State private var hover = false
    @State private var hoverX = false
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent).font(Jakarta.semibold(13)).foregroundStyle(SettingsMenu.bone).lineLimit(1)
                Text(((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                    .font(Jakarta.medium(10.5)).foregroundStyle(SettingsMenu.mute).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button(action: remove) {
                Text("Retirer").font(Jakarta.semibold(11)).foregroundStyle(hoverX ? Theme.red : SettingsMenu.mute)
            }
            .buttonStyle(.plain)
            .onHover { hoverX = $0 }
            .opacity(hover ? 1 : 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hover ? 0.04 : 0)))
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

private struct AddFolderRow: View {
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text("+").font(Jakarta.bold(14))
                Text("Ajouter un dossier").font(Jakarta.bold(12.5))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.red)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hover ? 0.055 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
