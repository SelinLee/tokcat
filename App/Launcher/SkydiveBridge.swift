import AppKit
import Security

/// Skydive's composer is a nonactivating panel. Address its own AX tree and PID,
/// never the frontmost app, the general pasteboard or a global Return keystroke.
enum SkydiveBridge {
    private static let hostID = "com.openai.codex"
    private static let skydiveID = "com.openai.sky.dive"

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func requestPermission() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    static func send(_ instruction: String) async throws {
        guard requestPermission() else { throw Failure("请在辅助功能中\n允许 tokcat 后重试") }
        try Task.checkCancellation()
        if let running = try application(skydiveID) {
            let app = element(for: running)
            if composer(in: app) == nil { try showComposer(in: app) }
        } else {
            try await openFromChatGPT()
        }

        // A cold start takes longer than a menu action. Wait for the actual editor.
        var target: NSRunningApplication?
        var requestedFocus = false
        for _ in 0..<80 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if target == nil { target = try application(skydiveID) }
            guard let target, !target.isTerminated else { continue }
            let app = element(for: target)
            guard let field = composer(in: app) else {
                // After completing a task Skydive can leave focus on the panel itself.
                if !requestedFocus, let window = child(app, kAXFocusedUIElementAttribute),
                   title(window) == "Skydive Launcher", let editor = instructions(in: window) {
                    try Task.checkCancellation()
                    requestedFocus = AXUIElementSetAttributeValue(editor, kAXFocusedAttribute as CFString,
                                                                  kCFBooleanTrue) == .success
                }
                continue
            }
            guard !instruction.isEmpty else { return }
            try await submit(instruction, field: field, app: app, target: target)
            return
        }
        throw Failure("未找到输入框\n请先设置 Skydive")
    }

    // Match the running code, not just a bundle ID supplied by another app.
    private static func application(_ id: String) throws -> NSRunningApplication? {
        let matches = NSRunningApplication.runningApplications(withBundleIdentifier: id)
        guard let running = matches.first else { return nil }
        let attributes = [kSecGuestAttributePid as String: running.processIdentifier] as CFDictionary
        var code: SecCode?
        var requirement: SecRequirement?
        let rule = "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"2DC432GLL2\""
        guard matches.count == 1,
              SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecCodeCheckValidity(code, [], requirement) == errSecSuccess else {
            throw Failure("无法验证应用\n请检查 ChatGPT")
        }
        return running
    }

    private static func element(for application: NSRunningApplication) -> AXUIElement {
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return app
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func child(_ element: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = attribute(element, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func title(_ element: AXUIElement) -> String {
        attribute(element, kAXTitleAttribute) as? String ?? ""
    }

    private static func composer(in app: AXUIElement) -> AXUIElement? {
        guard let field = child(app, kAXFocusedUIElementAttribute),
              attribute(field, kAXRoleAttribute) as? String == kAXTextAreaRole,
              attribute(field, kAXDescriptionAttribute) as? String == "Instructions",
              attribute(field, kAXFocusedAttribute) as? Bool == true,
              let window = child(field, kAXWindowAttribute), title(window) == "Skydive Launcher" else { return nil }
        return field
    }

    private static func instructions(in node: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 10 else { return nil }
        if attribute(node, kAXRoleAttribute) as? String == kAXTextAreaRole {
            return attribute(node, kAXDescriptionAttribute) as? String == "Instructions" ? node : nil
        }
        for next in children(node) {
            if let editor = instructions(in: next, depth: depth + 1) { return editor }
        }
        return nil
    }

    private static func showComposer(in app: AXUIElement) throws {
        guard let bar = child(app, kAXMenuBarAttribute),
              let session = children(bar).first(where: { title($0) == "Session" }),
              let menu = children(session).first else { throw Failure("请先在 ChatGPT\n打开 Skydive") }
        // Never toggle an already visible composer closed or stop an active session.
        if let show = children(menu).first(where: { title($0) == "Show Composer" }) {
            try Task.checkCancellation()
            guard AXUIElementPerformAction(show, kAXPressAction as CFString) == .success else {
                throw Failure("无法打开输入框\n请检查 Skydive")
            }
        }
    }

    private static func openFromChatGPT() async throws {
        if try application(hostID) == nil {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: hostID),
                  FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Resources/Skydive.app").path)
            else { throw Failure("请安装支持\nSkydive 的 ChatGPT") }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        guard let host = try application(hostID) else { throw Failure("请先打开 ChatGPT") }
        let app = element(for: host)
        // Electron may not publish the sidebar until an accessibility client requests it.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            try await Task.sleep(nanoseconds: 250_000_000)
            if let running = try application(skydiveID) {
                try showComposer(in: element(for: running))
                return
            }
            guard let window = child(app, kAXMainWindowAttribute)
                ?? (attribute(app, kAXWindowsAttribute) as? [AXUIElement])?.first else { continue }
            var remaining = 1500
            if let button = sidebarButton(window, depth: 0, remaining: &remaining) {
                try Task.checkCancellation()
                guard AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { break }
                return
            }
        }
        throw Failure("请先在 ChatGPT\n侧栏打开 Skydive")
    }

    private static func sidebarButton(_ node: AXUIElement, depth: Int, remaining: inout Int) -> AXUIElement? {
        guard depth < 26, remaining > 0, !Task.isCancelled else { return nil }
        remaining -= 1
        switch attribute(node, kAXRoleAttribute) as? String {
        case kAXButtonRole:
            guard ["Open Skydive", "打开 Skydive"].contains(title(node)),
                  let parent = child(node, kAXParentAttribute),
                  children(parent).contains(where: { attribute($0, kAXRoleAttribute) as? String == kAXPopUpButtonRole })
            else { return nil }
            return node
        case kAXWindowRole, kAXGroupRole, kAXScrollAreaRole, "AXWebArea", kAXSplitGroupRole:
            for next in children(node) where remaining > 0 {
                if let found = sidebarButton(next, depth: depth + 1, remaining: &remaining) { return found }
            }
            return nil
        default: return nil
        }
    }

    private static func submit(_ text: String, field: AXUIElement, app: AXUIElement,
                               target: NSRunningApplication) async throws {
        try Task.checkCancellation()
        guard attribute(field, kAXValueAttribute) as? String == "" else {
            throw Failure("已有草稿\n请先处理原内容")
        }
        guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString) == .success else {
            throw Failure("无法填写指令\n请检查 Skydive")
        }
        try await Task.sleep(nanoseconds: 120_000_000)
        guard !target.isTerminated, let current = composer(in: app), CFEqual(field, current),
              attribute(current, kAXValueAttribute) as? String == text,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false) else {
            throw Failure("未提交指令\n请检查输入框")
        }
        try Task.checkCancellation()
        down.flags = []
        up.flags = []
        down.postToPid(target.processIdentifier)
        up.postToPid(target.processIdentifier)
        // Acknowledge only a cleared editor. Never retry a possibly submitted instruction.
        for _ in 0..<12 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if attribute(field, kAXValueAttribute) as? String == "" { return }
        }
        throw Failure("请检查发送状态\n避免重复提交")
    }
}
