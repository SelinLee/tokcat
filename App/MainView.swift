import SwiftUI
import TokcatKit

/// Top-level window: left rail navigation + content pane.
///
/// Performance notes:
/// - Observes only `tabHolder` (not the whole AppModel), so menu-bar activity /
///   token-rate ticks do not rebuild this chrome every 0.4s.
/// - Visited tabs stay mounted so subsequent switches are instant; unvisited
///   tabs are created on first open.
struct MainView: View {
    let model: AppModel
    @ObservedObject var tabHolder: MainTabHolder
    @State private var mountedTabs: Set<MainTab>

    init(model: AppModel, tabHolder: MainTabHolder) {
        self.model = model
        self.tabHolder = tabHolder
        _mountedTabs = State(initialValue: [tabHolder.tab])
    }

    var body: some View {
        GeometryReader { geometry in
            layout(size: geometry.size)
        }
        .frame(minWidth: 900, idealWidth: 1180, minHeight: 620, idealHeight: 780)
        .background(MonitorTheme.windowBackground)
        .onAppear { ensureMounted(tabHolder.tab) }
        .onChange(of: tabHolder.tab) { ensureMounted($0) }
    }

    private func layout(size: CGSize) -> some View {
        HStack(spacing: 0) {
            MainSidebar(selection: $tabHolder.tab, model: tabHolder.isWindowVisible ? model : nil,
                        showsTaskCounts: size.height >= 710)
                .frame(width: MainSidebar.width(for: size.width))
                .frame(maxHeight: .infinity, alignment: .top)

            Rectangle()
                .fill(MonitorTheme.frameStroke)
                .frame(width: 1)
                .frame(maxHeight: .infinity)

            ZStack(alignment: .topLeading) {
                ForEach(MainTab.allCases) { item in
                    if mountedTabs.contains(item) {
                        tabContent(item)
                            .environment(\.isMainTabActive, tabHolder.isWindowVisible && tabHolder.tab == item)
                            .opacity(tabHolder.tab == item ? 1 : 0)
                            .allowsHitTesting(tabHolder.tab == item)
                            .accessibilityHidden(tabHolder.tab != item)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func ensureMounted(_ item: MainTab) {
        if !mountedTabs.contains(item) {
            mountedTabs.insert(item)
        }
    }

    @ViewBuilder
    private func tabContent(_ item: MainTab) -> some View {
        switch item {
        case .tasks:
            TaskDashboardView(store: model.taskMonitor, markRead: model.markSessionRead)
        case .stats:
            StatsDashboardView(model: model)
        case .network:
            NetworkDashboardView(model: model)
        case .settings:
            SettingsView(model: model, embedded: true)
        }
    }

}

enum MainTab: String, CaseIterable, Identifiable, Hashable {
    case tasks
    case stats
    case network
    case settings

    var id: String { rawValue }

    static var primaryTabs: [MainTab] {
        [.tasks, .stats, .network]
    }

    var title: String {
        switch self {
        case .tasks: return "任务总览"
        case .stats: return "用量统计"
        case .network: return "网络流量"
        case .settings: return "设置"
        }
    }

    var systemImage: String {
        switch self {
        case .tasks: return "rectangle.stack"
        case .stats: return "chart.xyaxis.line"
        case .network: return "network"
        case .settings: return "gearshape"
        }
    }
}

struct MainSidebar: View {
    @Binding var selection: MainTab
    var model: AppModel?
    var showsTaskCounts = true
    @State private var hovered: MainTab?

    static func width(for windowWidth: CGFloat) -> CGFloat {
        min(192, max(168, (windowWidth * 0.165).rounded()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brandHeader
                .padding(.horizontal, 16)
                .padding(.vertical, 22)
            Divider().padding(.horizontal, 18)
            Text("工作台")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MonitorTheme.mutedText)
                .padding(.leading, 24)
                .padding(.top, 21)
                .padding(.bottom, 10)
            VStack(spacing: 6) {
                ForEach(MainTab.primaryTabs) { item in
                    sidebarButton(item)
                }
            }
            .padding(.horizontal, 12)

            Spacer(minLength: 16)

            if let model {
                if showsTaskCounts {
                    SidebarTaskCounts(monitor: model.taskMonitor)
                        .padding(.horizontal, 14)
                    Spacer(minLength: 16)
                }
                SidebarSystemStatus(model: model)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 22)
            }
            Divider().padding(.horizontal, 18)
            sidebarButton(.settings).padding(12)
        }
        .background(MonitorTheme.panelFill.opacity(0.86))
    }

    private var brandHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "cat.fill")
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(MonitorTheme.token.gradient, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("tokcat")
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .foregroundStyle(MonitorTheme.primaryText)
                Text("多 Agent 监控")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MonitorTheme.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func sidebarButton(_ item: MainTab) -> some View {
        let selected = selection == item
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { selection = item }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 22)
                    .foregroundStyle(selected ? MonitorTheme.token : MonitorTheme.secondaryText)
                Text(item.title)
                    .font(.system(size: 15, weight: selected ? .semibold : .medium))
                    .fixedSize()
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? MonitorTheme.primaryText : MonitorTheme.secondaryText)
            .padding(.horizontal, 12)
            .frame(height: 46)
            .overlay(alignment: .trailing) {
                if selected {
                    Capsule().fill(MonitorTheme.token).frame(width: 3, height: 16).padding(.trailing, 12)
                }
            }
            .background(shape.fill(MonitorTheme.token.opacity(selected ? 0.15 : hovered == item ? 0.07 : 0)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { over in
            if over { hovered = item } else if hovered == item { hovered = nil }
        }
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SidebarTaskCounts: View {
    @ObservedObject var monitor: TaskMonitorStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let running = monitor.sessions.filter { $0.displayState(at: context.date) == .running }.count
            let pending = monitor.sessions.filter(\.needsAttention).count
            HStack(spacing: 0) {
                count("运行中", value: running, color: MonitorTheme.token)
                Divider().frame(height: 34)
                count("待处理", value: pending, color: MonitorTheme.accent)
            }
            .padding(.vertical, 13)
            .background(MonitorTheme.token.opacity(0.07), in: RoundedRectangle(cornerRadius: 13))
        }
    }

    private func count(_ title: String, value: Int, color: Color) -> some View {
        VStack(spacing: 5) {
            Text(value.formatted())
                .font(.system(size: 21, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(MonitorTheme.primaryText)
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(title).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MonitorTheme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(value.formatted())
    }
}

/// Subscribe only to system samples and settings. Menu bar animations should
/// never invalidate the navigation or the dashboard underneath it.
private struct SidebarSystemStatus: View {
    let model: AppModel
    @State private var metrics: SystemMetrics
    @State private var settings: AppSettings

    init(model: AppModel) {
        self.model = model
        _metrics = State(initialValue: model.systemMetrics)
        _settings = State(initialValue: model.settings)
    }

    var body: some View {
        let cpu = settings.showCPU || settings.showsMenuBarMetric(.cpu)
        let gpu = settings.showGPU || settings.showsMenuBarMetric(.gpu)
        let memory = settings.showMemory || settings.showsMenuBarMetric(.memory)
        let network = settings.showNetwork || settings.showsMenuBarNetwork
        VStack(spacing: 17) {
            if cpu || gpu || memory || network {
                HStack(spacing: 10) {
                    Text("本机状态").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MonitorTheme.mutedText)
                    Rectangle().fill(MonitorTheme.frameStroke).frame(height: 1)
                }
            }
            if cpu { meter("CPU", percent: metrics.cpuPercent, color: MonitorTheme.token) }
            if gpu { meter("GPU", percent: metrics.gpuPercent, color: .teal) }
            if memory { meter("内存", percent: metrics.memoryUsedPercent, color: MonitorTheme.violet) }
            if network {
                VStack(spacing: 10) {
                    speed("下载", symbol: "arrow.down", color: MonitorTheme.token, rate: metrics.networkInBytesPerSecond)
                    speed("上传", symbol: "arrow.up", color: MonitorTheme.accent, rate: metrics.networkOutBytesPerSecond)
                }
                .padding(.top, 4)
            }
        }
        .font(.system(size: 13, weight: .medium).monospacedDigit())
        .foregroundStyle(MonitorTheme.secondaryText)
        .onReceive(model.liveMetrics.$systemMetrics) { metrics = $0 }
        .onReceive(model.$settings) { settings = $0 }
    }

    private func meter(_ name: String, percent: Double, color: Color) -> some View {
        VStack(spacing: 7) {
            HStack {
                Text(name)
                Spacer()
                Text(MetricsFormatting.percent(percent)).foregroundStyle(MonitorTheme.primaryText)
            }
            GeometryReader { geometry in
                Capsule().fill(color.opacity(0.13))
                    .overlay(alignment: .leading) {
                        Capsule().fill(color).frame(width: geometry.size.width * min(1, max(0, percent / 100)))
                    }
            }
            .frame(height: 5)
        }
        .accessibilityElement(children: .combine)
    }

    private func speed(_ name: String, symbol: String, color: Color, rate: Double) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).fontWeight(.bold).foregroundStyle(color)
            Text(name)
            Spacer(minLength: 0)
            Text(TrafficFormat.rate(rate)).foregroundStyle(MonitorTheme.primaryText)
                .lineLimit(1).minimumScaleFactor(0.84)
        }
        .accessibilityElement(children: .combine)
    }
}
