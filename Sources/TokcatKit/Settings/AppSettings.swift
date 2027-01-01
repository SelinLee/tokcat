import Foundation

/// User-configurable preferences for menu-bar monitoring and app surfaces.
/// Persisted with `UserDefaults` so the Settings window can change behavior
/// without touching the usage SQLite store.

/// Built-in menu bar glyphs users can choose from (DockX-style library).
/// SF Symbols + the hand-drawn tokcat face. No third-party assets.
public enum MenuBarIconStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case tokcat
    case rainTokcat
    case lineCPU
    case lineMemory
    case lineNetwork
    case lineGPU
    case catFill
    case cat
    case hare
    case tortoise
    case bird
    case fish
    case pawprint
    case cpu
    case memorychip
    case wifi
    case gauge
    case bolt
    case thermometer
    case circleGrid
    case sparkles

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tokcat: return "tokcat 表情"
        case .rainTokcat: return "tokcat 猫头"
        case .lineCPU: return "CPU 线稿"
        case .lineMemory: return "内存线稿"
        case .lineNetwork: return "网速线稿"
        case .lineGPU: return "GPU 线稿"
        case .catFill: return "猫（填充）"
        case .cat: return "猫"
        case .hare: return "兔子"
        case .tortoise: return "乌龟"
        case .bird: return "鸟"
        case .fish: return "鱼"
        case .pawprint: return "爪印"
        case .cpu: return "CPU"
        case .memorychip: return "内存"
        case .wifi: return "无线网"
        case .gauge: return "仪表"
        case .bolt: return "闪电"
        case .thermometer: return "温度"
        case .circleGrid: return "宫格"
        case .sparkles: return "闪光"
        }
    }

    /// SF Symbol name when applicable. Custom-drawn styles return nil.
    public var systemSymbolName: String? {
        switch self {
        case .tokcat, .rainTokcat, .lineCPU, .lineMemory, .lineNetwork, .lineGPU:
            return nil
        case .catFill: return "cat.fill"
        case .cat: return "cat"
        case .hare: return "hare.fill"
        case .tortoise: return "tortoise.fill"
        case .bird: return "bird.fill"
        case .fish: return "fish.fill"
        case .pawprint: return "pawprint.fill"
        case .cpu: return "cpu"
        case .memorychip: return "memorychip"
        case .wifi: return "wifi"
        case .gauge: return "gauge.with.dots.needle.67percent"
        case .bolt: return "bolt.fill"
        case .thermometer: return "thermometer.medium"
        case .circleGrid: return "circle.grid.2x2.fill"
        case .sparkles: return "sparkles"
        }
    }

    public var isCustomDrawn: Bool {
        switch self {
        case .tokcat, .rainTokcat, .lineCPU, .lineMemory, .lineNetwork, .lineGPU:
            return true
        default:
            return false
        }
    }
}

public enum LauncherSkin: String, Codable, CaseIterable, Sendable {
    case classic
    case cyber
    case radial

    public var usesCyberAppearance: Bool { self != .classic }

    public var displayName: String {
        switch self {
        case .classic: return "经典"
        case .cyber: return "赛博悬浮"
        case .radial: return "赛博轮盘"
        }
    }
}

public enum LauncherPalette: String, Codable, CaseIterable, Sendable {
    case original, tokyo, california, hongKong, paris, arrakis, seoul, nordic, rome, ocean, silver
}

public struct AppSettings: Codable, Equatable, Sendable {
    /// Append AI status dots after the selected metrics. Legacy key retained for saved settings.
    public var compactAIMenuBar: Bool
    public var notifyAgentEvents: Bool
    public var protectConcurrentReminders: Bool = true
    /// Whole-machine metrics in the menu bar dropdown panel.
    public var showCPU: Bool
    public var showMemory: Bool
    public var showNetwork: Bool
    public var showThermal: Bool
    public var showGPU: Bool

    public var menuBarMetricColumns: [MenuBarMetricColumn]

