import AppKit
import SwiftUI
import TokcatKit

/// Compose grapheme clusters on a true circular baseline, including CJK and emoji.
struct LauncherArcText: View, Equatable {
    static let inputSpan: CGFloat = .pi * 0.76
    static let inputFont = NSFont.monospacedSystemFont(ofSize: 18, weight: .medium)

    // Use exactly the advances drawn by Canvas. Stop at the first clipped
    // grapheme so pasting a long passage doesn't require laying it all out.
    static func inputFill(_ text: String) -> CGFloat {
        let available = inputSpan * LauncherRadialLayout.inputRadius
        var width: CGFloat = 0
        for character in text {
            if character.isNewline { return 2 }
            width += advance(of: String(character), font: inputFont)
            if width > available { break }
        }
        return width / available
    }

    static func inputOverflows(_ text: String) -> Bool { inputFill(text) > 1 }

    static func advance(of string: String, font: NSFont) -> CGFloat {
        max(2, (string as NSString).size(withAttributes: [.font: font]).width + 0.35)
    }

    let text: String
    let center: CGPoint
    let radius: CGFloat
    let angle: CGFloat
    let maxSpan: CGFloat
    let font: NSFont
    let color: Color
    var upper = false
    var isResultLabel = false
    var caret: Int? = nil
    var selection: NSRange? = nil
    var marked: NSRange? = nil
    var rollAngle: Double = 0

    private struct Glyph {
        let text: String
        let advance: CGFloat
        let range: NSRange
    }

    // Positions change every frame, but a result title keeps its font and advances.
    private final class LabelMetrics {
        let glyphs: [Glyph]
        init(_ glyphs: [Glyph]) { self.glyphs = glyphs }
    }

    private static let labels: NSCache<NSAttributedString, LabelMetrics> = {
        let cache = NSCache<NSAttributedString, LabelMetrics>()
        cache.countLimit = 64
        return cache
    }()

    private func measuredGlyphs() -> [Glyph] {
        guard isResultLabel else { return makeGlyphs() }
        let key = NSAttributedString(string: text, attributes: [.font: font])
        if let metrics = Self.labels.object(forKey: key) { return metrics.glyphs }
        let metrics = LabelMetrics(makeGlyphs())
        Self.labels.setObject(metrics, forKey: key)
        return metrics.glyphs
    }

    var body: some View {
        Canvas { context, _ in
            let all = measuredGlyphs()
            let glyphFont = Font(font)
            let available = maxSpan * radius
            var first = 0
            var last = all.count
            var width = all.reduce(0) { $0 + $1.advance }
            // Keep the insertion point in view when the query exceeds the arc.
            while width > available, last - first > 1 {
                if caret == nil {
                    last -= 1
                    width -= all[last].advance
                } else if let caret, caret < (all[first].range.location + all[last - 1].range.location) / 2 {
                    last -= 1
                    width -= all[last].advance
                } else {
                    width -= all[first].advance
                    first += 1
                }
            }
            let glyphs = all[first..<last]
            var offset: CGFloat = -width / 2
            var insertionOffset: CGFloat?
            for glyph in glyphs {
                if caret == glyph.range.location { insertionOffset = offset }
                let middle = offset + glyph.advance / 2
                let a = angle + (upper ? middle : -middle) / radius
                let point = CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
                var layer = context
                layer.translateBy(x: point.x, y: point.y)
                layer.rotate(by: .radians(a + (upper ? .pi / 2 : -.pi / 2)))
                if rollAngle != 0 {
                    layer.translateBy(x: 0, y: sin(rollAngle) * font.pointSize * 0.67)
                    layer.scaleBy(x: 1, y: cos(rollAngle))
                    layer.opacity *= cos(rollAngle)
                }
                if let selection, selection.length > 0, NSIntersectionRange(selection, glyph.range).length > 0 {
                    layer.fill(Path(roundedRect: CGRect(x: -glyph.advance / 2, y: -font.pointSize * 0.65,
                                                        width: glyph.advance, height: font.pointSize * 1.3), cornerRadius: 2),
                               with: .color(color.opacity(0.22)))
                }
                layer.draw(Text(glyph.text).font(glyphFont).foregroundColor(color), at: .zero, anchor: .center)
                if let marked, marked.location != NSNotFound, NSIntersectionRange(marked, glyph.range).length > 0 {
                    var underline = Path()
                    underline.move(to: CGPoint(x: -glyph.advance / 2, y: font.pointSize * 0.62))
                    underline.addLine(to: CGPoint(x: glyph.advance / 2, y: font.pointSize * 0.62))
                    layer.stroke(underline, with: .color(color), lineWidth: 0.8)
                }
                offset += glyph.advance
                if caret == NSMaxRange(glyph.range) { insertionOffset = offset }
            }
            if let caret, let insertionOffset, caret >= 0 {
                let a = angle + (upper ? insertionOffset : -insertionOffset) / radius
                let near = radius - font.pointSize * 0.65
                let far = radius + font.pointSize * 0.65
                var path = Path()
                path.move(to: CGPoint(x: center.x + cos(a) * near, y: center.y + sin(a) * near))
                path.addLine(to: CGPoint(x: center.x + cos(a) * far, y: center.y + sin(a) * far))
                context.stroke(path, with: .color(color), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func makeGlyphs() -> [Glyph] {
        var offset = 0
        return text.map { character in
            let string = String(character)
            let count = string.utf16.count
            defer { offset += count }
            return Glyph(text: string, advance: Self.advance(of: string, font: font),
                         range: NSRange(location: offset, length: count))
        }
    }
}
