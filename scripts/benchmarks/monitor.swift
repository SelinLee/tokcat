// Synthetic fixtures only. Do not read the user's usage database or transcripts.
import Darwin
import Foundation
import TokcatKit

let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("tokcat-bench-" + UUID().uuidString)
try fm.createDirectory(at: base, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: base) }
let now = Date()
let pricing = PricingTable.catalogDefault
let singlePass = CommandLine.arguments.dropFirst().contains("--once")

func measure(_ label: String, runs: Int = 9, _ work: (Int) throws -> Void) rethrows {
    let count = singlePass ? 1 : runs
    var elapsed: [Double] = [], cpu: [Double] = []
    for i in 0..<count {
        let start = ProcessInfo.processInfo.systemUptime
        let used = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        try work(i)
        cpu.append(Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - used) / 1_000_000)
        elapsed.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
    }
    print(label, String(format: "%.3f ms wall / %.3f ms CPU (median of %d)",
                        elapsed.sorted()[count / 2], cpu.sorted()[count / 2], count))
}

func benchmarkLogs() throws {
    let projects = base.appendingPathComponent("projects")
    let count = 2_000
    let stamp = ISO8601DateFormatter().string(from: now)
    func line(_ index: Int) -> Data {
        let record = #"{"timestamp":"\#(stamp)","type":"assistant","message":{"id":"msg_\#(index)","model":"claude-sonnet-4","usage":{"input_tokens":10,"output_tokens":2}}}"#
        return Data((record + "\n").utf8)
    }
    var files: [URL] = []
    for i in 0..<count {
        let folder = projects.appendingPathComponent("workspace-\(i / 100)")
        if i % 100 == 0 { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let url = folder.appendingPathComponent("session-\(i).jsonl")
        try line(i).write(to: url)
        if i > 4 {
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-86_400 * 8)], ofItemAtPath: url.path)
        }
        files.append(url)
    }
    let adapter = ClaudeCodeAdapter(projectsDirectory: projects, pricingTable: pricing)
    measure("Claude initial import (\(count) logs)", runs: 1) { _ in
        precondition(adapter.pollNewEvents().count == count)
    }
    measure("Claude idle") { _ in precondition(adapter.pollNewEvents().isEmpty) }
    try measure("Claude append + read") { i in
        let file = try FileHandle(forWritingTo: files[i % 5])
        try file.seekToEnd()
        try file.write(contentsOf: line(count + i))
        try file.close()
        precondition(adapter.pollNewEvents().map(\.requestId) == ["msg_\(count + i)"])
    }
    let offsets = adapter.currentOffsets
    measure("Claude initialize with \(offsets.count) offsets") { _ in
        let restarted = ClaudeCodeAdapter(projectsDirectory: projects, pricingTable: pricing, initialOffsets: offsets)
        precondition(restarted.currentOffsets.count == offsets.count)
    }
}

func benchmarkTasks() throws {
    let support = base.appendingPathComponent("support")
    let inbox = support.appendingPathComponent("session-inbox")
    try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
    var records: [AgentTaskRecord] = []
    for i in 0..<500 {
        let date = now.addingTimeInterval(Double(-i - 1))
        let event = AgentSessionEvent(sessionID: "s-\(i)", source: .claudeCode,
                                      timestamp: date, kind: .started, turnID: "turn")
        var task = AgentTaskRecord(session: AgentSession(event: event, historical: true))
        task.timeline = (0..<60).map { AgentTaskActivity(timestamp: date, label: "progress-\($0)") }
        records.append(task)
    }
    try JSONEncoder().encode(records).write(to: support.appendingPathComponent("agent-task-history.json"))
    let monitor = AgentSessionMonitor(codexDirectory: base.appendingPathComponent("empty"),
        supportDirectory: support, now: now, recentRoots: [], workBuddyDatabase: nil,
        workBuddyAIDatabase: nil, deepSeekHarnessDirectories: nil, claudeSessionsDirectory: nil)
    let enabled: Set<AgentSource> = [.claudeCode]
    precondition(monitor.poll(enabled: enabled, now: now).tasks.count == 500)
    measure("Task monitor idle (500 tasks × 60 activities)") { i in
        precondition(monitor.poll(enabled: enabled, now: now.addingTimeInterval(Double(i))).tasks.count == 500)
    }
    try measure("Task monitor single event + persist") { i in
        let date = now.addingTimeInterval(Double(i + 9))
        let event = AgentSessionEvent(sessionID: "s-0", source: .claudeCode, timestamp: date,
                                      kind: .activity, turnID: "turn", phase: "update-\(i)")
        try JSONEncoder().encode(event).write(to: inbox.appendingPathComponent("event.json"))
        let result = monitor.poll(enabled: enabled, now: date)
        precondition(result.tasks.first?.lastActivityAt == date)
    }
}

