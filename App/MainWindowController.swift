import AppKit
import SwiftUI
import Combine

/// Owns the single reusable main window (task monitor, usage and settings).
/// Works with an accessory menu-bar app via a dedicated `NSWindowController`.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: MainWindowController?

    /// Survives `show(...)` calls so we don't tear down SwiftUI state on every open.
    private let tabHolder: MainTabHolder
    private let model: AppModel

    private init(model: AppModel, tabHolder: MainTabHolder) {
        self.model = model
        self.tabHolder = tabHolder
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "tokcat"
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1180, height: 780))
        window.minSize = NSSize(width: 900, height: 620)
        // Match MonitorTheme paper surface (avoid default system mid-gray).
        window.backgroundColor = NSColor(name: nil, dynamicProvider: { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark
                ? NSColor(calibratedRed: 0.090, green: 0.082, blue: 0.110, alpha: 1)
                : NSColor(calibratedRed: 0.965, green: 0.953, blue: 0.933, alpha: 1)
        })
        window.center()
        window.contentView = NSHostingView(
            rootView: MainView(model: model, tabHolder: tabHolder)
        )
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func show(model: AppModel, tab: MainTab = .tasks) {
        if shared == nil {
            shared = MainWindowController(model: model, tabHolder: MainTabHolder(tab: tab))
        }
        guard let controller = shared, let window = controller.window else { return }
        // Switch tab without rebuilding the hosting tree.
        controller.tabHolder.tab = tab
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        controller.setWindowVisible(true)
    }

    private func setWindowVisible(_ visible: Bool) {
        guard tabHolder.isWindowVisible != visible else { return }
        tabHolder.isWindowVisible = visible
        if !visible { model.usageDashboard.hide() }
    }

    func windowWillClose(_ notification: Notification) { setWindowVisible(false) }
    func windowDidMiniaturize(_ notification: Notification) { setWindowVisible(false) }
    func windowDidDeminiaturize(_ notification: Notification) { setWindowVisible(true) }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        setWindowVisible(window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible))
    }
}

/// Shared tab selection between menu-bar open actions and the main window UI.
@MainActor
final class MainTabHolder: ObservableObject {
    @Published var tab: MainTab
    @Published var isWindowVisible = false

    init(tab: MainTab) {
        self.tab = tab
    }
}
