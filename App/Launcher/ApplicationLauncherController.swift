import AppKit
import Combine
import SwiftUI
import TokcatKit

enum LauncherFileAction: String {
    case finder, defaultApp

    var title: String { self == .finder ? "在访达中显示" : "用默认应用打开" }
    var symbol: String { self == .finder ? "folder" : "arrow.up.forward.app" }
}

@MainActor
final class ApplicationLauncherController: NSObject, ObservableObject, NSWindowDelegate, NSTextFieldDelegate {
    private struct Preferences: Equatable {
        let enabled: Bool
        let shortcut: LauncherShortcut
        let skydiveEnabled: Bool
    }
    @Published private(set) var shortcutError: String?
    @Published private(set) var skin: LauncherSkin = .classic
    @Published private(set) var palette: LauncherPalette = .original
    @Published private(set) var cyberBackdropIsLight: Bool?
    @Published private(set) var query = ""
    @Published private(set) var results: [LauncherApplication] = []
    @Published private(set) var fileActions: [LauncherFileAction] = []
    @Published private(set) var selectedIndex = 0
    @Published private(set) var isIndexing = false
    @Published private(set) var launchError: String?
    @Published private(set) var historyCount: Int
    @Published private(set) var usage: LauncherUsageHistory
    @Published private(set) var isBrowsingHistory = false
    struct HistoryRoll {
        let previous: String
        let older: Bool
        let start = Date()
        static let duration = 0.13
    }
    @Published private(set) var historyRoll: HistoryRoll?
    var radialInputSelected: Bool { skin == .radial && selectedIndex == LauncherRadialLayout.inputIndex }
    @Published private(set) var calculation: LauncherCalculation?
    @Published private(set) var customCommands: [LauncherCustomCommand]
    @Published var returnConfirmsCommands: Bool {
        didSet { commandStore.returnConfirmsCommands = returnConfirmsCommands }
    }
    @Published private(set) var webShortcuts: [LauncherWebShortcut]
    @Published private(set) var suggestedSearch: LauncherWebRequest?
    @Published private var preferredSearchID: UUID?
    @Published private(set) var translationSettings: LauncherTranslationSettings
    @Published private(set) var dictionaryContent: LauncherDictionaryContent?
    var dictionaryDefinition: String? { dictionaryContent?.entry.original }
    @Published private(set) var isLookingUpDictionary = false
    @Published private(set) var prefersWebTranslation = false
    @Published private(set) var radialList: LauncherRadialListLayout?
    @Published private(set) var radialPressure: CGFloat = 0
    var isRadialList: Bool { radialList != nil }
    var showsWheel: Bool { skin == .radial && !isRadialList }
    @Published private var followsPointer = true
    @Published private var listPin: CGPoint?
    var radialIsFollowing: Bool { skin == .radial && (isRadialList ? listPin == nil : followsPointer) }
    @Published private(set) var radialIsAiming = false
    @Published private(set) var radialIsReading = false
    @Published private(set) var radialAimIndex: Int?
    @Published private(set) var radialScale: CGFloat = 1
    @Published private(set) var radialInputSelection = NSRange(location: 0, length: 0)
    @Published private(set) var radialMarkedRange = NSRange(location: NSNotFound, length: 0)
    weak var taskMonitor: TaskMonitorStore?
    var onOpenTask: ((AgentTaskRecord) -> Void)?
    @Published private(set) var taskResults: [AgentTaskRecord] = []
    var taskSearch: LauncherTaskSearch? { LauncherTaskSearch(query) }

    var onOpenSettings: (() -> Void)?

    private let hotKey = LauncherHotKey()
    private var subscription: AnyCancellable?
    private var skinSubscription: AnyCancellable?
    private var backdropTask: Task<Void, Never>?
    private var panel: LauncherPanel?
    weak var searchField: NSTextField?
    private var index = ApplicationSearchIndex(applications: [])
    private var lastScan: Date?
    private var icons: [String: NSImage] = [:]
    private var enabled = true
    private var shortcut = LauncherShortcut.controlSpace
    private var recordingShortcut = false
    private var skydiveEnabled = true
    private var skydiveTask: Task<Void, Never>?
    private let sendToSkydive: @MainActor (String) async throws -> Void
    private var running = false
    private var pendingApplications: Set<String> = []
    private var scanGeneration = 0
    private let historyStore: LauncherHistoryStore
    private let usageStore: LauncherUsageStore
    private var usageGeneration = 0
    private var history: LauncherHistory
    private var historyCursor: Int?
    private var historyDraft = ""
    private var draftSelection: NSRange?
    private var presentationID = 0
    private let positionStore: LauncherWindowPositionStore
    private var panelAnchor: LauncherWindowPosition?
    private var isAdjustingFrame = false
    private let commandStore: LauncherCommandStore
    private let webShortcutStore: LauncherWebShortcutStore
    private let translationStore: LauncherTranslationStore
    private let dictionaryLookup: @Sendable (String) -> String?
    private let openURL: (URL) -> Bool
    private let revealInFinder: (URL) -> Void
    private let dictionaryQueue = DispatchQueue(label: "tokcat.launcher.dictionary", qos: .userInitiated)
    private var dictionaryWork: DispatchWorkItem?
    private var dictionaryGeneration = 0
    private var lastDictionaryInput: LauncherTranslationInput?
    private var radialTranslationQuery: String?
    private var radialAutoExpand = true
    private var radialListOverride: Bool?
    private var radialAnchor: CGPoint?
    private var radialAim = LauncherRadialAim()
    private var aimingLayout = LauncherRadialLayout(count: 0)
    private let radialPointer = LauncherRadialPointer()
    private var radialLocalMonitor: Any?
    private var radialGlobalMonitor: Any?
    private var radialEditorObserver: NSObjectProtocol?
    private var dictionaryPanel: LauncherDictionaryPanel?
    private var radialIgnoreCommand = false
    private var radialWasFollowing = true
    private var radialReadingMomentum = false
    let radialMotion = LauncherRadialMotion()
    let layoutMotion = LauncherLayoutMotion()
    var radialListScroll: CGFloat = 0

    var radialCanvas: LauncherRadialMotion.Frame { radialMotion.frame }

    var radialLayout: LauncherRadialLayout {
        let items = radialItems
        return LauncherRadialLayout(weights: items.map(\.weight))
    }

    init(historyStore: LauncherHistoryStore = LauncherHistoryStore(),
         positionStore: LauncherWindowPositionStore = LauncherWindowPositionStore(),
         commandStore: LauncherCommandStore = LauncherCommandStore(),
         webShortcutStore: LauncherWebShortcutStore = LauncherWebShortcutStore(),
         translationStore: LauncherTranslationStore = LauncherTranslationStore(),
         usageStore: LauncherUsageStore = LauncherUsageStore(),
         dictionaryLookup: @escaping @Sendable (String) -> String? = { LauncherSystemDictionary.definition(for: $0) },
         sendToSkydive: @escaping @MainActor (String) async throws -> Void = SkydiveBridge.send,
         revealInFinder: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
         openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.historyStore = historyStore
        self.positionStore = positionStore
        self.history = historyStore.load()
        self.historyCount = history.entries.count
        self.usageStore = usageStore
        self.usage = usageStore.load()
        self.commandStore = commandStore
        self.webShortcutStore = webShortcutStore
        self.customCommands = commandStore.load()
        self.returnConfirmsCommands = commandStore.returnConfirmsCommands
        self.webShortcuts = webShortcutStore.load()
        self.preferredSearchID = webShortcutStore.preferredSearchID
        self.translationStore = translationStore
        self.translationSettings = translationStore.load()
        self.dictionaryLookup = dictionaryLookup
        self.openURL = openURL
        self.sendToSkydive = sendToSkydive
        self.revealInFinder = revealInFinder
        super.init()
        radialMotion.onSettled = { [weak self] in
            guard let self, self.showsWheel, self.panel?.isVisible == true else { return }
            self.setRadialFrame()
        }
    }

