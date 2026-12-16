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
        let typing = [0: "c", 20: "ch", 42: "chr", 58: "chro", 73: "chrom", 88: "chrome"]
        let recall = 118, restore = 155, aim = 190
        var snapshots: [[String: Any]] = []
        for index in 0..<261 {
            try autoreleasepool {
                time = Double(index) / 30
                if controller.radialMotion.isAnimating { controller.radialMotion.advance() }
                if let query = typing[index] {
                    controller.configurePreview(applications: apps, query: query, skin: .radial)
                    if index == 0 { controller.radialMotion.finishImmediately() }
                } else if index == recall || index == restore {
                    precondition(controller.recallHistory(older: index == recall))
                } else if index == aim {
                    precondition(controller.beginRadialAim(capturePointer: false))
                }
                if index >= aim {
                    let t = min(1, Double(index - aim) / 41)
                    let angle = -0.25 + (.pi / 2 + 0.25) * t * t * (3 - 2 * t)
                    let length = LauncherRadialLayout.resultRadius * min(1, t * 5)
                    let current = controller.radialAimVector
                    controller.moveRadialAim(dx: cos(angle) * length - current.x, dy: sin(angle) * length - current.y)
                }
                if typing[index] != nil || index == recall || index == restore || index == 260 {
                    let titles = controller.radialItems.map(\.title)
                    precondition(titles.first == apps[0].name)
                    snapshots.append(["frame": index, "query": controller.query, "itemTitles": titles,
                                      "aimIndex": controller.radialAimIndex ?? -1])
                }
                let caption: (String, String)
                switch index {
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
                let size = controller.panelSize
                try DemoCanvas.frame(in: directory, index: index, section: "C Y B E R  W H E E L",
                                     title: caption.0, detail: caption.1, footer: "⌃ Space  ·  Native macOS") { context in
                    context.draw(image, in: CGRect(x: 548 - size.width / 2, y: 250 - size.height / 2,
                                                   width: size.width, height: size.height))
                }
            }
        }
        precondition(controller.query == "chrome" && controller.radialAimIndex == 0)
        try JSONSerialization.data(withJSONObject: snapshots, options: [.prettyPrinted, .sortedKeys]).write(to:
            directory.deletingLastPathComponent().appendingPathComponent("typing-states.json"))
    }
}
#endif
