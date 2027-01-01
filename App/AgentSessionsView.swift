import SwiftUI
import AppKit
import TokcatKit

extension AgentSession {
    var hasUnreadResult: Bool { state.isTerminal && unread }
}

enum SessionPresentation {
    /// System yellow washes out at menu-bar dot sizes; use a deeper gold on light surfaces.
    static let attentionColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(srgbRed: 1, green: 0.82, blue: 0.12, alpha: 1)
        }
        return NSColor(srgbRed: 0.84, green: 0.63, blue: 0, alpha: 1)
    }

    static func visibleTasks(_ sessions: [AgentSession]) -> [AgentSession] {
        sessions.filter { !$0.state.isTerminal || $0.unread }.sorted {
            // Stable identities and order within a group, independent of log update frequency.
            let left = priority($0), right = priority($1)
            return left == right ? $0.id < $1.id : left < right
        }
    }

    static func priority(_ session: AgentSession) -> Int {
        if session.state.isWaiting { return 0 }
        if session.state == .failed { return 1 }
        if session.state == .completed && session.unread { return 2 }
        return 3
    }

    static func color(_ state: AgentSessionState) -> Color {
        switch state {
        case .running: return Color(nsColor: attentionColor)
        case .completed: return .green
        case .waitingForInput, .waitingForApproval: return Color(nsColor: attentionColor)
        case .failed, .stalled: return .red
        case .unknown, .interrupted: return .secondary
        }
    }

    /// The dropdown uses static dots, so waiting needs a distinct color from running.
    static func menuDotColor(_ state: AgentSessionState) -> Color {
        state.isWaiting ? .orange : color(state)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        if total >= 3600 { return "\(total / 3600)小时\((total % 3600) / 60)分" }
        return "\(total / 60)分\(total % 60)秒"
    }
}

/// Only animate the chevron. The menu window resizes immediately, so animating
/// the list height separately would clip rows on collapse and leave a gap on open.
struct MenuBarDisclosure<Content: View, Label: View>: View {
    var horizontalInset: CGFloat = 0
    @ViewBuilder var content: () -> Content
    @ViewBuilder var label: () -> Label
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: expanded)
                        .accessibilityHidden(true)
                    label()
                }
                .frame(maxWidth: .infinity, minHeight: 25, alignment: .leading)
                .padding(.horizontal, horizontalInset)
                .contentShape(Rectangle())
                .background(Color.primary.opacity(hovered ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            #if DEBUG
            .background(MenuBarDisclosureProbe())
            #endif
            if expanded {
                content().padding(.horizontal, horizontalInset)
            }
        }
    }
}

struct AgentSessionList: View {
    let sessions: [AgentSession]
    let markRead: (AgentSession) -> Void
    var tasks: [AgentTaskRecord] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(sessions) { session in
                row(session)
            }
        }
    }

    private func row(_ session: AgentSession) -> some View {
        let key = AgentTaskRecord.key(for: session)
        let task = tasks.first { $0.id == key && $0.session.id == session.id }
        return AgentSessionRow(session: session, task: task, markRead: { markRead(session) })
    }
}

private struct AgentSessionRow: View {
    let session: AgentSession
    let task: AgentTaskRecord?
    let markRead: () -> Void
    @State private var openFailed = false

    private var openLabel: String {
        if AgentConversationLink(session) == nil { return "查看本地对话" }
        return session.isCodexWork ? "打开 Work 会话" : "打开 \(session.source.displayName) 会话"
    }

    private func showLocalConversation() {
        guard let task, AgentConversationReader.supports(session) else {
            openFailed = true
            return
        }
        ConversationWindowController.show(task: task, onRead: markRead)
    }

