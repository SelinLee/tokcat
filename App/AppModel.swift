import Foundation
import TokcatKit
import Combine
import UserNotifications
import AppKit

/// Ties together local agent monitoring, usage history, and the desktop companion.
/// Codex quota stays visible between client launches.
@MainActor
final class AppModel: ObservableObject {
    let applicationLauncher = ApplicationLauncherController()
    @Published private(set) var recentEvents: [TokenEvent] = []
    @Published private(set) var totalCostUSD: Double = 0
    @Published private(set) var todayTotals: UsageStore.Totals?
    @Published private(set) var usageWriteError: String?
    var todayTokens: Int { todayTotals?.tokens ?? 0 }
    var todayCostUSD: Double { todayTotals?.cost ?? 0 }
    let usageDashboard: UsageDashboardStore
    /// High-frequency rates / system / menu-bar activity live here so the main
    /// window is not rebuilt on every menu-bar animation tick.
    let liveMetrics = LiveMetricsStore()
    let taskMonitor = TaskMonitorStore()
    let networkTraffic = NetworkTrafficStore()
    let applicationTraffic = ApplicationTrafficStore()
    private var networkDashboardVisible = false

    var systemMetrics: SystemMetrics { liveMetrics.systemMetrics }
    var tokensPerSecond: Double { liveMetrics.tokensPerSecond }
    var usdPerSecond: Double { liveMetrics.usdPerSecond }
    var menuBarActivity: MenuBarAgentActivity { liveMetrics.menuBarActivity }
    /// Last local Codex quota observation, shared by all quota readouts.
    var codexUsage: CodexUsageSnapshot? { liveMetrics.codexUsage }
    @Published private(set) var isCodexClientRunning = false
    @Published private(set) var latestModel: String?
    @Published private(set) var latestSource: AgentSource?
    @Published private(set) var isProviderBackfilling = false
    @Published private(set) var providerBackfillUpdatedCount = 0
    @Published private(set) var providerBackfillDeletedProxyCount = 0
    @Published private(set) var providerBackfillScannedCount = 0
    @Published private(set) var providerBackfillFinishedAt: Date?
    @Published private(set) var providerBackfillError: String?
    @Published var settings: AppSettings {
        didSet {
            // Never block the UI on UserDefaults encode/write or pricing rebuilds.
            // Side effects + persistence are coalesced on the next runloop tick.
            scheduleSettingsCommit(from: oldValue)
        }
    }

    /// Shared across main + serial adapter queue; all mutations stay on `adapterQueue`.
    nonisolated(unsafe) private let ingestion: UsageIngestion?
    private let systemMetricsMonitor: SystemMetricsMonitor
    private let store: UsageStore?
    private let settingsStore: AppSettingsStore
    private var throughputTracker = ThroughputTracker(windowSeconds: 12, idleZeroSeconds: 3)
    nonisolated(unsafe) private let sessionMonitor: AgentSessionMonitor
    private let sessionQueue = DispatchQueue(label: "com.tokcat.sessions", qos: .utility)
    private var sessionTimer: Timer?
    private var isSessionPolling = false
    private var hasPolledSessions = false
    private var agentViewing = AgentViewingTracker()
    private var agentActivationObserver: NSObjectProtocol?
    private var viewedReminderTimer: Timer?
    private var reminderRevision: UInt64 = 0
    private var observingCodexReminders = false
    // The SQLite connections are owned exclusively by sessionQueue.
    nonisolated(unsafe) private let codexReadState = CodexReadStateReader()
    @Published var sessionMonitoringMessage: String?
    private var timer: Timer?
    private var menuBarAnimTimer: Timer?
    /// Dedicated cadence for network sampling + status-bar metric refresh,
    /// independent of the general poll (which adaptively backs off when idle).
    private var networkTimer: Timer?
    private var codexUsageTimer: Timer?
    private let codexUsageReader = CodexLocalUsageReader()
    private var codexUsageCache = CodexUsageCache()
    private var codexUsageRead: Task<Void, Never>?
    private var nextCodexAppServerQuery = Date.distantPast
    private var codexQueryError: String?
    private var codexClientObservers: [NSObjectProtocol] = []
    static let codexUsageRefreshInterval: TimeInterval = 15
    private static let codexAppServerRefreshInterval: TimeInterval = 60
    private weak var companionWindowController: DesktopCompanionWindowController?
    /// Prevents overlapping live adapter polls.
    private var isAdapterPolling = false
    private var providerBackfillTask: Task<Void, Never>?
    private var didAutoProviderBackfill = false
    private var didAutoCodexHistoryRepair = false
    private var codexRepairTask: Task<Void, Never>?
    /// Single serial queue for all adapter I/O (live + historical).
    /// Shared mutable offset maps must never be touched concurrently.
    private let adapterQueue = DispatchQueue(label: "com.tokcat.adapters", qos: .utility)
    private var historyWorkItem: DispatchWorkItem?
    /// Consecutive empty historical batches; stop scanning after this threshold.
    private var historicalIdleStreak = 0
    private var isHistoricalScanComplete = false
    /// Active timer interval (may differ from settings while adaptive idle backoff is on).
    private var activePollInterval: TimeInterval = 0
    private var consecutiveQuietPolls = 0
    /// Coalesces rapid settings edits (pricing text fields) into one save/apply.
    private var pendingSettingsCommit: DispatchWorkItem?
    private var settingsCommitBaseline: AppSettings?

