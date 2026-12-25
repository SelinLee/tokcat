import AppKit

/// Each cell's threshold drives both its glass opacity and the ignition of
/// the grain that will leave (or return to) that exact point. Coordinates
/// are in points from the top left of the native content view.
struct LauncherDissolve {
    private let width: Int
    private let height: Int
    private let size: CGSize
    private let times: [UInt8]
    private static let first: CGFloat = 0.115
    private static let last: CGFloat = 0.290
    // Overlap the glass and its own grains for several refreshes, including
    // on a reversal. The earliest cell starts fully opaque at phase zero.
    private static let softness = first
    static let rate: CGFloat = 1.18

    init(size: CGSize, list: Bool) {
        self.size = size
        let width = max(1, Int(ceil(size.width / 1.55)))
        let height = max(1, Int(ceil(size.height / 1.55)))
        self.width = width
        self.height = height
        // Break the wheel from the crown outwards. Reading this in reverse
        // builds the input first, then runs along both sides of each row.
        let columns = (0..<width).map { x -> CGFloat in
            let u = abs((CGFloat(x) + 0.5) * 2 / CGFloat(width) - 1)
            return (list ? 0.36 * (1 - u) : 0.23 * u) + 0.035 * sin(CGFloat(x) * 0.22)
        }
        var levels: [UInt8] = []
        levels.reserveCapacity(width * height)
        var seed: UInt32 = 0x31ac
        for y in 0..<height {
            let v = (CGFloat(y) + 0.5) / CGFloat(height)
            let row = (list ? 0.35 * (1 - v) : 0.48 * v) + 0.025 * cos(CGFloat(y) * 0.41)
            for column in columns {
                seed = seed &* 1664525 &+ 1013904223
                let grain = CGFloat(seed >> 24) * 0.29
                levels.append(UInt8(clamping: Int((row + column) * 255 + grain)))
            }
        }
        times = levels
    }

    private static func release(_ value: UInt8) -> CGFloat {
        first + CGFloat(value) * ((last - first) / 255)
    }

    func release(at point: CGPoint) -> CGFloat {
        let x = min(width - 1, max(0, Int(point.x * CGFloat(width) / size.width)))
        let y = min(height - 1, max(0, Int(point.y * CGFloat(height) / size.height)))
        return Self.release(times[y * width + x])
    }

    // Transfer the glass to the particles while they're still in a circle.
    // The list is revealed only once the grains are close to their rows.
    static func progress(at phase: CGFloat) -> CGFloat {
        min(phase, 1 - phase) * rate
    }

    static func opacity(_ progress: CGFloat) -> CGFloat {
        coverage(progress, threshold: last)
    }

    static func coverage(_ progress: CGFloat, threshold: CGFloat) -> CGFloat {
        1 - LauncherRingPressure.eased(progress, threshold - softness, threshold + softness)
    }

    func mask(at progress: CGFloat) -> CGImage? {
        let opacity = Self.opacity(progress)
        guard progress > 0, opacity > 0 else { return nil }
        // The whole view fades with the last cell. Factor that opacity
        // out of the mask so no cell gets faded twice.
        // Only the lookup table changes on refresh. Use premultiplied white
        // so CALayer and the offscreen renderer consume the same alpha.
        let table = (0...255).map { i -> UInt32 in
            let t = Self.release(UInt8(i))
            let alpha = Self.coverage(progress, threshold: t) / opacity
            return UInt32((255 * alpha).rounded()) &* 0x01010101
        }
        var data = Data(count: times.count * 4)
        data.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to: UInt32.self)
            for i in times.indices { pixels[i] = table[Int(times[i])] }
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
