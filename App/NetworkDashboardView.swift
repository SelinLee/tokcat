import SwiftUI
import TokcatKit

enum TrafficFormat {
    static func amount(_ bytes: Double, compact: Bool = false) -> (number: String, unit: String) {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var value = max(0, bytes)
        var index = 0
        while value >= 1024 && index < units.count - 1 {
            index += 1
            value /= 1024
        }
        let decimals = index == 0 || value >= 100 ? 0 : value >= 10 ? 1 : 2
        return (compact ? String(format: "%.3g", value) : String(format: "%.*f", decimals, value), units[index])
    }

    static func bytes(_ value: Double) -> String {
        let amount = amount(value)
        return "\(amount.number) \(amount.unit)"
    }

    static func rate(_ value: Double) -> String { bytes(value) + "/s" }

    static func axis(_ rate: Double) -> String {
        let amount = amount(rate, compact: true)
        return "\(amount.number) \(amount.unit)/s"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) 秒" }
        return total % 60 == 0 ? "\(total / 60) 分钟" : "\(total / 60) 分 \(total % 60) 秒"
    }
}

private enum TrafficDirection: CaseIterable {
    case download, upload

    var title: String { self == .download ? "下载" : "上传" }
    var symbol: String { self == .download ? "arrow.down" : "arrow.up" }
    var color: Color { self == .download ? MonitorTheme.token : MonitorTheme.accent }
    func rate(_ sample: NetworkTrafficSample) -> Double {
        self == .download ? sample.downloadRate : sample.uploadRate
    }
}

struct NetworkDashboardView: View {
    let model: AppModel
    @Environment(\.isMainTabActive) private var active
    @State private var span = 60
    @State private var applications = true

    var body: some View {
        // MainView keeps visited tabs mounted. Drop the live subscription while
        // hidden but retain the user's time range and the shared sample buffer.
        VStack(spacing: 0) {
            HStack {
                MonitorScreenTitle(title: "网络流量", subtitle: "NETWORK", icon: "network")
                Spacer()
                Picker("网络视图", selection: $applications) {
                    Text("应用实时流量").tag(true)
                    Text("整机趋势").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 218)
            }
            .padding(.horizontal, 22)
            .padding(.top, 21)
            .frame(maxWidth: 1240)
            if active {
                if applications {
                    ApplicationTrafficView(store: model.applicationTraffic)
                } else {
                    NetworkDashboardContent(store: model.networkTraffic, span: $span)
                }
            } else {
                Color.clear
            }
        }
        .background(MonitorTheme.windowBackground)
        .onAppear { model.setNetworkDashboardVisible(active) }
        .onChange(of: active) { model.setNetworkDashboardVisible($0) }
        .onDisappear { model.setNetworkDashboardVisible(false) }
    }
}

private struct NetworkDashboardContent: View {
    @ObservedObject var store: NetworkTrafficStore
    @Binding var span: Int

