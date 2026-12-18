import SwiftUI
import AppKit
import CoreText

/// Icônes Font Awesome Free (polices SIL OFL 1.1, voir FontAwesome-LICENSE.txt), dont les logos des sites en couleur.
enum FA {
    static let solid = "FontAwesome7Free-Solid"
    static let brands = "FontAwesome7Brands-Regular"

    static func register() {
        for name in ["fa-solid-900", "fa-brands-400"] {
            if let u = Bundle.main.url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(u as CFURL, .process, nil)
            }
        }
    }

    enum Glyph {
        case music, radio, playlist, folder, spotify, youtube, soundcloud, bandcamp
        var code: UInt32 {
            switch self {
            case .music: 0xf001
            case .radio: 0xf519        // tower-broadcast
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