    deinit {
        if let radialLocalMonitor { NSEvent.removeMonitor(radialLocalMonitor) }
        if let radialGlobalMonitor { NSEvent.removeMonitor(radialGlobalMonitor) }
        if let radialEditorObserver { NotificationCenter.default.removeObserver(radialEditorObserver) }
    }

    var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasHistory: Bool { historyCount > 0 || !usage.isEmpty }
    var hasSkydiveKeywordConflict: Bool {
        customCommands.contains { $0.enabled && $0.keyword.lowercased() == "sky" }
            || webShortcuts.contains { $0.enabled && $0.keyword.lowercased() == "sky" }
    }
    var skydiveRequest: LauncherSkydiveRequest? {
        guard skydiveEnabled, let request = LauncherSkydiveRequest(query), !hasSkydiveKeywordConflict else { return nil }
        return request
    }
    var terminalCommand: String? {
        if case .terminal(let command) = LauncherInput(query) { return command }
        return nil
    }
    var isTerminalMode: Bool { terminalCommand != nil }
    var isSettingsMode: Bool { LauncherInput(query) == .settings }
    var fileURL: URL? {
        if case .file(let url) = LauncherInput(query) { return url }
        return nil
    }
    var customCommand: LauncherCustomCommand? {
        guard !isTranslationMode else { return nil }
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return customCommands.first { $0.enabled && $0.keyword.caseInsensitiveCompare(keyword) == .orderedSame }
    }
    var webRequest: LauncherWebRequest? {
        guard taskSearch == nil, skydiveRequest == nil, !isTranslationMode, fileURL == nil else { return nil }
        return LauncherWebSearch.request(for: query, shortcuts: webShortcuts)
    }
    var searchEngines: [LauncherWebShortcut] { webShortcuts.filter { $0.isSearch && $0.request(for: "test") != nil } }
    var defaultSearchEngine: LauncherWebShortcut? {
        let engines = searchEngines
        return engines.first { $0.id == preferredSearchID } ?? engines.first { $0.id == LauncherWebShortcut.baiduID } ?? engines.first
    }
    var isCalculatorMode: Bool { calculation != nil }
    var translationInput: LauncherTranslationInput? { LauncherTranslationInput(query) }
    var isTranslationMode: Bool { translationInput != nil }
    var dictionaryInput: LauncherTranslationInput? {
        guard taskSearch == nil, skydiveRequest == nil else { return nil }
        if let input = translationInput { return input }
        guard skin == .radial, hasQuery, !isTerminalMode, !isSettingsMode,
              fileURL == nil, customCommand == nil, webRequest == nil, !isCalculatorMode,
              let input = LauncherTranslationInput("tran+" + query), input.isDictionaryCandidate else { return nil }
        return input
    }
    var radialTranslationIsRequested: Bool {
        dictionaryInput != nil && radialTranslationQuery == query
    }
    var showsDictionaryDefinition: Bool {
        guard skin != .radial || radialTranslationIsRequested else { return false }
        guard let input = dictionaryInput, input == lastDictionaryInput else { return false }
        return dictionaryDefinition != nil && !prefersWebTranslation
    }
    var translationRequests: [LauncherWebRequest] {
        guard let input = translationInput ?? ((prefersWebTranslation || radialTranslationIsRequested) ? dictionaryInput : nil),
              !isLookingUpDictionary, !showsDictionaryDefinition else { return [] }
        return translationSettings.rankedProviders(usage: usage).compactMap { $0.request(for: input.text) }
    }
    var translationContentHeight: CGFloat {
        if showsDictionaryDefinition, let dictionaryContent {
            return dictionaryContent.linearHeight
        }
        if translationRequests.isEmpty { return LauncherLayout.actionHeight }
        return LauncherLayout.sectionHeaderHeight + LauncherLayout.listInset * 2
            + CGFloat(min(5, translationRequests.count)) * LauncherLayout.translationRowHeight
    }
    var inputHeight: CGFloat { radialList?.inputHeight ?? LauncherLayout.inputHeight }

    var panelHeight: CGFloat {
        // Retain the outgoing rows until their edges have broken up, even
        // when the edit that started the transition cleared the query.
        if let radialList { return radialList.hasQuery ? radialList.panelHeight : inputHeight }
        guard hasQuery else { return inputHeight }
        if taskSearch != nil { return LauncherLayout.chromeHeight + CGFloat(max(1, taskResults.count)) * LauncherLayout.actionHeight }
        if !fileActions.isEmpty { return LauncherLayout.chromeHeight + CGFloat(fileActions.count) * LauncherLayout.actionHeight }
        if isTranslationMode { return LauncherLayout.chromeHeight + translationContentHeight }
        if isTerminalMode || results.isEmpty { return LauncherLayout.singleResultHeight }
        return LauncherLayout.chromeHeight + LauncherLayout.listInset * 2 + CGFloat(results.count) * LauncherLayout.rowHeight
    }

    var backdropMargins: CGSize { skin == .cyber || isRadialList ? LauncherLayout.cyberBackdropMargins : .zero }

    var panelSize: CGSize {
        if let radialList { return radialList.panelSize }
        if showsWheel {
            let size = radialCanvas.size
            return CGSize(width: size.width * radialScale, height: size.height * radialScale)
        }
        return CGSize(width: LauncherLayout.width + 2 * backdropMargins.width,
               height: panelHeight + 2 * backdropMargins.height)
    }

    func start(settings: AnyPublisher<AppSettings, Never>) {
        running = true
        hotKey.onPress = { [weak self] in self?.toggle() }
        subscription = settings
            .map { Preferences(enabled: $0.applicationLauncherEnabled, shortcut: $0.applicationLauncherShortcut,
                               skydiveEnabled: $0.skydiveEnabled) }
            .removeDuplicates()
            .sink { [weak self] preferences in self?.apply(preferences) }
        skinSubscription = settings
            .map { ($0.applicationLauncherSkin, $0.applicationLauncherSkin == .radial ? $0.radialPalette : $0.launcherPalette,
                    $0.radialAutoExpand) }
            .removeDuplicates(by: ==)
            .sink { [weak self] skin, palette, autoExpand in
                self?.applySkin(skin, palette: palette, autoExpand: autoExpand)
            }
    }

    private func applySkin(_ skin: LauncherSkin, palette: LauncherPalette, autoExpand: Bool) {
        let expansionChanged = radialAutoExpand != autoExpand
        radialAutoExpand = autoExpand
        let paletteChanged = self.palette != palette
        if paletteChanged { self.palette = palette }
        guard self.skin != skin else {
            if expansionChanged, skin == .radial {
                radialListOverride = nil
                resizePanel()
            }
            if paletteChanged {
                startBackdropSampling()
                updateRadialDefinitionPanel()
            }
            return
        }
        let wasRadial = self.skin == .radial
        stopRadialTracking()
        self.skin = skin
        radialListOverride = nil
        selectedIndex = skin == .radial ? LauncherRadialLayout.inputIndex : 0
        historyRoll = nil
        panel?.hasShadow = skin == .classic
        panel?.isMovableByWindowBackground = skin != .radial
        if skin == .radial {
            radialAnchor = NSEvent.mouseLocation
            followsPointer = true
        } else if wasRadial {
            let visible = panel?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            panelAnchor = positionStore.load() ?? LauncherWindowPosition(
                x: visible.midX - LauncherLayout.width / 2, top: visible.maxY - visible.height * 0.2)
        }
        resizePanel()
        if panel?.isVisible == true {
            startRadialTracking()
            DispatchQueue.main.async { [weak self] in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                panel.contentView?.layoutSubtreeIfNeeded()
                self.focusSearchField(in: panel)
            }
        }
        startBackdropSampling()
    }

    private func apply(_ preferences: Preferences) {
        if skydiveEnabled != preferences.skydiveEnabled {
            skydiveEnabled = preferences.skydiveEnabled
            cancelSkydive()
            updateResults()
        }
        enabled = preferences.enabled
        shortcut = preferences.shortcut
        registerHotKey()
        if enabled { refreshCatalog() }
        else { dismiss() }
    }

