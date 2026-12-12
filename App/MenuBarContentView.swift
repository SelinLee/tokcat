import SwiftUI
import TokcatKit

/// AI sessions first; usage and quotas follow, with auxiliary metrics collapsed.
struct MenuBarContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var live: LiveMetricsStore

    init(model: AppModel) {
        self.model = model
        self.live = model.liveMetrics
    }

    var body: some View {
        MenuBarPanelLayout {
            header
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                AgentSessionsPanel(model: model, live: live)
                if model.settings.showCodexUsageSummary, live.codexUsage != nil {
                    codexUsageBlock
                }
                if let message = model.usageWriteError {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if model.settings.showTokenSummary { tokenSummaryRow }
                DisclosureGroup("更多监控信息") {
                    VStack(spacing: 10) {
                        if showsAnySystemMetric { systemMetricsGrid }
                        if model.settings.showRecentTokenEvents, !model.recentEvents.isEmpty { recentEventsBlock }
                    }
                }
                .font(.caption)
            }
        } footer: {
            actionBar
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("tokcat")
                    .font(.headline.weight(.semibold))
                Text("多 Agent 状态监控")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            activityChip
        }
    }

    private var activityChip: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(menuBarActivityColor)
                .frame(width: 6, height: 6)
            Text(activityLabel)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(menuBarActivityColor)
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(menuBarActivityColor.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("状态")
        .accessibilityValue(activityLabel)
    }

    private var activityLabel: String {
        let summary = AgentSessionSummary(sessions: live.agentSessions)
        return summary.label.isEmpty ? "空闲" : summary.label
    }

    // MARK: - Token summary (compact grid)

    private var tokenSummaryRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Agent")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let modelName = model.latestModel {
                    Text(sourcePrefix(for: model.latestSource) + shortModelName(modelName))
                        .font(.caption)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                } else {
                    Text("暂无模型")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                compactMetric(title: "总输出速率", value: MetricsFormatting.tokenRateLine(live.tokensPerSecond))
                compactMetric(title: "费用/分", value: formatUSDPerMinute(live.usdPerSecond))
                compactMetric(
                    title: "今日",
                    value: compactTodayLine
                ).help(model.todayTotals.map {
                    "输入 \($0.input) · 输出 \($0.output) · 缓存读 \($0.cacheRead) · 缓存写 \($0.cacheWrite)"
                } ?? "正在读取今日用量")
                compactMetric(title: "累计", value: formatUSD(model.totalCostUSD))
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var compactTodayLine: String {
        guard let tokens = model.todayTotals?.tokens else { return "—" }
        return "\(compactTokenCount(tokens)) · \(formatUSD(model.todayCostUSD))"
    }

    private func compactMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    // MARK: - Codex usage (5h / weekly remaining)

    /// Mirrors the Codex usage readout: remaining percent per window plus the
    /// reset countdown. Falls back to the last error instead of showing 0%.
    private var codexUsageBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Codex 用量")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if let plan = live.codexUsage?.planType, !plan.isEmpty {
                    Text(plan.uppercased())
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                }

                Spacer(minLength: 0)

                Button {
                    model.refreshCodexUsageNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(!model.isCodexClientRunning)
                .help("刷新 Codex 用量")
                .accessibilityLabel("刷新 Codex 用量")
            }

            if let usage = live.codexUsage, usage.fetchedAt != nil {
                Text(CodexUsageFormatting.localRecordLine(usage) + (model.isCodexClientRunning ? "" : " · 客户端已关闭，暂停更新"))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let usage = live.codexUsage, usage.hasUsage {
                if let message = usage.errorMessage {
                    Text(message).font(.caption2).foregroundStyle(.secondary)
                }
                VStack(spacing: 5) {
                    codexWindowRow(kind: .fiveHour, usage: usage)
                    codexWindowRow(kind: .weekly, usage: usage)
                }
            } else {
                Text(live.codexUsage?.errorMessage ?? "暂无 Codex 用量数据")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Codex 用量不可用")
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// One window: label · remaining bar · percent, with the reset countdown below.
    private func codexWindowRow(kind: CodexUsageWindowKind, usage: CodexUsageSnapshot) -> some View {
        let window = usage.window(kind)
        let remaining = window?.remainingPercent ?? 0
        let tint = codexRemainingTint(remaining)
        let detail = window == nil
            ? "当前读数无该窗口"
            : CodexUsageFormatting.resetLine(usage, kind: kind)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(kind.title)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .leading)

                ProgressView(value: Double(remaining) / 100)
                    .progressViewStyle(.linear)
                    .tint(tint)
                    .frame(height: 4)

                Text(window == nil ? "--" : "\(remaining)%")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(tint)
                    .frame(width: 34, alignment: .trailing)
            }

            Text(detail)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.leading, 50)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Codex \(kind.title)剩余")
        .accessibilityValue(window == nil ? "无数据" : "\(remaining)%，\(detail)")
    }

    /// Remaining-percent severity. This is a quota, not a price, so it uses a
    /// simple traffic-light ramp rather than the app's token/cost palette.
    private func codexRemainingTint(_ remaining: Int) -> Color {
        if remaining < 20 { return .red }
        if remaining < 50 { return .orange }
        return .green
    }

    // MARK: - Recent events (2 rows)

    private var recentEventsBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("最近事件")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            // Source · model · tokens · time — equal-width columns across the panel.
            ForEach(Array(model.recentEvents.suffix(2).reversed().enumerated()), id: \.offset) { _, event in
                recentEventColumns(
                    source: shortSourceName(event.source),
                    model: shortModelName(event.model),
                    tokens: compactTokenCount(event.inputTokens + event.outputTokens),
                    time: compactEventTime(event.timestamp)
                )
            }
        }
    }

    private func recentEventColumns(
        source: String,
        model: String,
        tokens: String,
        time: String
    ) -> some View {
        HStack(spacing: 6) {
            Text(source)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(model)
                .font(.caption2)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(tokens)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Text(time)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    // MARK: - Actions

    private var actionBar: some View {
        HStack(spacing: 6) {
            Button {
                model.applicationLauncher.show()
            } label: {
                Image(systemName: "magnifyingglass")
                    .frame(width: 28, height: 26)
            }
            .buttonStyle(.bordered)
            .help("搜索并打开应用")
            .accessibilityLabel("应用启动器")

            Button {
                model.updateSettings { $0.showDesktopPet.toggle() }
            } label: {
                Image(systemName: model.settings.showDesktopPet ? "cat.fill" : "cat")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 26)
            }
            .buttonStyle(.bordered)
            .help(model.settings.showDesktopPet ? "隐藏桌边挂件" : "显示桌边挂件")
            .accessibilityLabel(model.settings.showDesktopPet ? "隐藏桌边挂件" : "显示桌边挂件")

            Button("主界面") {
                MainWindowController.show(model: model, tab: .tasks)
            }
            .buttonStyle(.bordered)
            .keyboardShortcut("o", modifiers: .command)
            .help("打开主界面")

            Button {
                MainWindowController.show(model: model, tab: .settings)
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 26)
            }
            .buttonStyle(.bordered)
            .keyboardShortcut(",", modifiers: .command)
            .help("设置")
            .accessibilityLabel("设置")

            Spacer(minLength: 0)

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 28, height: 26)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .keyboardShortcut("q", modifiers: .command)
            .help("退出 tokcat")
            .accessibilityLabel("退出 tokcat")
        }
        .controlSize(.small)
        .labelStyle(.titleOnly)
    }

    // MARK: - System metrics

    private var menuBarActivityColor: Color {
        switch live.menuBarActivity.mode {
        case .sleeping: return .secondary
        case .working: return .orange
        case .completed: return .green
        case .waiting: return .yellow
        case .failed: return .red
        case .unknown:
            return live.agentSessions.contains { $0.displayState(at: Date()) == .stalled } ? .red : .secondary
        }
    }

    private var showsAnySystemMetric: Bool {
        let s = model.settings
        return s.showCPU || s.showGPU || s.showMemory || s.showNetwork || s.showThermal
    }

    private var systemMetricsGrid: some View {
        let items = visibleSystemMetrics
        return HStack(spacing: 0) {
            ForEach(items) { item in
                VStack(spacing: 2) {
                    Image(systemName: item.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(height: 12)
                        .help(item.title)
                        .accessibilityHidden(true)
                    Text(item.primary)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let secondary = item.secondary {
                        Text(secondary)
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(item.title)
                .accessibilityValue(
                    item.secondary.map { "\(item.primary), \($0)" } ?? item.primary
                )
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .frame(maxWidth: .infinity)
    }

    private struct SystemMetricItem: Identifiable {
        let id: String
        let title: String
        let icon: String
        let primary: String
        let secondary: String?
    }

    private var visibleSystemMetrics: [SystemMetricItem] {
        var items: [SystemMetricItem] = []
        let metrics = live.systemMetrics
        if model.settings.showCPU {
            items.append(
                SystemMetricItem(
                    id: "cpu",
                    title: "CPU",
                    icon: "cpu",
                    primary: MetricsFormatting.percent(metrics.cpuPercent),
                    secondary: nil
                )
            )
        }
        if model.settings.showGPU {
            items.append(
                SystemMetricItem(
                    id: "gpu",
                    title: "GPU",
                    icon: "square.grid.3x3.fill",
                    primary: MetricsFormatting.percent(metrics.gpuPercent),
                    secondary: nil
                )
            )
        }
        if model.settings.showMemory {
            items.append(
                SystemMetricItem(
                    id: "memory",
                    title: "内存",
                    icon: "memorychip",
                    primary: MetricsFormatting.percent(metrics.memoryUsedPercent),
                    secondary: MetricsFormatting.bytes(metrics.memoryUsedBytes)
                )
            )
        }
        if model.settings.showNetwork {
            items.append(
                SystemMetricItem(
                    id: "network",
                    title: "网速",
                    icon: "arrow.up.arrow.down",
                    primary: MetricsFormatting.uploadLine(metrics.networkOutBytesPerSecond),
                    secondary: MetricsFormatting.downloadLine(metrics.networkInBytesPerSecond)
                )
            )
        }
        if model.settings.showThermal {
            items.append(
                SystemMetricItem(
                    id: "thermal",
                    title: "温度",
                    icon: "thermometer.medium",
                    primary: metrics.thermalState.displayName,
                    secondary: nil
                )
            )
        }
        return items
    }

    // MARK: - Formatters

    private func sourcePrefix(for source: AgentSource?) -> String {
        guard let source else { return "" }
        return source.displayName + " · "
    }

    private func shortSourceName(_ source: AgentSource) -> String {
        switch source {
        case .claudeCode: return "Claude"
        case .codexCLI: return "Codex"
        case .openClaw: return "OpenClaw"
        case .workBuddy: return "WorkBuddy"
        case .workBuddyAI: return "WorkBuddy AI"
        case .kimi: return "Kimi"
        case .cursor: return "Cursor"
        case .geminiCLI: return "Gemini"
        case .deepseekHarness: return "DSH"
        case .ccSwitch: return "CC Switch"
        }
    }

    private func compactEventTime(_ date: Date) -> String {
        let now = Date()
        let seconds = now.timeIntervalSince(date)
        if seconds < 45 {
            return "刚刚"
        }
        if seconds < 3_600 {
            let minutes = max(1, Int(seconds / 60))
            return "\(minutes)分前"
        }
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if Calendar.current.isDateInYesterday(date) {
            return "昨天"
        }
        return date.formatted(.dateTime.month(.defaultDigits).day())
    }

    private func shortModelName(_ model: String) -> String {
        ModelNameFormatting.shortDisplayName(model)
    }

    private func formatUSDPerMinute(_ usdPerSecond: Double) -> String {
        MetricsFormatting.costRateLine(usdPerSecond)
    }

    private func formatUSD(_ value: Double) -> String {
        value.formatted(.currency(code: "USD"))
    }

    private func compactTokenCount(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000)
        }
        if value >= 10_000 {
            return String(format: "%.1fk", Double(value) / 1_000)
        }
        if value >= 1_000 {
            return String(format: "%.2fk", Double(value) / 1_000)
        }
        return "\(value)"
    }
}

/// MenuBarExtra asks for the panel's intrinsic size. A ScrollView with only a
/// maximum height can report zero, leaving just the header and action bar.
/// Measure the unbounded content and give the viewport an explicit bounded height.
struct MenuBarPanelLayout<Header: View, Content: View, Footer: View>: View {
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer
    @State private var contentHeight: CGFloat = 240
    // macOS overlay scrollers paint inside the viewport. Keep their track out
    // of the cards; the wider panel preserves the cards' original content width.
    private let scrollerGutter: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, scrollerGutter)
                    .padding(.vertical, 2)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: MenuBarContentHeightKey.self, value: geometry.size.height)
                    })
            }
            .frame(height: min(500, max(1, contentHeight)))
            .onPreferenceChange(MenuBarContentHeightKey.self) { height in
                if height.isFinite && height > 0 { contentHeight = ceil(height) }
            }
            Divider().opacity(0.55)
            footer
        }
        .padding(12)
        .frame(width: 380)
        .background(MenuBarWindowSizing())
    }
}

private struct MenuBarContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
