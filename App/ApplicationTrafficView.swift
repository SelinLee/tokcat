import AppKit
import SwiftUI
import TokcatKit

struct ApplicationTrafficView: View {
    @ObservedObject var store: ApplicationTrafficStore
    @State private var scope = ApplicationTrafficStore.Scope.external
    @State private var filter = ApplicationTraffic.Filter.combined

    var body: some View {
        let snapshot = store.snapshot
        let ranking = snapshot?.ranking(filter) ?? []
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                speedCard("实时下载", symbol: "arrow.down", color: MonitorTheme.token, speed: snapshot?.download)
                speedCard("实时上传", symbol: "arrow.up", color: MonitorTheme.accent, speed: snapshot?.upload)
                leaderCard(ranking.first)
            }
            VStack(spacing: 0) {
                controls
                columns
                if store.failed {
                    empty("无法读取应用流量", symbol: "exclamationmark.triangle", retry: true)
                } else if snapshot == nil {
                    empty("正在采集第一秒的应用流量…", symbol: "waveform.path.ecg")
                } else if ranking.isEmpty {
                    empty("这一秒暂无\(filter == .download ? "下载" : filter == .upload ? "上传" : "")流量", symbol: "network")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(ranking.enumerated()), id: \.element.row.id) { index, entry in
                                if index > 0 { Divider().opacity(0.7) }
                                applicationRow(entry.row, rank: index + 1, share: entry.share)
                            }
                        }
                    }
                }
            }
            .trafficPanel()
            Label(scope == .external
                  ? "占比按本秒可识别的 TCP / UDP 流量计算。使用代理时，外部流量可能记在代理进程名下。"
                  : "仅统计本机回环通信，包含本机代理。收发两端会分别计入，不代表实际外网用量。",
                  systemImage: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(MonitorTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(MonitorTheme.primaryText)
        .padding(22)
        .frame(maxWidth: 1240)
        .onAppear { store.start(scope) }
        .onChange(of: scope) { store.start($0) }
        .onDisappear { store.stop() }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Text("应用排行").font(.system(size: 16, weight: .semibold))
            if store.snapshot != nil {
                HStack(spacing: 5) {
                    Circle().fill(.green).frame(width: 7, height: 7)
                    Text("每秒更新").font(.callout).foregroundStyle(MonitorTheme.secondaryText)
                }
            }
            Spacer(minLength: 0)
            Picker("流量来源", selection: $scope) {
                ForEach(ApplicationTrafficStore.Scope.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .frame(width: 112)
            .labelsHidden()
            Divider().frame(height: 18)
            Picker("占比与排序", selection: $filter) {
                Text("合计").tag(ApplicationTraffic.Filter.combined)
                Text("下载").tag(ApplicationTraffic.Filter.download)
                Text("上传").tag(ApplicationTraffic.Filter.upload)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 188)
        }
        .padding(.bottom, 16)
    }

    private func speedCard(_ title: String, symbol: String, color: Color, speed: Double?) -> some View {
        let amount = TrafficFormat.amount(speed ?? 0)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(color)
                    .frame(width: 27, height: 27)
                    .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(MonitorTheme.secondaryText)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(speed == nil ? "—" : amount.number)
                    .font(.system(size: 29, weight: .bold, design: .rounded).monospacedDigit())
                if speed != nil {
                    Text(amount.unit + "/s")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(MonitorTheme.secondaryText)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(height: 35)
        }
        .trafficPanel()
        .accessibilityElement(children: .combine)
    }

    private func leaderCard(_ leader: (row: ApplicationTraffic.Row, share: Double)?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: "chart.pie.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(MonitorTheme.violet)
                    .frame(width: 27, height: 27)
                    .background(MonitorTheme.violet.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                Text(filter == .combined ? "占比最高" : filter == .download ? "下载占比最高" : "上传占比最高")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(MonitorTheme.secondaryText)
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                if let leader {
                    Text(percent(leader.share))
                        .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                        .fixedSize()
                }
            }
            HStack(spacing: 8) {
                if let leader {
                    TrafficAppIcon(row: leader.row)
                    Text(leader.row.name).lineLimit(1).minimumScaleFactor(0.85)
                        .truncationMode(.middle).help(leader.row.name)
                } else {
                    Text("—")
                }
            }
            .font(.system(size: 17, weight: .semibold))
            .frame(height: 35)
        }
        .trafficPanel()
        .accessibilityElement(children: .combine)
    }

    private var columns: some View {
        HStack(spacing: 16) {
            Text("应用 / 进程").frame(maxWidth: .infinity, alignment: .leading)
            speedHeader("下载速度", icon: "arrow.down", color: MonitorTheme.token)
            speedHeader("上传速度", icon: "arrow.up", color: MonitorTheme.accent)
            Text(filter == .combined ? "流量占比" : filter == .download ? "下载占比" : "上传占比")
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(MonitorTheme.secondaryText)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(MonitorTheme.mutedText.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    private func speedHeader(_ title: String, icon: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).fontWeight(.bold).foregroundStyle(color)
            Text(title)
        }
        .frame(width: 102, alignment: .trailing)
    }

    private func applicationRow(_ row: ApplicationTraffic.Row, rank: Int, share: Double) -> some View {
        HStack(spacing: 16) {
            HStack(spacing: 9) {
                Text("\(rank)").foregroundStyle(MonitorTheme.mutedText).frame(width: 20)
                TrafficAppIcon(row: row)
                Text(row.name).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("\(row.name) · \(row.processes) 个活跃进程")
            Text(TrafficFormat.rate(row.download)).frame(width: 102, alignment: .trailing)
            Text(TrafficFormat.rate(row.upload)).frame(width: 102, alignment: .trailing)
            HStack(spacing: 8) {
                GeometryReader { geometry in
                    let width = geometry.size.width * share
                    let download = filter == .combined ? row.download / (row.download + row.upload) : filter == .download ? 1.0 : 0.0
                    ZStack(alignment: .leading) {
                        Capsule().fill(MonitorTheme.mutedText.opacity(0.12))
                        HStack(spacing: 0) {
                            MonitorTheme.token.frame(width: width * download)
                            MonitorTheme.accent.frame(width: width * (1 - download))
                        }
                        .clipShape(Capsule())
                    }
                }
                .frame(height: 9)
                Text(percent(share)).fontWeight(.semibold).frame(width: 64, alignment: .trailing)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 10)
        .frame(height: 50)
        .font(.system(size: 13, weight: .medium).monospacedDigit())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.name)，下载 \(TrafficFormat.rate(row.download))，上传 \(TrafficFormat.rate(row.upload))，占比 \(percent(share))")
    }

    private func percent(_ fraction: Double) -> String {
        fraction < 0.0005 ? "<0.1%" : String(format: "%.1f%%", fraction * 100)
    }

    private func empty(_ title: String, symbol: String, retry: Bool = false) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 26))
            Text(title)
            if retry { Button("重试") { store.start(scope) } }
        }
        .foregroundStyle(MonitorTheme.secondaryText)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TrafficAppIcon: View {
    let row: ApplicationTraffic.Row
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon).resizable()
            } else {
                Image(systemName: "gearshape.2.fill")
                    .foregroundStyle(MonitorTheme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(MonitorTheme.mutedText.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
        .task(id: row.bundlePath) {
            icon = row.bundlePath.map { NSWorkspace.shared.icon(forFile: $0) }
        }
    }
}