    func stop() {
        cancelSkydive()
        running = false
        scanGeneration += 1
        subscription?.cancel()
        subscription = nil
        skinSubscription?.cancel()
        skinSubscription = nil
        hotKey.unregister()
        dismiss()
    }

    func setRecordingShortcut(_ recording: Bool) {
        recordingShortcut = recording
        registerHotKey()
    }

    private func registerHotKey() {
        hotKey.unregister()
        shortcutError = nil
        guard running, enabled, !recordingShortcut else { return }
        guard shortcut.isValid else {
            shortcutError = "快捷键无效，请重新设置。"
            return
        }
        let status = hotKey.register(shortcut)
        if status != noErr {
            shortcutError = "无法注册 \(shortcut.title)（\(status)）。可能已被系统输入法或其他应用占用，请更换组合键，或在「系统设置 → 键盘 → 键盘快捷键 → 输入法」中调整。"
        }
    }

    func toggle() {
        if panel?.isVisible == true { dismiss() }
        else { show() }
    }

    func show() {
        cancelSkydive()
        stopRadialTracking()
        radialAnchor = NSEvent.mouseLocation
        followsPointer = true
        radialListOverride = nil
        presentationID += 1
        historyRoll = nil
        historyCursor = nil
        isBrowsingHistory = false
        query = ""
        launchError = nil
        updateResults()
        refreshCatalog()
        if panel == nil {
            // Take keyboard focus without raising tokcat's main window over the current app.
            let window = LauncherPanel(contentRect: NSRect(origin: .zero, size: panelSize),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.title = "tokcat 应用启动器"
            window.isReleasedWhenClosed = false
            window.isFloatingPanel = true
            window.isMovable = true
            window.isMovableByWindowBackground = skin != .radial
            window.acceptsMouseMovedEvents = true
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = skin == .classic
            window.hidesOnDeactivate = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: ApplicationLauncherView(controller: self))
            panel = window
        }
        guard let panel else { return }
        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        if skin == .radial {
            setRadialFrame()
        } else {
            let anchor = positionStore.load() ?? LauncherWindowPosition(
                x: visible.midX - LauncherLayout.width / 2, top: visible.maxY - visible.height * 0.2)
            let frame = panelFrame(anchoredAt: anchor)
            panelAnchor = contentAnchor(in: frame)
            setPanelFrame(frame)
        }
        updatePanelMouseHandling()
        panel.makeKeyAndOrderFront(nil)
        panel.contentView?.layoutSubtreeIfNeeded()
        focusSearchField(in: panel)
        startRadialTracking()
        startBackdropSampling()
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, panel.isKeyWindow else { return }
            self.focusSearchField(in: panel)
        }
    }

    private func focusSearchField(in panel: LauncherPanel) {
        guard let searchField, panel.makeFirstResponder(searchField),
              let editor = searchField.currentEditor() as? NSTextView else { return }
        let isLight = cyberBackdropIsLight ?? (panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) != .darkAqua)
        editor.insertionPointColor = skin.usesCyberAppearance || palette != .original
            ? LauncherCyberStyle(lightBackdrop: isLight, palette: palette).caret : .textColor
        editor.shadow = searchField.shadow
    }

    private func startBackdropSampling() {
        stopBackdropSampling()
        guard #available(macOS 14, *), skin.usesCyberAppearance, let panel, panel.isVisible,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
              CGPreflightScreenCaptureAccess() else { return }

        backdropTask = Task { [weak self, weak panel] in
            let sampler = LauncherBackdropSampler()
            while !Task.isCancelled, let panel, panel.isVisible {
                let inputRect = self?.radialBackdropSampleRect(in: panel)
                if let brightness = try? await sampler.brightness(behind: panel, inputRect: inputRect), !Task.isCancelled {
                    self?.updateCyberBackdrop(brightness: brightness)
                }
                try? await Task.sleep(nanoseconds: 450_000_000)
            }
        }
    }

    func updateCyberBackdrop(brightness: Double) {
        // Two thresholds keep text from flipping repeatedly on midtone backdrops.
        let cutoff = cyberBackdropIsLight.map { $0 ? 0.16 : 0.23 } ?? 0.19
        let isLight = brightness >= cutoff
        if cyberBackdropIsLight != isLight {
            cyberBackdropIsLight = isLight
            updateRadialDefinitionPanel()
        }
    }

    private func stopBackdropSampling() {
        backdropTask?.cancel()
        backdropTask = nil
        if cyberBackdropIsLight != nil { cyberBackdropIsLight = nil }
    }

    func dismiss() {
        stopRadialTracking()
        stopBackdropSampling()
        clearDictionaryLookup()
        panel?.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) { dismiss() }

    func windowDidMove(_ notification: Notification) {
        guard skin != .radial else { return }
        guard !isAdjustingFrame, let window = notification.object as? NSWindow,
              window === panel, window.isVisible else { return }
        let anchor = contentAnchor(in: window.frame)
        panelAnchor = anchor
        positionStore.save(anchor)
    }

    private func refreshCatalog() {
        guard !isIndexing, lastScan.map({ Date().timeIntervalSince($0) > 30 }) ?? true else { return }
        isIndexing = true
        suggestedSearch = nil
        scanGeneration += 1
        let generation = scanGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let index = ApplicationSearchIndex(applications: ApplicationCatalog.scan())
            DispatchQueue.main.async {
                guard let self, self.scanGeneration == generation else { return }
                self.index = index
                self.icons.removeAll()
                self.lastScan = Date()
                self.isIndexing = false
                self.updateResults(preservingRadialSelection: true)
            }
        }
    }

    private func updateResults(preservingRadialSelection: Bool = false) {
        let oldItems = preservingRadialSelection && skin == .radial ? radialItems : []
        let selectedID = oldItems.indices.contains(selectedIndex) ? oldItems[selectedIndex].id : nil
        if skin == .radial { cancelRadialAim(ignoreUntilRelease: true) }
        let recalledApplication = historyCursor.flatMap { cursor in
            history.entries.indices.contains(cursor) ? history.entries[cursor].application : nil
        }
        fileActions = fileURL.map { isFolder(at: $0) == false ? [.finder, .defaultApp] : [.finder] } ?? []
        if let search = taskSearch, let taskMonitor {
            taskResults = search.matches(sessions: taskMonitor.sessions, tasks: taskMonitor.tasks,
                                         enabled: taskMonitor.enabledSources)
        } else if !taskResults.isEmpty { taskResults = [] }
        let hasAction = taskSearch != nil || skydiveRequest != nil || !fileActions.isEmpty || isTerminalMode
            || isSettingsMode || isTranslationMode || customCommand != nil || webRequest != nil
        calculation = hasAction || recalledApplication != nil ? nil : LauncherCalculator.evaluate(query)
        results = hasQuery && !hasAction && !isCalculatorMode ? index.search(query, usage: usage) : []
        if !hasAction, let historyCursor, history.entries.indices.contains(historyCursor),
           let application = history.entries[historyCursor].application {
            let matches = index.search(query, limit: Int.max, usage: usage)
            if let recalled = matches.first(where: { $0.id == application.id }) {
                results = [recalled] + matches.filter { $0.id != recalled.id }.prefix(6)
            }
        }
        if hasQuery && !hasAction && !isCalculatorMode && results.isEmpty && !isIndexing {
            suggestedSearch = defaultSearchEngine?.request(for: query)
        } else {
            suggestedSearch = nil
        }
        updateTranslation()
        selectedIndex = skin == .radial
            ? selectedID.flatMap { id in radialItems.firstIndex { $0.id == id } } ?? LauncherRadialLayout.inputIndex : 0
        resizePanel()
    }

    private func updateTranslation() {
        let input = dictionaryInput
        if skin == .radial, !radialTranslationIsRequested {
            clearDictionaryLookup()
            return
        }
        guard input != lastDictionaryInput else { return }
        clearDictionaryLookup()
        if skin == .radial { radialTranslationQuery = query }
        lastDictionaryInput = input
        guard let input, input.isDictionaryCandidate else { return }
        isLookingUpDictionary = true
        let generation = dictionaryGeneration
        let lookup = dictionaryLookup
        let work = DispatchWorkItem { [weak self] in
            let entry = lookup(input.text).map(LauncherDictionaryEntry.init)
            DispatchQueue.main.async {
                guard let self, self.dictionaryGeneration == generation, self.dictionaryInput == input else { return }
                let previousItems = self.radialItems
                let preserveSelection = self.isRadialList || (self.showsWheel && !self.radialIsFollowing)
                let selectedID = preserveSelection && previousItems.indices.contains(self.selectedIndex)
                    ? previousItems[self.selectedIndex].id : nil
                self.dictionaryContent = entry.map(LauncherDictionaryContent.init)
                self.isLookingUpDictionary = false
                let newItems = self.radialItems
                if self.showsWheel, previousItems.map(\.id) == newItems.map(\.id) {
                    self.updateRadialDefinitionPanel()
                    return
                }
                if selectedID == "translate" {
                    // Keep Return on the chosen translation when apps also matched the word.
                    self.selectedIndex = newItems.firstIndex { $0.id == "definition" || $0.id.hasPrefix("translation:") }
                        ?? LauncherRadialLayout.inputIndex
                } else if !self.radialInputSelected {
                    self.selectedIndex = selectedID.flatMap { id in newItems.firstIndex { $0.id == id } } ?? 0
                }
                self.resizePanel()
            }
        }
        dictionaryWork = work
        dictionaryQueue.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func clearDictionaryLookup() {
        dictionaryWork?.cancel()
        dictionaryWork = nil
        dictionaryGeneration += 1
        lastDictionaryInput = nil
        dictionaryContent = nil
        radialTranslationQuery = nil
        prefersWebTranslation = false
        isLookingUpDictionary = false
        hideRadialDefinitionPanel()
    }

    func revealDictionaryDefinition() {
        guard dictionaryInput?.isDictionaryCandidate == true, !isLookingUpDictionary else { return }
        radialTranslationQuery = query
        updateTranslation()
        selectedIndex = radialItems.firstIndex { $0.id == "translate" } ?? 0
        resizePanel()
    }

    func showWebTranslations() {
        prefersWebTranslation = true
        selectedIndex = 0
        resizePanel()
    }

    func copyDictionaryDefinition() {
        guard let definition = dictionaryDefinition else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(definition, forType: .string)
        remember(kind: .translation)
        dismiss()
    }

    func clearHistory() {
        usageGeneration += 1
        usage = LauncherUsageHistory()
        usageStore.clear()
        history = LauncherHistory()
        historyCursor = nil
        isBrowsingHistory = false
        historyCount = 0
        historyStore.clear()
        updateResults()
    }

    private func recordUsage(_ target: LauncherUsageTarget) {
        usage.record(target)
        usageStore.save(usage)
    }

    private func remember(application: LauncherApplication? = nil, kind: LauncherHistoryKind? = nil) {
        history.record(text: query, application: application, kind: kind)
        historyStore.save(history)
        historyCount = history.entries.count
    }

    @discardableResult
    private func recallHistory(older: Bool) -> Bool {
        let next = historyCursor.map { $0 + (older ? 1 : -1) } ?? (older ? 0 : -1)
        guard history.entries.indices.contains(next) || (next == -1 && historyCursor != nil) else { return false }
        if historyCursor == nil {
            historyDraft = query
            draftSelection = (searchField?.currentEditor() as? NSTextView)?.selectedRange()
        }
        if showsWheel { historyRoll = HistoryRoll(previous: query, older: older) }
        if next < 0 {
            historyCursor = nil
            isBrowsingHistory = false
            query = historyDraft
        } else {
            historyCursor = next
            isBrowsingHistory = true
            query = history.entries[next].text
        }
        if let field = searchField {
            let selection = next < 0 ? draftSelection : nil
            LauncherSearchField.synchronize(field, query: query, selection: selection ?? NSRange(location: query.utf16.count, length: 0))
            updateRadialEditorState()
        }
        launchError = nil
        updateResults()
        return true
    }

    private var shouldExpandInput: Bool {
        radialAutoExpand && LauncherArcText.inputOverflows(query)
    }

    func toggleRadialList() {
        guard skin == .radial, (searchField?.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        let showList = !(layoutMotion.isActive ? layoutMotion.destinationIsList : isRadialList)
        radialListOverride = showList == shouldExpandInput ? nil : showList
        resizePanel()
        if let panel, panel.isVisible, searchField?.currentEditor() == nil { focusSearchField(in: panel) }
    }

    private func resizePanel(commitLayout: Bool = false) {
        let fill = skin == .radial && radialAutoExpand ? LauncherArcText.inputFill(query) : 0
        let showList = skin == .radial && (radialListOverride ?? (fill > 1))
        let layoutChanged = isRadialList != showList
        if !commitLayout, skin == .radial, let panel, panel.isVisible, radialLocalMonitor != nil,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let apply: () -> Void = { [weak self] in self?.resizePanel(commitLayout: true) }
            if layoutMotion.isActive {
                if layoutChanged || showList != layoutMotion.destinationIsList || radialMotion.isPaused {
                    layoutMotion.redirect(toList: showList, apply: apply)
                    return
                }
            } else if layoutChanged {
                cancelRadialAim(ignoreUntilRelease: true)
                historyRoll = nil
                radialMotion.pause()
                layoutMotion.start(self, panel: panel, toList: showList, apply: apply)
                return
            }
        }
        let pressure = !showList && radialListOverride == nil ? LauncherRingPressure.amount(fill) : 0
        if radialPressure != pressure { radialPressure = pressure }
        if layoutChanged {
            cancelRadialAim(ignoreUntilRelease: true)
            historyRoll = nil
            radialListScroll = 0
            listPin = nil
            if showList {
                radialMotion.finishImmediately()
                hideRadialDefinitionPanel()
                followsPointer = true
            }
        }
        if showList {
            radialList = makeRadialList()
        } else if layoutChanged {
            radialList = nil
        }
        if showsWheel {
            let items = radialItems
            let layout = LauncherRadialLayout(weights: items.map(\.weight))
            radialMotion.update(items: items, layout: layout,
                                animated: !layoutChanged && !layoutMotion.isActive && panel?.isVisible == true,
                                screen: panel?.screen)
        }
        guard let panel, panel.isVisible else { return }
        updatePanelMouseHandling()
        if showsWheel {
            // A changed query invalidates a pending release-to-select gesture.
            cancelRadialAim(ignoreUntilRelease: true)
            setRadialFrame()
        } else if isRadialList {
            setRadialListFrame(at: listPin ?? pointerLocation)
        } else {
            let anchor = panelAnchor ?? contentAnchor(in: panel.frame)
            setPanelFrame(panelFrame(anchoredAt: anchor))
            panel.invalidateShadow()
        }
    }

    // Store the position of the content, independent of the skin's transparent margins.
    private func contentAnchor(in frame: NSRect) -> LauncherWindowPosition {
        LauncherWindowPosition(x: frame.minX + backdropMargins.width, top: frame.maxY - backdropMargins.height)
    }

    private func panelFrame(anchoredAt anchor: LauncherWindowPosition) -> NSRect {
        let outerAnchor = LauncherWindowPosition(x: anchor.x - backdropMargins.width, top: anchor.top + backdropMargins.height)
        return LauncherWindowPlacement.frame(anchor: outerAnchor, size: panelSize,
            visibleFrames: NSScreen.screens.map(\.visibleFrame))
    }

    private func setPanelFrame(_ frame: NSRect) {
        isAdjustingFrame = true
        defer { isAdjustingFrame = false }
        let hidden = layoutMotion.isActive && panel?.contentView?.alphaValue == 0
        panel?.setFrame(frame, display: !hidden)
    }

    func icon(for application: LauncherApplication) -> NSImage {
        if let cached = icons[application.id] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: application.url.path)
        icons[application.id] = icon
        return icon
    }

    func launch(_ application: LauncherApplication) {
        guard FileManager.default.fileExists(atPath: application.url.path) else {
            launchError = "应用已被移动或删除，请重新搜索。"
            lastScan = nil
            refreshCatalog()
            return
        }
        let requestID = presentationID
        // Close before asking Launch Services to open the app; its completion
        // can arrive much later, after the user has opened another search.
        dismiss()
        remember(application: application)
        guard pendingApplications.insert(application.id).inserted else { return }
        let recordedUsageGeneration = usageGeneration
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: application.url, configuration: configuration) { [weak self] _, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.pendingApplications.remove(application.id)
                if let error {
                    self.reportError("无法打开 \(application.name)：\(error.localizedDescription)", requestID: requestID)
                } else if self.usageGeneration == recordedUsageGeneration {
                    self.recordUsage(.application(application.id))
                }
            }
        }
    }

    private func cancelSkydive() {
        skydiveTask?.cancel()
        skydiveTask = nil
    }

    func executeSkydive() {
        guard let request = skydiveRequest, skydiveTask == nil else { return }
        let requestID = presentationID
        dismiss()
        // Keep the instruction out of launcher history, including after a failed handoff.
        let send = sendToSkydive
        skydiveTask = Task { [weak self] in
            do {
                try Task.checkCancellation()
                try await send(request.instruction)
            } catch {
                guard !Task.isCancelled, let self else { return }
                let message = self.skin == .radial ? error.localizedDescription
                    : error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
                self.reportError(message, requestID: requestID)
            }
            if !Task.isCancelled { self?.skydiveTask = nil }
        }
    }

    func executeTerminalCommand() {
        guard let command = terminalCommand, !command.isEmpty else { return }
        let requestID = presentationID
        dismiss()
        remember()
        let arguments = LauncherTerminalCommand.arguments(for: command)
        runAutomation(arguments: arguments, target: "终端", requestID: requestID)
    }

    private func runAutomation(arguments: [String], target: String, requestID: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            let errors = Pipe()
            process.standardError = errors
            let failure: String?
            do {
                try process.run()
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationStatus == 0 { failure = nil }
                else {
                    let detail = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    failure = detail.contains("-1743")
                        ? "请在「系统设置 → 隐私与安全性 → 自动化」中允许 tokcat 控制\(target)。"
                        : "\(target)操作失败：\(detail.isEmpty ? "请检查系统的自动化权限。" : detail)"
                }
            } catch { failure = "\(target)操作失败：\(error.localizedDescription)" }
            if let failure {
                DispatchQueue.main.async { self?.reportError(failure, requestID: requestID) }
            }
        }
    }

    func saveCustomCommands(_ commands: [LauncherCustomCommand]) -> String? {
        if let error = LauncherConfigurationValidation.error(commands: commands, websites: webShortcuts) { return error }
        commandStore.save(commands)
        customCommands = commands
        updateResults()
        return nil
    }

    func saveWebShortcuts(_ websites: [LauncherWebShortcut]) -> String? {
        if let error = LauncherConfigurationValidation.error(commands: customCommands, websites: websites) { return error }
        webShortcutStore.save(websites)
        webShortcuts = websites
        updateResults()
        return nil
    }

    func setDefaultSearchEngine(_ id: UUID) {
        guard searchEngines.contains(where: { $0.id == id }) else { return }
        webShortcutStore.preferredSearchID = id
        preferredSearchID = id
        updateResults()
    }

    func saveTranslationSettings(_ settings: LauncherTranslationSettings) -> String? {
        if let error = settings.validationError { return error }
        var settings = settings
        settings.defaultProviderID = settings.availableProviders.first?.id
        translationStore.save(settings)
        translationSettings = settings
        updateResults()
        return nil
    }

    private func isFolder(at url: URL) -> Bool? {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else { return nil }
        // Finder treats document packages and application bundles as files.
        return directory.boolValue && !NSWorkspace.shared.isFilePackage(atPath: url.resolvingSymlinksInPath().path)
    }

    func performFileAction(_ action: LauncherFileAction, at url: URL) {
        guard let folder = isFolder(at: url) else {
            launchError = "找不到这个文件或文件夹。"
            return
        }
        let requestID = presentationID
        dismiss()
        if action == .finder && !folder {
            revealInFinder(url)
        } else if !openURL(url) {
            reportError("无法打开该路径。", requestID: requestID)
            return
        }
        remember()
    }

    func openWebRequest(_ request: LauncherWebRequest) {
        let requestID = presentationID
        dismiss()
        remember(kind: isTranslationMode ? .translation : .web)
        if openURL(request.url) {
            if let id = request.translationProviderID { recordUsage(.translation(id)) }
        } else { reportError("无法打开网址：\(request.url.absoluteString)", requestID: requestID) }
    }

    func confirmationAlert(for command: LauncherCustomCommand) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = command.displayName + "？"
        switch command.action {
        case .emptyTrash: alert.informativeText = "废纸篓中的项目将被永久删除。"
        case .quitApplications: alert.informativeText = "将请求退出其他普通应用，保留 tokcat 和访达。各应用会提示保存未完成的内容。"
        case .terminal: alert.informativeText = command.script
        }
        alert.alertStyle = .warning
        alert.addButton(withTitle: "执行").keyEquivalent = returnConfirmsCommands ? "\r" : ""
        alert.addButton(withTitle: "取消").keyEquivalent = returnConfirmsCommands ? "\u{1b}" : "\r"
        return alert
    }

    func executeCustomCommand(_ command: LauncherCustomCommand) {
        let requestID = presentationID
        dismiss()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if command.confirmBeforeRunning || command.action == .emptyTrash {
                let alert = self.confirmationAlert(for: command)
                NSApp.activate(ignoringOtherApps: true)
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            // Use the submitted keyword even if the user opened a newer search.
            self.history.record(text: command.keyword, kind: .customCommand)
            self.historyStore.save(self.history)
            self.historyCount = self.history.entries.count
            switch command.action {
            case .emptyTrash:
                self.runAutomation(arguments: ["-e", "tell application id \"com.apple.finder\" to empty trash"],
                                   target: "访达", requestID: requestID)
            case .terminal:
                self.runAutomation(arguments: LauncherTerminalCommand.arguments(for: command.script),
                                   target: "终端", requestID: requestID)
            case .quitApplications:
                for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular
                    && app.processIdentifier != ProcessInfo.processInfo.processIdentifier && app.bundleIdentifier != "com.apple.finder" {
                    app.terminate()
                }
            }
        }
    }

    func copyCalculationResult() {
        guard let result = calculation?.formattedResult else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(result, forType: .string)
        dismiss()
        remember()
    }

    func openTask(_ task: AgentTaskRecord) {
        guard let onOpenTask, let taskMonitor,
              taskMonitor.enabledSources.contains(task.session.source) else { return }
        // Do not record task titles or search terms in launcher history.
        dismiss()
        DispatchQueue.main.async { onOpenTask(task) }
    }

    func openSettings() {
        guard let onOpenSettings else { return }
        dismiss()
        remember()
        DispatchQueue.main.async { onOpenSettings() }
    }

    private func reportError(_ message: String, requestID: Int) {
        guard presentationID == requestID else { return }
        launchError = message
        if let panel, !panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            focusSearchField(in: panel)
            startRadialTracking()
            startBackdropSampling()
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        searchTextDidChange(in: field)
    }

    func searchTextDidChange(in field: NSTextField) {
        // The field's stored value can lag behind its underlined IME text.
        let text = field.currentEditor()?.string ?? field.stringValue
        updateRadialEditorState()
        guard query != text else { return }
        historyRoll = nil
        historyCursor = nil
        isBrowsingHistory = false
        query = text
        if text.isEmpty { radialListOverride = nil }
        launchError = nil
        updateResults()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        // Let the input method consume Return/Escape/arrows while composing.
        guard !textView.hasMarkedText() else { return false }
        if skin == .radial {
            let modifiers = NSApp.currentEvent?.modifierFlags.intersection([.command, .option, .shift]) ?? []
            if modifiers.isEmpty {
                if command == #selector(NSResponder.insertTab(_:)) {
                    toggleRadialList()
                    return true
                }
                let direction: LauncherRadialLayout.Direction?
                switch command {
                case #selector(NSResponder.moveLeft(_:)): direction = .left
                case #selector(NSResponder.moveRight(_:)): direction = .right
                case #selector(NSResponder.moveUp(_:)): direction = .up
                case #selector(NSResponder.moveDown(_:)): direction = .down
                default: direction = nil
                }
                if let direction {
                    if isRadialList, direction == .left || direction == .right {
                        selectedIndex = LauncherRadialLayout.inputIndex
                        return false
                    }
                    if radialInputSelected {
                        if direction == .left || direction == .right { return false }
                        if recallHistory(older: direction == .up) { return true }
                    }
                    navigateRadial(direction)
                    return true
                }
            }
            if command == #selector(NSResponder.insertNewline(_:)) {
                performRadialItem(at: radialInputSelected ? 0 : selectedIndex)
                return true
            }
        }
        switch command {
        case #selector(NSResponder.moveDown(_:)):
            if isBrowsingHistory { recallHistory(older: false) }
            else if !taskResults.isEmpty { selectedIndex = min(selectedIndex + 1, taskResults.count - 1) }
            else if !fileActions.isEmpty { selectedIndex = min(selectedIndex + 1, fileActions.count - 1) }
            else if !translationRequests.isEmpty {
                selectedIndex = min(selectedIndex + 1, translationRequests.count - 1)
            }
            else if !results.isEmpty { selectedIndex = min(selectedIndex + 1, results.count - 1) }
        case #selector(NSResponder.moveUp(_:)):
            if isBrowsingHistory || !hasQuery { recallHistory(older: true) }
            else if !translationRequests.isEmpty {
                selectedIndex = max(0, selectedIndex - 1)
            }
            else { selectedIndex = max(0, selectedIndex - 1) }
        case #selector(NSResponder.insertNewline(_:)):
            if taskSearch != nil {
                if taskResults.indices.contains(selectedIndex) { openTask(taskResults[selectedIndex]) }
            } else if let url = fileURL, fileActions.indices.contains(selectedIndex) {
                performFileAction(fileActions[selectedIndex], at: url)
            }
            else if isSettingsMode { openSettings() }
            else if skydiveRequest != nil { executeSkydive() }
            else if isTerminalMode { executeTerminalCommand() }
            else if isTranslationMode {
                if showsDictionaryDefinition { copyDictionaryDefinition() }
                else if translationRequests.indices.contains(selectedIndex) { openWebRequest(translationRequests[selectedIndex]) }
            }
            else if let command = customCommand { executeCustomCommand(command) }
            else if let request = webRequest { openWebRequest(request) }
            else if isCalculatorMode { copyCalculationResult() }
            else if results.indices.contains(selectedIndex) { launch(results[selectedIndex]) }
            else if let request = suggestedSearch { openWebRequest(request) }
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss()
        default: return false
        }
        return true
    }

    #if DEBUG
    var previewPointer: CGPoint?
    var rayEndpoint: CGPoint? { radialPointer.endpoint }
    var radialAimVector: CGPoint { radialIsAiming && !radialIsReading ? radialAim.vector : .zero }
    var previewRayEnd: CGPoint? {
        guard radialIsAiming, panel == nil, !radialIsReading else { return nil }
        return CGPoint(x: radialCanvas.center.x + radialAim.vector.x, y: radialCanvas.center.y + radialAim.vector.y)
    }

    var radialPreviewState: [String: Any] {
        let frame = panel?.frame ?? .zero
        let readingFrame = dictionaryPanel?.frame ?? .zero
        let editor = searchField?.currentEditor() as? NSTextView
        var effects: [[String: Any]] = []
        func visit(_ view: NSView) {
            if let effect = view as? NSVisualEffectView {
                let rect = effect.convert(effect.bounds, to: panel?.contentView)
                effects.append(["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height,
                                "maskWidth": effect.maskImage?.size.width ?? 0, "maskHeight": effect.maskImage?.size.height ?? 0])
            }
            for child in view.subviews { visit(child) }
        }
        if let content = panel?.contentView { visit(content) }
        return ["pid": ProcessInfo.processInfo.processIdentifier, "effects": effects,
                "reflowing": radialMotion.isAnimating, "switchingLayout": layoutMotion.isActive,
                "listProgress": layoutMotion.phase,
                "liquidFlow": radialCanvas.flow, "liquidBridges": radialCanvas.bridges.count,
                "presentation": radialCanvas.entries.map { entry in ["id": entry.id,
                    "x": entry.pose.center.x, "y": entry.pose.center.y,
                    "radius": entry.pose.radius, "span": entry.pose.span, "opacity": entry.pose.opacity,
                    "ring": entry.ring, "compression": entry.pose.compression, "departing": entry.isDeparting] as [String: Any] },
                "slots": radialLayout.slots.map { ["index": $0.index, "ring": $0.ring, "start": $0.startAngle,
                    "end": $0.endAngle, "radius": $0.radius, "x": $0.center.x, "y": $0.center.y] as [String: Any] },
                "readingVisible": dictionaryPanel?.isVisible == true,
                "readingFrame": ["x": readingFrame.minX, "y": readingFrame.minY,
                                 "width": readingFrame.width, "height": readingFrame.height],
                "readingScroll": dictionaryPanel?.previewScrollOffset ?? 0,
                "readingTextLayout": dictionaryPanel?.previewTextLayout ?? [:],
                "definition": dictionaryDefinition ?? "", "reading": radialIsReading,
                "translationRequested": radialTranslationIsRequested,
                "translationMode": isTranslationMode,
                "itemIDs": radialItems.map(\.id), "itemTitles": radialItems.map(\.title),
                "visible": panel?.isVisible == true, "following": radialIsFollowing,
                "aiming": radialIsAiming, "pointerLocked": false,
                "selected": selectedIndex, "aimIndex": radialAimIndex ?? -1,
                "vectorX": radialAimVector.x, "vectorY": radialAimVector.y,
                "query": query, "items": radialItems.count, "scale": radialScale, "list": isRadialList,
                "frame": ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height],
                "editorExists": editor != nil, "editorText": editor?.string ?? "",
                "inputSelection": radialInputSelection.location]
    }

    func configurePreview(applications: [LauncherApplication], query: String, skin: LauncherSkin = .classic,
                          palette: LauncherPalette = .original) {
        scanGeneration += 1
        lastScan = Date()
        isIndexing = false
        applySkin(skin, palette: palette, autoExpand: radialAutoExpand)
        index = ApplicationSearchIndex(applications: applications)
        self.query = query
        historyRoll = nil
        radialInputSelection = NSRange(location: query.utf16.count, length: 0)
        updateResults()
    }
    #endif
}