    init(
        settingsStore: AppSettingsStore = AppSettingsStore(),
        companionWindowController: DesktopCompanionWindowController? = nil,
        usageStoreURL: URL = UsageStore.defaultFileURL(),
        sessionMonitor: AgentSessionMonitor = AgentSessionMonitor()
    ) {
        let settings = settingsStore.load()
        let pricing = settings.pricingTable
        self.systemMetricsMonitor = SystemMetricsMonitor()
        self.settingsStore = settingsStore
        self.sessionMonitor = sessionMonitor
        self.settings = settings
        self.companionWindowController = companionWindowController

        let store: UsageStore?
        var initialOffsets: [String: UInt64] = [:]
        do {
            let opened = try UsageStore(fileURL: usageStoreURL)
            initialOffsets = try opened.loadAdapterOffsets()
            store = opened
        } catch {
            // An unreadable cursor map must not be treated as an empty history.
            store = nil
        }
        self.store = store
        usageDashboard = UsageDashboardStore(pricing: pricing) { interval in
            guard let store else { throw UsageStoreError.openFailed("Usage database unavailable") }
            return try store.loadTokenEvents(from: interval.start, to: interval.end)
        }
        // Exclude WorkBuddy span markers and proxy cursors from the JSONL readers.
        let logs = initialOffsets.filter { $0.key.hasSuffix(".jsonl") }
        let ccSwitchAdapter = CCSwitchAdapter(pricingTable: pricing, initialOffsets: initialOffsets)
        let adapters: [AgentAdapter] = [
            ClaudeCodeAdapter(pricingTable: pricing, initialOffsets: logs),
            CodexCLIAdapter(pricingTable: pricing, initialOffsets: logs),
            OpenClawAdapter(pricingTable: pricing, initialOffsets: logs),
            WorkBuddyAdapter(pricingTable: pricing, initialOffsets: initialOffsets),
            WorkBuddyAdapter(tracesDirectory: WorkBuddyAdapter.aiTracesDirectory, source: .workBuddyAI,
                             pricingTable: pricing, initialOffsets: initialOffsets),
            KimiAdapter(pricingTable: pricing, initialOffsets: logs),
            DeepSeekHarnessAdapter(pricingTable: pricing),
            CursorAdapter(pricingTable: pricing, initialOffsets: logs),
            GeminiCLIAdapter(pricingTable: pricing, initialOffsets: logs),
            ccSwitchAdapter
        ]
        let adapterHub = CompositeAgentAdapter(adapters: adapters, enabled: settings.enabledAgents)
        self.ingestion = store.map {
            UsageIngestion(store: $0, adapters: adapterHub, proxy: ccSwitchAdapter,
                           enabled: settings.enabledAgents, pricing: pricing)
        }
        if store == nil { usageWriteError = "用量数据库不可用，已暂停采集。请检查磁盘空间与访问权限后重启。" }

        // Seed the very first menu bar label before handing the monitor to sessionQueue.
        let cached = sessionMonitor.snapshot(enabled: settings.enabledAgents)
        liveMetrics.setAgentSessions(cached)
        taskMonitor.update(sessions: cached, tasks: [], enabled: settings.enabledAgents)
        refreshMenuBarActivity()
    }

    func attachCompanionWindow(_ controller: DesktopCompanionWindowController) {
        companionWindowController = controller
        applyDesktopPetVisibility()
    }

