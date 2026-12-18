import SwiftUI
import AppKit
import TokcatKit

private enum SettingsTab: String, CaseIterable, Identifiable {
    case menuBar
    case metrics
    case agents
    case pricing
    case companion
    case general
    case commands
    case websites
    case translation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .menuBar: return "菜单栏"
        case .metrics: return "监控"
        case .agents: return "Agent"
        case .pricing: return "费率"
        case .companion: return "桌边挂件"
        case .general: return "通用"
        case .commands: return "命令"
        case .websites: return "网站"
        case .translation: return "翻译"
        }
    }

    var systemImage: String {
        switch self {
        case .menuBar: return "menubar.rectangle"
        case .metrics: return "gauge.with.dots.needle.67percent"
        case .agents: return "cpu"
        case .pricing: return "yensign.circle"
        case .companion: return "cat.fill"
        case .general: return "gearshape"
        case .commands: return "terminal"
        case .websites: return "globe"
        case .translation: return "character.bubble"
        }
    }
}

struct SettingsView: View {
    /// Intentionally not `@ObservedObject`: high-frequency metrics would rebuild
    /// the whole settings form every poll and freeze tabs like 费率.
    let model: AppModel
    /// When embedded in `MainView`, drop outer window sizing so the parent owns layout.
    var embedded: Bool = false
    @State private var tab: SettingsTab = .menuBar
    @State private var settings: AppSettings
    @State private var codexUsage: CodexUsageSnapshot?
    @State private var isCodexClientRunning: Bool