extension ApplicationLauncherController {
    var pointerLocation: CGPoint {
        #if DEBUG
        if let previewPointer { return previewPointer }
        #endif
        return NSEvent.mouseLocation
    }

    private func updatePanelMouseHandling() {
        // The empty wheel follows the pointer. Let clicks reach the window under its clear center.
        panel?.ignoresMouseEvents = showsWheel && radialIsFollowing && !hasQuery
    }

    private func makeRadialList() -> LauncherRadialListLayout {
        LauncherRadialListLayout(query: query, items: radialItems,
                                 definition: showsDictionaryDefinition ? dictionaryContent : nil)
    }

    // The exact landing edges must be known before any grain leaves the rim.
    // Use the live placement rules without moving or reparenting the editor.
    func burstEndpoint(list: Bool, panelFrame: CGRect) -> LauncherLayoutBurst.Endpoint {
        if list == isRadialList {
            if let radialList { return .init(frame: panelFrame, list: radialList, scroll: radialListScroll) }
            return .init(frame: panelFrame, canvas: radialCanvas, pressure: radialPressure)
        }
        let pointer = pointerLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? panel?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? panelFrame
        if list {
            let layout = makeRadialList().fitted(below: pointer, in: visible)
            let frame = LauncherRadialListLayout.frame(below: pointer, size: layout.panelSize, in: visible)
            let scroll = CGFloat(max(0, selectedIndex + 1 - layout.visibleRows)) * LauncherLayout.rowHeight
            return .init(frame: frame, list: layout, scroll: scroll)
        }
        let items = radialItems
        let canvas = LauncherRadialMotion.settledFrame(items: items, layout: .init(weights: items.map(\.weight)))
        let fill = radialAutoExpand && radialListOverride == nil ? LauncherArcText.inputFill(query) : 0
        return .init(frame: wheelFrame(canvas: canvas, anchor: pointer, visible: visible),
                     canvas: canvas, pressure: LauncherRingPressure.amount(fill))
    }

