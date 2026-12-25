import Foundation
import Combine
import TokcatKit

/// High-frequency metrics that must NOT sit on `AppModel`'s `@Published`
/// surface — otherwise every 0.4s menu-bar tick rebuilds the main window.
@MainActor
final class LiveMetricsStore: ObservableObject {
    @Published private(set) var systemMetrics: SystemMetrics = SystemMetrics()
    @Published private(set) var tokensPerSecond: Double = 0
    @Published private(set) var usdPerSecond: Double = 0
    @Published private(set) var menuBarActivity: MenuBarAgentActivity = .idle
    /// Last local Codex quota, including the saved reading when the client is closed.
    @Published private(set) var codexUsage: CodexUsageSnapshot?

    @Published private(set) var agentSessions: [AgentSession] = []
    @Published private(set) var reminderFlashingSince: [String: Date] = [:]

    func setReminderFlashingSince(_ value: [String: Date]) {
        if reminderFlashingSince != value { reminderFlashingSince = value }
    }

    func setAgentSessions(_ sessions: [AgentSession]) {
        if agentSessions != sessions { agentSessions = sessions }
    }

    func setSystemMetrics(_ value: SystemMetrics) {
        if systemMetrics != value { systemMetrics = value }
    }

    func setCodexUsage(_ value: CodexUsageSnapshot?) {
        if codexUsage != value { codexUsage = value }
    }

    func setRates(tokensPerSecond: Double, usdPerSecond: Double) {
        if self.tokensPerSecond != tokensPerSecond {
            self.tokensPerSecond = tokensPerSecond
        }
        if self.usdPerSecond != usdPerSecond {
            self.usdPerSecond = usdPerSecond
        }
    }

    func setMenuBarActivity(_ value: MenuBarAgentActivity) {
        if menuBarActivity != value {
            menuBarActivity = value
        }
    }
}

/// Only the visible network dashboard observes this stream.
@MainActor
final class NetworkTrafficStore: ObservableObject {
    @Published private(set) var history = NetworkTrafficHistory()

    func record(_ sample: NetworkTrafficSample?, at now: Date) {
        history.record(sample, at: now)
    }
}