    var body: some View {
        let summary = store.history.summary(last: Double(span))
        let latest = store.history.latest
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(live: latest != nil)
                    HStack(spacing: 14) {
                        speedCard(.download, latest: latest, summary: summary)
                        speedCard(.upload, latest: latest, summary: summary)
                        volumeCard(summary)
                    }
                    TrafficTrend(summary: summary, plotHeight: min(380, max(155, geometry.size.height - 555)))
                    breakdown(summary)
                    Label("汇总本机非回环接口的流量，VPN 等虚拟网卡可能重复计入。", systemImage: "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(MonitorTheme.secondaryText)
                }
                .padding(22)
                .frame(maxWidth: 1240)
                .frame(maxWidth: .infinity)
            }
        }
        .background(MonitorTheme.windowBackground)
        .foregroundStyle(MonitorTheme.primaryText)
    }

    private func header(live: Bool) -> some View {
        HStack(spacing: 15) {
            HStack(spacing: 6) {
                Circle().fill(live ? Color.green : Color.orange).frame(width: 7, height: 7)
                Text(live ? "实时更新" : "等待采样")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MonitorTheme.secondaryText)
            }
            Spacer()
            Picker("统计范围", selection: $span) {
                Text("1 分钟").tag(60)
                Text("5 分钟").tag(300)
                Text("15 分钟").tag(900)
                Text("1 小时").tag(3600)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 282)
        }
        .padding(.bottom, 4)
    }

    private func speedCard(_ direction: TrafficDirection, latest: NetworkTrafficSample?,
                           summary: NetworkTrafficHistory.Summary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            cardTitle("实时" + direction.title, symbol: direction.symbol, color: direction.color)
            HStack(alignment: .center, spacing: 8) {
                readout(latest.map(direction.rate), speed: true)
                Spacer(minLength: 0)
                TrafficPlot(summary: summary, directions: [direction], miniature: true)
                    .frame(maxWidth: 100, minHeight: 36, maxHeight: 36)
            }
        }
        .trafficPanel()
        .accessibilityElement(children: .combine)
    }

    private func volumeCard(_ summary: NetworkTrafficHistory.Summary) -> some View {
        let total = summary.received + summary.sent
        return VStack(alignment: .leading, spacing: 12) {
            cardTitle("区间总流量", symbol: "arrow.up.arrow.down", color: MonitorTheme.violet)
            HStack(spacing: 8) {
                readout(summary.duration > 0 ? total : nil, speed: false)
                Spacer(minLength: 0)
                ZStack {
                    Circle().stroke(total > 0 ? MonitorTheme.accent : MonitorTheme.frameStroke, lineWidth: 6)
                    if total > 0 {
                        Circle().trim(from: 0, to: summary.received / total)
                            .stroke(MonitorTheme.token, lineWidth: 6)
                            .rotationEffect(.degrees(-90))
                    }
                }
                .frame(width: 33, height: 33)
                .padding(.horizontal, 6)
                .accessibilityHidden(true)
            }
            .frame(height: 36)
        }
        .trafficPanel()
        .accessibilityElement(children: .combine)
    }

    private func cardTitle(_ title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
            Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(MonitorTheme.secondaryText)
        }
    }

    private func readout(_ value: Double?, speed: Bool) -> some View {
        let amount = TrafficFormat.amount(value ?? 0)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value == nil ? "—" : amount.number)
                .font(.system(size: 29, weight: .bold, design: .rounded).monospacedDigit())
            if value != nil {
                Text(amount.unit + (speed ? "/s" : ""))
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(MonitorTheme.secondaryText)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .layoutPriority(1)
    }

    private func breakdown(_ summary: NetworkTrafficHistory.Summary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("流量明细").font(.system(size: 16, weight: .semibold))
                Spacer()
                Text("已采样 " + TrafficFormat.duration(summary.duration))
                    .foregroundStyle(MonitorTheme.secondaryText)
                    .font(.callout.monospacedDigit())
            }
            Grid(horizontalSpacing: 20, verticalSpacing: 11) {
                GridRow {
                    Text("方向").gridColumnAlignment(.leading)
                    Text("传输流量").gridColumnAlignment(.trailing)
                    Text("流量占比").frame(maxWidth: .infinity, alignment: .leading)
                    Text("平均速度").gridColumnAlignment(.trailing)
                    Text("峰值速度").gridColumnAlignment(.trailing)
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(MonitorTheme.secondaryText)
                ForEach(TrafficDirection.allCases, id: \.self) { direction in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    transferRow(direction, summary: summary)
                }
            }
        }
        .trafficPanel()
    }

    private func transferRow(_ direction: TrafficDirection, summary: NetworkTrafficHistory.Summary) -> some View {
        let bytes = direction == .download ? summary.received : summary.sent
        let peak = direction == .download ? summary.peakDownload : summary.peakUpload
        let total = summary.received + summary.sent
        let ratio = total > 0 ? bytes / total : 0
        let ready = summary.duration > 0
        return GridRow {
            HStack(spacing: 7) {
                Image(systemName: direction.symbol).foregroundStyle(direction.color).fontWeight(.bold)
                Text(direction.title)
            }
            Text(ready ? TrafficFormat.bytes(bytes) : "—").frame(width: 104, alignment: .trailing)
            HStack(spacing: 10) {
                GeometryReader { geometry in
                    Capsule().fill(direction.color.opacity(0.15))
                        .overlay(alignment: .leading) {
                            Capsule().fill(direction.color).frame(width: geometry.size.width * ratio)
                        }
                }
                .frame(height: 7)
                Text(total > 0 ? String(format: "%.1f%%", ratio * 100) : "—")
                    .frame(width: 58, alignment: .trailing)
            }
            Text(ready ? TrafficFormat.rate(bytes / summary.duration) : "—").frame(width: 110, alignment: .trailing)
            Text(ready ? TrafficFormat.rate(peak) : "—").frame(width: 110, alignment: .trailing)
        }
        .font(.system(size: 13, weight: .medium).monospacedDigit())
    }
}

