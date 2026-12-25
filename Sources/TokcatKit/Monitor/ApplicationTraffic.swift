import Foundation

/// A nettop -P -d interval. The first report contains cumulative counters and
/// must be consumed as a baseline, never as a second's worth of traffic.
public struct ApplicationTraffic: Sendable {
    public struct Row: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let bundlePath: String?
        public fileprivate(set) var processes: Int
        public fileprivate(set) var download: Double
        public fileprivate(set) var upload: Double

        public func speed(_ filter: Filter) -> Double {
            switch filter {
            case .combined: return download + upload
            case .download: return download
            case .upload: return upload
            }
        }
    }

    public enum Filter: CaseIterable, Sendable {
        case combined, download, upload
    }

    public let rows: [Row]
    public let download: Double
    public let upload: Double

    public func ranking(_ filter: Filter) -> [(row: Row, share: Double)] {
        let total: Double
        switch filter {
        case .combined: total = download + upload
        case .download: total = download
        case .upload: total = upload
        }
        guard total > 0 else { return [] }
        return rows.filter { $0.speed(filter) > 0 }.sorted {
            let left = $0.speed(filter), right = $1.speed(filter)
            return left == right ? $0.id < $1.id : left > right
        }.map { ($0, $0.speed(filter) / total) }
    }

    /// Parse only per-process summaries. Read the numeric fields from the right
    /// because names can contain spaces, periods, commas, and truncated UTF-8.
    public init?(report: String, elapsed: TimeInterval, executable: (Int32) -> String?) {
        guard elapsed.isFinite, elapsed > 0 else { return nil }
        var lines = report.split(whereSeparator: \.isNewline)[...]
        guard let header = lines.popFirst(), header.split(separator: ",") == ["bytes_in", "bytes_out"] else { return nil }
        var apps: [String: Row] = [:]
        var valid = lines.isEmpty
        for line in lines {
            var fields = line[...]
            if fields.last == "," { fields.removeLast() }
            guard let sent = Self.popCount(&fields), let received = Self.popCount(&fields),
                  let dot = fields.lastIndex(of: "."), let pid = Int32(fields[fields.index(after: dot)...]),
                  pid >= 0 else { continue }
            valid = true
            guard sent > 0 || received > 0 else { continue }
            let command = String(fields[..<dot])
            let path = executable(pid)
            // The outer bundle owns embedded helpers such as Chrome's network service.
            let bundle = path.flatMap { path in
                path.range(of: ".app/Contents/", options: .caseInsensitive).map {
                    String(path[..<$0.lowerBound]) + ".app"
                }
            }
            let id = bundle ?? path ?? "process:" + command
            var app = apps[id] ?? Row(id: id, name: Self.displayName(bundle, path, command), bundlePath: bundle,
                                      processes: 0, download: 0, upload: 0)
            app.processes += 1
            app.download += Double(received) / elapsed
            app.upload += Double(sent) / elapsed
            apps[id] = app
        }
        guard valid else { return nil }
        rows = Array(apps.values)
        download = rows.reduce(0) { $0 + $1.download }
        upload = rows.reduce(0) { $0 + $1.upload }
    }

    private static func popCount(_ fields: inout Substring) -> UInt64? {
        guard let comma = fields.lastIndex(of: ","),
              let number = UInt64(fields[fields.index(after: comma)...]), number <= Int64.max else { return nil }
        fields = fields[..<comma]
        return number
    }

    private static func displayName(_ bundle: String?, _ path: String?, _ command: String) -> String {
        if let bundle {
            let name = FileManager.default.displayName(atPath: bundle)
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        if let path { return URL(fileURLWithPath: path).lastPathComponent }
        return command.isEmpty ? "未知进程" : command
    }
}
