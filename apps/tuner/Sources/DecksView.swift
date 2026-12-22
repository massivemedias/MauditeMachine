import SwiftUI
import AppKit
import CoreText
import UniformTypeIdentifiers

// MM-DECKS dans Tuner : la face du VST3 (plugin/mm-decks, PluginEditor.cpp) redessinée telle quelle.
// Face de 1828 x 945 unités, mise à l'échelle de la fenêtre ; images des matières dans Resources/decks.

struct DecksWindowView: View {
    var body: some View {
        DecksFaceRep()
            .background(Color(red: 0.027, green: 0.027, blue: 0.027))
            .onAppear { DecksEngine.shared.start() }
            .onDisappear { DecksEngine.shared.leave() }
    }
}

struct DecksFaceRep: NSViewRepresentable {
    func makeNSView(context: Context) -> DecksFaceView { DecksFaceView() }
    func updateNSView(_ v: DecksFaceView, context: Context) {}
}

/// Espace dans la fenêtre MM-DECKS : PLAY de la dernière platine touchée.
enum DecksUI {
    static var lastDeck = 0
    static func spaceKey() {
        DecksEngine.shared.wake()
        DecksEngine.shared.locked { DecksEngine.shared.decks[lastDeck].togglePlay() }
    }
}

// MARK: - Dessin (les fonctions de PluginEditor.cpp)

private let OY: CGFloat = 85
private let kFaceW: CGFloat = 1828, kFaceH: CGFloat = 945
/// Fenêtre plus haute que la face : une bande d'ondes parallèles A / B (comme Rekordbox ou Serato) prend le surplus
/// au-dessus des platines, entre ces deux hauteurs (unités de la face). Sous le minimum : face centrée.
private let kBandMin: CGFloat = 110, kBandMax: CGFloat = 380
private let kDeckW: CGFloat = 580, kMixW: CGFloat = 620, kMixX: CGFloat = 604
private let kDeckX: [CGFloat] = [16, kMixX + kMixW + 8]
private let kPanelTop: CGFloat = 92, kPanelBottom: CGFloat = 1022
private let kChX: [CGFloat] = [kMixX + 110, kMixX + 270]
private let kRowLabelY: [CGFloat] = [355, 424, 512, 602, 694]
private func MX(_ x: CGFloat) -> CGFloat { kMixX + x }

private func argb(_ v: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255,
            alpha: CGFloat((v >> 24) & 255) / 255)
}
private extension CGColor {
    func a(_ x: CGFloat) -> CGColor { copy(alpha: max(0, min(1, x))) ?? self }
    func mulA(_ x: CGFloat) -> CGColor { copy(alpha: alpha * x) ?? self }
    func mix(_ o: CGColor, _ t: CGFloat) -> CGColor {
        let p = components ?? [0, 0, 0, 1], q = o.components ?? [0, 0, 0, 1]
        guard p.count >= 4, q.count >= 4 else { return self }
        return CGColor(srgbRed: p[0] + (q[0] - p[0]) * t, green: p[1] + (q[1] - p[1]) * t, blue: p[2] + (q[2] - p[2]) * t, alpha: p[3] + (q[3] - p[3]) * t)
    }
}

private enum Col {
    static let bg = argb(0xff070707), bone = argb(0xfff6f1e7), dim = argb(0x8cf6f1e7), faint = argb(0x24f6f1e7)
    static let cream = argb(0xffece6da), label = argb(0xffd8d2c6), grey = argb(0xff8f8a82)
    static let orange = argb(0xffff6a13), yellow = argb(0xffffd75e), red = argb(0xffe2412a)
    static let screen = argb(0xff000000), black = argb(0xff000000), white = argb(0xffffffff)
    static let title = argb(0xffe3ddd1), tickMajor = argb(0xffb9b3a8), tickMinor = argb(0xff6d6860)
}

private func R(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y - OY, width: w, height: h) }
private func X(_ d: Int, _ dx: CGFloat) -> CGFloat { kDeckX[d] + dx }

private enum Art {
    static var cache: [String: CGImage] = [:]
    static func img(_ name: String) -> CGImage? {
        if let i = cache[name] { return i }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        guard let url = Bundle.main.url(forResource: base, withExtension: ext, subdirectory: "decks"),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let i = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        cache[name] = i
        return i
    }
}

private struct Pen {
    let c: CGContext