extension View {
    func trafficPanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return self
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(MonitorTheme.panelFill, in: shape)
            .overlay(shape.strokeBorder(MonitorTheme.frameStroke.opacity(0.7)))
    }
}

private struct TrafficTrend: View {
    let summary: NetworkTrafficHistory.Summary
    let plotHeight: CGFloat
    @State private var solo: TrafficDirection?
    @State private var hoverX: CGFloat?

    private var directions: [TrafficDirection] {
        solo.map { [$0] } ?? TrafficDirection.allCases
    }

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 18) {
                Text("网速趋势").font(.system(size: 16, weight: .semibold))
                Spacer()
                ForEach(TrafficDirection.allCases, id: \.self) { direction in
                    Button {
                        solo = solo == direction ? nil : direction
                    } label: {
                        HStack(spacing: 6) {
                            Capsule().fill(direction.color).frame(width: 16, height: 4)
                            Text(direction.title).fontWeight(.medium)
                        }
                        .opacity(directions.contains(direction) ? 1 : 0.45)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(solo == direction ? "显示全部" : "只看" + direction.title)
                    .accessibilityAddTraits(directions.contains(direction) ? .isSelected : [])
                }
            }
            chart
        }
        .trafficPanel()
    }

    private var chart: some View {
        let plot = TrafficPlot(summary: summary, directions: directions)
        let ceiling = plot.ceiling
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach((0...4).reversed(), id: \.self) { tick in
                    if tick != 4 { Spacer(minLength: 0) }
                    Text(tick == 0 ? "0" : TrafficFormat.axis(ceiling * Double(tick) / 4))
                        .frame(height: 14)
                }
            }
            .frame(width: 77, height: plotHeight + 14, alignment: .trailing)
            VStack(spacing: 12) {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    plot
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point): hoverX = point.x
                            case .ended: hoverX = nil
                            }
                        }
                        .overlay {
                            if summary.samples.isEmpty {
                                Text("正在等待第一组网速数据…")
                                    .font(.body).foregroundStyle(MonitorTheme.secondaryText)
                            } else if let hoverX, width > 0 {
                                tooltip(x: hoverX, width: width)
                            }
                        }
                }
                .frame(height: plotHeight)
                GeometryReader { geometry in
                    ForEach(0...4, id: \.self) { index in
                        let date = summary.end.addingTimeInterval(Double(index - 4) * summary.span / 4)
                        Text(date, format: .dateTime.hour().minute().second())
                            .frame(width: 88, alignment: index == 0 ? .leading : index == 4 ? .trailing : .center)
                            .position(x: min(geometry.size.width - 44, max(44, geometry.size.width * Double(index) / 4)), y: 7)
                    }
                }
                .frame(height: 14)
            }
            .padding(.top, 7)
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(MonitorTheme.secondaryText)
    }

    @ViewBuilder
    private func tooltip(x: CGFloat, width: CGFloat) -> some View {
        let fraction = Double(x / width)
        let target = summary.end.addingTimeInterval((fraction - 1) * summary.span)
        if let sample = summary.samples.first(where: { $0.end >= target }),
           sample.start.timeIntervalSince(target) < 0.05 {
            let position = width * CGFloat(1 + sample.end.timeIntervalSince(summary.end) / summary.span)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(MonitorTheme.secondaryText.opacity(0.35))
                    .frame(width: 1, height: plotHeight)
                    .offset(x: position)
                VStack(alignment: .leading, spacing: 7) {
                    Text(sample.end, format: .dateTime.hour().minute().second()).fontWeight(.semibold)
                    ForEach(directions, id: \.self) { direction in
                        HStack {
                            Circle().fill(direction.color).frame(width: 7, height: 7)
                            Text(direction.title)
                            Spacer()
                            Text(TrafficFormat.rate(direction.rate(sample))).fontWeight(.semibold)
                        }
                    }
                }
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(MonitorTheme.primaryText)
                .padding(12)
                .frame(width: 174)
                .background(MonitorTheme.panelFill, in: RoundedRectangle(cornerRadius: 10))
                .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                .offset(x: position + 188 < width ? position + 10 : position - 184, y: 4)
            }
            .frame(width: width, height: plotHeight, alignment: .topLeading)
            .allowsHitTesting(false)
        }
    }
}