    private func openConversation() {
        openFailed = false
        let workspace = NSWorkspace.shared
        guard let link = AgentConversationLink(session),
              let app = workspace.urlForApplication(withBundleIdentifier: link.bundleIdentifier) else {
            showLocalConversation()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        workspace.open([link.url], withApplicationAt: app, configuration: configuration) { application, error in
            DispatchQueue.main.async {
                if error == nil, application?.bundleIdentifier == link.bundleIdentifier {
                    markRead()
                } else {
                    showLocalConversation()
                }
            }
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            let state = session.displayState(at: now)
            VStack(alignment: .leading, spacing: 3) {
                Button(action: openConversation) {
                    summary(state: state, now: now)
                        .padding(.horizontal, MenuBarCard.inset).padding(.top, 9)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(openLabel)
                .accessibilityHint(openLabel)
                .overlay(alignment: .topTrailing) {
                    if session.hasUnreadResult {
                        Button(action: markRead) {
                            Text("标为已读").font(.caption).foregroundStyle(.tint)
                                .padding(6).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).padding(.trailing, 4).padding(.top, 3.5)
                        .help("移除这条任务的菜单栏提醒")
                    }
                }
                if openFailed {
                    Text("暂时无法打开此会话，请确认客户端已安装或稍后重试。")
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, MenuBarCard.inset)
                }
                details(state: state, now: now)
                    .padding(.bottom, 5)
            }
            .background(MenuBarCard())
        }
    }

    private func summary(state: AgentSessionState, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Group {
                    if state.isTerminal && !session.unread {
                        Image(systemName: state == .failed ? "xmark.circle" : "checkmark.circle")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Image(systemName: state == .unknown || state == .interrupted || state == .stalled ? "circle" : "circle.fill")
                            .font(.system(size: 7)).foregroundStyle(SessionPresentation.menuDotColor(state))
                    }
                }
                .frame(width: 10)
                .accessibilityHidden(true)
                Text(task?.displayTitle ?? session.projectName)
                    .font(.subheadline.weight(.semibold)).lineLimit(2)
                    .help(task?.displayTitle ?? session.projectName)
                Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                if session.hasUnreadResult {
                    // Reserve space for the independent button above the card.
                    Text("标为已读").font(.caption).fixedSize().hidden()
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(spacing: 6) {
                    Text(session.source.displayName).fixedSize()
                    if task?.displayTitle != session.projectName {
                        Text("· " + session.projectName).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                Text(currentModel.map(ModelNameFormatting.shortDisplayName) ?? "模型未记录")
                    .lineLimit(1).truncationMode(.middle)
                    .layoutPriority(1)
                    .help(currentModel ?? "该会话尚未上报模型名称")
            }.font(.caption2).foregroundStyle(.secondary)
            HStack {
                Text(session.isCodexWork && state == .unknown ? "状态待确认" : state.title).font(.caption.weight(.medium))
                    .foregroundStyle(state == .stalled ? Color.red : Color.primary)
                Spacer()
                if state.isWaiting, let since = session.waitingSince {
                    Text("已等待 " + SessionPresentation.duration(now.timeIntervalSince(since)))
                } else if let elapsed = session.elapsed(at: now) {
                    Text((session.state.isTerminal ? "用时 " : "已运行 ") + SessionPresentation.duration(elapsed))
                } else { Text("本轮起点未知") }
            }.font(.caption).monospacedDigit()
            if session.isCodexWork && state == .unknown {
                Text("已发现 Work 会话，客户端暂未提供实时状态。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if session.state == .running, let lastOutput = session.outputRate?.lastOutputAt,
               now.timeIntervalSince(lastOutput) >= 60 {
                Text("已 " + SessionPresentation.duration(now.timeIntervalSince(lastOutput)) + " 未上报新输出")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func details(state: AgentSessionState, now: Date) -> some View {
        MenuBarDisclosure(horizontalInset: MenuBarCard.inset) {
            VStack(alignment: .leading, spacing: 5) {
                Text("最近活动：" + SessionPresentation.duration(now.timeIntervalSince(session.lastActivityAt)) + "前")
                if let start = session.startedAt { Text("开始：\(start.formatted(date: .omitted, time: .standard))") }
                if let end = session.endedAt { Text("结束：\(end.formatted(date: .omitted, time: .standard))") }
                Text("其中等待你：" + SessionPresentation.duration(session.waitDuration(at: now)))
                if state == .stalled {
                    Text("超过2分钟未收到新活动，红色空心点会保留到任务恢复或明确结束。可能在执行长工具、等待网络或模型响应，请打开原会话检查。")
                }
                if state == .unknown {
                    Text(session.isCodexWork
                         ? "Work 本地目录仅提供会话信息，当前没有可靠的运行状态；可打开原会话查看。"
                         : "暂无新事件，可能仍在执行长任务；尚不能判断完成或失败。")
                }
                if state == .completed { Text("表示本轮回复已结束，测试结果和任务质量请回原会话查看。") }
                Text("会话：\(session.sessionID.suffix(12))").textSelection(.enabled)
                if task != nil, AgentConversationReader.supports(session) {
                    Button("查看本地对话", action: showLocalConversation)
                        .buttonStyle(.plain).foregroundStyle(.tint)
                }
                if AgentConversationLink(session) != nil {
                    Button(openLabel, action: openConversation)
                        .buttonStyle(.plain).foregroundStyle(.tint)
                }
                if let path = session.projectPath {
                    Text(path).lineLimit(2).textSelection(.enabled)
                    Button("打开项目文件夹") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                        .buttonStyle(.borderless)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("详情").fixedSize()
                if session.state == .running && session.activitySilence(at: now) >= 30 {
                    Text("已 " + SessionPresentation.duration(session.activitySilence(at: now)) + " 无新活动")
                        .foregroundStyle(.secondary)
                        .help("最近阶段：" + (session.phase ?? "未记录") + "。日志没有更新，可能仍在思考、执行工具或等待网络。")
                } else if state == .running, let phase = session.phase {
                    Text(phase).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                    Text(session.state.isTerminal ? "输出 · 结束时" : "输出 · 近60秒")
                    Text(session.outputTokensPerSecond(at: now).map { String(format: "%.1f tok/s", $0) } ?? "— tok/s")
                        .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.primary)
                }
                .fixedSize()
                .help("按本会话最近60秒日志上报的输出 token 估算，包含推理输出，不含输入和缓存；短于60秒按已观测时长计算。用量分批更新，并非逐字实时速度。— 表示样本不足；结束后保留结束时读数。")
            }
        }.font(.caption2).foregroundStyle(.secondary)
    }

    private var currentModel: String? {
        task?.modelName.flatMap {
            let name = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        }
    }
}

struct AgentMonitoringSettings: View {
    @ObservedObject var model: AppModel
    @Binding var notifications: Bool
    @State private var installed = ClaudeSessionHooks.isInstalled()

    var body: some View {
        Section {
            Text("Codex：读取本地任务事件及桌面 Work 会话状态。Work 状态随客户端同步更新；未提供的状态显示暂无更新。授权等待仅在数据源提供明确信号时显示。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("Claude Code 详细事件（hooks）")
                Spacer()
                Button(installed ? "移除接入" : "启用接入") { model.configureClaudeMonitoring(enabled: !installed) }
            }
            Toggle("完成、失败和等待你时发送系统通知", isOn: $notifications)
            if let message = model.sessionMonitoringMessage {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("AI 任务状态") }
        footer: {
            Text("新版 Claude Code 会话注册状态自动读取，无需 hooks。可选 hooks 补充授权等待、失败和本轮结束；启用后请重开 Claude 会话。接入会备份并合并本机设置，不保存对话正文；移动 tokcat.app 后请重新启用。")
        }
        .onChange(of: model.sessionMonitoringMessage) { _ in installed = ClaudeSessionHooks.isInstalled() }
    }
}