    func fill(_ r: CGRect, _ col: CGColor) { c.setFillColor(col); c.fill(r) }
    func fillRound(_ r: CGRect, _ rad: CGFloat, _ col: CGColor) {
        c.setFillColor(col); c.addPath(CGPath(roundedRect: r, cornerWidth: min(rad, r.width / 2), cornerHeight: min(rad, r.height / 2), transform: nil)); c.fillPath()
    }
    func strokeRound(_ r: CGRect, _ rad: CGFloat, _ col: CGColor, _ w: CGFloat) {
        c.setStrokeColor(col); c.setLineWidth(w)
        c.addPath(CGPath(roundedRect: r, cornerWidth: min(rad, r.width / 2), cornerHeight: min(rad, r.height / 2), transform: nil)); c.strokePath()
    }
    func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ col: CGColor, _ w: CGFloat) {
        c.setStrokeColor(col); c.setLineWidth(w); c.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
    }
    func linear(_ r: CGRect, _ rad: CGFloat, _ top: CGColor, _ y0: CGFloat, _ bottom: CGColor, _ y1: CGFloat) {
        c.saveGState()
        c.addPath(CGPath(roundedRect: r, cornerWidth: min(rad, r.width / 2), cornerHeight: min(rad, r.height / 2), transform: nil)); c.clip()
        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1]) {
            c.drawLinearGradient(g, start: CGPoint(x: r.midX, y: y0), end: CGPoint(x: r.midX, y: y1), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        c.restoreGState()
    }
    func radial(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ cols: [CGColor], _ locs: [CGFloat]) {
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: cols as CFArray, locations: locs) else { return }
        c.drawRadialGradient(g, startCenter: CGPoint(x: cx, y: cy), startRadius: 0, endCenter: CGPoint(x: cx, y: cy), endRadius: r, options: [])
    }

    // images : le contexte a y vers le bas, l'image est retournée pour rester droite
    func image(_ name: String, _ r: CGRect, alpha: CGFloat = 1) {
        guard let i = Art.img(name) else { return }
        c.saveGState(); c.setAlpha(alpha); c.interpolationQuality = .high
        c.translateBy(x: r.minX, y: r.maxY); c.scaleBy(x: 1, y: -1)
        c.draw(i, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        c.restoreGState()
    }
    /// w = largeur logique de l'image entière, (ax, ay) = le pivot en pixels de l'image
    func rotated(_ name: String, _ cx: CGFloat, _ cy: CGFloat, _ w: CGFloat, _ ax: CGFloat, _ ay: CGFloat, _ angle: CGFloat) {
        guard let i = Art.img(name) else { return }
        let k = w / CGFloat(i.width)
        c.saveGState(); c.translateBy(x: cx, y: cy); c.rotate(by: angle)
        image(name, CGRect(x: -ax * k, y: -ay * k, width: CGFloat(i.width) * k, height: CGFloat(i.height) * k))
        c.restoreGState()
    }

    // texte : Plus Jakarta Sans (autrefois SF Pro comme la face) (taille JUCE = ascendante + descendante)
    enum Align { case left, center, right }
    static var fonts: [String: NSFont] = [:]
    static func font(_ size: CGFloat, _ weight: Int, mono: Bool) -> NSFont {
        let key = "\(size)-\(weight)-\(mono)"
        if let f = fonts[key] { return f }
        let w: NSFont.Weight = weight >= 800 ? .heavy : weight >= 700 ? .bold : weight >= 600 ? .semibold : .medium
        // Plus Jakarta Sans partout (Mika, 21 déc.) ; chiffres à chasse fixe pour les compteurs
        var f = NSFont(name: Jakarta.nsName(w), size: size * 0.838) ?? NSFont.systemFont(ofSize: size * 0.838, weight: w)
        if mono {
            let d = f.fontDescriptor.addingAttributes([.featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                                                          NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]])
            f = NSFont(descriptor: d, size: f.pointSize) ?? f
        }
        fonts[key] = f
        return f
    }
    static func line(_ s: String, _ size: CGFloat, _ weight: Int, _ col: CGColor, _ tracking: CGFloat, _ mono: Bool) -> CTLine {
        let a = NSAttributedString(string: s, attributes: [
            .font: font(size, weight, mono: mono),
            .kern: tracking * size,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): col
        ])
        return CTLineCreateWithAttributedString(a)
    }
    static func width(_ s: String, _ size: CGFloat, _ weight: Int = 700, _ tracking: CGFloat = 0, mono: Bool = false) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(s, size, weight, Col.black, tracking, mono), nil, nil, nil)) - (s.isEmpty ? 0 : tracking * size)
    }
    @discardableResult
    func text(_ s: String, _ x: CGFloat, _ cy: CGFloat, _ size: CGFloat, _ weight: Int, _ col: CGColor, _ al: Align = .left,
              _ tracking: CGFloat = 0, mono: Bool = false) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        let l = Pen.line(s, size, weight, col, tracking, mono)
        let w = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) - tracking * size
        let x0 = al == .left ? x : al == .center ? x - w / 2 : x - w
        c.saveGState()
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        c.textPosition = CGPoint(x: x0, y: cy + size * 0.287)
        CTLineDraw(l, c)
        c.restoreGState()
        return w
    }
    /// une icône Font Awesome centrée sur (cx, cy)
    func glyph(_ code: UInt32, _ cx: CGFloat, _ cy: CGFloat, _ size: CGFloat, _ col: CGColor) {
        guard let u = UnicodeScalar(code), let f = NSFont(name: FA.solid, size: size) else { return }
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: String(Character(u)), attributes: [
            .font: f, NSAttributedString.Key(kCTForegroundColorAttributeName as String): col]))
        let w = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
        c.saveGState()
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        c.textPosition = CGPoint(x: cx - w / 2, y: cy + size * 0.36)
        CTLineDraw(l, c)
        c.restoreGState()
    }
    @discardableResult
    func tab(_ s: String, _ x: CGFloat, _ cy: CGFloat, _ size: CGFloat, _ weight: Int, _ col: CGColor, _ al: Align = .left) -> CGFloat {
        text(s, x, cy, size, weight, col, al, 0, mono: true)
    }
    // Plus Jakarta Sans (onglet REKORDBOX)
    static var jfonts: [String: NSFont] = [:]
    static func jfont(_ size: CGFloat, _ weight: Int) -> NSFont {
        let key = "\(size)-\(weight)"
        if let f = jfonts[key] { return f }
        let name = weight >= 800 ? "PlusJakartaSans-ExtraBold" : weight >= 700 ? "PlusJakartaSans-Bold" : weight >= 600 ? "PlusJakartaSans-SemiBold" : "PlusJakartaSans-Medium"
        let f = NSFont(name: name, size: size * 0.838) ?? font(size, weight, mono: false)
        jfonts[key] = f
        return f
    }
    static func jline(_ s: String, _ size: CGFloat, _ weight: Int, _ col: CGColor) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
            .font: jfont(size, weight), NSAttributedString.Key(kCTForegroundColorAttributeName as String): col]))
    }
    static func fitJ(_ s: String, _ maxW: CGFloat, _ size: CGFloat, _ weight: Int) -> String {
        func w(_ t: String) -> CGFloat { CGFloat(CTLineGetTypographicBounds(jline(t, size, weight, Col.black), nil, nil, nil)) }
        if w(s) <= maxW { return s }
        var t = s
        while t.count > 1 && w(t + "...") > maxW { t.removeLast() }
        return t.trimmingCharacters(in: .whitespaces) + "..."
    }
    @discardableResult
    func jtext(_ s: String, _ x: CGFloat, _ cy: CGFloat, _ size: CGFloat, _ weight: Int, _ col: CGColor, _ al: Align = .left) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        let l = Pen.jline(s, size, weight, col)
        let w = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
        let x0 = al == .left ? x : al == .center ? x - w / 2 : x - w
        c.saveGState()
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        c.textPosition = CGPoint(x: x0, y: cy + size * 0.3)
        CTLineDraw(l, c)
        c.restoreGState()
        return w
    }

    // Noms de morceaux toujours en entier (Mika, 22 déc. : jamais de "...") : à la ligne d'abord, plus petit ensuite.
    // Rien ne défile, et la mise en page n'est calculée qu'une fois par nom.
    struct Block { let size: CGFloat, subSize: CGFloat, lines: [String], sub: [String], height: CGFloat }
    typealias Steps = [(CGFloat, CGFloat)]      // tailles (nom, ligne du dessous), de la plus grande à la plus petite
    static let deckSteps: Steps = [(24, 14), (21, 14), (19, 14), (17, 13), (15, 12.5), (13.5, 11.5), (12, 10.5), (10.5, 9.5), (9, 8.5)]
    static let listSteps: Steps = [(17, 13), (15, 13), (13, 10.5), (11.5, 10), (10, 9), (8.5, 8), (7, 7)]
    static let rbSteps: Steps = [(14, 0), (12, 0), (10.5, 0), (9, 0), (8, 0), (7, 0)]
    private static let lineK: CGFloat = 1.08, subK: CGFloat = 1.15, subGap: CGFloat = 2
    private static var blocks: [String: Block] = [:]

    /// Coupe aux espaces ; un mot plus long que la ligne est coupé où il faut.
    static func wrap(_ s: String, _ maxW: CGFloat, _ size: CGFloat, _ weight: Int) -> [String] {
        if s.isEmpty { return [] }
        if width(s, size, weight) <= maxW { return [s] }
        var out: [String] = [], cur = ""
        for word in s.split(separator: " ").map(String.init) {
            let next = cur.isEmpty ? word : cur + " " + word
            if width(next, size, weight) <= maxW { cur = next; continue }
            if !cur.isEmpty { out.append(cur) }
            cur = word
            while cur.count > 1 && width(cur, size, weight) > maxW {
                var n = cur.count - 1
                while n > 1 && width(String(cur.prefix(n)), size, weight) > maxW { n -= 1 }
                out.append(String(cur.prefix(n)))
                cur = String(cur.dropFirst(n))
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
    static func block(_ name: String, _ sub: String, _ maxW: CGFloat, _ maxH: CGFloat, _ steps: Steps) -> Block {
        let key = "\(maxW)|\(maxH)|\(name)\n\(sub)"
        if let b = blocks[key] { return b }
        var b = Block(size: 7, subSize: 7, lines: [name], sub: [], height: 0)
        for (a, z) in steps {
            let l = wrap(name, maxW, a, 700), u = wrap(sub, maxW, z, 500)
            let h = CGFloat(l.count) * a * lineK + (u.isEmpty ? 0 : subGap + CGFloat(u.count) * z * subK)
            b = Block(size: a, subSize: z, lines: l, sub: u, height: h)
            if h <= maxH { break }
        }
        if blocks.count > 3000 { blocks.removeAll() }
        blocks[key] = b
        return b
    }
    func block(_ b: Block, _ x: CGFloat, _ cy: CGFloat, _ col: CGColor, _ subCol: CGColor) {
        var y = cy - b.height / 2
        for l in b.lines { text(l, x, y + b.size * Pen.lineK / 2, b.size, 700, col); y += b.size * Pen.lineK }
        y += Pen.subGap
        for l in b.sub { text(l, x, y + b.subSize * Pen.subK / 2, b.subSize, 500, subCol); y += b.subSize * Pen.subK }
    }

    // les pièces de la face
    func screw(_ cx: CGFloat, _ cy: CGFloat) { image("screw.png", CGRect(x: cx - 8, y: cy - 8, width: 16, height: 16)) }

    func logo(_ x: CGFloat, _ y: CGFloat, _ h: CGFloat, _ col: CGColor) {
        let s = h / 1612
        let p = CGMutablePath()
        func pt(_ a: CGFloat, _ b: CGFloat) -> CGPoint { CGPoint(x: x + a * s, y: y + b * s) }
        p.move(to: pt(0, 599.955)); p.addLine(to: pt(0, 0.016)); p.addLine(to: pt(416.43, 0.016)); p.closeSubpath()
        p.move(to: pt(1891, 0.016)); p.addLine(to: pt(1891, 1612)); p.addLine(to: pt(1153.71, 1612)); p.addLine(to: pt(1153.71, 1208.3))
        p.addLine(to: pt(903.402, 1612)); p.addLine(to: pt(0, 1612)); p.addLine(to: pt(0, 1516.68)); p.addLine(to: pt(987.598, 0)); p.closeSubpath()
        c.setFillColor(col); c.addPath(p); c.fillPath()
    }

    func bracket(_ x0: CGFloat, _ x1: CGFloat, _ y: CGFloat, _ label: String, _ size: CGFloat = 11) {
        let w = Pen.width(label, size, 700, 0.22) + 22, mid = (x0 + x1) / 2
        let col = argb(0xff6f6a62)
        fill(CGRect(x: x0, y: y, width: mid - w / 2 - x0, height: 1.2), col)
        fill(CGRect(x: mid + w / 2, y: y, width: x1 - mid - w / 2, height: 1.2), col)
        fill(CGRect(x: x0, y: y - 6, width: 1.2, height: 7.2), col)
        fill(CGRect(x: x1 - 1.2, y: y - 6, width: 1.2, height: 7.2), col)
        text(label, mid, y + 0.5, size, 700, Col.label, .center, 0.22)
    }

    func pad(_ r: CGRect, _ lit0: CGFloat, red: Bool = false, _ label: String = "", _ size: CGFloat = 13, off: CGColor = Col.label) {
        var kind = "padsq", bw: CGFloat = 56, bh: CGFloat = 40
        if r.width >= 100 { kind = "padhot"; bw = 116; bh = 58 }
        else if r.width >= 64 { kind = "padmd"; bw = 70; bh = 40 }
        else if r.height <= 30 { kind = "padsm"; bw = 40; bh = 28 }
        let box = r.insetBy(dx: -8 * r.width / bw, dy: -8 * r.height / bh)
        image(kind + "-off.png", box)
        let lit = max(0, min(1, lit0))
        if lit > 0.01 { image(kind + (red ? "-red.png" : "-on.png"), box, alpha: lit) }
        if !label.isEmpty { text(label, r.midX, r.midY - 0.5, size, 700, off.mix(argb(0xff1a0f08), lit), .center, 0.12) }
    }

    func knobShadow(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) {
        let rr = r * 1.22, sx = cx + r * 0.06, sy = cy + r * 0.14
        radial(sx, sy, rr, [argb(0xb0000000), argb(0x66000000), argb(0x00000000)], [0, 0.72, 1])
    }
    func knob(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ v: CGFloat, orange: Bool = false) {
        let a = CGFloat.pi * (-0.75 + 1.5 * v)
        knobShadow(cx, cy, r)
        rotated(orange ? "k1-orange.png" : "k1.png", cx, cy, 288 * r / 120, 142.1, 143.5, a - 30.3 * .pi / 180)
    }
    func knobSmall(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ v: CGFloat) {
        let a = CGFloat.pi * (-0.75 + 1.5 * v)
        knobShadow(cx, cy, r)
        let w = 256 * r / 110
        rotated("k3.png", cx, cy, w, 129.83, 128.52, a)
        rotated("k3-cap.png", cx, cy, w, 129.83, 128.52, 0)
    }
    func selector(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ angle: CGFloat) {
        knobShadow(cx, cy, r * 0.9)
        let w = 384 * r / 172.83
        rotated("sel.png", cx, cy, w, 190.36, 190.16, angle - 59.65 * .pi / 180)
        rotated("sel-cap.png", cx, cy, w, 190.36, 190.16, 0)
    }
    func knobScale(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, centre: Bool = false) {
        for i in 0...10 {
            let a = CGFloat.pi * (-0.75 + 0.15 * CGFloat(i))
            let ends = i == 0 || i == 10, major = ends || (centre && i == 5)
            let r0 = r + 3.5, r1 = r + (ends ? 10 : 7)
            c.setStrokeColor(major ? Col.tickMajor : Col.tickMinor); c.setLineWidth(major ? 1.5 : 1.1)
            c.move(to: CGPoint(x: cx + r0 * sin(a), y: cy - r0 * cos(a))); c.addLine(to: CGPoint(x: cx + r1 * sin(a), y: cy - r1 * cos(a)))
            c.strokePath()
        }
    }
    func slot(_ cx: CGFloat, _ top: CGFloat, _ bottom: CGFloat) {
        let r = CGRect(x: cx - 6.5, y: top, width: 13, height: bottom - top)
        fillRound(r.offsetBy(dx: 0, dy: 1.2), 4, argb(0x30ffffff))
        fillRound(r, 4, argb(0xff020202))
        linear(r.insetBy(dx: 1.2, dy: 1.2), 3, argb(0xff000000), r.minY, argb(0xff151413), r.minY + 14)
        fill(CGRect(x: r.midX - 1.5, y: r.minY + 8, width: 3, height: r.height - 16), argb(0xff070707))
    }
    func recess(_ r: CGRect, _ rad: CGFloat) {
        strokeRound(r.offsetBy(dx: 0, dy: 1).insetBy(dx: -0.6, dy: -0.6), rad, argb(0x2affffff), 1.1)
        fillRound(r, rad, argb(0xff050505))
        linear(r, rad, argb(0xcc000000), r.minY, argb(0x00000000), r.minY + 7)
    }
    func roundButton(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) {
        let s = 108 * r / 44
        image("round.png", CGRect(x: cx - s / 2, y: cy - s / 2, width: s, height: s))
    }
    func ledRing(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ col: CGColor, _ level: CGFloat) {
        let rr = r * 0.86 - 4.5
        if level <= 0.01 { ellipse(cx, cy, rr, col.a(0.22).mix(argb(0xff201c18), 0.5), 2.6); return }
        for i in stride(from: 3, through: 1, by: -1) { ellipse(cx, cy, rr, col.a(0.09 * level), 2.6 + CGFloat(i) * 3.5) }
        ellipse(cx, cy, rr, col.a(0.35 + 0.65 * level), 2.6)
        ellipse(cx, cy, rr, Col.white.a(0.35 * level), 0.8)
    }
    func led(_ r: CGRect, _ col: CGColor, _ on: Bool) {
        if !on {
            linear(r, 1.5, argb(0xff1e2024), r.minY, argb(0xff111215), r.maxY)
            fill(CGRect(x: r.minX + 1.5, y: r.minY + 1, width: r.width - 3, height: 1.2), argb(0x12ffffff))
            return
        }
        fillRound(r.insetBy(dx: -3.5, dy: -3.5), 4, col.a(0.16))
        linear(r, 1.5, col.mix(Col.white, 0.3), r.minY, col.mix(Col.black, 0.15), r.maxY)
        fill(CGRect(x: r.minX + 1.5, y: r.minY + 1, width: r.width - 3, height: 1.2), Col.white.a(0.45))
    }
    func faderCap(_ cx: CGFloat, _ cy: CGFloat, _ w: CGFloat = 58, _ h: CGFloat = 26) {
        let r = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
        image("fader.png", r.insetBy(dx: -8 * w / 58, dy: -8 * h / 26))
    }
    func pill(_ r: CGRect, _ s: String, _ on: Bool, _ accent: CGColor = Col.bone, _ size: CGFloat = 13) {
        let isBone = accent == Col.bone
        if on { fillRound(r, r.height / 2, accent.a(0.12)) }
        strokeRound(r.insetBy(dx: 0.6, dy: 0.6), r.height / 2, on ? accent : (isBone ? Col.faint : accent.a(0.8)), on ? 1.6 : 1.2)
        text(s, r.midX, r.midY, size, 700, isBone ? Col.bone : accent, .center, 0.12)
    }

    // la forme d'onde (les couleurs WARM du site)
    // dans les tons de la couleur de Tuner (graves profonds, médiums, aigus clairs)
    static var waveC: [CGColor] { [AccentTone.cg(0.2), AccentTone.cg(0.55), AccentTone.cg(0.95)] }
    static var played: CGColor { let c = AccentTone.shade(0); return CGColor(srgbRed: c.r * 0.45, green: c.g * 0.45, blue: c.b * 0.45, alpha: 1) }
    static let bandH: [CGFloat] = [0.92, 0.72, 0.48]
    /// `played` = les barres d'avant ce temps ont le ton sombre (-1 : aucune, .infinity : toutes).
    func bars(_ r: CGRect, _ t: DeckTrack, _ t0: Double, _ t1: Double, _ count: Int, played: Double) {
        let nb = t.waveBins
        guard nb > 0, t1 > t0, count > 0 else { return }
        let barDur = (t1 - t0) / Double(count), pxPerSec = Double(r.width) / (t1 - t0)
        let cy = r.midY, hh = r.height * 0.5 - 1, len = t.lengthSec
        let paths = (0..<6).map { _ in CGMutablePath() }
        let k0 = Int(floor(t0 / barDur)), k1 = Int(ceil(t1 / barDur))
        let bw = max(1, CGFloat(barDur * pxPerSec * 0.62))
        guard k1 >= k0 else { return }
        t.wave.withUnsafeBufferPointer { w in
            for k in k0...k1 {
                let ts = Double(k) * barDur
                if ts < 0 || ts >= len { continue }
                let x = r.minX + CGFloat((ts - t0) * pxPerSec)
                if x + bw < r.minX || x > r.maxX { continue }
                let b0 = max(0, min(nb - 1, Int(ts * DeckTrack.waveRate)))
                let b1 = max(b0 + 1, min(nb, Int((ts + barDur) * DeckTrack.waveRate)))
                let pl = ts + barDur * 0.5 < played ? 1 : 0
                for j in 0..<3 {
                    var m: UInt8 = 0
                    for b in b0..<b1 { m = max(m, w[b * 4 + 1 + j]) }
                    let h = max(0.6, CGFloat(m) / 255 * Pen.bandH[j] * hh)
                    paths[j * 2 + pl].addRect(CGRect(x: x, y: cy - h, width: bw, height: 2 * h))
                }
            }
        }
        let wc = Pen.waveC, pc = Pen.played
        for j in 0..<3 {
            for pl in 0..<2 where !paths[j * 2 + pl].isEmpty {
                c.setFillColor(pl == 1 ? wc[j].mix(pc, j == 2 ? 0.5 : 0.62) : wc[j])
                c.addPath(paths[j * 2 + pl]); c.fillPath()
            }
        }
    }

    /// Un repère (CUE, HOT CUE) sur une onde. `slack` = il est dessiné même un peu hors du cadre (morceaux d'onde voisins).
    func marker(_ box: CGRect, _ x: CGFloat, _ col: CGColor, _ num: String, slack: CGFloat = 1) {
        if x < box.minX - slack || x > box.maxX + slack { return }
        fill(CGRect(x: x - 2, y: box.minY, width: 4, height: box.height), Col.black.a(0.8))
        fill(CGRect(x: x - 1, y: box.minY, width: 2, height: box.height), col)
        if !num.isEmpty {
            fillRound(CGRect(x: x, y: box.minY, width: 15, height: 15), 2, col)
            text(num, x + 7.5, box.minY + 7.5, 11, 700, Col.black, .center)
        } else {
            let tri = CGMutablePath()
            tri.move(to: CGPoint(x: x - 6, y: box.minY)); tri.addLine(to: CGPoint(x: x + 6, y: box.minY)); tri.addLine(to: CGPoint(x: x, y: box.minY + 8))
            tri.closeSubpath()
            c.setFillColor(col); c.addPath(tri); c.fillPath()
        }
    }

    /// Une image aux pixels de l'écran, dessinée une seule fois (unités de la face, y vers le bas). `opaque` = fond noir.
    static func bake(_ size: CGSize, _ px: CGFloat, opaque: Bool = false, _ draw: (Pen) -> Void) -> CGImage? {
        let fw = (size.width * px - 0.01).rounded(.up), fh = (size.height * px - 0.01).rounded(.up)
        guard fw >= 1, fh >= 1, fw < 16384, fh < 16384, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipFirst : .premultipliedFirst
        guard let c = CGContext(data: nil, width: Int(fw), height: Int(fh), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | alpha.rawValue) else { return nil }
        if opaque { c.setFillColor(Col.black); c.fill(CGRect(x: 0, y: 0, width: fw, height: fh)) }
        c.translateBy(x: 0, y: fh); c.scaleBy(x: fw / size.width, y: -fh / size.height)
        draw(Pen(c: c))
        return c.makeImage()
    }
}

private func clock(_ s0: Double, tenths: Bool = false) -> String {
    let s = s0.isFinite ? max(0, min(s0, 359_999)) : 0, t = Int(s)
    var out = "\(t / 60):" + String(format: "%02d", t % 60)
    if tenths { out += ".\(Int((s - Double(t)) * 10))" }
    return out
}

// MARK: - Géométrie (PluginEditor.cpp)

private enum G {
    static func screenBox(_ d: Int) -> CGRect { R(X(d, 24), 132, 532, 318) }
    static func tabPill(_ d: Int, _ tab: Int) -> CGRect {
        switch tab {
        case 0: return R(X(d, 58), 142, 88, 28)
        case 1: return R(X(d, 152), 142, 102, 28)
        case 2: return R(X(d, 260), 142, 120, 28)
        case 4: return R(X(d, 340), 178, 70, 28)
        case 5: return R(X(d, 474), 142, 74, 28)
        default: return R(X(d, 416), 178, 132, 28)
        }
    }
    static func searchBox(_ d: Int) -> CGRect { R(X(d, 34), 178, 298, 28) }
    static func listBox(_ d: Int) -> CGRect { R(X(d, 26), 214, 528, 232) }
    static let rowH: CGFloat = 46
    static func backBtn(_ d: Int) -> CGRect { R(X(d, 34), 140, 76, 56) }
    static func waveBox(_ d: Int) -> CGRect { R(X(d, 26), 206, 528, 150) }
    static func overBox(_ d: Int) -> CGRect { R(X(d, 26), 366, 528, 54) }
    static func zoomBtn(_ d: Int, _ i: Int) -> CGRect { R(X(d, i == 0 ? 444 : 522), 426, 30, 20) }
    static func gridBtn(_ d: Int) -> CGRect { R(X(d, 244), 425, 92, 22) }
    static func gridKey(_ d: Int, _ i: Int) -> CGRect { R(X(d, 26 + CGFloat(i) * 66.6), 384, 61.8, 36) }
    static func hotPad(_ d: Int, _ i: Int) -> CGRect { R(X(d, 37 + CGFloat(i) * 130), 466, 116, 58) }
    static func loopPad(_ d: Int, _ i: Int) -> CGRect { R(X(d, 37 + CGFloat(i) * 64), 554, 56, 40) }
    static func smplPad(_ d: Int, _ i: Int) -> CGRect { R(X(d, 305 + CGFloat(i) * 78), 554, 70, 40) }
    static func recPad(_ d: Int) -> CGRect { R(X(d, 473), 554, 70, 40) }
    static func bendPad(_ d: Int, _ i: Int) -> CGRect { R(X(d, 34 + CGFloat(i) * 62), 630, 56, 40) }
    static func cueC(_ d: Int) -> CGPoint { CGPoint(x: X(d, 82), y: 762 - OY) }
    static func playC(_ d: Int) -> CGPoint { CGPoint(x: X(d, 82), y: 910 - OY) }
    static let cueR: CGFloat = 46
    static func jogC(_ d: Int) -> CGPoint { CGPoint(x: X(d, 290), y: 820 - OY) }
    static func pitchX(_ d: Int) -> CGFloat { X(d, 500) }
    static let pitchTop: CGFloat = 690 - OY, pitchBot: CGFloat = 890 - OY
    static func pitchPad(_ d: Int, _ i: Int) -> CGRect { R(X(d, 428 + CGFloat(i) * 62), 940, 56, 40) }
    /// SYNC, MASTER, KEY SYNC sous le jog (comme les CDJ).
    static func syncPad(_ d: Int, _ i: Int) -> CGRect { R(X(d, 166 + CGFloat(i) * 84), 964, 76, 36) }
    static let fxScreen = R(MX(30), 134, 300, 84)
    static func timeBtn(_ i: Int) -> CGRect { R(MX(344 + CGFloat(i) * 44), 162, 40, 28) }
    static let fxR: CGFloat = 29
    static func fxKnobC(_ i: Int) -> CGPoint { CGPoint(x: MX(52 + CGFloat(i) * 66), y: 278 - OY) }
    static let fxToC = CGPoint(x: MX(556), y: 272 - OY)
    static let faderTop: CGFloat = 800 - OY, faderBot: CGFloat = 975 - OY
    static func faderX(_ c: Int) -> CGFloat { kChX[c] - 12 }
    static let masterC = CGPoint(x: MX(430), y: 400 - OY)
    static let recMixPad = R(MX(384), 476, 92, 40)
    static let looperScreen = R(MX(380), 596, 164, 52)
    static let looperLevelC = CGPoint(x: MX(578), y: 622 - OY)
    static func barsPad(_ i: Int) -> CGRect { R(MX(380 + CGFloat(i) * 56), 676, 48, 34) }
    static func looperPad(_ i: Int) -> CGRect { R(MX(380 + CGFloat(i) * 74), 736, 66, 40) }
    /// RESO : la résonance des deux FILTER (le bouton PARAMETER des DJM).
    static let resoC = CGPoint(x: MX(488), y: 814 - OY)
    static let machinesC = CGPoint(x: MX(430), y: 931 - OY)
    static let syncC = CGPoint(x: MX(540), y: 931 - OY)
    static func knobY(_ row: Int) -> CGFloat { [389, 466, 554, 645, 732][row] - OY }
    static func knobR(_ row: Int) -> CGFloat { [26, 32, 32, 32, 28][row] }
    static func fxToAngle(_ idx: Int) -> CGFloat { (idx == 2 ? -45 : idx == 3 ? 45 : 0) * .pi / 180 }
}

/// Un morceau de la liste de l'écran.
private struct DeckItem {
    let path: String, title: String, sub: String, bpm: Double, key: String
}

/// Ce que la face lit du moteur à chaque image (pris d'un coup sous le verrou).
private struct DeckSnap {
    var track: DeckTrack?
    var loading = false, error = "", pos = 0.0, cue = 0.0, loopS = -1.0, loopE = -1.0, loopBeats = 0
    var playing = false, sync = false, bend = 0, hasSample = false, samplePlaying = false
    var master = false, keySync = false, keySemis = 0, waiting = false
    var hot = [-1.0, -1.0, -1.0, -1.0]
    var pf = 1.0, pitch: Float = 0, rate = 0.0, bpm = 0.0, first = 0.0
    var rec = false, recSec = 0.0
}

// MARK: - Les vues de la face
// Avant, toute la face était redessinée par le processeur à chaque image. Maintenant : un fond dessiné une fois, une petite
// vue par pièce (redessinée seulement quand ce qu'elle montre change), et les ondes et les vinyles en images que la carte
// graphique fait glisser et tourner.

/// Un calque qui ne s'anime jamais tout seul.
private final class StillLayer: CALayer {
    override func action(forKey event: String) -> CAAction? { nil }
}

/// Vue faite de calques posés à la main ; la souris passe à travers.
private class LayerView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        let l = StillLayer()
        l.masksToBounds = true
        layer = l
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func show(_ on: Bool) { if isHidden == on { isHidden = !on } }
}

/// Une pièce de la face (une touche, un knob, un compteur).
private final class ZoneView: NSView {
    var box: CGRect
    private let gap: TimeInterval, shown: () -> Bool, sign: (inout Hasher) -> Void, paint: (Pen) -> Void
    private var sig: Int?, epoch = -1, drawnAt = 0.0
    private var map = CGAffineTransform.identity

    /// `gap` = au plus un dessin par `gap` secondes ; `sign` = tout ce que la pièce montre.
    init(_ box: CGRect, gap: TimeInterval, shown: @escaping () -> Bool, sign: @escaping (inout Hasher) -> Void, paint: @escaping (Pen) -> Void) {
        self.box = box; self.gap = gap; self.shown = shown; self.sign = sign; self.paint = paint
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.contentsFormat = .RGBA8Uint
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func place(_ f: CGRect, _ m: CGAffineTransform) { if frame != f { frame = f }; map = m }
    func refresh(_ now: TimeInterval, _ e: Int) {
        let on = shown()
        if isHidden == on { isHidden = !on }
        guard on else { sig = nil; return }
        if gap > 0, sig != nil, e == epoch, now - drawnAt < gap { return }
        var h = Hasher()
        sign(&h)
        let v = h.finalize()
        if v != sig || e != epoch { sig = v; epoch = e; drawnAt = now; needsDisplay = true }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.saveGState(); c.concatenate(map)
        paint(Pen(c: c))
        c.restoreGState()
    }
}

/// L'onde qui défile, la tête de lecture au centre : grille des temps, boucle, CUE et HOT CUES. Elle est dessinée par
/// morceaux d'une demi-largeur (une fois avant la tête, une fois après, dans le ton sombre), puis seulement déplacée.
private final class WaveStrip: LayerView {
    struct Look: Equatable {
        var track: ObjectIdentifier, epoch = 0, bpm = 0.0, first = 0.0, loopS = -1.0, loopE = -1.0, cue = 0.0, hot: [Double] = []
        var grid = false, count = 0, wide: CGFloat = 0, tall: CGFloat = 0, px: CGFloat = 0
    }
    private static let lead = 0.19      // un morceau commence dans le vide entre deux barres : aucun joint visible
    private let halves = [StillLayer(), StillLayer()], shade = StillLayer(), head = StillLayer()
    private var tiles: [[Int: StillLayer]] = [[:], [:]]
    private var look: Look?, winKey = 0.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        for h in halves { h.masksToBounds = true; h.anchorPoint = .zero; layer?.addSublayer(h) }
        shade.backgroundColor = Col.black.a(0.85); head.backgroundColor = Col.white
        layer?.addSublayer(shade); layer?.addSublayer(head)
    }
    required init?(coder: NSCoder) { fatalError() }

    func drop() { for h in 0..<2 { for (_, l) in tiles[h] { l.removeFromSuperlayer() }; tiles[h] = [:] }; look = nil }

    /// `win` = secondes du morceau montrées sur `wide` unités, `scale` = points par unité, `back` = pixels par point.
    func update(_ t: DeckTrack, _ s: DeckSnap, pos: Double, win: Double, count: Int, grid: Bool, wide: CGFloat, scale: CGFloat, back: CGFloat, epoch: Int) {
        let w = bounds.width, h = bounds.height
        guard w > 4, h > 2, win > 0.01, win.isFinite, pos.isFinite, count > 1 else { return }
        let now = Look(track: ObjectIdentifier(t), epoch: epoch, bpm: s.bpm, first: s.first, loopS: s.loopS, loopE: s.loopE, cue: s.cue, hot: s.hot,
                       grid: grid, count: count, wide: wide, tall: h / scale, px: scale * back)
        // le pitch change un peu la largeur : les mêmes images sont étirées tant que c'est invisible (1,5 %)
        if now != look || abs(win / winKey - 1) > 0.015 { drop(); look = now; winKey = win }
        let n = max(8, count / 2), bar = winKey / Double(count), span = Double(n) * bar
        let pts = Double(wide * scale) / win
        let mid = (w / 2 * back).rounded() / back
        let edges = [pos - Double(mid) / pts, pos, pos + Double(w - mid) / pts]
        for half in 0..<2 {
            let f = CGRect(x: half == 0 ? 0 : mid, y: 0, width: half == 0 ? mid : w - mid, height: h)
            if halves[half].frame != f { halves[half].frame = f }
            let a = edges[half], b = edges[half + 1]
            let j0 = Int(floor((a / bar + Self.lead) / Double(n))), j1 = Int(floor((b / bar + Self.lead) / Double(n)))
            for (j, l) in tiles[half] where j < j0 - 1 || j > j1 + 1 { l.removeFromSuperlayer(); tiles[half][j] = nil }
            guard j1 >= j0, j1 - j0 < 12 else { continue }
            for j in j0...j1 {
                let start = (Double(j * n) - Self.lead) * bar
                if start > t.lengthSec + 1 || start + span < -1 { continue }      // rien avant le début ni après la fin
                let l: StillLayer
                if let old = tiles[half][j] { l = old } else {
                    l = StillLayer()
                    l.anchorPoint = .zero; l.isOpaque = true; l.edgeAntialiasingMask = []
                    l.contents = render(t, now, start, span, n, past: half == 0)
                    halves[half].addSublayer(l)
                    tiles[half][j] = l
                }
                let size = CGRect(x: 0, y: 0, width: span * pts, height: Double(h))
                if l.bounds != size { l.bounds = size }
                l.position = CGPoint(x: (start - a) * pts, y: 0)
            }
        }
        let s5 = CGRect(x: mid - 2.5 * scale, y: 0, width: 5 * scale, height: h)
        if shade.frame != s5 { shade.frame = s5; head.frame = CGRect(x: mid - scale, y: 0, width: 2 * scale, height: h) }
    }

    private func render(_ t: DeckTrack, _ k: Look, _ t0: Double, _ span: Double, _ n: Int, past: Bool) -> CGImage? {
        let size = CGSize(width: k.wide * CGFloat(n) / CGFloat(k.count), height: k.tall), t1 = t0 + span
        let r = CGRect(origin: .zero, size: size), pxs = Double(size.width) / span
        func x(_ sec: Double) -> CGFloat { CGFloat((sec - t0) * pxs) }
        return Pen.bake(size, k.px, opaque: true) { g in
            if k.loopS >= 0 && k.loopE > k.loopS {
                let a = max(0, x(k.loopS)), e = min(size.width, x(k.loopE))
                if e > a { g.fill(CGRect(x: a, y: 0, width: e - a, height: size.height), Col.orange.a(0.16)) }
            }
            let beat = k.bpm > 0 ? 60 / k.bpm : 0
            let beats = beat > 0 ? Array(Int(floor((t0 - k.first) / beat))...Int(ceil((t1 - k.first) / beat))) : []
            for b in beats {
                let sec = k.first + Double(b) * beat
                if sec < 0 { continue }
                let one = ((b % 4) + 4) % 4 == 0
                g.fill(CGRect(x: x(sec) - 0.5, y: 0, width: one ? 1.4 : 1, height: size.height), one ? argb(0x55f6f1e7) : argb(0x1ff6f1e7))
            }
            g.bars(r, t, t0, t1, n, played: past ? .infinity : -1)
            if k.grid {      // réglage du grid : les temps passent par-dessus l'onde
                for b in beats {
                    let sec = k.first + Double(b) * beat
                    if sec < 0 { continue }
                    g.fill(CGRect(x: x(sec) - 0.8, y: 0, width: 1.6, height: size.height), ((b % 4) + 4) % 4 == 0 ? Col.orange : Col.white.a(0.8))
                }
            }
            g.marker(r, x(k.cue), Col.yellow, "", slack: 20)
            for i in 0..<k.hot.count where k.hot[i] >= 0 { g.marker(r, x(k.hot[i]), Col.orange, "\(i + 1)", slack: 20) }
        }
    }
}

/// La piste entière : l'onde et les repères sont deux images, le voile et la tête glissent dessus.
private final class OverStrip: LayerView {
    struct Look: Equatable { var track: ObjectIdentifier, epoch = 0, size = CGSize.zero, px: CGFloat = 0 }
    struct Marks: Equatable { var look: Look, loopS = -1.0, loopE = -1.0, cue = 0.0, hot: [Double] = [] }
    static let edge: CGFloat = 2        // le repère CUE dépasse un peu du cadre
    private let wave = StillLayer(), veil = StillLayer(), marks = StillLayer(), head = StillLayer()
    private var look: Look?, seen: Marks?

    override init(frame: NSRect) {
        super.init(frame: frame)
        veil.backgroundColor = argb(0x99000000); head.backgroundColor = Col.white
        for l in [wave, veil, marks, head] { layer?.addSublayer(l) }
    }
    required init?(coder: NSCoder) { fatalError() }
    func drop() { look = nil; seen = nil; wave.contents = nil; marks.contents = nil }

    func update(_ t: DeckTrack, _ s: DeckSnap, pos: Double, scale: CGFloat, back: CGFloat, epoch: Int) {
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        guard size.width > 8, size.height > 4 else { return }
        let len = max(1, t.lengthSec), ob = CGRect(origin: .zero, size: size).insetBy(dx: Self.edge, dy: 0)
        func x(_ sec: Double) -> CGFloat { ob.minX + CGFloat(sec / len) * ob.width }
        let k = Look(track: ObjectIdentifier(t), epoch: epoch, size: size, px: scale * back)
        if k != look {
            look = k
            for l in [wave, marks] { l.frame = bounds }
            wave.contents = Pen.bake(size, k.px) { $0.bars(ob, t, 0, len, 220, played: -1) }
        }
        let m = Marks(look: k, loopS: s.loopS, loopE: s.loopE, cue: s.cue, hot: s.hot)
        if m != seen {
            seen = m
            marks.contents = Pen.bake(size, k.px) { g in
                if m.loopS >= 0 && m.loopE > m.loopS {
                    g.fill(CGRect(x: x(m.loopS), y: 0, width: x(m.loopE) + 1 - x(m.loopS), height: size.height), Col.orange.a(0.3))
                }
                g.marker(ob, x(m.cue), Col.yellow, "")
                for h in m.hot where h >= 0 { g.fill(CGRect(x: x(h) - 1, y: 0, width: 2, height: size.height), Col.orange) }
                g.c.setStrokeColor(Col.faint); g.c.setLineWidth(1); g.c.stroke(ob.insetBy(dx: 0.5, dy: 0.5))
            }
        }
        let px = (x(max(0, min(len, pos))) * scale * back).rounded() / back
        let v = CGRect(x: ob.minX * scale, y: 0, width: max(0, px - ob.minX * scale), height: bounds.height)
        if veil.frame != v { veil.frame = v; head.frame = CGRect(x: px - scale, y: 0, width: 2 * scale, height: bounds.height) }
    }
}

/// Le vinyle : le disque tourne à 33 tours, le reflet reste fixe.
private final class JogView: LayerView {
    private let disc = StillLayer(), sheen = StillLayer()
    private var key = CGSize.zero, turn: CGFloat = .nan

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.masksToBounds = false
        layer?.addSublayer(disc); layer?.addSublayer(sheen)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ rot: CGFloat, px: CGFloat) {
        let k = CGSize(width: bounds.width, height: px)
        if k != key, bounds.width > 4 {
            key = k; turn = .nan
            let side = CGSize(width: 218, height: 218)
            disc.setAffineTransform(.identity)
            for l in [disc, sheen] { l.frame = bounds }
            disc.contents = Pen.bake(side, px) { g in
                g.image("jog-record.png", CGRect(origin: .zero, size: side))
                g.fillRound(CGRect(x: 109 - 2, y: 109 - 104, width: 4, height: 15), 1.5, argb(0xfff2eee6).a(0.9))
            }
            sheen.contents = Pen.bake(side, px) { $0.image("jog-sheen.png", CGRect(origin: .zero, size: side)) }
        }
        guard rot != turn else { return }
        turn = rot
        disc.setAffineTransform(CGAffineTransform(rotationAngle: disc.contentsAreFlipped() ? rot : -rot))
    }
}

