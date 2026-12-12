import Foundation

/// Keeps the existing atomic JSON array format. A change to one turn should
/// not require encoding every other turn's timeline on the monitor queue.
struct SessionArchive<Record: Codable & Equatable & Identifiable> where Record.ID == String {
    private let url: URL
    private let session: WritableKeyPath<Record, AgentSession>
    private var saved: [String: Record] = [:]
    private var encoded: [String: Data] = [:]

    init(url: URL, session: WritableKeyPath<Record, AgentSession>) {
        self.url = url
        self.session = session
    }

    mutating func load() -> [Record] {
        guard let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([Record].self, from: data) else { return [] }
        for record in records { saved[record.id] = record }
        return records
    }

    private func unchanged(_ value: Record, id: String) -> Bool {
        guard var previous = saved[id] else { return false }
        if previous == value { return true }
        // Regular polls reconfirm liveness in memory. Only Codex Work uses
        // stateObservedAt as a durable revision for status and read receipts.
        let current = value[keyPath: session]
        if !current.isCodexWork {
            previous[keyPath: session].stateObservedAt = current.stateObservedAt
        }
        if current.claudeRegistryBusyObservedAt != nil, previous[keyPath: session].claudeRegistryBusyObservedAt != nil {
            previous[keyPath: session].claudeRegistryBusyObservedAt = current.claudeRegistryBusyObservedAt
        }
        return previous == value
    }

    mutating func save(_ records: [String: Record]) throws {
        guard records.count != saved.count || records.contains(where: { !unchanged($0.value, id: $0.key) })
        else { return }
        let encoder = JSONEncoder()
        var next: [String: Data] = [:]
        next.reserveCapacity(records.count)
        var data = Data()
        data.reserveCapacity(encoded.values.reduce(2) { $0 + $1.count + 1 })
        data.append(0x5B) // [
        for id in records.keys.sorted() {
            guard let record = records[id] else { continue }
            let bytes: Data
            if let cached = encoded[id], unchanged(record, id: id) {
                bytes = cached
            } else {
                bytes = try encoder.encode(record)
            }
            if !next.isEmpty { data.append(0x2C) } // ,
            data.append(bytes)
            next[id] = bytes
        }
        data.append(0x5D) // ]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        // A failed write must leave both caches retryable on the next poll.
        saved = records
        encoded = next
    }
}
