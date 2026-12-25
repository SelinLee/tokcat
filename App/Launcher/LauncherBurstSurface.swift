import AppKit
import IOSurface

/// Only the middle of a flight needs independent playback. While SwiftUI
/// lays out the real controls the compositor runs the same particle solver's
/// precomputed frames. Live drawing is used on either side of that interval.
@MainActor
final class LauncherBurstSurface: NSView {
    static let crossing: ClosedRange<CGFloat> = 0.375...0.625
    private let playback = CALayer()
    private let beacon = CALayer()
    private var tiles = [NSValue]()
    private var rendering: Task<Void, Never>?
    private var phase: CGFloat = 0
    private var playingForward: Bool?
    var playing: Bool { playingForward != nil }
    private(set) var burst: LauncherLayoutBurst?
    #if DEBUG
    var starPosition: CGPoint { beacon.position }
    #endif
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        playback.isHidden = true
        beacon.isHidden = true
        layer?.addSublayer(playback)
        layer?.addSublayer(beacon)
    }

    required init?(coder: NSCoder) { fatalError() }

    func prepare(_ burst: LauncherLayoutBurst, screen: NSScreen?, prefetch: Bool = true) {
        reset()
        self.burst = burst
        let scale = screen?.backingScaleFactor ?? 2
        let size = CGSize(width: 64, height: 64)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        beacon.bounds = CGRect(origin: .zero, size: size)
        beacon.contents = Self.image(size, scale: scale) { context in
            LauncherBurstParticle.drawBeacon(at: CGPoint(x: 32, y: 32), radius: 29,
                                              colors: burst.ink.palette, in: context)
        }
        CATransaction.commit()
        guard prefetch else { return }
        let range = Self.crossing
        let duration = LauncherLayoutMotion.duration * (range.upperBound - range.lowerBound)
        let hz = min(120, max(60, screen?.maximumFramesPerSecond ?? 60))
        let steps = Int((duration * Double(hz)).rounded())
        rendering = Task { [weak self] in
            let job = Task.detached(priority: .userInitiated) {
                Self.renderFlight(burst, range: range, steps: steps, scale: scale)
            }
            let flight = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            guard !Task.isCancelled, let self, let flight else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.playback.contents = flight.sheet
            self.tiles = flight.rects.map { NSValue(rect: $0) }
            CATransaction.commit()
        }
    }

    // Draw into one shared texture off the main thread. At the handoff
    // Core Animation only needs a sequence of normalized tile coordinates.
    private struct Flight {
        let sheet: IOSurface
        let rects: [CGRect]
    }

    private nonisolated static func renderFlight(_ burst: LauncherLayoutBurst, range: ClosedRange<CGFloat>,
                                                 steps: Int, scale: CGFloat) -> Flight? {
        let size = burst.bounds.size
        let cols = Int(ceil(sqrt(CGFloat(steps + 1))))
        let rows = (steps + cols) / cols
        let width = size.width * CGFloat(cols), height = size.height * CGFloat(rows)
        // Bound temporary storage for large dictionaries and Retina screens.
        let resolution = min(scale, sqrt(12_000_000 / (width * height)), 4096 / max(width, height))
        let w = Int(size.width * resolution), h = Int(size.height * resolution)
        let properties: [IOSurfacePropertyKey: Any] = [
            .width: w * cols, .height: h * rows, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA
        ]
        guard !Task.isCancelled, let sheet = IOSurface(properties: properties),
              sheet.lock(options: [], seed: nil) == 0 else { return nil }
        defer { sheet.unlock(options: [], seed: nil) }
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let cg = CGContext(data: sheet.baseAddress, width: sheet.width, height: sheet.height,
                                 bitsPerComponent: 8, bytesPerRow: sheet.bytesPerRow,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags) else { return nil }
        cg.clear(CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height))
        cg.translateBy(x: 0, y: CGFloat(sheet.height))
        cg.scaleBy(x: 1, y: -1)
        var rects = [CGRect]()
        for i in 0...steps {
            if Task.isCancelled { return nil }
            let tile = CGRect(x: i % cols * w, y: i / cols * h, width: w, height: h)
            rects.append(tile.applying(CGAffineTransform(scaleX: 1 / CGFloat(sheet.width), y: 1 / CGFloat(sheet.height))))
            cg.saveGState()
            cg.clip(to: tile)
            cg.translateBy(x: tile.minX, y: tile.minY)
            cg.scaleBy(x: tile.width / size.width, y: tile.height / size.height)
            let phase = range.lowerBound + (range.upperBound - range.lowerBound) * CGFloat(i) / CGFloat(steps)
            burst.draw(phase: phase, in: cg)
            cg.restoreGState()
        }
        cg.flush()
        return Flight(sheet: sheet, rects: rects)
    }

    private nonisolated static func image(_ size: CGSize, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags) else { return nil }
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: CGFloat(w) / size.width, y: -CGFloat(h) / size.height)
        draw(context)
        return context.makeImage()
    }

    func show(phase: CGFloat, forward: Bool, pointer: CGPoint) {
        self.phase = phase
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        beacon.position = pointer
        beacon.isHidden = false
        beacon.opacity = Float(LauncherBurstParticle.beaconOpacity(phase))
        if Self.crossing.contains(phase), !tiles.isEmpty {
            guard playingForward != forward else { return }
            let duration = LauncherLayoutMotion.duration
            let start = Self.crossing.lowerBound, end = Self.crossing.upperBound
            let step = (end - start) * duration / Double(tiles.count - 1)
            // Start at the nearest tile even on a mid-flight reversal. A
            // nonzero CA timeOffset wraps around at the end of a sequence.
            let offset = Int(((phase - start) * duration / step).rounded())
            let frames = forward ? Array(tiles[offset...]) : Array(tiles[...offset].reversed())
            let animation = CAKeyframeAnimation(keyPath: "contentsRect")
            animation.values = frames
            animation.calculationMode = .discrete
            animation.duration = Double(frames.count) * step
            playback.frame = bounds
            playback.isHidden = false
            playback.contentsRect = frames[frames.count - 1].rectValue
            playback.add(animation, forKey: "flight")
            playingForward = forward
        } else if playing {
            stopPlayback()
        }
        needsDisplay = true
    }

    private func stopPlayback() {
        playback.removeAnimation(forKey: "flight")
        playback.isHidden = true
        playingForward = nil
    }

    func reset() {
        rendering?.cancel()
        rendering = nil
        tiles = []
        burst = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stopPlayback()
        playback.contents = nil
        beacon.isHidden = true
        beacon.contents = nil
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        if !playing { burst?.draw(phase: phase, in: context) }
    }
}
