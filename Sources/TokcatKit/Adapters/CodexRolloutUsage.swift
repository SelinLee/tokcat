import CryptoKit
import Foundation

/// Parses only the metadata and counters shared by live ingestion and history
/// repair. Feeding the committed prefix restores state without emitting usage.
struct CodexRolloutUsage {
    struct Sample {
        let timestamp: Date?
        let model: String?
        let providerID: String?
        let project: String?
        let input: Int
        let cached: Int
        let output: Int
        let latencyMs: Double?
        let logEventID: String?
    }

    struct Counts {
        var input: Int
        var cached: Int
        var output: Int
        var hasUsage: Bool { input > 0 || cached > 0 || output > 0 }

        init?(_ raw: Any?) {
            guard let dict = JSONDict.dictionary(raw),
                  dict["input_tokens"] != nil || dict["output_tokens"] != nil else { return nil }
            func counter(_ key: String) -> Int? {
                guard let value = dict[key] else { return 0 }
                if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
                return value as? Int ?? (value as? String).flatMap(Int.init)
            }
            guard let input = counter("input_tokens"), let cached = counter("cached_input_tokens"),
                  let output = counter("output_tokens"), input >= 0, cached >= 0, output >= 0,
                  output <= Int.max - max(input, cached) else { return nil }
            self.input = input
            self.cached = cached
            self.output = output
        }

        func delta(from old: Self) -> Self? {
            guard input >= old.input, cached >= old.cached, output >= old.output else { return nil }
            var result = self
            result.input -= old.input
            result.cached -= old.cached
            result.output -= old.output
            return result
        }

        func adding(_ next: Self) -> Self? {
            var result = self
            guard next.input <= Int.max - input, next.cached <= Int.max - cached,
                  next.output <= Int.max - output else { return nil }
            result.input += next.input
            result.cached += next.cached
            result.output += next.output
            return result
        }
    }

    private var sessionID: String?
    private var model: String?
    private var providerID: String?
    private var project: String?
    private var totals: Counts?
    private var hasCumulativeBaseline = false
    private var lastEventAt: Date?
    private var forkStartedAt: Date?
    private static let markers = ["\"session_meta\"", "\"turn_context\"", "\"token_count\""].map { Data($0.utf8) }

    mutating func consume(_ data: Data, emit: Bool = true) -> Sample? {
        // Most rollout bytes are messages and tool results. Do not decode them.
        guard Self.markers.contains(where: { data.range(of: $0) != nil }),
              let row = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = row["type"] as? String,
              let payload = row["payload"] as? [String: Any] else { return nil }

        if type == "session_meta" || type == "turn_context" {
            if type == "session_meta" {
                if let id = nonempty(payload["id"]) ?? nonempty(payload["session_id"]) {
                    if let previous = sessionID, previous != id { self = Self() }
                    sessionID = id
                }
                if payload["forked_from_id"] is String || payload["parent_thread_id"] is String {
                    forkStartedAt = AgentDateParsing.parseISO8601(payload["timestamp"] as? String)
                        ?? AgentDateParsing.parseISO8601(row["timestamp"] as? String)
                }
            }
            project = nonempty(payload["cwd"]) ?? project
            let mode = payload["collaboration_mode"] as? [String: Any]
            let settings = mode?["settings"] as? [String: Any]
            model = nonempty(settings?["model"]) ?? nonempty(payload["model"])
                ?? nonempty(payload["default_model"]) ?? model
            providerID = nonempty(payload["model_provider"]) ?? nonempty(payload["provider"]) ?? providerID
            return nil
        }
        guard type == "event_msg", payload["type"] as? String == "token_count",
              let info = payload["info"] as? [String: Any] else { return nil }

        let last = Counts(info["last_token_usage"])
        let total = Counts(info["total_token_usage"])
        let previous = totals
        let delta: Counts
        if let total {
            totals = total
            defer { hasCumulativeBaseline = true }
            // Repeated quota reports can carry a stale last_token_usage.
            if let previous, let difference = total.delta(from: previous) {
                if !hasCumulativeBaseline, difference.hasUsage, let last, last.hasUsage {
                    // A resumed session may have a lifetime total much larger
                    // than the last-only prefix available in this file.
                    delta = last
                } else {
                    delta = difference
                }
            } else if let last, last.hasUsage {
                delta = last
            } else if previous == nil {
                delta = total
            } else {
                // A reset without a per-request value establishes a new baseline.
                return nil
            }
        } else if let last, last.hasUsage {
            if let previous {
                guard let sum = previous.adding(last) else { return nil }
                totals = sum
            } else {
                totals = last
            }
            delta = last
        } else { return nil }

        guard emit, delta.hasUsage else { return nil }
        let stamp = AgentDateParsing.parseISO8601(row["timestamp"] as? String)
        // Inherited events can still provide the fork's counter baseline.
        if let forkStartedAt, let stamp, stamp < forkStartedAt { return nil }
        var latency: Double?
        if let stamp, let old = lastEventAt {
            let interval = stamp.timeIntervalSince(old)
            if interval > 0, interval < 600 { latency = interval * 1_000 }
        }
        if let stamp { lastEventAt = stamp }

        // Keep the relay request id available for later CC Switch matching.
        // Only stable native evidence can deduplicate across filenames/restarts.
        var identity: String?
        if let sessionID, let stamp, let total {
            let raw = "\(sessionID)|\(stamp.timeIntervalSince1970.bitPattern)|\(total.input)|\(total.cached)|\(total.output)"
            identity = Data(SHA256.hash(data: Data(raw.utf8))).base64EncodedString()
        }
        return Sample(timestamp: stamp, model: model, providerID: providerID, project: project,
                      input: max(0, delta.input - delta.cached), cached: delta.cached, output: delta.output,
                      latencyMs: latency, logEventID: identity)
    }