    private func setRadialListFrame(at pointer: CGPoint) {
        guard let panel, let list = radialList else { return }
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? panel.screen ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let fitted = list.fitted(below: pointer, in: visible)
        let resized = fitted.visibleRows != list.visibleRows || fitted.definitionHeight != list.definitionHeight
        if resized { radialList = fitted }
        let frame = LauncherRadialListLayout.frame(below: pointer, size: panelSize, in: visible)
        guard panel.frame != frame else { return }
        if panel.frame.size == frame.size {
            panel.setFrameOrigin(frame.origin)
        } else {
            setPanelFrame(frame)
        }
        layoutMotion.followPanel(to: panel.frame, isList: true)
    }

    private func wheelFrame(canvas: LauncherRadialMotion.Frame, anchor: CGPoint, visible: CGRect) -> CGRect {
        let scale = min(1, (visible.width - 24) / canvas.size.width, (visible.height - 24) / canvas.size.height)
        let size = CGSize(width: canvas.size.width * scale, height: canvas.size.height * scale)
        let origin = CGPoint(x: min(max(anchor.x - size.width / 2, visible.minX + 12), visible.maxX - size.width - 12),
                             y: min(max(anchor.y - canvas.extent * scale, visible.minY + 12), visible.maxY - size.height - 12))
        return CGRect(origin: origin, size: size)
    }

