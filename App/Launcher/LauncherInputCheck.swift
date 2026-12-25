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
            usageStore: usageStore, dictionaryLookup: { word in
                word == "photosynthesis" ? String(repeating: "光合作用\n", count: 40) : nil
            },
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
        if skin == .radial {
            let pinyin = "wo'xiang'cha'yi'ge'dan'ci"
            mark(pinyin, length: pinyin.utf16.count, expected: pinyin, matching: nil)
            precondition(controller.isRadialList && field.alphaValue == 1)
            precondition(!controller.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:))))
            controller.toggleRadialList()
            precondition(controller.isRadialList && editor.hasMarkedText())
        }
        mark(NSAttributedString(string: "微信"), length: 2, expected: "微信", matching: wechat)
        if skin == .radial { precondition(controller.showsWheel && field.alphaValue == 0) }
        for selector in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)),
                         #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)),
                         #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:))] {
            precondition(!controller.control(field, textView: editor, doCommandBy: selector),
                         "The input method must retain candidate-selection keys")
        }
        if skin == .radial { precondition(!controller.beginRadialAim()) }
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
        if skin == .radial {
            editor.selectAll(nil)
            editor.insertText("长输入应按实际宽度展开", replacementRange: notFound)
            settle()
            precondition(controller.isRadialList && !LauncherArcText.inputOverflows("abcdefghijk"))
            preferences.value.radialAutoExpand = false
            settle()
            precondition(controller.showsWheel && field.alphaValue == 0)
            controller.toggleRadialList()
            settle()
            precondition(controller.isRadialList && field.alphaValue == 1)
            editor.selectAll(nil)
            editor.deleteBackward(nil)
            settle()
            precondition(controller.showsWheel && controller.query.isEmpty)
            preferences.value.radialAutoExpand = true
        }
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
        // Exercise both the real event monitor and the AppKit window without
        // moving the user's system pointer.
        let screen = panel.screen!.visibleFrame
        let firstPoint = CGPoint(x: screen.midX, y: screen.maxY - 105)
        let secondPoint = CGPoint(x: screen.midX + 64, y: screen.maxY - 165)
        func movePointer(_ point: CGPoint) {
            controller.previewPointer = point
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: panel.convertPoint(fromScreen: point),
                modifierFlags: controller.radialIsAiming ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
            NSApp.sendEvent(event)
        }
        defer { controller.previewPointer = nil }
        let center = CGPoint(x: screen.midX, y: screen.midY)
        movePointer(center)
        func aimPoint(_ offset: CGPoint) -> CGPoint {
            CGPoint(x: panel.frame.midX + offset.x * controller.radialScale,
                    y: panel.frame.midY - offset.y * controller.radialScale)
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
        movePointer(aimPoint(CGPoint(x: 0, y: LauncherRadialLayout.resultRadius)))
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
            controller.previewPointer = center
            controller.show()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            guard let input = field.currentEditor() as? NSTextView else { preconditionFailure("Missing wheel editor") }
            input.insertText(query, replacementRange: NSRange(location: NSNotFound, length: 0))
            controller.radialMotion.finishImmediately()
            let before = openedURLs()
            send(.flagsChanged, 55, .command)
            movePointer(aimPoint(CGPoint(x: 0, y: LauncherRadialLayout.resultRadius)))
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

        controller.previewPointer = center
        controller.show()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        guard let aimEditor = field.currentEditor() as? NSTextView else { preconditionFailure("Missing aim editor") }
        aimEditor.insertText("example.org", replacementRange: NSRange(location: NSNotFound, length: 0))
        controller.radialMotion.finishImmediately()
        let beforeAim = openedURLs()
        let edge = CGPoint(x: center.x, y: screen.minY + 12 + controller.panelSize.height / 2 - 76)
        movePointer(edge)
        send(.flagsChanged, 55, .command)
        precondition(controller.radialIsAiming && controller.radialAimIndex == nil)
        send(.flagsChanged, 55, [])
        precondition(openedURLs() == beforeAim && panel.isVisible && controller.rayEndpoint == nil)

        movePointer(center)
        send(.flagsChanged, 55, .command)
        let fixed = panel.frame
        func point(_ offset: CGPoint, checkPixels: Bool = false) {
            let mouse = aimPoint(offset)
            movePointer(mouse)
            precondition(controller.radialIsAiming && panel.frame == fixed && field.currentEditor() === aimEditor)
            precondition(controller.radialAimIndex == controller.radialLayout.hitTest(offset, aiming: true))
            guard let end = controller.rayEndpoint else { preconditionFailure("No ray") }
            precondition(hypot(end.x - mouse.x, end.y - mouse.y) < 0.5, "Tip \(end) missed pointer \(mouse)")
            guard checkPixels else { return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            guard let ray = NSApp.windows.first(where: { $0.isVisible && $0.contentView is NSHostingView<LauncherPrismaticRay> }),
                  ray.ignoresMouseEvents, let host = ray.contentView,
                  let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { preconditionFailure("Missing ray layer") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let local = host.convert(ray.convertPoint(fromScreen: mouse), from: nil)
            let x = Int(local.x * CGFloat(bitmap.pixelsWide) / host.bounds.width)
            let y = Int(local.y * CGFloat(bitmap.pixelsHigh) / host.bounds.height)
            let alpha = bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0
            precondition((bitmap.colorAt(x: 2, y: 2)?.alphaComponent ?? 1) < 0.01)
            precondition(alpha > 0.8, "Unlit ray tip at \(local), alpha \(alpha)")
        }
        point(CGPoint(x: 0, y: 40), checkPixels: true)
        point(CGPoint(x: 16, y: -132))
        point(CGPoint(x: fixed.width / 2 + 95, y: 44), checkPixels: true)
        point(CGPoint(x: 0, y: -132), checkPixels: true)
        // A release may arrive before the final movement event.
        controller.previewPointer = aimPoint(CGPoint(x: 0, y: 76))
        send(.flagsChanged, 55, [])
        precondition(openedURLs().count == beforeAim.count + 1 && openedURLs().last?.host == "example.org")
        precondition(!panel.isVisible && controller.rayEndpoint == nil && !controller.radialIsAiming)
        print("Verified screen-edge Command tap, actual ray pixels at the pointer, overshoot, reversal and release")

        controller.show()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        guard let input = field.currentEditor() as? NSTextView else { preconditionFailure("Missing list editor") }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let motion = controller.layoutMotion
        func waitFor(_ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(2)
            while !condition() && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.006))
            }
            precondition(condition(), "The live layout transition did not reach the requested phase")
        }
        func settle() {
            waitFor { !motion.isActive || motion.destinationIsList == controller.isRadialList }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            panel.contentView?.layoutSubtreeIfNeeded()
            precondition(controller.searchField === field && field.currentEditor() === input)
            precondition(abs(panel.frame.width - controller.panelSize.width) <= 1)
            precondition(abs(panel.frame.height - controller.panelSize.height) <= 1)
        }
        func replace(_ string: String) {
            input.selectAll(nil)
            input.insertText(string, replacementRange: NSRange(location: NSNotFound, length: 0))
            settle()
            precondition(input.string == string && controller.query == string)
        }
        func tab() {
            send(.keyDown, 48, [], "\t")
            settle()
        }
        func verifyBelow(_ point: CGPoint) {
            precondition(controller.radialIsFollowing && controller.isRadialList)
            let top = panel.frame.maxY - controller.backdropMargins.height
            precondition(abs(panel.frame.midX - point.x) <= 1 && abs(point.y - top - LauncherLayout.listPointerGap) <= 1,
                         "List must stay centered below \(point), got \(panel.frame)")
        }
        func verifyStar(_ pointer: CGPoint) {
            guard animate else { return }
            waitFor {
                guard let star = motion.starPosition else { return false }
                return hypot(star.x - pointer.x, star.y - pointer.y) < 1
            }
        }
        controller.previewPointer = firstPoint
        func verifyCaretVisible() {
            let bounds = panel.convertToScreen(field.convert(field.bounds, to: nil))
            let caret = input.firstRect(forCharacterRange: input.selectedRange(), actualRange: nil)
            precondition(bounds.insetBy(dx: -1, dy: -1).contains(CGPoint(x: caret.midX, y: caret.midY)),
                         "The insertion point \(caret) must stay visible in \(bounds)")
        }
        let beforeList = openedURLs()
        precondition(controller.showsWheel && controller.radialCanvas.entries.isEmpty)
        tab()
        waitFor { !motion.isActive }
        precondition(controller.isRadialList && controller.radialList?.items.isEmpty == true)
        tab()
        waitFor { !motion.isActive }
        precondition(controller.showsWheel && controller.radialCanvas.entries.isEmpty && input.string.isEmpty)
        print("Verified empty wheel and field round trip with Tab")
        replace("tran 冬天")
        precondition(controller.showsWheel && controller.radialPressure == 0)
        replace("tran 冬天的阳光")
        let tension = controller.radialPressure
        precondition(tension > 0 && controller.showsWheel)
        replace("tran 冬天的阳光很")
        precondition(controller.radialPressure > tension && controller.showsWheel)
        let wheelFrame = panel.frame
        input.insertText("暖", replacementRange: NSRange(location: NSNotFound, length: 0))
        if animate {
            precondition(motion.isActive && motion.destinationIsList && controller.showsWheel)
            precondition(panel.frame == wheelFrame && panel.contentView?.alphaValue == 1)
            waitFor { motion.phase > 0.15 }
            precondition(controller.showsWheel && panel.frame == wheelFrame)
            verifyStar(firstPoint)
            precondition(panel.contentView?.layer?.mask?.contents != nil)
            let pose = motion.phase
            send(.keyDown, 48, [], "\t")
            precondition(motion.phase == pose && !motion.destinationIsList && panel.frame == wheelFrame)
            waitFor { motion.phase < pose }
            send(.keyDown, 48, [], "\t")
            waitFor { controller.isRadialList }
            precondition(panel.contentView?.alphaValue == 0 && motion.phase < 0.64)
            precondition(controller.searchField === field && field.currentEditor() === input)
            print("Playback active at first handoff: \(motion.compositedHandoffs)")
            print("Verified live wheel masking and invisible layout handoff without moving the field early")
        }
        settle()
        precondition(input.string == "tran 冬天的阳光很暖")
        precondition(controller.isRadialList && controller.radialPressure == 0)
        verifyBelow(firstPoint)
        movePointer(secondPoint)
        verifyBelow(secondPoint)
        verifyStar(secondPoint)
        replace("tran 冬天的阳光很")
        precondition(controller.showsWheel && controller.radialPressure > tension)
        replace("微")
        precondition(controller.radialPressure == 0)
        let originalIDs = controller.radialItems.map(\.id)
        precondition(controller.beginRadialAim())
        movePointer(aimPoint(CGPoint(x: 0, y: LauncherRadialLayout.resultRadius)))
        precondition(controller.radialAimIndex == 0)
        movePointer(secondPoint)
        tab()
        precondition(controller.radialList?.items.map(\.id) == originalIDs && !controller.radialIsAiming)
        precondition(!panel.ignoresMouseEvents)
        verifyBelow(secondPoint)
        precondition(controller.layoutMotion.isActive == animate)
        if animate {
            RunLoop.main.run(until: Date().addingTimeInterval(0.10))
            let phase = controller.layoutMotion.phase
            precondition(phase > 0 && phase < 1)
            send(.keyDown, 48, [], "\t")
            precondition(motion.phase == phase && !motion.destinationIsList && controller.isRadialList)
            waitFor { motion.phase < phase }
            let reverse = controller.layoutMotion.phase
            precondition(reverse < phase)
            send(.keyDown, 48, [], "\t")
            precondition(motion.phase == reverse && motion.destinationIsList && controller.isRadialList)
            waitFor { motion.phase >= 0.79 }
            precondition(panel.contentView?.layer?.mask?.contents != nil)
            let listFrame = panel.frame
            waitFor { !motion.isActive }
            precondition(panel.contentView?.alphaValue == 1 && panel.contentView?.layer?.mask == nil)
            precondition(panel.frame == listFrame && field.currentEditor() === input)
            let ticks = controller.layoutMotion.frameTimes
            let intervals = zip(ticks, ticks.dropFirst()).map { ($1 - $0) * 1000 }.sorted()
            if !intervals.isEmpty {
                print(String(format: "Layout timer: %d refreshes, median %.1f ms, max %.1f ms",
                             ticks.count, intervals[intervals.count / 2], intervals.last!))
            }
            print("Playback active at Tab handoff: \(motion.compositedHandoffs)")
            print("Verified reversible wheel/list motion and uninterrupted native editing")
        }
        movePointer(firstPoint)
        verifyBelow(firstPoint)
        send(.flagsChanged, 55, .command)
        precondition(!controller.radialIsAiming && !controller.radialIsFollowing)
        let pinned = panel.frame
        movePointer(secondPoint)
        precondition(panel.frame == pinned)
        send(.flagsChanged, 55, [])
        verifyBelow(secondPoint)
        let lowPoint = CGPoint(x: screen.midX, y: screen.minY + 190)
        movePointer(lowPoint)
        verifyBelow(lowPoint)
        precondition(controller.radialList?.visibleRows == 1)
        movePointer(CGPoint(x: screen.minX + 1, y: screen.minY + 1))
        precondition(screen.insetBy(dx: -1, dy: -1).contains(panel.frame))
        movePointer(firstPoint)
        verifyBelow(firstPoint)
        precondition(controller.radialList?.visibleRows == originalIDs.count)
        print("Verified pointer tracking during the burst and after Tab, Command pinning and screen-edge clamping")
        for index in originalIDs.indices {
            send(.keyDown, 125, [.numericPad, .function], String(UnicodeScalar(NSDownArrowFunctionKey)!))
            precondition(controller.selectedIndex == index)
        }
        movePointer(lowPoint)
        settle()
        verifyBelow(lowPoint)
        let lastOffset = CGFloat(originalIDs.count - 1) * LauncherLayout.rowHeight
        precondition(abs(controller.radialListScroll - lastOffset) <= 1,
                     "The selected item must stay visible when the list shrinks, offset \(controller.radialListScroll)")
        movePointer(firstPoint)
        settle()
        precondition(controller.selectedIndex == originalIDs.count - 1 && controller.radialListScroll <= 1)
        print("Verified the selected row stays visible as the user moves toward and away from the Dock")
        tab()
        precondition(controller.showsWheel && controller.selectedIndex == originalIDs.count - 1)
        let longText = "tran " + String(repeating: "好天气 ☀️ sunny ", count: 30)
        replace(longText)
        let expandedHeight = controller.inputHeight
        precondition(controller.isRadialList && expandedHeight > LauncherLayout.inputHeight)
        precondition(input.selectedRange().location == longText.utf16.count)
        verifyCaretVisible()
        let selection = (longText as NSString).range(of: "☀️ sunny")
        input.setSelectedRange(selection)
        tab()
        precondition(controller.showsWheel && input.selectedRange() == selection)
        tab()
        precondition(controller.isRadialList && input.selectedRange() == selection)
        replace("tran photosynthesis")
        verifyCaretVisible()
        precondition(controller.inputHeight < expandedHeight && !controller.isLookingUpDictionary)
        input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let deadline = Date().addingTimeInterval(2)
        while controller.isLookingUpDictionary, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        settle()
        precondition(controller.showsDictionaryDefinition && controller.radialList?.definitionHeight == controller.translationContentHeight)
        movePointer(CGPoint(x: screen.midX, y: screen.minY + 335))
        precondition(controller.radialList!.definitionHeight < controller.translationContentHeight)
        movePointer(firstPoint)
        verifyBelow(firstPoint)
        precondition(controller.radialList!.definitionHeight == controller.translationContentHeight)
        precondition(controller.radialList?.items.map(\.id) == ["definition", "web-translations", "web-search"])
        precondition(controller.radialPreviewState["readingVisible"] as? Bool == false)
        tab()
        precondition(controller.showsWheel && controller.radialPreviewState["readingVisible"] as? Bool == true)
        send(.flagsChanged, 55, .command)
        movePointer(aimPoint(controller.radialLayout.slots[1].center))
        precondition(controller.radialAimIndex == 1 && controller.rayEndpoint != nil)
        let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                             wheel1: -64, wheel2: 0, wheel3: 0)!
        scroll.flags = .maskCommand
        NSApp.sendEvent(NSEvent(cgEvent: scroll)!)
        precondition(controller.radialIsReading && controller.rayEndpoint == nil && controller.radialAimIndex == nil)
        precondition((controller.radialPreviewState["readingScroll"] as? CGFloat ?? 0) > 0)
        send(.flagsChanged, 55, [])
        precondition(controller.showsDictionaryDefinition && !controller.radialIsAiming && openedURLs() == beforeList)
        print("Verified Command-scroll dismisses the ray and reads definitions without selecting on release")
        movePointer(firstPoint)
        tab()
        precondition(controller.showsDictionaryDefinition && controller.radialPreviewState["readingVisible"] as? Bool == false)
        replace("tran " + String(repeating: "next sentence ", count: 40))
        precondition(controller.inputHeight == expandedHeight && controller.dictionaryDefinition == nil)
        verifyCaretVisible()
        controller.navigateRadial(.down)
        controller.navigateRadial(.down)
        precondition(controller.selectedIndex == 1 && openedURLs() == beforeList)
        input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(openedURLs().count == beforeList.count + 1 && openedURLs().last?.host == "www.bing.com")
        precondition(!controller.layoutMotion.isActive && panel.contentView?.alphaValue == 1)
        print("Verified wheel/list switching, live composition, selection, long input, inline dictionary and web translation")

        controller.show()
        precondition(controller.showsWheel && controller.radialIsFollowing)
        if animate, let editor = controller.searchField?.currentEditor() as? NSTextView {
            func edit(_ text: String) {
                editor.selectAll(nil)
                editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            edit("tran 一次输入足够长的内容以展开输入框")
            waitFor { motion.phase > 0.14 }
            edit("tran 输入时继续打字，候选仍然可以变化")
            waitFor { !motion.isActive }
            let beforeClear = panel.frame
            precondition(controller.isRadialList && controller.query == editor.string)
            edit("")
            waitFor { motion.phase < 0.84 }
            precondition(!motion.destinationIsList && controller.isRadialList && controller.query.isEmpty)
            precondition(panel.frame == beforeClear && controller.panelSize == beforeClear.size)
            waitFor { !controller.isRadialList }
            // Reverse once on each side of the hidden move.
            send(.keyDown, 48, [], "\t")
            waitFor { controller.isRadialList }
            send(.keyDown, 48, [], "\t")
            waitFor { !motion.isActive }
            precondition(controller.showsWheel && panel.contentView?.alphaValue == 1)
            precondition(panel.contentView?.layer?.mask == nil && controller.searchField?.currentEditor() === editor)
            print("Verified continued typing, clearing the list and reversing during the hidden handoff")
        }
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
