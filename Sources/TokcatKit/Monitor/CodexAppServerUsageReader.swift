import Darwin
import Foundation

/// A short-lived quota query through the running desktop client's bundled CLI.
/// Codex handles authentication. tokcat only sends the quota RPC over stdio.
public enum CodexAppServerUsageReader {
    private static let queue = DispatchQueue(label: "com.tokcat.codex-app-server-usage", qos: .utility)

    public static func executable(in bundleURL: URL) -> URL? {
        ["Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "Contents/Resources/codex"]
            .lazy.map { bundleURL.appendingPathComponent($0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public static func read(executable: URL, cacheDirectory: URL? = nil) async -> CodexUsageSnapshot {
        await withCheckedContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try query(executable: executable, cacheDirectory: cacheDirectory)) }
                catch {
                    let message = (error as? QueryFailure)?.message ?? "无法启动 Codex 额度查询，请检查客户端是否可运行"
                    continuation.resume(returning: CodexUsageSnapshot(errorMessage: message))
                }
            }
        }
    }

    private struct QueryFailure: Error { let message: String }

    private static func query(executable: URL, cacheDirectory: URL?) throws -> CodexUsageSnapshot {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("tokcat-codex-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: directory) }

        // A new SQLite home makes Codex re-index every rollout before it can
        // serve a request. Reuse its private index across probes. Each process
        // still has its own disposable log and working directory.
        let cache = cacheDirectory ?? manager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.selinlee.tokcat/codex-quota", isDirectory: true)
        try manager.createDirectory(at: cache, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let process = Process()
        let input = Pipe(), output = Pipe()
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw QueryFailure(message: "无法打开 Codex 查询管道")
        }
        process.executableURL = executable
        process.currentDirectoryURL = directory
        // The bundled CLI handles its own login.
        process.arguments = ["app-server", "--listen", "stdio://", "--disable", "remote_control",
                             "-c", "analytics.enabled=false",
                             "-c", try pathOverride("sqlite_home", cache),
                             "-c", try pathOverride("log_dir", directory.appendingPathComponent("logs"))]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            try? writer.close()
            try? reader.close()
            if process.isRunning { process.terminate() }
        }

        let startupDeadline = ProcessInfo.processInfo.systemUptime + 45
        var pending = Data()
        try send(["id": 1, "method": "initialize", "params": [
            "clientInfo": ["name": "tokcat", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"]
        ]], to: writer)
        guard let response = reply(id: 1, fd: reader.fileDescriptor, pending: &pending, deadline: startupDeadline),
              response["result"] is [String: Any] else {
            throw QueryFailure(message: "Codex 服务未完成初始化，稍后将重试")
        }
        try send(["method": "initialized"], to: writer)
        try send(["id": 2, "method": "account/rateLimits/read", "params": ["excludeResetCreditDetails": true]], to: writer)
        let requestDeadline = ProcessInfo.processInfo.systemUptime + 25
        guard let response = reply(id: 2, fd: reader.fileDescriptor, pending: &pending, deadline: requestDeadline) else {
            throw QueryFailure(message: "Codex 额度查询未收到回复，稍后将重试")
        }
        if let error = response["error"] as? [String: Any] {
            let code = (error["code"] as? Int).map { "（RPC \($0)）" } ?? ""
            throw QueryFailure(message: "Codex 客户端未能返回额度" + code)
        }
        guard let result = response["result"] as? [String: Any],
              let snapshot = try? CodexUsageParser.parseAppServerResult(result, fetchedAt: Date()) else {
            throw QueryFailure(message: "Codex 回复中没有可识别的额度窗口")
        }
        return snapshot
    }

    private static func pathOverride(_ key: String, _ url: URL) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return key + "=" + String(decoding: try encoder.encode(url.path), as: UTF8.self)
    }

    private static func send(_ message: [String: Any], to writer: FileHandle) throws {
        var data = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
        data.append(10)
        try writer.write(contentsOf: data)
    }

    private static func reply(id: Int, fd: Int32, pending: inout Data, deadline: TimeInterval) -> [String: Any]? {
        var bytes = [UInt8](repeating: 0, count: 8_192)
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while true {
            while let newline = pending.firstIndex(of: 10) {
                let line = Data(pending.prefix(upTo: newline))
                pending.removeSubrange(...newline)
                if let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   message["id"] as? Int == id, message["method"] == nil { return message }
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0, pending.count < 262_144 else { return nil }
            let ready = Darwin.poll(&descriptor, 1, Int32((remaining * 1_000).rounded(.up)))
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { return nil }
            let count = bytes.withUnsafeMutableBytes { buffer in
                Darwin.read(fd, buffer.baseAddress, buffer.count)
            }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            pending.append(contentsOf: bytes.prefix(count))
        }
    }
}