    func start() {
        isHistoricalScanComplete = false
        historicalIdleStreak = 0
        consecutiveQuietPolls = 0
        // Show saved totals before the initial scan of the agents' log directories.
        adapterQueue.async { [weak self] in
            guard let value = try? self?.ingestion?.snapshot().snapshot else { return }
            DispatchQueue.main.async { [weak self] in self?.applyUsageSnapshot(value) }
        }
        startMenuBarAnimation()
        agentActivated(bundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, now: Date())
        agentActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            let activatedAt = Date()
            Task { @MainActor in self?.agentActivated(bundleIdentifier: bundleID, now: activatedAt) }
        }
        pollSessions()
        let sessionTimer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollSessions()
                self?.reconcileCodexClientState()
            }
        }
        RunLoop.main.add(sessionTimer, forMode: .common)
        self.sessionTimer = sessionTimer
        rescheduleNetworkTimer(resetSampling: true)
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            codexClientObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] notification in
                guard (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .bundleIdentifier == "com.openai.codex" else { return }
                Task { @MainActor in self?.updateCodexClientState() }
            })
        }
        updateCodexClientState()
        poll()
        rescheduleTimer()
        scheduleHistoricalScan(after: 1.5)
        // One-shot historical provider attribution after live monitoring is up.
        scheduleProviderBackfill(after: 2.5)
        // Repair Codex rows that lost model/provider after mid-file resume.
        scheduleCodexHistoryRepair(after: 3.0)
    }


    func stop() {
        applicationTraffic.stop()
        for observer in codexClientObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        codexClientObservers.removeAll()
        codexUsageRead?.cancel()
        codexUsageRead = nil
        liveMetrics.setCodexUsage(nil)
        if let agentActivationObserver { NSWorkspace.shared.notificationCenter.removeObserver(agentActivationObserver) }
        agentActivationObserver = nil
        reminderRevision &+= 1
        agentViewing = AgentViewingTracker()
        stopObservingCodexReminders()
        viewedReminderTimer?.invalidate()
        viewedReminderTimer = nil
        sessionTimer?.invalidate()
        sessionTimer = nil
        timer?.invalidate()
        timer = nil
        menuBarAnimTimer?.invalidate()
        menuBarAnimTimer = nil
        networkTimer?.invalidate()
        networkTimer = nil
        codexUsageTimer?.invalidate()
        codexUsageTimer = nil
        historyWorkItem?.cancel()
        historyWorkItem = nil
        usageDashboard.hide()
        cancelProviderBackfill()
        cancelCodexHistoryRepair()
        pendingSettingsCommit?.cancel()
        pendingSettingsCommit = nil
        // Persist pending edits without restarting timers or scans on quit.
        if settingsCommitBaseline != nil {
            settingsStore.save(settings)
            settingsCommitBaseline = nil
        }
        isAdapterPolling = false
        historicalIdleStreak = 0
        consecutiveQuietPolls = 0
        activePollInterval = 0
    }

    func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        var next = settings
        mutate(&next)
        next.pollIntervalSeconds = next.clampedPollIntervalSeconds
        next.menuBarRefreshIntervalSeconds = next.clampedMenuBarRefreshIntervalSeconds
        next.menuBarCatIconScale = next.clampedCatIconScale
        next.menuBarTextScale = next.clampedTextScale
        next.menuBarVerticalOffset = next.clampedVerticalOffset
        settings = next
    }

    /// An explicit placement choice is an immediate desktop action, including
    /// when the companion was hidden. Persistence remains debounced independently.
    func selectDesktopPetPosition(_ position: PetDockPosition) {
        updateSettings {
            $0.desktopPetDockPosition = position.fixedPosition
            $0.showDesktopPet = true
        }
        companionWindowController?.applyPlacementChoice()
    }

    func selectCompanionAppearance(_ appearance: CompanionAppearance) {
        updateSettings {
            $0.desktopCompanionAppearance = appearance
            $0.showDesktopPet = true
        }
        companionWindowController?.applyPlacementChoice()
    }

    func selectCompanionHeadDisplay(_ display: CompanionHeadDisplay) {
        updateSettings { $0.desktopCompanionHeadDisplay = display }
        applyDesktopPetVisibility()
    }

    func resetSettings() {
        settings = .default
    }

    private func scheduleSettingsCommit(from oldValue: AppSettings) {
        if settingsCommitBaseline == nil {
            settingsCommitBaseline = oldValue
        }
        pendingSettingsCommit?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let baseline = self.settingsCommitBaseline ?? oldValue
            self.settingsCommitBaseline = nil
            self.commitSettings(from: baseline, settings: self.settings)
        }
        pendingSettingsCommit = work
        // Short debounce so typing rates stays fluid while still feeling instant.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func commitSettings(from oldValue: AppSettings, settings: AppSettings) {
        // Persist after UI settles. Encode is usually cheap; keep it off the
        // critical path of TextField typing by using the next utility turn.
        let snapshot = settings
        settingsStore.save(snapshot)
        applySettingsSideEffects(from: oldValue)
    }

    private func applySettingsSideEffects(from oldValue: AppSettings) {
        if settings.notifyAgentEvents && !oldValue.notifyAgentEvents {
            requestAgentNotifications()
        }
        if oldValue.enabledAgentSources != settings.enabledAgentSources {
            liveMetrics.setAgentSessions(liveMetrics.agentSessions.filter { settings.enabledAgents.contains($0.source) })
            refreshLiveRates(now: Date())
            taskMonitor.update(sessions: liveMetrics.agentSessions, tasks: taskMonitor.tasks, enabled: settings.enabledAgents)
            pollSessions()
        }
        if settings.protectConcurrentReminders != oldValue.protectConcurrentReminders ||
           oldValue.enabledAgentSources != settings.enabledAgentSources {
            acknowledgeViewedReminders()
        }
        if oldValue.pollIntervalSeconds != settings.pollIntervalSeconds {
            rescheduleTimer()
        }
        if (networkTimer != nil) != needsNetworkSampling {
            rescheduleNetworkTimer(resetSampling: true)
        } else if oldValue.menuBarRefreshIntervalSeconds != settings.menuBarRefreshIntervalSeconds {
            rescheduleNetworkTimer(resetSampling: false)
        }
        if oldValue.showsMenuBarCodexUsage != settings.showsMenuBarCodexUsage
            || oldValue.showCodexUsageSummary != settings.showCodexUsageSummary {
            rescheduleCodexUsageTimer()
        }
        if oldValue.showDesktopPet != settings.showDesktopPet {
            applyDesktopPetVisibility()
        }
        if (oldValue.desktopCompanionAppearance != settings.desktopCompanionAppearance
            || oldValue.desktopPetDockPosition != settings.desktopPetDockPosition
            || oldValue.desktopCompanionHeadDisplay != settings.desktopCompanionHeadDisplay),
           settings.showDesktopPet {
            applyDesktopPetVisibility()
        }

        if oldValue.enabledAgentSources != settings.enabledAgentSources {
            let enabled = settings.enabledAgents
            adapterQueue.async { [weak self] in self?.ingestion?.setEnabled(enabled) }
            if !enabled.contains(.codexCLI) { cancelCodexHistoryRepair() }
            else if !oldValue.enabledAgents.contains(.codexCLI) { scheduleCodexHistoryRepair(after: 3) }
            if !enabled.contains(.ccSwitch) { cancelProviderBackfill() }
            else if !oldValue.enabledAgents.contains(.ccSwitch) { scheduleProviderBackfill(after: 2.5) }
            // Newly enabled adapters may still have historical work.
            isHistoricalScanComplete = false
            historicalIdleStreak = 0
            scheduleHistoricalScan(after: 2.0)
        }

        if oldValue.pricingEntries != settings.pricingEntries
            || oldValue.fallbackPricing != settings.fallbackPricing {
            let table = settings.pricingTable
            usageDashboard.invalidate(pricing: table)
            // Adapter pricing is only used during poll; update on the adapter queue.
            adapterQueue.async { [weak self] in
                self?.ingestion?.updatePricingTable(table)
            }
        }
    }

    private func applyDesktopPetVisibility() {
        companionWindowController?.setPetVisible(settings.showDesktopPet)
    }

    private func rescheduleTimer(forceInterval: TimeInterval? = nil) {
        timer?.invalidate()
        let base = settings.clampedPollIntervalSeconds
        let interval = forceInterval ?? effectivePollInterval(base: base)
        activePollInterval = interval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    private var needsNetworkSampling: Bool {
        settings.showNetwork || settings.showsMenuBarNetwork || networkDashboardVisible
    }

    func setNetworkDashboardVisible(_ visible: Bool) {
        let wasSampling = needsNetworkSampling
        networkDashboardVisible = visible
        if wasSampling != needsNetworkSampling {
            rescheduleNetworkTimer(resetSampling: true)
        }
    }

    /// Runs the menu-bar network sampler at the user's chosen refresh cadence.
    /// Decoupled from `rescheduleTimer` so the status bar stays snappy even when
    /// the heavier general poll backs off while the machine is idle.
    private func rescheduleNetworkTimer(resetSampling: Bool) {
        networkTimer?.invalidate()
        networkTimer = nil
        if resetSampling {
            systemMetricsMonitor.resetNetworkSampling()
        }
        guard needsNetworkSampling else { return }

        let interval = settings.clampedMenuBarRefreshIntervalSeconds
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshNetworkMetrics() }
        }
        RunLoop.main.add(timer, forMode: .common)
        networkTimer = timer
        // Paint an immediate sample so the readout appears without waiting a full interval.
        refreshNetworkMetrics()
    }

    @MainActor
    private func refreshNetworkMetrics() {
        guard needsNetworkSampling else { return }
        let now = Date()
        let rates = systemMetricsMonitor.sampleNetwork(now: now)
        networkTraffic.record(systemMetricsMonitor.lastNetworkSample, at: now)
        var metrics = liveMetrics.systemMetrics
        metrics.networkInBytesPerSecond = rates.inbound
        metrics.networkOutBytesPerSecond = rates.outbound
        metrics.sampledAt = now
        liveMetrics.setSystemMetrics(metrics)
    }

    // MARK: - Codex usage (menu bar)

    /// Whether the Codex usage readout is wanted anywhere in the UI.
    private var isCodexUsageEnabled: Bool {
        settings.showsMenuBarCodexUsage || settings.showCodexUsageSummary
    }

    private static var codexDesktopClient: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
            .first { !$0.isTerminated }
    }

    private func updateCodexClientState() {
        isCodexClientRunning = Self.codexDesktopClient != nil
        nextCodexAppServerQuery = .distantPast
        codexQueryError = nil
        rescheduleCodexUsageTimer()
    }

    /// Workspace notifications can be missed during client restarts. Recover
    /// without waiting for another launch or requiring a Tokcat restart.
    private func reconcileCodexClientState() {
        guard (Self.codexDesktopClient != nil) != isCodexClientRunning else { return }
        updateCodexClientState()
    }

    private func rescheduleCodexUsageTimer() {
        codexUsageRead?.cancel()
        codexUsageRead = nil
        codexUsageTimer?.invalidate()
        codexUsageTimer = nil
        guard isCodexUsageEnabled else {
            liveMetrics.setCodexUsage(nil)
            return
        }
        if let saved = codexUsageCache.snapshot { liveMetrics.setCodexUsage(isCodexClientRunning ? saved.currentWindows(at: Date()) : saved) }
        guard isCodexClientRunning else {
            // First launch after upgrading may have logs but no saved observation.
            if codexUsage == nil { readCodexUsage() }
            return
        }
        let timer = Timer(timeInterval: Self.codexUsageRefreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshCodexUsage() }
        }
        RunLoop.main.add(timer, forMode: .common)
        codexUsageTimer = timer
        refreshCodexUsage()
    }

    private func refreshCodexUsage(force: Bool = false) {
        guard isCodexUsageEnabled, codexUsageTimer != nil else { return }
        guard let client = Self.codexDesktopClient else {
            updateCodexClientState()
            return
        }
        readCodexUsage(clientBundle: client.bundleURL, force: force)
    }

    private func readCodexUsage(clientBundle: URL? = nil, force: Bool = false) {
        guard codexUsageRead == nil else { return }
        let reader = codexUsageReader
        codexUsageRead = Task { [weak self] in
            let snapshot = await reader.read(includingExpired: true)
            guard !Task.isCancelled, let self else { return }
            defer { if !Task.isCancelled { self.codexUsageRead = nil } }
            guard self.isCodexClientRunning == (Self.codexDesktopClient != nil) else {
                self.updateCodexClientState()
                return
            }
            let latest = self.codexUsageCache.record(snapshot)
            let now = Date()
            guard self.isCodexClientRunning else {
                self.liveMetrics.setCodexUsage(latest)
                return
            }
            let interval = Self.codexAppServerRefreshInterval
            let refreshDue = latest.needsRefresh(now: now, maxAge: interval)
            var current = latest.currentWindows(at: now)
            if !refreshDue { self.codexQueryError = nil }
            if let message = self.codexQueryError { current.errorMessage = message }
            self.liveMetrics.setCodexUsage(current)
            guard force || (now >= self.nextCodexAppServerQuery && refreshDue) else { return }
            self.nextCodexAppServerQuery = now.addingTimeInterval(interval)
            guard let clientBundle, let executable = CodexAppServerUsageReader.executable(in: clientBundle) else {
                self.codexQueryError = "未找到桌面客户端自带的 Codex 程序"
                current.errorMessage = self.codexQueryError
                self.liveMetrics.setCodexUsage(current)
                return
            }
            let live = await CodexAppServerUsageReader.read(executable: executable)
            guard !Task.isCancelled, Self.codexDesktopClient != nil else { return }
            self.codexQueryError = live.errorMessage
            var display = self.codexUsageCache.record(live).currentWindows(at: Date())
            if let message = live.errorMessage { display.errorMessage = message }
            self.liveMetrics.setCodexUsage(display)
        }
    }

    func refreshCodexUsageNow() {
        refreshCodexUsage(force: true)
    }

    /// Stretch the poll timer while the machine is quiet so idle cost drops
    /// without making active token streaming feel laggy.
    private func effectivePollInterval(base: TimeInterval) -> TimeInterval {
        // Only backoff when the user left the default-ish fast interval.
        guard base <= 3 else { return base }
        if consecutiveQuietPolls >= 8 {
            return min(12, max(base * 4, 8))
        }
        if consecutiveQuietPolls >= 3 {
            return min(8, max(base * 2, 4))
        }
        return base
    }

    private func notePollActivity(hadEvents: Bool) {
        let busy = hadEvents
            || liveMetrics.tokensPerSecond > 0.05
            || liveMetrics.usdPerSecond > 0.000_001
            || menuBarActivity.mode == .working
        if busy {
            consecutiveQuietPolls = 0
        } else {
            consecutiveQuietPolls = min(consecutiveQuietPolls + 1, 1_000)
        }
        let desired = effectivePollInterval(base: settings.clampedPollIntervalSeconds)
        if abs(desired - activePollInterval) >= 0.4 {
            rescheduleTimer(forceInterval: desired)
        }
    }

    private func metricsSampleOptions() -> SystemMetricsSampleOptions {
        let s = settings
        return SystemMetricsSampleOptions(
            cpu: s.showCPU || s.showsMenuBarMetric(.cpu),
            gpu: s.showGPU || s.showsMenuBarMetric(.gpu),
            memory: s.showMemory || s.showsMenuBarMetric(.memory),
            // Network is sampled by its own faster timer so the readout stays
            // live even while the general poll adaptively backs off when idle.
            network: false,
            thermal: s.showThermal || s.showsMenuBarMetric(.thermal)
        )
    }

    private func refreshLiveRates(now: Date) {
        let rates = throughputTracker.rates(now: now, sessions: liveMetrics.agentSessions, enabledSources: settings.enabledAgents)
        liveMetrics.setRates(tokensPerSecond: rates.tokensPerSecond, usdPerSecond: rates.usdPerSecond)
    }

    private func poll() {
        let now = Date()
        liveMetrics.setSystemMetrics(systemMetricsMonitor.poll(options: metricsSampleOptions()))
        refreshLiveRates(now: now)
        refreshMenuBarActivity(now: now)

        // Adapter I/O can touch thousands of local log files (esp. WorkBuddy).
        // Run on a serial background queue so the menu bar stays interactive.
        guard !isAdapterPolling else {
            notePollActivity(hadEvents: false)
            return
        }
        guard ingestion != nil else { return }
        isAdapterPolling = true
        adapterQueue.async { [weak self] in self?.runUsagePoll(history: false) }
    }

    nonisolated private func runUsagePoll(history: Bool) {
        guard let ingestion else { return }
        do {
            let result = try ingestion.poll(history: history)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.usageWriteError != nil { self.usageWriteError = nil }
                if let snapshot = result.snapshot { self.applyUsageSnapshot(snapshot) }
                if history {
                    self.historicalIdleStreak = result.progressed ? 0 : self.historicalIdleStreak + 1
                    if self.historicalIdleStreak >= 3 {
                        self.isHistoricalScanComplete = true
                    } else {
                        let delay = result.progressed ? 1.0 : 30.0 * Double(self.historicalIdleStreak)
                        self.scheduleHistoricalScan(after: delay)
                    }
                } else {
                    self.isAdapterPolling = false
                    self.notePollActivity(hadEvents: result.progressed && result.changed)
                }
            }
        } catch {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.usageWriteError = "用量同步失败，保留上次读数，稍后自动重试。"
                if history {
                    self.scheduleHistoricalScan(after: 5)
                } else { self.isAdapterPolling = false }
            }
        }
    }

    #if DEBUG
    /// For isolated menu snapshots only, before any polling starts.
    func loadMenuPreviewUsage() throws {
        if let snapshot = try ingestion?.snapshot().snapshot { applyUsageSnapshot(snapshot) }
        isCodexClientRunning = true
    }
    #endif

    private func applyUsageSnapshot(_ snapshot: UsageIngestion.Snapshot) {
        setIfChanged(\.totalCostUSD, snapshot.allTimeCost)
        setIfChanged(\.todayTotals, snapshot.totals)
        setIfChanged(\.recentEvents, snapshot.recent)
        setIfChanged(\.latestModel, snapshot.recent.last?.model)
        setIfChanged(\.latestSource, snapshot.recent.last?.source)
        let now = Date()
        throughputTracker = ThroughputTracker(windowSeconds: 12, idleZeroSeconds: 3)
        throughputTracker.record(events: snapshot.samples, now: now)
        refreshLiveRates(now: now)
        refreshMenuBarActivity(now: now)
        usageDashboard.invalidate()
    }

    func updateDesktopPetWindowOrigin(_ origin: CGPoint) {
        updateSettings {
            $0.desktopPetWindowX = origin.x
            $0.desktopPetWindowY = origin.y
        }
    }

    private func startMenuBarAnimation() {
        menuBarAnimTimer?.invalidate()
        // Keep this low: every tick rebuilds the whole menu-bar template image.
        // ~2.5 fps is enough for zzz bob / steam cycle / OK bounce.
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshMenuBarActivity()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        menuBarAnimTimer = timer
        refreshMenuBarActivity()
    }

    /// Avoid no-op @Published writes that rebuild every SwiftUI observer.
    private func setIfChanged<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<AppModel, T>, _ newValue: T) {
        if self[keyPath: keyPath] != newValue {
            self[keyPath: keyPath] = newValue
        }
    }

    private func refreshMenuBarActivity(now: Date = Date()) {
        let summary = AgentSessionSummary(sessions: liveMetrics.agentSessions, now: now)
        let fallback = summary.mode == .sleeping && tokensPerSecond > 0
        let mode: MenuBarAgentMode = fallback ? .working : summary.mode
        let completedAt = liveMetrics.agentSessions.filter { $0.state == .completed && $0.unread }
            .compactMap(\.endedAt).max()
        let celebration = completedAt.map { max(0, 1 - now.timeIntervalSince($0) / 8) } ?? 0
        let next = MenuBarAgentActivity(mode: mode, intensity: mode == .working ? 0.5 : 0,
                                       phase: now.timeIntervalSinceReferenceDate, completionProgress: celebration)
        // Coarse-quantize phase so SwiftUI is not redrawing on every sub-frame.
        let phaseStep: TimeInterval
        switch next.mode {
        case .sleeping, .waiting, .failed, .unknown: phaseStep = 0.45
        case .working: phaseStep = 0.35
        case .completed: phaseStep = 0.25
        }
        let quantized = MenuBarAgentActivity(
            mode: next.mode,
            intensity: (next.intensity * 20).rounded() / 20,
            phase: (next.phase / phaseStep).rounded() * phaseStep,
            completionProgress: (next.completionProgress * 20).rounded() / 20
        )
        liveMetrics.setMenuBarActivity(quantized)
    }

    private func pollSessions() {
        guard !isSessionPolling else { return }
        isSessionPolling = true
        let restoreHistory = !hasPolledSessions
        let enabled = settings.enabledAgents
        let desktopLaunchedAt = Self.codexDesktopClient?.launchDate
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if restoreHistory {
                // Make cached titles and timelines available while log replay is running.
                let tasks = self.sessionMonitor.taskSnapshot(enabled: enabled)
                DispatchQueue.main.async {
                    self.taskMonitor.update(sessions: self.liveMetrics.agentSessions, tasks: tasks,
                                            enabled: self.settings.enabledAgents)
                }
            }
            let result = self.sessionMonitor.poll(enabled: enabled, codexDesktopLaunchedAt: desktopLaunchedAt)
            DispatchQueue.main.async {
                self.isSessionPolling = false
                self.hasPolledSessions = true
                self.liveMetrics.setAgentSessions(result.sessions.filter { self.settings.enabledAgents.contains($0.source) })
                self.refreshLiveRates(now: Date())
                self.taskMonitor.update(sessions: result.sessions, tasks: result.tasks, enabled: self.settings.enabledAgents)
                self.refreshMenuBarActivity()
                self.acknowledgeViewedReminders()
                if self.settings.notifyAgentEvents {
                    for session in result.alerts where self.settings.enabledAgents.contains(session.source) {
                        self.notify(session)
                    }
                }
            }
        }
    }

    func markSessionRead(_ id: String) {
        guard let session = liveMetrics.agentSessions.first(where: { $0.id == id }) else { return }
        markCardRead(session)
    }

    /// Opening another app is asynchronous. Only acknowledge the result on the
    /// clicked card, even if a new turn has ended before Launch Services replies.
    func markCardRead(_ session: AgentSession) {
        markCardsRead([session])
    }

    /// Capture the displayed turns before queuing the batch. The monitor
    /// rechecks each result against the current turn and saves only once.
    func markCardsRead(_ sessions: [AgentSession]) {
        acknowledgeReminders(sessions.compactMap {
            AgentViewingTracker.Reminder($0, includingInterrupted: true)
        })
    }

    private func agentActivated(bundleIdentifier: String?, now: Date) {
        agentViewing.activated(bundleIdentifier: bundleIdentifier, now: now)
        acknowledgeViewedReminders()
    }

    private func stopObservingCodexReminders() {
        guard observingCodexReminders else { return }
        observingCodexReminders = false
        sessionQueue.async { [weak self] in self?.codexReadState.close() }
    }

    private func acknowledgeViewedReminders() {
        // Cached reminders can be superseded while the app is closed.
        guard sessionTimer != nil, hasPolledSessions else { return }
        reminderRevision &+= 1
        viewedReminderTimer?.invalidate()
        viewedReminderTimer = nil
        let front = NSWorkspace.shared.frontmostApplication
        let candidates = liveMetrics.agentSessions.filter {
            $0.unread && ($0.state == .completed || $0.state == .failed) && $0.isNativeCodexThread
        }
        guard settings.protectConcurrentReminders, settings.enabledAgents.contains(.codexCLI),
              !candidates.isEmpty else {
            stopObservingCodexReminders()
            applyViewedReminders(bundleID: front?.bundleIdentifier)
            return
        }

        // Re-read on timer expiry too. Switching conversations within Codex
        // does not generate a workspace activation notification.
        observingCodexReminders = true
        let revision = reminderRevision
        let pid = front?.bundleIdentifier == "com.openai.codex" && front?.isHidden == false
            ? front?.processIdentifier : nil
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let state = self.codexReadState.read(sessions: candidates, includeRoute: pid != nil)
            let window = pid.flatMap { process -> CodexWindowFocus? in
                guard candidates.contains(where: { $0.sessionID == state.routeSessionID }) else { return nil }
                return CodexWindowFocus.current(processID: process)
            }
            DispatchQueue.main.async {
                guard revision == self.reminderRevision, self.settings.protectConcurrentReminders,
                      self.settings.enabledAgents.contains(.codexCLI) else { return }
                let current = NSWorkspace.shared.frontmostApplication
                let sameWindowOwner = current?.processIdentifier == pid && current?.isHidden == false
                self.applyViewedReminders(bundleID: current?.bundleIdentifier, codex: state,
                                          window: sameWindowOwner ? window : nil)
            }
        }
    }

    private func applyViewedReminders(bundleID: String?, codex: CodexReadState = .init(), window: CodexWindowFocus? = nil) {
        let now = Date()
        let update = agentViewing.update(sessions: liveMetrics.agentSessions, bundleIdentifier: bundleID,
            now: now, protectConcurrent: settings.protectConcurrentReminders, codex: codex,
            codexWindowID: window?.singleID, codexVisibleWindowID: window?.visibleID)
        liveMetrics.setReminderFlashingSince(update.flashingSince)
        // Switching chats doesn't activate the app again. Sample the route
        // while Codex is in front and has pending native reminders, including
        // before the first matching route starts its three-second countdown.
        var nextCheck = update.nextDeadline
        if observingCodexReminders && bundleID == "com.openai.codex" {
            let sample = now.addingTimeInterval(0.5)
            nextCheck = min(nextCheck ?? sample, sample)
        }
        if let checkAt = nextCheck {
            let timer = Timer(fire: checkAt, interval: 0, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.acknowledgeViewedReminders() }
            }
            RunLoop.main.add(timer, forMode: .common)
            viewedReminderTimer = timer
        }
        acknowledgeReminders(update.acknowledgements)
    }

    private func acknowledgeReminders(_ reminders: [AgentViewingTracker.Reminder]) {
        guard !reminders.isEmpty else { return }
        let enabled = settings.enabledAgents
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let sessions = self.sessionMonitor.markViewedRead(reminders, enabled: enabled)
            let tasks = self.sessionMonitor.taskSnapshot(enabled: enabled)
            DispatchQueue.main.async {
                self.liveMetrics.setAgentSessions(sessions.filter { self.settings.enabledAgents.contains($0.source) })
                self.taskMonitor.update(sessions: sessions, tasks: tasks, enabled: self.settings.enabledAgents)
                self.refreshMenuBarActivity()
                self.acknowledgeViewedReminders()
            }
        }
    }

    func configureClaudeMonitoring(enabled: Bool) {
        let executable = enabled ? Bundle.main.executableURL?.path : nil
        guard !enabled || executable != nil else { return }
        sessionQueue.async { [weak self] in
            let message: String
            do {
                try ClaudeSessionHooks.configure(executable: executable)
                message = enabled ? "已启用。请重新打开 Claude Code 会话以加载状态监控。" : "已移除 tokcat 的 Claude 状态接入，其他配置保留。"
            } catch { message = "状态接入未更改：\(error.localizedDescription)" }
            DispatchQueue.main.async { self?.sessionMonitoringMessage = message }
        }
    }

    private func requestAgentNotifications() {
        guard Bundle.main.bundleIdentifier != nil else {
            sessionMonitoringMessage = "系统通知需要从打包后的 tokcat.app 启用。菜单栏提醒仍可使用。"
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            Task { @MainActor in
                self?.sessionMonitoringMessage = granted ? "已启用完成和待处理通知。" :
                    "通知未获授权，可在系统设置中开启。\(error.map { " " + $0.localizedDescription } ?? "")"
            }
        }
    }

    private func notify(_ session: AgentSession) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(session.source.displayName) · \(session.state.title)"
        content.body = session.projectName
        content.threadIdentifier = session.id
        let request = UNNotificationRequest(identifier: "tokcat-session-" + session.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    private func scheduleHistoricalScan(after delay: TimeInterval) {
        guard !isHistoricalScanComplete, ingestion != nil else { return }
        historyWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.runUsagePoll(history: true) }
        historyWorkItem = work
        adapterQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Codex model/provider history repair

    /// Manually re-run Codex model/provider history repair.
    func repairCodexHistoryNow() {
        scheduleCodexHistoryRepair(after: 0, force: true)
    }

    private func cancelCodexHistoryRepair() {
        codexRepairTask?.cancel()
        codexRepairTask = nil
        didAutoCodexHistoryRepair = false
    }

    private func scheduleCodexHistoryRepair(after delay: TimeInterval, force: Bool = false) {
        guard let store, codexRepairTask == nil,
              force || (settings.enabledAgents.contains(.codexCLI) && !didAutoCodexHistoryRepair) else { return }
        if !force { didAutoCodexHistoryRepair = true }
        let pricing = settings.pricingTable
        let commitQueue = adapterQueue
        // Parsing old rollouts must never hold up today's token events.
        codexRepairTask = Task.detached(priority: .background) { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            let plan = try? CodexHistoryRepair.prepare(store: store, pricingTable: pricing)
            guard !Task.isCancelled else { return }
            let summary: CodexHistoryRepair.Summary? = await withCheckedContinuation { continuation in
                commitQueue.async { [weak self] in
                    guard let ingestion = self?.ingestion, force || ingestion.codexEnabled, let plan else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let result = try? plan.apply(to: store)
                    if let result, result.updatedEvents > 0 { ingestion.invalidate() }
                    continuation.resume(returning: result)
                }
            }
            await self?.finishCodexHistoryRepair(summary)
        }
    }

    private func finishCodexHistoryRepair(_ summary: CodexHistoryRepair.Summary?) {
        guard !Task.isCancelled else { return }
        codexRepairTask = nil
        if let summary, summary.updatedEvents > 0 { poll() }
    }

    // MARK: - Historical provider backfill

    func backfillProvidersNow() {
        scheduleProviderBackfill(after: 0, force: true)
    }

    private func cancelProviderBackfill() {
        providerBackfillTask?.cancel()
        providerBackfillTask = nil
        didAutoProviderBackfill = false
        isProviderBackfilling = false
    }

    private func scheduleProviderBackfill(after delay: TimeInterval, force: Bool = false) {
        guard settings.enabledAgents.contains(.ccSwitch), ingestion != nil, providerBackfillTask == nil,
              force || !didAutoProviderBackfill else { return }
        if !force { didAutoProviderBackfill = true }
        isProviderBackfilling = true
        providerBackfillError = nil
        providerBackfillUpdatedCount = 0
        providerBackfillDeletedProxyCount = 0
        providerBackfillScannedCount = 0
        providerBackfillFinishedAt = nil

        providerBackfillTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !Task.isCancelled else { return }
            var cursor: Int64?, lastRowID: Int64?
            do {
                while !Task.isCancelled {
                    let page = try await self.nextBackfillPage(after: cursor, through: lastRowID)
                    guard !Task.isCancelled else { return }
                    guard let page else { break }
                    self.providerBackfillScannedCount += page.scanned
                    self.providerBackfillUpdatedCount += page.updated
                    self.providerBackfillDeletedProxyCount += page.deleted
                    guard let next = page.nextCursor else { break }
                    cursor = next
                    lastRowID = page.lastRowID
                }
                self.providerBackfillFinishedAt = Date()
            } catch {
                guard !Task.isCancelled else { return }
                self.providerBackfillError = "回填中断，请检查 CC Switch 和本地用量数据库后重试。"
            }
            self.providerBackfillTask = nil
            self.isProviderBackfilling = false
            if self.providerBackfillUpdatedCount > 0 || self.providerBackfillDeletedProxyCount > 0 { self.poll() }
        }
    }

    private func nextBackfillPage(after cursor: Int64?, through lastRowID: Int64?) async throws -> UsageIngestion.BackfillPage? {
        try await withCheckedThrowingContinuation { continuation in
            adapterQueue.async { [weak self] in
                continuation.resume(with: Result {
                    try self?.ingestion?.backfillProviders(after: cursor, through: lastRowID)
                })
            }
        }
    }
}
