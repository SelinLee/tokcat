import SwiftUI
import TokcatKit

extension SettingsView {
    var menuBarTab: some View {
        ScrollView {
            VStack(spacing: 16) {
                MenuBarPreview(model: model)

                HStack(alignment: .top, spacing: 16) {
                    displayOptions
                    sizeAndPosition
                }
                .fixedSize(horizontal: false, vertical: true)

                metricLayout

                HStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        sectionTitle("刷新间隔", icon: "arrow.clockwise")
                        Text("单独控制菜单栏的采样频率，间隔越长越省电。")
                            .font(.callout)
                            .foregroundStyle(MonitorTheme.secondaryText)
                    }
                    Spacer(minLength: 0)
                    slider(
                        "刷新间隔", value: binding(\.menuBarRefreshIntervalSeconds),
                        range: AppSettings.menuBarRefreshRange, step: 0.5,
                        formatted: String(format: "%.1f 秒", settings.clampedMenuBarRefreshIntervalSeconds)
                    )
                    .frame(maxWidth: 380)
                    .help("默认 1 秒。网速采用指数滑动平均，独立于通用刷新间隔。")
                }
                .settingsPanel()
            }
            .frame(maxWidth: 1040)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(MonitorTheme.primaryText)
    }

    private var displayOptions: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("显示内容", icon: "eye")
            HStack(spacing: 6) {
                Text("AI 任务状态点")
                StatusDotHelp()
                Spacer()
                Toggle("AI 任务状态点", isOn: binding(\.compactAIMenuBar)).labelsHidden()
            }
            HStack(spacing: 14) {
                statusDot("运行中", .yellow)
                statusDot("等待", .orange)
                statusDot("已完成", .green)
                statusDot("失败", .red)
            }
            .padding(.top, -8)
            Divider()
            HStack {
                Text("菜单栏图标")
                Spacer()
                if settings.menuBarShowCatIcon {
                    IconStyleButton(selection: binding(\.menuBarIconStyle))
                }
                Toggle("菜单栏图标", isOn: binding(\.menuBarShowCatIcon)).labelsHidden()
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .settingsPanel()
    }

    private func statusDot(_ label: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.callout).foregroundStyle(MonitorTheme.secondaryText)
        }
    }

    private var sizeAndPosition: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("大小与位置", icon: "slider.horizontal.3")
            sliderRow(
                "文字缩放", value: binding(\.menuBarTextScale),
                range: AppSettings.textScaleRange, step: 0.05,
                formatted: String(format: "%.0f%%", settings.clampedTextScale * 100)
            )
            .help("菜单栏指标的文字大小，默认 140%。")
            sliderRow(
                "垂直偏移", value: binding(\.menuBarVerticalOffset),
                range: AppSettings.verticalOffsetRange, step: 0.5,
                formatted: String(format: "%+.1f pt", settings.clampedVerticalOffset)
            )
            .help("正值上移，负值下移，默认 −2.5 pt。")
            if settings.menuBarShowCatIcon {
                sliderRow(
                    "图标缩放", value: binding(\.menuBarCatIconScale),
                    range: AppSettings.catIconScaleRange, step: 0.05,
                    formatted: String(format: "%.0f%%", settings.clampedCatIconScale * 100)
                )
                .help("默认图标大小为 50%。")
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .settingsPanel()
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                           step: Double, formatted: String) -> some View {
        HStack(spacing: 16) {
            Text(title).fixedSize()
            slider(title, value: value, range: range, step: step, formatted: formatted)
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                        step: Double, formatted: String) -> some View {
        HStack(spacing: 12) {
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(formatted)
            Text(formatted)
                .font(.system(.callout, design: .rounded).weight(.semibold).monospacedDigit())
                .frame(width: 64, height: 26)
                .background(MonitorTheme.token.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    private var metricLayout: some View {
        let columns = binding(\.menuBarMetricColumns)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                sectionTitle("指标布局", icon: "rectangle.split.2x2")
                Spacer()
                Button {
                    columns.wrappedValue = AppSettings.defaultMenuBarMetricColumns
                } label: {
                    Label("恢复默认布局", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.borderless)
                .disabled(settings.menuBarMetricColumns == AppSettings.defaultMenuBarMetricColumns)
                Button {
                    columns.wrappedValue.append(.init())
                } label: {
                    Label("添加一列", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }

            if settings.menuBarMetricColumns.isEmpty {
                Text("暂无指标，点击「添加一列」选择要显示的内容。")
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .foregroundStyle(MonitorTheme.secondaryText)
            } else {
                Grid(horizontalSpacing: 20, verticalSpacing: 12) {
                    GridRow {
                        Text("列序")
                        Text("上排").frame(maxWidth: .infinity, alignment: .leading)
                        Text("下排").frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(width: 24, height: 1)
                    }
                    .font(.callout.weight(.medium))
                    .foregroundStyle(MonitorTheme.secondaryText)
                    ForEach(settings.menuBarMetricColumns.indices, id: \.self) { index in
                        Divider().gridCellUnsizedAxes(.horizontal)
                        GridRow {
                            Text("第 \(index + 1) 列").monospacedDigit().fixedSize()
                            metricPicker("上排", column: index, row: \.top)
                            metricPicker("下排", column: index, row: \.bottom)
                            Button {
                                guard columns.wrappedValue.indices.contains(index) else { return }
                                columns.wrappedValue.remove(at: index)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .font(.system(size: 15))
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(MonitorTheme.secondaryText)
                            .accessibilityLabel("移除第 \(index + 1) 列")
                            .help("移除此列")
                        }
                    }
                }
            }
            Text("各列从左到右显示，上下排可独立选择或留空。Codex 限额取自最近一次本地记录。")
                .font(.callout)
                .foregroundStyle(MonitorTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .settingsPanel()
    }

    private func metricPicker(
        _ title: String, column index: Int,
        row: WritableKeyPath<MenuBarMetricColumn, MenuBarMetric?>
    ) -> some View {
        let columns = binding(\.menuBarMetricColumns)
        return Picker("第 \(index + 1) 列\(title)", selection: Binding<MenuBarMetric?>(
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
        .labelsHidden()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(MonitorTheme.token)
            Text(title).accessibilityAddTraits(.isHeader)
        }
        .font(.system(size: 15, weight: .semibold))
    }
}

private extension View {
    func settingsPanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return self
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(MonitorTheme.panelFill, in: shape)
            .overlay(shape.strokeBorder(MonitorTheme.frameStroke.opacity(0.7)))
    }
}

private struct StatusDotHelp: View {
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "info.circle").foregroundStyle(MonitorTheme.secondaryText)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("任务状态点说明")
        .popover(isPresented: $showing) {
            Text("每个任务对应一个状态点，显示在指标右侧。运行时黄点呼吸，等待回答或授权时黄红交替。查看对应会话 3 秒后，完成或失败提醒自动消失。每列最多 3 个点，最多显示 6 个，其余显示 +N。")
                .lineSpacing(4)
                .frame(width: 260)
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
        }
    }
}

private struct IconStyleButton: View {
    @Binding var selection: MenuBarIconStyle
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 5) {
                Image(nsImage: MenuBarIconLibrary.templateImage(style: selection, pointSize: 14))
                Text(selection.displayName)
                Image(systemName: "chevron.down").font(.caption)
            }
        }
        .help("选择菜单栏图标")
        .popover(isPresented: $showing) {
            MenuBarIconStylePicker(selection: $selection)
                .frame(width: 450)
                .padding(16)
                .onChange(of: selection) { _ in showing = false }
        }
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

private struct MenuBarPreview: View {
    let model: AppModel
    @Environment(\.isMainTabActive) private var active

    var body: some View {
        HStack(spacing: 16) {
            Label("实时预览", systemImage: "menubar.rectangle")
                .font(.system(size: 15, weight: .semibold))
                .fixedSize()
            Spacer(minLength: 0)
            HStack(spacing: 14) {
                if active {
                    ViewThatFits(in: .horizontal) {
                        MenuBarLabelView(model: model).fixedSize()
                        ScrollView(.horizontal) {
                            MenuBarLabelView(model: model)
                        }
                        .frame(height: 40)
                    }
                }
                Divider().frame(height: 18)
                HStack(spacing: 12) {
                    Image(systemName: "battery.100")
                    Image(systemName: "wifi")
                    Text(Date.now, style: .time).monospacedDigit()
                }
                .fixedSize()
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 18)
            .frame(height: 48)
            .background(MonitorTheme.panelFill.opacity(0.88), in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.08), radius: 6, y: 3)
        }
        .padding(.horizontal, 22)
        .frame(height: 98)
        .background {
            ZStack {
                LinearGradient(colors: [MonitorTheme.token.opacity(0.23), MonitorTheme.accent.opacity(0.23),
                                        MonitorTheme.token.opacity(0.32)], startPoint: .leading, endPoint: .trailing)
                Canvas { context, size in
                    let w = size.width, h = size.height
                    for i in 0..<3 {
                        let y = h * (0.62 + CGFloat(i) * 0.16)
                        var ridge = Path()
                        ridge.move(to: CGPoint(x: 0, y: y))
                        ridge.addCurve(to: CGPoint(x: w, y: y - 16),
                                       control1: CGPoint(x: w * 0.32, y: y + 62),
                                       control2: CGPoint(x: w * (0.4 + CGFloat(i) * 0.2), y: y - 115))
                        ridge.addLine(to: CGPoint(x: w, y: h))
                        ridge.addLine(to: CGPoint(x: 0, y: h))
                        ridge.closeSubpath()
                        context.fill(ridge, with: .color(MonitorTheme.token.opacity(0.15 + Double(i) * 0.11)))
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