func benchmarkAttribution() {
    let observations = (0..<20_000).map { i -> ProviderAttribution.ProxyObservation in
        ProviderAttribution.ProxyObservation(requestId: "req-\(i)", normalizedRequestId: "req-\(i)",
            providerId: "relay", providerDisplayName: "Relay", appType: "codex", source: .codexCLI,
            model: "gpt-5", timestamp: now, inputTokens: i, outputTokens: 10, costUSD: 0.01, costIsEstimated: false)
    }
    let events = (0..<500).map { i -> TokenEvent in
        TokenEvent(rowID: Int64(i), timestamp: now, source: .codexCLI, model: "gpt-5", inputTokens: i * 40,
                   outputTokens: 10, costUSD: 0.02)
    }
    let attribution = ProviderAttribution(proxyObservations: observations)
    measure("Attribution (500 events × 20,000 observations)", runs: 3) { _ in
        let result = attribution.enrichAgentEvents(events)
        precondition(result.changedRowIDs.count == events.count)
        for event in result.events { precondition(event.requestId == "req-\(event.inputTokens)") }
    }
}

func benchmarkStatistics() throws {
    let store = try UsageStore(fileURL: base.appendingPathComponent("usage.sqlite"))
    let date = Date(timeIntervalSince1970: 1_797_000_000)
    let month = UsagePeriod.month.dateInterval(containing: date)
    let models = ["gpt-5.4", "gpt-5", "anthropic/claude-sonnet-5", "claude-opus-4-5",
                  "deepseek-v3", "gemini-2.5-pro", "custom-model"]
    let providers: [String?] = ["botcf_chatgpt", "openrouter", "openai", "anthropic", nil]
    let agents: [AgentSource] = [.claudeCode, .codexCLI, .geminiCLI, .workBuddy]
    let count = 10_000
    var events: [TokenEvent] = []
    for i in 0..<count {
        let instant = month.start.addingTimeInterval(month.duration * Double(i) / Double(count))
        let event = TokenEvent(timestamp: instant, source: agents[i % agents.count], model: models[i % models.count],
                               projectPath: i % 11 == 0 ? nil : "/demo/repo-\(i % 23)",
                               provider: providers[(i / 7) % providers.count], providerId: i % 3 == 0 ? "relay" : nil,
                               inputTokens: 100, outputTokens: i % 200, cacheReadTokens: 1_000,
                               costUSD: Double(i % 77) / 10_000, costIsEstimated: i % 3 != 1,
                               latencyMs: i % 5 == 0 ? nil : Double(i % 3_200))
        events.append(event)
    }
    try store.commit(events: events, offsets: [:])
    for period in UsagePeriod.allCases {
        let interval = period.dateInterval(containing: date)
        let totals = try store.totals(in: interval)
        let rows = try store.loadTokenEvents(from: interval.start, to: interval.end)
        try measure("Load \(period) (\(rows.count) rows)", runs: 5) { _ in
            let loaded = try store.loadTokenEvents(from: interval.start, to: interval.end)
            precondition(loaded.count == rows.count)
        }
        measure("Aggregate \(period) (all groupings)", runs: 3) { _ in
            for group in UsageGroupBy.allCases {
                let value = UsageStats.snapshot(events: rows, period: period, groupBy: group,
                                                pricingTable: pricing, now: date)
                precondition(value.eventCount == rows.count && value.totalTokens == totals.tokens)
                precondition(abs(value.totalCostUSD - totals.cost) < 0.000001)
                precondition(value.series.reduce(0) { $0 + $1.totalTokens } == totals.tokens)
            }
        }
    }
}

