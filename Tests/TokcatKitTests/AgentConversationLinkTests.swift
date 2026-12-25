import XCTest
@testable import TokcatKit

final class AgentConversationLinkTests: XCTestCase {
    private let id = "01900000-0000-7000-8000-000000000001"

    private func link(_ source: AgentSource, _ id: String) -> AgentConversationLink? {
        AgentConversationLink(AgentSession(event: .init(sessionID: id, source: source,
            timestamp: Date(), kind: .completed)))
    }

    func testRoutesUseTheOwningAppAndOnlyTheSelectedConversation() throws {
        let cases: [(AgentSource, String, String, String)] = [
            (.codexCLI, id, "com.openai.codex", "codex://threads/" + id),
            (.codexCLI, "work:chatgpt:account:user:" + id, "com.openai.codex", "https://chatgpt.com/c/" + id),
            (.claudeCode, id, "com.anthropic.claudefordesktop", "claude://resume?session=" + id),
            (.claudeCode, "local_" + id, "com.anthropic.claudefordesktop", "claude://code/continue?session=local_" + id),
            (.workBuddy, id, "com.tencent.workbuddy.mac", "workbuddy://chat/" + id),
            (.workBuddyAI, id, "com.workbuddy.workbuddy-ai", "workbuddy-ai://chat/" + id)
        ]
        for (source, sessionID, bundle, url) in cases {
            let target = try XCTUnwrap(link(source, sessionID))
            XCTAssertEqual(target.bundleIdentifier, bundle)
            XCTAssertEqual(target.url.absoluteString, url)
        }
    }

    func testNoGuessedDestinationsOrExtraParameters() {
        for source in [AgentSource.codexCLI, .claudeCode, .workBuddy, .workBuddyAI] {
            for invalid in ["", "last", "new", "desktop:activity", id + "?prompt=test", id + "\0suffix"] {
                XCTAssertNil(link(source, invalid))
            }
        }
        XCTAssertNil(link(.codexCLI, "work:chatgpt:account:user:" + id + ":"))
        XCTAssertNil(link(.deepseekHarness, id))
        XCTAssertNil(link(.ccSwitch, id))
    }
}
