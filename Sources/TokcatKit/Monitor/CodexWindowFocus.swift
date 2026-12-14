import CoreGraphics
import Foundation

/// Codex saves a profile-wide route. A hidden window might be an Electron
/// helper or a real conversation. Never inspect window names or pixels.
public struct CodexWindowFocus: Equatable, Sendable {
    public let visibleID: CGWindowID
    public let hasOtherWindows: Bool
    public var singleID: CGWindowID? { hasOtherWindows ? nil : visibleID }

    public static func singleWindowID(processID: pid_t) -> CGWindowID? {
        current(processID: processID)?.singleID
    }

    public static func current(processID: pid_t) -> Self? {
        current(processID: processID) { options in
            CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
        }
    }

    static func current(processID: pid_t, windows: (CGWindowListOption) -> [[String: Any]]?) -> Self? {
        guard processID > 0,
              let visible = windows([.optionOnScreenOnly, .excludeDesktopElements]) else { return nil }
        var selected: CGWindowID?
        // On-screen windows are ordered front to back. An unrelated normal
        // window above Codex or a second Codex surface makes focus ambiguous.
        for entry in visible {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  let alpha = entry[kCGWindowAlpha as String] as? Double else { return nil }
            if alpha <= 0 { continue }
            if pid != processID {
                if layer == 0 && selected == nil { return nil }
                continue
            }
            guard selected == nil, layer == 0,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID,
                  isMainWindowSize(entry) == true else { return nil }
            selected = id
        }
        // A second window on another Space or minimized in the Dock can also
        // own the saved route. Exclude thin, off-screen Electron helper strips.
        guard let selected, let all = windows([.excludeDesktopElements]) else { return nil }
        var found = false
        var hasOtherWindows = false
        for entry in all where entry[kCGWindowOwnerPID as String] as? pid_t == processID {
            guard let layer = entry[kCGWindowLayer as String] as? Int else { return nil }
            guard layer == 0 else { continue }
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let large = isMainWindowSize(entry) else { return nil }
            if id == selected {
                guard large, entry[kCGWindowIsOnscreen as String] as? Bool == true else { return nil }
                found = true
            } else if entry[kCGWindowIsOnscreen as String] as? Bool == true {
                return nil
            } else if large {
                hasOtherWindows = true
            }
        }
        return found ? Self(visibleID: selected, hasOtherWindows: hasOtherWindows) : nil
    }

    private static func isMainWindowSize(_ entry: [String: Any]) -> Bool? {
        guard let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return rect.width >= 320 && rect.height >= 200
    }
}