// MARK: - La face

final class DecksFaceView: NSView, NSTextFieldDelegate {
    private enum Hit { case none, knob, fader, pitch, jog, jogCentre, cue, bend, pitchPad, list, tab, hotCue, loop, sampler, recDeck, recMix, time, fxTo,
                       machines, sync, deckSync, master, keySync, play, back, overview, wave, zoom, looperBars, looperPad, lane, gridToggle, gridKey, gridDrag }
    private enum Param: Equatable { case gain(Int), hi(Int), mid(Int), low(Int), filter(Int), reso, fader(Int), master, fx(Int), looperLevel, pitch(Int), fxTo }
    private struct Target {
        var type = Hit.none, param: Param?, deck = -1, index = -1
        var startValue: CGFloat = 0, startY: CGFloat = 0, startAngle: CGFloat = 0, grab: CGFloat = 0, moved = false
    }

    private let eng = DecksEngine.shared
    private var scale: CGFloat = 1, origin = CGPoint.zero, back: CGFloat = 2
    /// Hauteur de la bande d'ondes parallèles (0 = pas de bande), et secondes réelles montrées par ses deux lignes.
    private var band: CGFloat = 0
    private var laneZoom = 12.0
    private var faceH: CGFloat { kFaceH + band }
    private var search: [NSTextField] = []
    private var tabs = (0..<2).map { UserDefaults.standard.integer(forKey: "decksTab\($0)") }, scroll = [0, 0], keysOn = [false, false], browsing = [false, false], zoom = [8.0, 8.0]
    /// GRID : l'écran passe en réglage du grid à la main (glisser l'onde, touches à la place de la vue d'ensemble).
    private var gridMode = [false, false]
    private static let gridKeys: [(String, DecksEngine.GridEdit)] = [
        ("- 10", .shift(-0.010)), ("- 1", .shift(-0.001)), ("+ 1", .shift(0.001)), ("+ 10", .shift(0.010)),
        ("1 HERE", .oneHere), ("BPM -", .bpm(-0.01)), ("BPM +", .bpm(0.01)), ("RESET", .reset)]
    private var lastTrack: [ObjectIdentifier?] = [nil, nil]
    private var selected = ["", ""], sure = ["", ""], sureAt = [0.0, 0.0], wheelAcc: [CGFloat] = [0, 0]
    private var meterLevel: [Float] = [0, 0], masterLevel: [Float] = [0, 0]
    private var pitchHeld = -1, hotHeld = -1
    private var drag = Target()
    private var dropHighlight = -1
    private var snaps = [DeckSnap(), DeckSnap()]
    private var mix = MixerParams()
    private var looperState = DeckLooper.State.empty, looperProgress: Float = 0, looperLength = 0.0
    private var recMixOn = false, recMixSec = 0.0, hasRecording = false
    private var shownBpm = 120.0
    private var wasPlaying = false
    private var itemCache: [(key: String, items: [DeckItem])] = [("", []), ("", [])]

    // le fond, les pièces, les ondes et les vinyles
    private let backdrop = LayerView(frame: .zero)
    private var zones: [ZoneView] = [], laneInfo: [ZoneView] = [], laneEmpty: [ZoneView] = []
    private let waves = [WaveStrip(frame: .zero), WaveStrip(frame: .zero)], lanes = [WaveStrip(frame: .zero), WaveStrip(frame: .zero)]
    private let overs = [OverStrip(frame: .zero), OverStrip(frame: .zero)], jogs = [JogView(frame: .zero), JogView(frame: .zero)]
    /// Change quand tout doit être redessiné (taille de la fenêtre, écran, couleur de Tuner).
    private var epoch = 0
    private var drawnFor: (size: CGSize, back: CGFloat) = (.zero, 0), accent = "", accentAt = 0.0

