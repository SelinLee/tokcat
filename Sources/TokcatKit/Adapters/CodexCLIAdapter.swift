import Foundation

/// Incrementally reads local Codex CLI and desktop rollout logs. The initial
/// directory listing establishes a baseline. A file first discovered later
/// may already contain a complete turn by the time the listing cache expires.
public final class CodexCLIAdapter: AgentAdapter {
    public let source: AgentSource = .codexCLI

    private let sessionsDirectory: URL
    private var pricingTable: PricingTable
    private let reader: JSONLOffsetReader
    private let configFileURL: URL
    private let fileManager: FileManager
    private var parsers: [String: CodexRolloutUsage] = [:]
    private var monitoringSince: Date?
    private var resuming = false
    private lazy var config = CodexConfigSnapshot.load(configFileURL: configFileURL, fileManager: fileManager)

    public init(
        sessionsDirectory: URL = CodexCLIAdapter.defaultSessionsDirectory,
        pricingTable: PricingTable = .catalogDefault,
        fileManager: FileManager = .default,
        initialOffsets: [String: UInt64] = [:],
        configFileURL: URL = CodexCLIAdapter.defaultConfigFileURL
    ) {
        self.sessionsDirectory = sessionsDirectory
        self.pricingTable = pricingTable
        self.fileManager = fileManager
        self.configFileURL = configFileURL
        self.reader = JSONLOffsetReader(
            initialOffsets: initialOffsets,
            fileManager: fileManager,
            bootstrapUnknownFilesAtEnd: true
        )
    }

    public var currentOffsets: [String: UInt64] { reader.currentOffsets }

    public func drainDirtyOffsets() -> [String: UInt64] {
        reader.drainDirtyOffsets()
    }

    public static var defaultSessionsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions", isDirectory: true)
    }

    public static var defaultConfigFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/config.toml", isDirectory: false)
    }

    public func updatePricingTable(_ table: PricingTable) {
        pricingTable = table
    }

    public func monitoringDidResume() {
        // Enabling a previously disabled reader should not import the disabled
        // interval. A normal app restart still honors durable offsets.
        resuming = true
        monitoringSince = nil
        parsers.removeAll()
        reader.invalidateFileListCache()
    }

    public func pollNewEvents() -> [TokenEvent] {
        pollNewEvents(now: Date())
    }

    func pollNewEvents(now: Date) -> [TokenEvent] {
        let start = monitoringSince
        // Some rollouts report whole seconds, including immediately after launch.
        if start == nil { monitoringSince = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970)) }
        defer { resuming = false }

        var events: [TokenEvent] = []
        var seen = Set<String>()
        for info in reader.liveFileInfos(under: sessionsDirectory, now: now) {
            let path = info.path
            let saved = reader.readOffsets[path]
            if resuming || (saved == nil && start == nil) {
                reader.markOffset(path, info.size)
                continue
            }
            guard let size = reader.fileSize(at: path), size != saved else { continue }
            if size == 0 {
                parsers.removeValue(forKey: path)
                reader.markOffset(path, 0)
                continue
            }
            let offset = saved ?? 0
            let truncated = offset > size
            let resume = truncated ? 0 : offset
            let current = truncated ? nil : parsers[path]
            var parser = current ?? CodexRolloutUsage()
            var samples: [CodexRolloutUsage.Sample] = []
            do {
                // A single pass hydrates context from the committed prefix on
                // restart, then reads the tail. Later polls seek directly to it.
                let end = try JSONLStream.scan(info.url, from: current == nil ? 0 : resume, to: size) { data, cursor in
                    guard let sample = parser.consume(data, emit: cursor > resume) else { return }
                    if saved == nil, let start {
                        // Import only new usage from a moved or restored file.
                        // An undated row can establish a baseline, not a new charge.
                        guard let stamp = sample.timestamp, stamp >= start else { return }
                    }
                    samples.append(sample)
                }
                // If the startup cursor was inside an unfinished JSON line, keep
                // the old cursor until the rest arrives, then parse it from byte 0.
                guard truncated || end >= resume else { continue }
                parsers[path] = parser
                if end > 0 || truncated { reader.markOffset(path, end) }
            } catch {
                // A disappearing or unreadable file must not advance either cursor.
                continue
            }

            for sample in samples {
                if let id = sample.logEventID, !seen.insert(id).inserted { continue }
                let model = sample.model ?? config.defaultModel ?? "codex"
                let providerID = sample.providerID ?? config.defaultProviderId
                let provider = providerID.map { config.displayName(forProviderId: $0) }
                let cost = pricingTable.cost(
                    model: model, provider: provider, inputTokens: sample.input,
                    outputTokens: sample.output, cacheWriteTokens: 0, cacheReadTokens: sample.cached
                )
                var event = TokenEvent(
                    timestamp: sample.timestamp ?? now, source: source, model: model,
                    projectPath: sample.project, provider: provider, providerId: providerID,
                    inputTokens: sample.input, outputTokens: sample.output, cacheReadTokens: sample.cached,
                    cacheWriteTokens: 0, costUSD: cost, latencyMs: sample.latencyMs
                )
                event.logEventID = sample.logEventID
                events.append(event)
            }
        }
        return events.sorted { $0.timestamp < $1.timestamp }
    }
}