    /// Codex 5-hour / weekly remaining block in the menu bar dropdown panel.
    public var showCodexUsageSummary: Bool

    /// Whether the menu bar glyph itself is drawn.
    public var menuBarShowCatIcon: Bool
    /// Relative scale for the menu bar icon (1.0 = default).
    public var menuBarCatIconScale: Double
    /// Selected glyph from the built-in menu bar icon library.
    public var menuBarIconStyle: MenuBarIconStyle
    /// Menu-bar metric text scale (1.0 = default). UI shows as percent.
    public var menuBarTextScale: Double
    /// Vertical offset for menu-bar content in points. Positive moves up.
    public var menuBarVerticalOffset: Double

    /// Aggregate output rate in the dropdown. Keep the existing summary preference key.
    public var showTokenSummary: Bool
    public var showRecentTokenEvents: Bool


    /// Floating desktop companion window.
    public var showDesktopPet: Bool

    public var applicationLauncherEnabled: Bool
    public var applicationLauncherShortcut: LauncherShortcut
    public var applicationLauncherSkin: LauncherSkin
    public var launcherPalette: LauncherPalette
    public var radialPalette: LauncherPalette
    public var radialAutoExpand: Bool
    public var skydiveEnabled: Bool


    public var desktopPetDockPosition: PetDockPosition
    public var desktopCompanionAppearance: CompanionAppearance
    public var desktopCompanionHeadDisplay: CompanionHeadDisplay


    /// Remembered desktop pet window origin (screen coordinates). Nil = default corner.
    public var desktopPetWindowX: Double?
    public var desktopPetWindowY: Double?

    /// Polling interval for usage monitors, in seconds.
    public var pollIntervalSeconds: Double

    /// Status bar (menu bar) metric refresh interval, in seconds. Drives the
    /// dedicated network re-sampling cadence so the menu-bar network readout
    /// updates at this rate independent of the heavier general poll.
    public var menuBarRefreshIntervalSeconds: Double

    /// Enabled agent adapters (raw AgentSource values).
    public var enabledAgentSources: [String]

    /// User-editable pricing catalog.
    public var pricingEntries: [PricingEntry]

    /// Fallback model pricing used when no catalog key matches.
    public var fallbackPricing: ModelPricing

    /// UI scale slider range: 0%...100%. Default 50% is the "just right" size
    /// (what used to be absolute 150% of the 13pt glyph).
    public static let catIconScaleRange: ClosedRange<Double> = 0.0...1.0
    public static let defaultCatIconScale: Double = 0.5
    /// Point size at 50% UI scale (previous absolute 150% of 13pt).
    public static let catIconBasePointSize: Double = 13.0 * 1.5

    /// Absolute text scale multiplier. Default 1.4 is the preferred size
    /// (slider center). Range allows ± about one step band around it.
    public static let textScaleRange: ClosedRange<Double> = 0.8...2.0
    public static let defaultTextScale: Double = 1.4

    /// Vertical offset in points (UI). Positive = up, negative = down.
    /// Default -2.5 pt is the preferred optical center.
    public static let verticalOffsetRange: ClosedRange<Double> = -8.5...3.5
    public static let defaultVerticalOffset: Double = -2.5

    /// Status-bar refresh slider range (seconds). Default 1s matches mature
    /// network monitors; 0.5s for snappier updates, up to 10s to cut wakeups.
    public static let menuBarRefreshRange: ClosedRange<Double> = 0.5...10.0
    public static let defaultMenuBarRefreshInterval: Double = 1.0

    public static let defaultMenuBarMetricColumns: [MenuBarMetricColumn] = [
        .init(top: .tokenRate, bottom: .codexWeekly)
    ]