    init(model: AppModel, embedded: Bool = false) {
        self.model = model
        self.embedded = embedded
        _settings = State(initialValue: model.settings)
        _codexUsage = State(initialValue: model.codexUsage)
        _isCodexClientRunning = State(initialValue: model.isCodexClientRunning)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                if embedded {
                    MonitorScreenTitle(title: "设置", subtitle: "SETTINGS", icon: "gearshape")
                }
                Picker("设置分页", selection: $tab) {
                    ForEach(SettingsTab.allCases) { item in
                        Label(item.title, systemImage: item.systemImage)
                            .tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(.horizontal, 16)
            .padding(.top, embedded ? 14 : 14)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().opacity(0.7)

            Group {
                switch tab {
                case .menuBar:
                    menuBarTab
                case .metrics:
                    metricsTab
                case .agents:
                    agentsTab
                case .pricing:
                    pricingTab
                case .companion:
                    companionTab
                case .general:
                    generalTab
                case .commands:
                    LauncherCommandSettingsView(launcher: model.applicationLauncher)
                case .websites:
                    LauncherWebsiteSettingsView(launcher: model.applicationLauncher)
                case .translation:
                    LauncherTranslationSettingsView(launcher: model.applicationLauncher)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(embedded ? MonitorTheme.windowBackground : Color.clear)
        .modifier(SettingsRootFrame(embedded: embedded))
        .onReceive(model.$settings) { settings = $0 }
        .onReceive(model.liveMetrics.$codexUsage) { codexUsage = $0 }
        .onReceive(model.$isCodexClientRunning) { isCodexClientRunning = $0 }
    }

    // MARK: - Tabs

    private var menuBarTab: some View {
        Form {
            Section {
                Toggle("在监控指标后显示 AI 任务状态点", isOn: binding(\.compactAIMenuBar))
                Text("每个任务对应一个状态点。运行时黄点呼吸，等待回答或授权时黄红交替，完成时显示绿点，失败时显示红点。查看对应会话 3 秒后，完成或失败提醒自动消失。每列最多 3 个点，最多显示 6 个，其余显示 +N。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("显示菜单栏图标", isOn: binding(\.menuBarShowCatIcon))

                if settings.menuBarShowCatIcon {
                    Text("图标库")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    MenuBarIconStylePicker(selection: binding(\.menuBarIconStyle))

                    sliderRow(
                        title: "图标缩放",
                        valueText: String(format: "%.0f%%", settings.clampedCatIconScale * 100),
                        value: binding(\.menuBarCatIconScale),
                        range: AppSettings.catIconScaleRange,
                        step: 0.05,
                        help: "默认/中心：50%。可在 0%–100% 之间微调图标大小。"
                    )
                }

                sliderRow(
                    title: "文字缩放",
                    valueText: String(format: "%.0f%%", settings.clampedTextScale * 100),
                    value: binding(\.menuBarTextScale),
                    range: AppSettings.textScaleRange,
                    step: 0.05,
                    help: "默认/中心：140%。控制菜单栏指标文字大小。"
                )

                sliderRow(
                    title: "垂直偏移",
                    valueText: String(format: "%+.1f pt", settings.clampedVerticalOffset),
                    value: binding(\.menuBarVerticalOffset),
                    range: AppSettings.verticalOffsetRange,
                    step: 0.5,
                    help: "默认/中心：−2.5 pt。正值上移，负值下移。"
                )
            } header: {
                Text("外观")
            }

            Section {
                ForEach(settings.menuBarMetricColumns.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("第 \(index + 1) 列").font(.headline)
                            Spacer()
                            Button {
                                let columns = binding(\.menuBarMetricColumns)
                                guard columns.wrappedValue.indices.contains(index) else { return }
                                columns.wrappedValue.remove(at: index)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("移除第 \(index + 1) 列")
                            .help("移除此列")
                        }
                        menuBarMetricPicker("上排", column: index, row: \.top)
                        menuBarMetricPicker("下排", column: index, row: \.bottom)
                    }
                }

                HStack {
                    Button {
                        binding(\.menuBarMetricColumns).wrappedValue.append(.init())
                    } label: {
                        Label("添加一列", systemImage: "plus")
                    }
                    Spacer()
                    Button("恢复默认布局") {
                        binding(\.menuBarMetricColumns).wrappedValue = AppSettings.defaultMenuBarMetricColumns
                    }
                    .disabled(settings.menuBarMetricColumns == AppSettings.defaultMenuBarMetricColumns)
                }

                LabeledContent("预览") {
                    ScrollView(.horizontal) {
                        Image(nsImage: MenuBarStatusRenderer.image(
                            settings: settings,
                            metrics: model.systemMetrics,
                            tokensPerSecond: model.tokensPerSecond,
                            usdPerSecond: model.usdPerSecond,
                            activity: model.menuBarActivity,
                            codexUsage: codexUsage
                        ))
                        .renderingMode(settings.menuBarIconStyle == .rainTokcat ? .original : .template)
                    }
                }
            } header: {
                Text("图标旁指标")
            } footer: {
                Text("各列从左到右排列，上下行可独立选择或留空。Codex 限额显示最近一次本地记录。")
            }

            Section {
                sliderRow(
                    title: "状态栏刷新速度",
                    valueText: String(format: "%.1f 秒", settings.clampedMenuBarRefreshIntervalSeconds),
                    value: binding(\.menuBarRefreshIntervalSeconds),
                    range: AppSettings.menuBarRefreshRange,
                    step: 0.5,
                    help: "控制菜单栏网速等指标的重采样与刷新频率。默认 1 秒；调小更跟手，调大更省电。"
                )
            } header: {
                Text("刷新")
            } footer: {
                Text("网速以指数滑动平均平滑，采样独立于通用刷新间隔，空闲时也不会读数冻结。")
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    private func menuBarMetricPicker(
        _ title: String,
        column index: Int,
        row: WritableKeyPath<MenuBarMetricColumn, MenuBarMetric?>
    ) -> some View {
        let columns = binding(\.menuBarMetricColumns)
        return Picker(title, selection: Binding<MenuBarMetric?>(
            get: { columns.wrappedValue.indices.contains(index) ? columns.wrappedValue[index][keyPath: row] : nil },
            set: { metric in
                guard columns.wrappedValue.indices.contains(index) else { return }
                columns.wrappedValue[index][keyPath: row] = metric
            }
        )) {
            Text("留空").tag(nil as MenuBarMetric?)
            ForEach(MenuBarMetric.allCases, id: \.self) { metric in
                Text(metric.menuBarDisplayName).tag(Optional(metric))
            }
        }
    }

    private var metricsTab: some View {
        Form {
            Section {
                Toggle("显示 CPU", isOn: binding(\.showCPU))
                Toggle("显示 GPU", isOn: binding(\.showGPU))
                Toggle("显示内存", isOn: binding(\.showMemory))
                Toggle("显示网速", isOn: binding(\.showNetwork))
                Toggle("显示温度压力", isOn: binding(\.showThermal))
            } header: {
                Text("下拉菜单 · 系统指标")
            } footer: {
                Text("控制点击菜单栏后面板里展示的整机指标。")
            }

            Section {
                Toggle("显示 Token / 成本摘要", isOn: binding(\.showTokenSummary))
                Toggle("显示最近 Token 事件", isOn: binding(\.showRecentTokenEvents))
            } header: {
                Text("下拉菜单 · Agent")
            } footer: {
                Text("仅展示 token 与成本相关内容，不混入工具进程 CPU。")
            }

            codexUsageSection

        }
        .formStyle(.grouped)
        .padding(8)
    }

    /// Codex quota, with the reading source and timestamp visible.
    private var codexUsageSection: some View {
        Section {
            Toggle("显示 Codex 剩余用量（5 小时 / 周）", isOn: binding(\.showCodexUsageSummary))

            if let usage = codexUsage {
                if usage.hasUsage {
                    ForEach([CodexUsageWindowKind.fiveHour, .weekly], id: \.rawValue) { kind in
                        LabeledContent("\(kind.title)剩余") {
                            HStack(spacing: 8) {
                                Text(CodexUsageFormatting.remainingPercent(usage, kind: kind))
                                    .font(.body.weight(.semibold).monospacedDigit())
                                TimelineView(.periodic(from: .now, by: 60)) { context in
                                    Text(CodexUsageFormatting.resetLine(usage, kind: kind, now: context.date))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else {
                    Text(usage.errorMessage ?? "暂无数据")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if settings.showsMenuBarCodexUsage || settings.showCodexUsageSummary {
                Text("等待本地 Codex 用量记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            LabeledContent("状态") {
                HStack(spacing: 8) {
                    TimelineView(.periodic(from: .now, by: 60)) { _ in
                        Text(codexUsageStatusLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("刷新用量") {
                        model.refreshCodexUsageNow()
                    }
                    .disabled(!isCodexClientRunning || !(settings.showsMenuBarCodexUsage || settings.showCodexUsageSummary))
                    .controlSize(.small)
                }
            }
        } header: {
            Text("Codex 用量")
        } footer: {
            Text("客户端运行时每 15 秒检查用量页缓存和会话记录，显示较新的读数。也可在客户端打开用量页刷新缓存。记录缺失或过期时，会尝试通过 Codex 服务查询。")
        }
    }

    private var codexUsageStatusLine: String {
        guard settings.showsMenuBarCodexUsage || settings.showCodexUsageSummary else { return "已关闭" }
        if !isCodexClientRunning, let usage = codexUsage, usage.hasUsage {
            return "已暂停更新 · " + CodexUsageFormatting.localRecordLine(usage)
        }
        guard isCodexClientRunning else { return "客户端未运行" }
        guard let usage = codexUsage else { return "等待首次读取" }
        if let message = usage.errorMessage { return message }
        guard usage.hasUsage else { return "等待客户端写入记录" }
        return CodexUsageFormatting.localRecordLine(usage)
    }

    private var companionTab: some View {
        Form {
            Section {
                Toggle("显示桌边挂件", isOn: binding(\.showDesktopPet))
                Picker("吸附位置", selection: Binding(
                    get: { settings.desktopPetDockPosition },
                    set: { position in
                        settings.desktopPetDockPosition = position
                        settings.showDesktopPet = true
                        model.selectDesktopPetPosition(position)
                    })) {
                    ForEach(PetDockPosition.allCases) { position in
                        Text(position.title).tag(position)
                    }
                }
            } header: {
                Text("显示与吸附")
            } footer: {
                Text("选择位置立即显示并贴边。左右边缘可上下微调，下边缘可左右微调；右下角和 Dock 两侧固定。")
            }
            Section {
                Picker("人物形象", selection: Binding(
                    get: { settings.desktopCompanionAppearance },
                    set: { appearance in
                        settings.desktopCompanionAppearance = appearance
                        settings.showDesktopPet = true
                        model.selectCompanionAppearance(appearance)
                    })) {
                    ForEach(CompanionAppearance.allCases) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
            } header: {
                Text("toki / biti")
            } footer: {
                Text("人物手动选择，头顶文字颜色跟随任务状态与模型。")
            }
            Section {
                Picker("显示样式", selection: Binding(
                    get: { settings.desktopCompanionHeadDisplay },
                    set: { display in
                        settings.desktopCompanionHeadDisplay = display
                        model.selectCompanionHeadDisplay(display)
                    })) {
                    ForEach(CompanionHeadDisplay.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }.pickerStyle(.radioGroup)
                Text(settings.desktopCompanionHeadDisplay.detail)
                    .font(.caption).foregroundStyle(.secondary)
                CompanionSettingsPreview(snapshot: DesktopCompanionSnapshot(
                    sessions: model.taskMonitor.sessions, tasks: model.taskMonitor.tasks,
                    fallbackModel: model.latestModel, fallbackSource: model.latestSource),
                    position: settings.desktopPetDockPosition, appearance: settings.desktopCompanionAppearance,
                    headDisplay: settings.desktopCompanionHeadDisplay)
                    .frame(width: settings.desktopPetDockPosition.companionWindowSize.width,
                           height: settings.desktopPetDockPosition.companionWindowSize.height)
            } header: {
                Text("头顶信息")
            } footer: {
                Text("常驻模式最多同时显示5个任务，长名称自动换行；更多任务可在文字区域滚动查看。速度按最近60秒输出估算，样本不足显示 —，选择会自动保存。")
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    private var agentsTab: some View {
        Form {
            AgentMonitoringSettings(model: model, notifications: binding(\.notifyAgentEvents))
            Section {
                Toggle("保护未查看的会话提醒", isOn: binding(\.protectConcurrentReminders))
            } footer: {
                Text("开启后，在 Codex 单窗口中查看对应对话 3 秒即可清除提醒。Codex 已读的同一轮完成提醒也会自动同步。无法确认对话或其他工具有多个状态点时，可手动标为已读。关闭后，应用在前台停留 3 秒就会清除该工具的所有完成和失败提醒。")
            }
            Section {
                ForEach(AgentSource.allCases) { source in
                    Toggle(isOn: Binding(
                        get: { settings.enabledAgents.contains(source) },
                        set: { enabled in
                            model.updateSettings { $0.setAgent(source, enabled: enabled) }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.displayName)
                            Text(source.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("启用数据源")
            } footer: {
                Text("仅读取本机日志/状态文件与 CC Switch 本地库；关闭后立即停止轮询对应适配器。CC Switch 提供中转站与真实费用。")
            }

            Section {
                if let modelName = model.latestModel {
                    LabeledContent("最近模型") {
                        Text(shortModelName(modelName))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("尚未捕获到 token 事件")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("所有 Agent 输出总速率") {
                    Text(MetricsFormatting.tokenRateLine(model.tokensPerSecond))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                LabeledContent("今日用量") {
                    Text("\(model.todayTokens) tok · \(formatUSD(model.todayCostUSD))")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            } header: {
                Text("实时状态")
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    private var pricingTab: some View {
        PricingSettingsTab(model: model)
    }

    private var generalTab: some View {
        Form {
            Section {
                Toggle("启用应用启动器快捷键", isOn: binding(\.applicationLauncherEnabled))
                HStack {
                    Text("唤出快捷键")
                    Spacer()
                    LauncherShortcutRecorder(shortcut: settings.applicationLauncherShortcut,
                        onChange: { shortcut in
                            settings.applicationLauncherShortcut = shortcut
                            model.updateSettings { $0.applicationLauncherShortcut = shortcut }
                        },
                        onRecordingChange: { model.applicationLauncher.setRecordingShortcut($0) })
                        .frame(width: 180, height: 26)
                        .disabled(!settings.applicationLauncherEnabled)
                    Button("恢复默认") {
                        settings.applicationLauncherShortcut = .controlSpace
                        model.updateSettings { $0.applicationLauncherShortcut = .controlSpace }
                    }
                }
                LauncherShortcutStatus(launcher: model.applicationLauncher)
                Picker("启动器皮肤", selection: binding(\.applicationLauncherSkin)) {
                    ForEach(LauncherSkin.allCases, id: \.self) { skin in
                        Text(skin.displayName).tag(skin)
                    }
                }
                .pickerStyle(.menu)
                LauncherPalettePicker(selection: settings.applicationLauncherSkin == .radial
                    ? binding(\.radialPalette) : binding(\.launcherPalette),
                    radial: settings.applicationLauncherSkin == .radial)
                if settings.applicationLauncherSkin == .radial {
                    Text("输入框中，← → 移动光标，↑ ↓ 翻历史，⌘↑ 直接选中上方结果。到最旧记录或当前草稿后再按一次，即可选中该方向的结果。选中结果后，用四个方向键移动，回车执行。按住 ⌘ 锁定鼠标，以色散光线指向结果，松开执行；Esc 收起。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if #available(macOS 14, *), settings.applicationLauncherSkin.usesCyberAppearance {
                    LauncherBackdropPermissionSetting()
                }
                LauncherHistorySettings(launcher: model.applicationLauncher)
                Button("打开应用启动器") { model.applicationLauncher.show() }
            } header: {
                Text("应用启动器")
            } footer: {
                Text("默认 Control + 空格。输入应用名称后回车打开；输入算式实时显示结果，回车复制；以 > 开头时在终端执行；输入 tran+内容 翻译，单词优先查询系统词典，网页翻译可在「翻译」中设置。空白时按 ↑ 调出历史，再用 ↑ ↓ 切换；Esc 或点击外部收起。")
            }

            Section("Skydive") {
                Toggle("启用 sky 指令", isOn: binding(\.skydiveEnabled))
                if settings.skydiveEnabled {
                    SkydiveSettings(launcher: model.applicationLauncher)
                }
            }

            Section {
                HStack {
                    Text("刷新间隔")
                    Spacer()
                    Text("\(Int(settings.pollIntervalSeconds)) 秒")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(
                    value: Binding(
                        get: { settings.pollIntervalSeconds },
                        set: { newValue in
                            let clamped = min(30, max(1, newValue))
                            settings.pollIntervalSeconds = clamped
                            model.updateSettings { $0.pollIntervalSeconds = clamped }
                        }
                    ),
                    in: 1...30,
                    step: 1
                )
                Text("影响系统指标、宠物状态刷新与 token 日志轮询。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("采样")
            }

            Section {
                ProviderBackfillSettingsRow(model: model)
            } header: {
                Text("历史数据")
            } footer: {
                Text("用 CC Switch 的 proxy 日志给本地历史 token 回填原始中转站，并删除已匹配的重复 proxy 记录。不会改写已经有 provider 的行。")
            }

            Section {
                Button("恢复默认设置", role: .destructive) {
                    model.resetSettings()
                }
            } footer: {
                Text("将应用启动器、菜单栏、监控、宠物与采样相关选项全部重置为推荐默认值。")
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    // MARK: - Helpers

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        help: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
            Text(help)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func shortModelName(_ model: String) -> String {
        ModelNameFormatting.shortDisplayName(model)
    }

    private func formatUSD(_ value: Double) -> String {
        value.formatted(.currency(code: "USD"))
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { newValue in
                // Optimistic local update keeps UI snappy; model is source of truth.
                settings[keyPath: keyPath] = newValue
                model.updateSettings { current in
                    current[keyPath: keyPath] = newValue
                }
            }
        )
    }
}

private extension MenuBarMetric {
    var menuBarDisplayName: String {
        switch self {
        case .tokenRate: return "所有 Agent 输出总速率（tok/s）"
        case .codexWeekly: return "Codex 周限额（剩余 %）"
        case .codexFiveHour: return "Codex 5 小时限额（剩余 %）"
        case .costRate: return "费用速率（$/时间）"
        case .cpu: return "CPU %"
        case .gpu: return "GPU %"
        case .memory: return "内存 %"
        case .networkUpload: return "上传网速 ↑"
        case .networkDownload: return "下载网速 ↓"
        case .thermal: return "温度压力"
        }
    }
}

private struct LauncherBackdropPermissionSetting: View {
    @State private var hasAccess = CGPreflightScreenCaptureAccess()

    var body: some View {
        Group {
            if hasAccess {
                LabeledContent("自动字色", value: "随背景明暗变化")
            } else {
                Button("启用自动字色…") {
                    hasAccess = CGRequestScreenCaptureAccess()
                }
                Text("在 macOS「隐私与安全性 → 屏幕与系统音频录制」允许 TokenCat 后，字色会随背景变化。启动框打开时只读取后方亮度，不保存画面。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasAccess = CGPreflightScreenCaptureAccess()
        }
    }
}

private struct SkydiveSettings: View {
    @ObservedObject var launcher: ApplicationLauncherController
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        if launcher.hasSkydiveKeywordConflict {
            Text("命令或网站已占用 sky。请先改名或停用该条目，再使用 Skydive。")
                .font(.caption).foregroundStyle(.orange)
        } else {
            Text("输入 sky 打开 Skydive，输入 sky 加空格和指令后按回车直接发送。指令不会写入 tokcat 历史。")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("tokcat 辅助功能") {
                if trusted {
                    Text("已授权").foregroundStyle(.secondary)
                } else {
                    Button("允许辅助功能…") { trusted = SkydiveBridge.requestPermission() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                trusted = AXIsProcessTrusted()
            }
            Text("首次使用请在 ChatGPT 侧栏完成 Skydive 设置。若 ⌃ 空格冲突，可在 ChatGPT 中将 Skydive 快捷键改为 ⌃⌥ 空格。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct LauncherShortcutStatus: View {
    @ObservedObject var launcher: ApplicationLauncherController

    var body: some View {
        if let error = launcher.shortcutError {
            Text(error).font(.caption).foregroundStyle(.orange)
        }
    }
}

private struct LauncherHistorySettings: View {
    @ObservedObject var launcher: ApplicationLauncherController

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("已记住 \(launcher.historyCount) 条启动记录")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("清空历史与频次") { launcher.clearHistory() }
                    .disabled(!launcher.hasHistory)
            }
            Text("输入「待处理」查看等待回答、等待授权和未读失败。输入「任务 项目名」搜索本机任务，按回车打开。")
                .font(.caption).foregroundStyle(.secondary)
            Text("常用应用会提高排序权重，精确名称优先；清空历史也会重置使用频次。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Pricing tab (draft-edited, debounced commit)

/// Keeps rate edits local so typing does not rebuild the whole settings tree
/// or write UserDefaults on every keystroke.
private struct PricingSettingsTab: View {
    let model: AppModel
    @State private var draftEntries: [PricingEntry] = []
    @State private var draftFallback: ModelPricing = .sonnetLike
    @State private var commitWork: DispatchWorkItem?

    var body: some View {
        Form {
            ForEach(providerGroups, id: \.id) { group in
                Section {
                    ForEach(group.entries) { entry in
                        DisclosureGroup {
                            pricingEditor(for: entry)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.displayName.isEmpty ? entry.modelKey : entry.displayName)
                                        .font(.body.weight(.medium))
                                    if entry.displayName != entry.modelKey {
                                        Text(entry.modelKey)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .monospaced()
                                    }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(String(
                                        format: "入 $%.2f · 出 $%.2f",
                                        entry.pricing.inputPerMillion,
                                        entry.pricing.outputPerMillion
                                    ))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    Text(String(
                                        format: "写 $%.2f · 读 $%.2f",
                                        entry.pricing.cacheWritePerMillion,
                                        entry.pricing.cacheReadPerMillion
                                    ))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .monospacedDigit()
                                }
                            }
                        }
                    }

                    Button(group.isGlobal ? "添加全局费率…" : "添加 \(group.title) 费率…") {
                        let provider = group.providerKey
                        let modelKey = "model-key"
                        let entry = PricingEntry(
                            modelKey: modelKey,
                            providerKey: provider,
                            displayName: provider.map { "\($0) · \(modelKey)" } ?? modelKey,
                            pricing: ModelPricing(inputPerMillion: 0, outputPerMillion: 0)
                        )
                        draftEntries.append(entry)
                        sortDraftEntries()
                        scheduleCommit()
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text(group.title)
                        Text("\(group.entries.count)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                } footer: {
                    if group.id == providerGroups.last?.id {
                        Text("按中转站（provider）分组。匹配时优先「中转站关键字 + 模型关键字」，未命中再回退「官方/全局」。中转站关键字匹配 provider 名/id（如 botcf、openrouter）。改价后仅影响新事件。")
                    }
                }
            }

            Section {
                Button("添加中转站分组…") {
                    let entry = PricingEntry(
                        modelKey: "model-key",
                        providerKey: "new-provider",
                        displayName: "new-provider · model-key",
                        pricing: ModelPricing(inputPerMillion: 0, outputPerMillion: 0)
                    )
                    draftEntries.append(entry)
                    sortDraftEntries()
                    scheduleCommit()
                }
            } header: {
                Text("按 Provider 分组（USD / 百万 tokens）")
            } footer: {
                Text("计费以 token 的中转站/官方 provider 为准，与 Agent 软件无关。每条费率含输入 / 输出 / 缓存写入 / 缓存读取 四档（USD/百万 tokens）。官方分组是全局回退价；botcf 等分组仅在事件 provider 匹配时生效。")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("回退费率（未命中任何关键字）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Text("输入")
                            .frame(width: 56, alignment: .leading)
                        TextField(
                            "in",
                            value: Binding(
                                get: { draftFallback.inputPerMillion },
                                set: { newValue in
                                    draftFallback.inputPerMillion = max(0, newValue)
                                    scheduleCommit()
                                }
                            ),
                            format: .number
                        )
                        .frame(width: 80)
                        Text("输出")
                            .frame(width: 56, alignment: .leading)
                        TextField(
                            "out",
                            value: Binding(
                                get: { draftFallback.outputPerMillion },
                                set: { newValue in
                                    draftFallback.outputPerMillion = max(0, newValue)
                                    scheduleCommit()
                                }
                            ),
                            format: .number
                        )
                        .frame(width: 80)
                    }
                    HStack {
                        Text("缓存写")
                            .frame(width: 56, alignment: .leading)
                        TextField(
                            "cache write",
                            value: Binding(
                                get: { draftFallback.cacheWritePerMillion },
                                set: { newValue in
                                    draftFallback.cacheWritePerMillion = max(0, newValue)
                                    scheduleCommit()
                                }
                            ),
                            format: .number
                        )
                        .frame(width: 80)
                        Text("缓存读")
                            .frame(width: 56, alignment: .leading)
                        TextField(
                            "cache read",
                            value: Binding(
                                get: { draftFallback.cacheReadPerMillion },
                                set: { newValue in
                                    draftFallback.cacheReadPerMillion = max(0, newValue)
                                    scheduleCommit()
                                }
                            ),
                            format: .number
                        )
                        .frame(width: 80)
                    }
                    Text("单位均为 USD / 百万 tokens。估算费用 = 输入×入 + 输出×出 + cache写×写 + cache读×读。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Button("导入中转站默认费率（botcf 等）") {
                    let merged = PricingTable.mergingMissingCatalogEntries(
                        into: draftEntries,
                        catalog: .catalogDefault,
                        overwriteProviderScoped: true
                    )
                    draftEntries = merged.entries
                    sortDraftEntries()
                    commitNow()
                }

                Button("恢复全部默认费率") {
                    draftEntries = PricingTable.catalogDefault.entries
                    draftFallback = .sonnetLike
                    sortDraftEntries()
                    commitNow()
                }
            } header: {
                Text("默认与回退")
            }
        }
        .formStyle(.grouped)
        .padding(8)
        .onAppear(perform: reloadFromModel)
        .onReceive(model.$settings) { newSettings in
            // External reset may refresh source. Don't clobber in-progress typing.
            if commitWork == nil {
                draftEntries = newSettings.pricingEntries
                draftFallback = newSettings.fallbackPricing
                sortDraftEntries()
            }
        }
        .onDisappear {
            commitNow()
        }
    }


    /// Settings sections are provider-first (botcf / OpenRouter / Claude 官方 / ...).
    private struct ProviderPricingGroup: Identifiable {
        let id: String
        let title: String
        /// Non-nil only for relay-scoped rows (botcf, openrouter, ...).
        let providerKey: String?
        let entries: [PricingEntry]

        var isGlobal: Bool { providerKey == nil }
    }

    private var providerGroups: [ProviderPricingGroup] {
        var buckets: [String: [PricingEntry]] = [:]
        for entry in draftEntries {
            buckets[entry.catalogGroupID, default: []].append(entry)
        }

        let order = buckets.keys.sorted { lhs, rhs in
            let preferred = PricingTable.preferredCatalogGroupOrder
            let li = preferred.firstIndex(of: lhs) ?? Int.max
            let ri = preferred.firstIndex(of: rhs) ?? Int.max
            if li != ri { return li < ri }
            // Unknown relays before unknown official.
            let lRelay = !lhs.hasPrefix("official:")
            let rRelay = !rhs.hasPrefix("official:")
            if lRelay != rRelay { return lRelay && !rRelay }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }

        return order.compactMap { key in
            guard var entries = buckets[key], !entries.isEmpty else { return nil }
            entries.sort { $0.modelKey.localizedCaseInsensitiveCompare($1.modelKey) == .orderedAscending }
            let sample = entries[0]
            let providerKey = sample.isProviderScoped ? (sample.providerKey?.lowercased()) : nil
            return ProviderPricingGroup(
                id: key,
                title: sample.catalogGroupTitle,
                providerKey: providerKey,
                entries: entries
            )
        }
    }

    private func sortDraftEntries() {
        draftEntries.sort(by: PricingTable.catalogSort)
    }

    private func reloadFromModel() {
        draftEntries = model.settings.pricingEntries
        draftFallback = model.settings.fallbackPricing
        sortDraftEntries()
    }

    private func pricingEditor(for entry: PricingEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("中转站")
                    .frame(width: 72, alignment: .leading)
                TextField(
                    "空=全局/官方",
                    text: Binding(
                        get: {
                            draftEntries.first(where: { $0.id == entry.id })?.providerKey ?? entry.providerKey ?? ""
                        },
                        set: { newValue in
                            guard let idx = draftEntries.firstIndex(where: { $0.id == entry.id }) else { return }
                            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            draftEntries[idx].providerKey = trimmed.isEmpty ? nil : trimmed
                            if draftEntries[idx].displayName == entry.displayName
                                || draftEntries[idx].displayName.contains(" · ")
                                || draftEntries[idx].displayName == entry.modelKey {
                                let model = draftEntries[idx].modelKey
                                draftEntries[idx].displayName = trimmed.isEmpty ? model : "\(trimmed) · \(model)"
                            }
                            sortDraftEntries()
                            scheduleCommit()
                        }
                    )
                )
            }
            HStack {
                Text("模型关键字")
                    .frame(width: 72, alignment: .leading)
                TextField(
                    "model key",
                    text: Binding(
                        get: {
                            draftEntries.first(where: { $0.id == entry.id })?.modelKey ?? entry.modelKey
                        },
                        set: { newValue in
                            guard let idx = draftEntries.firstIndex(where: { $0.id == entry.id }) else { return }
                            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            draftEntries[idx].modelKey = trimmed
                            sortDraftEntries()
                            scheduleCommit()
                        }
                    )
                )
            }
            rateField("输入", value: binding(for: entry, keyPath: \.inputPerMillion))
            rateField("输出", value: binding(for: entry, keyPath: \.outputPerMillion))
            rateField("缓存写入", value: binding(for: entry, keyPath: \.cacheWritePerMillion))
            rateField("缓存读取", value: binding(for: entry, keyPath: \.cacheReadPerMillion))

            Button("删除此费率", role: .destructive) {
                draftEntries.removeAll { $0.id == entry.id }
                scheduleCommit()
            }
            .font(.caption)
        }
        .padding(.vertical, 4)
    }

    private func rateField(_ title: String, value: Binding<Double>) -> some View {
        HStack {
            Text(title)
                .frame(width: 72, alignment: .leading)
            TextField(title, value: value, format: .number)
                .labelsHidden()
                .frame(maxWidth: 140)
            Text("USD / MTok")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func binding(for entry: PricingEntry, keyPath: WritableKeyPath<ModelPricing, Double>) -> Binding<Double> {
        Binding(
            get: {
                draftEntries.first(where: { $0.id == entry.id })?.pricing[keyPath: keyPath]
                    ?? entry.pricing[keyPath: keyPath]
            },
            set: { newValue in
                guard let idx = draftEntries.firstIndex(where: { $0.id == entry.id }) else { return }
                draftEntries[idx].pricing[keyPath: keyPath] = max(0, newValue)
                scheduleCommit()
            }
        )
    }

    private func scheduleCommit() {
        commitWork?.cancel()
        let work = DispatchWorkItem {
            commitNow()
        }
        commitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func commitNow() {
        commitWork?.cancel()
        commitWork = nil
        let entries = draftEntries
        let fallback = draftFallback
        // Skip no-op writes.
        if entries == model.settings.pricingEntries,
           fallback == model.settings.fallbackPricing {
            return
        }
        model.updateSettings { settings in
            settings.pricingEntries = entries
            settings.fallbackPricing = fallback
        }
    }
}



/// Applies standalone window sizing only when Settings is not embedded.
private struct SettingsRootFrame: ViewModifier {
    let embedded: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content
                .frame(minWidth: 560, idealWidth: 600, minHeight: 520, idealHeight: 620)
        }
    }
}


/// Observes only backfill progress so the rest of Settings stays free of high-frequency redraws.
private struct ProviderBackfillSettingsRow: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button {
            model.backfillProvidersNow()
        } label: {
            if model.isProviderBackfilling {
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在回填中转站… 已扫描 \(model.providerBackfillScannedCount)")
                }
            } else {
                Text("回填历史中转站")
            }
        }
        .disabled(model.isProviderBackfilling || !model.settings.enabledAgents.contains(.ccSwitch))

        if !model.settings.enabledAgents.contains(.ccSwitch) {
            Text("启用 CC Switch 后可回填历史中转站。").font(.caption).foregroundStyle(.secondary)
        } else if let message = model.providerBackfillError, !model.isProviderBackfilling {
            Text(message).font(.caption).foregroundStyle(.secondary)
        } else if let finished = model.providerBackfillFinishedAt, !model.isProviderBackfilling {
            Text("上次回填：更新 \(model.providerBackfillUpdatedCount) 条，去重 proxy \(model.providerBackfillDeletedProxyCount) 条 · \(finished.formatted(date: .omitted, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