    // la cadence
    private enum Pace { case off, fast, idle, hidden }
    private var pace = Pace.off
    private var timer: Timer?, link: AnyObject?
    private var awakeUntil: TimeInterval = 0, lastTick: TimeInterval = 0
    /// Position affichée : le moteur avance par blocs de 10 ms, l'écran par images de 16 ms.
    private var shownPos = [0.0, 0.0]
    private var blink: CGFloat = 1

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Col.bg }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 1280, height: 662))
        wantsLayer = true
        registerForDraggedTypes([.fileURL, .string])
        addSubview(backdrop)
        buildZones()
        for d in 0..<2 {
            let f = NSTextField()
            f.isBordered = false; f.isBezeled = false; f.drawsBackground = false; f.focusRingType = .none
            f.textColor = NSColor(cgColor: Col.bone); f.delegate = self; f.tag = d
            f.cell?.usesSingleLineMode = true; f.cell?.isScrollable = true
            f.isHidden = true
            addSubview(f)
            search.append(f)
        }
        buildDropZones()
        NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Cadence
    // 60 images par seconde quand ça joue ou quand la souris agit, 10 au repos, 2 quand la fenêtre est cachée.

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
        if window == nil { setPace(.off) } else { poke(); tick() }
    }
    @objc private func visibilityChanged(_ n: Notification) {
        guard let w = window, (n.object as? NSWindow) === w else { return }
        tick()
    }
    @objc private func beat(_ sender: Any?) { tick() }

    private func setPace(_ p: Pace) {
        guard p != pace else { return }
        pace = p
        timer?.invalidate(); timer = nil
        if #available(macOS 14.0, *) {
            if p == .fast {
                if link == nil {
                    let l = displayLink(target: self, selector: #selector(beat(_:)))
                    l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                    l.add(to: .main, forMode: .common)
                    link = l
                }
                (link as? CADisplayLink)?.isPaused = false
            } else if p == .off {
                (link as? CADisplayLink)?.invalidate(); link = nil
            } else {
                (link as? CADisplayLink)?.isPaused = true
            }
        }
        // en rapide, le minuteur suffit sur macOS 13 ; ailleurs il sert de garde si l'écran ne donne plus d'image
        let every: TimeInterval
        switch p {
        case .off: return
        case .fast: every = link == nil ? 1.0 / 60 : 0.5
        case .idle: every = 0.1
        case .hidden: every = 0.5
        }
        let t = Timer(timeInterval: every, target: self, selector: #selector(beat(_:)), userInfo: nil, repeats: true)
        t.tolerance = every * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    /// Un geste : la face passe tout de suite en rapide, et la sortie audio se réveille si elle dormait.
    private func poke() {
        awakeUntil = ProcessInfo.processInfo.systemUptime + 1.5
        eng.wake()
        if window != nil, pace == .idle { setPace(.fast) }
    }

    // MARK: Échelle

    override func layout() {
        super.layout()
        // la largeur fixe l'échelle ; le surplus de hauteur devient la bande d'ondes parallèles
        back = max(1, window?.backingScaleFactor ?? back)
        let sw = bounds.width / kFaceW, sh = bounds.height / kFaceH
        scale = max(0.1, min(sw, sh))
        let extra = sh > sw ? bounds.height / scale - kFaceH : 0
        band = extra >= kBandMin ? (min(extra, kBandMax) * 2).rounded() / 2 : 0
        origin = CGPoint(x: ((bounds.width - kFaceW * scale) / 2 * back).rounded() / back, y: ((bounds.height - faceH * scale) / 2 * back).rounded() / back)
        for d in 0..<2 {
            let b = G.searchBox(d).insetBy(dx: 2, dy: 2)
            let font = Pen.font(15 * scale, 500, mono: false)
            let h = ceil(font.ascender - font.descender + 4)
            search[d].font = font
            search[d].placeholderAttributedString = NSAttributedString(string: "Search", attributes: [
                .font: font, .foregroundColor: NSColor(cgColor: argb(0xff77736c)) ?? .gray])
            search[d].frame = CGRect(x: origin.x + (b.minX + 10) * scale, y: origin.y + (b.midY + band) * scale - h / 2,
                                     width: (b.width - 14) * scale, height: h)
        }
        for d in 0..<2 where band > 0 {
            let l = lane(d), w = laneWave(d)
            laneInfo[d].box = CGRect(x: l.minX, y: l.minY, width: w.minX - l.minX, height: l.height)
            laneEmpty[d].box = CGRect(x: w.minX, y: l.minY, width: 200, height: l.height)
            lanes[d].frame = snapped(w).0
        }
        for z in zones { let (f, m) = snapped(z.box); z.place(f, m) }
        for d in 0..<2 {
            waves[d].frame = snapped(G.waveBox(d)).0
            overs[d].frame = snapped(G.overBox(d).insetBy(dx: -OverStrip.edge, dy: 0)).0
            let j = G.jogC(d)
            jogs[d].frame = CGRect(x: origin.x + (j.x - 109) * scale, y: origin.y + (j.y - 109 + band) * scale, width: 218 * scale, height: 218 * scale)
        }
        // pendant qu'on étire la fenêtre, les images suivent ; elles sont refaites nettes à la fin
        if !inLiveResize || backdrop.layer?.contents == nil { redrawAll() } else { placeBackdrop() }
    }
    override func viewDidEndLiveResize() { super.viewDidEndLiveResize(); redrawAll() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsLayout = true }

    /// Unités de la face -> cadre de la vue, élargi au pixel, et la transformation pour dessiner dedans.
    private func snapped(_ r: CGRect) -> (CGRect, CGAffineTransform) {
        let k = scale * back
        let x0 = floor(origin.x * back + r.minX * k + 0.01) / back, y0 = floor(origin.y * back + (r.minY + band) * k + 0.01) / back
        let x1 = ceil(origin.x * back + r.maxX * k - 0.01) / back, y1 = ceil(origin.y * back + (r.maxY + band) * k - 0.01) / back
        return (CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0)),
                CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: origin.x - x0, ty: origin.y - y0 + band * scale))
    }
    private func placeBackdrop() {
        backdrop.frame = CGRect(x: origin.x, y: origin.y, width: (kFaceW * scale * back - 0.01).rounded(.up) / back,
                                height: (faceH * scale * back - 0.01).rounded(.up) / back)
    }
    /// Le fond et toutes les pièces, si la taille ou l'écran ont changé.
    private func redrawAll() {
        placeBackdrop()
        guard window != nil, bounds.width > 20, bounds.height > 20, drawnFor.size != bounds.size || drawnFor.back != back else { return }
        drawnFor = (bounds.size, back)
        backdrop.layer?.contents = renderBackground()
        epoch += 1
        refresh(ProcessInfo.processInfo.systemUptime)
    }

    /// Point de la vue -> unités de la face (la bande d'ondes est au-dessus, en y négatif).
    private func face(_ p: NSPoint) -> CGPoint { CGPoint(x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale - band) }

    // MARK: Bande d'ondes parallèles

    private var bandPanel: CGRect { CGRect(x: 16, y: -band + 7, width: kFaceW - 32, height: band - 8) }
    private var bandScreen: CGRect { bandPanel.insetBy(dx: 34, dy: 14) }
    private static let laneInfoW: CGFloat = 170
    private func lane(_ d: Int) -> CGRect {
        let sb = bandScreen, lh = (sb.height - 1) / 2
        return CGRect(x: sb.minX, y: sb.minY + CGFloat(d) * (lh + 1), width: sb.width, height: lh)
    }
    private func laneWave(_ d: Int) -> CGRect {
        let l = lane(d)
        return CGRect(x: l.minX + Self.laneInfoW, y: l.minY + 3, width: l.width - Self.laneInfoW - 6, height: l.height - 6)
    }

    // MARK: Lecture de l'état

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.25, max(0, now - lastTick))
        lastTick = now
        var s = [DeckSnap(), DeckSnap()]
        var anyPlaying = false
        eng.locked {
            for d in 0..<2 {
                let k = eng.decks[d]
                var n = DeckSnap()
                n.track = k.track; n.loading = k.loading; n.error = k.error; n.pos = k.positionSec; n.rate = k.lastRate
                n.bpm = k.track?.bpm ?? 0; n.first = k.track?.firstBeat ?? 0
                let sr = k.track?.sampleRate ?? 44100
                n.cue = k.cuePos / sr; n.loopS = k.loopStart >= 0 ? k.loopStart / sr : -1; n.loopE = k.loopEnd >= 0 ? k.loopEnd / sr : -1
                n.loopBeats = k.loopBeatsActive; n.playing = k.playing; n.sync = k.syncOn; n.bend = k.bend
                n.hasSample = k.sample != nil; n.samplePlaying = k.samplePos >= 0
                n.hot = (0..<4).map { k.hotCueSec($0) }
                n.pf = eng.pitchFactor(d)
                n.pitch = eng.isFollower(d) ? Float(max(-1, min(1, eng.syncPitch[d]))) : eng.params.pitch[d]
                n.master = eng.master == d; n.keySync = k.keySync; n.keySemis = k.keySemis; n.waiting = k.startIn >= 0
                n.rec = eng.recDeck[d].active; n.recSec = eng.recDeck[d].elapsed
                anyPlaying = anyPlaying || k.playing
                s[d] = n
            }
            mix = eng.params
            looperState = eng.looper.state; looperProgress = eng.looper.progress; looperLength = eng.looper.lengthSec
            recMixOn = eng.recMix.active; recMixSec = eng.recMix.elapsed
            hasRecording = eng.lastRecording != nil
            shownBpm = eng.shownBpm
            let fall = Float(dt * 1.05)
            for c in 0..<2 {
                let pk = max(eng.meters[c * 2], eng.meters[c * 2 + 1])
                meterLevel[c] = max(level(pk), meterLevel[c] - fall)
            }
            for c in 0..<2 { masterLevel[c] = max(level(eng.masterMeters[c]), masterLevel[c] - fall) }
        }
        for d in 0..<2 {
            // la position affichée avance à la vitesse de la platine et se recale en douceur sur le moteur ; un saut
            // (boucle, HOT CUE, autre morceau) est suivi tout de suite
            let id = s[d].track.map { ObjectIdentifier($0) }
            if s[d].playing && id == lastTrack[d] && s[d].rate.isFinite {
                let q = shownPos[d] + dt * s[d].rate, err = s[d].pos - q
                shownPos[d] = abs(err) > 0.07 ? s[d].pos : max(0, q + err * min(1, dt * 7))
            } else { shownPos[d] = s[d].pos }
            s[d].pos = shownPos[d]
        }
        snaps = s
        // un seul son dans Tuner : une platine qui part coupe le reste
        if anyPlaying && !wasPlaying {
            Player.shared.pauseForEditor()
            EditorModel.shared.stop()
        }
        wasPlaying = anyPlaying
        for d in 0..<2 {
            let id = s[d].track.map { ObjectIdentifier($0) }
            if id != lastTrack[d] {
                lastTrack[d] = id
                gridMode[d] = false
                if id != nil { browsing[d] = false }
            }
            let on = showList(d)
            if search[d].isHidden == on { search[d].isHidden = !on }
        }
        guard let w = window else { return }
        let running = looperState == .recording || looperState == .playing || looperState == .overdub || looperState == .armed
        let moving = anyPlaying || running || s.contains { $0.samplePlaying }
            || meterLevel.contains { $0 > 0.001 } || masterLevel.contains { $0 > 0.001 } || now < awakeUntil
        if !w.occlusionState.contains(.visible) { setPace(.hidden); return }
        setPace(moving ? .fast : .idle)
        refresh(now)
    }
    private func level(_ pk: Float) -> Float { pk > 0 ? max(0, min(1, (20 * log10(pk) + 48) / 51)) : 0 }

    /// Chaque pièce regarde si ce qu'elle montre a changé ; les ondes, les vinyles et les têtes de lecture glissent.
    private func refresh(_ now: TimeInterval) {
        if now - accentAt > 0.5 {
            accentAt = now
            let a = UserDefaults.standard.string(forKey: "accentHex") ?? ""
            if a != accent { accent = a; epoch += 1 }
        }
        blink = CGFloat(((0.55 + 0.45 * sin(now * 6)) * 10).rounded() / 10)
        for z in zones { z.refresh(now, epoch) }
        let px = scale * back
        for d in 0..<2 {
            let s = snaps[d]
            let onScreen = !showList(d)
            waves[d].show(onScreen && s.track != nil)
            overs[d].show(onScreen && s.track != nil && !gridMode[d])
            lanes[d].show(band > 0 && s.track != nil)
            if let t = s.track {
                if onScreen {
                    waves[d].update(t, s, pos: s.pos, win: zoom[d], count: 110, grid: gridMode[d], wide: G.waveBox(d).width, scale: scale, back: back, epoch: epoch)
                    if !gridMode[d] { overs[d].update(t, s, pos: s.pos, scale: scale, back: back, epoch: epoch) }
                }
                if band > 0 {
                    let w = laneWave(d).width
                    lanes[d].update(t, s, pos: s.pos, win: laneZoom * s.pf, count: max(60, Int(w / 5)), grid: false, wide: w, scale: scale, back: back, epoch: epoch)
                }
            } else { waves[d].drop(); overs[d].drop(); lanes[d].drop() }
            jogs[d].update(CGFloat(fmod(s.pos / DeckCore.secPerRev, 1)) * 2 * .pi, px: px)
        }
    }

    private func showList(_ d: Int) -> Bool { browsing[d] || (snaps[d].track == nil && !snaps[d].loading) }

    private func items(_ d: Int) -> [DeckItem] {
        let lib = Library.shared
        let q = search[d].stringValue.trimmingCharacters(in: .whitespaces)
        let otherKey = snaps[1 - d].track?.key ?? ""
        let key = "\(lib.generation)|\(DeckAnalysisCache.shared.version)|\(tabs[d])|\(q)|\(keysOn[d])|\(otherKey)"
        if itemCache[d].key == key { return itemCache[d].items }
        var out: [DeckItem] = []
        for t in lib.audioTracks where (tabs[d] == 1) == (t.duration >= 20 * 60) {
            let name = t.name
            let sub = (t.folder as NSString).lastPathComponent + ", " + t.format
            if !q.isEmpty && name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) == nil
                && sub.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) == nil { continue }
            let e = DeckAnalysisCache.shared.entry(t.path)
            if keysOn[d] && !otherKey.isEmpty && !DeckAnalysis.compatible(e?.key ?? "", otherKey) { continue }
            out.append(DeckItem(path: t.path, title: name, sub: sub, bpm: e?.bpm ?? 0, key: e?.key ?? ""))
        }
        itemCache[d] = (key, out)
        return out
    }
    func controlTextDidChange(_ n: Notification) {
        if let f = n.object as? NSTextField { scroll[f.tag] = 0; rbScrollT[f.tag] = 0 }
        poke()
        tick()
    }

    // MARK: Les pièces de la face : pour chacune, ce qu'elle montre (son dessin ne repart que si ça change) et son dessin

    @discardableResult
    private func zone(_ box: CGRect, gap: TimeInterval = 0, shown: @escaping () -> Bool = { true },
                      _ sign: @escaping (inout Hasher) -> Void, _ paint: @escaping (Pen) -> Void) -> ZoneView {
        let z = ZoneView(box, gap: gap, shown: shown, sign: sign, paint: paint)
        zones.append(z)
        addSubview(z)
        return z
    }
    private func around(_ c: CGPoint, _ r: CGFloat) -> CGRect { CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r) }
    /// Au centième de l'unité affichée : deux valeurs qui se liraient pareil ne redessinent rien.
    private func q(_ v: Double, _ k: Double) -> Int { v.isFinite ? Int((v * k).rounded()) : 0 }

    private func buildZones() {
        for d in 0..<2 { buildLane(d) }
        for d in 0..<2 { buildScreen(d); buildDeck(d) }
        buildMixer()
    }

    private func buildLane(_ d: Int) {
        laneInfo.append(zone(.zero, gap: 0.1, shown: { [unowned self] in band > 0 }, { [unowned self] h in
            let s = snaps[d]
            h.combine(s.track.map { ObjectIdentifier($0) }); h.combine(q(s.bpm * s.pf, 10))
            h.combine(Int(max(0, (s.track?.lengthSec ?? 0) - s.pos))); h.combine(s.playing); h.combine(s.keySemis); h.combine(s.keySync); h.combine(s.master)
        }, { [unowned self] g in paintLaneInfo(g, d) }))
        laneEmpty.append(zone(.zero, shown: { [unowned self] in band > 0 && snaps[d].track == nil }, { [unowned self] h in h.combine(snaps[d].loading) }, { [unowned self] g in
            g.text(snaps[d].loading ? "LOADING..." : "NO TRACK", laneWave(d).minX + 10, lane(d).midY, 12, 700, argb(0xff6d6963), .left, 0.16)
        }))
        addSubview(lanes[d])
    }

    private func buildScreen(_ d: Int) {
        let x0 = X(d, 46) + Pen.width(d == 0 ? "DECK A" : "DECK B", 26, 700, 0.26) + 34
        zone(R(x0 - 2, 105, X(d, 516) - x0, 20), { [unowned self] h in
            let s = snaps[d]
            h.combine(s.rec); h.combine(Int(s.recSec)); h.combine(s.loading); h.combine(s.error); h.combine(s.track != nil)
            h.combine(s.track == nil && showList(d) && !items(d).isEmpty)
        }, { [unowned self] g in paintHeader(g, d, x0) })
        zone(G.screenBox(d), shown: { [unowned self] in showList(d) }, { [unowned self] h in signList(&h, d) }, { [unowned self] g in paintList(g, d) })
        let loaded: () -> Bool = { [unowned self] in !showList(d) && snaps[d].track != nil }
        zone(R(X(d, 24), 132, 532, 72), gap: 0.1, shown: { [unowned self] in !showList(d) }, { [unowned self] h in
            let s = snaps[d]
            h.combine(s.track.map { ObjectIdentifier($0) }); h.combine(s.loading); h.combine(q(s.bpm * s.pf, 100)); h.combine(q(s.pf - 1, 10_000))
            h.combine(Int(max(0, (s.track?.lengthSec ?? 0) - s.pos))); h.combine(s.playing); h.combine(s.keySemis); h.combine(s.keySync)
        }, { [unowned self] g in paintInfo(g, d) })
        addSubview(waves[d])
        addSubview(overs[d])
        zone(R(X(d, 26), 424, 214, 24), shown: loaded, { [unowned self] h in h.combine(Int(max(0, snaps[d].pos) * 10)); h.combine(snaps[d].track.map { ObjectIdentifier($0) }) },
             { [unowned self] g in paintTime(g, d) })
        zone(R(X(d, 240), 422, 316, 27), shown: loaded, { [unowned self] h in
            h.combine(q(zoom[d], 1)); h.combine(gridMode[d]); h.combine(snaps[d].bpm > 0); h.combine(snaps[d].track?.manualGrid)
        }, { [unowned self] g in paintTools(g, d) })
        zone(R(X(d, 24), 364, 532, 58), shown: { [unowned self] in loaded() && gridMode[d] }, { [unowned self] h in
            h.combine(q(snaps[d].bpm, 100)); h.combine(snaps[d].track?.manualGrid)
        }, { [unowned self] g in paintGridKeys(g, d) })
    }

    private func buildDeck(_ d: Int) {
        func pads(_ a: CGRect, _ b: CGRect, _ sign: @escaping (inout Hasher) -> Void, _ paint: @escaping (Pen) -> Void) {
            zone(a.union(b).insetBy(dx: -10, dy: -10), sign, paint)
        }
        pads(G.hotPad(d, 0), G.hotPad(d, 3), { [unowned self] h in
            for v in snaps[d].hot { h.combine(v >= 0 ? Int(v * 10) : -1) }
            h.combine(hotHeld / 4 == d && hotHeld >= 0 ? hotHeld : -1)
        }, { [unowned self] g in
            for i in 0..<4 {
                let r = G.hotPad(d, i), h = snaps[d].hot[i]
                g.pad(r, h >= 0 ? (hotHeld == d * 4 + i ? 1 : 0.82) : 0)
                let col = h >= 0 ? argb(0xff1a0f08) : Col.label
                g.text("\(i + 1)", r.minX + 16, r.minY + 17, 20, 700, col, .center)
                g.text(h >= 0 ? clock(h, tenths: true) : "SET", r.midX + 8, r.maxY - 17, 13, 700, h >= 0 ? col : Col.grey, .center, 0.1)
            }
        })
        pads(G.loopPad(d, 0), G.loopPad(d, 3), { [unowned self] h in h.combine(snaps[d].loopBeats) }, { [unowned self] g in
            for (i, n) in [1, 2, 4, 8].enumerated() { g.pad(G.loopPad(d, i), snaps[d].loopBeats == n ? 1 : 0, "\(n)", 17) }
        })
        pads(G.smplPad(d, 0), G.smplPad(d, 1), { [unowned self] h in h.combine(snaps[d].hasSample); h.combine(snaps[d].samplePlaying) }, { [unowned self] g in
            g.pad(G.smplPad(d, 0), snaps[d].hasSample ? 0.6 : 0, "SMPL", 13)
            g.pad(G.smplPad(d, 1), snaps[d].samplePlaying ? 1 : 0, "PLAY", 13)
        })
        pads(G.recPad(d), G.recPad(d), { [unowned self] h in h.combine(snaps[d].rec ? blink : 0) }, { [unowned self] g in
            g.pad(G.recPad(d), snaps[d].rec ? blink : 0, red: true, "REC", 13, off: argb(0xffff6a50))
        })
        pads(G.bendPad(d, 0), G.bendPad(d, 1), { [unowned self] h in h.combine(snaps[d].bend) }, { [unowned self] g in
            g.pad(G.bendPad(d, 0), snaps[d].bend < 0 ? 1 : 0, "-", 22)
            g.pad(G.bendPad(d, 1), snaps[d].bend > 0 ? 1 : 0, "+", 22)
        })
        pads(G.pitchPad(d, 0), G.pitchPad(d, 1), { [unowned self] h in h.combine(pitchHeld) }, { [unowned self] g in
            g.pad(G.pitchPad(d, 0), pitchHeld == d * 2 ? 1 : 0, "-", 22)
            g.pad(G.pitchPad(d, 1), pitchHeld == d * 2 + 1 ? 1 : 0, "+", 22)
        })
        // SYNC clignote tant que la platine attend le temps du MASTER
        pads(G.syncPad(d, 0), G.syncPad(d, 2), { [unowned self] h in
            let s = snaps[d]
            h.combine(s.sync ? (s.waiting ? blink : 1) : 0); h.combine(s.master); h.combine(s.keySync)
        }, { [unowned self] g in
            let s = snaps[d]
            g.pad(G.syncPad(d, 0), s.sync ? (s.waiting ? blink : 1) : 0, "SYNC", 12)
            g.pad(G.syncPad(d, 1), s.master ? 1 : 0, "MASTER", 12)
            g.pad(G.syncPad(d, 2), s.keySync ? 1 : 0, "KEY SYNC", 11.5)
        })
        zone(around(G.playC(d), G.cueR), { [unowned self] h in h.combine(snaps[d].playing) }, { [unowned self] g in
            let c = G.playC(d)
            g.ledRing(c.x, c.y, G.cueR, Col.orange, snaps[d].playing ? 1 : 0)
        })
        zone(around(G.cueC(d), G.cueR), { [unowned self] h in h.combine(snaps[d].track != nil && !snaps[d].playing ? blink : 0) }, { [unowned self] g in
            let c = G.cueC(d)
            g.ledRing(c.x, c.y, G.cueR, Col.orange, snaps[d].track != nil && !snaps[d].playing ? blink : 0)
        })
        addSubview(jogs[d])
        let j = G.jogC(d)
        zone(around(j, 111), gap: 0.05, { [unowned self] h in
            let s = snaps[d]
            h.combine(jogArc(s)); h.combine(s.sync); h.combine(q(s.bpm * s.pf, 10))
        }, { [unowned self] g in paintJogTop(g, d, j) })
        // le pitch
        let px = G.pitchX(d)
        zone(CGRect(x: px - 92, y: G.pitchTop - 24, width: 134, height: G.pitchBot - G.pitchTop + 48), gap: 0.03, { [unowned self] h in
            h.combine(q(Double(snaps[d].pitch), 2000))
        }, { [unowned self] g in
            let pitch = CGFloat(snaps[d].pitch)
            let py = G.pitchTop + (pitch + 1) / 2 * (G.pitchBot - G.pitchTop)
            g.fillRound(CGRect(x: px - 43, y: (G.pitchTop + G.pitchBot) / 2 - 3.5, width: 8, height: 7), 1, abs(pitch) < 0.004 ? Col.yellow : argb(0xff4a4227))
            g.faderCap(px, py)
            if abs(pitch) > 0.004 {
                g.tab((pitch > 0 ? "+" : "") + String(format: "%.2f", Double(pitch) * DecksEngine.pitchRange * 100) + "%", px - 36, py, 10, 700, Col.orange, .right)
            }
        })
    }
    /// L'avancement autour du vinyle, au demi-pixel.
    private func jogArc(_ s: DeckSnap) -> Int {
        guard let t = s.track, t.lengthSec > 0 else { return 0 }
        return q(max(0, min(1, s.pos / t.lengthSec)), 1400)
    }

    private func buildMixer() {
        zone(G.fxScreen, gap: 0.1, { [unowned self] h in h.combine(mix.fxTime); h.combine(q(shownBpm, 10)) }, { [unowned self] g in paintFxScreen(g) })
        zone(G.timeBtn(0).union(G.timeBtn(5)).insetBy(dx: -10, dy: -10), { [unowned self] h in h.combine(mix.fxTime) }, { [unowned self] g in
            let ti = max(0, min(5, mix.fxTime))
            for i in 0..<6 { g.pad(G.timeBtn(i), i == ti ? 1 : 0) }
        })
        func small(_ c: CGPoint, _ r: CGFloat, _ v: @escaping (MixerParams) -> Float) {
            zone(around(c, r * 1.42 + 2), { [unowned self] h in h.combine(v(mix)) }, { [unowned self] g in g.knobSmall(c.x, c.y, r, CGFloat(v(mix))) })
        }
        for i in 0..<7 { small(G.fxKnobC(i), G.fxR) { $0.fx[i] } }
        zone(around(G.fxToC, 42), { [unowned self] h in h.combine(mix.fxTo) }, { [unowned self] g in g.selector(G.fxToC.x, G.fxToC.y, 30, G.fxToAngle(mix.fxTo)) })
        func big(_ c: CGPoint, _ r: CGFloat, orange: Bool = false, _ v: @escaping (MixerParams) -> Float) {
            zone(around(c, r * 1.42 + 2), { [unowned self] h in h.combine(v(mix)) }, { [unowned self] g in g.knob(c.x, c.y, r, CGFloat(v(mix)), orange: orange) })
        }
        for c in 0..<2 {
            let vals: [(MixerParams) -> Float] = [{ $0.gain[c] }, { $0.hi[c] }, { $0.mid[c] }, { $0.low[c] }, { $0.filter[c] }]
            for r in 0..<5 { big(CGPoint(x: kChX[c], y: G.knobY(r)), G.knobR(r), orange: r == 4, vals[r]) }
            let mx = kChX[c] + 62
            zone(CGRect(x: mx - 12, y: 314, width: 24, height: 336), { [unowned self] h in h.combine(lit(meterLevel[c], 16)) }, { [unowned self] g in
                let n = lit(meterLevel[c], 16)
                for sgm in 0..<16 {
                    let y = (728 - OY) - CGFloat(sgm + 1) * 20.5 + 6
                    g.led(CGRect(x: mx - 6, y: y, width: 12, height: 14), sgm >= 14 ? Col.red : (sgm >= 11 ? Col.orange : argb(0xffe9e2cf)), sgm < n)
                }
            })
            let fx = G.faderX(c)
            zone(CGRect(x: fx - 42, y: G.faderTop - 24, width: 84, height: G.faderBot - G.faderTop + 48), { [unowned self] h in h.combine(mix.fader[c]) },
                 { [unowned self] g in g.faderCap(fx, G.faderBot - CGFloat(mix.fader[c]) * (G.faderBot - G.faderTop)) })
        }
        big(G.masterC, 28) { $0.master }
        for sd in 0..<2 {
            let mx = MX(521) + CGFloat(sd) * 26
            zone(CGRect(x: mx - 12, y: 274, width: 24, height: 212), { [unowned self] h in h.combine(lit(masterLevel[sd], 10)) }, { [unowned self] g in
                let n = lit(masterLevel[sd], 10)
                for i in 0..<10 {
                    let y = (564 - OY) - CGFloat(i + 1) * 20 + 4
                    g.led(CGRect(x: mx - 6.5, y: y, width: 13, height: 14), i >= 9 ? Col.red : (i >= 7 ? Col.orange : argb(0xffe9e2cf)), i < n)
                }
            })
        }
        zone(R(MX(344), 464, 172, 80), { [unowned self] h in
            h.combine(recMixOn ? blink : 0); h.combine(recMixOn ? Int(recMixSec) : -1); h.combine(hasRecording)
        }, { [unowned self] g in
            g.pad(G.recMixPad, recMixOn ? blink : 0, red: true, "REC MIX", 13, off: argb(0xffff6a50))
            let rs = recMixOn ? clock(recMixSec) : (hasRecording ? "SAVED ON DESKTOP" : "DESKTOP · WAV 32-BIT")
            g.text(rs, G.recMixPad.midX, G.recMixPad.maxY + 14, recMixOn ? 15 : 9, 700, recMixOn ? Col.red : Col.grey, .center, 0.12)
        })
        zone(G.looperScreen, { [unowned self] h in
            h.combine(looperState.rawValue); h.combine(mix.looperBars); h.combine(q(looperLength, 10)); h.combine(q(Double(looperProgress), 300))
        }, { [unowned self] g in paintLooperScreen(g) })
        small(G.looperLevelC, 22) { $0.looperLevel }
        zone(G.barsPad(0).union(G.barsPad(3)).insetBy(dx: -10, dy: -10), { [unowned self] h in h.combine(mix.looperBars) }, { [unowned self] g in
            let on = max(0, min(3, mix.looperBars))
            for i in 0..<4 { g.pad(G.barsPad(i), i == on ? 1 : 0, ["1", "2", "4", "8"][i], 16) }
        })
        zone(G.looperPad(0).union(G.looperPad(2)).insetBy(dx: -10, dy: -10), { [unowned self] h in
            h.combine(looperState.rawValue); h.combine(looperState == .armed ? blink : 0)
        }, { [unowned self] g in
            let st = looperState, playingish = st == .playing || st == .overdub
            g.pad(G.looperPad(0), st == .recording || st == .overdub ? 1 : (st == .armed ? blink : 0), red: true, playingish ? "DUB" : "REC", 14, off: argb(0xffff6a50))
            g.pad(G.looperPad(1), playingish ? 1 : 0, playingish ? "STOP" : "PLAY", 14)
            g.pad(G.looperPad(2), 0, "CLEAR", 13)
        })
        small(G.resoC, 22) { $0.filterReso }
        zone(around(G.machinesC, 36), { [unowned self] h in h.combine(snaps[0].playing || snaps[1].playing) }, { [unowned self] g in
            let m = G.machinesC
            g.ledRing(m.x, m.y, 36, argb(0xffd9bd34), snaps[0].playing || snaps[1].playing ? 1 : 0)
            let tri = CGMutablePath()
            tri.move(to: CGPoint(x: m.x - 10, y: m.y - 7.5)); tri.addLine(to: CGPoint(x: m.x - 10, y: m.y + 7.5)); tri.addLine(to: CGPoint(x: m.x + 1, y: m.y))
            tri.closeSubpath()
            g.c.setFillColor(Col.cream); g.c.addPath(tri); g.c.fillPath()
            g.fill(CGRect(x: m.x + 3.5, y: m.y - 7.5, width: 2.6, height: 15), Col.cream)
            g.fill(CGRect(x: m.x + 8, y: m.y - 7.5, width: 2.6, height: 15), Col.cream)
        })
        zone(around(G.syncC, 32), { [unowned self] h in h.combine(snaps[0].sync && snaps[1].sync) }, { [unowned self] g in
            let c = G.syncC, both = snaps[0].sync && snaps[1].sync
            g.ledRing(c.x, c.y, 32, Col.orange, both ? 1 : 0)
            g.text("SYNC", c.x, c.y, 10, 700, both ? Col.orange : Col.cream, .center, 0.12)
        })
    }
    /// Segments allumés d'un vu-mètre.
    private func lit(_ level: Float, _ n: Int) -> Int { (0..<n).reduce(0) { $0 + (level > Float($1) / Float(n) + 0.001 ? 1 : 0) } }

    private func buildDropZones() {
        for k in 0..<3 {
            let r = k == 2 ? R(kMixX, kPanelTop, kMixW, kPanelBottom - kPanelTop) : R(kDeckX[k], kPanelTop, kDeckW, kPanelBottom - kPanelTop)
            zone(r, shown: { [unowned self] in dropHighlight == k }, { h in h.combine(k) }, { g in
                g.fillRound(r, 8, Col.orange.a(0.10))
                g.strokeRound(r.insetBy(dx: 2, dy: 2), 8, Col.orange, 3)
                g.text(k == 2 ? "LOAD A FREE DECK" : (k == 0 ? "LOAD DECK A" : "LOAD DECK B"), r.midX, r.midY, 30, 700, Col.orange, .center, 0.2)
            })
        }
    }

    // MARK: Dessin

    /// Tout ce qui ne bouge pas, une fois par taille de fenêtre.
    private func renderBackground() -> CGImage? {
        Pen.bake(CGSize(width: kFaceW, height: faceH), scale * back) { g in
            g.c.translateBy(x: 0, y: band)
            paintBackground(g)
        }
    }
    private func paintBackground(_ g: Pen) {
        let c = g.c
        g.radial(kFaceW / 2, -band + faceH * 0.4, hypot(kFaceW / 2, faceH * 0.6), [argb(0xff121110), argb(0xff040404)], [0, 1])
        func panel(_ r: CGRect, _ img: String) {
            for i in stride(from: 6, through: 1, by: -1) {
                let k = CGFloat(i)
                g.fillRound(r.offsetBy(dx: 0, dy: 3 + k * 1.6).insetBy(dx: -k * 1.8, dy: -k * 1.8), 8 + k * 1.8, argb(0x18000000))
            }
            c.saveGState()
            c.addPath(CGPath(roundedRect: r, cornerWidth: 7, cornerHeight: 7, transform: nil)); c.clip()
            g.image(img, r)
            c.restoreGState()
            g.strokeRound(r.insetBy(dx: -0.7, dy: -0.7), 7.5, argb(0xff000000), 1.4)
        }
        let labelC = Col.label
        if band > 0 {
            // la bande : une plaque sur toute la largeur (matière à l'échelle, jamais déformée), un écran, deux lignes
            let r = bandPanel
            for i in stride(from: 6, through: 1, by: -1) {
                let k = CGFloat(i)
                g.fillRound(r.offsetBy(dx: 0, dy: 3 + k * 1.6).insetBy(dx: -k * 1.8, dy: -k * 1.8), 8 + k * 1.8, argb(0x18000000))
            }
            c.saveGState()
            c.addPath(CGPath(roundedRect: r, cornerWidth: 7, cornerHeight: 7, transform: nil)); c.clip()
            if let img = Art.img("panel-deck.jpg") {
                let k = r.width / CGFloat(img.width)
                g.image("panel-deck.jpg", CGRect(x: r.minX, y: r.minY, width: r.width, height: CGFloat(img.height) * k))
            }
            c.restoreGState()
            g.strokeRound(r.insetBy(dx: -0.7, dy: -0.7), 7.5, argb(0xff000000), 1.4)
            g.screw(r.minX + 14, r.minY + 14); g.screw(r.maxX - 14, r.minY + 14)
            g.screw(r.minX + 14, r.maxY - 14); g.screw(r.maxX - 14, r.maxY - 14)
            let sb = bandScreen
            g.recess(sb.insetBy(dx: -7, dy: -7), 7)
            g.fillRound(sb.insetBy(dx: -6, dy: -6), 6, argb(0xff0b0b0b))
            g.fillRound(sb, 3, Col.screen)
            g.fill(CGRect(x: sb.minX, y: lane(0).maxY, width: sb.width, height: 1), Col.faint)
            for d in 0..<2 {
                let l = lane(d)
                g.fill(CGRect(x: l.minX + Self.laneInfoW - 8, y: l.minY + 6, width: 1, height: l.height - 12), Col.faint)
            }
        }
        for d in 0..<2 {
            panel(R(kDeckX[d], kPanelTop, kDeckW, kPanelBottom - kPanelTop), "panel-deck.jpg")
            g.screw(X(d, 14), 105 - OY); g.screw(X(d, kDeckW - 14), 105 - OY)
            g.screw(X(d, 14), 1008 - OY); g.screw(X(d, kDeckW - 14), 1008 - OY)
            g.text(d == 0 ? "DECK A" : "DECK B", X(d, 46), 112 - OY, 26, 700, Col.title, .left, 0.26)
            g.logo(X(d, 520), 99 - OY, 26, argb(0xffd6d0c4))
            let sb = G.screenBox(d)
            g.recess(sb.insetBy(dx: -7, dy: -7), 7)
            g.fillRound(sb.insetBy(dx: -6, dy: -6), 6, argb(0xff0b0b0b))
            g.fillRound(sb, 3, Col.screen)
            g.bracket(X(d, 37), X(d, 543), 538 - OY, "HOT CUE   (SHIFT + CLICK : CLEAR)")
            g.bracket(X(d, 37), X(d, 285), 608 - OY, "LOOP")
            g.bracket(X(d, 305), X(d, 453), 608 - OY, "SAMPLER")
            g.bracket(X(d, 473), X(d, 543), 608 - OY, "DECK")
            g.text("BEND", X(d, 93), 686 - OY, 11, 700, labelC, .center, 0.22)
            g.text("PITCH", X(d, 484), 922 - OY, 13, 700, Col.orange, .center, 0.2)
            let px = G.pitchX(d)
            g.slot(px, G.pitchTop - 12, G.pitchBot + 12)
            for i in 0...16 {
                let y = G.pitchTop + (G.pitchBot - G.pitchTop) * CGFloat(i) / 16
                g.fill(CGRect(x: px + 22, y: y, width: i % 4 == 0 ? 30 : 16, height: 1.3), i == 8 ? Col.tickMajor : Col.tickMinor)
            }
            let cu = G.cueC(d), pl = G.playC(d)
            g.roundButton(cu.x, cu.y, G.cueR)
            g.roundButton(pl.x, pl.y, G.cueR)
            g.text("CUE", cu.x, cu.y, 17, 700, Col.orange, .center, 0.12)
            let tri = CGMutablePath()
            tri.move(to: CGPoint(x: pl.x - 13, y: pl.y - 10)); tri.addLine(to: CGPoint(x: pl.x - 13, y: pl.y + 10)); tri.addLine(to: CGPoint(x: pl.x + 1, y: pl.y))
            tri.closeSubpath()
            c.setFillColor(Col.cream); c.addPath(tri); c.fillPath()
            g.fill(CGRect(x: pl.x + 4, y: pl.y - 10, width: 3.2, height: 20), Col.cream)
            g.fill(CGRect(x: pl.x + 10, y: pl.y - 10, width: 3.2, height: 20), Col.cream)
            let j = G.jogC(d)
            g.image("jog.png", CGRect(x: j.x - 132, y: j.y - 132, width: 264, height: 264))
        }
        // la table
        panel(R(kMixX, kPanelTop, kMixW, kPanelBottom - kPanelTop), "panel-mixer.jpg")
        g.screw(kMixX + 14, 105 - OY); g.screw(kMixX + kMixW - 14, 105 - OY)
        g.screw(kMixX + 14, 1008 - OY); g.screw(kMixX + kMixW - 14, 1008 - OY)
        g.text("MIXER", MX(40), 112 - OY, 26, 700, Col.title, .left, 0.26)
        g.text("2 CHANNEL DJ MIXER", MX(172), 114 - OY, 10, 600, Col.grey, .left, 0.22)
        g.logo(MX(556), 98 - OY, 28, argb(0xffd6d0c4))
        g.recess(G.fxScreen.insetBy(dx: -2, dy: -2), 6)
        g.fillRound(G.fxScreen.insetBy(dx: 6, dy: 6), 2, Col.screen)
        g.text("TIME", MX(474), 148 - OY, 11, 700, labelC, .center, 0.22)
        for i in 0..<6 { g.text(DecksEngine.fxTimeNames[i], G.timeBtn(i).midX, 204 - OY, 10.5, 700, labelC, .center, 0.1) }
        let fxn = FxRack.names
        for i in 0..<7 {
            let k = G.fxKnobC(i)
            g.text(fxn[i], k.x, 231 - OY, 9.5, 700, labelC, .center, 0.12)
            g.knobScale(k.x, k.y, G.fxR)
        }
        g.bracket(MX(20), MX(484), 318 - OY, "EFFECTS")
        let ft = G.fxToC
        for (i, (name, deg)) in [("A", -45.0), ("ALL", 0.0), ("B", 45.0)].enumerated() {
            let a = CGFloat(deg) * .pi / 180
            g.text(name, ft.x + 45 * sin(a), ft.y - 45 * cos(a), 12, 700, i == 1 ? Col.orange : labelC, .center, 0.1)
        }
        g.text("FX TO", ft.x, 318 - OY, 11, 700, labelC, .center, 0.2)
        let rowNames = ["GAIN", "HI", "MID", "LOW", "FILTER"]
        for ch in 0..<2 {
            let cx = kChX[ch]
            g.text(ch == 0 ? "A" : "B", cx - 14, 336 - OY, 26, 700, Col.title, .center)
            g.text("DECK", cx + 4, 338 - OY, 12, 700, Col.orange, .left, 0.2)
            for r in 0..<5 {
                g.text(rowNames[r], cx, kRowLabelY[r] - OY, 10, 700, labelC, .center, 0.18)
                g.knobScale(cx, G.knobY(r), G.knobR(r), centre: r >= 1)
            }
            let fx = G.faderX(ch)
            g.slot(fx, G.faderTop - 12, G.faderBot + 12)
            for i in 0...10 {
                let y = G.faderTop + (G.faderBot - G.faderTop) * CGFloat(i) / 10
                g.fill(CGRect(x: fx - 52, y: y, width: i % 5 == 0 ? 26 : 15, height: 1.3), i % 5 == 0 ? Col.tickMajor : Col.tickMinor)
            }
            g.recess(CGRect(x: cx + 62 - 9, y: (728 - OY) - 16 * 20.5 + 3, width: 18, height: 16 * 20.5 + 3), 3)
        }
        g.text("MASTER", G.masterC.x, 354 - OY, 11, 700, labelC, .center, 0.2)
        g.knobScale(G.masterC.x, G.masterC.y, 28)
        g.recess(CGRect(x: MX(511), y: 362 - OY, width: 46, height: 10 * 20 + 2), 3)
        g.text("L", MX(521), 576 - OY, 10, 700, Col.grey, .center)
        g.text("R", MX(547), 576 - OY, 10, 700, Col.grey, .center)
        g.text("LOOPER", MX(380), 580 - OY, 16, 700, Col.orange, .left, 0.24)
        g.recess(G.looperScreen.insetBy(dx: -2, dy: -2), 5)
        g.fillRound(G.looperScreen.insetBy(dx: 4, dy: 4), 2, Col.screen)
        g.knobScale(G.looperLevelC.x, G.looperLevelC.y, 22)
        g.text("LEVEL", G.looperLevelC.x, 664 - OY, 10, 700, labelC, .center, 0.18)
        g.bracket(MX(380), MX(596), 722 - OY, "BARS")
        g.knobScale(G.resoC.x, G.resoC.y, 22, centre: true)
        g.text("FILTER RESO", G.resoC.x, 850 - OY, 10, 700, labelC, .center, 0.18)
        g.roundButton(G.machinesC.x, G.machinesC.y, 36)
        g.roundButton(G.syncC.x, G.syncC.y, 32)
        g.text("BOTH DECKS", G.machinesC.x, 878 - OY, 11, 700, Col.orange, .center, 0.2)
        g.text("SYNC", G.syncC.x, 878 - OY, 11, 700, Col.orange, .center, 0.2)
        g.text("BOTH DECKS", G.syncC.x, 892 - OY, 8.5, 700, Col.grey, .center, 0.2)
    }

    private func paintHeader(_ g: Pen, _ d: Int, _ x: CGFloat) {
        let s = snaps[d]
        var txt = "DIGITAL DECK", col = Col.grey
        if s.rec { txt = "REC  " + clock(s.recSec); col = Col.red }
        else if s.loading { txt = "LOADING..."; col = Col.orange }
        else if !s.error.isEmpty { txt = s.error; col = Col.orange }
        else if s.track != nil { txt = "MAUDITE MACHINE DECK" }
        else if showList(d) && !items(d).isEmpty { txt = "CLICK A TRACK TO LOAD IT"; col = Col.orange }
        g.text(txt, x, 115 - OY, 10, 600, col, .left, 0.22)
    }

    /// Le haut de l'écran : < TRACKS, l'artiste et le titre, BPM, temps restant, pitch et clé.
    private func paintInfo(_ g: Pen, _ d: Int) {
        let s = snaps[d]
        // < TRACKS
        let b = G.backBtn(d)
        g.fillRound(b, 8, argb(0x12f6f1e7))
        g.strokeRound(b.insetBy(dx: 0.6, dy: 0.6), 8, argb(0x4df6f1e7), 1.2)
        let cx = b.midX, cy = b.minY + b.height * 0.36, k: CGFloat = 7.5
        g.c.setStrokeColor(Col.orange); g.c.setLineWidth(3.2); g.c.setLineCap(.round); g.c.setLineJoin(.round)
        g.c.move(to: CGPoint(x: cx + k * 0.6, y: cy - k)); g.c.addLine(to: CGPoint(x: cx - k * 0.6, y: cy)); g.c.addLine(to: CGPoint(x: cx + k * 0.6, y: cy + k))
        g.c.strokePath()
        g.text("TRACKS", cx, b.minY + b.height * 0.78, 11, 700, Col.bone, .center, 0.08)
        let tx = X(d, 122), x1 = X(d, 546), l1 = 158 - OY, l2 = 184 - OY
        guard let t = s.track else {
            g.text(s.loading ? "LOADING..." : "NO TRACK", tx, l1, 26, 700, Col.bone)
            g.text("CLICK < TRACKS TO BROWSE", tx, l2, 13, 600, Col.orange, .left, 0.1)
            return
        }
        let pf = s.pf
        let bpm = t.bpm > 0 ? String(format: "%.2f", t.bpm * pf) : "--.--"
        // à droite, une colonne de largeur fixe : BPM, temps restant, pitch et clé (le nom ne bouge donc jamais)
        g.tab(bpm, x1, 151 - OY, 28, 600, Col.bone, .right)
        g.tab("-" + clock(t.lengthSec - s.pos), x1, 173 - OY, 18, 600, s.playing ? Col.yellow : Col.bone, .right)
        let pct = (pf - 1) * 100
        let pitch = abs(pct) < 0.005 ? "0.00%" : (pct > 0 ? "+" : "-") + String(format: "%.2f", abs(pct)) + "%"
        let shown = DecksEngine.shiftedKey(t.key, s.keySemis)
        let keyTxt = t.key.isEmpty ? "--" : (s.keySemis != 0 ? shown + " (" + (s.keySemis > 0 ? "+" : "") + "\(s.keySemis))" : shown)
        let kw = g.tab(keyTxt, x1, 191 - OY, 13, 500, s.keySync ? Col.orange : Col.dim, .right)
        g.tab(pitch + "   ", x1 - kw, 191 - OY, 13, 500, Col.dim, .right)
        // à gauche, l'artiste en gros puis le titre (Mika, 22 déc.), en entier ; sans artiste : le nom, puis le dossier et le format
        var name = t.title, under = ""
        if let cut = t.title.range(of: " - ") {
            name = String(t.title[..<cut.lowerBound])
            under = String(t.title[cut.upperBound...])
        } else {
            under = ((t.path as NSString).deletingLastPathComponent as NSString).lastPathComponent + ", " + (t.path as NSString).pathExtension.uppercased()
        }
        g.block(Pen.block(name, under, x1 - 132 - tx, 62, Pen.deckSteps), tx, b.midY, Col.bone, Col.label)
    }

    /// Les touches du réglage du grid : décaler (ms), poser le temps 1 sous la tête de lecture, tempo, retour à l'origine.
    private func paintGridKeys(_ g: Pen, _ d: Int) {
        guard let t = snaps[d].track else { return }
        let y = G.overBox(d).minY + 7
        g.text("DRAG THE WAVE TO MOVE THE GRID (MS)", X(d, 28), y, 10, 700, Col.dim, .left, 0.1)
        g.tab(String(format: "%.2f BPM", t.bpm), X(d, 552), y, 11, 700, Col.bone, .right)
        for (i, k) in DecksFaceView.gridKeys.enumerated() {
            let r = G.gridKey(d, i)
            g.fillRound(r, 7, argb(0x16f6f1e7))
            g.strokeRound(r.insetBy(dx: 0.6, dy: 0.6), 7, argb(0x4df6f1e7), 1.2)
            g.text(k.0, r.midX, r.midY, 13, 700, i == 7 && !t.manualGrid ? Col.dim : Col.bone, .center, 0.04)
        }
    }

    private func paintTime(_ g: Pen, _ d: Int) {
        guard let t = snaps[d].track else { return }
        let we = g.tab(clock(snaps[d].pos, tenths: true), X(d, 30), 437 - OY, 12, 600, Col.dim)
        g.tab("/ " + clock(t.lengthSec), X(d, 30) + we + 6, 437 - OY, 12, 600, Col.dim)
    }

    /// GRID et le zoom de l'onde.
    private func paintTools(_ g: Pen, _ d: Int) {
        if snaps[d].bpm > 0 {
            g.pill(G.gridBtn(d), gridMode[d] ? "GRID : DONE" : (snaps[d].track?.manualGrid == true ? "GRID *" : "GRID"), gridMode[d], Col.orange, 11)
        }
        for i in 0..<2 {
            let zb = G.zoomBtn(d, i)
            g.strokeRound(zb.insetBy(dx: 0.5, dy: 0.5), 4, Col.faint, 1)
            g.fill(CGRect(x: zb.midX - 5, y: zb.midY - 0.8, width: 10, height: 1.6), Col.bone)
            if i == 1 { g.fill(CGRect(x: zb.midX - 0.8, y: zb.midY - 5, width: 1.6, height: 10), Col.bone) }
        }
        g.tab("\(Int(zoom[d].rounded()))s", X(d, 498), 437 - OY, 12, 600, Col.dim, .center)
    }

    /// Une ligne de la bande d'ondes parallèles (même échelle de temps réel pour A et B, le pitch compte, pour caler les
    /// temps à l'œil) : la platine, son BPM, le temps restant, la clé et MASTER ; l'onde est dans `lanes`.
    private func paintLaneInfo(_ g: Pen, _ d: Int) {
        let s = snaps[d], l = lane(d)
        let cy = l.midY, x0 = l.minX + 16, big = l.height >= 46
        g.text(d == 0 ? "A" : "B", x0, big ? cy - 9 : cy, 21, 800, Col.orange)
        guard let t = s.track else { return }
        let bpm = t.bpm > 0 ? String(format: "%.1f", t.bpm * s.pf) : "--.-"
        g.tab(bpm, x0 + 28, big ? cy - 9 : cy, 17, 700, Col.bone)
        if big {
            g.tab("-" + clock(t.lengthSec - s.pos), x0, cy + 13, 12, 600, s.playing ? Col.yellow : Col.dim)
            if !t.key.isEmpty { g.tab(DecksEngine.shiftedKey(t.key, s.keySemis), x0 + 92, cy + 13, 12, 500, s.keySync ? Col.orange : Col.dim) }
            // au-dessus de la clé : à sa droite, l'onde le coupait
            if s.master { g.text("MASTER", x0 + 92, cy - 9, 10, 800, Col.orange, .left, 0.12) }
        }
    }

    /// Un morceau attend son deuxième clic (la platine joue).
    private func asking(_ d: Int) -> Bool { !sure[d].isEmpty && Date().timeIntervalSince1970 - sureAt[d] < 2.5 }

    /// Ce que la liste de l'écran montre ; le défilement est ramené dans la liste au passage.
    private func signList(_ h: inout Hasher, _ d: Int) {
        let lb = G.listBox(d)
        h.combine(tabs[d]); h.combine(keysOn[d]); h.combine(snaps[d].track?.path); h.combine(selected[d]); h.combine(asking(d) ? sure[d] : "")
        if tabs[d] == 2 {
            let lines = refreshRB(d), pv = Int((lb.height - 8) / RBG.pRowH), tv = Int(lb.height / RBG.tRowH) + 1
            rbScrollP[d] = max(0, min(max(0, rbNames.count - pv), rbScrollP[d]))
            rbScrollT[d] = max(0, min(max(0, lines.count - (tv - 1)), rbScrollT[d]))
            h.combine(rbSel[d]); h.combine(rbScrollP[d]); h.combine(rbScrollT[d]); h.combine(rbCacheID[d]); h.combine(rbNames.count)
        } else {
            let n = items(d).count
            scroll[d] = max(0, min(max(0, n - Int(lb.height / G.rowH)), scroll[d]))
            h.combine(scroll[d]); h.combine(itemCache[d].key); h.combine(n)
        }
    }

    private func paintList(_ g: Pen, _ d: Int) {
        let s = snaps[d]
        g.text(d == 0 ? "A" : "B", X(d, 40), 156 - OY, 21, 800, Col.orange)
        let names: [Int: String] = [0: "TRACKS", 1: "MIXTAPES", 2: "REKORDBOX", 4: "KEYS", 5: "DONE", 6: "+  ADD TRACKS"]
        for i in [0, 1, 2, 4, 5, 6] {
            if i == 5 && s.track == nil { continue }
            if i == 4 && tabs[d] == 2 { continue }
            let on = (i < 3 && tabs[d] == i) || (i == 4 && keysOn[d])
            g.pill(G.tabPill(d, i), names[i]!, on, i == 2 ? AccentTone.cg(0.6) : (i >= 5 ? Col.orange : Col.bone))
        }
        let se = G.searchBox(d)
        g.fillRound(se, 7, argb(0x0ff6f1e7))
        g.strokeRound(se.insetBy(dx: 0.6, dy: 0.6), 7, Col.faint, 1)
        if tabs[d] == 2 { paintRekordbox(g, d); return }
        let lb = G.listBox(d)
        let list = items(d)
        let visible = Int(lb.height / G.rowH) + 1
        let maxScroll = max(0, list.count - (visible - 1))
        g.c.saveGState(); g.c.clip(to: lb)
        if list.isEmpty {
            let msg = !search[d].stringValue.isEmpty || keysOn[d] ? "NOTHING MATCHES" : "CLICK HERE OR DROP FILES TO ADD TRACKS OR FOLDERS"
            g.text(msg, lb.midX, lb.midY, 12, 700, argb(0xff6d6963), .center, 0.16)
        }
        let asked = asking(d) ? sure[d] : ""
        for i in 0..<visible {
            let idx = scroll[d] + i
            if idx >= list.count { break }
            let it = list[idx]
            let y = lb.minY + CGFloat(i) * G.rowH
            let row = CGRect(x: lb.minX, y: y, width: lb.width, height: G.rowH)
            let loaded = s.track?.path == it.path
            if loaded { g.fill(row, Col.orange.a(0.16)) }   // fond teinté seul (jamais de barre sur le bord)
            else if selected[d] == it.path { g.fill(row, argb(0x10f6f1e7)) }
            g.fill(CGRect(x: row.minX, y: row.minY, width: row.width, height: 1), Col.faint)
            let ask = asked == it.path
            let under = ask ? "DECK \(d == 0 ? "A" : "B") IS PLAYING: CLICK AGAIN TO LOAD" : it.sub
            g.block(Pen.block(it.title, under, 340, 43, Pen.listSteps), row.minX + 14, row.midY + 0.5, Col.bone, ask ? Col.orange : Col.dim)
            if it.bpm > 0 { g.tab("\(Int(it.bpm.rounded()))", row.minX + 412, y + 22, 17, 700, Col.bone, .right) }
            if !it.key.isEmpty { g.tab(it.key, row.minX + 422, y + 23, 13, 500, Col.dim) }
            let px = row.minX + 474, py = y + 22
            g.fill(CGRect(x: px - 7.5, y: py - 0.8, width: 15, height: 1.6), Col.bone)
            g.fill(CGRect(x: px - 0.8, y: py - 7.5, width: 1.6, height: 15), Col.bone)
            g.glyph(FAI.open, row.minX + 506, py, 14, Col.dim)
        }
        if list.count > visible - 1 && !list.isEmpty {
            let frac = CGFloat(visible - 1) / CGFloat(list.count)
            let h = max(20, lb.height * frac)
            let y = lb.minY + (lb.height - h) * (maxScroll > 0 ? CGFloat(scroll[d]) / CGFloat(maxScroll) : 0)
            g.fillRound(CGRect(x: lb.maxX - 4, y: y, width: 3, height: h), 1.5, argb(0x55ffffff))
        }
        g.c.restoreGState()
    }

    /// Par-dessus le vinyle : l'avancement, le verre du centre, SYNC et le BPM.
    private func paintJogTop(_ g: Pen, _ d: Int, _ j: CGPoint) {
        let s = snaps[d]
        let frac = CGFloat(jogArc(s)) / 1400
        if frac > 0 {
            let arc = CGMutablePath()
            arc.addArc(center: j, radius: 107.6, startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi * frac, clockwise: false)
            g.c.addPath(arc); g.c.setStrokeColor(Col.orange.a(0.3)); g.c.setLineWidth(3.4); g.c.strokePath()
            g.c.addPath(arc); g.c.setStrokeColor(Col.orange); g.c.setLineWidth(1.4); g.c.strokePath()
        }
        g.image("jog-center.png", CGRect(x: j.x - 31, y: j.y - 31, width: 62, height: 62))
        if s.sync { g.radial(j.x, j.y, 22, [Col.orange.a(0.35), Col.orange.a(0)], [0, 1]) }
        g.text("SYNC", j.x, j.y - 4, 10, 700, s.sync ? Col.orange : argb(0xff8c8882), .center, 0.06)
        if s.bpm > 0 { g.tab(String(format: "%.1f", s.bpm * s.pf), j.x, j.y + 8, 7.5, 700, Col.grey, .center) }
    }

    private func paintFxScreen(_ g: Pen) {
        let ti = max(0, min(5, mix.fxTime))
        let eb = G.fxScreen
        g.text("EFFECTS", eb.minX + 18, eb.midY, 19, 700, Col.bone)
        let bx = eb.maxX - 16
        let wb = Pen.width("BPM", 10, 700, 0.05)
        g.text("BPM", bx, eb.midY + 1, 10, 700, Col.dim, .right, 0.05)
        let wv = g.tab(String(format: "%.1f", shownBpm), bx - wb - 6, eb.midY, 19, 700, Col.bone, .right)
        let xt = bx - wb - 6 - wv - 16
        let wt = g.text(DecksEngine.fxTimeNames[ti], xt, eb.midY, 19, 700, Col.orange, .right)
        g.text("TIME", xt - wt - 6, eb.midY + 1, 10, 700, Col.dim, .right, 0.05)
    }

    private func paintLooperScreen(_ g: Pen) {
        let st = looperState
        let barsIdx = max(0, min(3, mix.looperBars))
        let sc = G.looperScreen.insetBy(dx: 10, dy: 8)
        let names = ["EMPTY", "WAITING BEAT", "RECORDING", "PLAYING", "STOPPED", "OVERDUB"]
        let cs = [Col.dim, Col.yellow, Col.red, Col.orange, Col.bone, Col.red]
        g.text(names[st.rawValue], sc.minX, sc.minY + 8, 13, 700, cs[st.rawValue], .left, 0.12)
        let barsN = DecksEngine.looperBarsValues[barsIdx]
        let len = looperLength > 0 && st != .armed && st != .recording ? String(format: "%.1fs", looperLength) : "\(barsN)" + (barsIdx == 0 ? " BAR" : " BARS")
        g.tab(len, sc.maxX, sc.minY + 8, 12, 600, Col.dim, .right)
        let bar = CGRect(x: sc.minX, y: sc.maxY - 9, width: sc.width, height: 6)
        g.fillRound(bar, 3, Col.faint)
        if st == .recording || st == .playing || st == .overdub {
            g.fillRound(CGRect(x: bar.minX, y: bar.minY, width: max(6, bar.width * CGFloat(max(0, min(1, looperProgress)))), height: bar.height), 3, cs[st.rawValue])
        }
    }

    // MARK: Souris

    private func inCircle(_ p: CGPoint, _ c: CGPoint, _ r: CGFloat) -> Bool { hypot(p.x - c.x, p.y - c.y) <= r }

    private func findTarget(_ p: CGPoint) -> Target {
        var t = Target()
        if p.y < 0 {
            if band > 0 { for d in 0..<2 where laneWave(d).contains(p) && snaps[d].track != nil { t.deck = d; t.type = .lane; return t } }
            return t
        }
        for d in 0..<2 {
            t.deck = d
            if G.screenBox(d).contains(p) {
                if showList(d) {
                    for i in [0, 1, 2, 4, 5, 6] where G.tabPill(d, i).contains(p) && !(i == 5 && snaps[d].track == nil) && !(i == 4 && tabs[d] == 2) { t.type = .tab; t.index = i; return t }
                    if G.listBox(d).contains(p) { t.type = .list; return t }
                } else {
                    if G.backBtn(d).contains(p) { t.type = .back; return t }
                    if (snaps[d].track?.bpm ?? 0) > 0 && G.gridBtn(d).insetBy(dx: -4, dy: -3).contains(p) { t.type = .gridToggle; return t }
                    if gridMode[d] {
                        for i in 0..<8 where G.gridKey(d, i).insetBy(dx: -2, dy: -2).contains(p) { t.type = .gridKey; t.index = i; return t }
                        if G.waveBox(d).contains(p) { t.type = .gridDrag; return t }
                    } else if G.overBox(d).contains(p) { t.type = .overview; return t }
                    for i in 0..<2 where G.zoomBtn(d, i).insetBy(dx: -4, dy: -4).contains(p) { t.type = .zoom; t.index = i; return t }
                    if G.waveBox(d).contains(p) { t.type = .wave; return t }
                }
                t.type = .none
                return t
            }
            for i in 0..<4 where G.hotPad(d, i).insetBy(dx: -3, dy: -3).contains(p) { t.type = .hotCue; t.index = i; return t }
            for i in 0..<4 where G.loopPad(d, i).insetBy(dx: -3, dy: -3).contains(p) { t.type = .loop; t.index = i; return t }
            for i in 0..<2 where G.smplPad(d, i).insetBy(dx: -3, dy: -3).contains(p) { t.type = .sampler; t.index = i; return t }
            if G.recPad(d).insetBy(dx: -3, dy: -3).contains(p) { t.type = .recDeck; return t }
            for i in 0..<2 where G.bendPad(d, i).insetBy(dx: -3, dy: -3).contains(p) { t.type = .bend; t.index = i; return t }
            for i in 0..<2 where G.pitchPad(d, i).insetBy(dx: -3, dy: -3).contains(p) { t.type = .pitchPad; t.index = i; return t }
            let st: [Hit] = [.deckSync, .master, .keySync]
            for i in 0..<3 where G.syncPad(d, i).insetBy(dx: -3, dy: -3).contains(p) { t.type = st[i]; t.index = i; return t }
            if inCircle(p, G.cueC(d), G.cueR) { t.type = .cue; return t }
            if inCircle(p, G.playC(d), G.cueR) { t.type = .play; return t }
            if inCircle(p, G.jogC(d), 46) { t.type = .jogCentre; return t }
            if inCircle(p, G.jogC(d), 112) { t.type = .jog; return t }
            if CGRect(x: G.pitchX(d) - 32, y: G.pitchTop - 16, width: 64, height: G.pitchBot - G.pitchTop + 32).contains(p) {
                t.type = .pitch; t.param = .pitch(d); return t
            }
        }
        t.deck = -1
        for i in 0..<6 where G.timeBtn(i).insetBy(dx: -3, dy: -3).contains(p) { t.type = .time; t.index = i; return t }
        for i in 0..<7 where inCircle(p, G.fxKnobC(i), G.fxR + 4) { t.type = .knob; t.param = .fx(i); return t }
        if inCircle(p, G.fxToC, 36) { t.type = .fxTo; t.param = .fxTo; return t }
        if inCircle(p, G.masterC, 33) { t.type = .knob; t.param = .master; return t }
        if inCircle(p, G.resoC, 27) { t.type = .knob; t.param = .reso; return t }
        if inCircle(p, G.looperLevelC, 27) { t.type = .knob; t.param = .looperLevel; return t }
        if G.recMixPad.insetBy(dx: -3, dy: -3).contains(p) { t.type = .recMix; return t }
        for i in 0..<4 where G.barsPad(i).insetBy(dx: -3, dy: -3).contains(p) { t.type = .looperBars; t.index = i; return t }
        for i in 0..<3 where G.looperPad(i).insetBy(dx: -3, dy: -3).contains(p) { t.type = .looperPad; t.index = i; return t }
        if inCircle(p, G.machinesC, 36) { t.type = .machines; return t }
        if inCircle(p, G.syncC, 32) { t.type = .sync; return t }
        for c in 0..<2 {
            let ps: [Param] = [.gain(c), .hi(c), .mid(c), .low(c), .filter(c)]
            for r in 0..<5 where inCircle(p, CGPoint(x: kChX[c], y: G.knobY(r)), G.knobR(r) + 5) { t.type = .knob; t.param = ps[r]; return t }
            if CGRect(x: G.faderX(c) - 32, y: G.faderTop - 16, width: 64, height: G.faderBot - G.faderTop + 32).contains(p) {
                t.type = .fader; t.param = .fader(c); t.index = c; return t
            }
        }
        return t
    }

    // les réglages : 0...1 (le pitch aussi, 0.5 = 0 %)
    private func value(_ p: Param) -> CGFloat {
        let m = eng.locked { eng.params }
        switch p {
        case .gain(let c): return CGFloat(m.gain[c])
        case .hi(let c): return CGFloat(m.hi[c])
        case .mid(let c): return CGFloat(m.mid[c])
        case .low(let c): return CGFloat(m.low[c])
        case .filter(let c): return CGFloat(m.filter[c])
        case .fader(let c): return CGFloat(m.fader[c])
        case .reso: return CGFloat(m.filterReso)
        case .master: return CGFloat(m.master)
        case .fx(let i): return CGFloat(m.fx[i])
        case .looperLevel: return CGFloat(m.looperLevel)
        case .pitch(let d): return CGFloat(m.pitch[d] + 1) / 2
        case .fxTo: return CGFloat(m.fxTo) / 4
        }
    }
    private func set(_ p: Param, _ v0: CGFloat) {
        let v = Float(max(0, min(1, v0)))
        eng.locked {
            switch p {
            case .gain(let c): eng.params.gain[c] = v
            case .hi(let c): eng.params.hi[c] = v
            case .mid(let c): eng.params.mid[c] = v
            case .low(let c): eng.params.low[c] = v
            case .filter(let c): eng.params.filter[c] = v
            case .fader(let c): eng.params.fader[c] = v
            case .reso: eng.params.filterReso = v
            case .master: eng.params.master = v
            case .fx(let i): eng.params.fx[i] = v
            case .looperLevel: eng.params.looperLevel = v
            case .pitch(let d): eng.params.pitch[d] = v * 2 - 1
            case .fxTo: eng.params.fxTo = Int((v * 4).rounded())
            }
        }
    }
    private func defaultValue(_ p: Param) -> CGFloat {
        switch p {
        case .gain: return CGFloat(MixerParams.gainStart)
        case .fader: return CGFloat(MixerParams.faderStart)
        case .master, .looperLevel: return 0.8
        case .fx: return 0
        case .fxTo: return 1
        default: return 0.5
        }
    }

    private func angleOf(_ p: CGPoint, _ c: CGPoint) -> CGFloat { atan2(p.x - c.x, -(p.y - c.y)) }

    private func seekOverview(_ d: Int, _ p: CGPoint) {
        guard let t = snaps[d].track else { return }
        let ob = G.overBox(d)
        let f = max(0, min(1, (p.x - ob.minX) / ob.width))
        eng.locked { eng.decks[d].seekSeconds(Double(f) * t.lengthSec) }
    }

    private func selectFxTo(_ p: CGPoint) {
        let a = angleOf(p, G.fxToC)
        var best = 4, bd: CGFloat = 99
        for i in [2, 4, 3] {
            let dd = abs(a - G.fxToAngle(i))
            if dd < bd { bd = dd; best = i }
        }
        eng.locked { eng.params.fxTo = best }
    }

    override func mouseDown(with e: NSEvent) {
        poke()
        window?.makeFirstResponder(self)
        press(face(convert(e.locationInWindow, from: nil)), e, right: false)
    }
    override func rightMouseDown(with e: NSEvent) { poke(); press(face(convert(e.locationInWindow, from: nil)), e, right: true) }
    override func rightMouseUp(with e: NSEvent) { mouseUp(with: e) }

    private func press(_ p: CGPoint, _ e: NSEvent, right: Bool) {
        drag = findTarget(p)
        var t = drag
        if let prm = t.param, [.knob, .fader, .pitch, .fxTo].contains(t.type) {
            if right || e.clickCount > 1 {
                if case .pitch(let d) = prm { eng.locked { if eng.isFollower(d) { eng.decks[d].syncOn = false } } }
                set(prm, defaultValue(prm)); drag = Target(); return
            }
            t.startValue = value(prm); t.startY = p.y
            if t.type == .fader { t.grab = p.y - (G.faderBot - t.startValue * (G.faderBot - G.faderTop)) }
            if t.type == .pitch {
                let d = t.deck
                if snaps[d].sync && !snaps[d].master {
                    // toucher le pitch d'une platine qui suit sort du SYNC (comme une CDJ) ; celui du MASTER règle le tempo de tous
                    eng.locked { eng.params.pitch[d] = Float(max(-1, min(1, eng.syncPitch[d]))); eng.decks[d].syncOn = false }
                    t.startValue = value(prm)
                }
                t.grab = p.y - (G.pitchTop + t.startValue * (G.pitchBot - G.pitchTop))
            }
            drag = t
            if t.type == .fxTo { selectFxTo(p) }
            return
        }
        if t.deck >= 0 { DecksUI.lastDeck = t.deck }
        let d = max(0, t.deck)
        let deck = eng.decks[d]
        switch t.type {
        case .play: eng.locked { deck.togglePlay() }
        case .cue: eng.locked { deck.cueDown() }
        case .bend: eng.locked { deck.bend = t.index == 0 ? -1 : 1 }
        case .pitchPad:
            pitchHeld = d * 2 + t.index
            if snaps[d].sync && !snaps[d].master {
                // en SYNC, - / + poussent la platine (comme le BEND) : le calage choisi à l'oreille est gardé
                eng.locked { deck.bend = t.index == 0 ? -1 : 1 }
            } else {
                let step: Float = (t.index == 0 ? -1 : 1) * 0.0005 / Float(DecksEngine.pitchRange)
                eng.locked { eng.params.pitch[d] = max(-1, min(1, eng.params.pitch[d] + step)) }
            }
        case .jog:
            eng.locked { deck.jogHeld = true }
            drag.startAngle = angleOf(p, G.jogC(d))
        case .hotCue:
            if e.modifierFlags.contains(.shift) || right { eng.locked { deck.hot[t.index] = -1 } }
            else { eng.locked { deck.hotCuePress(t.index) }; hotHeld = d * 4 + t.index }
            eng.rememberCues(d)
        case .loop: eng.locked { deck.loopBeats([1, 2, 4, 8][t.index]) }
        case .sampler: eng.locked { if t.index == 0 { deck.captureSample() } else { deck.playSample() } }
        case .recDeck: eng.toggleRec(eng.recDeck[d], name: d == 0 ? "DECK A" : "DECK B")
        case .recMix: eng.toggleRec(eng.recMix, name: "MIX")
        case .time: eng.locked { eng.params.fxTime = t.index }
        case .looperBars: eng.locked { eng.params.looperBars = t.index }
        case .looperPad: eng.locked { eng.looper.cmd = t.index == 0 ? .rec : t.index == 1 ? .playStop : .clear }
        case .machines:
            eng.locked {
                let any = eng.decks.contains { $0.playing }
                // départ des deux : celle en SYNC se cale sur le grid du MASTER (fait par le moteur)
                for k in eng.decks { k.setPlaying(!any) }
            }
        case .sync:
            eng.locked {
                let both = eng.decks[0].syncOn && eng.decks[1].syncOn
                for k in eng.decks { k.syncOn = !both; if !both { k.alignRequest = true } }
            }
        case .deckSync: eng.locked { deck.syncOn.toggle(); if deck.syncOn { deck.alignRequest = true } }
        case .master: eng.locked { eng.setMaster(d) }
        case .keySync: eng.locked { deck.keySync.toggle() }
        case .tab: clickTab(d, t.index)
        case .list: clickList(d, p, e.clickCount)
        case .back: browsing[d] = true; scroll[d] = 0
        case .overview: seekOverview(d, p)
        case .gridToggle:
            gridMode[d].toggle()
            zoom[d] = gridMode[d] ? 2 : 8
        case .gridKey: eng.locked { eng.editGrid(d, DecksFaceView.gridKeys[t.index].1) }; eng.rememberGrid(d)
        case .zoom: zoom[d] = max(gridMode[d] ? 1 : 2, min(32, zoom[d] * (t.index == 0 ? 2 : 0.5)))
        case .wave, .lane, .gridDrag: drag.startValue = p.x
        default: break
        }
        tick()
    }

    override func mouseDragged(with e: NSEvent) {
        poke()
        let p = face(convert(e.locationInWindow, from: nil))
        let fine = e.modifierFlags.contains(.shift)
        drag.moved = true
        let t = drag
        switch t.type {
        case .knob: if let prm = t.param { set(prm, t.startValue + (t.startY - p.y) / (fine ? 800 : 180)) }
        case .fxTo: selectFxTo(p)
        case .fader: if let prm = t.param { set(prm, (G.faderBot - (p.y - t.grab)) / (G.faderBot - G.faderTop)) }
        case .pitch:
            if let prm = t.param {
                if fine { set(prm, t.startValue + (p.y - t.startY) / 4000) }
                else { set(prm, (p.y - t.grab - G.pitchTop) / (G.pitchBot - G.pitchTop)) }
            }
        case .jog:
            let a = angleOf(p, G.jogC(t.deck))
            var da = a - t.startAngle
            if da > .pi { da -= 2 * .pi }
            if da < -.pi { da += 2 * .pi }
            drag.startAngle = a
            eng.locked { eng.decks[t.deck].jogPending += Double(da / (2 * .pi)) }
        case .overview: seekOverview(t.deck, p)
        case .gridDrag:
            let dt = Double(p.x - t.startValue) * zoom[t.deck] / Double(G.waveBox(t.deck).width) * (fine ? 0.2 : 1)
            drag.startValue = p.x
            eng.locked { eng.editGrid(t.deck, .shift(dt)) }
        case .wave:
            let secPerPx = zoom[t.deck] / Double(G.waveBox(t.deck).width)
            let dt = -Double(p.x - t.startValue) * secPerPx
            drag.startValue = p.x
            eng.locked { eng.decks[t.deck].jogPending += dt / DeckCore.secPerRev }
        case .lane:
            let secPerPx = laneZoom * snaps[t.deck].pf / Double(laneWave(t.deck).width)
            let dt = -Double(p.x - t.startValue) * secPerPx
            drag.startValue = p.x
            eng.locked { eng.decks[t.deck].jogPending += dt / DeckCore.secPerRev }
        default: break
        }
    }

    override func mouseUp(with e: NSEvent) {
        poke()
        let t = drag
        if t.deck >= 0 {
            let deck = eng.decks[t.deck]
            eng.locked {
                if t.type == .cue { deck.cueUp() }
                if t.type == .bend || t.type == .pitchPad { deck.bend = 0 }
                if t.type == .jog { deck.jogHeld = false }
                if t.type == .jogCentre && !t.moved { deck.syncOn.toggle(); if deck.syncOn { deck.alignRequest = true } }
            }
        }
        if t.type == .gridDrag && t.moved { eng.rememberGrid(t.deck) }
        pitchHeld = -1; hotHeld = -1
        drag = Target()
        tick()
    }

    override func scrollWheel(with e: NSEvent) {
        poke()
        let p = face(convert(e.locationInWindow, from: nil))
        let t = findTarget(p)
        let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 10 : e.scrollingDeltaY
        if t.type == .list {
            wheelAcc[t.deck] -= dy
            let steps = Int(wheelAcc[t.deck])
            wheelAcc[t.deck] -= CGFloat(steps)
            if tabs[t.deck] == 2 {
                let d = t.deck
                if p.x < G.listBox(d).minX + RBG.leftW { rbScrollP[d] += steps } else { rbScrollT[d] += steps }
            } else { scroll[t.deck] += steps }
        } else if t.type == .lane {
            if abs(dy) > 0.3 { laneZoom = max(4, min(32, laneZoom * (dy > 0 ? 0.9 : 1.1))) }
        } else if t.type == .wave || t.type == .overview || t.type == .gridDrag {
            if abs(dy) > 0.3 { zoom[t.deck] = max(gridMode[t.deck] ? 1 : 2, min(32, zoom[t.deck] * (dy > 0 ? 0.9 : 1.1))) }
        } else if let prm = t.param, t.type != .fxTo {
            let step = dy * (e.modifierFlags.contains(.shift) ? 0.002 : 0.012) * (t.type == .pitch ? -0.2 : 1)
            set(prm, value(prm) + step)
        } else if t.type == .jog {
            eng.locked { eng.decks[t.deck].jogPending += Double(dy) * 0.02 }
        }
    }

    // MARK: Onglet REKORDBOX de l'écran : playlists à gauche, morceaux de la playlist à droite

    private enum RBG {
        static let leftW: CGFloat = 170, pRowH: CGFloat = 24, tRowH: CGFloat = 29
    }
    private struct RBLine { let title: String; let bpm: String; let key: String; let path: String? }
    private var rbSel = [0, 0], rbScrollP = [0, 0], rbScrollT = [0, 0]
    private var rbCache: [[RBLine]] = [[], []], rbCacheID = ["", ""], rbNames: [String] = [], rbNamesN = -1

    private func refreshRB(_ d: Int) -> [RBLine] {
        let pls = RekordboxStore.shared.data.playlists
        if rbNamesN != pls.count {
            rbNamesN = pls.count
            rbNames = pls.map { Pen.fitJ($0.name, RBG.leftW - 24, 13, 600) }
            for k in 0..<2 {
                if let id = UserDefaults.standard.string(forKey: "decksRB\(k)"), let i = pls.firstIndex(where: { $0.id == id }) { rbSel[k] = i }
            }
        }
        guard rbSel[d] < pls.count else { return [] }
        let p = pls[rbSel[d]], q = search[d].stringValue.trimmingCharacters(in: .whitespaces)
        let id = p.id + ":\(p.tracks.count):\(RekordboxStore.shared.ready):\(RekordboxStore.shared.generation):" + q
        if id != rbCacheID[d] {
            rbCacheID[d] = id
            let ql = q.lowercased()
            rbCache[d] = RekordboxStore.shared.rows(p).compactMap { r in
                guard r.file != nil else { return nil }          // introuvable sur le Mac : pas dans la liste
                let n = r.info.name
                if !ql.isEmpty && !n.lowercased().contains(ql) { return nil }
                let b = r.info.bpm
                let bpm = b > 0 ? (abs(b - b.rounded()) < 0.05 ? String(Int(b.rounded())) : String(format: "%.1f", b)) : ""
                return RBLine(title: n, bpm: bpm, key: r.info.key, path: r.file)
            }
        }
        return rbCache[d]
    }

    private func paintRekordbox(_ g: Pen, _ d: Int) {
        let lb = G.listBox(d), s = snaps[d]
        let pls = RekordboxStore.shared.data.playlists
        let lines = refreshRB(d)
        let acc = AccentTone.cg(0.5), light = AccentTone.cg(0.78), two = AccentTone.partner()
        g.c.saveGState(); g.c.clip(to: lb)
        // playlists
        let left = CGRect(x: lb.minX, y: lb.minY, width: RBG.leftW, height: lb.height)
        g.fillRound(left.insetBy(dx: 2, dy: 3), 6, argb(0x0cf6f1e7))
        let pv = Int((left.height - 8) / RBG.pRowH)
        for r in 0..<pv {
            let i = rbScrollP[d] + r
            guard i < rbNames.count else { break }
            let y = left.minY + 6 + CGFloat(r) * RBG.pRowH
            let on = i == rbSel[d]
            if on { g.fillRound(CGRect(x: left.minX + 6, y: y, width: left.width - 12, height: RBG.pRowH - 2), 5, acc.a(0.26)) }
            g.jtext(rbNames[i], left.minX + 14, y + (RBG.pRowH - 2) / 2, 13, on ? 700 : 600, on ? light : Col.label)
        }
        // morceaux
        let x0 = left.maxX + 8, x1 = lb.maxX - 8
        let tv = Int(lb.height / RBG.tRowH) + 1
        if lines.isEmpty {
            g.jtext(pls.isEmpty ? "AUCUNE PLAYLIST REKORDBOX" : "RIEN NE CORRESPOND", (x0 + x1) / 2, lb.midY, 12, 700, Col.grey, .center)
        }
        let asked = asking(d) ? sure[d] : ""
        for r in 0..<tv {
            let i = rbScrollT[d] + r
            guard i < lines.count else { break }
            let l = lines[i], y = lb.minY + CGFloat(r) * RBG.tRowH, cy = y + RBG.tRowH / 2
            let row = CGRect(x: x0 - 4, y: y + 1, width: x1 - x0 + 8, height: RBG.tRowH - 2)
            if l.path != nil && s.track?.path == l.path { g.fillRound(row, 5, acc.a(0.2)) }   // fond teinté seul
            else if l.path != nil && selected[d] == l.path { g.fillRound(row, 5, argb(0x10f6f1e7)) }
            if let pth = l.path, asked == pth {
                g.jtext("DECK \(d == 0 ? "A" : "B") JOUE : RECLIQUE POUR CHARGER", x0, cy, 12, 700, two)
                continue
            }
            let dimmed = Col.grey.a(0.55)
            g.block(Pen.block(l.title, "", lb.width - RBG.leftW - 112, RBG.tRowH + 0.2, Pen.rbSteps), x0, cy, l.path == nil ? dimmed : Col.bone, Col.dim)
            g.jtext(l.bpm, x1 - 46, cy, 14, 700, l.path == nil ? dimmed : two, .right)
            g.jtext(l.key, x1 - 40, cy, 12, 600, Col.dim)
        }
        if lines.count > tv - 1 {
            let h = max(18, lb.height * CGFloat(tv - 1) / CGFloat(lines.count))
            let y = lb.minY + (lb.height - h) * CGFloat(rbScrollT[d]) / CGFloat(max(1, lines.count - (tv - 1)))
            g.fillRound(CGRect(x: lb.maxX - 4, y: y, width: 3, height: h), 1.5, acc.a(0.7))
        }
        g.c.restoreGState()
    }

    private func clickRB(_ d: Int, _ p: CGPoint) {
        let lb = G.listBox(d)
        if p.x < lb.minX + RBG.leftW {
            let i = rbScrollP[d] + Int((p.y - lb.minY - 6) / RBG.pRowH)
            let pls = RekordboxStore.shared.data.playlists
            guard i >= 0, i < pls.count else { return }
            rbSel[d] = i; rbScrollT[d] = 0
            UserDefaults.standard.set(pls[i].id, forKey: "decksRB\(d)")
            return
        }
        let lines = refreshRB(d)
        let i = rbScrollT[d] + Int((p.y - lb.minY) / RBG.tRowH)
        guard i >= 0, i < lines.count else { return }
        guard let path = lines[i].path else { eng.say(d, "FILE NOT FOUND"); return }
        selected[d] = path
        let s = snaps[d]
        if s.track?.path == path { browsing[d] = false; return }
        // platine qui joue : deuxième clic obligatoire (jamais de chargement par erreur en plein set)
        let now = Date().timeIntervalSince1970
        if s.playing && !(sure[d] == path && now - sureAt[d] < 2.5) { sure[d] = path; sureAt[d] = now; return }
        sure[d] = ""
        load(d, path: path)
    }

    // MARK: L'écran : onglets, liste, ajout

    private func clickTab(_ d: Int, _ i: Int) {
        switch i {
        case 0, 1, 2: tabs[d] = i; scroll[d] = 0; UserDefaults.standard.set(i, forKey: "decksTab\(d)")
        case 4: keysOn[d].toggle()
        case 5: browsing[d] = false   // DONE : retour à la forme d'onde
        default: chooseToAdd(d)
        }
    }

    /// + ADD TRACKS : des morceaux ou des dossiers, ajoutés à Tuner ; la platine prend le premier, sauf si elle joue.
    private func chooseToAdd(_ d: Int) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.prompt = "Ajouter"
        guard let w = window else { return }
        p.beginSheetModal(for: w) { [weak self] r in
            guard r == .OK, let self else { return }
            self.addAndLoad(p.urls, deck: d, onlyIfFree: true)
        }
    }

    private func addAndLoad(_ urls: [URL], deck d: Int, onlyIfFree: Bool) {
        tabs[d] = 0; scroll[d] = 0
        // les dossiers sont lus en fond ; le premier morceau trouvé (ordre du Finder) va sur la platine
        Library.shared.importURLs(urls, playFirst: false) { [weak self] files in
            guard let self, let f = files.first(where: { audioExtensions.contains($0.pathExtension.lowercased()) }) else { return }
            if onlyIfFree && self.snaps[d].playing { return }
            self.load(d, path: f.path)
        }
    }

    private func load(_ d: Int, path: String) {
        let title = Library.shared.track(atPath: path)?.name ?? (path as NSString).lastPathComponent.replacingOccurrences(of: "." + (path as NSString).pathExtension, with: "")
        eng.load(d, path: path, title: title, grid: BeatGrid.forPath(path, manual: false))
        browsing[d] = false
        snaps[d].loading = true
    }

    private func clickList(_ d: Int, _ p: CGPoint, _ clicks: Int) {
        if tabs[d] == 2 { clickRB(d, p); return }
        let lb = G.listBox(d)
        let row = Int((p.y - lb.minY) / G.rowH)
        let list = items(d)
        let idx = scroll[d] + row
        if idx >= list.count && clicks == 1 && search[d].stringValue.isEmpty && !keysOn[d] { chooseToAdd(d); return }
        guard idx >= 0, idx < list.count else { return }
        let it = list[idx]
        if p.x - lb.minX > 488 { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: it.path)]); return }
        selected[d] = it.path
        let s = snaps[d]
        if clicks > 1 && !s.playing { return }
        if s.track?.path == it.path { browsing[d] = false; return }
        let now = Date().timeIntervalSince1970
        if s.playing && !(sure[d] == it.path && now - sureAt[d] < 2.5) { sure[d] = it.path; sureAt[d] = now; return }
        sure[d] = ""
        load(d, path: it.path)
    }

    // MARK: Glisser-déposer : fichiers du Finder ou morceaux de Tuner

    private func dropZone(_ sender: NSDraggingInfo) -> Int {
        let p = face(convert(sender.draggingLocation, from: nil))
        if p.x < kMixX - 4 { return 0 }
        if p.x > kDeckX[1] - 4 { return 1 }
        return 2
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dropHighlight = dropZone(sender); poke(); return .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dropHighlight = dropZone(sender); poke(); return .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropHighlight = -1; poke() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let z = dropZone(sender)
        dropHighlight = -1
        let pb = sender.draggingPasteboard
        var urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if urls.isEmpty, let strs = pb.readObjects(forClasses: [NSString.self]) as? [String] {
            urls = strs.compactMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { Library.shared.track($0)?.url } }
        }
        guard !urls.isEmpty else { return false }
        // sur une platine : elle charge toujours ; sur la table : la première platine libre
        var d = z
        if z == 2 { d = snaps[0].track == nil ? 0 : (snaps[1].track == nil ? 1 : (snaps[0].playing ? 1 : 0)) }
        addAndLoad(urls, deck: d, onlyIfFree: false)
        tick()
        return true
    }
}
