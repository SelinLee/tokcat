import XCTest
@testable import TokcatKit

final class AgentViewingTrackerTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)
    private func time(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
    private func completed(_ id: String, at seconds: Double, source: AgentSource = .codexCLI,
                           turn: String = "one", kind: AgentSessionEvent.Kind = .completed) -> AgentSession {
        var session = AgentSession(event: .init(sessionID: id, source: source,
            timestamp: time(seconds), kind: kind, turnID: turn))
        session.unread = true
        return session
    }

    func testConcurrentModeKeepsOtherSessionsUnreadAndRestartsSingleTimer() {
        let done = completed("done", at: 0, source: .workBuddy)
        var failure = completed("failed", at: 0, source: .workBuddy, kind: .failed)
        var tracker = AgentViewingTracker()
        let bundle = "com.tencent.workbuddy.mac"
        _ = tracker.update(sessions: [done], bundleIdentifier: bundle, now: time(0), protectConcurrent: true)
        let multi = tracker.update(sessions: [done, failure], bundleIdentifier: bundle, now: time(4), protectConcurrent: true)
        XCTAssertTrue(multi.acknowledgements.isEmpty)
        XCTAssertTrue(multi.flashingSince.isEmpty)
        XCTAssertNil(multi.nextDeadline)
        failure.unread = false
        let single = tracker.update(sessions: [done, failure], bundleIdentifier: bundle, now: time(6), protectConcurrent: true)
        XCTAssertEqual(single.nextDeadline, time(9))
    }

    func testUnrelatedCodexConversationCannotClearEvenASingleNativeReminder() {
        let done = completed(UUID().uuidString, at: 0)
        var tracker = AgentViewingTracker()
        let unknown = tracker.update(sessions: [done], bundleIdentifier: "com.openai.codex",
                                     now: time(0), protectConcurrent: true)
        XCTAssertNil(unknown.nextDeadline)
        XCTAssertTrue(tracker.update(sessions: [done], bundleIdentifier: "com.openai.codex",
                                     now: time(6), protectConcurrent: true).acknowledgements.isEmpty)
        let other = CodexReadState(routeSessionID: UUID().uuidString)
        XCTAssertNil(tracker.update(sessions: [done], bundleIdentifier: "com.openai.codex", now: time(7),
                                    protectConcurrent: true, codex: other, codexWindowID: 1).nextDeadline)
    }

    func testSwitchingConversationsWithinCodexRestartsOnlyTheVisibleReminder() {
        let a = completed(UUID().uuidString, at: 0)
        let b = completed(UUID().uuidString, at: 0)
        var tracker = AgentViewingTracker()
        func show(_ session: AgentSession, at seconds: Double) -> AgentViewingTracker.Update {
            tracker.update(sessions: [a, b], bundleIdentifier: "com.openai.codex", now: time(seconds),
                           protectConcurrent: true, codex: .init(routeSessionID: session.sessionID), codexWindowID: 9)
        }
        let opened = show(a, at: 0)
        XCTAssertTrue(opened.trackingCodexWindow)
        XCTAssertEqual(opened.flashingSince, [a.id: time(0)])
        let switched = show(b, at: 2.9)
        XCTAssertEqual(switched.flashingSince, [b.id: time(2.9)])
        XCTAssertEqual(switched.nextDeadline, time(5.9))
        XCTAssertTrue(show(b, at: 3).acknowledgements.isEmpty)
        XCTAssertEqual(show(b, at: 5.9).acknowledgements.map(\.id), [b.id])
    }

    func testFocusMustStayOnOneKnownCodexWindowWithoutAnObservationGap() {
        let task = completed(UUID().uuidString, at: 0, kind: .failed)
        var tracker = AgentViewingTracker()
        func sample(_ seconds: Double, _ window: UInt32?, _ bundle: String? = "com.openai.codex") -> AgentViewingTracker.Update {
            tracker.update(sessions: [task], bundleIdentifier: bundle, now: time(seconds), protectConcurrent: true,
                           codex: .init(routeSessionID: task.sessionID), codexWindowID: window)
        }
        XCTAssertNil(sample(0, 10, "com.openai.codex.helper").nextDeadline)
        XCTAssertEqual(sample(1, 10).nextDeadline, time(4))
        XCTAssertEqual(sample(3, 11).nextDeadline, time(6))
        XCTAssertNil(sample(4, nil).nextDeadline)
        XCTAssertEqual(sample(5, 11).nextDeadline, time(8))
        XCTAssertNil(sample(6, 11, "com.apple.Terminal").nextDeadline)
        XCTAssertEqual(sample(7, 11).nextDeadline, time(10))
        XCTAssertEqual(sample(300, 11).nextDeadline, time(303))
        XCTAssertEqual(sample(303, 11).acknowledgements.map(\.id), [task.id])
    }

    func testBackgroundReceiptMustRemainValidForTheExactCompletedTurn() throws {
        let task = completed(UUID().uuidString, at: 0)
        let failed = completed(UUID().uuidString, at: 0, kind: .failed)
        let work = completed("work:" + UUID().uuidString, at: 0)
        let sessions = [task, failed, work]
        let receipts = CodexReadState(readReminders: sessions.compactMap(AgentViewingTracker.Reminder.init))
        var tracker = AgentViewingTracker()
        func sample(_ seconds: Double, _ state: CodexReadState, bundle: String? = nil) -> AgentViewingTracker.Update {
            tracker.update(sessions: sessions, bundleIdentifier: bundle, now: time(seconds), protectConcurrent: true,
                           codex: state)
        }
        let initial = sample(0, receipts)
        XCTAssertTrue(initial.flashingSince.isEmpty)
        XCTAssertFalse(initial.trackingCodexWindow)
        XCTAssertEqual(initial.nextDeadline, time(3))
        XCTAssertNil(sample(2, .init()).nextDeadline)
        XCTAssertEqual(sample(3, receipts).nextDeadline, time(6))
        XCTAssertTrue(sample(5.99, receipts, bundle: "com.openai.codex").acknowledgements.isEmpty)
        XCTAssertEqual(sample(6, receipts, bundle: "com.apple.Terminal").acknowledgements,
                       [try XCTUnwrap(AgentViewingTracker.Reminder(task))])
        let next = completed(task.sessionID, at: 7, turn: "two")
        let stale = tracker.update(sessions: [next], bundleIdentifier: nil, now: time(8),
                                   protectConcurrent: true, codex: receipts)
        XCTAssertTrue(stale.acknowledgements.isEmpty)
        XCTAssertNil(stale.nextDeadline)
    }

    func testReceiptTimeCannotCarryOverToForegroundEvidence() {
        let task = completed(UUID().uuidString, at: 0)
        var tracker = AgentViewingTracker()
        let state = CodexReadState(routeSessionID: task.sessionID, readReminders: [AgentViewingTracker.Reminder(task)!])
        _ = tracker.update(sessions: [task], bundleIdentifier: nil, now: time(0), protectConcurrent: true, codex: state)
        let first = tracker.update(sessions: [task], bundleIdentifier: "com.openai.codex", now: time(3),
                                   protectConcurrent: true, codex: state, codexWindowID: 1)
        XCTAssertTrue(first.acknowledgements.isEmpty)
        XCTAssertEqual(first.flashingSince, [task.id: time(3)])
        XCTAssertEqual(first.nextDeadline, time(6))
    }

    func testVisibleWindowAloneCannotAcknowledgeAnotherTurnOrFailure() throws {
        let task = completed(UUID().uuidString, at: 0)
        let failed = completed(UUID().uuidString, at: 0, kind: .failed)
        let old = completed(task.sessionID, at: -1, turn: "previous")
        let stale = try XCTUnwrap(AgentViewingTracker.Reminder(old))
        let receipt = try XCTUnwrap(AgentViewingTracker.Reminder(task))
        var tracker = AgentViewingTracker()
        func sample(_ seconds: Double, _ route: String, _ receipts: [AgentViewingTracker.Reminder],
                    bundle: String = "com.openai.codex") -> AgentViewingTracker.Update {
            tracker.update(sessions: [task, failed], bundleIdentifier: bundle, now: time(seconds),
                           protectConcurrent: true, codex: .init(routeSessionID: route, readReminders: receipts),
                           codexVisibleWindowID: 7)
        }
        XCTAssertNil(sample(0, task.sessionID, [stale]).nextDeadline)
        XCTAssertNil(sample(1, failed.sessionID, []).nextDeadline)
        XCTAssertEqual(sample(2, task.sessionID, [receipt]).flashingSince, [task.id: time(2)])
        let revoked = sample(4, task.sessionID, [])
        XCTAssertTrue(revoked.flashingSince.isEmpty)
        XCTAssertNil(revoked.nextDeadline)
        XCTAssertTrue(sample(5, task.sessionID, [stale]).acknowledgements.isEmpty)
        let background = sample(6, task.sessionID, [receipt], bundle: "com.apple.Terminal")
        XCTAssertTrue(background.flashingSince.isEmpty)
        XCTAssertEqual(background.nextDeadline, time(9))
        XCTAssertEqual(sample(7, task.sessionID, [receipt]).nextDeadline, time(10))
        let switched = sample(8, failed.sessionID, [receipt])
        XCTAssertTrue(switched.flashingSince.isEmpty)
        XCTAssertEqual(switched.nextDeadline, time(11))
        XCTAssertEqual(sample(11, failed.sessionID, [receipt]).acknowledgements, [receipt])
    }

    func testConcurrentPreferenceSurvivesUpgradeAndRoundTrip() throws {
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(settings.protectConcurrentReminders)
        settings.protectConcurrentReminders = false
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(decoded.protectConcurrentReminders)
    }

    func testCompletionWhileAgentStaysForegroundGetsFullThreeSecondsFromObservation() {
        var tracker = AgentViewingTracker()
        _ = tracker.update(sessions: [], bundleIdentifier: "com.openai.codex", now: time(0))
        let first = completed("first", at: 10)
        let second = completed("second", at: 13)
        let observed = tracker.update(sessions: [first], bundleIdentifier: "com.openai.codex", now: time(12))
        XCTAssertEqual(observed.flashingSince[first.id], time(12))
        XCTAssertEqual(observed.nextDeadline, time(15))
        XCTAssertTrue(observed.acknowledgements.isEmpty)
        let next = tracker.update(sessions: [first, second], bundleIdentifier: "com.openai.codex", now: time(13))
        XCTAssertEqual(next.flashingSince[first.id], time(12))
        XCTAssertEqual(next.flashingSince[second.id], time(13))
        XCTAssertTrue(tracker.update(sessions: [first, second], bundleIdentifier: "com.openai.codex", now: time(14.99)).acknowledgements.isEmpty)
        let ready = tracker.update(sessions: [first, second], bundleIdentifier: "com.openai.codex", now: time(15))
        XCTAssertEqual(ready.acknowledgements.map(\.id), [first.id])
        XCTAssertEqual(ready.nextDeadline, time(16))
        XCTAssertEqual(tracker.update(sessions: [second], bundleIdentifier: "com.openai.codex", now: time(16)).acknowledgements.map(\.id), [second.id])
    }

    func testBackgroundAndInterruptedViewingKeepRemindersUntilThreeContinuousSeconds() {
        var tracker = AgentViewingTracker()
        let task = completed("task", at: 0, source: .workBuddy)
        XCTAssertTrue(tracker.update(sessions: [task], bundleIdentifier: "com.apple.Terminal", now: time(30)).flashingSince.isEmpty)
        let entered = tracker.update(sessions: [task], bundleIdentifier: "com.tencent.workbuddy.mac", now: time(40))
        XCTAssertEqual(entered.nextDeadline, time(43))
        XCTAssertTrue(tracker.update(sessions: [task], bundleIdentifier: nil, now: time(42)).flashingSince.isEmpty)
        XCTAssertEqual(tracker.update(sessions: [task], bundleIdentifier: "com.tencent.workbuddy.mac", now: time(50)).nextDeadline, time(53))
        XCTAssertTrue(tracker.update(sessions: [task], bundleIdentifier: "com.tencent.workbuddy.mac", now: time(52.99)).acknowledgements.isEmpty)
        XCTAssertEqual(tracker.update(sessions: [task], bundleIdentifier: "com.tencent.workbuddy.mac", now: time(53)).acknowledgements.map(\.id), [task.id])
        XCTAssertEqual(AgentViewingTracker.source(bundleIdentifier: "com.workbuddy.workbuddy-ai"), .workBuddyAI)
    }

    func testWorkBuddyAICompletionClearsInItsOwnForegroundApp() {
        var tracker = AgentViewingTracker()
        let ai = completed("ai", at: 0, source: .workBuddyAI)
        let legacy = completed("legacy", at: 0, source: .workBuddy)
        XCTAssertEqual(tracker.update(sessions: [ai, legacy], bundleIdentifier: "com.workbuddy.workbuddy-ai", now: time(0)).nextDeadline, time(3))
        XCTAssertEqual(tracker.update(sessions: [ai, legacy], bundleIdentifier: "com.workbuddy.workbuddy-ai", now: time(3)).acknowledgements.map(\.id), [ai.id])
    }

    /// DSH Desktop hosts the same runtime as `dsh web`, so focusing it must clear
    /// its finished tasks the way focusing Codex or WorkBuddy does.
    func testDeepSeekHarnessCompletionFlashesThenClearsInItsOwnForegroundApp() {
        var tracker = AgentViewingTracker()
        let dsh = completed("dsh", at: 0, source: .deepseekHarness)
        let other = completed("other", at: 0)
        XCTAssertEqual(AgentViewingTracker.source(bundleIdentifier: "com.deepseek.dsh"), .deepseekHarness)
        XCTAssertEqual(AgentViewingTracker.source(bundleIdentifier: "com.deepseek.dsh.helper.Renderer"), .deepseekHarness)

        let focused = tracker.update(sessions: [dsh, other], bundleIdentifier: "com.deepseek.dsh", now: time(0))
        XCTAssertEqual(Set(focused.flashingSince.keys), [dsh.id])
        XCTAssertEqual(focused.nextDeadline, time(3))
        // Only the foreground source is acknowledged; the Codex task keeps its dot.
        XCTAssertTrue(tracker.update(sessions: [dsh, other], bundleIdentifier: "com.deepseek.dsh", now: time(2.9)).acknowledgements.isEmpty)
        XCTAssertEqual(tracker.update(sessions: [dsh, other], bundleIdentifier: "com.deepseek.dsh", now: time(3)).acknowledgements.map(\.id), [dsh.id])
        // A browser cannot identify which session is on screen, so it stays unmapped.
        XCTAssertNil(AgentViewingTracker.source(bundleIdentifier: "com.google.Chrome"))
        XCTAssertTrue(tracker.update(sessions: [dsh, other], bundleIdentifier: "com.google.Chrome", now: time(10)).acknowledgements.isEmpty)
    }

    func testNewTurnGetsNewDeadlineAndOnlyForegroundSourceIsAcknowledged() {
        var tracker = AgentViewingTracker()
        let old = completed("task", at: 0)
        let other = completed("other", at: 0, source: .workBuddy)
        _ = tracker.update(sessions: [old, other], bundleIdentifier: "com.openai.codex", now: time(0))
        let newer = completed("task", at: 2, turn: "two")
        let restarted = tracker.update(sessions: [newer, other], bundleIdentifier: "com.openai.codex", now: time(2))
        XCTAssertEqual(restarted.nextDeadline, time(5))
        XCTAssertEqual(Set(restarted.flashingSince.keys), [newer.id])
        XCTAssertTrue(tracker.update(sessions: [newer, other], bundleIdentifier: "com.openai.codex", now: time(3)).acknowledgements.isEmpty)
        XCTAssertEqual(tracker.update(sessions: [newer, other], bundleIdentifier: "com.openai.codex", now: time(5)).acknowledgements, [AgentViewingTracker.Reminder(newer)!])
        var read = newer
        read.unread = false
        XCTAssertTrue(tracker.update(sessions: [read, other], bundleIdentifier: "com.openai.codex", now: time(6)).flashingSince.isEmpty)
    }

    func testResumedTaskCancelsCountdownAndLaterFailureGetsFullThreeSeconds() {
        var tracker = AgentViewingTracker()
        var task = completed("task", at: 0)
        _ = tracker.update(sessions: [task], bundleIdentifier: "com.openai.codex", now: time(0))
        task.apply(.init(sessionID: "task", source: .codexCLI, timestamp: time(1), kind: .started, turnID: "two"))
        XCTAssertTrue(tracker.update(sessions: [task], bundleIdentifier: "com.openai.codex", now: time(3)).flashingSince.isEmpty)
        task.apply(.init(sessionID: "task", source: .codexCLI, timestamp: time(4), kind: .failed, turnID: "two"))
        let observed = tracker.update(sessions: [task], bundleIdentifier: "com.openai.codex", now: time(10))
        XCTAssertEqual(observed.flashingSince[task.id], time(10))
        XCTAssertEqual(observed.nextDeadline, time(13))
        XCTAssertTrue(observed.acknowledgements.isEmpty)
        XCTAssertEqual(tracker.update(sessions: [task], bundleIdentifier: "com.openai.codex", now: time(13)).acknowledgements,
                       [AgentViewingTracker.Reminder(task)!])
    }

    func testWorkBuddyAIFailureFlashesThenClearsOnlyInItsOwnForegroundApp() {
        var tracker = AgentViewingTracker()
        let failed = completed("failed", at: 0, source: .workBuddyAI, kind: .failed)
        let other = completed("other", at: 0, kind: .failed)
        let sessions = [failed, other]
        XCTAssertTrue(tracker.update(sessions: sessions, bundleIdentifier: "com.google.Chrome", now: time(10)).flashingSince.isEmpty)
        let focused = tracker.update(sessions: sessions, bundleIdentifier: "com.workbuddy.workbuddy-ai", now: time(20))
        XCTAssertEqual(focused.flashingSince, [failed.id: time(20)])
        XCTAssertEqual(focused.nextDeadline, time(23))
        XCTAssertTrue(focused.acknowledgements.isEmpty)
        XCTAssertTrue(tracker.update(sessions: sessions, bundleIdentifier: "com.workbuddy.workbuddy-ai", now: time(22.99)).acknowledgements.isEmpty)
        let ready = tracker.update(sessions: sessions, bundleIdentifier: "com.workbuddy.workbuddy-ai", now: time(23))
        XCTAssertEqual(ready.acknowledgements, [AgentViewingTracker.Reminder(failed)!])
        XCTAssertNil(ready.nextDeadline)
        var read = failed
        read.unread = false
        let cleared = tracker.update(sessions: [read, other], bundleIdentifier: "com.workbuddy.workbuddy-ai", now: time(24))
        XCTAssertTrue(cleared.flashingSince.isEmpty)
        XCTAssertTrue(cleared.acknowledgements.isEmpty)
    }

    func testInterruptedFailureViewingRestartsItsCountdown() {
        var tracker = AgentViewingTracker()
        let failed = completed("failed", at: 0, kind: .failed)
        _ = tracker.update(sessions: [failed], bundleIdentifier: "com.openai.codex", now: time(10))
        XCTAssertTrue(tracker.update(sessions: [failed], bundleIdentifier: "com.apple.Terminal", now: time(12)).flashingSince.isEmpty)
        let reentered = tracker.update(sessions: [failed], bundleIdentifier: "com.openai.codex", now: time(20))
        XCTAssertEqual(reentered.flashingSince[failed.id], time(20))
        XCTAssertEqual(reentered.nextDeadline, time(23))
        XCTAssertTrue(tracker.update(sessions: [failed], bundleIdentifier: "com.openai.codex", now: time(22.99)).acknowledgements.isEmpty)
        XCTAssertEqual(tracker.update(sessions: [failed], bundleIdentifier: "com.openai.codex", now: time(23)).acknowledgements,
                       [AgentViewingTracker.Reminder(failed)!])
    }

    func testResultStateChangeRestartsCountdownEvenWithSameTurnAndEndTime() {
        var tracker = AgentViewingTracker()
        var task = completed("task", at: 0)
        _ = tracker.update(sessions: [task], bundleIdentifier: "com.openai.codex", now: time(0))
        task.state = .failed
        let changed = tracker.update(sessions: [task], bundleIdentifier: "com.openai.codex", now: time(2))
        XCTAssertEqual(changed.flashingSince[task.id], time(2))
        XCTAssertEqual(changed.nextDeadline, time(5))
        XCTAssertTrue(tracker.update(sessions: [task], bundleIdentifier: "com.openai.codex", now: time(3)).acknowledgements.isEmpty)
        XCTAssertEqual(tracker.update(sessions: [task], bundleIdentifier: "com.openai.codex", now: time(5)).acknowledgements,
                       [AgentViewingTracker.Reminder(task)!])
    }

    func testWaitingRunningUnknownAndInterruptedStatesAreNotAcknowledged() {
        var tracker = AgentViewingTracker()
        let sessions = [AgentSessionEvent.Kind.started, .waitingForInput, .waitingForApproval, .interrupted, .metadata]
            .map { completed($0.rawValue, at: 0, kind: $0) }
        let update = tracker.update(sessions: sessions, bundleIdentifier: "com.openai.codex", now: time(20))
        XCTAssertTrue(update.flashingSince.isEmpty)
        XCTAssertTrue(update.acknowledgements.isEmpty)
        XCTAssertNil(update.nextDeadline)
    }
}
