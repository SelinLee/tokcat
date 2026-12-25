import AppKit
import Combine

/// The panel stays in its original position until the last grain has left it.
/// Only stars are drawn in the second window. The same native field editor
/// remains first responder through the hidden layout change.
@MainActor
final class LauncherLayoutMotion {
    private weak var controller: ApplicationLauncherController?
    private weak var owner: NSPanel?
    private var overlay: NSPanel?
    private let surface = LauncherBurstSurface()
    private let mask = CALayer()
    private var clock: AnyCancellable?
    private var pendingLayout: (() -> Void)?
    private var preparingEndpoint = false
    private var lastTick: TimeInterval = 0
    private var frame = CGRect.zero
    private(set) var destinationIsList = false
    private(set) var phase: CGFloat = 0
    var isActive: Bool { clock != nil }
    // 32 frames at 60 Hz, with eight full intervals for the hidden layout.
    static let duration: TimeInterval = 32.0 / 60.0
    private static let handoff: CGFloat = 0.46
    #if DEBUG
    private(set) var frameTimes: [CFTimeInterval] = []
    private(set) var compositedHandoffs = 0
    var starPosition: CGPoint? {
        guard let overlay else { return nil }
        let p = surface.starPosition
        return CGPoint(x: overlay.frame.minX + p.x, y: overlay.frame.maxY - p.y)
    }
    #endif

    func start(_ controller: ApplicationLauncherController, panel: NSPanel, toList: Bool,
               apply: @escaping () -> Void) {
        self.controller = controller
        owner = panel
        destinationIsList = toList
        pendingLayout = apply
        phase = toList ? 0 : 1
        lastTick = 0
        #if DEBUG
        frameTimes = []
        compositedHandoffs = 0
        #endif
        let frame = panel.frame
        let light = controller.cyberBackdropIsLight ?? (panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua)
        let burst = LauncherLayoutBurst(wheel: controller.burstEndpoint(list: false, panelFrame: frame),
                                        list: controller.burstEndpoint(list: true, panelFrame: frame),
                                        ink: .init(.init(lightBackdrop: light, palette: controller.palette)))
        if overlay == nil {
            let window = NSPanel(contentRect: burst.bounds,
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.hidesOnDeactivate = false
            window.ignoresMouseEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.level = panel.level
            window.contentView = surface
            overlay = window
        }
        self.frame = frame
        overlay?.setFrame(burst.bounds, display: false)
        surface.prepare(burst, screen: panel.screen)
        present()
        overlay?.order(.above, relativeTo: panel.windowNumber)
        clock = LauncherRadialMotion.displayClock(screen: panel.screen, highRefresh: true) { [weak self] in self?.tick() }
    }

    func redirect(toList: Bool, apply: @escaping () -> Void) {
        // Never reseed a flight on Tab or a keystroke. Deferred work reads
        // the latest query when it is safe to move the real content.
        destinationIsList = toList
        pendingLayout = apply
    }

    private func checkDestination() {
        guard let controller, let panel = owner, let overlay, let burst = surface.burst else { return }
        frame = panel.frame
        preparingEndpoint = false
        let list = controller.isRadialList
        let actual = controller.burstEndpoint(list: list, panelFrame: frame)
        guard let next = burst.retarget(actual, isList: list, overlay: overlay.frame, phase: phase) else { return }
        if overlay.frame != next.bounds {
            overlay.disableScreenUpdatesUntilFlush()
            overlay.setFrame(next.bounds, display: false)
        }
        surface.prepare(next, screen: panel.screen, prefetch: phase < 0.3 || phase > 0.7)
    }

    private func tick() {
        guard owner?.isVisible == true, let controller else { finish(commit: false); return }
        let now = CACurrentMediaTime()
        // Match the compositor's clock through the layout change, including
        // time spent wrapping text while the app's main run loop is busy.
        let delta = now - lastTick
        let dt = lastTick == 0 ? 1.0 / 60 : (surface.playing ? delta : min(1.0 / 40, delta))
        lastTick = now
        #if DEBUG
        frameTimes.append(now)
        #endif
        phase = min(1, max(0, phase + (destinationIsList ? dt : -dt) / Self.duration))
        if phase == (destinationIsList ? 1 : 0) { finish(); return }
        // Spend separate refreshes on the hidden resize and particle
        // geometry. AppKit can wrap and scroll the field between the two.
        let elapsed = destinationIsList ? phase : 1 - phase
        if controller.isRadialList != destinationIsList, elapsed >= Self.handoff {
            #if DEBUG
            if surface.playing { compositedHandoffs += 1 }
            #endif
            setVisibility(0, image: nil)
            preparingEndpoint = true
            // setFrame can call followPanel synchronously. The change of
            // layout is not a pointer delta, including on a rapid reversal.
            frame = .null
            let apply = pendingLayout
            pendingLayout = nil
            apply?()
            if let owner { frame = owner.frame }
            owner?.contentView?.layoutSubtreeIfNeeded()
            // Typing can move the caret while the narrow editor still has the
            // wheel's width. Recompute its scroll offset after wrapping changes.
            if controller.isRadialList, let editor = controller.searchField?.currentEditor() as? NSTextView {
                editor.scrollRangeToVisible(editor.selectedRange())
            }
        }
        if preparingEndpoint, elapsed >= LauncherBurstSurface.crossing.upperBound {
            checkDestination()
        }
        present()
    }

    private func present() {
        guard let burst = surface.burst, let overlay, let controller else { return }
        let progress = LauncherDissolve.progress(at: phase)
        let end = phase < 0.5 ? burst.wheel : burst.list
        setVisibility(LauncherDissolve.opacity(progress), image: end.dissolve.mask(at: progress))
        let mouse = controller.pointerLocation
        let point = CGPoint(x: mouse.x - overlay.frame.minX, y: overlay.frame.maxY - mouse.y)
        surface.show(phase: phase, forward: destinationIsList, pointer: point)
    }

    private func setVisibility(_ alpha: CGFloat, image: CGImage?) {
        guard let panel = owner, let view = panel.contentView else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let image, let layer = view.layer {
            mask.frame = layer.bounds
            mask.contents = image
            if layer.mask !== mask { layer.mask = mask }
        } else if view.layer?.mask === mask {
            view.layer?.mask = nil
            mask.contents = nil
        }
        if view.alphaValue != alpha { view.alphaValue = alpha }
        panel.childWindows?.first { $0 is LauncherDictionaryPanel }?.alphaValue = alpha
        CATransaction.commit()
    }

    func followPanel(to next: CGRect, isList: Bool) {
        guard isActive, let overlay, !frame.isNull, controller?.isRadialList == isList, frame != next else { return }
        let dx = next.midX - frame.midX
        let dy = isList ? next.maxY - frame.maxY : next.midY - frame.midY
        overlay.setFrameOrigin(CGPoint(x: overlay.frame.minX + dx, y: overlay.frame.minY + dy))
        let resized = frame.size != next.size
        frame = next
        if resized && !preparingEndpoint {
            checkDestination()
            present()
        }
    }

    func finish(commit: Bool = true) {
        guard owner != nil || isActive else { return }
        clock = nil
        preparingEndpoint = false
        let apply = pendingLayout
        pendingLayout = nil
        if commit { apply?() }
        setVisibility(1, image: nil)
        owner = nil
        controller = nil
        overlay?.orderOut(nil)
        surface.reset()
    }
}
