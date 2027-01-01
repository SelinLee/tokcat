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
                if !recent.isEmpty {
                    MenuBarDisclosure {
                        AgentSessionList(sessions: recent, markRead: model.markCardRead, tasks: monitor.tasks)
                            .padding(.top, 6)
                    } label: {
                        Text("最近结束 · \(recent.count)")
                    }.font(.caption)
                }
                if showsAnySystemMetric { systemMetricsGrid }
                if let usage = visibleCodexUsage {
                    codexUsageBlock(usage)
                }
                if let message = model.usageWriteError {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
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
            // The lowercase wordmark carries more ink below its geometric center.
            Text("tokcat").font(.headline).fixedSize().offset(y: -1)
            activityChip(summary.label.isEmpty ? fallback : summary.label, color: activityColor(summary.mode, now: now))
            Spacer(minLength: 8)
            if model.settings.showTokenSummary, visibleCodexUsage == nil {
                totalOutputRate
            }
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
                    .menuBadge(Color.accentColor.opacity(0.1))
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

    private func activityColor(_ mode: MenuBarAgentMode, now: Date) -> Color {
        switch mode {
        case .sleeping: return .secondary
        case .working: return SessionPresentation.menuDotColor(.running)
        case .completed: return SessionPresentation.menuDotColor(.completed)
        case .waiting: return SessionPresentation.menuDotColor(.waitingForInput)
        case .failed: return SessionPresentation.menuDotColor(.failed)
        case .unknown:
            return live.agentSessions.contains { $0.displayState(at: now) == .stalled } ? .red : .secondary
        }
    }

    private func activityChip(_ activityLabel: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(activityLabel)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.primary)
                .monospacedDigit()
        }
        .menuBadge(color.opacity(0.12))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("状态")
        .accessibilityValue(activityLabel)
    }

    // MARK: - Aggregate output and Codex quota

    private var visibleCodexUsage: CodexUsageSnapshot? {
        model.settings.showCodexUsageSummary ? live.codexUsage : nil
    }

    private var totalOutputRate: some View {
        HStack(spacing: 5) {
            Text("总输出").foregroundStyle(.secondary)
            Text(MetricsFormatting.tokenRateLine(live.tokensPerSecond))
                .fontWeight(.semibold).monospacedDigit()
        }
        .font(.caption)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
        .help("所有已启用 Agent 的总输出速率")
    }

    /// Mirrors the Codex usage readout: remaining percent per window plus the
    /// reset countdown. Falls back to the last error instead of showing 0%.
    private func codexUsageBlock(_ usage: CodexUsageSnapshot) -> some View {
        let record = CodexUsageFormatting.localRecordLine(usage)
        let status = model.isCodexClientRunning ? record : record + " · 客户端已关闭，暂停更新"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Codex 剩余额度")
                    .font(.caption.weight(.semibold))
                    .fixedSize()
                    .help(status)
                    .accessibilityHint(status)

                if let plan = usage.planType, !plan.isEmpty {
                    Text(plan.uppercased())
                        .lineLimit(1)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                }

                if !model.settings.showTokenSummary {
                    Spacer(minLength: 0)
                    if usage.fetchedAt != nil {
                        Text(record)
                            .font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
                if !model.isCodexClientRunning {
                    Text("已暂停").font(.caption2).foregroundStyle(.secondary).fixedSize()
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
                .help("刷新 Codex 用量\n" + status)
                .accessibilityLabel("刷新 Codex 用量")

                if model.settings.showTokenSummary {
                    Spacer(minLength: 0)
                    totalOutputRate
                }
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
        .padding(MenuBarCard.inset)
        .background(MenuBarCard())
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

    // MARK: - Actions

    private var actionBar: some View {
        HStack(spacing: 6) {
            Button {
                model.applicationLauncher.show()
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .help("搜索并打开应用")
            .accessibilityLabel("应用启动器")

            Button {
                model.updateSettings { $0.showDesktopPet.toggle() }
            } label: {
                Image(systemName: model.settings.showDesktopPet ? "cat.fill" : "cat")
            }
            .help(model.settings.showDesktopPet ? "隐藏桌边挂件" : "显示桌边挂件")
            .accessibilityLabel(model.settings.showDesktopPet ? "隐藏桌边挂件" : "显示桌边挂件")

            Button {
                MainWindowController.show(model: model, tab: .tasks)
            } label: {
                Text("主界面").font(.caption.weight(.medium)).padding(.horizontal, 10)
            }
            .keyboardShortcut("o", modifiers: .command)
            .help("打开主界面")

            Button {
                MainWindowController.show(model: model, tab: .settings)
            } label: {
                Image(systemName: "gearshape")
            }
            .keyboardShortcut(",", modifiers: .command)
            .help("设置")
            .accessibilityLabel("设置")

            Spacer(minLength: 0)

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .offset(y: -0.5)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .keyboardShortcut("q", modifiers: .command)
            .help("退出 tokcat")
            .accessibilityLabel("退出 tokcat")
        }
        .font(.system(size: 12, weight: .medium))
        .buttonStyle(MenuBarActionStyle())
    }

    // MARK: - System metrics

    private var showsAnySystemMetric: Bool {
        let s = model.settings
        return s.showCPU || s.showGPU || s.showMemory || s.showNetwork || s.showThermal
    }

    private var systemMetricsGrid: some View {
        let settings = model.settings
        let metrics = live.systemMetrics
        let columnSpacing: CGFloat = 14
        return VStack(spacing: 9) {
            if settings.showCPU || settings.showGPU || settings.showMemory {
                HStack(spacing: columnSpacing) {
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
                HStack(spacing: columnSpacing) {
                    if settings.showNetwork {
                        speed("下载", symbol: "arrow.down", rate: metrics.networkInBytesPerSecond, color: MonitorTheme.token)
                        speed("上传", symbol: "arrow.up", rate: metrics.networkOutBytesPerSecond, color: MonitorTheme.accent)
                    }
                    if settings.showThermal {
                        HStack(spacing: 4) {
                            Image(systemName: "thermometer.medium")
                                .foregroundStyle(metrics.thermalState == .nominal ? Color.secondary : .orange)
                            Text("温度").foregroundStyle(.secondary)
                            Text(metrics.thermalState.displayName)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
                .font(.caption.weight(.medium).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.85)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MenuBarCard.inset)
        .background(MenuBarCard())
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
        .frame(maxWidth: .infinity, alignment: .leading)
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
}

private struct MenuBarActionStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 36, minHeight: 24)
            .background(Color.primary.opacity(configuration.isPressed ? 0.16 : hovered ? 0.1 : 0.05),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct MenuBarCard: View {
    static let inset: CGFloat = 10

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.secondary.opacity(0.08))
    }
}

private extension View {
    func menuBadge(_ color: Color) -> some View {
        fixedSize()
            .padding(.horizontal, 8)
            .frame(minHeight: 22)
            .background(color, in: Capsule())
    }
}

/// MenuBarExtra asks for the panel's intrinsic size. A ScrollView with only a
/// maximum height can report zero, leaving just the header and action bar.
/// Measure the unbounded content and give the viewport an explicit bounded height.
struct MenuBarPanelLayout<Header: View, Content: View, Footer: View>: View {
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer
    @State private var viewportHeight: CGFloat = 240
    private let maximumHeight: CGFloat = 500
    // Put the scroller in the panel margin so crossing the height limit
    // doesn't reflow every task and metric card.
    private let horizontalInset: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header.padding(.horizontal, horizontalInset)
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    #if DEBUG
                    .background(MenuBarScrollContentProbe())
                    #endif
                    .padding(.horizontal, horizontalInset)
                    .padding(.vertical, 2)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: MenuBarContentHeightKey.self, value: geometry.size.height)
                    })
            }
            .frame(height: viewportHeight)
            .onPreferenceChange(MenuBarContentHeightKey.self) { height in
                guard height.isFinite, height > 0 else { return }
                let next = min(maximumHeight, ceil(height))
                if next != viewportHeight { viewportHeight = next }
            }
            Divider().opacity(0.55).padding(.horizontal, horizontalInset)
            footer.padding(.horizontal, horizontalInset)
        }
        .padding(.vertical, 12)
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