    public init(
        compactAIMenuBar: Bool = true,
        notifyAgentEvents: Bool = false,
        showCPU: Bool = true,
        showMemory: Bool = true,
        showNetwork: Bool = true,
        showThermal: Bool = true,
        showGPU: Bool = true,
        menuBarMetricColumns: [MenuBarMetricColumn] = AppSettings.defaultMenuBarMetricColumns,
        menuBarShowCatIcon: Bool = true,
        menuBarCatIconScale: Double = AppSettings.defaultCatIconScale,
        menuBarIconStyle: MenuBarIconStyle = .rainTokcat,
        menuBarTextScale: Double = AppSettings.defaultTextScale,
        menuBarVerticalOffset: Double = AppSettings.defaultVerticalOffset,
        showTokenSummary: Bool = true,
        showRecentTokenEvents: Bool = true,
        showCodexUsageSummary: Bool = true,
        showDesktopPet: Bool = true,
        applicationLauncherEnabled: Bool = true,
        applicationLauncherShortcut: LauncherShortcut = .controlSpace,
        applicationLauncherSkin: LauncherSkin = .classic,
        launcherPalette: LauncherPalette = .original,
        radialPalette: LauncherPalette = .original,
        radialAutoExpand: Bool = true,
        skydiveEnabled: Bool = true,
        desktopPetDockPosition: PetDockPosition = .bottomRight,
        desktopCompanionAppearance: CompanionAppearance = .biti,
        desktopCompanionHeadDisplay: CompanionHeadDisplay = .activityTicker,
        desktopPetWindowX: Double? = nil,
        desktopPetWindowY: Double? = nil,
        pollIntervalSeconds: Double = 2,
        menuBarRefreshIntervalSeconds: Double = AppSettings.defaultMenuBarRefreshInterval,
        enabledAgentSources: [String] = AgentSource.defaultEnabled.map(\.rawValue).sorted(),
        pricingEntries: [PricingEntry] = PricingTable.catalogDefault.entries,
        fallbackPricing: ModelPricing = .sonnetLike
    ) {
        self.compactAIMenuBar = compactAIMenuBar
        self.notifyAgentEvents = notifyAgentEvents
        self.showCPU = showCPU
        self.showMemory = showMemory
        self.showNetwork = showNetwork
        self.showThermal = showThermal
        self.showGPU = showGPU
        self.menuBarMetricColumns = menuBarMetricColumns
        self.menuBarShowCatIcon = menuBarShowCatIcon
        self.menuBarCatIconScale = menuBarCatIconScale
        self.menuBarIconStyle = menuBarIconStyle
        self.menuBarTextScale = menuBarTextScale
        self.menuBarVerticalOffset = menuBarVerticalOffset
        self.showTokenSummary = showTokenSummary
        self.showRecentTokenEvents = showRecentTokenEvents
        self.showCodexUsageSummary = showCodexUsageSummary
        self.showDesktopPet = showDesktopPet
        self.applicationLauncherEnabled = applicationLauncherEnabled
        self.applicationLauncherShortcut = applicationLauncherShortcut
        self.applicationLauncherSkin = applicationLauncherSkin
        self.launcherPalette = launcherPalette
        self.radialPalette = radialPalette
        self.radialAutoExpand = radialAutoExpand
        self.skydiveEnabled = skydiveEnabled
        self.desktopPetDockPosition = desktopPetDockPosition.fixedPosition
        self.desktopCompanionAppearance = desktopCompanionAppearance
        self.desktopCompanionHeadDisplay = desktopCompanionHeadDisplay
        self.desktopPetWindowX = desktopPetWindowX
        self.desktopPetWindowY = desktopPetWindowY
        self.pollIntervalSeconds = pollIntervalSeconds
        self.menuBarRefreshIntervalSeconds = menuBarRefreshIntervalSeconds
        self.enabledAgentSources = enabledAgentSources
        self.pricingEntries = pricingEntries
        self.fallbackPricing = fallbackPricing
    }

    public static let `default` = AppSettings()

    public var clampedPollIntervalSeconds: Double {
        min(30, max(1, pollIntervalSeconds))
    }

