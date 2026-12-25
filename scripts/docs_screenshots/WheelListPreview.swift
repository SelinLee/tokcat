import AppKit

// The preview command supplies the app UI, the star field and its timing.
// Composite these on a stationary wallpaper with a simulated system pointer.
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
func image(_ name: String) -> CGImage {
    let url = directory.appendingPathComponent(name + ".png")
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)!
}

let width = 1728, height = 920
let bounds = CGRect(x: 0, y: 0, width: width / 2, height: height / 2)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: space, bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue |
                            CGImageAlphaInfo.premultipliedFirst.rawValue)!
context.scaleBy(x: 2, y: 2)
context.setFillColor(red: 0.025, green: 0.046, blue: 0.099, alpha: 1)
context.fill(bounds)
func glow(_ center: CGPoint, _ radius: CGFloat, _ color: CGColor) {
    let gradient = CGGradient(colorsSpace: space, colors: [color, color.copy(alpha: 0)!] as CFArray, locations: nil)!
    context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}
glow(CGPoint(x: 62, y: 485), 530, CGColor(red: 0.065, green: 0.28, blue: 0.33, alpha: 0.86))
glow(CGPoint(x: 822, y: -52), 520, CGColor(red: 0.31, green: 0.15, blue: 0.34, alpha: 0.72))
glow(CGPoint(x: 480, y: 294), 350, CGColor(red: 0.04, green: 0.16, blue: 0.25, alpha: 0.48))
var seed: UInt32 = 406
func random() -> CGFloat {
    seed = 1664525 &* seed &+ 1013904223
    return CGFloat(seed) / CGFloat(UInt32.max)
}
for _ in 0..<500 {
    let p = CGPoint(x: 864 * random(), y: 460 * random())
    let s = pow(random(), 6), r = 0.33 + s * 0.78
    let tint = CGColor(red: 0.78, green: 0.93, blue: 1, alpha: 0.15 + 0.58 * s)
    if s > 0.8 { glow(p, 5, tint.copy(alpha: 0.17)!) }
    context.setFillColor(tint)
    context.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
}
let desktop = context.makeImage()!
_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
let cursor = NSCursor.arrow
let tip = cursor.hotSpot
let arrow = cursor.image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
let typing = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    .filter { $0.hasPrefix("typing-") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    .map { image(String($0.dropLast(4))) }
let burst = (0...32).map { image(String(format: "burst-%02d", $0)) }
precondition(typing.count == 5 && burst.allSatisfy { $0.width == 1400 && $0.height == 986 })

func ease(_ frame: Int, _ start: Int, _ end: Int) -> CGFloat {
    let t = min(1, max(0, CGFloat(frame - start) / CGFloat(end - start)))
    return t * t * (3 - 2 * t)
}

let pixels = Data(bytesNoCopy: context.data!, count: height * width * 4, deallocator: .none)
for frame in 0..<336 {
    autoreleasepool {
        let t = min(frame, 336 - frame)
        let pose = max(0, min(32, t - 81))
        let layer = t < 65 ? typing[max(0, (t - 15) / 10)] : burst[pose]
        // The pointer and UI share the same translation, including in flight.
        // At 2x, the pointer in the source image is 446 px from the top.
        let lift = ease(t, 85, 120)
        let x = 432 - 42 * sin(ease(t, 4, 72) * .pi) + 26 * sin(lift * .pi)
        let y = 188 + 190 * lift
        let scale: CGFloat = 1.33
        context.draw(desktop, in: bounds)
        context.draw(layer, in: CGRect(x: x - 350 * scale, y: y - 270 * scale,
                                       width: 700 * scale, height: 493 * scale))
        let size = cursor.image.size
        context.draw(arrow, in: CGRect(x: x - tip.x, y: y - size.height + tip.y, width: size.width, height: size.height))
        FileHandle.standardOutput.write(pixels)
    }
}
