import Foundation

/// Route to one conversation in its owning desktop client. Work's HTTPS
/// route also needs an explicit target so it doesn't open the default browser.
public struct AgentConversationLink: Equatable, Sendable {
    public let bundleIdentifier: String
    public let url: URL

    public init?(_ session: AgentSession) {
        let id = session.sessionID
        let destination: URL?
        switch session.source {
        case .codexCLI:
            bundleIdentifier = "com.openai.codex"
            destination = session.codexConversationURL
        case .claudeCode:
            bundleIdentifier = "com.anthropic.claudefordesktop"
            if id.hasPrefix("local_"), Self.isUUID(String(id.dropFirst("local_".count))) {
                destination = URL(string: "claude://code/continue?session=" + id)
            } else {
                guard Self.isUUID(id) else { return nil }
                destination = URL(string: "claude://resume?session=" + id)
            }
        case .workBuddy, .workBuddyAI:
            guard Self.isUUID(id) else { return nil }
            let ai = session.source == .workBuddyAI
            bundleIdentifier = ai ? "com.workbuddy.workbuddy-ai" : "com.tencent.workbuddy.mac"
            destination = URL(string: (ai ? "workbuddy-ai" : "workbuddy") + "://chat/" + id)
        default:
            // DSH's dsh://open can only focus the app, not select a session.
            return nil
        }
        guard let destination else { return nil }
        url = destination
    }

    private static func isUUID(_ value: String) -> Bool {
        value.utf8.count == 36 && UUID(uuidString: value) != nil
    }
}
