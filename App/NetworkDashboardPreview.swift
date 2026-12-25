#if DEBUG
import AppKit
import SwiftUI
import TokcatKit

@MainActor
enum NetworkDashboardPreview {
    static func render(to output: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let suite = "tokcat.network-preview.\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let store = AppSettingsStore(defaults: defaults)
        var settings = AppSettings.default
        settings.enabledAgentSources = []
        settings.menuBarShowCatIcon = false
        settings.menuBarMetricColumns = [.init(top: .codexWeekly, bottom: .tokenRate), .init(top: .networkUpload, bottom: .networkDownload)]
        store.save(settings)
        let monitor = AgentSessionMonitor(codexDirectory: directory, supportDirectory: directory, recentRoots: [],
            workBuddyDatabase: nil, workBuddyAIDatabase: nil, deepSeekHarnessDirectories: [])
        let model = AppModel(settingsStore: store, usageStoreURL: directory.appendingPathComponent("test.sqlite"), sessionMonitor: monitor)
        let holder = MainTabHolder(tab: .network)
        holder.isWindowVisible = true

        func capture(_ name: String, width: CGFloat = 1180, height: CGFloat = 780, dark: Bool = false) throws {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let content = MainView(model: model, tabHolder: holder)
                .frame(width: width, height: height).environment(\.colorScheme, dark ? .dark : .light)
            let hosting = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            window.isReleasedWhenClosed = false
            window.display()
            defer { window.close() }
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            hosting.displayIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: output.appendingPathComponent("network-\(name).png"))
        }

        model.applicationTraffic.usePreview(nil)
        try capture("waiting", width: 900, height: 620)
        let apps = ["Google Chrome", "Google Chrome", "WeChat", "Safari", "Claude", "ChatGPT", "Telegram", "Lark"]
        let sampleReport = """
        ,bytes_in,bytes_out,
        Chrome Helper.1,1520000,53000,
        Chrome.2,72000,21000,
        WeChat.3,680000,113500,
        Safari.4,501000,25000,
        Claude.5,242000,52000,
        ChatGPT.6,175000,42000,
        Telegram.7,109200,16600,
        Lark.8,14500,67500,
        nsurlsessiond.9,9100,2400,
        """
        model.applicationTraffic.usePreview(ApplicationTraffic(report: sampleReport, elapsed: 1) { pid in
            guard apps.indices.contains(Int(pid) - 1) else { return nil }
            return "/Applications/\(apps[Int(pid) - 1]).app/Contents/MacOS/application"
        })
        let now = Date()
        let sessions = (0..<4).map { i -> AgentSession in
            var session = AgentSession(event: .init(sessionID: "preview-\(i)", source: .codexCLI, timestamp: now, kind: .started))
            if i == 3 { session.state = .waitingForInput }
            return session
        }
        model.taskMonitor.update(sessions: sessions, tasks: [], enabled: [.codexCLI])
        for i in 0...60 {
            let t = Double(i)
            let end = now.addingTimeInterval(t - 60)
            let down = (3.4 + 1.3 * sin(t * 0.43) + sin(t * 0.91) + 0.6 * cos(t * 0.18) + (i > 32 && i < 48 ? 2.5 : 0)) * 1_048_576
            let up = (0.9 + 0.4 * cos(t * 0.47) + 0.28 * sin(t * 0.83) + (i > 16 && i < 24 ? 0.65 : 0)) * 1_048_576
            model.networkTraffic.record(.init(end: end, duration: 1, received: down, sent: up,
                                               downloadRate: down, uploadRate: up), at: end)
        }
        let latest = model.networkTraffic.history.latest!
        model.liveMetrics.setSystemMetrics(SystemMetrics(cpuPercent: 31, gpuPercent: 16,
            memoryUsedBytes: 10, memoryTotalBytes: 16, networkInBytesPerSecond: latest.downloadRate,
            networkOutBytesPerSecond: latest.uploadRate))
        model.liveMetrics.setRates(tokensPerSecond: 35.8, usdPerSecond: 0.001)
        model.liveMetrics.setCodexUsage(.init(weekly: .init(kind: .weekly, usedPercent: 17, windowSeconds: 604800, resetAfterSeconds: 0), fetchedAt: now))
        try capture("light")
        try capture("dark", dark: true)
        try capture("narrow", width: 900, height: 620)
        holder.tab = .settings
        try capture("settings")
        try capture("settings-narrow", width: 900, height: 620)

        // With both menu surfaces disabled, only the visible dashboard should
        // own a network timer. No agents, background scans or global hooks.
        settings.showNetwork = false
        settings.menuBarMetricColumns = []
        settings.menuBarRefreshIntervalSeconds = 0.5
        store.save(settings)
        let isolated = AppModel(settingsStore: store, usageStoreURL: directory.appendingPathComponent("check.sqlite"),
                                sessionMonitor: monitor)
        let tabs = MainTabHolder(tab: .network)
        tabs.isWindowVisible = true
        let host = NSHostingView(rootView: MainView(model: isolated, tabHolder: tabs))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.display()
        defer { window.close() }
        defer { isolated.applicationTraffic.stop() }
        func waitForApplications() throws {
            let deadline = Date().addingTimeInterval(5)
            while isolated.applicationTraffic.snapshot == nil && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            guard let frame = isolated.applicationTraffic.snapshot, !isolated.applicationTraffic.failed
            else { throw CocoaError(.fileReadUnknown) }
            for filter in ApplicationTraffic.Filter.allCases {
                let rows = frame.ranking(filter)
                guard rows.isEmpty || abs(rows.reduce(0) { $0 + $1.share } - 1) < 0.000001 else {
                    throw CocoaError(.coderInvalidValue)
                }
            }
        }
        try waitForApplications()
        guard let sample = isolated.networkTraffic.history.latest,
              isolated.systemMetrics.networkInBytesPerSecond == sample.downloadRate,
              isolated.systemMetrics.networkOutBytesPerSecond == sample.uploadRate else { throw CocoaError(.coderInvalidValue) }
        tabs.tab = .settings
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        guard !isolated.applicationTraffic.isRunning else { throw CocoaError(.coderInvalidValue) }
        let paused = isolated.networkTraffic.history.lastUpdate
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        guard isolated.networkTraffic.history.lastUpdate == paused else { throw CocoaError(.coderInvalidValue) }
        tabs.tab = .network
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        try waitForApplications()
        isolated.applicationTraffic.start(.loopback)
        try waitForApplications()
        guard let resumed = isolated.networkTraffic.history.latest, resumed.end > sample.end,
              resumed.start > sample.end else { throw CocoaError(.coderInvalidValue) }
        tabs.isWindowVisible = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard !isolated.applicationTraffic.isRunning else { throw CocoaError(.coderInvalidValue) }
        print("Per-app external and loopback traffic, shares, menu consistency, pause and resume passed.")
    }
}
#endif