    public var clampedMenuBarRefreshIntervalSeconds: Double {
        min(Self.menuBarRefreshRange.upperBound, max(Self.menuBarRefreshRange.lowerBound, menuBarRefreshIntervalSeconds))
    }

    public var clampedCatIconScale: Double {
        min(Self.catIconScaleRange.upperBound, max(Self.catIconScaleRange.lowerBound, menuBarCatIconScale))
    }

    public var clampedTextScale: Double {
        min(Self.textScaleRange.upperBound, max(Self.textScaleRange.lowerBound, menuBarTextScale))
    }

    public var clampedVerticalOffset: Double {
        min(Self.verticalOffsetRange.upperBound, max(Self.verticalOffsetRange.lowerBound, menuBarVerticalOffset))
    }

    public var enabledAgents: Set<AgentSource> {
        Set(enabledAgentSources.compactMap(AgentSource.init(rawValue:)))
    }

    public var pricingTable: PricingTable {
        PricingTable(entries: pricingEntries, fallback: fallbackPricing)
    }

    public mutating func setAgent(_ source: AgentSource, enabled: Bool) {
        var set = enabledAgents
        if enabled {
            set.insert(source)
        } else {
            set.remove(source)
        }
        enabledAgentSources = set.map(\.rawValue).sorted()
    }

    public mutating func updatePricingEntry(_ entry: PricingEntry) {
        // Match by stable id (provider|model) so botcf/gpt and official/gpt can coexist.
        if let idx = pricingEntries.firstIndex(where: { $0.id == entry.id }) {
            pricingEntries[idx] = entry
        } else {
            pricingEntries.append(entry)
        }
        pricingEntries.sort(by: PricingTable.catalogSort)
    }

    public mutating func removePricingEntry(modelKey: String, providerKey: String? = nil) {
        let target = PricingEntry(modelKey: modelKey, providerKey: providerKey, pricing: .sonnetLike).id
        pricingEntries.removeAll { $0.id == target }
    }

    public mutating func removePricingEntry(id: String) {
        pricingEntries.removeAll { $0.id == id }
    }

    public mutating func resetPricingToDefaults() {
        pricingEntries = PricingTable.catalogDefault.entries.sorted(by: PricingTable.catalogSort)
        fallbackPricing = .sonnetLike
    }

    /// Import any newly-added default catalog rows (e.g. botcf rates) without
    /// overwriting prices the user already customized.
    @discardableResult
    public mutating func mergeMissingCatalogPricing(
        from catalog: PricingTable = .catalogDefault,
        overwriteProviderScoped: Bool = false
    ) -> Int {
        let result = PricingTable.mergingMissingCatalogEntries(
            into: pricingEntries,
            catalog: catalog,
            overwriteProviderScoped: overwriteProviderScoped
        )
        pricingEntries = result.entries
        return result.inserted + result.updated
    }

    /// Resolved menu-bar cat size in points.
    /// Maps UI scale 0%...100% → 50%...150% of the base ("just right") point size.
    /// So default 50% keeps the current preferred look; ±50% adjusts around it.
    public var menuBarCatIconPointSize: Double {
        let factor = 0.5 + clampedCatIconScale // 0 → 0.5x, 0.5 → 1.0x, 1 → 1.5x
        return Self.catIconBasePointSize * factor
    }

    public var showsAnyMenuBarMetric: Bool {
        menuBarMetricColumns.contains { !$0.isEmpty }
    }

    public func showsMenuBarMetric(_ metric: MenuBarMetric) -> Bool {
        menuBarMetricColumns.contains { $0.top == metric || $0.bottom == metric }
    }

    public var showsMenuBarNetwork: Bool {
        showsMenuBarMetric(.networkUpload) || showsMenuBarMetric(.networkDownload)
    }

    public var showsMenuBarCodexUsage: Bool {
        showsMenuBarMetric(.codexFiveHour) || showsMenuBarMetric(.codexWeekly)
    }

