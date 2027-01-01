#if DEBUG
import SwiftUI
import AppKit
import TokcatKit

/// Native visual QA using isolated settings, synthetic sessions and no live polling.
@MainActor
enum AgentSessionPreview {
    // Keep the existing numbered screenshot names for the original fixtures.
    private enum MenuPanel: String {
        case idle = "0", running, unread = "1", mixed = "2", alerts = "4", overflow = "20"
    }

    static func render(to directory: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date()
        func session(_ id: String, _ project: String, _ source: AgentSource,
                     _ kind: AgentSessionEvent.Kind, _ seconds: Double) -> AgentSession {
            var value = AgentSession(event: AgentSessionEvent(sessionID: id, source: source,
                timestamp: now.addingTimeInterval(-seconds), kind: .started, projectPath: "/Projects/" + project))
            if source == .codexCLI && kind == .activity && seconds >= 20 {
                value.apply(AgentSessionEvent(sessionID: id, source: source,
                    timestamp: now.addingTimeInterval(-12), kind: .metadata, turnOutputTokens: 200))
                value.apply(AgentSessionEvent(sessionID: id, source: source,
                    timestamp: now.addingTimeInterval(-2), kind: .metadata, turnOutputTokens: 500))
            }
            value.apply(AgentSessionEvent(sessionID: id, source: source,
                timestamp: now.addingTimeInterval(kind == .waitingForApproval ? -80 : -1), kind: kind,
                phase: kind == .activity ? "运行测试" : nil))
            if source == .workBuddy && kind == .activity {
                value.lastActivityAt = now.addingTimeInterval(-180)
                value.stateObservedAt = now
            }
            return value
        }
        let tasks = [
            session("a", "网站重构", .claudeCode, .waitingForApproval, 330),
            session("b", "日报整理", .codexCLI, .activity, 55),
            session("c", "文档整理", .claudeCode, .completed, 138),
            session("d", "数据导入", .codexCLI, .failed, 90)
        ]
        let recent = [tasks[2], tasks[3], session("history", "客户端", .codexCLI, .completed, 240)].map { session in
            var read = session
            read.unread = false
            return read
        }
        var unknown = session("e", "长任务", .codexCLI, .activity, 600)
        unknown.lastActivityAt = now.addingTimeInterval(-125)
        unknown.outputRate = nil
        let all = tasks + [unknown, session("f", "客户端", .codexCLI, .activity, 20),
                           session("g", "接口", .codexCLI, .activity, 30)]
        let suite = "tokcat.menu-preview.\(UUID().uuidString)"
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: scratch)
        }
        let database = scratch.appendingPathComponent("usage.sqlite")
        let store = try UsageStore(fileURL: database)
        try store.appendTokenEvent(.init(timestamp: Date().addingTimeInterval(-86_400), source: .codexCLI,
            model: "gpt-6", inputTokens: 500, outputTokens: 200, costUSD: 13_666.49))
        try store.appendTokenEvent(.init(timestamp: Date(), source: .codexCLI, model: "gpt-6.3-astra",
            inputTokens: 1_980_200_000, outputTokens: 0, costUSD: 66.90))
        try JSONEncoder().encode(tasks).write(to: scratch.appendingPathComponent("agent-sessions.json"))
        let monitor = AgentSessionMonitor(codexDirectory: scratch, supportDirectory: scratch, now: now, recentRoots: [],
            workBuddyDatabase: nil, workBuddyAIDatabase: nil, deepSeekHarnessDirectories: [], claudeSessionsDirectory: nil)
        let model = AppModel(settingsStore: AppSettingsStore(defaults: defaults), usageStoreURL: database,
                             sessionMonitor: monitor)
        model.liveMetrics.setSystemMetrics(SystemMetrics(cpuPercent: 24, gpuPercent: 12,
            memoryUsedBytes: 17_800_000_000, memoryTotalBytes: 24 * 1_073_741_824,
            networkInBytesPerSecond: 1_250_000, networkOutBytesPerSecond: 32_768))
        try model.loadMenuPreviewUsage()
        for dark in [false, true] {
            let name = dark ? "dark" : "light"
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            NSApp.appearance = appearance
            var work = AgentSession(event: .init(
                sessionID: "work:chatgpt:preview:user:11111111-1111-4111-8111-111111111111",
                source: .codexCLI, timestamp: now.addingTimeInterval(-1_800), kind: .metadata))
            work.phase = "Work · 客户端未提供当前状态"
            var lost = work; lost.stateObservedAt = now
            var resumed = work; resumed.state = .running; resumed.lastActivityAt = now
            resumed.phase = "Work · 运行中"
            for (scenario, value) in [("unknown", work), ("status-lost", lost), ("resumed", resumed)] {
                let summary = AgentSessionSummary(sessions: [value], now: now)
                let workPanel = VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("tokcat").font(.headline)
                        Spacer()
                        Text(summary.label.isEmpty ? "空闲" : summary.label).font(.caption)
                    }
                    AgentSessionList(sessions: [value].filter { $0.showsMenuBarDot(at: now) }, markRead: { _ in }, tasks: [
                        AgentTaskRecord(session: value, title: "规划AI动画脚本")
                    ])
                }
                .padding(14).frame(width: 380).frame(minHeight: 240, alignment: .top)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
                try snapshotPanel(workPanel, to: directory.appendingPathComponent("work-\(scenario)-\(name).png"))
            }
            let settings = AppSettings(menuBarMetricColumns: [
                .init(top: .cpu),
                .init(top: .networkUpload, bottom: .networkDownload),
                .init(top: .tokenRate, bottom: .costRate)
            ])
            let icon = MenuBarStatusRenderer.image(settings: settings,
                metrics: SystemMetrics(cpuPercent: 24, networkInBytesPerSecond: 1_250_000, networkOutBytesPerSecond: 32_768),
                tokensPerSecond: 42, usdPerSecond: 0.001)
            let overflow = tasks + (tasks.count..<20).map { index in
                session("demo-\(index)", "演示项目 \(index + 1)", .codexCLI, .activity, 30)
            }
            let panels: [(MenuPanel, [AgentSession])] = [
                (.idle, recent), (.running, [tasks[1]] + recent), (.unread, [tasks[2]]),
                (.mixed, [tasks[0], tasks[1]] + recent), (.alerts, tasks), (.overflow, overflow)
            ]
            for (scenario, sessions) in panels {
                let records = sessions.map {
                    AgentTaskRecord(session: $0, title: "优化" + $0.projectName + "的布局与内容",
                        modelName: $0.source == .codexCLI ? "gpt-6.1-sol" : "anthropic/claude-sonnet-5")
                }
                model.liveMetrics.setAgentSessions(sessions)
                model.taskMonitor.update(sessions: sessions, tasks: records, enabled: model.settings.enabledAgents)
                let summary = AgentSessionSummary(sessions: sessions, now: now)
                model.liveMetrics.setMenuBarActivity(.init(mode: summary.mode, intensity: 0, phase: 0, completionProgress: 0))
                let running = sessions.contains { $0.state == .running }
                model.liveMetrics.setRates(tokensPerSecond: running ? 42 : 0, usdPerSecond: running ? 0.001 : 0)
                model.liveMetrics.setCodexUsage(CodexUsageSnapshot(
                    fiveHour: scenario == .idle ? nil : .init(kind: .fiveHour, usedPercent: 18,
                        windowSeconds: 18_000, resetAfterSeconds: 12_100),
                    weekly: .init(kind: .weekly, usedPercent: 44, windowSeconds: 604_800, resetAfterSeconds: 584_000),
                    planType: "prolite", fetchedAt: Date(), source: .desktopUsagePage))
                let panel = MenuBarContentView(model: model)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, dark ? .dark : .light)
                // Use the same self-sizing host as a real menu window, not ImageRenderer.
                let panelURL = directory.appendingPathComponent("menu-panel-\(scenario.rawValue)-\(name).png")
                try snapshotPanel(panel, to: panelURL) { view in
                    if scenario == .mixed { try verifyDisclosures(in: view) }
                    if !dark && scenario == .alerts {
                        try verifyMarkAllRead(in: view, model: model, tasks: tasks, now: now)
                    }
                }
                if scenario == .unread {
                    // Without a quota card the aggregate must fit beside the unread action.
                    model.liveMetrics.setCodexUsage(nil)
                    model.liveMetrics.setRates(tokensPerSecond: 1234, usdPerSecond: 0)
                    try snapshotPanel(panel, to: directory.appendingPathComponent("menu-rate-only-\(name).png"))
                }
                if scenario == .alerts {
                    try Data(contentsOf: panelURL).write(to: directory.appendingPathComponent("ai-monitor-\(name).png"))
                }
                if scenario == .overflow {
                    for (label, style) in [("overlay", NSScroller.Style.overlay), ("legacy", .legacy)] {
                        try snapshotPanel(panel, to: directory.appendingPathComponent("scrollbar-\(label)-\(name).png"),
                                          scrollerStyle: style)
                    }
                }
            }

            var quiet = session("quiet", "等待模型响应", .codexCLI, .activity, 180)
            quiet.lastActivityAt = now.addingTimeInterval(-65)
            quiet.phase = "思考中"
            quiet.outputRate = nil
            let outputSessions = [tasks[1], quiet, unknown]
            let outputTasks = zip(outputSessions, ["gpt-6.1-sol", "openai/gpt-6-astra-long-model-name", ""]).map {
                AgentTaskRecord(session: $0.0, modelName: $0.1)
            }
            let outputPanel = AgentSessionList(sessions: outputSessions, markRead: { _ in }, tasks: outputTasks)
                .padding(12).frame(width: 340)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
            try snapshotPanel(outputPanel, to: directory.appendingPathComponent("output-rate-\(name).png"))

            let samples = [1, 2, 3, 4, 6, 7].map { count -> (Int, NSImage) in
                var sample = icon
                appearance.performAsCurrentDrawingAppearance {
                    sample = SessionMenuBarRenderer.image(icon: icon, sessions: Array(all.prefix(count)),
                        phase: .pi * 0.75, reduceMotion: false, now: now,
                        textBounds: MenuBarStatusRenderer.textVerticalBounds(in: icon, settings: settings))
                }
                return (count, sample)
            }
            let spacingPreview = VStack(alignment: .leading, spacing: 22) {
                Text("任务点间距 · 呼吸最暗时").font(.headline)
                ForEach(samples, id: \.0) { count, sample in
                    HStack(spacing: 20) {
                        Text("\(count) 个任务").font(.caption).frame(width: 55, alignment: .leading)
                        Image(nsImage: sample).renderingMode(.original)
                    }
                }
            }.padding(20).background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
            let spacingRenderer = ImageRenderer(content: spacingPreview)
            spacingRenderer.scale = 2
            guard let spacingImage = spacingRenderer.nsImage, let spacingTIFF = spacingImage.tiffRepresentation,
                  let spacingBitmap = NSBitmapImageRep(data: spacingTIFF),
                  let spacingPNG = spacingBitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try spacingPNG.write(to: directory.appendingPathComponent("task-dot-spacing-\(name).png"))

            let approvalSamples = [("等待操作 · 黄色", 0.0, false), ("等待操作 · 红色", 0.8, false),
                                   ("减少动态效果", 0.0, true)]
            let inputTask = session("input", "确认需求", .codexCLI, .waitingForInput, 180)
            let approvalImages = approvalSamples.map { label, phase, reduceMotion in
                var sample = icon
                appearance.performAsCurrentDrawingAppearance {
                    sample = SessionMenuBarRenderer.image(icon: icon, sessions: [tasks[0], inputTask],
                        phase: phase, reduceMotion: reduceMotion, now: now,
                        textBounds: MenuBarStatusRenderer.textVerticalBounds(in: icon, settings: settings))
                }
                return (label, sample)
            }
            let approvalPreview = VStack(alignment: .leading, spacing: 22) {
                Text("等待批准 / 输入 · 黄红交替").font(.headline)
                ForEach(approvalImages, id: \.0) { label, sample in
                    HStack(spacing: 20) {
                        Text(label).font(.caption).frame(width: 120, alignment: .leading)
                        Image(nsImage: sample).renderingMode(.original)
                    }
                }
            }.padding(20).background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
            let approvalRenderer = ImageRenderer(content: approvalPreview)
            approvalRenderer.scale = 2
            guard let image = approvalRenderer.nsImage, let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: directory.appendingPathComponent("approval-dot-\(name).png"))

            let reminderSamples = [("前台 · 亮", 0.1, true, false), ("前台 · 暗", 0.5, true, false),
                                   ("后台 · 保留", 0.5, false, false), ("减少动态效果", 0.5, true, true)]
            let reminderImages = reminderSamples.map { label, elapsed, viewed, reduceMotion in
                var sample = icon
                appearance.performAsCurrentDrawingAppearance {
                    sample = SessionMenuBarRenderer.image(icon: icon, sessions: [tasks[2], tasks[3]],
                        phase: 0, reduceMotion: reduceMotion, now: now.addingTimeInterval(elapsed),
                        textBounds: MenuBarStatusRenderer.textVerticalBounds(in: icon, settings: settings),
                        reminderFlashingSince: viewed ? [tasks[2].id: now, tasks[3].id: now] : [:])
                }
                return (label, sample)
            }
            let reminderPreview = VStack(alignment: .leading, spacing: 22) {
                Text("完成 / 失败提醒 · 前台闪烁 3 秒后消失").font(.headline)
                ForEach(reminderImages, id: \.0) { label, sample in
                    HStack(spacing: 20) {
                        Text(label).font(.caption).frame(width: 120, alignment: .leading)
                        Image(nsImage: sample).renderingMode(.original)
                    }
                }
            }.padding(20).background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
            let reminderRenderer = ImageRenderer(content: reminderPreview)
            reminderRenderer.scale = 2
            guard let image = reminderRenderer.nsImage, let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: directory.appendingPathComponent("reminder-dot-\(name).png"))
        }
    }

    /// The mixed preview has two active tasks followed by recent results and their details.
    private static func verifyDisclosures(in view: NSView) throws {
        guard let window = view.window, let scroll = descendants(NSScrollView.self, in: view).first,
              let list = descendants(MenuBarScrollContentProbe.View.self, in: view).first else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let initialFrame = window.frame
        let initialSize = list.bounds.size
        let initialOffset = scroll.contentView.bounds.origin
        func toggle(_ index: Int, x: CGFloat, expanding: Bool) throws {
            let rows = descendants(MenuBarDisclosureProbe.View.self, in: view)
                .map { $0.convert($0.bounds, to: nil) }.sorted { $0.midY > $1.midY }
            guard rows.indices.contains(index), rows[index].width == initialSize.width else {
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            let row = rows[index]
            let previous = list.bounds.height
            try click(in: window, at: NSPoint(x: row.minX + x, y: row.midY))
            // The window and list must change together, even across the scrolling threshold.
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            guard list.bounds.width == initialSize.width, window.frame.maxY == initialFrame.maxY,
                  expanding ? list.bounds.height > previous : list.bounds.height < previous else {
                throw CocoaError(.validationMissingMandatoryProperty)
            }
        }
        try toggle(0, x: 34, expanding: true)    // 详情
        try toggle(0, x: 150, expanding: false)  // blank space
        try toggle(1, x: 305, expanding: true)   // tok/s
        try toggle(1, x: 14, expanding: false)   // chevron
        try toggle(2, x: 34, expanding: true)    // 最近结束
        try toggle(3, x: 34, expanding: true)
        try toggle(3, x: 305, expanding: false)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 80))
        scroll.reflectScrolledClipView(scroll.contentView)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        guard scroll.contentView.bounds.origin != initialOffset else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try toggle(2, x: 305, expanding: false)
        guard scroll.contentView.bounds.origin == initialOffset else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        try toggle(2, x: 5, expanding: true)
        try toggle(2, x: 150, expanding: false)
        guard window.frame == initialFrame, list.bounds.size == initialSize else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        print("Disclosures: full rows toggle independently and restore the original panel geometry")
    }

    /// Click only in the isolated preview window. No events are posted to the user's desktop.
    private static func click(in window: NSWindow, at point: NSPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let click = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else {
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            window.sendEvent(click)
        }
    }

    private static func verifyMarkAllRead(in view: NSView, model: AppModel, tasks: [AgentSession], now: Date) throws {
        guard let window = view.window else { throw CocoaError(.validationMissingMandatoryProperty) }
        try click(in: window, at: NSPoint(x: view.bounds.width - 45, y: view.bounds.height - 23))
        let deadline = Date().addingTimeInterval(2)
        while model.liveMetrics.agentSessions.contains(where: \.unread) && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let updated = model.liveMetrics.agentSessions
        let remaining = updated.filter { $0.showsMenuBarDot(at: now) }
        let activeIDs = Set(tasks.filter { !$0.state.isTerminal }.map(\.id))
        guard updated.count == tasks.count, !updated.contains(where: \.unread),
              Set(remaining.map(\.id)) == activeIDs,
              model.taskMonitor.sessions == updated,
              !model.taskMonitor.tasks.contains(where: { $0.session.unread }) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        print("Mark all read: both results cleared, running and waiting cards preserved")
    }

    private static func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        if let match = view as? T { return [match] }
        return view.subviews.flatMap { descendants(type, in: $0) }
    }

    private static func snapshotPanel<V: View>(_ content: V, to url: URL,
                                               scrollerStyle: NSScroller.Style? = nil,
                                               check: ((NSView) throws -> Void)? = nil) throws {
        let hosting = NSHostingView(rootView: content)
        // Regression check: a menu asks for the intrinsic size without a height proposal.
        let initial = hosting.fittingSize
        guard initial.height >= 240 else { throw CocoaError(.validationMissingMandatoryProperty) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: initial),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -10_000, y: 0))
        window.orderBack(nil)
        defer { window.close() }
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            window.setContentSize(hosting.fittingSize)
        }
        hosting.layoutSubtreeIfNeeded()
        if let style = scrollerStyle {
            guard let scroll = descendants(NSScrollView.self, in: hosting).first,
                  let contentProbe = descendants(MenuBarScrollContentProbe.View.self, in: hosting).first else {
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            scroll.scrollerStyle = style
            scroll.autohidesScrollers = false
            scroll.hasVerticalScroller = true
            scroll.tile()
            hosting.layoutSubtreeIfNeeded()
            scroll.flashScrollers()
            guard let scroller = scroll.verticalScroller else { throw CocoaError(.validationMissingMandatoryProperty) }
            let contentBounds = contentProbe.convert(contentProbe.bounds, to: scroll)
            let trackBounds = scroller.convert(scroller.bounds, to: scroll)
            let clearance = trackBounds.minX - contentBounds.maxX
            print("Scroller \(style.rawValue): contentRight=\(contentBounds.maxX), trackLeft=\(trackBounds.minX), clearance=\(clearance)")
            guard clearance >= 4 else { throw CocoaError(.validationMissingMandatoryProperty) }
        }
        guard hosting.fittingSize.height > 120, hosting.fittingSize.height < 720,
              let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
        try check?(hosting)
    }

}

struct MenuBarDisclosureProbe: NSViewRepresentable {
    final class View: NSView {}
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {}
}

struct MenuBarScrollContentProbe: NSViewRepresentable {
    final class View: NSView {}
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {}
}
#endif