    private func setRadialFrame() {
        guard let panel else { return }
        let anchor = radialIsFollowing ? pointerLocation : (radialAnchor ?? pointerLocation)
        let screen = NSScreen.screens.first { NSMouseInRect(anchor, $0.frame, false) } ?? panel.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let canvas = radialCanvas
        let frame = wheelFrame(canvas: canvas, anchor: anchor, visible: visible)
        let scale = frame.width / canvas.size.width
        if radialScale != scale { radialScale = scale }
        if panel.frame != frame {
            setPanelFrame(frame)
            layoutMotion.followPanel(to: panel.frame, isList: false)
        }
        radialAnchor = CGPoint(x: frame.midX, y: frame.midY)
        updateRadialDefinitionPanel()
    }

    private func radialBackdropSampleRect(in panel: NSWindow) -> CGRect? {
        guard showsWheel else { return nil }
        let center = radialCanvas.center
        return CGRect(x: panel.frame.minX + (center.x - 80) * radialScale,
                      y: panel.frame.maxY - (center.y + LauncherRadialLayout.inputCenter.y + 10) * radialScale,
                      width: 160 * radialScale, height: 20 * radialScale)
    }

    private func startRadialTracking() {
        guard skin == .radial, panel?.isVisible == true, radialLocalMonitor == nil else { return }
        radialIgnoreCommand = NSEvent.modifierFlags.contains(.command)
        radialEditorObserver = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification,
            object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.updateRadialEditorState() } }
        radialLocalMonitor = NSEvent.addLocalMonitorForEvents(matching:
            [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .flagsChanged, .keyDown, .leftMouseDown, .scrollWheel]
        ) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                return self.handleRadialEvent(event) == nil
            }
            return consumed ? nil : event
        }
        radialGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching:
            [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        ) { [weak self] event in MainActor.assumeIsolated { self?.handleRadialMotion(event) } }
    }

    private func stopRadialTracking() {
        layoutMotion.finish(commit: false)
        if listPin != nil { listPin = nil }
        cancelRadialAim(ignoreUntilRelease: false)
        radialMotion.finishImmediately()
        hideRadialDefinitionPanel()
        if let radialLocalMonitor { NSEvent.removeMonitor(radialLocalMonitor) }
        if let radialGlobalMonitor { NSEvent.removeMonitor(radialGlobalMonitor) }
        radialLocalMonitor = nil
        radialGlobalMonitor = nil
        if let radialEditorObserver { NotificationCenter.default.removeObserver(radialEditorObserver) }
        radialEditorObserver = nil
        radialIgnoreCommand = false
        radialReadingMomentum = false
    }

    private func handleRadialEvent(_ event: NSEvent) -> NSEvent? {
        guard skin == .radial, panel?.isVisible == true else { return event }
        switch event.type {
        case .flagsChanged:
            let command = event.modifierFlags.contains(.command)
            if layoutMotion.isActive && command && layoutMotion.destinationIsList != isRadialList {
                layoutMotion.finish()
            }
            if isRadialList {
                // Leave Command shortcuts and text editing with the native field.
                // Holding the key simply lets the pointer enter the moving list.
                if command && listPin == nil {
                    listPin = pointerLocation
                } else if !command, listPin != nil {
                    listPin = nil
                    setRadialListFrame(at: pointerLocation)
                }
                radialIgnoreCommand = command
                return event
            }
            let other = !event.modifierFlags.intersection([.option, .control, .shift]).isEmpty
            if !command {
                if radialIsAiming { finishRadialAim(commit: true) }
                radialIgnoreCommand = false
            } else if other {
                cancelRadialAim(ignoreUntilRelease: true)
                radialIgnoreCommand = true
            } else if !radialIgnoreCommand, !radialIsAiming {
                _ = beginRadialAim()
            }
        case .keyDown:
            guard (event.window ?? NSApp.keyWindow) === panel else { return event }
            let isComposing = (searchField?.currentEditor() as? NSTextView)?.hasMarkedText() == true
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 48, modifiers.isEmpty, !isComposing {
                if !event.isARepeat { toggleRadialList() }
                return nil
            }
            // Route ⌘-arrows before the field editor, keeping ⌘←/→ for editing the input.
            if modifiers == .command, !isComposing {
                let direction: LauncherRadialLayout.Direction?
                switch event.keyCode {
                case 126: direction = .up
                case 125: direction = .down
                case 123 where showsWheel && !radialInputSelected: direction = .left
                case 124 where showsWheel && !radialInputSelected: direction = .right
                default: direction = nil
                }
                if let direction {
                    radialIgnoreCommand = true
                    navigateRadial(direction)
                    return nil
                }
            }
            if event.keyCode == 53, !isComposing {
                cancelRadialAim(ignoreUntilRelease: true)
                dismiss()
                return nil
            }
            if !isComposing, event.keyCode == 36 || event.keyCode == 76 {
                if radialIsAiming {
                    finishRadialAim(commit: true)
                    return nil
                }
                // Arrow navigation cancels aiming, but Command may still be held.
                if modifiers == .command, !radialInputSelected {
                    performRadialItem(at: selectedIndex)
                    return nil
                }
            }
            if radialIsAiming {
                // Cmd-C/V/A/Tab and text editing retain their native behavior.
                cancelRadialAim(ignoreUntilRelease: true)
            }
        case .leftMouseDown:
            layoutMotion.finish()
            // Clicking a control in another tokcat window need not change the key window.
            guard event.window === panel else {
                if let window = event.window, window !== dictionaryPanel { dismiss() }
                return event
            }
            if radialIsAiming { finishRadialAim(commit: true); return nil }
            if isRadialList, let field = searchField,
               field.bounds.contains(field.convert(event.locationInWindow, from: nil)) {
                selectedIndex = LauncherRadialLayout.inputIndex
            }
        case .scrollWheel:
            layoutMotion.finish()
            if handleRadialReadingScroll(event) { return nil }
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            handleRadialMotion(event)
        default: break
        }
        return event
    }

    private func handleRadialReadingScroll(_ event: NSEvent) -> Bool {
        // Consume the tail of a reading gesture after Command is released, so
        // trackpad momentum cannot scroll the app behind the transparent wheel.
        let momentum = !event.momentumPhase.isEmpty
        let beginsGesture = event.phase.contains(.began)
            || (!momentum && event.phase.isEmpty && event.scrollingDeltaY != 0)
        if beginsGesture { radialReadingMomentum = false }
        let suppressTail = radialReadingMomentum && (momentum || !event.phase.isEmpty)
        guard event.modifierFlags.contains(.command), !radialIgnoreCommand,
              showsDictionaryDefinition, dictionaryPanel?.isVisible == true,
              (searchField?.currentEditor() as? NSTextView)?.hasMarkedText() != true else {
            if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                radialReadingMomentum = false
            }
            return suppressTail
        }
        guard event.scrollingDeltaY != 0 else { return true }
        guard radialIsAiming || beginRadialAim() else { return false }
        // Scrolling owns this Command hold. Release must never execute the
        // result that the ray happened to point at before reading began.
        radialAim.cancel()
        radialIsReading = true
        radialReadingMomentum = true
        radialPointer.hide()
        radialAimIndex = nil
        dictionaryPanel?.scroll(by: -event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 18))
        if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
            radialReadingMomentum = false
        }
        return true
    }

    private func handleRadialMotion(_ event: NSEvent) {
        guard skin == .radial, let panel, panel.isVisible else { return }
        if isRadialList {
            if radialIsFollowing, event.type == .mouseMoved {
                setRadialListFrame(at: pointerLocation)
            }
            return
        }
        if radialIsAiming {
            updateRadialAim()
        } else if radialIsFollowing {
            setRadialFrame()
        } else {
            let point = LauncherRadialAim.vector(to: pointerLocation, in: panel.frame, scale: radialScale)
            if point.y < 0, abs(hypot(point.x, point.y) - LauncherRadialLayout.inputRadius) <= LauncherRadialLayout.inputThickness / 2 {
                selectRadialHover(LauncherRadialLayout.inputIndex)
            } else if let id = radialMotion.hitTest(point), let index = radialItems.firstIndex(where: { $0.id == id }) {
                selectRadialHover(index)
            }
        }
    }

    @discardableResult
    func beginRadialAim() -> Bool {
        layoutMotion.finish()
        guard showsWheel,
              (searchField?.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return false }
        // Freeze the actual, possibly screen-clamped wheel. The system cursor
        // keeps its native speed and remains free to travel outside the panel.
        if radialMotion.isAnimating { radialMotion.finishImmediately() }
        if panel?.isVisible == true { setRadialFrame() }
        radialWasFollowing = radialIsFollowing
        followsPointer = false
        aimingLayout = radialLayout
        let point = panel.map { LauncherRadialAim.vector(to: pointerLocation, in: $0.frame, scale: radialScale) }
        radialAim.begin(at: point ?? .zero)
        radialIsAiming = true
        radialAimIndex = nil
        updateRadialAim()
        return true
    }

    private func updateRadialAim() {
        guard radialIsAiming, !radialIsReading, let panel else { return }
        let pointer = pointerLocation
        let vector = LauncherRadialAim.vector(to: pointer, in: panel.frame, scale: radialScale)
        pointRadialAim(at: vector)
        let light = cyberBackdropIsLight ?? (panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua)
        radialPointer.show(over: panel, at: pointer, style: .init(lightBackdrop: light, palette: palette))
    }

    func pointRadialAim(at vector: CGPoint) {
        guard radialIsAiming, !radialIsReading else { return }
        radialAim.point(at: vector)
        let index = radialAim.target(in: aimingLayout)
        if radialAimIndex != index { radialAimIndex = index }
    }

    func finishRadialAim(commit: Bool) {
        guard radialIsAiming else { return }
        if !commit {
            radialAim.cancel()
        } else if !radialIsReading, let panel {
            // A release can arrive before the last coalesced mouseMoved.
            radialAim.point(at: LauncherRadialAim.vector(to: pointerLocation, in: panel.frame, scale: radialScale))
        }
        let selected = radialAim.end(in: aimingLayout)
        radialPointer.hide()
        radialIsAiming = false
        radialIsReading = false
        radialAimIndex = nil
        followsPointer = radialWasFollowing
        if let selected {
            selectedIndex = selected
            performRadialItem(at: selected)
        }
        if commit, showsWheel, radialIsFollowing, panel?.isVisible == true { setRadialFrame() }
    }

    private func cancelRadialAim(ignoreUntilRelease: Bool) {
        let wasAiming = radialIsAiming
        finishRadialAim(commit: false)
        if ignoreUntilRelease, wasAiming { radialIgnoreCommand = true }
    }

    func navigateRadial(_ direction: LauncherRadialLayout.Direction) {
        if layoutMotion.isActive && layoutMotion.destinationIsList != isRadialList { layoutMotion.finish() }
        cancelRadialAim(ignoreUntilRelease: true)
        if let radialList {
            switch direction {
            case .down: selectedIndex = min(selectedIndex + 1, radialList.items.count - 1)
            case .up:
                // Command-Up bypasses history even if the recalled query expanded.
                if radialInputSelected {
                    if !radialList.items.isEmpty { selectedIndex = 0 }
                } else { selectedIndex -= 1 }
            case .left, .right: break
            }
            return
        }
        followsPointer = false
        updatePanelMouseHandling()
        let positions = Dictionary(uniqueKeysWithValues: radialCanvas.entries.compactMap { entry -> (Int, CGPoint)? in
            guard !entry.isDeparting, let index = radialItems.firstIndex(where: { $0.id == entry.id }) else { return nil }
            return (index, entry.pose.center)
        })
        if let index = radialLayout.neighbor(of: selectedIndex, direction: direction, positions: positions) { selectedIndex = index }
    }

    func selectRadialHover(_ index: Int) {
        guard !radialIsFollowing, !radialIsAiming, index == LauncherRadialLayout.inputIndex || radialItems.indices.contains(index) else { return }
        if selectedIndex != index { selectedIndex = index }
    }

    func updateRadialEditorState() {
        guard skin == .radial, let editor = searchField?.currentEditor() as? NSTextView else { return }
        if radialInputSelection != editor.selectedRange() { radialInputSelection = editor.selectedRange() }
        if radialMarkedRange != editor.markedRange() { radialMarkedRange = editor.markedRange() }
    }

    private func updateRadialDefinitionPanel() {
        guard showsWheel, let panel, panel.isVisible, showsDictionaryDefinition,
              let dictionaryContent else { hideRadialDefinitionPanel(); return }
        let reading = dictionaryPanel ?? LauncherDictionaryPanel()
        dictionaryPanel = reading
        let light = cyberBackdropIsLight ?? (panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua)
        reading.update(word: dictionaryInput?.text ?? "词典释义", content: dictionaryContent,
                       style: LauncherCyberStyle(lightBackdrop: light, palette: palette))
        let size = reading.preferredSize
        let visible = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? panel.frame
        var origin = CGPoint(x: panel.frame.maxX + 8, y: panel.frame.maxY - size.height)
        if origin.x + size.width > visible.maxX - 12 {
            origin.x = panel.frame.minX - size.width - 8
            if origin.x < visible.minX + 12 {
                origin.x = panel.frame.midX - size.width / 2
                origin.y = panel.frame.minY - size.height - 8
            }
        }
        origin.x = min(max(origin.x, visible.minX + 12), visible.maxX - size.width - 12)
        origin.y = min(max(origin.y, visible.minY + 12), visible.maxY - size.height - 12)
        if reading.parent !== panel { panel.addChildWindow(reading, ordered: .above) }
        reading.level = panel.level
        reading.setFrame(CGRect(origin: origin, size: size), display: true)
        if !reading.isVisible { reading.orderFront(nil) }
    }

    private func hideRadialDefinitionPanel() {
        guard let dictionaryPanel else { return }
        dictionaryPanel.orderOut(nil)
        dictionaryPanel.parent?.removeChildWindow(dictionaryPanel)
        dictionaryPanel.alphaValue = 1
    }
}

private final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