    public var showsAnyMenuBarContent: Bool {
        menuBarShowCatIcon || showsAnyMenuBarMetric
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case compactAIMenuBar, notifyAgentEvents, protectConcurrentReminders
        case applicationLauncherEnabled, applicationLauncherShortcut, applicationLauncherSkin, skydiveEnabled
        case launcherPalette, radialPalette, radialAutoExpand
        case showCPU, showMemory, showNetwork, showThermal, showGPU
        case menuBarMetricColumns
        case menuBarShowCPU, menuBarShowMemory, menuBarShowNetwork, menuBarShowTokenRate, menuBarShowThermal, menuBarShowGPU
        case menuBarShowCodexUsage
        case menuBarShowCatIcon, menuBarCatIconScale, menuBarCatIconScaleVersion, menuBarIconStyle, menuBarTextScale, menuBarVerticalOffset
        case showTokenSummary, showRecentTokenEvents, showCodexUsageSummary, showDesktopPet, desktopPetDockPosition, desktopCompanionAppearance, desktopCompanionHeadDisplay, desktopPetWindowX, desktopPetWindowY
        case pollIntervalSeconds, menuBarRefreshIntervalSeconds
        case enabledAgentSources, pricingEntries, fallbackPricing
        case menuBarAccessory // legacy
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        compactAIMenuBar = try container.decodeIfPresent(Bool.self, forKey: .compactAIMenuBar) ?? true
        protectConcurrentReminders = try container.decodeIfPresent(Bool.self, forKey: .protectConcurrentReminders) ?? true
        notifyAgentEvents = try container.decodeIfPresent(Bool.self, forKey: .notifyAgentEvents) ?? false
        showCPU = try container.decodeIfPresent(Bool.self, forKey: .showCPU) ?? true
        showMemory = try container.decodeIfPresent(Bool.self, forKey: .showMemory) ?? true
        showNetwork = try container.decodeIfPresent(Bool.self, forKey: .showNetwork) ?? true
        showThermal = try container.decodeIfPresent(Bool.self, forKey: .showThermal) ?? true
        showGPU = try container.decodeIfPresent(Bool.self, forKey: .showGPU) ?? true
        showTokenSummary = try container.decodeIfPresent(Bool.self, forKey: .showTokenSummary) ?? true
        showRecentTokenEvents = try container.decodeIfPresent(Bool.self, forKey: .showRecentTokenEvents) ?? true
        showCodexUsageSummary = try container.decodeIfPresent(Bool.self, forKey: .showCodexUsageSummary) ?? true
        showDesktopPet = try container.decodeIfPresent(Bool.self, forKey: .showDesktopPet) ?? true
        applicationLauncherEnabled = try container.decodeIfPresent(Bool.self, forKey: .applicationLauncherEnabled) ?? true
        let shortcut = try? container.decode(LauncherShortcut.self, forKey: .applicationLauncherShortcut)
        if let shortcut, shortcut.isValid { applicationLauncherShortcut = shortcut }
        else { applicationLauncherShortcut = .controlSpace }
        skydiveEnabled = try container.decodeIfPresent(Bool.self, forKey: .skydiveEnabled) ?? true
        applicationLauncherSkin = (try? container.decode(LauncherSkin.self, forKey: .applicationLauncherSkin)) ?? .classic
        launcherPalette = (try? container.decode(LauncherPalette.self, forKey: .launcherPalette)) ?? .original
        radialPalette = (try? container.decode(LauncherPalette.self, forKey: .radialPalette)) ?? .original
        radialAutoExpand = (try? container.decode(Bool.self, forKey: .radialAutoExpand)) ?? true
        desktopPetDockPosition = (try container.decodeIfPresent(PetDockPosition.self, forKey: .desktopPetDockPosition) ?? .bottomRight).fixedPosition
        desktopCompanionAppearance = try container.decodeIfPresent(CompanionAppearance.self, forKey: .desktopCompanionAppearance) ?? .biti
        desktopCompanionHeadDisplay = (try? container.decode(CompanionHeadDisplay.self, forKey: .desktopCompanionHeadDisplay)) ?? .activityTicker
        desktopPetWindowX = try container.decodeIfPresent(Double.self, forKey: .desktopPetWindowX)
        desktopPetWindowY = try container.decodeIfPresent(Double.self, forKey: .desktopPetWindowY)
        pollIntervalSeconds = try container.decodeIfPresent(Double.self, forKey: .pollIntervalSeconds) ?? 2
        menuBarRefreshIntervalSeconds = try container.decodeIfPresent(Double.self, forKey: .menuBarRefreshIntervalSeconds)
            ?? AppSettings.defaultMenuBarRefreshInterval
        enabledAgentSources = try container.decodeIfPresent([String].self, forKey: .enabledAgentSources)
            ?? AgentSource.defaultEnabled.map(\.rawValue).sorted()
        pricingEntries = try container.decodeIfPresent([PricingEntry].self, forKey: .pricingEntries)
            ?? PricingTable.catalogDefault.entries
        fallbackPricing = try container.decodeIfPresent(ModelPricing.self, forKey: .fallbackPricing)
            ?? .sonnetLike
        menuBarShowCatIcon = try container.decodeIfPresent(Bool.self, forKey: .menuBarShowCatIcon) ?? true
        let rawScale = try container.decodeIfPresent(Double.self, forKey: .menuBarCatIconScale)
        let scaleVersion = try container.decodeIfPresent(Int.self, forKey: .menuBarCatIconScaleVersion) ?? 1
        if scaleVersion >= 2 {
            menuBarCatIconScale = rawScale ?? AppSettings.defaultCatIconScale
        } else if let rawScale {
            // v1 absolute multiplier (typically 0.6...1.5) → v2 UI scale around base 1.5
            let factor = rawScale / 1.5
            menuBarCatIconScale = min(1.0, max(0.0, factor - 0.5))
        } else {
            menuBarCatIconScale = AppSettings.defaultCatIconScale
        }
        menuBarIconStyle = try container.decodeIfPresent(MenuBarIconStyle.self, forKey: .menuBarIconStyle) ?? .rainTokcat
        menuBarTextScale = try container.decodeIfPresent(Double.self, forKey: .menuBarTextScale) ?? AppSettings.defaultTextScale
        menuBarVerticalOffset = try container.decodeIfPresent(Double.self, forKey: .menuBarVerticalOffset) ?? AppSettings.defaultVerticalOffset

        if let columns = try container.decodeIfPresent([MenuBarMetricColumn].self, forKey: .menuBarMetricColumns) {
            menuBarMetricColumns = columns
        } else {
            menuBarMetricColumns = try Self.migrateMenuBarMetricColumns(from: container)
        }
    }

