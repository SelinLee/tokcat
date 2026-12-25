#if DEBUG
import AppKit
import Combine
import SwiftUI
import TokcatKit

@MainActor
enum LauncherInputCheck {
    static func run() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        verifyCommandConfirmations()
        for skin in [LauncherSkin.classic, .cyber, .radial] {
            verifyComposition(skin: skin)
        }
        print("Verified live IME matching, cursor movement and mid-query editing in all launcher skins")
    }

    private static func verifyCommandConfirmations() {
        let suite = "tokcat.verify.launcher-confirmations.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LauncherCommandStore(defaults: defaults)
        let controller = ApplicationLauncherController(commandStore: store)
        let commands = LauncherCustomCommand.defaults + [LauncherCustomCommand(keyword: "test", script: "pwd", confirmBeforeRunning: true)]
        precondition(controller.returnConfirmsCommands)
        for confirms in [true, false] {
            controller.returnConfirmsCommands = confirms
            precondition(store.returnConfirmsCommands == confirms)
            for command in commands {
                let alert = controller.confirmationAlert(for: command)
                alert.layout()
                precondition(alert.buttons.map(\.keyEquivalent) == (confirms ? ["\r", "\u{1b}"] : ["", "\r"]))
            }
        }
        print("Verified command confirmation defaults and cancellation preference")
    }

    private static func verifyComposition(skin: LauncherSkin) {
        let suite = "tokcat.verify.launcher-input.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let wechat = LauncherApplication(url: URL(fileURLWithPath: "/Applications/WeChat.app"), name: "微信")
        let weibo = LauncherApplication(url: URL(fileURLWithPath: "/Applications/Weibo.app"), name: "微博")
        let chrome = LauncherApplication(url: URL(fileURLWithPath: "/Applications/Chrome.app"), name: "Google Chrome")
        var openedURLs: [URL] = []
        var revealedURLs: [URL] = []
        var skyInstructions: [String] = []
        let historyStore = LauncherHistoryStore(defaults: defaults)
        let history = LauncherHistory(entries: [
            LauncherHistoryEntry(text: "微信", application: wechat),
            LauncherHistoryEntry(text: "微博", application: weibo)
        ])
        if skin == .radial { historyStore.save(history) }
        let usageStore = LauncherUsageStore(defaults: defaults)
        let controller = ApplicationLauncherController(historyStore: historyStore,
            positionStore: LauncherWindowPositionStore(defaults: defaults),
            commandStore: LauncherCommandStore(defaults: defaults),
            webShortcutStore: LauncherWebShortcutStore(defaults: defaults),
            translationStore: LauncherTranslationStore(defaults: defaults),
            usageStore: usageStore, dictionaryLookup: { _ in nil },
            sendToSkydive: { skyInstructions.append($0) },
            revealInFinder: { revealedURLs.append($0) },
            openURL: { openedURLs.append($0); return true })
        controller.configurePreview(applications: [wechat, weibo, chrome], query: "", skin: skin)
        let host = NSHostingView(rootView: ApplicationLauncherView(controller: controller))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: controller.panelSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.display()
        host.layoutSubtreeIfNeeded()
        defer { window.close() }
        guard let field = controller.searchField, window.makeFirstResponder(field),
              let editor = field.currentEditor() as? NSTextView else {
            preconditionFailure("Missing native launcher input")
        }
        let notFound = NSRange(location: NSNotFound, length: 0)
        func settle() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            host.layoutSubtreeIfNeeded()
            precondition(controller.searchField === field && field.currentEditor() === editor,
                         "Matching must retain the input field and editor")
        }
        func mark(_ text: Any, length: Int, expected: String, matching application: LauncherApplication?) {
            editor.setMarkedText(text, selectedRange: NSRange(location: length, length: 0), replacementRange: notFound)
            precondition(editor.hasMarkedText(), "Matching must preserve composition")
            precondition(controller.query == expected, "Composition must update the query before confirmation (\(skin))")
            if let application {
                precondition(controller.results.contains(application), "Unconfirmed input must match applications (\(skin))")
            }
            settle()
            precondition(editor.string == expected && editor.hasMarkedText(), "Rendering must preserve unconfirmed text")
            if skin == .radial {
                precondition(controller.radialMarkedRange == editor.markedRange())
                precondition(controller.radialInputSelection == editor.selectedRange())
            }
        }

        // Exercise the native input client directly, with no synthetic change notifications.
        mark("w", length: 1, expected: "w", matching: wechat)
        mark("wei", length: 3, expected: "wei", matching: wechat)
        mark("wei'xin", length: 7, expected: "wei'xin", matching: wechat)
        mark(NSAttributedString(string: "微信"), length: 2, expected: "微信", matching: wechat)
        for selector in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)),
                         #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)),
                         #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:))] {
            precondition(!controller.control(field, textView: editor, doCommandBy: selector),
                         "The input method must retain candidate-selection keys")
        }
        if skin == .radial { precondition(!controller.beginRadialAim(capturePointer: false)) }
        mark("微博", length: 2, expected: "微博", matching: weibo)
        editor.insertText("微博", replacementRange: notFound)
        settle()
        precondition(!editor.hasMarkedText() && controller.query == "微博" && controller.results.first == weibo)

        // Replace a selection, then cancel composition by removing its marked text.
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        mark("chro", length: 4, expected: "chro", matching: chrome)
        editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: notFound)
        settle()
        precondition(controller.query.isEmpty && controller.results.isEmpty && controller.suggestedSearch == nil)
        editor.unmarkText()

        editor.insertText("📌 ", replacementRange: notFound)
        mark("wei'xin", length: 7, expected: "📌 wei'xin", matching: wechat)
        editor.insertText("微信", replacementRange: notFound)
        settle()
        precondition(controller.query == "📌 微信" && controller.results.first == wechat)
        precondition(editor.selectedRange() == NSRange(location: "📌 微信".utf16.count, length: 0))

        func pressArrow(_ key: Int, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
            let character = String(UnicodeScalar(key)!)
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers.union([.function, .numericPad]),
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!
            window.sendEvent(event)
            settle()
        }
        let selectedResult = controller.selectedIndex
        pressArrow(NSRightArrowFunctionKey, code: 124)
        precondition(editor.selectedRange() == NSRange(location: editor.string.utf16.count, length: 0))
        for offset in ["📌 微".utf16.count, "📌 ".utf16.count, "📌".utf16.count, 0, 0] {
            pressArrow(NSLeftArrowFunctionKey, code: 123)
            precondition(editor.selectedRange() == NSRange(location: offset, length: 0), "Left arrow in \(skin)")
        }
        pressArrow(NSRightArrowFunctionKey, code: 124)
        precondition(editor.selectedRange() == NSRange(location: "📌".utf16.count, length: 0), "Right arrow in \(skin)")
        pressArrow(NSRightArrowFunctionKey, code: 124, modifiers: .shift)
        precondition(editor.selectedRange() == NSRange(location: "📌".utf16.count, length: 1))
        precondition(controller.selectedIndex == selectedResult && controller.query == "📌 微信")
        if skin == .radial { precondition(controller.radialIsFollowing) }
        editor.insertText("中", replacementRange: notFound)
        settle()
        precondition(controller.query == "📌中微信" && editor.selectedRange().location == "📌中".utf16.count)

        editor.selectAll(nil)
        editor.insertText("微", replacementRange: notFound)
        settle()
        controller.radialMotion.finishImmediately()
        pressArrow(NSDownArrowFunctionKey, code: 125)
        let lowerResult = controller.selectedIndex
        precondition(lowerResult == (skin == .radial ? 0 : 1) && editor.selectedRange() == NSRange(location: 1, length: 0))
        pressArrow(NSUpArrowFunctionKey, code: 126)
        precondition(controller.selectedIndex != lowerResult && editor.selectedRange() == NSRange(location: 1, length: 0))

        if skin == .radial {
            precondition(controller.radialInputSelected)
            // A non-empty draft may have its insertion point in the middle.
            pressArrow(NSLeftArrowFunctionKey, code: 123)
            pressArrow(NSUpArrowFunctionKey, code: 126)
            precondition(controller.radialInputSelected && controller.query == "微信" && controller.historyRoll?.previous == "微")
            pressArrow(NSUpArrowFunctionKey, code: 126)
            precondition(controller.query == "微博" && controller.historyRoll?.older == true)
            pressArrow(NSUpArrowFunctionKey, code: 126)
            precondition(!controller.radialInputSelected && controller.query == "微博" && controller.isBrowsingHistory)
            pressArrow(NSDownArrowFunctionKey, code: 125)
            precondition(controller.radialInputSelected && controller.query == "微博")
            pressArrow(NSDownArrowFunctionKey, code: 125)
            precondition(controller.query == "微信" && controller.historyRoll?.older == false)
            pressArrow(NSDownArrowFunctionKey, code: 125)
            precondition(controller.radialInputSelected && !controller.isBrowsingHistory && controller.query == "微")
            precondition(editor.selectedRange() == NSRange(location: 0, length: 0))
            pressArrow(NSDownArrowFunctionKey, code: 125)
            precondition(controller.selectedIndex == 0)
            let caret = editor.selectedRange()
            pressArrow(NSRightArrowFunctionKey, code: 124)
            precondition(editor.selectedRange() == caret && !controller.radialInputSelected)
            pressArrow(NSLeftArrowFunctionKey, code: 123)
            precondition(editor.selectedRange() == caret)
        }

        // A normal edit after commitment must still update through AppKit's delegate.
        editor.selectAll(nil)
        editor.insertText("chrome", replacementRange: notFound)
        settle()
        precondition(controller.query == "chrome" && controller.results.first == chrome)
        precondition(openedURLs.isEmpty && historyStore.load().entries == (skin == .radial ? history.entries : []) && usageStore.load().isEmpty,
                     "Matching and confirming candidates must not execute or record launcher actions")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tokcat path \(UUID())", isDirectory: true)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("测 试 #100%.txt")
        try! Data().write(to: file)
        func enterPath(_ text: String, actions: [LauncherFileAction]) {
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: notFound)
            settle()
            precondition(controller.fileURL != nil && controller.results.isEmpty && controller.suggestedSearch == nil)
            precondition(controller.fileActions == actions)
            if skin == .radial {
                precondition(controller.radialInputSelected && controller.radialItems.map(\.title) == actions.map(\.title))
            } else {
                precondition(controller.selectedIndex == 0)
            }
        }
        func pressReturn() {
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
        let beforeSky = historyStore.load()
        for text in ["sky", "SKY  整理  桌面"] {
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: notFound)
            settle()
            precondition(controller.skydiveRequest != nil && controller.suggestedSearch == nil
                         && controller.results.isEmpty && controller.webRequest == nil && controller.dictionaryInput == nil)
            if skin == .radial { precondition(controller.radialItems.map(\.id) == ["skydive"]) }
            pressReturn()
            settle()
        }
        precondition(skyInstructions == ["", "整理  桌面"] && openedURLs.isEmpty && historyStore.load() == beforeSky)
        let preferences = CurrentValueSubject<AppSettings, Never>(
            AppSettings(applicationLauncherEnabled: false, applicationLauncherSkin: skin, skydiveEnabled: false))
        controller.start(settings: preferences.eraseToAnyPublisher())
        precondition(controller.skydiveRequest == nil)
        preferences.value.skydiveEnabled = true
        precondition(controller.skydiveRequest != nil)
        precondition(controller.saveCustomCommands([.init(keyword: "sky", script: "pwd")]) == nil)
        precondition(controller.hasSkydiveKeywordConflict && controller.skydiveRequest == nil)
        precondition(controller.saveCustomCommands([]) == nil)
        precondition(controller.skydiveRequest != nil)
        controller.stop()
        print("Verified \(skin) Skydive routing, history isolation and opt-out")
        enterPath(file.path, actions: [.finder, .defaultApp])
        pressReturn()
        precondition(revealedURLs.map(\.path) == [file.path] && openedURLs.isEmpty)
        enterPath(file.absoluteString, actions: [.finder, .defaultApp])
        if skin == .radial {
            controller.performRadialItem(at: 1)
        } else {
            pressArrow(NSDownArrowFunctionKey, code: 125)
            precondition(controller.selectedIndex == 1)
            pressReturn()
        }
        enterPath("\"\(folder.path)\"", actions: [.finder])
        pressReturn()
        enterPath("~/", actions: [.finder])
        pressReturn()
        precondition(openedURLs.map(\.path) == [file.path, folder.path, NSHomeDirectory()])
        precondition(historyStore.load().entries.first?.text == "~/")
        enterPath(folder.appendingPathComponent("missing").path, actions: [.finder])
        pressReturn()
        precondition(openedURLs.count == 3 && revealedURLs.count == 1 && controller.launchError != nil && historyStore.load().entries.first?.text == "~/")
        openedURLs.removeAll()
        let monitor = TaskMonitorStore()
        let waiting = AgentSession(event: .init(sessionID: "sample", source: .codexCLI,
            timestamp: Date(), kind: .waitingForInput, projectPath: "/tmp/Sample Project"))
        let task = AgentTaskRecord(session: waiting, title: "整理文档")
        monitor.update(sessions: [waiting], tasks: [task], enabled: [.codexCLI])
        controller.taskMonitor = monitor
        var openedTask: String?
        controller.onOpenTask = { openedTask = $0.id }
        for text in ["任务 Sample Project", "待处理", "task missing"] {
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: notFound)
            settle()
            precondition(controller.suggestedSearch == nil && controller.webRequest == nil &&
                         controller.dictionaryInput == nil && controller.results.isEmpty)
            let shouldMatch = text != "task missing"
            precondition(controller.taskResults.count == (shouldMatch ? 1 : 0))
            if skin == .radial { precondition(controller.radialItems.count == controller.taskResults.count) }
            openedTask = nil
            pressReturn()
            settle()
            precondition(openedTask == (shouldMatch ? task.id : nil))
            precondition(openedURLs.isEmpty && historyStore.load().entries.first?.text == "~/")
        }
        print("Verified \(skin) local task search and pending tasks")
        print("Verified \(skin) input composition and opening local paths")

        if skin == .radial {
            editor.selectAll(nil)
            editor.insertText("https://example.org", replacementRange: notFound)
            settle()
            pressArrow(NSDownArrowFunctionKey, code: 125)
            precondition(controller.selectedIndex == 0 && openedURLs.isEmpty)
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            precondition(openedURLs.count == 1 && openedURLs[0].host == "example.org")
            verifyCommandNavigation(controller, openedURLs: { openedURLs })
        }
    }

    private static func verifyCommandNavigation(_ controller: ApplicationLauncherController, openedURLs: () -> [URL]) {
        controller.show()
        defer { controller.dismiss() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        guard let field = controller.searchField, let panel = field.window,
              let editor = field.currentEditor() as? NSTextView else { preconditionFailure("Missing wheel editor") }
        precondition(panel.styleMask.contains(.nonactivatingPanel) && panel.ignoresMouseEvents)
        func send(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags, _ characters: String = "") {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            NSApp.sendEvent(event)
        }
        let openedBefore = openedURLs()
        func commandArrow(_ key: Int, code: UInt16) {
            send(.keyDown, code, [.command, .numericPad, .function], String(UnicodeScalar(key)!))
        }
        func commandUp() {
            send(.flagsChanged, 55, .command)
            commandArrow(NSUpArrowFunctionKey, code: 126)
            send(.flagsChanged, 55, [])
        }

        commandUp()
        precondition(controller.radialInputSelected && controller.query.isEmpty && !controller.isBrowsingHistory)
        editor.insertText("tran+two words", replacementRange: NSRange(location: NSNotFound, length: 0))
        controller.radialMotion.finishImmediately()
        precondition(!panel.ignoresMouseEvents, "Wheel results must remain clickable")
        let caret = editor.selectedRange()
        let upper = controller.radialLayout.neighbor(of: LauncherRadialLayout.inputIndex, direction: .up)
        precondition(upper != LauncherRadialLayout.inputIndex && upper != nil)
        send(.flagsChanged, 55, .command)
        controller.moveRadialAim(dx: 0, dy: LauncherRadialLayout.resultRadius)
        precondition(controller.radialAimIndex == 0)
        commandArrow(NSUpArrowFunctionKey, code: 126)
        send(.flagsChanged, 55, [])
        precondition(controller.selectedIndex == upper && !controller.radialIsAiming && openedURLs() == openedBefore)
        precondition(controller.query == "tran+two words" && !controller.isBrowsingHistory && editor.selectedRange() == caret)

        send(.keyDown, 125, [.numericPad, .function], String(UnicodeScalar(NSDownArrowFunctionKey)!))
        send(.keyDown, 126, [.numericPad, .function], String(UnicodeScalar(NSUpArrowFunctionKey)!))
        precondition(controller.radialInputSelected && controller.isBrowsingHistory)
        let recalled = controller.query
        commandUp()
        precondition(!controller.radialInputSelected && controller.query == recalled && controller.isBrowsingHistory)
        precondition(openedURLs() == openedBefore)
        send(.keyDown, 53, [], "\u{1b}")
        precondition(!panel.isVisible)

        func verifyHeldReturn(query: String, keypad: Bool, select: () -> Void) {
            controller.show()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            guard let input = field.currentEditor() as? NSTextView else { preconditionFailure("Missing wheel editor") }
            input.insertText(query, replacementRange: NSRange(location: NSNotFound, length: 0))
            controller.radialMotion.finishImmediately()
            let before = openedURLs()
            send(.flagsChanged, 55, .command)
            controller.moveRadialAim(dx: 0, dy: LauncherRadialLayout.resultRadius)
            select()
            guard case .web(let request) = controller.radialItems[controller.selectedIndex].action else {
                preconditionFailure("Expected a non-default web result")
            }
            precondition(!controller.radialIsAiming && openedURLs() == before)
            if keypad { send(.keyDown, 76, [.command, .numericPad], "\u{3}") }
            else { send(.keyDown, 36, .command, "\r") }
            precondition(!panel.isVisible && openedURLs() == before + [request.url],
                         "Command-Return must open the highlighted result before Command is released")
            send(.flagsChanged, 55, [])
            precondition(openedURLs() == before + [request.url], "Releasing Command must not execute twice")
        }
        verifyHeldReturn(query: "tran+two words", keypad: false) {
            commandArrow(NSUpArrowFunctionKey, code: 126)
            precondition(controller.selectedIndex == upper)
        }
        verifyHeldReturn(query: "微", keypad: true) {
            commandArrow(NSDownArrowFunctionKey, code: 125)
            precondition(controller.selectedIndex == 0)
            commandArrow(NSRightArrowFunctionKey, code: 124)
            precondition(controller.selectedIndex == 2)
            commandArrow(NSLeftArrowFunctionKey, code: 123)
            precondition(controller.selectedIndex == 0)
            commandArrow(NSLeftArrowFunctionKey, code: 123)
            precondition(controller.selectedIndex == 3)
        }
        print("Verified held Command with arrow keys and Return or keypad Enter")

        controller.show()
        let other = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 120, height: 100),
                             styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 20, y: 20),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: other.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        NSApp.sendEvent(click)
        precondition(!panel.isVisible, "Clicking another tokcat window must dismiss the wheel")
        print("Verified Command-Up skips history, preserves the draft and cancels release-to-execute")
    }
}
#endif
