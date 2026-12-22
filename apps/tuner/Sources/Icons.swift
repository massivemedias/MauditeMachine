import SwiftUI
import AppKit
import CoreText

/// Icônes Font Awesome Free (polices SIL OFL 1.1, voir FontAwesome-LICENSE.txt), dont les logos des sites en couleur.
enum FA {
    static let solid = "FontAwesome7Free-Solid"
    static let brands = "FontAwesome7Brands-Regular"

    static func register() {
        for name in ["fa-solid-900", "fa-brands-400", "RobotRadicals", "PlusJakartaSans-ExtraBold", "PlusJakartaSans-Bold", "PlusJakartaSans-SemiBold", "PlusJakartaSans-Medium",
                     "BarlowSemiCondensed-SemiBold", "BarlowSemiCondensed-Medium"] {
            if let u = Bundle.main.url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(u as CFURL, .process, nil)
            }
        }
    }

    enum Glyph {
        case music, radio, editor, decks, playlist, folder, spotify, youtube, soundcloud, bandcamp
        var code: UInt32 {
            switch self {
            case .music: 0xf001
            case .radio: 0xf519        // tower-broadcast
            case .editor: 0xf83e       // wave-square
            case .decks: 0xf1de        // sliders
            case .playlist: 0xf03a     // list
            case .folder: 0xf8d9       // record-vinyl
            case .spotify: 0xf1bc
            case .youtube: 0xf167
            case .soundcloud: 0xf1be
            case .bandcamp: 0xf2d5
            }
        }
        var isBrand: Bool {
            switch self { case .spotify, .youtube, .soundcloud, .bandcamp: true; default: false }
        }
        /// Couleur officielle du site, nil = couleur d'accent de Tuner.
        var brandColor: Color? {
            switch self {
            case .spotify: Color(red: 0x1D / 255, green: 0xB9 / 255, blue: 0x54 / 255)
            case .youtube: Color(red: 1, green: 0, blue: 0x33 / 255)
            case .soundcloud: Color(red: 1, green: 0x55 / 255, blue: 0)
            case .bandcamp: Color(red: 0x1D / 255, green: 0xA0 / 255, blue: 0xC3 / 255)
            default: nil
            }
        }
    }
}

struct FAIcon: View {
    let glyph: FA.Glyph
    var size: CGFloat = 15
    @EnvironmentObject var appearance: Appearance

    var body: some View {
        Text(String(UnicodeScalar(glyph.code).map(Character.init) ?? " "))
            .font(.custom(glyph.isBrand ? FA.brands : FA.solid, size: size))
            .foregroundStyle(glyph.brandColor ?? appearance.accent)
            .frame(width: size + 7, alignment: .center)
    }
}

/// Ligne de la barre de gauche : icône Font Awesome + nom.
struct SideLabel: View {
    let title: String
    let glyph: FA.Glyph
    var body: some View {
        Label { Text(title) } icon: { FAIcon(glyph: glyph) }
    }
}

/// Codes Font Awesome (Free Solid) des touches.
enum FAI {
    static let repeatIcon: UInt32 = 0xf363
    static let infinity: UInt32 = 0xf534
    static let shuffle: UInt32 = 0xf074
    static let previous: UInt32 = 0xf048
    static let next: UInt32 = 0xf051
    static let wave: UInt32 = 0xf83e
    static let drum: UInt32 = 0xf569
    static let guitar: UInt32 = 0xf7a6
    static let microphone: UInt32 = 0xf130
    static let music: UInt32 = 0xf001
    static let record: UInt32 = 0xf111
    static let vinyl: UInt32 = 0xf8d9
    static let stop: UInt32 = 0xf04d
    static let play: UInt32 = 0xf04b
    static let download: UInt32 = 0xf019
    static let open: UInt32 = 0xf07c
    static let magnet: UInt32 = 0xf076
    static let zoomIn: UInt32 = 0xf00e
    static let zoomOut: UInt32 = 0xf010
    static let expand: UInt32 = 0xf065
    static let cut: UInt32 = 0xf0c4
    static let magic: UInt32 = 0xe2ca
    static let loop: UInt32 = 0xf2f1
    static let close: UInt32 = 0xf00d
    static let arrows: UInt32 = 0xf0b2
}

/// Icône Font Awesome par son code ; la couleur vient de la touche qui la porte.
struct FAGlyph: View {
    let code: UInt32
    var size: CGFloat = 13
    var body: some View {
        Text(String(UnicodeScalar(code).map(Character.init) ?? " "))
            .font(.custom(FA.solid, size: size))
            .tracking(0)
    }
}

/// Icône du mode de répétition : infini (lecture auto), boucle, boucle avec un petit 1.
struct RepeatGlyph: View {
    let mode: Player.RepeatMode
    var body: some View {
        switch mode {
        case .auto: FAGlyph(code: FAI.infinity, size: 13)
        case .all: FAGlyph(code: FAI.repeatIcon, size: 13)
        case .one:
            FAGlyph(code: FAI.repeatIcon, size: 13)
                .overlay(alignment: .topTrailing) {
                    Text("1").font(.jak(8, .heavy)).tracking(0)
                        .padding(.horizontal, 2.5).padding(.vertical, 0.5)
                        .background(Capsule().fill(Color.black.opacity(0.85)))
                        .foregroundStyle(Color.white)
                        .offset(x: 7, y: -6)
                }
        }
    }
}
