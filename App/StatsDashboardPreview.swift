#if DEBUG
import AppKit
import os
import SwiftUI
import TokcatKit

/// Isolated synthetic-data preview and navigation regression check; never starts monitors.
@MainActor
enum StatsDashboardPreview {
    static func render(to output: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "tokcat.usage-preview.\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let settingsStore = AppSettingsStore(defaults: defaults)
        var settings = AppSettings.default; settings.enabledAgentSources = []; settingsStore.save(settings)
        let database = directory.appendingPathComponent("usage.sqlite")
        let store = try UsageStore(fileURL: database)
        let today = Calendar.current.startOfDay(for: Date())
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        var logs = Data()
        var cumulative = 0
        for offset in stride(from: 14, through: 0, by: -1) {
            let day = Calendar.current.date(byAdding: .day, value: -offset, to: today)!
            let firstHour = offset == 0 ? min(8, Calendar.current.component(.hour, from: Date())) : 8
            for hour in firstHour...18 {
                let multiplier = (offset * 3 + hour) % 7 + 2
                let count = multiplier * 7_000
                cumulative += count
                let date = day.addingTimeInterval(Double(hour) * 3_600)
                if date > Date() { continue }
                for (index, provider) in ["OpenAI", "Anthropic", "botcf"].enumerated() {
                    try store.appendTokenEvent(.init(timestamp: date, source: index == 1 ? .claudeCode : .codexCLI,
                        model: index == 1 ? "claude-sonnet" : "gpt-6",
                        projectPath: ["/Projects/网站重构", "/Projects/日报整理", nil][index], provider: provider,
                        inputTokens: multiplier * 400, outputTokens: multiplier * 200,
                        cacheReadTokens: count, cacheWriteTokens: index == 1 ? multiplier * 100 : 0,
                        costUSD: Double(multiplier) * [0.024, 0.016, 0.007][index], latencyMs: Double(multiplier * (index + 2)) * 1_000))
                }
                let primary: [String: Any] = ["used_percent": (hour - firstHour) * 3, "window_minutes": 300,
                    "resets_at": day.addingTimeInterval(86_400).timeIntervalSince1970]
                let secondary: [String: Any] = ["used_percent": hour - firstHour, "window_minutes": 10_080,
                    "resets_at": day.addingTimeInterval(7 * 86_400).timeIntervalSince1970]
                let totals = ["input_tokens": cumulative, "cached_input_tokens": cumulative / 2, "output_tokens": cumulative / 10]
                let payload: [String: Any] = ["type": "token_count", "info": ["total_token_usage": totals],
                    "rate_limits": ["plan_type": "pro", "primary": primary, "secondary": secondary]]
                let row: [String: Any] = ["type": "event_msg", "timestamp": ISO8601DateFormatter().string(from: date), "payload": payload]
                let modelName = ["gpt-6.1-sol", "gpt-6-sol", "gpt-5.6-sol"][(hour + offset) % 3]
                logs.append(try JSONSerialization.data(withJSONObject: ["type": "turn_context", "payload": ["model": modelName]])); logs.append(10)
                logs.append(try JSONSerialization.data(withJSONObject: row)); logs.append(10)
            }
        }
        try logs.write(to: directory.appendingPathComponent("quota.jsonl"))
        let monitor = AgentSessionMonitor(codexDirectory: directory, supportDirectory: directory, recentRoots: [],
            workBuddyDatabase: nil, workBuddyAIDatabase: nil, deepSeekHarnessDirectories: [])
        let model = AppModel(settingsStore: settingsStore, usageStoreURL: database, sessionMonitor: monitor)
        let timed = ["/Projects/网站重构", "/Projects/日报整理"].enumerated().map { index, path in
            let id = "preview-\(index)"
            let start = yesterday.addingTimeInterval(9 * 3600)
            var task = AgentSession(event: .init(sessionID: id, source: .codexCLI,
                timestamp: start, kind: .started, projectPath: path))
            task.apply(.init(sessionID: id, source: .codexCLI,
                timestamp: start.addingTimeInterval(Double(2000 - index * 850)), kind: .completed))
            return AgentTaskRecord(session: task)
        }
        model.taskMonitor.update(sessions: [], tasks: timed, enabled: [.codexCLI])
        let dashboard = model.usageDashboard
        func settle(_ store: UsageDashboardStore) throws {
            let deadline = Date().addingTimeInterval(8)
            while store.isLoading && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            guard !store.isLoading else { throw CocoaError(.coderInvalidValue) }
        }
        dashboard.show(period: .day, groupBy: .provider, date: today)
        try settle(dashboard)
        guard let todaysTokens = dashboard.snapshot?.totalTokens, todaysTokens > 0 else { throw CocoaError(.coderInvalidValue) }
        dashboard.show(period: .day, groupBy: .provider, date: yesterday)
        try settle(dashboard)
        guard dashboard.snapshot?.interval.start == yesterday else { throw CocoaError(.coderInvalidValue) }
        // Start an uncached job, then hit the cached day before it can publish.
        dashboard.show(period: .month, groupBy: .provider, date: today)
        dashboard.show(period: .day, groupBy: .provider, date: today)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard dashboard.snapshot?.period == .day, dashboard.snapshot?.totalTokens == todaysTokens,
              !dashboard.isLoading else { throw CocoaError(.coderInvalidValue) }
        try checkDashboardRefresh(today: today, yesterday: yesterday, settle: settle)
        for (name, width, height, dark) in [("light", 1180.0, 1180.0, false), ("dark", 1180.0, 1180.0, true), ("narrow", 900.0, 780.0, false), ("projects", 1100.0, 1500.0, false)] {
            let quota = UsageQuotaStore(directories: [directory])
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            // Always exercise a completed day, even if the preview runs just
            // after midnight. The narrow view covers the current partial day.
            let date = name == "narrow" ? today : yesterday
            let content = HStack(spacing: 0) {
                MainSidebar(selection: .constant(.stats), model: model).frame(width: MainSidebar.width(for: width))
                Divider()
                StatsDashboardView(model: model, groupBy: name == "projects" ? .project : .provider,
                                   metric: name == "projects" ? .cost : .speed, date: date, quotaStore: quota)
            }.frame(width: width, height: height).environment(\.colorScheme, dark ? .dark : .light)
            let hosting = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting; window.isReleasedWhenClosed = false; window.display()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.7))
            try settle(dashboard)
            guard !quota.days.isEmpty, dashboard.snapshot?.interval.start == date,
                  name == "narrow" || quota.days.contains(where: { $0.day == date && $0.tokens.total > 0 })
            else { throw CocoaError(.fileReadCorruptFile) }
            hosting.displayIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: output.appendingPathComponent("usage-\(name).png"))
            window.close()
        }
        print("Usage navigation, memo race, visibility, retry, coalescing, and four layout previews passed.")
    }

    private static func checkDashboardRefresh(today: Date, yesterday: Date,
                                               settle: (UsageDashboardStore) throws -> Void) throws {
        let calls = OSAllocatedUnfairLock(initialState: [DateInterval]())
        let fail = OSAllocatedUnfairLock(initialState: false)
        let dashboard = UsageDashboardStore(pricing: .catalogDefault) { interval in
            calls.withLock { $0.append(interval) }
            if fail.withLock({ $0 }) { throw CocoaError(.fileReadUnknown) }
            return [TokenEvent(timestamp: interval.start, source: .claudeCode, model: "test",
                               inputTokens: 20, outputTokens: 3, costUSD: 0.1)]
        }
        func require(_ valid: Bool) throws {
            if !valid { throw CocoaError(.coderInvalidValue) }
        }
        for _ in 0..<3 { dashboard.show(period: .day, groupBy: .provider, date: today) }
        try settle(dashboard)
        dashboard.show(period: .day, groupBy: .project, date: today)
        try settle(dashboard)
        try require(calls.withLock { $0 } == [UsagePeriod.day.dateInterval(containing: today)])
        try require(dashboard.snapshot?.groupBy == .project && dashboard.snapshot?.totalTokens == 23)
        dashboard.hide()
        dashboard.invalidate()
        try require(!dashboard.isLoading && calls.withLock { $0.count } == 1)
        fail.withLock { $0 = true }
        dashboard.show(period: .day, groupBy: .project, date: today)
        try settle(dashboard)
        try require(dashboard.error != nil && dashboard.snapshot?.totalTokens == 23)
        dashboard.show(period: .day, groupBy: .project, date: yesterday)
        try settle(dashboard)
        try require(dashboard.error != nil && dashboard.snapshot == nil)
        fail.withLock { $0 = false }
        dashboard.invalidate()
        try settle(dashboard)
        try require(dashboard.error == nil && dashboard.snapshot?.interval.start == yesterday)
        dashboard.show(period: .month, groupBy: .provider, date: today)
        dashboard.hide()
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        try require(!dashboard.isLoading && dashboard.snapshot == nil)

        // Invalidate before the first task can publish. Several writes must
        // trigger one follow-up, without briefly showing the stale revision.
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let refreshed = UsageDashboardStore(pricing: .catalogDefault) { interval in
            let index = reads.withLock { count in count += 1; return count }
            return [TokenEvent(timestamp: interval.start, source: .codexCLI, model: "revision",
                               inputTokens: index, outputTokens: 0, costUSD: 0)]
        }
        var delivered: [Int] = []
        let subscription = refreshed.$snapshot.compactMap { $0?.totalTokens }.sink { delivered.append($0) }
        defer { subscription.cancel() }
        refreshed.show(period: .day, groupBy: .agent, date: today)
        for _ in 0..<4 { refreshed.invalidate() }
        try settle(refreshed)
        try require(reads.withLock { $0 } == 2 && delivered == [2])
    }
}
#endif
