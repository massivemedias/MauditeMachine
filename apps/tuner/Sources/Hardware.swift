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
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: corner)
                .fill(LinearGradient(stops: lit ? [
                    .init(color: Color(red: 1, green: 0.416, blue: 0.36), location: 0),
                    .init(color: Color(red: 1, green: 0.239, blue: 0.18), location: 0.55),
                    .init(color: Color(red: 0.827, green: 0.165, blue: 0.118), location: 1)
                ] : [
                    .init(color: Color(red: 0.176, green: 0.176, blue: 0.188), location: 0),
                    .init(color: Color(red: 0.114, green: 0.114, blue: 0.122), location: 0.55),
                    .init(color: Color(red: 0.082, green: 0.082, blue: 0.086), location: 1)
                ], startPoint: .top, endPoint: .bottom))
                .overlay(
                    RoundedRectangle(cornerRadius: corner)
                        .strokeBorder(LinearGradient(colors: [Color.white.opacity(lit ? 0.45 : 0.1), .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
                )
                .overlay(RoundedRectangle(cornerRadius: corner).stroke(lit ? Color(red: 0.24, green: 0.04, blue: 0.02) : Color(white: 0.03), lineWidth: 1))
                .shadow(color: lit ? Theme.red.opacity(0.45) : .clear, radius: 9)
                .shadow(color: .black.opacity(pressed ? 0.5 : 0.65), radius: pressed ? 1 : 3, y: pressed ? 1 : 3)
            // fenêtre en creux
            RoundedRectangle(cornerRadius: 2.5)
                .fill(lit ? Color(red: 0.35, green: 0, blue: 0).opacity(0.35) : Color(white: 0.04))
                .frame(height: 4)
                .padding(.horizontal, width * 0.18)
                .padding(.top, 7)
            if let led {
                Circle()
                    .fill(led ? RadialGradient(colors: [Color(red: 1, green: 0.97, blue: 0.75), Theme.yellow, Color(red: 0.7, green: 0.6, blue: 0)], center: .init(x: 0.4, y: 0.35), startRadius: 0, endRadius: 4)
                              : RadialGradient(colors: [Color(white: 0.36), Color(white: 0.16), Color(white: 0.07)], center: .init(x: 0.35, y: 0.3), startRadius: 0, endRadius: 4))
                    .frame(width: 5, height: 5)
                    .shadow(color: led ? Theme.yellow.opacity(0.7) : .clear, radius: 4)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 8).padding(.top, 6)
            }
            configuration.label
                .font(.system(size: 10, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(lit ? Color(red: 1, green: 0.95, blue: 0.94) : Theme.label)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 6)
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
            Text(legend).font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.muted)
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
            Text(legend).font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.muted)
        }
    }
}

/// En-tête : logotype MAUDITE MACHINE + "TUNER" espacé, comme l'en-tête de MM-RYTM.
struct TunerHeader: View {
    @Binding var search: String
    var body: some View {
        HStack(spacing: 18) {
            Asset.image("mm-logo").resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(height: 17)
                .accessibilityLabel("Maudite Machine")
            Text("TUNER").font(.system(size: 15, weight: .regular)).tracking(5).foregroundStyle(Theme.label)
            Spacer()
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
