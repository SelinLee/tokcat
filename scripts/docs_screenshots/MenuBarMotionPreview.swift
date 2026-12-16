#if DEBUG
import AppKit
import TokcatKit

/// Native formatters and task-dot renderer, with compact documentation metrics.
@MainActor
enum MenuBarMotionPreview {
    static func render(to directory: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.appearance = DemoCanvas.appearance
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let base = Date(timeIntervalSince1970: 1_794_470_400)
        let fps = 30
        let phases: [(AgentSessionEvent.Kind, String, String, Int)] = [
            (.activity, "Running", "A pulsing dot means work is in progress.", 39),
            (.waitingForApproval, "Waiting for you", "A task needs your input or approval.", 57),
            (.completed, "Completed", "A reply is ready to read.", 33),
            (.failed, "Failed", "Open the task to see what went wrong.", 33)
        ]
        let settings = AppSettings(menuBarShowCatIcon: false)
        let quota = CodexUsageSnapshot(weekly: .init(kind: .weekly, usedPercent: 62,
            windowSeconds: 604_800, resetAfterSeconds: 86_400), fetchedAt: base)
        var frameIndex = 0
        var metadata: [[String: Any]] = []
        for (stage, sample) in phases.enumerated() {
            metadata.append(["state": sample.0.rawValue, "label": sample.1,
                             "start": Double(frameIndex) / Double(fps), "frames": sample.3])
            for _ in 0..<sample.3 {
                try autoreleasepool {
                    let t = Double(frameIndex) / Double(fps)
                    let now = base.addingTimeInterval(t)
                    func task(_ id: String, _ kind: AgentSessionEvent.Kind) -> AgentSession {
                        var session = AgentSession(event: .init(sessionID: id, source: .codexCLI,
                            timestamp: base.addingTimeInterval(-30), kind: .started))
                        session.apply(.init(sessionID: id, source: .codexCLI, timestamp: now, kind: kind))
                        return session
                    }
                    let focus = task("a-demo", sample.0)
                    let tasks = [focus, task("b-demo", .activity), task("c-demo", .activity)]
                    try DemoCanvas.frame(in: directory, index: frameIndex, section: "L I V E  A G E N T S",
                                         title: "AI task monitoring", detail: "One dot per task.",
                                         footer: "Menu bar  ·  Native macOS") { _ in
                        let muted = DemoCanvas.muted
                        let teal = DemoCanvas.teal
                        let metrics = MenuBarStatusRenderer.image(settings: settings, metrics: SystemMetrics(),
                            tokensPerSecond: 42, codexUsage: quota)
                        let strip = SessionMenuBarRenderer.image(icon: metrics, sessions: tasks, phase: t,
                            reduceMotion: false, now: now, textBounds: MenuBarStatusRenderer.textVerticalBounds(in: metrics, settings: settings))
                        let dot = SessionMenuBarRenderer.image(icon: nil, sessions: [focus], phase: t, reduceMotion: false, now: now)
                        DemoCanvas.label("MENU BAR · TOK/S + WEEKLY REMAINING", at: CGPoint(x: 320, y: 446), size: 10, weight: .semibold, color: muted, mono: true)
                        let bar = CGRect(x: 310, y: 363, width: 455, height: 68)
                        let panel = NSBezierPath(roundedRect: bar, xRadius: 14, yRadius: 14)
                        NSColor.white.setFill()
                        panel.fill()
                        teal.withAlphaComponent(0.16).setStroke()
                        panel.lineWidth = 0.75
                        panel.stroke()
                        let scale = min((bar.height - 16) / strip.size.height, (bar.width - 42) / strip.size.width)
                        let stripRect = CGRect(x: bar.midX - strip.size.width * scale / 2,
                            y: bar.midY - strip.size.height * scale / 2,
                            width: strip.size.width * scale, height: strip.size.height * scale)
                        strip.draw(in: stripRect)
                        DemoCanvas.label("Click the dots to see task details.", at: CGPoint(x: 330, y: 331), size: 12, color: muted)
                        dot.draw(in: CGRect(x: 326, y: 204, width: dot.size.width * 5, height: dot.size.height * 5))
                        DemoCanvas.label(sample.1, at: CGPoint(x: 396, y: 260), size: 23, weight: .semibold, color: DemoCanvas.ink)
                        DemoCanvas.label(sample.2, at: CGPoint(x: 331, y: 213), size: 14, color: muted)
                        let labels = ["RUNNING", "WAITING", "DONE", "FAILED"]
                        for index in labels.indices {
                            let x = CGFloat(330 + index * 105)
                            DemoCanvas.label(labels[index], at: CGPoint(x: x, y: 116), size: 10, weight: .semibold,
                                  color: index == stage ? teal : muted.withAlphaComponent(0.85), mono: true)
                            if index == stage {
                                teal.withAlphaComponent(0.65).setFill()
                                NSBezierPath(roundedRect: CGRect(x: x, y: 108, width: 42, height: 2), xRadius: 1, yRadius: 1).fill()
                            }
                        }
                    }
                }
                frameIndex += 1
            }
        }
        try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys]).write(to:
            directory.appendingPathComponent("states.json"))
        try JSONSerialization.data(withJSONObject: ["tokensPerSecond": 42, "weeklyRemainingPercent": 38, "showsCatIcon": false],
            options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("display-metrics.json"))
        print("Rendered \(frameIndex) native menu-bar frames: running pulse, input/approval flash, completed and failed.")
    }
}
#endif
