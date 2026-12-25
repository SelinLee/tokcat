import AppKit

/// A particle only has two anchors, a point on the wheel and a point on the
/// corresponding row. Its lateral arc is perpendicular to that displacement.
struct LauncherBurstParticle {
    let source: CGPoint
    let target: CGPoint
    let startTangent: CGPoint
    let wheelThreshold: CGFloat
    let listThreshold: CGFloat
    let release: CGFloat
    var landing: CGFloat { 1 - listThreshold }
    let fromOpacity: CGFloat
    let toOpacity: CGFloat
    let palette: Int
    let diameter: CGFloat
    let depth: CGFloat
    private let bend: CGPoint
    private let lead: CGFloat
    private var correction = CGPoint.zero
    private var correctedAt: CGFloat = 0

    private struct Generator {
        var state: UInt64
        mutating func next() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(state >> 40) / 16777216
        }
    }

    static func cloud(wheel: LauncherLayoutBurst.Endpoint, list: LauncherLayoutBurst.Endpoint,
                      bounds: CGRect) -> [Self] {
        let inputCount = 1856, resultCount = 3072
        let wheelOffset = wheel.offset(in: bounds), listOffset = list.offset(in: bounds)
        let pairs = list.cards.map { box in
            (wheel.cards.first { $0.id == box.id }, Optional(box))
        } + wheel.cards.compactMap { arc in
            list.cards.contains { $0.id == arc.id } ? nil : (Optional(arc), nil)
        }
        // The input is always the first pair. With no visible results at
        // either end, only its existing arc and text field exchange grains.
        let count = inputCount + (pairs.count > 1 ? resultCount : 0)
        var result = [Self]()
        result.reserveCapacity(count)
        var random = Generator(state: 0x292bd)
        for i in 0..<count {
            let row = i < inputCount ? 0 : 1 + (i - inputCount) * (pairs.count - 1) / resultCount
            let (arc, box) = pairs[row]
            let unit = (CGFloat(i) * 0.61803398875).truncatingRemainder(dividingBy: 1)
            let side: CGFloat = i.isMultiple(of: 2) ? 1 : -1
            let inset = random.next()
            // A paste can create a list row before its wheel sector is visible.
            // Let those grains emerge in flight from the real input arc.
            guard case let .arc(sector) = (arc ?? wheel.cards[0]).shape,
                  case let .box(frame) = (box ?? list.cards[0]).shape else {
                preconditionFailure("A flight must connect a wheel sector to a horizontal row")
            }
            let a = sector.sample(unit, side: side, depth: inset)
            // Feather both the rims and the cut ends. Map the interior of
            // each sector to the interior of its row in reading order.
            let radial = 1 - LauncherRingPressure.eased(inset, 0.38, 1)
            let ends = LauncherRingPressure.eased(min(unit, 1 - unit), 0, 0.08)
            let fromOpacity = (arc?.opacity ?? 0) * (0.04 + 0.96 * radial * ends)
            let lower = a.point.y > wheel.frame.height / 2
            let b = LauncherLayoutBurst.Card.sampleRow(frame, u: unit, side: lower ? side : -side, depth: inset)
            let toOpacity = (box?.opacity ?? 0) * (0.85 - 0.64 * LauncherRingPressure.eased(inset, 0.68, 1))
            let source = CGPoint(x: a.point.x + wheelOffset.x, y: a.point.y + wheelOffset.y)
            let target = CGPoint(x: b.x + listOffset.x, y: b.y + listOffset.y)
            let dx = target.x - source.x, dy = target.y - source.y
            let distance = max(1, hypot(dx, dy))
            let depth = random.next()
            let amplitude = (random.next() * 2 - 1) * (13 + depth * 22 + min(14, distance * 0.05))
            let bend = CGPoint(x: -dy * amplitude / distance, y: dx * amplitude / distance)
            let lead = (random.next() - 0.5) * 1.52
            let tint = random.next()
            let palette = tint > 0.88 ? 3 : tint > 0.69 ? 2 : tint > 0.44 - unit * 0.2 ? 1 : 0
            let diameter = 0.54 + 0.80 * pow(random.next(), 2.5) + 2.5 * pow(random.next(), 86)
            let chip = wheel.dissolve.release(at: a.point)
            result.append(Self(source: source, target: target, startTangent: a.tangent,
                               wheelThreshold: chip, listThreshold: list.dissolve.release(at: b),
                               release: 0.17 + chip * 0.33, fromOpacity: fromOpacity, toOpacity: toOpacity,
                               palette: palette, diameter: diameter, depth: depth, bend: bend, lead: lead))
        }
        return result
    }

    func position(at phase: CGFloat) -> CGPoint {
        if phase < release {
            // Glints travel along the circumference as the glass breaks up.
            // The tangent motion eases out exactly at the start of free flight.
            let ignite = wheelThreshold / LauncherDissolve.rate
            let t = LauncherRingPressure.eased(phase, ignite - 0.025, release)
            let slide = 8 * lead * 4 * t * (1 - t)
            return CGPoint(x: source.x + startTangent.x * slide, y: source.y + startTangent.y * slide)
        }
        if phase == release { return source }
        if phase >= landing { return target }
        // Monotonic longitudinal progress, with independent timing so the
        // contour breaks into grains instead of stretching as one sheet.
        let t = LauncherRingPressure.eased(phase, release, landing)
        let u = t + lead * t * (1 - t)
        let arc = 4 * u * (1 - u)
        var p = CGPoint(x: source.x + u * (target.x - source.x) + arc * bend.x,
                        y: source.y + u * (target.y - source.y) + arc * bend.y)
        if correctedAt > 0 {
            let weight = phase < correctedAt
                ? LauncherRingPressure.eased(phase, release, correctedAt)
                : 1 - LauncherRingPressure.eased(phase, correctedAt, landing)
            p.x += weight * correction.x
            p.y += weight * correction.y
        }
        return p
    }

    mutating func preserve(_ point: CGPoint, at phase: CGFloat) {
        let p = position(at: phase)
        correction = CGPoint(x: point.x - p.x, y: point.y - p.y)
        correctedAt = phase
    }

    struct Ink {
        let palette: LauncherCyberStyle.BurstColors
        @MainActor init(_ style: LauncherCyberStyle) { palette = style.burstColors }
    }

    static func beaconOpacity(_ phase: CGFloat) -> CGFloat {
        LauncherRingPressure.eased(min(phase, 1 - phase), 0.01, 0.27) * (0.94 + 0.06 * sin(phase * 21))
    }

    static func draw(_ particles: [Self], phase: CGFloat, ink: Ink, in cg: CGContext) {
        guard phase > 0, phase < 1 else { return }
        let palette = ink.palette
        let colors = [palette.left, palette.right, palette.glint, palette.core]
        let progress = LauncherDissolve.progress(at: phase)
        let levels = 16
        var dust = Array(repeating: [CGRect](), count: colors.count * levels)
        let glows = colors.map { glow(tint: $0, core: palette.core) }
        cg.saveGState()
        defer { cg.restoreGState() }
        for spark in particles {
            let age = min(phase - spark.release, spark.landing - phase)
            // Each grain takes over the opacity lost by its own mask cell.
            let threshold = phase < 0.5 ? spark.wheelThreshold : spark.listThreshold
            let birth = 1 - LauncherDissolve.coverage(progress, threshold: threshold)
            let t = LauncherRingPressure.eased(phase, spark.release, spark.landing)
            let visibility = spark.fromOpacity + (spark.toOpacity - spark.fromOpacity) * t
            let twinkle = 0.97 + 0.18 * sin(phase * 29 + spark.depth * 61)
            let alpha = min(1, birth * visibility * twinkle * (1 - 0.27 * spark.depth))
            guard alpha > 0.02 else { continue }
            let p = spark.position(at: phase)
            let flight = 4 * t * (1 - t)
            let d = spark.diameter * (0.78 + 0.55 * flight + 0.18 * birth * (1 - flight))
            if spark.diameter > 1.39, let glow = glows[spark.palette] {
                if age > 0 {
                    let q = spark.position(at: phase - 0.005), r = spark.position(at: phase + 0.005)
                    let dx = (q.x - r.x) / 2, dy = (q.y - r.y) / 2
                    let distance = hypot(dx, dy)
                    if distance > 0.5 {
                        let length = min(1, 5.5 / distance)
                        cg.setAlpha(alpha * 0.32)
                        cg.setStrokeColor(colors[spark.palette].cgColor)
                        cg.setLineWidth(min(1.35, d * 0.42))
                        cg.move(to: CGPoint(x: p.x - dx * length, y: p.y - dy * length))
                        cg.addLine(to: CGPoint(x: p.x + dx * length, y: p.y + dy * length))
                        cg.strokePath()
                    }
                }
                if spark.diameter > 2.97 && flight > 0 {
                    cg.setAlpha(alpha * flight * 0.74)
                    drawBeacon(at: p, radius: 10 + 6 * flight, colors: palette, in: cg)
                }
                cg.setAlpha(min(1, alpha * 1.35))
                cg.drawRadialGradient(glow, startCenter: p, startRadius: 0, endCenter: p, endRadius: d * 3.1, options: [])
            } else {
                let bin = spark.palette * levels + min(levels - 1, Int(alpha * CGFloat(levels)))
                dust[bin].append(CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d))
            }
        }
        // Batch subpixel stars, reserving soft radial falloff for the bright few.
        cg.setAlpha(1)
        for (index, points) in dust.enumerated() where !points.isEmpty {
            let color = colors[index / levels]
            let alpha = (CGFloat(index % levels) + 0.5) / CGFloat(levels)
            cg.setFillColor(color.withAlphaComponent(alpha).cgColor)
            cg.fill(points)
        }
    }

    private static func gradient(_ color: NSColor, alpha: [CGFloat], at positions: [CGFloat]) -> CGGradient? {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                   colors: alpha.map { color.withAlphaComponent($0).cgColor } as CFArray, locations: positions)
    }

    private static func glow(tint: NSColor, core: NSColor) -> CGGradient? {
        let colors = [core, core, tint.withAlphaComponent(0.72), tint.withAlphaComponent(0.20), tint.withAlphaComponent(0)]
        return CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: colors.map(\.cgColor) as CFArray, locations: [0, 0.12, 0.20, 0.36, 1])
    }

    static func drawBeacon(at p: CGPoint, radius: CGFloat, colors: LauncherCyberStyle.BurstColors, in cg: CGContext) {
        guard let soft = gradient(colors.left, alpha: [1, 0.51, 0.13, 0], at: [0, 0.19, 0.58, 1]),
              let core = glow(tint: colors.glint, core: colors.core) else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.translateBy(x: p.x, y: p.y)
        cg.drawRadialGradient(soft, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radius, options: [])
        for _ in 0..<2 {
            cg.saveGState()
            cg.scaleBy(x: 1.18, y: 0.037)
            cg.drawRadialGradient(core, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radius, options: [])
            cg.restoreGState()
            cg.rotate(by: .pi / 2)
        }
        cg.drawRadialGradient(core, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radius * 0.45, options: [])
    }
}
