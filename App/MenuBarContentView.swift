import SwiftUI
import TokcatKit

/// Keep live tasks and unread results ahead of the always-visible monitors.
struct MenuBarContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var live: LiveMetricsStore
    @ObservedObject private var monitor: TaskMonitorStore

    init(model: AppModel) {
        self.model = model
        self.live = model.liveMetrics
        self.monitor = model.taskMonitor
    }

    var body: some View {
        let now = Date()
        let active = SessionPresentation.visibleTasks(live.agentSessions).filter { $0.showsMenuBarDot(at: now) }
        let recent = Array(live.agentSessions.lazy.filter {
            $0.state.isTerminal && !$0.unread && $0.menuBarUncertaintyAge(at: now) == nil
        }.prefix(3))

        MenuBarPanelLayout {
            header(active: active, now: now)
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if !active.isEmpty {
                    AgentSessionList(sessions: active, markRead: model.markCardRead, tasks: monitor.tasks)
                }
                if showsAnySystemMetric { systemMetricsGrid }
                if model.settings.showCodexUsageSummary, let usage = live.codexUsage {
                    codexUsageBlock(usage)
                }
                if let message = model.usageWriteError {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if model.settings.showTokenSummary { tokenSummaryRow }
                if !recent.isEmpty {
                    DisclosureGroup("最近结束 · \(recent.count)") {
                        AgentSessionList(sessions: recent, markRead: model.markCardRead, tasks: monitor.tasks)
                            .padding(.top, 6)
                    }.font(.caption)
                }
                if model.settings.showRecentTokenEvents, !model.recentEvents.isEmpty {
                    DisclosureGroup("最近 Token 事件") {
                        recentEventsBlock.padding(.top, 6)
                    }.font(.caption)
                }
            }
        } footer: {
            actionBar
        }
    }

    // MARK: - Header

    private func header(active: [AgentSession], now: Date) -> some View {
        let unread = active.filter(\.hasUnreadResult)
        let summary = AgentSessionSummary(sessions: active, now: now)
        let fallback = unread.isEmpty ? "空闲" : "已中断"
        return HStack(spacing: 8) {
            Text("tokcat").font(.headline)
            activityChip(summary.label.isEmpty ? fallback : summary.label)
            Spacer(minLength: 8)
            if !unread.isEmpty {
                Button {
                    model.markCardsRead(unread)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle")
                        Text("全部已读")
                        Text("(\(unread.count))").monospacedDigit()
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.1), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("menu.markAllRead")
                .accessibilityLabel("全部已读")
                .accessibilityValue("\(unread.count) 条未读提醒")
                .help("将菜单中的 \(unread.count) 条任务提醒标为已读，保留运行和等待中的任务")
            }
        }
    }

    private func activityChip(_ activityLabel: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(menuBarActivityColor)
                .frame(width: 6, height: 6)
            Text(activityLabel)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.primary)
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(menuBarActivityColor.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("状态")
        .accessibilityValue(activityLabel)
    }

    // MARK: - Token summary (compact grid)

    private var tokenSummaryRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let modelName = model.latestModel {
                    Text(sourcePrefix(for: model.latestSource) + shortModelName(modelName))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(modelName)
                } else {
                    Text("Agent").font(.caption.weight(.semibold))
                }
                Spacer(minLength: 0)
                if let totals = model.todayTotals {
                    Text("今日 \(compactTokenCount(totals.tokens)) tokens")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .help("输入 \(totals.input) · 输出 \(totals.output) · 缓存读 \(totals.cacheRead) · 缓存写 \(totals.cacheWrite)")
                }
            }

            HStack(spacing: 6) {
                compactMetric(title: "总输出速率", value: MetricsFormatting.tokenRateLine(live.tokensPerSecond))
                compactMetric(title: "费用速率", value: MetricsFormatting.costRateLine(live.usdPerSecond))
                compactMetric(title: "今日费用", value: model.todayTotals.map { formatUSD($0.cost) } ?? "—")
                compactMetric(title: "累计费用", value: formatUSD(model.totalCostUSD))
            }
        }
        .menuMetricCard()
    }

    private func compactMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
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
    private func codexUsageBlock(_ usage: CodexUsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Codex 剩余额度")
                    .font(.caption.weight(.semibold))
                    .fixedSize()

                if let plan = usage.planType, !plan.isEmpty {
                    Text(plan.uppercased())
                        .lineLimit(1)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                }

                Spacer(minLength: 0)

                if usage.fetchedAt != nil {
                    let record = CodexUsageFormatting.localRecordLine(usage)
                    let status = model.isCodexClientRunning ? record : record + " · 已暂停"
                    Text(status)
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .help(model.isCodexClientRunning ? record : record + " · 客户端已关闭，暂停更新")
                }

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

            if usage.hasUsage {
                if let message = usage.errorMessage {
                    Text(message).font(.caption2).foregroundStyle(.secondary)
                }
                codexWindowRow(kind: .fiveHour, usage: usage)
                codexWindowRow(kind: .weekly, usage: usage)
            } else {
                Text(usage.errorMessage ?? "暂无 Codex 用量数据")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Codex 用量不可用")
            }
        }
        .menuMetricCard()
    }

    private func codexWindowRow(kind: CodexUsageWindowKind, usage: CodexUsageSnapshot) -> some View {
        let remaining = usage.window(kind)?.remainingPercent
        let tint = remaining.map(codexRemainingTint) ?? Color.secondary
        let detail = remaining == nil ? "暂无数据" : CodexUsageFormatting.resetLine(usage, kind: kind)
        return HStack(spacing: 6) {
            Text(kind.title)
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
            bar(percent: Double(remaining ?? 0), color: tint)
            Text(remaining.map { "\($0)%" } ?? "—")
                .fontWeight(.semibold).monospacedDigit()
                .foregroundStyle(tint)
                .frame(width: 34, alignment: .trailing)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 102, alignment: .trailing)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Codex \(kind.title)剩余")
        .accessibilityValue(remaining.map { "\($0)%，\(detail)" } ?? detail)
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
        case .waiting: return Color(nsColor: SessionPresentation.attentionColor)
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
        let settings = model.settings
        let metrics = live.systemMetrics
        return VStack(spacing: 9) {
            if settings.showCPU || settings.showGPU || settings.showMemory {
                HStack(spacing: 14) {
                    if settings.showCPU {
                        meter("CPU", percent: metrics.cpuPercent, color: MonitorTheme.token)
                    }
                    if settings.showGPU {
                        meter("GPU", percent: metrics.gpuPercent, color: .teal)
                    }
                    if settings.showMemory {
                        meter("内存", percent: metrics.memoryUsedPercent, color: MonitorTheme.violet,
                              detail: MetricsFormatting.bytes(metrics.memoryUsedBytes))
                    }
                }
            }
            if settings.showNetwork || settings.showThermal {
                HStack(spacing: 8) {
                    if settings.showNetwork {
                        speed("下载", symbol: "arrow.down", rate: metrics.networkInBytesPerSecond, color: MonitorTheme.token)
                        Spacer(minLength: 0)
                        speed("上传", symbol: "arrow.up", rate: metrics.networkOutBytesPerSecond, color: MonitorTheme.accent)
                    }
                    if settings.showThermal {
                        if settings.showNetwork { Spacer(minLength: 0) }
                        HStack(spacing: 4) {
                            Image(systemName: "thermometer.medium")
                                .foregroundStyle(metrics.thermalState == .nominal ? Color.secondary : .orange)
                            Text("温度").foregroundStyle(.secondary)
                            Text(metrics.thermalState.displayName)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .font(.caption.weight(.medium).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.85)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .menuMetricCard()
    }

    private func meter(_ title: String, percent: Double, color: Color, detail: String? = nil) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 3) {
                Text(title).foregroundStyle(.secondary)
                if let detail {
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(MetricsFormatting.percent(percent)).monospacedDigit()
            }
            .font(.caption.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.8)
            bar(percent: percent, color: color)
        }
        .accessibilityElement(children: .combine)
    }

    private func speed(_ title: String, symbol: String, rate: Double, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).fontWeight(.bold).foregroundStyle(color)
            Text(title).foregroundStyle(.secondary)
            Text(TrafficFormat.rate(rate))
        }
        .accessibilityElement(children: .combine)
    }

    private func bar(percent: Double, color: Color) -> some View {
        Capsule()
            .fill(Color.secondary.opacity(0.15))
            .frame(height: 4)
            .overlay {
                GeometryReader { geometry in
                    Capsule().fill(color)
                        .frame(width: geometry.size.width * min(1, max(0, percent / 100)))
                }
            }
            .accessibilityHidden(true)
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

    private func formatUSD(_ value: Double) -> String {
        value.formatted(.currency(code: "USD"))
    }

    private func compactTokenCount(_ value: Int) -> String {
        if value >= 1_000_000_000 {
            return String(format: "%.2fB", Double(value) / 1_000_000_000)
        }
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

private extension View {
    func menuMetricCard() -> some View {
        padding(10)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
    // Reserve space for the overlay scroller only when the list overflows.
    private let maximumHeight: CGFloat = 500
    private var scrollerGutter: CGFloat { contentHeight > maximumHeight ? 20 : 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    #if DEBUG
                    .background(MenuBarScrollContentProbe())
                    #endif
                    .padding(.trailing, scrollerGutter)
                    .padding(.vertical, 2)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: MenuBarContentHeightKey.self, value: geometry.size.height)
                    })
            }
            .frame(height: min(maximumHeight, max(1, contentHeight)))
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
