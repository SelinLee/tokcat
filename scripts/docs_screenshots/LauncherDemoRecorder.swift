#if DEBUG
import AppKit
import SwiftUI
import TokcatKit

/// Shared artwork for the two chapters. Coordinates are in an 800 × 500 pt canvas.
@MainActor
enum DemoCanvas {
    static let ink = NSColor(srgbRed: 0.065, green: 0.17, blue: 0.21, alpha: 1)
    static let teal = NSColor(srgbRed: 0.01, green: 0.40, blue: 0.38, alpha: 1)
    static let muted = NSColor(srgbRed: 0.29, green: 0.39, blue: 0.44, alpha: 1)
    static let appearance = NSAppearance(named: .aqua)!

    static func label(_ text: String, at point: CGPoint, size: CGFloat, weight: NSFont.Weight = .regular,
                      color: NSColor, mono: Bool = false) {
        (text as NSString).draw(at: point, withAttributes: [
            .font: mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color])
    }

    static func frame(in directory: URL, index: Int, section: String, title: String, detail: String,
                      footer: String, draw: (CGContext) -> Void) throws {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1600, pixelsHigh: 1000,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: 2, y: 2)
        appearance.performAsCurrentDrawingAppearance {
            let bounds = CGRect(x: 0, y: 0, width: 800, height: 500)
            NSGradient(colors: [.white, NSColor(srgbRed: 0.94, green: 0.97, blue: 0.98, alpha: 1)])!
                .draw(in: bounds, angle: 0)
            let grid = NSBezierPath()
            for x in stride(from: 300, to: 800, by: 24) {
                grid.move(to: CGPoint(x: x, y: 0)); grid.line(to: CGPoint(x: x, y: 500))
            }
            for y in stride(from: 10, to: 500, by: 24) {
                grid.move(to: CGPoint(x: 300, y: y)); grid.line(to: CGPoint(x: 800, y: y))
            }
            teal.withAlphaComponent(0.06).setStroke()
            grid.lineWidth = 0.5
            grid.stroke()
            label("tokcat", at: CGPoint(x: 38, y: 393), size: 37, weight: .bold, color: ink)
            label(section, at: CGPoint(x: 40, y: 370), size: 10, weight: .semibold, color: teal, mono: true)
            label(title, at: CGPoint(x: 39, y: 239), size: 23, weight: .semibold, color: ink)
            label(detail, at: CGPoint(x: 40, y: 214), size: 13, color: muted)
            label(footer, at: CGPoint(x: 40, y: 73), size: 11, weight: .medium, color: teal, mono: true)
            draw(context.cgContext)
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: directory.appendingPathComponent(String(format: "frame-%04d.png", index)))
    }
}

/// Drive the real search, history, motion and pointing code in an isolated preview.
/// This clock also drives the temporary build's spring and history roll.
@MainActor
enum LauncherDemoRecorder {
    static var time: TimeInterval = 0
    static var date: Date { Date(timeIntervalSinceReferenceDate: time) }

    // Leave the grid stationary. The tip of the pointer and the wheel center
    // share the same point, even while the view zooms in for typing.
    private static let followFrames = 96
    private static let restingPoint = CGPoint(x: 548, y: 250)

    private static func ease(_ position: CGFloat) -> CGFloat {
        let t = max(0, min(1, position))
        return t * t * (3 - 2 * t)
    }

    private static func pointer(at frame: Int) -> CGPoint {
        func sweep(_ start: CGPoint, _ bend: CGPoint, _ end: CGPoint, _ range: ClosedRange<Int>) -> CGPoint {
            let t = ease(CGFloat(frame - range.lowerBound) / CGFloat(range.upperBound - range.lowerBound))
            let u = 1 - t
            return CGPoint(x: u*u*start.x + 2*u*t*bend.x + t*t*end.x,
                           y: u*u*start.y + 2*u*t*bend.y + t*t*end.y)
        }
        let start = CGPoint(x: 606, y: 316)
        let left = CGPoint(x: 423, y: 178)
        let right = CGPoint(x: 628, y: 258)
        if frame < 37 { return sweep(start, CGPoint(x: 458, y: 315), left, 7...33) }
        if frame < 68 { return sweep(left, CGPoint(x: 590, y: 159), right, 37...64) }
        return sweep(right, CGPoint(x: 574, y: 358), restingPoint, 68...90)
    }