/// Draw one path per series rather than mounting thousands of SwiftUI marks
/// at the 0.5 s sampling interval. Leave holes for sleep and paused monitoring.
private struct TrafficPlot: View {
    let summary: NetworkTrafficHistory.Summary
    let directions: [TrafficDirection]
    var miniature = false

    var ceiling: Double {
        let peak = directions.map { $0 == .download ? summary.peakDownload : summary.peakUpload }.max() ?? 0
        guard peak > 0 else { return 1024 }
        let unit = pow(1024, floor(log(peak) / log(1024)))
        let target = peak * 1.03 / 4
        let step = pow(10, floor(log10(target / unit))) * unit
        let factor = [1.0, 1.25, 1.5, 2, 2.5, 3, 4, 5, 6, 8].first { $0 * step >= target } ?? 10
        return max(4, factor * step * 4)
    }

    var body: some View {
        let limit = ceiling
        return Canvas { context, size in
            if !miniature {
                for index in 0...4 {
                    let y = size.height * CGFloat(index) / 4
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y))
                    line.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(line, with: .color(MonitorTheme.frameStroke),
                                   style: StrokeStyle(lineWidth: 0.8, dash: index == 4 ? [] : [4, 4]))
                }
            }
            for direction in directions {
                draw(direction, in: &context, size: size, limit: limit)
            }
        }
        .accessibilityHidden(true)
    }

    private func draw(_ direction: TrafficDirection, in context: inout GraphicsContext,
                      size: CGSize, limit: Double) {
        func x(_ date: Date) -> CGFloat {
            max(0, 1 + date.timeIntervalSince(summary.end) / summary.span) * size.width
        }
        var stroke = Path()
        var fill = Path()
        var previous = Date.distantPast
        var lastPoint: CGPoint?
        for sample in summary.samples {
            let y = size.height * (1 - direction.rate(sample) / limit)
            let point = CGPoint(x: x(sample.end), y: y)
            if sample.start.timeIntervalSince(previous) > 0.1 {
                if let lastPoint {
                    fill.addLine(to: CGPoint(x: lastPoint.x, y: size.height))
                    fill.closeSubpath()
                }
                let start = x(sample.start)
                stroke.move(to: CGPoint(x: start, y: y))
                fill.move(to: CGPoint(x: start, y: size.height))
                fill.addLine(to: CGPoint(x: start, y: y))
            }
            stroke.addLine(to: point)
            fill.addLine(to: point)
            previous = sample.end
            lastPoint = point
        }
        guard let lastPoint else { return }
        fill.addLine(to: CGPoint(x: lastPoint.x, y: size.height))
        fill.closeSubpath()
        let color = direction.color
        let gradient = Gradient(colors: [color.opacity(0.27), color.opacity(0.025)])
        context.fill(fill, with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        context.stroke(stroke, with: .color(color),
                       style: StrokeStyle(lineWidth: miniature ? 1.6 : 2.2, lineCap: .round, lineJoin: .round))
        if !miniature {
            context.fill(Path(ellipseIn: CGRect(x: lastPoint.x - 3.5, y: lastPoint.y - 3.5, width: 7, height: 7)),
                         with: .color(color))
        }
    }
}
