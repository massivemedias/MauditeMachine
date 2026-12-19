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

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let lit = self.lit || (led ?? false)
        let wide = width / height >= 1.6
        let kind = wide ? "padmd" : "padsq"
        let bw: CGFloat = wide ? 70 : 56, bh: CGFloat = 40
        let w = width + 16 * width / bw, h = height + 16 * height / bh
        return ZStack {
            Asset.deck(kind + "-off").resizable().interpolation(.high).frame(width: w, height: h).allowsHitTesting(false)
            if lit {
                Asset.deck(kind + "-lit").resizable().interpolation(.high).colorMultiply(Theme.red).frame(width: w, height: h).allowsHitTesting(false)
            }
            configuration.label
                .font(.system(size: 10, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(lit ? Color(red: 0.1, green: 0.06, blue: 0.03) : Color(red: 0.85, green: 0.82, blue: 0.78))
        }
        .frame(width: width, height: height)
        .brightness(pressed ? -0.07 : 0)
        .offset(y: pressed ? 1 : 0)
        .contentShape(Rectangle())
    }
}

/// Touche avec légende en dessous (comme "Ptn Mute", "Presets" sur MM-RYTM).
struct LabeledKey<Label: View>: View {
    let legend: String
    var lit = false
    var led: Bool? = nil
    var width: CGFloat = 64
    var height: CGFloat = 46
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        VStack(spacing: 6) {
            Button(action: action, label: label)
                .buttonStyle(HardwareKeyStyle(lit: lit, led: led, width: width, height: height))
                .accessibilityLabel(legend)
        }
        .help(legend)
    }
}

/// Bouton rotatif k1 (le même PNG que MM-ARP / MM-RYTM), anneau ARC blanc. Glisser vers le haut / bas.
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
                Circle().trim(from: 0, to: 0.75)
                    .stroke(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().trim(from: 0, to: 0.75 * value)
                    .stroke(Color.white.opacity(0.92), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(135))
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

struct TunerHeader: View {
    @Binding var search: String
    @ObservedObject private var mode = AppMode.shared
    @EnvironmentObject var appearance: Appearance
    @State private var showColors = false
    var body: some View {
        HStack(spacing: 10) {
            Asset.image("mm-logo").resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(height: 17)
                .accessibilityLabel("Maudite Machine")
            Text("Tuner").font(.system(size: 13, weight: .bold)).foregroundStyle(appearance.accent)
            Spacer()
            if mode.decks {
                Button { mode.decks = false } label: { FAGlyph(code: FAI.close, size: 13) }
                    .buttonStyle(HardwareKeyStyle(width: 44, height: 30, corner: 6))
                    .help("Revenir à Tuner")
                    .accessibilityLabel("Revenir à Tuner")
            }
            Button { showColors.toggle() } label: {
                FAGlyph(code: 0xf0c9, size: 13)
            }
                .buttonStyle(HardwareKeyStyle(width: 44, height: 30, corner: 6))
                .help("Paramètres")
                .accessibilityLabel("Paramètres")
                .popover(isPresented: $showColors, arrowEdge: .bottom) { SettingsMenu(close: { showColors = false }).environmentObject(appearance).frame(width: 460) }
            if !mode.decks {
            HStack(spacing: 6) {
                FAGlyph(code: 0xf002, size: 11).foregroundStyle(Theme.muted)
                TextField("Rechercher", text: $search).textFieldStyle(.plain)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(white: 0.05)))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(white: 0.16), lineWidth: 1))
            .frame(width: 240)
            }
        }
        .padding(.leading, 86).padding(.trailing, 16)
        .frame(height: 46)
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
                    Circle().stroke(Theme.red.opacity(0.25), lineWidth: 7).frame(width: 2 * ring, height: 2 * ring).blur(radius: 3)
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
                            Text(p.name).font(.system(size: 10, weight: .semibold))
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


/// Menu hamburger, comme le menu du site : fond encre, liste numérotée, Robot Radicals en grand, filets fins.
struct SettingsMenu: View {
    @ObservedObject private var library = Library.shared
    @ObservedObject private var player = Player.shared
    @EnvironmentObject var appearance: Appearance
    @Environment(\.openWindow) private var openWindow
    var close: () -> Void = {}