    private static func drawPointer(at point: CGPoint, frame: Int, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        // A short, fading trail makes the direction visible at README scale.
        for age in (1...10).reversed() where frame < followFrames {
            let past = pointer(at: frame - age)
            guard hypot(past.x - point.x, past.y - point.y) > 22 else { continue }
            let strength = 1 - CGFloat(age) / 11
            let radius = 1.2 + 1.8 * strength
            context.setFillColor(DemoCanvas.teal.withAlphaComponent(0.7 * strength).cgColor)
            context.fillEllipse(in: CGRect(x: past.x - radius, y: past.y - radius, width: 2 * radius, height: 2 * radius))
        }
        context.translateBy(x: point.x, y: point.y)
        let halo = CGRect(x: -21, y: -21, width: 42, height: 42)
        context.setFillColor(DemoCanvas.teal.withAlphaComponent(0.09).cgColor)
        context.fillEllipse(in: halo)
        context.setStrokeColor(DemoCanvas.teal.withAlphaComponent(0.35).cgColor)
        context.setLineWidth(1)
        context.strokeEllipse(in: halo)
        // Draw a high-contrast arrow with the hotspot at the origin. This
        // keeps the offscreen demo independent of system cursor preferences.
        context.move(to: .zero)
        for p in [CGPoint(x: 1, y: -26), CGPoint(x: 8, y: -19), CGPoint(x: 13, y: -30),
                  CGPoint(x: 18, y: -28), CGPoint(x: 13, y: -17), CGPoint(x: 23, y: -17)] {
            context.addLine(to: p)
        }
        context.closePath()
        context.setLineJoin(.round)
        context.setLineWidth(2)
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: 3,
                          color: NSColor.black.withAlphaComponent(0.3).cgColor)
        context.setStrokeColor(NSColor.white.cgColor)
        context.setFillColor(NSColor.black.cgColor)
        context.drawPath(using: .fillStroke)
    }

    static func render(to directory: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.appearance = DemoCanvas.appearance
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "tokcat.preview.wheel.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let chat = ("ChatGPT", "/Applications/ChatGPT.app")
        let apps = [
            ("Google Chrome", "/Applications/Google Chrome.app"),
            ("Chess", "/System/Applications/Chess.app"),
            FileManager.default.fileExists(atPath: chat.1) ? chat : ("Console", "/System/Applications/Utilities/Console.app"),
            ("Contacts", "/System/Applications/Contacts.app"),
            ("Clock", "/System/Applications/Clock.app"),
            ("Calendar", "/System/Applications/Calendar.app"),
            ("Calculator", "/System/Applications/Calculator.app")
        ].map { name, path in
            let url = URL(fileURLWithPath: path)
            precondition(FileManager.default.fileExists(atPath: url.path), "Missing demo app: \(name)")
            return LauncherApplication(url: url, name: name)
        }
        let history = LauncherHistoryStore(defaults: defaults)
        history.save(LauncherHistory(entries: [.init(text: "ch", application: apps[0])]))
        let store = LauncherUsageStore(defaults: defaults)
        var usage = LauncherUsageHistory()
        for _ in 0..<12 { usage.record(.application(apps[0].id)) }
        store.save(usage)
        let controller = ApplicationLauncherController(historyStore: history,
            positionStore: LauncherWindowPositionStore(defaults: defaults), commandStore: LauncherCommandStore(defaults: defaults),
            webShortcutStore: LauncherWebShortcutStore(defaults: defaults), translationStore: LauncherTranslationStore(defaults: defaults),
            usageStore: store, dictionaryLookup: { _ in nil }, openURL: { _ in preconditionFailure("Unexpected launch") })
        let typing = [-followFrames: "c", 20: "ch", 42: "chr", 58: "chro", 73: "chrom", 88: "chrome"]
        let recall = 118, restore = 155, aim = 190
        var snapshots: [[String: Any]] = []
        var center = restingPoint
        for frame in 0..<(followFrames + 261) {
            try autoreleasepool {
                let index = frame - followFrames
                time = Double(frame) / 30
                if controller.radialMotion.isAnimating { controller.radialMotion.advance() }
                if let query = typing[index] {
                    controller.configurePreview(applications: apps, query: query, skin: .radial)
                    if frame == 0 { controller.radialMotion.finishImmediately() }
                } else if index == recall || index == restore {
                    precondition(controller.recallHistory(older: index == recall))
                } else if index == aim {
                    precondition(controller.beginRadialAim())
                }
                if index >= aim {
                    let t = min(1, Double(index - aim) / 41)
                    let angle = -0.25 + (.pi / 2 + 0.25) * t * t * (3 - 2 * t)
                    let length = LauncherRadialLayout.resultRadius * min(1, t * 5)
                    controller.pointRadialAim(at: CGPoint(x: cos(angle) * length, y: sin(angle) * length))
                }
                let scale = 0.70 + 0.30 * ease(CGFloat(frame - 75) / 21)
                if controller.radialIsFollowing { center = pointer(at: frame) }
                let vector = controller.radialAimVector
                let cursor = CGPoint(x: center.x + vector.x * scale, y: center.y - vector.y * scale)
                let size = controller.panelSize
                let rect = CGRect(x: center.x - size.width * scale / 2, y: center.y - size.height * scale / 2,
                                  width: size.width * scale, height: size.height * scale)
                precondition(rect.minX > 250 && rect.maxX < 800 && rect.minY > 0 && rect.maxY < 500)
                precondition(controller.radialIsFollowing == (index < aim))
                if index <= 0 || typing[index] != nil || [recall, restore, aim, 260].contains(index) {
                    let titles = controller.radialItems.map(\.title)
                    precondition(titles.first == apps[0].name)
                    snapshots.append(["frame": frame, "query": controller.query, "itemTitles": titles,
                                      "following": controller.radialIsFollowing, "cursor": [cursor.x, cursor.y],
                                      "center": [rect.midX, rect.midY], "scale": scale,
                                      "aimIndex": controller.radialAimIndex ?? -1])
                }
                let caption: (String, String)
                switch index {
                case ..<0: caption = ("Move your mouse.", "The wheel follows your cursor.")
                case ..<recall: caption = ("Type chrome.", "Matches move as you type.")
                case ..<restore: caption = ("↑ Recall history", "The last query was “ch”.")
                case ..<aim: caption = ("↓ Restore draft", "Back to “chrome”.")
                default: caption = ("⌘ Aim at Chrome", "Release to open the app.")
                }
                let view = ApplicationLauncherView(controller: controller)
                    .environment(\.colorScheme, .light).environment(\.displayScale, 2)
                    .frame(width: controller.panelSize.width, height: controller.panelSize.height)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
                try DemoCanvas.frame(in: directory, index: frame, section: "C Y B E R  W H E E L",
                                     title: caption.0, detail: caption.1, footer: "⌃ Space  ·  Native macOS") { context in
                    context.interpolationQuality = .high
                    context.draw(image, in: rect)
                    drawPointer(at: cursor, frame: frame, in: context)
                }
            }
        }
        precondition(controller.query == "chrome" && controller.radialAimIndex == 0)
        try JSONSerialization.data(withJSONObject: snapshots, options: [.prettyPrinted, .sortedKeys]).write(to:
            directory.deletingLastPathComponent().appendingPathComponent("typing-states.json"))
    }
}
#endif
