import Foundation

/// Parses Claude Code's local session logs under `~/.claude/projects/*/*.jsonl`
/// into `TokenEvent`s. Each call to `pollNewEvents()` reads only what has been
/// appended since the previous call, so it's safe to poll on a timer.
public final class ClaudeCodeAdapter: AgentAdapter {
    public let source: AgentSource = .claudeCode

    private let projectsDirectory: URL
    private var pricingTable: PricingTable
    private let reader: JSONLOffsetReader
    private var lastUserTimestamp: [String: Date] = [:]

    public init(
        projectsDirectory: URL = ClaudeCodeAdapter.defaultProjectsDirectory,
        pricingTable: PricingTable = .catalogDefault,
        fileManager: FileManager = .default,
        initialOffsets: [String: UInt64] = [:]
    ) {
        self.projectsDirectory = projectsDirectory
        self.pricingTable = pricingTable
        self.reader = JSONLOffsetReader(initialOffsets: initialOffsets, fileManager: fileManager)
    }

    public var currentOffsets: [String: UInt64] { reader.currentOffsets }

    public func drainDirtyOffsets() -> [String: UInt64] {
        reader.drainDirtyOffsets()
    }

    public static var defaultProjectsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true)
    }

    public func updatePricingTable(_ table: PricingTable) {
        pricingTable = table
    }

    public func pollNewEvents() -> [TokenEvent] {
        // Full catalog (cached) + size skip: Claude imports history on first sight.
        let candidates = reader.candidateFileInfos(under: projectsDirectory, recursive: true)
        var events: [TokenEvent] = []
        var responses: [String: Int] = [:]
        for info in candidates {
            let records = reader.readNewCompleteRecords(from: info.url, path: info.path) { data -> ClaudeLogRecord? in
                guard let record = try? Self.decoder.decode(ClaudeLogRecord.self, from: data),
                      record.type == "user" || (record.type == "assistant" && record.message?.usage != nil)
                else { return nil }
                return record
            }
            guard !records.isEmpty else { continue }
            let sessionId = info.url.deletingPathExtension().lastPathComponent
            for record in records {
                guard let event = process(record: record, sessionId: sessionId) else { continue }
                if let id = event.normalizedRequestId {
                    let key = event.model + "\u{0}" + id
                    if let index = responses[key] {
                        events[index] = events[index].mergingClaudeUsage(event, pricing: pricingTable)
                        continue
                    }
                    responses[key] = events.count
                }
                events.append(event)
            }
        }
        return events.sorted { $0.timestamp < $1.timestamp }
    }

    private func process(record: ClaudeLogRecord, sessionId: String) -> TokenEvent? {
        guard let timestamp = record.date else { return nil }

        if record.type == "user" {
            lastUserTimestamp[sessionId] = timestamp
            return nil
        }

        guard record.type == "assistant",
              let message = record.message,
              let usage = message.usage,
              let model = message.model
        else {
            return nil
        }

        let inputTokens = usage.input_tokens ?? 0
        let outputTokens = usage.output_tokens ?? 0
        let cacheWriteTokens = usage.cache_creation_input_tokens ?? 0
        let cacheReadTokens = usage.cache_read_input_tokens ?? 0
        guard inputTokens >= 0, outputTokens >= 0, cacheWriteTokens >= 0, cacheReadTokens >= 0,
              outputTokens <= Int.max - inputTokens,
              cacheWriteTokens <= Int.max - inputTokens - outputTokens,
              cacheReadTokens <= Int.max - inputTokens - outputTokens - cacheWriteTokens,
              inputTokens + outputTokens + cacheWriteTokens + cacheReadTokens > 0 else { return nil }

        let costUSD = pricingTable.cost(
            model: model,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cacheWriteTokens: cacheWriteTokens,
            cacheReadTokens: cacheReadTokens
        )

        var latencyMs: Double?
        if let userTimestamp = lastUserTimestamp.removeValue(forKey: sessionId) {
            latencyMs = timestamp.timeIntervalSince(userTimestamp) * 1000
        }

        return TokenEvent(
            timestamp: timestamp,
            source: .claudeCode,
            model: model,
            projectPath: record.cwd,
            requestId: message.id ?? record.uuid,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cacheReadTokens: cacheReadTokens,
            cacheWriteTokens: cacheWriteTokens,
            costUSD: costUSD,
            costIsEstimated: true,
            latencyMs: latencyMs,
            dataOrigin: .agent
        )
    }

    private static let decoder = JSONDecoder()
}

extension TokenEvent {
    /// Claude repeats cumulative fields across content blocks. A later block
    /// can omit input/cache or report zero while the response is streaming.
    func mergingClaudeUsage(_ next: TokenEvent, pricing: PricingTable) -> TokenEvent {
        var result = self
        // Anchor a streamed response to its earliest usage report, even when a
        // copied log or a late block is imported in a later calendar period.
        result.timestamp = min(timestamp, next.timestamp)
        result.inputTokens = max(inputTokens, next.inputTokens)
        result.outputTokens = max(outputTokens, next.outputTokens)
        result.cacheReadTokens = max(cacheReadTokens, next.cacheReadTokens)
        result.cacheWriteTokens = max(cacheWriteTokens, next.cacheWriteTokens)
        result.projectPath = projectPath ?? next.projectPath
        result.provider = provider ?? next.provider
        result.providerId = providerId ?? next.providerId
        result.latencyMs = latencyMs ?? next.latencyMs
        if !next.costIsEstimated {
            result.costUSD = next.costUSD
            result.costIsEstimated = false
        } else if result.costIsEstimated && (result.inputTokens != inputTokens || result.outputTokens != outputTokens
                || result.cacheReadTokens != cacheReadTokens || result.cacheWriteTokens != cacheWriteTokens
                || result.provider != provider || result.providerId != providerId) {
            result.costUSD = pricing.estimatedCost(for: result)
        }
        return result
    }
}

private struct ClaudeLogRecord: Decodable {
    let cwd: String?
    let uuid: String?
    let type: String?
    let timestamp: String?
    let message: ClaudeLogMessage?

    var date: Date? { AgentDateParsing.parseISO8601(timestamp) }
}

private struct ClaudeLogMessage: Decodable {
    let id: String?
    let model: String?
    let usage: ClaudeLogUsage?
}

private struct ClaudeLogUsage: Decodable {
    let input_tokens: Int?
    let output_tokens: Int?
    let cache_creation_input_tokens: Int?
    let cache_read_input_tokens: Int?
}