    static let ink = Color(red: 0.047, green: 0.043, blue: 0.035)
    static let line = Color(red: 0.114, green: 0.114, blue: 0.125)
    static let bone = Color(red: 0.965, green: 0.945, blue: 0.906)
    static let mute = Color(red: 0.604, green: 0.588, blue: 0.557)

    private var canInfo: Bool { player.now != nil && player.web == nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MenuRow(num: 1, title: AppMode.shared.editor ? "RETOUR A TUNER" : "EDITEUR DE WAVE") { if AppMode.shared.editor { AppMode.shared.editor = false } else { AppMode.shared.openEditor() }; close() }
                MenuRow(num: 2, title: AppMode.shared.decks ? "RETOUR A TUNER" : "MM-DECKS") { AppMode.shared.editor = false; AppMode.shared.decks.toggle(); close() }
                MenuRow(num: 3, title: "INFOS DU MORCEAU", enabled: canInfo) { openWindow(id: "info"); close() }
                    .help(canInfo ? "Fréquence, bits, niveaux, LUFS (Cmd + I)" : "Lance un morceau local pour voir ses infos")

                section(4, "COULEURS").padding(.top, 22)
                HStack(spacing: 12) {
                    ForEach(Appearance.presets, id: \.name) { p in
                        let on = appearance.accentHex == p.accent && appearance.highlightHex == p.highlight
                        Button { appearance.accentHex = p.accent; appearance.highlightHex = p.highlight } label: {
                            Circle().fill(Color(hex: p.accent)).frame(width: 22, height: 22)
                                .padding(3)
                                .overlay(Circle().stroke(on ? Self.bone : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .help(p.name)
                    }
                    ColorPicker("", selection: Binding(get: { appearance.accent }, set: { appearance.accentHex = $0.hex }), supportsOpacity: false)
                        .labelsHidden().help("Couleur libre")
                }
                .padding(.leading, 40).padding(.top, 10)

                section(5, "DOSSIERS").padding(.top, 24)
                VStack(alignment: .leading, spacing: 0) {
                    if library.roots.isEmpty {
                        Text("Aucun dossier pour l'instant.").font(.system(size: 13)).foregroundStyle(Self.mute).padding(.vertical, 7)
                    }
                    ForEach(library.roots, id: \.self) { r in
                        HStack {
                            Text((r as NSString).lastPathComponent).font(.system(size: 14)).foregroundStyle(Self.bone).lineLimit(1)
                            Spacer()
                            Button { library.removeRoot(r) } label: {
                                Text("RETIRER").font(.system(size: 11, weight: .medium)).tracking(1.5).foregroundStyle(Self.mute)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 7)
                    }
                    Button { close(); library.openPanel() } label: {
                        Text("+ AJOUTER UN DOSSIER").font(.system(size: 12, weight: .bold)).tracking(1.7).foregroundStyle(appearance.accent)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 8)
                }
                .padding(.leading, 40)

                Text("TUNER BY MAUDITE MACHINE  ·  BUILD " + ((Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"))
                    .font(.system(size: 11, weight: .medium)).tracking(1.5).foregroundStyle(Self.mute)
                    .padding(.top, 22)
            }
            .padding(.horizontal, 28).padding(.vertical, 24)
        }
        .frame(maxHeight: 640)
        .background(Self.ink)
    }

    private func section(_ n: Int, _ title: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(String(format: "%02d", n)).font(.system(size: 12, weight: .medium)).tracking(1.4).foregroundStyle(Self.mute).frame(width: 26, alignment: .leading)
            Text(title).font(Radicals.font(18)).foregroundStyle(Self.bone)
        }
    }
}

/// Une ligne du menu : numéro gris, titre en Robot Radicals, filet dessous ; au survol, la couleur de Tuner.
private struct MenuRow: View {
    let num: Int
    let title: String
    var enabled = true
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(String(format: "%02d", num)).font(.system(size: 12, weight: .medium)).tracking(1.4)
                    .foregroundStyle(SettingsMenu.mute).frame(width: 26, alignment: .leading)
                Text(title).font(Radicals.font(27))
                    .foregroundStyle(!enabled ? SettingsMenu.mute.opacity(0.6) : (hover ? Theme.red : SettingsMenu.bone))
                Spacer(minLength: 0)
            }
            .padding(.vertical, 13)
            .overlay(alignment: .bottom) { Rectangle().fill(SettingsMenu.line).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
    }
}
