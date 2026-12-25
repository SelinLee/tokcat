import AppKit
import SwiftUI
import TokcatKit

struct LauncherCyberStyle: Equatable {
    let lightBackdrop: Bool
    let film: LauncherFilm?

    init(lightBackdrop: Bool, palette: LauncherPalette = .original) {
        film = palette.film
        self.lightBackdrop = lightBackdrop
    }

    private func foreground(_ color: NSColor, in film: LauncherFilm) -> NSColor {
        let target = lightBackdrop ? film.ink : film.light
        return color.blended(withFraction: 0.65, of: target) ?? target
    }

    var caret: NSColor {
        if let film { return foreground(film.left, in: film) }
        return lightBackdrop ? rgb(0.02, 0.30, 0.29) : rgb(0.47, 1, 0.82)
    }

    var inputText: NSColor {
        if let film { return lightBackdrop ? film.ink : film.light }
        return lightBackdrop ? rgb(0.04, 0.14, 0.17) : rgb(0.91, 1, 0.96)
    }

    var placeholder: NSColor {
        if film != nil { return inputText.withAlphaComponent(0.91) }
        return lightBackdrop ? rgb(0.12, 0.25, 0.27) : rgb(0.77, 0.94, 0.88)
    }

    var accent: Color { Color(nsColor: caret) }
    var primaryText: Color { Color(nsColor: inputText) }
    var secondaryText: Color { Color(nsColor: placeholder) }
    var secondaryAccent: Color {
        if let film { return Color(nsColor: foreground(film.right, in: film)) }
        return lightBackdrop ? Color(red: 0.56, green: 0.10, blue: 0.39)
            : Color(red: 1, green: 0.58, blue: 0.80)
    }

    struct BurstColors {
        let left, right, glint, core: NSColor
    }

    /// Keep the two film colors recognizable even when the foreground is
    /// lightened or darkened for contrast. Glints use the wheel's own ink.
    var burstColors: BurstColors {
        guard let film else {
            return BurstColors(left: caret, right: NSColor(secondaryAccent), glint: placeholder,
                               core: lightBackdrop ? LauncherCyberStyle(lightBackdrop: false).inputText : inputText)
        }
        let mix: CGFloat = lightBackdrop ? 0.32 : 0.14
        return BurstColors(left: film.left.blended(withFraction: mix, of: inputText) ?? film.left,
                           right: film.right.blended(withFraction: mix, of: inputText) ?? film.right,
                           glint: caret, core: film.light)
    }

    var halo: NSColor { lightBackdrop ? .white : .black }

    var textShadow: NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = halo.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 1.5
        shadow.shadowOffset = .zero
        return shadow
    }

    var signalLine: LinearGradient {
        LinearGradient(stops: [
            .init(color: secondaryAccent, location: 0),
            .init(color: secondaryAccent, location: 0.12),
            .init(color: accent.opacity(0.8), location: 0.13),
            .init(color: accent.opacity(0.38), location: 0.62),
            .init(color: .clear, location: 1),
        ], startPoint: .leading, endPoint: .trailing)
    }

    var selection: LinearGradient {
        LinearGradient(colors: [accent.opacity(0.20), accent.opacity(0.07), .clear],
                       startPoint: .leading, endPoint: .trailing)
    }

    private func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}
