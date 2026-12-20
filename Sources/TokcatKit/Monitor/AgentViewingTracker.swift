import Foundation

/// A reminder needs three continuous seconds of the same evidence. Generic
/// terminals and editors cannot identify the agent the user is viewing.
public struct AgentViewingTracker {
    public static let acknowledgementDelay: TimeInterval = 3
    private var source: AgentSource?
    private enum Evidence: Equatable {
        case foreground
        case codexWindow(UInt32)
        case readReceipt
    }
    private struct Pending {
        let reminder: Reminder
        let evidence: Evidence
        let seenAt: Date
    }
    private var pending: [String: Pending] = [:]
    private var lastObservation: Date?
    public init() {}

    /// Identity includes the turn, result state and end time so a queued acknowledgement cannot
    /// clear a newer result from the same conversation.
    public struct Reminder: Equatable, Sendable {
        public let id: String
        public let turnID: String?
        public let state: AgentSessionState
        public let endedAt: Date
        public let workStateObservedAt: Date?

        public init?(_ session: AgentSession) {
            self.init(session, includingInterrupted: false)
        }

        /// Interrupted turns can be explicitly dismissed from a card, but are
        /// never candidates for automatic foreground acknowledgement.
        public init?(_ session: AgentSession, includingInterrupted: Bool) {
            guard session.unread, session.state.isTerminal,
                  includingInterrupted || session.state != .interrupted else { return nil }
            id = session.id
            turnID = session.turnID
            state = session.state
            endedAt = session.endedAt ?? session.lastActivityAt
            workStateObservedAt = session.isCodexWork ? session.stateObservedAt : nil
        }
    }

    public struct Update: Sendable {
        public var acknowledgements: [Reminder]
        public var flashingSince: [String: Date]
        public var nextDeadline: Date?
        public var trackingCodexWindow = false
    }

    public static func source(bundleIdentifier: String?) -> AgentSource? {
        switch bundleIdentifier {
        case "com.openai.codex", "com.openai.codex.helper": return .codexCLI
        case "com.tencent.workbuddy.mac": return .workBuddy
        case "com.workbuddy.workbuddy-ai": return .workBuddyAI
        case "com.anthropic.claudefordesktop": return .claudeCode
        // DSH Desktop (`DeepSeek Harness.app`) hosts the same runtime as `dsh web`.
        // The web UI in a browser is deliberately unmapped: a browser window cannot
        // tell which session is on screen, so those completions stay until read.
        case "com.deepseek.dsh",
             "com.deepseek.dsh.helper",
             "com.deepseek.dsh.helper.GPU",
             "com.deepseek.dsh.helper.Plugin",
             "com.deepseek.dsh.helper.Renderer":
            return .deepseekHarness
        default: return nil
        }
    }

    public mutating func activated(bundleIdentifier: String?, now: Date) {
        let next = Self.source(bundleIdentifier: bundleIdentifier)
        if next != source {
            pending = pending.filter { $0.value.evidence == .readReceipt }
        }
        source = next
    }

    public mutating func update(sessions: [AgentSession], bundleIdentifier: String?, now: Date,
                                protectConcurrent: Bool = false, codex: CodexReadState = .init(),
                                codexWindowID: UInt32? = nil, codexVisibleWindowID: UInt32? = nil) -> Update {
        activated(bundleIdentifier: bundleIdentifier, now: now)
        // Never count a long gap (e.g. sleep) as time spent looking at a window.
        if let lastObservation, now.timeIntervalSince(lastObservation) > Self.acknowledgementDelay {
            pending = pending.filter {
                if case .codexWindow = $0.value.evidence { return false }
                return true
            }
        }
        lastObservation = now
        // Only visible dots compete with a live reminder for the foreground.
        let foreground = source
        let ambiguous = protectConcurrent && foreground != nil && foreground != .codexCLI &&
            sessions.lazy.filter {
                $0.source == foreground && $0.showsMenuBarDot(at: now)
            }.prefix(2).count > 1
        var visible: [String: Pending] = [:]
        for session in sessions {
            guard let reminder = Reminder(session) else { continue }
            let evidence: Evidence
            if protectConcurrent && session.source == .codexCLI {
                // A single dot does not imply that this is the open conversation.
                guard session.isNativeCodexThread else { continue }
                let read = session.state == .completed && session.turnID != nil && codex.readReminders.contains(reminder)
                // A single visible window is enough to animate a confirmed read,
                // but never to acknowledge an unread turn on another Space.
                if bundleIdentifier == "com.openai.codex",
                   let window = codexWindowID ?? (read ? codexVisibleWindowID : nil),
                   codex.routeSessionID == session.sessionID {
                    evidence = .codexWindow(window)
                } else if read {
                    // Exact native receipts can also arrive while another app is active.
                    evidence = .readReceipt
                } else {
                    continue
                }
            } else {
                guard session.source == foreground, !ambiguous else { continue }
                evidence = .foreground
            }
            if let previous = pending[reminder.id], previous.reminder == reminder,
               previous.evidence == evidence, previous.seenAt <= now {
                visible[reminder.id] = previous
            } else {
                visible[reminder.id] = Pending(reminder: reminder, evidence: evidence, seenAt: now)
            }
        }
        pending = visible
        var result = Update(acknowledgements: [], flashingSince: [:], nextDeadline: nil)
        for item in pending.values {
            if item.evidence != .readReceipt { result.flashingSince[item.reminder.id] = item.seenAt }
            if case .codexWindow = item.evidence { result.trackingCodexWindow = true }
            let deadline = item.seenAt.addingTimeInterval(Self.acknowledgementDelay)
            if now >= deadline { result.acknowledgements.append(item.reminder) }
            else { result.nextDeadline = min(result.nextDeadline ?? deadline, deadline) }
        }
        return result
    }
}