    private static func migrateMenuBarMetricColumns(
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws -> [MenuBarMetricColumn] {
        let toggleKeys: [CodingKeys] = [.menuBarShowCPU, .menuBarShowGPU, .menuBarShowMemory,
            .menuBarShowNetwork, .menuBarShowTokenRate, .menuBarShowCodexUsage, .menuBarShowThermal]
        guard toggleKeys.contains(where: container.contains) else {
            guard let accessory = try container.decodeIfPresent(String.self, forKey: .menuBarAccessory) else {
                return defaultMenuBarMetricColumns
            }
            let quota = MenuBarMetricColumn(top: .codexFiveHour, bottom: .codexWeekly)
            switch accessory {
            case "cpu": return [.init(top: .cpu), quota]
            case "memory": return [.init(top: .memory), quota]
            case "network": return [.init(top: .networkUpload, bottom: .networkDownload), quota]
            case "thermal": return [quota, .init(top: .thermal)]
            default: return [quota]
            }
        }

        let showToken = try container.decodeIfPresent(Bool.self, forKey: .menuBarShowTokenRate) ?? true
        let showQuota = try container.decodeIfPresent(Bool.self, forKey: .menuBarShowCodexUsage) ?? true
        var columns: [MenuBarMetricColumn] = []
        if showToken && showQuota {
            columns = defaultMenuBarMetricColumns + [.init(top: .costRate, bottom: .codexFiveHour)]
        } else if showToken {
            columns.append(.init(top: .tokenRate, bottom: .costRate))
        } else if showQuota {
            columns.append(.init(top: .codexFiveHour, bottom: .codexWeekly))
        }
        if try container.decodeIfPresent(Bool.self, forKey: .menuBarShowCPU) == true { columns.append(.init(top: .cpu)) }
        if try container.decodeIfPresent(Bool.self, forKey: .menuBarShowGPU) == true { columns.append(.init(top: .gpu)) }
        if try container.decodeIfPresent(Bool.self, forKey: .menuBarShowMemory) == true { columns.append(.init(top: .memory)) }
        if try container.decodeIfPresent(Bool.self, forKey: .menuBarShowNetwork) == true {
            columns.append(.init(top: .networkUpload, bottom: .networkDownload))
        }
        if try container.decodeIfPresent(Bool.self, forKey: .menuBarShowThermal) == true { columns.append(.init(top: .thermal)) }
        return columns
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(compactAIMenuBar, forKey: .compactAIMenuBar)
        try container.encode(protectConcurrentReminders, forKey: .protectConcurrentReminders)
        try container.encode(notifyAgentEvents, forKey: .notifyAgentEvents)
        try container.encode(showCPU, forKey: .showCPU)
        try container.encode(showMemory, forKey: .showMemory)
        try container.encode(showNetwork, forKey: .showNetwork)
        try container.encode(showThermal, forKey: .showThermal)
        try container.encode(showGPU, forKey: .showGPU)
        try container.encode(menuBarMetricColumns, forKey: .menuBarMetricColumns)
        try container.encode(menuBarShowCatIcon, forKey: .menuBarShowCatIcon)
        try container.encode(menuBarCatIconScale, forKey: .menuBarCatIconScale)
        try container.encode(2, forKey: .menuBarCatIconScaleVersion)
        try container.encode(menuBarIconStyle, forKey: .menuBarIconStyle)
        try container.encode(menuBarTextScale, forKey: .menuBarTextScale)
        try container.encode(menuBarVerticalOffset, forKey: .menuBarVerticalOffset)
        try container.encode(showTokenSummary, forKey: .showTokenSummary)
        try container.encode(showRecentTokenEvents, forKey: .showRecentTokenEvents)
        try container.encode(showCodexUsageSummary, forKey: .showCodexUsageSummary)
        try container.encode(showDesktopPet, forKey: .showDesktopPet)
        try container.encode(applicationLauncherEnabled, forKey: .applicationLauncherEnabled)
        try container.encode(applicationLauncherShortcut, forKey: .applicationLauncherShortcut)
        try container.encode(skydiveEnabled, forKey: .skydiveEnabled)
        try container.encode(applicationLauncherSkin, forKey: .applicationLauncherSkin)
        try container.encode(launcherPalette, forKey: .launcherPalette)
        try container.encode(radialPalette, forKey: .radialPalette)
        try container.encode(radialAutoExpand, forKey: .radialAutoExpand)
        try container.encode(desktopPetDockPosition, forKey: .desktopPetDockPosition)
        try container.encode(desktopCompanionAppearance, forKey: .desktopCompanionAppearance)
        try container.encode(desktopCompanionHeadDisplay, forKey: .desktopCompanionHeadDisplay)
        try container.encodeIfPresent(desktopPetWindowX, forKey: .desktopPetWindowX)
        try container.encodeIfPresent(desktopPetWindowY, forKey: .desktopPetWindowY)
        try container.encode(pollIntervalSeconds, forKey: .pollIntervalSeconds)
        try container.encode(menuBarRefreshIntervalSeconds, forKey: .menuBarRefreshIntervalSeconds)
        try container.encode(enabledAgentSources, forKey: .enabledAgentSources)
        try container.encode(pricingEntries, forKey: .pricingEntries)
        try container.encode(fallbackPricing, forKey: .fallbackPricing)
    }
}

/// Loads and saves `AppSettings` via `UserDefaults`.
public final class AppSettingsStore {
    public static let defaultsKey = "tokcat.appSettings"
    /// One-shot flag so newly added default adapters can be enabled without
    /// re-enabling adapters the user deliberately turned off later.
    public static let migratedCCSwitchKey = "tokcat.migrated.ccSwitch.v1"
    /// Enables the DeepSeek Harness adapter for users who saved their source
    /// list before DSH support shipped (default-on, so it must be backfilled).
    public static let migratedDeepSeekHarnessKey = "tokcat.migrated.deepSeekHarness.v1"
    public static let migratedWorkBuddyAIKey = "tokcat.migrated.workBuddyAI.v1"
    /// Ensures botcf / provider-scoped catalog rows are imported into saved settings.
    public static let migratedProviderPricingKey = "tokcat.migrated.providerPricing.v3"

    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> AppSettings {
        let settings: AppSettings
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? decoder.decode(AppSettings.self, from: data) {
            settings = decoded
        } else {
            settings = .default
        }
        return migrateSettings(settings)
    }

