#if DEBUG
import AppKit
import Combine
import SwiftUI
import TokcatKit

@MainActor
enum LauncherRadialPreview {
    static let applications: [LauncherApplication] = [
        .init(url: URL(fileURLWithPath: "/Applications/Google Chrome.app"), name: "Google Chrome", aliases: ["app", "web", "apple"]),
        .init(url: URL(fileURLWithPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"), name: "Safari", aliases: ["app", "web"]),
        .init(url: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"), name: "终端", aliases: ["app"]),
        .init(url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"), name: "访达", aliases: ["app"]),
        .init(url: URL(fileURLWithPath: "/System/Applications/System Settings.app"), name: "系统设置", aliases: ["app"]),
        .init(url: URL(fileURLWithPath: "/System/Applications/Notes.app"), name: "备忘录", aliases: ["app"]),
        .init(url: URL(fileURLWithPath: "/System/Applications/Calculator.app"), name: "计算器", aliases: ["app"])
    ]

    static func runLive(stateURL: URL) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let suite = "tokcat.preview.radial.live.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var opened = 0
        var openedURLs: [String] = []
        let usageStore = LauncherUsageStore(defaults: defaults)
        var usage = LauncherUsageHistory()
        for _ in 0..<12 { usage.record(.application(applications[0].id)) }
        usageStore.save(usage)
        let controller = ApplicationLauncherController(historyStore: LauncherHistoryStore(defaults: defaults),
            positionStore: LauncherWindowPositionStore(defaults: defaults), commandStore: LauncherCommandStore(defaults: defaults),
            webShortcutStore: LauncherWebShortcutStore(defaults: defaults), translationStore: LauncherTranslationStore(defaults: defaults),
            usageStore: usageStore, dictionaryLookup: { word in
                guard ["apple", "banana", "hello", "café"].contains(word) else { return nil }
                return word + "\n" + String(repeating: "词典释义示例：保留完整说明，按住 Command 并双指滚动阅读。\n", count: 24)
            },
            openURL: { url in opened += 1; openedURLs.append(url.absoluteString); return true })
        let settings = CurrentValueSubject<AppSettings, Never>(AppSettings(applicationLauncherEnabled: false, applicationLauncherSkin: .radial))
        controller.start(settings: settings.eraseToAnyPublisher())
        controller.configurePreview(applications: applications, query: "", skin: .radial)
        let menu = NSMenu()
        let actions = RadialPreviewMenuActions(controller: controller)
        let edit = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        edit.submenu = NSMenu(title: "Edit")
        edit.submenu?.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let open = edit.submenu!.addItem(withTitle: "Open Wheel", action: #selector(RadialPreviewMenuActions.openWheel(_:)), keyEquivalent: "r")
        open.target = actions
        let quit = edit.submenu!.addItem(withTitle: "Quit", action: #selector(RadialPreviewMenuActions.quit(_:)), keyEquivalent: "q")
        quit.target = actions
        menu.addItem(edit)
        NSApp.mainMenu = menu
        controller.show()
        let queryIndex = CommandLine.arguments.firstIndex(of: "--preview-query")
        let initialQuery = queryIndex.flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil } ?? "web"
        controller.configurePreview(applications: applications, query: initialQuery, skin: .radial)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { _ in
            MainActor.assumeIsolated {
                var state = controller.radialPreviewState
                state["opened"] = opened
                state["openedURLs"] = openedURLs
                if let data = try? JSONSerialization.data(withJSONObject: state) { try? data.write(to: stateURL, options: .atomic) }
            }
        }
        defer { timer.invalidate(); controller.stop() }
        withExtendedLifetime((controller, actions)) { NSApp.run() }
    }

    static func render(to directory: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "tokcat.preview.radial.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var opened: [URL] = []
        let controller = ApplicationLauncherController(historyStore: LauncherHistoryStore(defaults: defaults),
            positionStore: LauncherWindowPositionStore(defaults: defaults), commandStore: LauncherCommandStore(defaults: defaults),
            webShortcutStore: LauncherWebShortcutStore(defaults: defaults), translationStore: LauncherTranslationStore(defaults: defaults),
            usageStore: LauncherUsageStore(defaults: defaults), dictionaryLookup: { word in
                if word == "photosynthesis" {
                    return "photosynthesis | BrE ˌfəʊtəʊˈsɪnθəsɪs | noun ① 光合作用 ▸ Plants need light for photosynthesis. 植物需要光来进行光合作用。"
                }
                return ["apple", "banana"].contains(word) ? "\(word)：词典释义预览" : nil
            },
            openURL: { opened.append($0); return true })
        verifyInteraction(controller, opened: { opened })
        verifyNativeInput(controller)
        verifyBubbleMotion(controller)
        try verifyLayoutMotion(controller, directory: directory)
        if CommandLine.arguments.contains("--motion-frames") { return }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for state in ["empty", "pair", "pressed", "aiming", "many", "outer-aiming", "calculator", "translation",
                          "word-option", "word-selected", "chinese", "long-input", "inline-definition", "list-apps",
                          "film-empty", "film-pair", "film-aiming"] {
                let query = state.hasSuffix("empty") ? "" : state == "calculator" ? "sqrt(9)+2^3"
                    : state == "translation" ? "tran Could you tell me how to get to the nearest station?" : state.hasPrefix("word-") ? "apple" : state == "chinese" ? "计算器"
                    : state == "inline-definition" ? "tran photosynthesis"
                    : state == "long-input" ? "输入很长的中文测试👩‍🚀与 English 12345678901234567890" : "app"
                controller.configurePreview(applications: ["many", "outer-aiming", "list-apps"].contains(state) ? applications : Array(applications.prefix(2)),
                                            query: query, skin: .radial, palette: state.hasPrefix("film-") ? .tokyo : .original)
                if state == "list-apps" { controller.toggleRadialList() }
                if state == "word-selected" || state == "inline-definition" {
                    controller.revealDictionaryDefinition()
                    let deadline = Date().addingTimeInterval(2)
                    while controller.isLookingUpDictionary, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
                }
                let host = NSHostingView(rootView: ApplicationLauncherView(controller: controller).environment(\.colorScheme, dark ? .dark : .light))
                let window = NSWindow(contentRect: CGRect(origin: .zero, size: controller.panelSize),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.isOpaque = false
                window.backgroundColor = .clear
                window.contentView = host
                window.display()
                host.layoutSubtreeIfNeeded()
                guard let field = controller.searchField else { preconditionFailure("No radial input") }
                precondition(window.makeFirstResponder(field))
                if controller.isRadialList, let editor = field.currentEditor() as? NSTextView {
                    editor.setSelectedRange(NSRange(location: query.utf16.count, length: 0))
                }
                if ["pressed", "aiming", "outer-aiming", "film-aiming"].contains(state) {
                    precondition(controller.beginRadialAim())
                    if state == "aiming" || state == "film-aiming" { controller.pointRadialAim(at: CGPoint(x: 90, y: 90)) }
                    if state == "outer-aiming" {
                        controller.pointRadialAim(at: CGPoint(x: 0, y: LauncherRadialLayout.resultRadius + LauncherRadialLayout.ringSpacing))
                    }
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                if state == "list-apps", dark {
                    for _ in controller.radialItems { controller.navigateRadial(.down) }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                }
                host.layoutSubtreeIfNeeded()
                let fieldRect = field.convert(field.bounds, to: host)
                let list = ["translation", "long-input", "inline-definition", "list-apps"].contains(state)
                precondition(controller.isRadialList == list && field.alphaValue == (list ? 1 : 0))
                let topY = list ? controller.backdropMargins.height + controller.inputHeight / 2
                    : (controller.radialLayout.center.y + LauncherRadialLayout.inputCenter.y) * controller.radialScale
                let expected = host.isFlipped ? topY : host.bounds.height - topY
                precondition(abs(fieldRect.midY - expected) < 1, "Input must align with the arc or the horizontal row")
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { preconditionFailure("No radial bitmap") }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to:
                    directory.appendingPathComponent("radial-\(dark ? "dark" : "light")-\(state).png"))
                controller.finishRadialAim(commit: false)
                if state == "list-apps" { controller.toggleRadialList() }
                window.close()
            }
        }
        print("Rendered the wheel, wrapped input, scrolling list and inline dictionary in light and dark appearances")
    }

    private static func verifyLayoutMotion(_ controller: ApplicationLauncherController, directory: URL) throws {
        let export = CommandLine.arguments.contains("--motion-frames")
        let query = CommandLine.arguments.firstIndex(of: "--preview-query").flatMap {
            CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil
        } ?? "web"
        let palette = CommandLine.arguments.firstIndex(of: "--preview-palette").flatMap { index in
            CommandLine.arguments.indices.contains(index + 1) ? LauncherPalette(rawValue: CommandLine.arguments[index + 1]) : nil
        } ?? .original
        let prefix = String(query.dropLast())
        let automatic = LauncherArcText.inputOverflows(query) && !LauncherArcText.inputOverflows(prefix)
        let wheelQuery = automatic ? prefix : query
        controller.configurePreview(applications: applications, query: wheelQuery, skin: .radial, palette: palette)
        if controller.isRadialList { controller.toggleRadialList() }
        let wheel = CGRect(origin: .zero, size: controller.panelSize)
        let arcs = controller.burstEndpoint(list: false, panelFrame: wheel)
        if automatic {
            controller.configurePreview(applications: applications, query: query, skin: .radial, palette: palette)
        } else { controller.toggleRadialList() }
        defer { controller.configurePreview(applications: [], query: "", skin: .classic) }
        let layout = controller.radialList!
        let size = controller.panelSize
        let top = wheel.midY - LauncherLayout.listPointerGap + controller.backdropMargins.height
        let list = CGRect(x: wheel.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
        let boxes = controller.burstEndpoint(list: true, panelFrame: list)
        func flight(_ palette: LauncherPalette, light: Bool) -> LauncherLayoutBurst {
            LauncherLayoutBurst(wheel: arcs, list: boxes, ink: .init(.init(lightBackdrop: light, palette: palette)))
        }
        let burst = flight(palette, light: false)
        verifyVisibleArcs(ink: burst.ink)
        for light in [false, true] {
            let colors = LauncherPalette.allCases.map { LauncherCyberStyle(lightBackdrop: light, palette: $0).burstColors }
            precondition(Set(colors.map(\.left)).count == colors.count && Set(colors.map(\.right)).count == colors.count)
        }
        precondition(boxes.cards.map(\.id) == ["input"] + layout.items.prefix(layout.visibleRows).map(\.id))
        precondition(LauncherRingPressure.amount(LauncherArcText.inputFill("cat")) == 0)
        let nearlyFull = LauncherRingPressure.amount(LauncherArcText.inputFill("输入快要达到上限了"))
        precondition(nearlyFull > 0.7 && nearlyFull < 1)
        precondition(LauncherRingPressure.amount(LauncherArcText.inputFill("中文输入文字超过圆环")) == 1)
        precondition(!burst.particles.isEmpty)
        for end in [arcs, boxes] {
            precondition(end.dissolve.mask(at: 0) == nil && LauncherDissolve.opacity(0) == 1)
            precondition(end.dissolve.mask(at: 0.21) != nil && LauncherDissolve.opacity(0.5) == 0)
        }
        let steps = Int((LauncherLayoutMotion.duration * 60).rounded())
        let crossing = LauncherBurstSurface.crossing
        let middle = Int(floor(CGFloat(steps) * crossing.lowerBound))...Int(ceil(CGFloat(steps) * crossing.upperBound))
        var distances = Array(repeating: CGFloat.zero, count: steps)
        var tracked = 0
        for spark in burst.particles {
            precondition(spark.position(at: spark.release) == spark.source && spark.position(at: spark.landing) == spark.target)
            let dx = spark.target.x - spark.source.x, dy = spark.target.y - spark.source.y
            guard hypot(dx, dy) > 1, max(spark.fromOpacity, spark.toOpacity) > 0 else { continue }
            tracked += 1
            var last = spark.source
            var coverage: CGFloat = 1
            for step in 1...steps {
                let phase = CGFloat(step) / CGFloat(steps)
                let threshold = phase < 0.5 ? spark.wheelThreshold : spark.listThreshold
                let next = LauncherDissolve.coverage(LauncherDissolve.progress(at: phase), threshold: threshold)
                let change = phase < 0.5 ? coverage - next : next - coverage
                precondition(change >= 0 && change <= 0.25, "A cell flashed during the glass-to-star transition")
                if crossing.contains(phase) { precondition(next == 0) }
                coverage = next
                let p = spark.position(at: phase)
                let forward = (p.x - last.x) * dx + (p.y - last.y) * dy
                if CGFloat(step - 1) / CGFloat(steps) >= spark.release {
                    precondition(forward >= -0.0001, "A grain turned away from its own row")
                }
                if middle.contains(step) { precondition(forward > 0, "Stationary particle in mid-flight") }
                distances[step - 1] += hypot(p.x - last.x, p.y - last.y)
                last = p
            }
        }
        precondition(tracked > 0)
        let speed = middle.map { distances[$0 - 1] / CGFloat(tracked) }
        precondition(speed.min()! > 0.45 * speed.max()!)
        print(String(format: "Direct flight: %d grains, mean travel %.2f–%.2f pt/frame across the handoff at 60 Hz",
                     tracked, speed.min()!, speed.max()!))
        guard export else { return }
        let bounds = burst.bounds
        let scale: CGFloat = 2
        func save(_ name: String, burst: LauncherLayoutBurst, phase: CGFloat, content: CGImage? = nil) throws {
            guard let cg = CGContext(data: nil, width: Int(bounds.width * scale), height: Int(bounds.height * scale),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { preconditionFailure() }
            cg.scaleBy(x: scale, y: scale)
            cg.translateBy(x: -bounds.minX, y: -bounds.minY)
            if let content {
                let endpoint = phase < 0.5 ? burst.wheel : burst.list
                let frame = endpoint.frame
                let progress = LauncherDissolve.progress(at: phase)
                cg.saveGState()
                if let mask = endpoint.dissolve.mask(at: progress) { cg.clip(to: frame, mask: mask) }
                cg.setAlpha(LauncherDissolve.opacity(progress))
                cg.draw(content, in: frame)
                cg.restoreGState()
            }
            cg.translateBy(x: burst.bounds.minX, y: burst.bounds.maxY)
            cg.scaleBy(x: 1, y: -1)
            burst.draw(phase: phase, in: cg)
            cg.setAlpha(LauncherBurstParticle.beaconOpacity(phase))
            let pointer = CGPoint(x: wheel.midX - bounds.minX, y: bounds.maxY - wheel.midY)
            LauncherBurstParticle.drawBeacon(at: pointer, radius: 29, colors: burst.ink.palette, in: cg)
            let bitmap = NSBitmapImageRep(cgImage: cg.makeImage()!)
            let url = directory.appendingPathComponent(name + ".png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        }
        if CommandLine.arguments.contains("--palette-frames") {
            for light in [false, true] {
                for tint in LauncherPalette.allCases {
                    let burst = flight(tint, light: light)
                    try save("\(light ? "light" : "dark")-\(tint.rawValue)", burst: burst, phase: 0.5)
                }
            }
            print("Rendered every wheel palette on light and dark backgrounds")
            return
        }
        // Only the offscreen preview caches a view. The running launcher uses
        // its native window throughout, including the moving insertion point.
        let window = NSWindow(contentRect: list, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        defer { window.close() }
        var endpoints = [String: CGImage]()
        var poses = [("list", list, query), ("wheel", wheel, wheelQuery)]
        if automatic {
            for length in max(1, prefix.count - 5)..<prefix.count {
                poses.append(("typing-\(length)", wheel, String(prefix.prefix(length))))
            }
        }
        for (name, frame, text) in poses {
            if name == "wheel" && !automatic { controller.toggleRadialList() }
            if text != controller.query {
                controller.configurePreview(applications: applications, query: text, skin: .radial, palette: palette)
            }
            let host = NSHostingView(rootView: ApplicationLauncherView(controller: controller)
                .environment(\.colorScheme, .dark))
            window.setContentSize(frame.size)
            window.contentView = host
            window.display()
            host.layoutSubtreeIfNeeded()
            if let field = controller.searchField, window.makeFirstResponder(field),
               let editor = field.currentEditor() as? NSTextView {
                editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            host.displayIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { preconditionFailure() }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let content = bitmap.cgImage!
            if name == "wheel" || name == "list" { endpoints[name] = content }
            let flat = name == "list"
            try save(name, burst: burst, phase: flat ? 1 : 0, content: content)
        }
        for step in 0...steps {
            try autoreleasepool {
                let phase = CGFloat(step) / CGFloat(steps)
                let flat = phase >= 0.5
                try save(String(format: "burst-%02d", step), burst: burst,
                         phase: phase, content: endpoints[flat ? "list" : "wheel"])
            }
        }
    }

    private static func verifyVisibleArcs(ink: LauncherBurstParticle.Ink) {
        let item = LauncherRadialItem(id: "settings", title: "设置", detail: "", symbol: "gearshape", action: .settings)
        let canvas = LauncherRadialMotion.Frame()
        let frame = CGRect(origin: .zero, size: canvas.size)
        let half = LauncherLayoutBurst.Endpoint(frame: frame, canvas: canvas, pressure: 0)
        func rows(_ items: [LauncherRadialItem]) -> LauncherLayoutBurst.Endpoint {
            let list = LauncherRadialListLayout(query: items.isEmpty ? "" : "setup", items: items, definition: nil)
            let origin = CGPoint(x: frame.midX - list.panelSize.width / 2, y: frame.midY - list.panelSize.height)
            return .init(frame: CGRect(origin: origin, size: list.panelSize), list: list, scroll: 0)
        }
        let empty = LauncherLayoutBurst(wheel: half, list: rows([]), ink: ink)
        let pending = LauncherLayoutBurst(wheel: half, list: rows([item]), ink: ink)
        for burst in [empty, pending] {
            let midX = frame.midX - burst.bounds.minX
            let midY = burst.bounds.maxY - frame.midY
            precondition(burst.particles.allSatisfy { $0.source.y <= midY + 0.001 },
                         "An empty wheel must never create a lower rim")
            for spark in burst.particles {
                let radius = hypot(spark.source.x - midX, spark.source.y - midY)
                let depth = abs(radius - LauncherRadialLayout.inputRadius) / (LauncherRadialLayout.inputThickness / 2)
                precondition(depth < 1, "The unoutlined arc must emit through its interior")
                if depth > 0.85 || midY - spark.source.y < 3 {
                    precondition(spark.fromOpacity < 0.2, "The arc must fade softly at its rims and cut ends")
                }
            }
        }
        guard case let .box(field) = empty.list.cards[0].shape else { preconditionFailure() }
        let offset = empty.list.offset(in: empty.bounds)
        let interior = field.offsetBy(dx: offset.x, dy: offset.y).insetBy(dx: 0.5, dy: 0.5)
        precondition(empty.particles.allSatisfy { interior.contains($0.target) },
                     "Grains must settle inside the field without tracing a second border")
        precondition(pending.particles.filter { $0.fromOpacity > 0 }.count == empty.particles.count)
        precondition(pending.particles.contains { $0.fromOpacity == 0 && $0.toOpacity > 0 })
        var partial = canvas
        let pose = LauncherRadialMotion.Pose(radius: 74, angle: .pi / 2, span: 0.8, opacity: 0.35)
        partial.entries = [.init(item: item, ring: 0, pose: pose)]
        let wheel = LauncherLayoutBurst.Endpoint(frame: frame, canvas: partial, pressure: 0)
        let fading = LauncherLayoutBurst(wheel: wheel, list: pending.list, ink: ink)
        let center = CGPoint(x: frame.midX - fading.bounds.minX, y: fading.bounds.maxY - frame.midY)
        let samples = fading.particles.filter { $0.source.y > center.y }
        precondition(samples.contains { $0.fromOpacity == pose.opacity } && samples.allSatisfy {
            let x = $0.source.x - center.x, y = $0.source.y - center.y
            return $0.fromOpacity <= pose.opacity && abs(atan2(y, x) - pose.angle) <= pose.span / 2
                && abs(hypot(x, y) - pose.radius) < LauncherRadialLayout.resultThickness / 2
        }, "A partial result must retain its live span and opacity")
        for (original, updated) in [(empty, pending), (pending, empty)] {
            let next = original.retarget(updated.list, isList: true, overlay: original.bounds, phase: 0.6)
            precondition(next?.particles.count == updated.particles.count)
        }
        print("Verified the unoutlined upper arc, feathered ends, incoming rows and partially visible sectors")
    }

    private static func verifyInteraction(_ controller: ApplicationLauncherController, opened: () -> [URL]) {
        func settleLookup() {
            let deadline = Date().addingTimeInterval(2)
            while controller.isLookingUpDictionary, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        func choose(_ id: String) {
            guard let index = controller.radialItems.firstIndex(where: { $0.id == id }) else { preconditionFailure("Missing action: \(id)") }
            controller.performRadialItem(at: index)
        }
        controller.configurePreview(applications: applications, query: "app", skin: .radial)
        precondition(controller.radialItems.count == 9 && controller.radialLayout.ringCount == 3)
        precondition(controller.radialLayout.slots[0].span == .pi)
        precondition(controller.radialLayout.slots[1].isUpperHalf)
        precondition(!controller.isLookingUpDictionary && !controller.showsDictionaryDefinition)
        controller.selectRadialHover(1)
        precondition(controller.radialInputSelected, "Following motion must not change selection")
        controller.navigateRadial(.down)
        precondition(controller.selectedIndex == 0)
        controller.navigateRadial(.down)
        precondition(!controller.radialIsFollowing && controller.selectedIndex == 3)
        controller.navigateRadial(.down)
        precondition(controller.selectedIndex == 4)
        controller.navigateRadial(.up)
        precondition(controller.selectedIndex == 0)
        controller.navigateRadial(.right)
        precondition(controller.selectedIndex == 2)
        controller.selectRadialHover(5)
        precondition(controller.selectedIndex == 5)
        precondition(controller.beginRadialAim())
        let upper = controller.radialLayout.slots[1].center
        controller.pointRadialAim(at: upper)
        precondition(controller.radialAimIndex == 1, "Upper outer arcs must be selectable")
        controller.finishRadialAim(commit: false)
        precondition(opened().isEmpty)
        controller.configurePreview(applications: applications, query: "web", skin: .radial)
        precondition(controller.radialItems.count == 4)
        controller.navigateRadial(.down)
        controller.navigateRadial(.down)
        precondition(controller.selectedIndex == 3)
        controller.navigateRadial(.down)
        precondition(controller.selectedIndex == 2)
        controller.navigateRadial(.down)
        precondition(controller.selectedIndex == 2)

        controller.configurePreview(applications: [], query: "example.com", skin: .radial)
        precondition(controller.beginRadialAim())
        controller.finishRadialAim(commit: true)
        precondition(opened().isEmpty, "Command tap alone must not execute")
        precondition(controller.beginRadialAim())
        controller.pointRadialAim(at: CGPoint(x: 0, y: LauncherRadialLayout.resultRadius))
        controller.configurePreview(applications: [], query: "bing another query", skin: .radial)
        controller.finishRadialAim(commit: true)
        precondition(opened().isEmpty, "Changed results must cancel pending selection")
        controller.configurePreview(applications: [], query: "example.com", skin: .radial)
        precondition(controller.beginRadialAim())
        controller.pointRadialAim(at: CGPoint(x: 0, y: LauncherRadialLayout.resultRadius))
        controller.finishRadialAim(commit: true)
        controller.finishRadialAim(commit: true)
        precondition(opened().count == 1 && opened().first?.host == "example.com")

        for query in ["apple", "banana", "tran apple"] {
            controller.configurePreview(applications: applications, query: query, skin: .radial)
            precondition(!controller.isLookingUpDictionary && !controller.showsDictionaryDefinition,
                         "Typing a word must offer translation without querying or revealing it")
            precondition(controller.radialItems.contains { $0.id == "translate" })
            if query == "apple" {
                precondition(!controller.results.isEmpty, "App matches must coexist with the translation option")
                controller.toggleRadialList()
            }
            choose("translate")
            precondition(controller.radialTranslationIsRequested)
            settleLookup()
            let word = query == "tran apple" ? "apple" : query
            precondition(controller.showsDictionaryDefinition && controller.dictionaryDefinition?.hasPrefix(word) == true)
            if query == "apple" {
                precondition(controller.radialList?.items[controller.selectedIndex].id == "definition")
                controller.toggleRadialList()
            }
            controller.configurePreview(applications: applications, query: query, skin: .radial)
            precondition(controller.showsDictionaryDefinition, "Refreshing matches must preserve a deliberately opened definition")
        }
        choose("web-translations")
        precondition(controller.translationRequests.count == 2 && !controller.showsDictionaryDefinition)
        let beforeTranslation = opened().count
        controller.performRadialItem(at: 0)
        precondition(opened().count == beforeTranslation + 1 && opened().last?.host == "translate.google.com")
        controller.configurePreview(applications: applications, query: "tran+two words", skin: .radial)
        precondition(controller.radialItems.count == 3 && controller.results.isEmpty)
        controller.navigateRadial(.up)
        controller.performRadialItem(at: controller.selectedIndex)
        precondition(opened().last?.host == "www.bing.com")

        controller.configurePreview(applications: [], query: "apple", skin: .radial)
        choose("translate")
        controller.configurePreview(applications: [], query: "banana", skin: .radial)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        precondition(!controller.showsDictionaryDefinition && !controller.radialTranslationIsRequested && controller.dictionaryDefinition == nil,
                     "An old lookup must not reveal translation for the new word")
        controller.configurePreview(applications: [], query: "unknownword", skin: .radial)
        choose("translate")
        settleLookup()
        precondition(!controller.showsDictionaryDefinition && controller.translationRequests.count == 2,
                     "Missing local definitions must still offer web translation after selection")
        controller.dismiss()
        precondition(controller.dictionaryDefinition == nil && !controller.radialTranslationIsRequested)
        for (query, id) in [("sqrt(9)+2^3", "calculation"), ("> pwd", "terminal"), ("setup", "settings"), ("example.com", "web")] {
            controller.configurePreview(applications: applications, query: query, skin: .radial)
            precondition(controller.radialItems.first?.id == id && controller.results.isEmpty)
            precondition(controller.radialItems.contains { $0.id == "web-search" })
        }
        controller.configurePreview(applications: [], query: "hello world", skin: .radial)
        choose("web-search")
        precondition(URLComponents(url: opened().last!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "wd" }?.value == "hello world")
        controller.configurePreview(applications: [], query: "", skin: .radial)
        precondition(controller.radialItems.isEmpty && !controller.showsDictionaryDefinition,
                     "Opening or clearing the launcher must leave only the input arc")
        precondition(controller.beginRadialAim())
        precondition(controller.radialIsAiming && controller.radialAimIndex == nil)
        controller.dismiss()
        precondition(!controller.radialIsAiming)
        controller.configurePreview(applications: [], query: "tran apple", skin: .classic)
        settleLookup()
        precondition(controller.showsDictionaryDefinition, "Classic explicit translation retains its existing behavior")
        controller.configurePreview(applications: [], query: "", skin: .radial)
        print("Verified concentric upper/lower selection, translation on selection, stale lookup cancellation, search only after input, calculator/terminal/settings/URL routes and classic translation (web opens intercepted)")
    }

    private static func verifyBubbleMotion(_ controller: ApplicationLauncherController) {
        let motion = LauncherRadialMotion()
        controller.configurePreview(applications: applications, query: "app", skin: .radial)
        let many = controller.radialItems
        motion.update(items: many, layout: controller.radialLayout, animated: false)
        let oldExtent = motion.frame.extent
        controller.configurePreview(applications: applications, query: "apple", skin: .radial)
        let few = controller.radialItems
        motion.update(items: few, layout: controller.radialLayout, animated: true)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(motion.isAnimating && motion.frame.extent >= oldExtent)
            precondition(motion.frame.entries.contains { $0.isDeparting })
            RunLoop.main.run(until: Date().addingTimeInterval(0.18))
            precondition(motion.frame.flow > 0.5 && !motion.frame.bridges.isEmpty)
            precondition(motion.frame.entries.contains { $0.pose.compression > 0.001 }, "Adjacent sectors must squeeze along their circle")
            for link in motion.frame.bridges {
                let path = LauncherRadialLiquid.bridge(link, center: .zero)
                path.applyWithBlock { element in
                    guard element.pointee.type != .closeSubpath else { return }
                    let p = element.pointee.points[0]
                    let radius = hypot(p.x, p.y)
                    precondition(abs(abs(radius - link.radius) - LauncherRadialLayout.resultThickness / 2) < 0.001,
                                 "Liquid links must retain the circle's exact inner and outer radii")
                }
            }
            for entry in motion.frame.entries where !entry.isDeparting && entry.pose.opacity > 0.9 {
                precondition(motion.hitTest(entry.pose.center) != nil)
            }
            let before = Dictionary(uniqueKeysWithValues: motion.frame.entries.map { ($0.id, $0.pose) })
            controller.configurePreview(applications: applications, query: "app", skin: .radial)
            motion.update(items: many, layout: controller.radialLayout, animated: true)
            for entry in motion.frame.entries {
                if let old = before[entry.id] { precondition(entry.pose == old, "Interrupted reflow must continue at the visible position") }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(1.12))
            precondition(!motion.isAnimating && motion.frame.entries.count == many.count)
            precondition(motion.frame.entries.allSatisfy { !$0.isDeparting && $0.pose.opacity == 1 && $0.pose.compression == 0 })

            // Repeated input must not keep discarded titles and outer rings alive.
            for count in [1, 2, 1, 2, 1, 2, 1, 2] {
                let subset = Array(many.prefix(count))
                motion.update(items: subset, layout: LauncherRadialLayout(count: count), animated: true)
                RunLoop.main.run(until: Date().addingTimeInterval(0.09))
            }
            precondition(motion.frame.entries.count == 2 && motion.frame.bands.allSatisfy { $0.ring < 2 })
        }
        // Close sectors on different radii must never acquire a liquid link.
        controller.configurePreview(applications: applications, query: "apple", skin: .radial)
        let isolated = LauncherRadialMotion()
        isolated.update(items: controller.radialItems, layout: controller.radialLayout, animated: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.24))
        precondition(isolated.frame.bridges.isEmpty, "Different circles must not fuse across the gap")
        isolated.finishImmediately()
        controller.configurePreview(applications: [], query: "", skin: .radial)
        motion.update(items: [], layout: controller.radialLayout, animated: false)
        precondition(!motion.isAnimating && motion.frame.entries.isEmpty && motion.frame.bands.isEmpty)
        precondition(motion.frame.size == controller.radialLayout.size)
        print("Verified bubble reflow continuity, visible hit regions, circular same-ring liquid bridges, angular contact squeezing, flowing blur, shrinking canvas, interruptions and immediate reduced-motion settlement")
    }

    private static func verifyNativeInput(_ controller: ApplicationLauncherController) {
        controller.configurePreview(applications: applications, query: "", skin: .radial)
        let host = NSHostingView(rootView: ApplicationLauncherView(controller: controller))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: controller.panelSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.display()
        host.layoutSubtreeIfNeeded()
        guard let field = controller.searchField else { preconditionFailure("Missing curved-input native editor") }
        precondition(window.makeFirstResponder(field))
        guard let editor = field.currentEditor() as? NSTextView else { preconditionFailure("Native editor did not focus") }
        editor.setMarkedText("拼音", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(editor.hasMarkedText() && controller.query == "拼音")
        precondition(!controller.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
        precondition(!controller.beginRadialAim(), "Composition retains its arrow keys and Command gestures")
        editor.unmarkText()
        let text = "中文👩‍🚀 English 输入测试"
        field.stringValue = text
        editor.string = text
        editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        host.layoutSubtreeIfNeeded()
        precondition(controller.query == text && editor.string == text)
        precondition(controller.radialInputSelection.location == text.utf16.count)
        precondition(controller.searchField === field && field.currentEditor() === editor)
        window.close()
        print("Verified curved native input focus, marked CJK composition, UTF-16 caret and mixed emoji/Latin input")
    }
}

@MainActor private final class RadialPreviewMenuActions: NSObject {
    let controller: ApplicationLauncherController
    init(controller: ApplicationLauncherController) { self.controller = controller }
    @objc func openWheel(_ sender: Any?) {
        controller.show()
        controller.configurePreview(applications: LauncherRadialPreview.applications, query: "web", skin: .radial)
    }
    @objc func quit(_ sender: Any?) { NSApp.stop(nil) }
}
#endif
