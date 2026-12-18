import SwiftUI
import AppKit

/// Images du bundle (Resources/).
enum Asset {
    static func image(_ name: String) -> Image {
        if let ns = NSImage(named: name) { return Image(nsImage: ns) }
        return Image(systemName: "questionmark.square")
    }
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

/// Touche façon MM-RYTM : capuchon noir en relief, fenêtre en creux en haut, texte en capitales.
/// lit = touche rouge allumée (comme un pas actif), led = petite LED jaune.
struct HardwareKeyStyle: ButtonStyle {
    var lit = false
    var led: Bool? = nil
    var width: CGFloat = 64
    var height: CGFloat = 46
    var corner: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let lit = self.lit || (led ?? false)
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: corner)
                .fill(lit ? AnyShapeStyle(Theme.red) : AnyShapeStyle(Color.clear))
                .overlay(RoundedRectangle(cornerRadius: corner).fill(LinearGradient(stops: lit ? [
                    .init(color: Color.white.opacity(0.22), location: 0),
                    .init(color: Color.clear, location: 0.55),
                    .init(color: Color.black.opacity(0.18), location: 1)
                ] : [
                    .init(color: Color(red: 0.176, green: 0.176, blue: 0.188), location: 0),
                    .init(color: Color(red: 0.114, green: 0.114, blue: 0.122), location: 0.55),
                    .init(color: Color(red: 0.082, green: 0.082, blue: 0.086), location: 1)
                ], startPoint: .top, endPoint: .bottom)))
                .overlay(
                    RoundedRectangle(cornerRadius: corner)
                        .strokeBorder(LinearGradient(colors: [Color.white.opacity(lit ? 0.45 : 0.1), .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
                )
                .overlay(RoundedRectangle(cornerRadius: corner).stroke(lit ? Color.black.opacity(0.7) : Color(white: 0.03), lineWidth: 1))
                .shadow(color: lit ? Theme.red.opacity(0.45) : .clear, radius: 9)
                .shadow(color: .black.opacity(pressed ? 0.5 : 0.65), radius: pressed ? 1 : 3, y: pressed ? 1 : 3)
            configuration.label
                .font(.system(size: 10, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(lit ? Color.white : Theme.label)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: width, height: height)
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
struct TunerHeader: View {
    @Binding var search: String
    @EnvironmentObject var appearance: Appearance
    @State private var showColors = false
    var body: some View {
        HStack(spacing: 10) {
            Asset.image("mm-logo").resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(height: 17)
                .accessibilityLabel("Maudite Machine")
            Text("Tuner").font(.system(size: 13, weight: .bold)).foregroundStyle(appearance.accent)
            Spacer()
            Button { showColors.toggle() } label: {
                Image(systemName: "line.3.horizontal").font(.system(size: 14, weight: .bold))
            }
                .buttonStyle(HardwareKeyStyle(width: 44, height: 30, corner: 6))
                .help("Paramètres")
                .accessibilityLabel("Paramètres")
                .popover(isPresented: $showColors, arrowEdge: .bottom) { SettingsMenu().frame(width: 440) }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                TextField("Rechercher", text: $search).textFieldStyle(.plain)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(white: 0.05)))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(white: 0.16), lineWidth: 1))
            .frame(width: 240)
        }
        .padding(.leading, 86).padding(.trailing, 16)
        .frame(height: 46)
        .background(Color(white: 0.035))
    }
}


/// Grosse touche ronde LECTURE / PAUSE avec le logo M de Maudite Machine.
struct PlayKey: View {
    let playing: Bool
    let action: () -> Void
    var size: CGFloat = 60
    var body: some View {
        VStack(spacing: 6) {
            Button(action: action) {
                ZStack {
                    Circle().fill(playing ? AnyShapeStyle(Theme.red) : AnyShapeStyle(LinearGradient(colors: [Color(white: 0.18), Color(white: 0.09)], startPoint: .top, endPoint: .bottom)))
                    Circle().fill(LinearGradient(colors: [Color.white.opacity(playing ? 0.25 : 0.06), .clear, Color.black.opacity(0.2)], startPoint: .top, endPoint: .bottom))
                    Circle().stroke(Color.black.opacity(0.8), lineWidth: 1)
                    Asset.image("mm-mark").resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .frame(width: size * 0.46)
                        .opacity(playing ? 1 : 0.85)
                }
                .frame(width: size, height: size)
                .shadow(color: playing ? Theme.red.opacity(0.5) : .clear, radius: 12)
                .shadow(color: .black.opacity(0.6), radius: 3, y: 3)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playing ? "Pause" : "Lecture")
            .help(playing ? "Pause (espace)" : "Lecture (espace)")
        }
    }
}

/// Réglage des couleurs : préréglages + sélecteurs libres.
struct ColorSettings: View {
    @EnvironmentObject var appearance: Appearance
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("COULEURS").font(.system(size: 14, weight: .bold)).tracking(3)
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


/// Menu hamburger : tous les paramètres de l'app au même endroit.
struct SettingsMenu: View {
    @ObservedObject private var library = Library.shared
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Button { openWindow(id: "editor") } label: {
                    HStack(spacing: 12) {
                        FAGlyph(code: FAI.wave, size: 18).foregroundStyle(Theme.red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ÉDITEUR DE WAVE").font(.system(size: 13, weight: .bold)).tracking(2)
                            Text("Loops, isolation rythmique / basse / voix, enregistrement").font(.system(size: 10)).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.12)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { openWindow(id: "decks") } label: {
                    HStack(spacing: 12) {
                        FAGlyph(code: FAI.vinyl, size: 18).foregroundStyle(Theme.red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("MM-DECKS").font(.system(size: 13, weight: .bold)).tracking(2)
                            Text("Deux platines et une table pour mixer tes morceaux").font(.system(size: 10)).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.12)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Text("PARAMÈTRES").font(.system(size: 15, weight: .bold)).tracking(3)
                ColorSettings()
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text("DOSSIERS DE MUSIQUE").font(.system(size: 14, weight: .bold)).tracking(3)
                    if library.roots.isEmpty {
                        Text("Aucun dossier pour l'instant.").foregroundStyle(Theme.muted)
                    }
                    ForEach(library.roots, id: \.self) { r in
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill").foregroundStyle(Color(red: 0.36, green: 0.66, blue: 0.96))
                            Text((r as NSString).lastPathComponent).lineLimit(1)
                            Spacer()
                            Button("Retirer") { library.removeRoot(r) }.buttonStyle(.link)
                        }
                    }
                    Button("Ajouter un dossier ou des fichiers...") { library.openPanel() }
                }
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("TUNER by Maudite Machine").font(.system(size: 12, weight: .semibold))
                    Text("Version " + ((Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"))
                        .font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
            }
            .padding(20)
        }
        .frame(maxHeight: 620)
    }
}