    public func save(_ settings: AppSettings) {
        guard let data = try? encoder.encode(settings) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    public static let migratedRainMenuIconKey = "tokcat.migrated.rainMenuIcon.v1"

    private func migrateSettings(_ settings: AppSettings) -> AppSettings {
        var next = settings
        var changed = false

        // One-time: promote the generated rain tokcat menu-bar icon to the
        // default for users who were still on the old drawn cat.
        if !defaults.bool(forKey: Self.migratedRainMenuIconKey) {
            if next.menuBarIconStyle == .tokcat {
                next.menuBarIconStyle = .rainTokcat
                changed = true
            }
            defaults.set(true, forKey: Self.migratedRainMenuIconKey)
        }

        if !defaults.bool(forKey: Self.migratedCCSwitchKey) {
            if !next.enabledAgentSources.contains(AgentSource.ccSwitch.rawValue) {
                next.enabledAgentSources.append(AgentSource.ccSwitch.rawValue)
                next.enabledAgentSources.sort()
                changed = true
            }
            defaults.set(true, forKey: Self.migratedCCSwitchKey)
        }

        if !defaults.bool(forKey: Self.migratedDeepSeekHarnessKey) {
            if !next.enabledAgentSources.contains(AgentSource.deepseekHarness.rawValue) {
                next.enabledAgentSources.append(AgentSource.deepseekHarness.rawValue)
                next.enabledAgentSources.sort()
                changed = true
            }
            defaults.set(true, forKey: Self.migratedDeepSeekHarnessKey)
        }

        if !defaults.bool(forKey: Self.migratedWorkBuddyAIKey) {
            if !next.enabledAgentSources.contains(AgentSource.workBuddyAI.rawValue) {
                next.enabledAgentSources.append(AgentSource.workBuddyAI.rawValue)
                next.enabledAgentSources.sort()
                changed = true
            }
            defaults.set(true, forKey: Self.migratedWorkBuddyAIKey)
        }

        // Always merge missing catalog rows once per version so botcf rates land
        // in Settings without wiping user edits. Safe to re-run on flag reset.
        if !defaults.bool(forKey: Self.migratedProviderPricingKey) {
            // Import botcf / openrouter catalog rates into saved settings.
            let changedCount = next.mergeMissingCatalogPricing(overwriteProviderScoped: true)
            if changedCount > 0 {
                changed = true
            } else {
                next.pricingEntries.sort(by: PricingTable.catalogSort)
                changed = true
            }
            defaults.set(true, forKey: Self.migratedProviderPricingKey)
        }

        if changed {
            save(next)
        }
        return next
    }
}