func benchmarkQuota() throws {
    let logs = base.appendingPathComponent("quota")
    try fm.createDirectory(at: logs, withIntermediateDirectories: true)
    let url = logs.appendingPathComponent("rollout.jsonl")
    let start = Calendar.current.startOfDay(for: now).addingTimeInterval(3_600)
    let interval = DateInterval(start: start, duration: 600)
    let formatter = ISO8601DateFormatter()
    let reset = Int(start.timeIntervalSince1970) + 604_800
    func row(_ i: Int) -> Data {
        let stamp = formatter.string(from: start.addingTimeInterval(Double(i)))
        let usage = #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"output_tokens":\#(100 * i)}},"rate_limits":{"secondary":{"used_percent":\#(10 + i),"resets_at":\#(reset),"window_minutes":10080}}}}"#
        return Data((usage + "\n").utf8)
    }
    let content = #"{"type":"response_item","payload":{"text":"\#(String(repeating: "x", count: 2_000))"}}"# + "\n"
    var data = row(0)
    data.append(Data(String(repeating: content, count: 8_192).utf8))
    data.append(row(1))
    try data.write(to: url)
    // Support running the benchmark before 01:00 local time as well.
    let reader = CodexQuotaHistoryReader(directories: [logs])
    let window = DateInterval(start: min(now.addingTimeInterval(-1), interval.start), end: interval.end)
    let initial = try reader.read(in: window)
    precondition(initial.first?.tokens.total == 100)
    try measure("Quota append + read (\(data.count) bytes)", runs: 5) { i in
        let file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
        try file.write(contentsOf: row(i + 2))
        try file.close()
        let result = try reader.read(in: window)
        precondition(result.first?.tokens.total == (i + 2) * 100)
    }
}

func benchmarkRepair() throws {
    let store = try UsageStore(fileURL: base.appendingPathComponent("repair.sqlite"))
    let logs = base.appendingPathComponent("rollouts")
    try fm.createDirectory(at: logs, withIntermediateDirectories: true)
    let stamp = ISO8601DateFormatter().string(from: now)
    let body = #"{"timestamp":"\#(stamp)","type":"response_item","payload":{"text":"\#(String(repeating: "x", count: 300))"}}"#
    let usage = #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"output_tokens":10},"last_token_usage":{"output_tokens":10}}}}"#
    let data = Data(String(repeating: body + "\n" + usage + "\n", count: 100).utf8)
    for i in 0..<100 { try data.write(to: logs.appendingPathComponent("rollout-\(i).jsonl")) }
    try measure("Repair without candidates (100 files, \(data.count * 100) bytes)", runs: 3) { _ in
        let result = try CodexHistoryRepair.repair(store: store, pricingTable: pricing, sessionsDirectory: logs,
                                                   configFileURL: base.appendingPathComponent("missing.toml"))
        precondition(result.updatedEvents == 0)
    }
}

let benchmarks: [(String, () throws -> Void)] = [
    ("logs", benchmarkLogs), ("tasks", benchmarkTasks), ("attribution", benchmarkAttribution),
    ("stats", benchmarkStatistics), ("repair", benchmarkRepair), ("quota", benchmarkQuota)
]
let selected = CommandLine.arguments.dropFirst().filter { $0 != "--once" }
for name in selected where !benchmarks.contains(where: { $0.0 == name }) {
    FileHandle.standardError.write(Data("Unknown benchmark \(name). Choose logs, tasks, attribution, stats, repair or quota.\n".utf8))
    exit(2)
}
for (name, run) in benchmarks where selected.isEmpty || selected.contains(name) { try run() }
