import AppKit
import SwiftUI

/// A ray may extend past the wheel. Keep it in a transparent, click-through
/// window so the wheel and its field editor stay fixed while the cursor moves.
@MainActor
final class LauncherRadialPointer {
    private var overlay: NSPanel?
    private var host: NSHostingView<LauncherPrismaticRay>?

    func show(over wheel: NSPanel, at pointer: CGPoint, style: LauncherCyberStyle) {
        let center = CGPoint(x: wheel.frame.midX, y: wheel.frame.midY)
        guard hypot(pointer.x - center.x, pointer.y - center.y) > 2 else { hide(); return }

        // Grow only on excursions beyond the window, with room for the glow.
        var frame = wheel.frame.insetBy(dx: -24, dy: -24)
        if let overlay, overlay.isVisible { frame = overlay.frame }
        if !frame.insetBy(dx: 12, dy: 12).contains(pointer) {
            frame = frame.union(CGRect(origin: pointer, size: .zero).insetBy(dx: -80, dy: -80))
        }
        let window = overlay ?? makeWindow(frame: frame.integral)
        if window.level != wheel.level { window.level = wheel.level }
        if window.frame != frame.integral { window.setFrame(frame.integral, display: false) }
        let origin = CGPoint(x: center.x - window.frame.minX, y: window.frame.maxY - center.y)
        let tip = CGPoint(x: pointer.x - window.frame.minX, y: window.frame.maxY - pointer.y)
        let ray = LauncherPrismaticRay(origin: origin, end: tip, style: style)
        if let host {
            host.rootView = ray
        } else {
            let host = NSHostingView(rootView: ray)
            host.sizingOptions = []
            window.contentView = host
            self.host = host
        }
        if !window.isVisible { window.order(.above, relativeTo: wheel.windowNumber) }
    }

    private func makeWindow(frame: CGRect) -> NSPanel {
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        overlay = window
        return window
    }

    func hide() {
        if overlay?.isVisible == true { overlay?.orderOut(nil) }
    }

    #if DEBUG
    var endpoint: CGPoint? {
        guard let window = overlay, window.isVisible, let host else { return nil }
        return window.convertPoint(toScreen: host.convert(host.rootView.end, to: nil))
    }
    #endif
}
