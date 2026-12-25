import AppKit
import SwiftUI
import TokcatKit

/// The inlet widens with the measured text. No repeating animation is needed
/// when the user pauses near the limit.
struct LauncherRingPressure: View, Animatable {
    var amount: CGFloat
    let style: LauncherCyberStyle
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    static func amount(_ fill: CGFloat) -> CGFloat { eased(fill, 0.58, 1) }
    static func scale(_ amount: CGFloat) -> CGFloat { 1 + 0.054 * amount }

    var body: some View {
        Canvas { context, size in
            guard amount > 0 else { return }
            context.withCGContext { cg in
                cg.translateBy(x: size.width / 2, y: size.height / 2)
                Self.draw(in: cg, amount: amount, style: style)
            }
        }
    }

    // Origin is the wheel centre, y runs down.
    private static func draw(in cg: CGContext, amount p: CGFloat, style: LauncherCyberStyle) {
        guard p > 0 else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        let colors = style.burstColors
        let primary = colors.left, bright = style.inputText
        let edge = LauncherRadialLayout.inputRadius + LauncherRadialLayout.inputThickness / 2
        func point(_ a: CGFloat, _ r: CGFloat) -> CGPoint { CGPoint(x: r * sin(a), y: -r * cos(a)) }
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        let span = 0.58 + 0.69 * p
        let halo = CGMutablePath()
        halo.addArc(center: .zero, radius: edge, startAngle: -.pi / 2 - span, endAngle: -.pi / 2 + span, clockwise: false)
        cg.setShadow(offset: .zero, blur: 5, color: primary.cgColor)
        for (width, opacity) in [(CGFloat(5.0), CGFloat(0.11)), (1.15, 0.86)] {
            cg.addPath(halo)
            cg.setStrokeColor(primary.withAlphaComponent(min(1, p) * opacity).cgColor)
            cg.setLineWidth(width)
            cg.strokePath()
        }
        let fissures = CGMutablePath(), flecks = CGMutablePath()
        for side: CGFloat in [-1, 1] {
            let tip = point(side * span, edge)
            cg.setFillColor(bright.withAlphaComponent(min(p, 1)).cgColor)
            cg.fillEllipse(in: CGRect(x: tip.x - 1.6, y: tip.y - 1.6, width: 3.2, height: 3.2))
            for i in 0..<4 {
                let strength = eased(p, 0.28 + CGFloat(i) * 0.20, 0.95 + CGFloat(i) * 0.12)
                if strength == 0 { continue }
                let angle = side * ([0.91, 0.44, 0.16, 1.21][i] + (side > 0 ? 0.04 : -0.07))
                let length = strength * (i.isMultiple(of: 2) ? 10 : 7)
                let root = point(angle, edge)
                let branch = point(angle - side * 0.045 * strength, edge - length * 0.43)
                fissures.move(to: root)
                fissures.addLine(to: branch)
                fissures.addLine(to: point(angle - side * 0.019 * strength, edge - length * 0.67))
                fissures.addLine(to: point(angle - side * 0.078 * strength, edge - length))
                fissures.move(to: branch)
                fissures.addLine(to: point(angle - side * 0.105 * strength, edge - length * 0.52))
                let dot = point(angle + side * 0.03, edge + 7 * strength)
                flecks.addEllipse(in: CGRect(x: dot.x - strength, y: dot.y - strength, width: 2 * strength, height: 2 * strength))
            }
        }
        cg.setLineWidth(0.85)
        cg.setStrokeColor(bright.withAlphaComponent(min(1, p)).cgColor)
        cg.addPath(fissures)
        cg.strokePath()
        cg.setFillColor(colors.right.cgColor)
        cg.addPath(flecks)
        cg.fillPath()
        cg.setShadow(offset: .zero, blur: 0, color: nil)
        let light = eased(p, 0.20, 1.15)
        if light > 0 {
            cg.setAlpha(light)
            for i in 0..<84 {
                let a = sin(CGFloat(i) * 16.31) * span
                let star = point(a, edge + 7 * cos(CGFloat(i) * 8.09) * light)
                let d = i.isMultiple(of: 9) ? 1.45 : 0.65
                cg.setFillColor((i.isMultiple(of: 3) ? colors.right : bright).cgColor)
                cg.fillEllipse(in: CGRect(x: star.x - d / 2, y: star.y - d / 2, width: d, height: d))
            }
            LauncherBurstParticle.drawBeacon(at: point(0, edge), radius: light * 14, colors: colors, in: cg)
        }
    }

    static func eased(_ x: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
        let t = min(1, max(0, (x - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }
}
