import XCTest
@testable import TokcatKit

final class AppSettingsTests: XCTestCase {
    func testRetiredPetSettingsDoNotResetMonitoringOrReturnWhenSaved() throws {
        let data = Data("""
            {"desktopPetSkin":"custom", "customPetModelFileName":"old.usdz",
             "showPetSummary":true, "enablePetSoundEffects":true,
             "desktopCompanionAppearance":"toki", "desktopPetDockPosition":"screenLeft",
             "menuBarShowCPU":false, "menuBarShowNetwork":true, "pollIntervalSeconds":5}
            """.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(settings.desktopCompanionAppearance, .toki)
        XCTAssertEqual(settings.desktopPetDockPosition, .screenLeft)
        XCTAssertEqual(settings.pollIntervalSeconds, 5)
        XCTAssertFalse(settings.showsMenuBarMetric(.cpu))
        XCTAssertTrue(settings.showsMenuBarNetwork)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        for key in ["desktopPetSkin", "customPetModelFileName", "showPetSummary", "enablePetSoundEffects"] {
            XCTAssertNil(saved[key])
        }
    }
    func testDefaultRoundTripThroughStore() {
        let suiteName = "tokcat.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.load(), .default)

        var settings = AppSettings.default
        settings.showCPU = false
        settings.showNetwork = false
        settings.menuBarMetricColumns = [
            .init(top: .codexWeekly, bottom: .tokenRate),
            .init(bottom: .memory),
            .init(top: .cpu, bottom: .networkDownload),
            .init()
        ]
        settings.menuBarShowCatIcon = false
        settings.menuBarCatIconScale = 0.75
        settings.menuBarIconStyle = .lineCPU
        settings.applicationLauncherSkin = .cyber
        settings.launcherPalette = .tokyo
        settings.radialPalette = .seoul
        settings.radialAutoExpand = false
        settings.showDesktopPet = false
        settings.pollIntervalSeconds = 7
        settings.menuBarRefreshIntervalSeconds = 2.5
        store.save(settings)

        let loaded = store.load()
        XCTAssertEqual(loaded, settings)
        XCTAssertEqual(loaded.clampedPollIntervalSeconds, 7)
        XCTAssertEqual(loaded.clampedMenuBarRefreshIntervalSeconds, 2.5)
        XCTAssertTrue(loaded.showsAnyMenuBarMetric)
        XCTAssertFalse(loaded.menuBarShowCatIcon)
        XCTAssertEqual(loaded.menuBarIconStyle, .lineCPU)
        XCTAssertEqual(loaded.applicationLauncherSkin, .cyber)
        XCTAssertFalse(loaded.radialAutoExpand)
        XCTAssertFalse(loaded.showDesktopPet)
        XCTAssertEqual(loaded.menuBarCatIconPointSize, AppSettings.catIconBasePointSize * (0.5 + 0.75), accuracy: 0.001)
    }

    func testPollIntervalClamping() {
        var settings = AppSettings.default
        settings.pollIntervalSeconds = 0.2
        XCTAssertEqual(settings.clampedPollIntervalSeconds, 1)

        settings.pollIntervalSeconds = 99
        XCTAssertEqual(settings.clampedPollIntervalSeconds, 30)
    }

    func testMenuBarRefreshIntervalClamping() {
        var settings = AppSettings.default
        settings.menuBarRefreshIntervalSeconds = 0.1
        XCTAssertEqual(settings.clampedMenuBarRefreshIntervalSeconds, AppSettings.menuBarRefreshRange.lowerBound)

        settings.menuBarRefreshIntervalSeconds = 99
        XCTAssertEqual(settings.clampedMenuBarRefreshIntervalSeconds, AppSettings.menuBarRefreshRange.upperBound)

        XCTAssertEqual(
            AppSettings.default.menuBarRefreshIntervalSeconds,
            AppSettings.defaultMenuBarRefreshInterval,
            accuracy: 0.0001
        )
    }

    func testDeepSeekHarnessMigrationEnablesForExistingUsers() throws {
        let suiteName = "tokcat.tests.dsh-migrate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Simulate a user whose saved source list predates DSH support.
        var old = AppSettings.default
        old.enabledAgentSources = [
            AgentSource.ccSwitch.rawValue,
            AgentSource.claudeCode.rawValue,
            AgentSource.codexCLI.rawValue,
            AgentSource.kimi.rawValue,
            AgentSource.openClaw.rawValue,
            AgentSource.workBuddy.rawValue
        ]
        XCTAssertFalse(old.enabledAgentSources.contains(AgentSource.deepseekHarness.rawValue))

        let store = AppSettingsStore(defaults: defaults)
        store.save(old)
        defaults.set(false, forKey: AppSettingsStore.migratedDeepSeekHarnessKey)

        let loaded = store.load()
        XCTAssertTrue(
            loaded.enabledAgentSources.contains(AgentSource.deepseekHarness.rawValue),
            "迁移应把 DeepSeek Harness 纳入既有用户的启用列表"
        )
    }

    func testWorkBuddyAIMigrationEnablesOnceForExistingUsers() {
        let suiteName = "tokcat.tests.workbuddy-ai-migrate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = AppSettingsStore(defaults: defaults)
        var old = AppSettings.default
        old.setAgent(.workBuddyAI, enabled: false)
        store.save(old)
        XCTAssertTrue(store.load().enabledAgents.contains(.workBuddyAI))
        var disabled = store.load()
        disabled.setAgent(.workBuddyAI, enabled: false)
        store.save(disabled)
        XCTAssertFalse(store.load().enabledAgents.contains(.workBuddyAI))
    }

    func testCatIconScaleClamping() {
        var settings = AppSettings.default
        settings.menuBarCatIconScale = -1
        XCTAssertEqual(settings.clampedCatIconScale, AppSettings.catIconScaleRange.lowerBound)

        settings.menuBarCatIconScale = 3
        XCTAssertEqual(settings.clampedCatIconScale, AppSettings.catIconScaleRange.upperBound)
    }

    func testDefaultScaleIsHalfAndMapsToJustRightSize() {
        let settings = AppSettings.default
        XCTAssertEqual(settings.menuBarCatIconScale, 0.5, accuracy: 0.0001)
        XCTAssertEqual(settings.menuBarCatIconPointSize, AppSettings.catIconBasePointSize, accuracy: 0.001)
        // ±50% around base
        var small = settings
        small.menuBarCatIconScale = 0
        XCTAssertEqual(small.menuBarCatIconPointSize, AppSettings.catIconBasePointSize * 0.5, accuracy: 0.001)
        var large = settings
        large.menuBarCatIconScale = 1
        XCTAssertEqual(large.menuBarCatIconPointSize, AppSettings.catIconBasePointSize * 1.5, accuracy: 0.001)
    }

    func testLegacyAbsoluteScaleMigratesToUIScale() throws {
        let suiteName = "tokcat.tests.scale-v1.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // v1 payload: absolute 1.5 (old "just right") should become UI 50%.
        let legacyJSON = """
        {
          "showCPU": true,
          "showMemory": true,
          "showNetwork": true,
          "showThermal": true,
          "showGPU": true,
          "showTokenSummary": true,
          "showRecentTokenEvents": true,
          "showPetSummary": true,
          "showDesktopPet": true,
          "pollIntervalSeconds": 2,
          "menuBarShowCPU": true,
          "menuBarShowMemory": false,
          "menuBarShowNetwork": false,
          "menuBarShowThermal": false,
          "menuBarShowGPU": false,
          "menuBarShowCatIcon": true,
          "menuBarCatIconScale": 1.5,
          "menuBarIconStyle": "tokcat"
        }
        """.data(using: .utf8)!
        defaults.set(legacyJSON, forKey: AppSettingsStore.defaultsKey)
        let loaded = AppSettingsStore(defaults: defaults).load()
        XCTAssertEqual(loaded.menuBarCatIconScale, 0.5, accuracy: 0.001)
        XCTAssertEqual(loaded.menuBarCatIconPointSize, AppSettings.catIconBasePointSize, accuracy: 0.001)
    }

    func testLegacyMenuBarAccessoryMigration() throws {
        let suiteName = "tokcat.tests.legacy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacyJSON = """
        {
          "showCPU": true,
          "showMemory": true,
          "showNetwork": true,
          "showThermal": true,
          "showTokenSummary": true,
          "showRecentTokenEvents": true,
          "showPetSummary": true,
          "showDesktopPet": true,
          "pollIntervalSeconds": 2,
          "menuBarAccessory": "memory"
        }
        """.data(using: .utf8)!
        defaults.set(legacyJSON, forKey: AppSettingsStore.defaultsKey)

        let loaded = AppSettingsStore(defaults: defaults).load()
        XCTAssertEqual(loaded.menuBarMetricColumns, [.init(top: .memory), .init(top: .codexFiveHour, bottom: .codexWeekly)])
        // New fields get defaults when absent.
        XCTAssertEqual(loaded.applicationLauncherSkin, .classic)
        XCTAssertEqual(loaded.launcherPalette, .original)
        XCTAssertEqual(loaded.radialPalette, .original)
        XCTAssertTrue(loaded.radialAutoExpand)
        XCTAssertTrue(loaded.menuBarShowCatIcon)
        XCTAssertEqual(loaded.menuBarCatIconScale, AppSettings.defaultCatIconScale)
        XCTAssertEqual(loaded.menuBarIconStyle, .rainTokcat)
    }

    func testVerticalOffsetClamping() {
        var settings = AppSettings.default
        settings.menuBarVerticalOffset = -20
        XCTAssertEqual(settings.clampedVerticalOffset, AppSettings.verticalOffsetRange.lowerBound)
        settings.menuBarVerticalOffset = 20
        XCTAssertEqual(settings.clampedVerticalOffset, AppSettings.verticalOffsetRange.upperBound)
        XCTAssertEqual(AppSettings.default.menuBarVerticalOffset, AppSettings.defaultVerticalOffset, accuracy: 0.0001)
        XCTAssertEqual(AppSettings.defaultVerticalOffset, -2.5, accuracy: 0.0001)
    }

    func testTextScaleClamping() {
        var settings = AppSettings.default
        settings.menuBarTextScale = 0.1
        XCTAssertEqual(settings.clampedTextScale, AppSettings.textScaleRange.lowerBound)
        settings.menuBarTextScale = 3
        XCTAssertEqual(settings.clampedTextScale, AppSettings.textScaleRange.upperBound)
        XCTAssertEqual(AppSettings.default.menuBarTextScale, AppSettings.defaultTextScale)
        XCTAssertEqual(AppSettings.defaultTextScale, 1.4, accuracy: 0.0001)
    }

    func testPreferredLayoutDefaults() {
        XCTAssertEqual(AppSettings.defaultCatIconScale, 0.5, accuracy: 0.0001)
        XCTAssertEqual(AppSettings.defaultTextScale, 1.4, accuracy: 0.0001)
        XCTAssertEqual(AppSettings.defaultVerticalOffset, -2.5, accuracy: 0.0001)
        XCTAssertEqual(AppSettings.default.menuBarCatIconScale, 0.5, accuracy: 0.0001)
        XCTAssertEqual(AppSettings.default.menuBarTextScale, 1.4, accuracy: 0.0001)
        XCTAssertEqual(AppSettings.default.menuBarVerticalOffset, -2.5, accuracy: 0.0001)
    }

    func testDefaultShowsTokenRateAboveWeeklyQuota() {
        XCTAssertEqual(AppSettings.default.menuBarMetricColumns, [.init(top: .tokenRate, bottom: .codexWeekly)])
        XCTAssertTrue(AppSettings.default.menuBarShowCatIcon)
        XCTAssertTrue(AppSettings.default.showDesktopPet)
    }

    func testLegacyGroupedMenuBarMetricsMigrateToIndependentRows() throws {
        let legacy = Data("""
            {"menuBarShowTokenRate":true, "menuBarShowCodexUsage":true,
             "menuBarShowCPU":true, "menuBarShowNetwork":true, "menuBarShowThermal":false}
            """.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: legacy)
        XCTAssertEqual(settings.menuBarMetricColumns, [
            .init(top: .tokenRate, bottom: .codexWeekly),
            .init(top: .costRate, bottom: .codexFiveHour),
            .init(top: .cpu),
            .init(top: .networkUpload, bottom: .networkDownload)
        ])
    }

    func testExplicitEmptyMenuBarLayoutOverridesLegacyFlags() throws {
        let data = Data(#"{"menuBarMetricColumns":[],"menuBarShowCatIcon":false,"menuBarShowTokenRate":true}"#.utf8)
        let settings = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(settings.menuBarMetricColumns, [])
        XCTAssertFalse(settings.showsAnyMenuBarContent)
        let roundTrip = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(roundTrip, settings)
    }

    func testOnlyConfiguredRowsEnableMenuBarSampling() {
        var settings = AppSettings(menuBarMetricColumns: [.init(bottom: .networkDownload), .init(top: .codexFiveHour)])
        XCTAssertTrue(settings.showsMenuBarNetwork)
        XCTAssertTrue(settings.showsMenuBarCodexUsage)
        XCTAssertFalse(settings.showsMenuBarMetric(.networkUpload))
        XCTAssertFalse(settings.showsMenuBarMetric(.codexWeekly))
        settings.menuBarMetricColumns = [.init()]
        XCTAssertFalse(settings.showsAnyMenuBarMetric)
        XCTAssertFalse(settings.showsMenuBarNetwork)
        XCTAssertFalse(settings.showsMenuBarCodexUsage)
    }

    func testProviderPricingMigrationImportsBotcf() throws {
        let suiteName = "tokcat.tests.pricing-migrate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Simulate older settings without botcf rows.
        var old = AppSettings.default
        old.pricingEntries = old.pricingEntries.filter { $0.providerKey == nil }
        let store = AppSettingsStore(defaults: defaults)
        store.save(old)
        defaults.set(false, forKey: AppSettingsStore.migratedProviderPricingKey)

        let loaded = store.load()
        let botcf = loaded.pricingEntries.filter { $0.providerKey?.lowercased() == "botcf" }
        XCTAssertFalse(botcf.isEmpty)
        let sol = try XCTUnwrap(botcf.first { $0.modelKey == "gpt-5.6-sol" })
        XCTAssertEqual(sol.pricing.inputPerMillion, 0.395, accuracy: 0.0001)
    }
}

final class SystemMetricsMonitorTests: XCTestCase {
    func testPollReturnsFiniteValues() {
        let monitor = SystemMetricsMonitor()
        let first = monitor.poll()
        let second = monitor.poll()

        XCTAssertGreaterThan(first.memoryTotalBytes, 0)
        XCTAssertLessThanOrEqual(first.memoryUsedBytes, first.memoryTotalBytes)
        XCTAssertTrue(second.cpuPercent.isFinite)
        XCTAssertGreaterThanOrEqual(second.cpuPercent, 0)
        XCTAssertLessThanOrEqual(second.cpuPercent, 100)
        XCTAssertTrue(second.networkInBytesPerSecond.isFinite)
        XCTAssertTrue(second.networkOutBytesPerSecond.isFinite)
        XCTAssertTrue(second.gpuPercent.isFinite)
        XCTAssertGreaterThanOrEqual(second.gpuPercent, 0)
        XCTAssertLessThanOrEqual(second.gpuPercent, 100)
    }

    func testSampleNetworkReturnsSmoothedFiniteValues() {
        let monitor = SystemMetricsMonitor()
        monitor.resetNetworkSampling()
        let first = monitor.sampleNetwork()
        XCTAssertTrue(first.inbound.isFinite)
        XCTAssertTrue(first.outbound.isFinite)

        let second = monitor.sampleNetwork()
        XCTAssertGreaterThanOrEqual(second.inbound, 0)
        XCTAssertGreaterThanOrEqual(second.outbound, 0)
    }

    func testPollPreservesNetworkWhenSkipped() {
        let monitor = SystemMetricsMonitor()
        // First poll seeds the counter baseline; network starts at 0.
        _ = monitor.poll(options: .all)
        // A poll that skips network must preserve (0) instead of corrupting state.
        let cpuOnly = monitor.poll(options: SystemMetricsSampleOptions(
            cpu: true, gpu: false, memory: false, network: false, thermal: false
        ))
        XCTAssertEqual(cpuOnly.networkInBytesPerSecond, 0, accuracy: 0.0001)
        XCTAssertEqual(cpuOnly.networkOutBytesPerSecond, 0, accuracy: 0.0001)
    }



}