    private func nonempty(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }
}

/// Small config snapshot shared by live adapter + history repair.
struct CodexConfigSnapshot: Sendable {
    var defaultModel: String?
    var defaultProviderId: String?
    var providers: [String: (name: String?, baseURL: String?)]

    static func load(configFileURL: URL, fileManager: FileManager) -> CodexConfigSnapshot {
        guard fileManager.fileExists(atPath: configFileURL.path),
              let text = try? String(contentsOf: configFileURL, encoding: .utf8)
        else {
            return CodexConfigSnapshot(
                defaultModel: nil,
                defaultProviderId: nil,
                providers: [:]
            )
        }

        var defaultModel: String?
        var defaultProviderId: String?
        var providers: [String: (name: String?, baseURL: String?)] = [:]
        var currentProviderId: String?
        var atRoot = true

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = stripComment(String(rawLine)).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("["), line.hasSuffix("]") {
                atRoot = false
                let section = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if section.hasPrefix("model_providers.") {
                    let id = unquote(String(section.dropFirst("model_providers.".count)))
                    currentProviderId = id
                    if providers[id] == nil {
                        providers[id] = (nil, nil)
                    }
                } else {
                    currentProviderId = nil
                }
                continue
            }

            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let rawValue = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            let value = unquote(rawValue)

            if let providerId = currentProviderId {
                var info = providers[providerId] ?? (nil, nil)
                switch key {
                case "name": info.name = value
                case "base_url": info.baseURL = value
                default: break
                }
                providers[providerId] = info
            } else if atRoot {
                switch key {
                case "model": defaultModel = value
                case "model_provider": defaultProviderId = value
                default: break
                }
            }
        }

        return CodexConfigSnapshot(
            defaultModel: defaultModel,
            defaultProviderId: defaultProviderId,
            providers: providers
        )
    }

    func displayName(forProviderId id: String) -> String {
        Self.displayName(forProviderId: id, providers: providers)
    }

    private static func displayName(
        forProviderId id: String,
        providers: [String: (name: String?, baseURL: String?)]
    ) -> String {
        if let info = providers[id] {
            if let host = info.baseURL.flatMap(host(from:)), !host.isEmpty {
                if host.contains("botcf") { return "botcf" }
                if host.contains("openrouter") { return "openrouter" }
                return host
            }
            if let name = info.name, !name.isEmpty {
                return name
            }
        }
        return id
    }

    private static func host(from raw: String) -> String? {
        if let url = URL(string: raw), let host = url.host, !host.isEmpty {
            return host
        }
        let trimmed = raw
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
        return trimmed.split(separator: "/").first.map(String.init)
    }

    private static func stripComment(_ line: String) -> String {
        var quote: Character?
        var escaped = false
        var result = ""
        for ch in line {
            if escaped {
                escaped = false
            } else if ch == "\\", quote == "\"" {
                escaped = true
            } else if let open = quote {
                if ch == open { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "#" {
                break
            }
            result.append(ch)
        }
        return result
    }

    private static func unquote(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespaces)
        if let first = value.first, first == "\"" || first == "'", value.last == first, value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }
}
