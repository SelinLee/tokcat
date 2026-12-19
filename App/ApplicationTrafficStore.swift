import Darwin
import Foundation
import Combine
import TokcatKit

@MainActor
final class ApplicationTrafficStore: ObservableObject {
    enum Scope: String, CaseIterable {
        case external = "外部网络"
        case loopback = "本机回环"

        var arguments: [String] {
            switch self {
            case .external: return ["-t", "external", "-t", "undefined"]
            case .loopback: return ["-t", "loopback"]
            }
        }
    }

    @Published private(set) var snapshot: ApplicationTraffic?
    @Published private(set) var failed = false
    private var process: Process?
    var isRunning: Bool { process?.isRunning == true }

    #if DEBUG
    private var preview = false
    func usePreview(_ snapshot: ApplicationTraffic?) {
        preview = true
        self.snapshot = snapshot
    }
    #endif

    func start(_ scope: Scope) {
        #if DEBUG
        if preview { return }
        #endif
        stop()
        failed = false
        snapshot = nil
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        // Only per-process byte counts. No peer addresses, DNS or payload data.
        process.arguments = ["-P", "-n", "-x", "-d", "-L", "0", "-s", "1", "-J", "bytes_in,bytes_out"] + scope.arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        // nettop buffers CSV for many seconds on a pipe. A PTY gives line
        // buffering without repeatedly launching processes or losing intervals.
        var master: Int32 = -1, slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else { failed = true; return }
        let reader = FileHandle(fileDescriptor: master, closeOnDealloc: true)
        let writer = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        defer { try? writer.close() }
        process.standardOutput = writer
        do { try process.run() } catch { failed = true; return }
        self.process = process

        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer {
                try? reader.close()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.process === process else { return }
                    self.stop()
                    self.snapshot = nil
                    self.failed = true
                }
            }
            var previous: TimeInterval?
            while process.isRunning, let report = Self.readReport(from: reader.fileDescriptor) {
                let now = ProcessInfo.processInfo.systemUptime
                let elapsed = now - (previous ?? now)
                previous = now
                // The initial frame contains lifetime counters. Rebaseline on
                // resume or delayed output rather than showing a spurious spike.
                guard elapsed > 0.2, elapsed < 5 else { continue }
                guard let frame = ApplicationTraffic(report: report, elapsed: elapsed, executable: Self.executablePath) else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.process === process else { return }
                    self.snapshot = frame
                }
            }
        }
    }

    func stop() {
        let current = process
        process = nil
        if let current, current.isRunning { current.terminate() }
    }

    nonisolated private static func executablePath(_ pid: Int32) -> String? {
        var bytes = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 else { return nil }
        return String(cString: bytes)
    }

    /// Rows arrive as a burst once per second, possibly split across reads.
    /// Bound both the maximum report size and the wait for a stalled source.
    nonisolated private static func readReport(from fd: Int32) -> String? {
        var bytes = [UInt8](repeating: 0, count: 16384)
        var report = Data()
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while report.count < 2_097_152 {
            let ready = Darwin.poll(&descriptor, 1, report.isEmpty ? 5000 : 45)
            if ready < 0 && errno == EINTR { continue }
            if ready == 0 && !report.isEmpty { return String(decoding: report, as: UTF8.self) }
            guard ready > 0, descriptor.revents & Int16(POLLIN) != 0 else { return nil }
            let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            report.append(contentsOf: bytes.prefix(count))
        }
        return nil
    }
}
