import AppKit
import TokcatKit

/// The only shapes in the transition are particle emitters. All text, glass,
/// selection and borders continue to come from the actual launcher window.
struct LauncherLayoutBurst {
    struct Arc: Equatable {
        let center: CGPoint
        let radius: CGFloat
        let height: CGFloat
        let angle: CGFloat
        let span: CGFloat

        func sample(_ u: CGFloat, side: CGFloat, depth: CGFloat) -> (point: CGPoint, tangent: CGPoint) {
            let a = angle + (u - 0.5) * span * (sin(angle) > 0 ? -1 : 1)
            let radial = CGPoint(x: cos(a), y: sin(a))
            let r = radius + side * height * depth * 0.48
            return (CGPoint(x: center.x + radial.x * r, y: center.y + radial.y * r),
                    CGPoint(x: -side * radial.y, y: side * radial.x))
        }
    }

    struct Card: Equatable {
        enum Shape: Equatable {
            case arc(Arc), box(CGRect)
        }
        let id: String
        let shape: Shape
        var opacity: CGFloat = 1

        // Fill the row up to its rounded corners. Only the native view
        // draws the actual border, so it can't flash twice as grains land.
        static func sampleRow(_ frame: CGRect, u: CGFloat, side: CGFloat, depth: CGFloat) -> CGPoint {
            let inset = LauncherLayout.listStroke
            let box = frame.insetBy(dx: inset, dy: inset)
            let r = LauncherLayout.listRowCorner - inset
            let x = (u - 0.5) * box.width
            let dx = max(0, abs(x) - (box.width / 2 - r))
            let halfHeight = box.height / 2 - r + sqrt(max(0, r * r - dx * dx))
            return CGPoint(x: box.midX + x, y: box.midY + side * depth * halfHeight)
        }
    }

    struct Endpoint {
        var frame: CGRect
        let cards: [Card]
        let dissolve: LauncherDissolve

        @MainActor init(frame: CGRect, list layout: LauncherRadialListLayout, scroll: CGFloat) {
            self.frame = frame
            dissolve = LauncherDissolve(size: frame.size, list: true)
            var cards = [Card]()
            let margin = LauncherLayout.cyberBackdropMargins
            let input = CGRect(x: margin.width, y: margin.height, width: LauncherLayout.width, height: layout.inputHeight)
                .insetBy(dx: LauncherLayout.listBoxInset, dy: LauncherLayout.listHeaderInset)
            cards.append(Card(id: "input", shape: .box(input)))
            let start = margin.height + layout.inputHeight + 1 + layout.definitionHeight + LauncherLayout.listInset
            let height = LauncherLayout.rowHeight
            let inset = LauncherLayout.listInset + LauncherLayout.listBoxInset
            for (index, item) in layout.items.enumerated() {
                let y = CGFloat(index) * height - scroll
                guard y > -height, y < CGFloat(layout.visibleRows) * height else { continue }
                let row = CGRect(x: margin.width + inset, y: start + y,
                                 width: LauncherLayout.width - 2 * inset, height: height)
                    .insetBy(dx: 0, dy: LauncherLayout.listItemInset)
                let clip = CGRect(x: margin.width, y: start, width: LauncherLayout.width,
                                  height: CGFloat(layout.visibleRows) * height)
                let visible = row.intersection(clip)
                if visible.height > 2 * LauncherLayout.listRowCorner {
                    cards.append(Card(id: item.id, shape: .box(visible)))
                }
            }
            self.cards = cards
        }

        @MainActor init(frame: CGRect, canvas: LauncherRadialMotion.Frame, pressure: CGFloat) {
            self.frame = frame
            dissolve = LauncherDissolve(size: frame.size, list: false)
            var cards = [Card]()
            let scale = frame.width / canvas.size.width
            let center = CGPoint(x: frame.width / 2, y: frame.height / 2)
            let inputScale = scale * LauncherRingPressure.scale(pressure)
            let input = Arc(center: center, radius: LauncherRadialLayout.inputRadius * inputScale,
                            height: LauncherRadialLayout.inputThickness * inputScale, angle: -.pi / 2, span: .pi)
            cards.append(Card(id: "input", shape: .arc(input)))
            for entry in canvas.entries where entry.pose.opacity > 0.015 {
                let pose = entry.pose
                let span = max(0.04, pose.span * (1 - pose.compression * 0.12) - 0.044)
                let arc = Arc(center: center, radius: pose.radius * scale,
                              height: LauncherRadialLayout.resultThickness * scale, angle: pose.angle, span: span)
                cards.append(Card(id: entry.id, shape: .arc(arc), opacity: pose.opacity))
            }
            self.cards = cards
        }

        // Convert to the common top-left coordinate system once per flight.
        func offset(in bounds: CGRect) -> CGPoint {
            CGPoint(x: frame.minX - bounds.minX, y: bounds.maxY - frame.maxY)
        }
    }

    let wheel: Endpoint
    let list: Endpoint
    let ink: LauncherBurstParticle.Ink
    let bounds: CGRect
    private(set) var particles: [LauncherBurstParticle]

    init(wheel: Endpoint, list: Endpoint, ink: LauncherBurstParticle.Ink) {
        self.wheel = wheel
        self.list = list
        self.ink = ink
        bounds = wheel.frame.union(list.frame).insetBy(dx: -54, dy: -54).integral
        particles = LauncherBurstParticle.cloud(wheel: wheel, list: list, bounds: bounds)
    }

    // An edit, a newly arrived definition or the screen edge can move a
    // landing site in flight. Preserve the current screen position and use
    // the remaining part of each trajectory to take up that displacement.
    func retarget(_ actual: Endpoint, isList: Bool, overlay: CGRect, phase: CGFloat) -> Self? {
        let dx = overlay.minX - bounds.minX, dy = overlay.maxY - bounds.maxY
        var from = wheel, to = list
        from.frame = from.frame.offsetBy(dx: dx, dy: dy)
        to.frame = to.frame.offsetBy(dx: dx, dy: dy)
        let old = isList ? to : from
        guard old.frame != actual.frame || old.cards != actual.cards else { return nil }
        var next = Self(wheel: isList ? from : actual, list: isList ? actual : to, ink: ink)
        let shift = CGPoint(x: overlay.minX - next.bounds.minX, y: next.bounds.maxY - overlay.maxY)
        // A keystroke during the switch can add or remove the entire group
        // of result particles. The input particles always share the prefix.
        for i in 0..<min(particles.count, next.particles.count) {
            let p = particles[i].position(at: phase)
            next.particles[i].preserve(CGPoint(x: p.x + shift.x, y: p.y + shift.y), at: phase)
        }
        return next
    }

    func draw(phase: CGFloat, in cg: CGContext) {
        LauncherBurstParticle.draw(particles, phase: phase, ink: ink, in: cg)
    }
}
