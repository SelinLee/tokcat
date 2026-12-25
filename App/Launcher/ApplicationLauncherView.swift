import AppKit
import SwiftUI
import TokcatKit

struct ApplicationLauncherView: View {
    @ObservedObject var controller: ApplicationLauncherController
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var isCyber: Bool { controller.skin.usesCyberAppearance }
    private var styled: Bool { isCyber || controller.palette != .original }
    private var cyberStyle: LauncherCyberStyle {
        LauncherCyberStyle(lightBackdrop: (reduceTransparency ? nil : controller.cyberBackdropIsLight) ?? (colorScheme == .light),
                           palette: controller.palette)
    }
    private var accent: Color { styled ? cyberStyle.accent : MonitorTheme.accent }
    private var secondaryText: Color { styled ? cyberStyle.secondaryText : MonitorTheme.secondaryText }

    var body: some View {
        let arc = controller.showsWheel
        ZStack {
            if arc {
                LauncherRadialView(controller: controller, style: cyberStyle)
            } else {
                linearContent
            }
        }
        // Keep one native field and field editor mounted across both layouts.
        // Replacing either would commit marked text or discard the selection.
        .overlay(alignment: arc ? .center : .top) {
            inputBar
                .frame(width: arc ? 166 * controller.radialScale : LauncherLayout.width)
                .offset(y: arc ? LauncherRadialLayout.inputCenter.y * controller.radialScale : controller.backdropMargins.height)
                .allowsHitTesting(!arc)
        }
    }

    private var inputBar: some View {
        let arc = controller.showsWheel
        return HStack(spacing: LauncherLayout.inputSpacing) {
            if !arc {
                Image(systemName: isCyber ? "waveform" : "magnifyingglass")
                    .font(.system(size: 20, weight: isCyber ? .semibold : .regular))
                    .foregroundStyle(accent)
                    .shadow(color: isCyber ? accent.opacity(0.7) : .clear, radius: 5)
                    .frame(width: LauncherLayout.inputIconWidth, height: 30)
                    .overlay { if !controller.isRadialList { LauncherDragRegion() } }
                    .help(controller.isRadialList ? "按住 ⌘ 暂时固定横排" : "拖动以移动运行框")
            }
            LauncherSearchField(controller: controller, query: controller.query, cyberStyle: styled ? cyberStyle : nil, compact: arc)
                .frame(height: controller.radialList?.textHeight ?? 30)
            if controller.isRadialList {
                Button(action: controller.toggleRadialList) {
                    HStack(spacing: 5) {
                        Image(systemName: "circle.dotted")
                        Text("轮盘")
                        Text("Tab").font(.system(size: 10, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 4).padding(.vertical, 2)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(accent.opacity(0.45)))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(accent).fixedSize()
                    .padding(.vertical, 6).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .frame(width: LauncherLayout.wheelButtonWidth)
                    .accessibilityLabel("切回轮盘").help("切回轮盘 (Tab)")
            } else if controller.skin == .cyber {
                Text("ESC")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(1.5)
                    .foregroundStyle(cyberStyle.secondaryAccent)
                    .opacity(controller.hasQuery ? 0 : 1)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, arc ? 0 : LauncherLayout.horizontalPadding)
        .frame(height: controller.inputHeight)
        .background {
            if controller.isRadialList {
                listBox(accent, selected: controller.radialInputSelected)
                    .padding(.horizontal, LauncherLayout.listBoxInset).padding(.vertical, LauncherLayout.listHeaderInset)
            }
            if !arc && !controller.isRadialList { LauncherDragRegion() }
        }
        .overlay(alignment: .topLeading) {
            if controller.skin == .cyber {
                Text("TOKCAT // LINK")
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .tracking(1.6)
                    .foregroundStyle(cyberStyle.secondaryAccent)
                    .padding(.leading, LauncherLayout.horizontalPadding + 34)
                    .padding(.top, 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if !arc && isCyber && !controller.hasQuery { cyberSignalLine.offset(y: -4) }
        }
    }

    private var linearContent: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: controller.inputHeight)
            if controller.radialList?.hasQuery ?? controller.hasQuery {
                if controller.isRadialList { Color.clear.frame(height: 1) }
                else if isCyber { cyberSignalLine.frame(height: 1) }
                else { Rectangle().fill(MonitorTheme.frameStroke).frame(height: 1) }

                if let layout = controller.radialList {
                    radialList(layout)
                } else if let search = controller.taskSearch {
                    if controller.taskResults.isEmpty {
                        Text(search.pendingOnly ? "暂无匹配的待处理任务" : "没有匹配的本机任务")
                            .font(.callout).foregroundStyle(secondaryText)
                            .frame(maxWidth: .infinity).frame(height: LauncherLayout.actionHeight)
                    }
                    ForEach(Array(controller.taskResults.enumerated()), id: \.element.id) { index, task in
                        actionRow(icon: task.session.needsAttention ? "tray.full" : "bubble.left",
                                  title: task.displayTitle,
                                  detail: [task.session.source.displayName, task.session.projectName, task.statusTitle].joined(separator: " · "),
                                  selected: index == controller.selectedIndex) { controller.openTask(task) }
                    }
                } else if let url = controller.fileURL {
                    ForEach(Array(controller.fileActions.enumerated()), id: \.element) { index, action in
                        actionRow(icon: action.symbol, title: action.title, detail: url.path,
                                  selected: index == controller.selectedIndex) {
                            controller.performFileAction(action, at: url)
                        }
                    }
                } else if controller.isSettingsMode {
                    actionRow(icon: "gearshape", title: "打开 tokcat 设置", detail: "快捷键、菜单栏、桌边挂件等设置") {
                        controller.openSettings()
                    }
                } else if controller.isTranslationMode {
                    translationContent
                } else if let request = controller.skydiveRequest {
                    actionRow(icon: "sparkles", title: request.title,
                              detail: request.instruction.isEmpty ? "在 sky 后加空格和指令，可直接发送" : request.instruction) {
                        controller.executeSkydive()
                    }
                } else if let command = controller.customCommand {
                    actionRow(icon: command.action == .emptyTrash ? "trash" : command.action == .quitApplications ? "power" : "terminal",
                              title: command.displayName,
                              detail: command.action == .terminal ? command.script : command.action.title) {
                        controller.executeCustomCommand(command)
                    }
                } else if let request = controller.webRequest {
                    actionRow(icon: "globe", title: request.title, detail: request.detail) {
                        controller.openWebRequest(request)
                    }
                } else if let calculation = controller.calculation {
                    calculatorRow(calculation)
                } else if controller.isTerminalMode {
                    actionRow(icon: "terminal", title: "在「终端」中执行", detail: terminalPreviewText) {
                        controller.executeTerminalCommand()
                    }
                    .disabled(controller.terminalCommand?.isEmpty != false)
                    .accessibilityLabel("打开终端并执行命令")
                } else if let request = controller.suggestedSearch {
                    actionRow(icon: "magnifyingglass", title: request.title, detail: request.detail) {
                        controller.openWebRequest(request)
                    }
                } else if controller.results.isEmpty {
                    VStack(spacing: 3) {
                        Text(controller.isIndexing ? "正在查找已安装的应用…" : "没有找到应用")
                            .font(.system(size: 14, weight: .medium))
                        Text(controller.isIndexing ? "可以先输入应用名称" : "可在「设置 → 网站」添加或启用搜索引擎")
                            .font(.system(size: 11))
                            .foregroundStyle(secondaryText)
                    }
                    .frame(maxWidth: .infinity).frame(height: LauncherLayout.actionHeight)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(controller.results.enumerated()), id: \.element.id) { offset, app in
                            resultRow(app, selected: offset == controller.selectedIndex)
                        }
                    }
                    .padding(LauncherLayout.listInset)
                }

                Rectangle().fill(styled ? accent.opacity(0.12) : MonitorTheme.frameStroke)
                    .frame(height: 1).padding(.horizontal, isCyber ? LauncherLayout.horizontalPadding : 0)
                HStack(spacing: 4) {
                    if let error = controller.launchError {
                        Text(error).foregroundStyle(styled ? cyberStyle.secondaryAccent : .red).help(error)
                    } else {
                        Text(isCyber ? "TOKCAT" : "tokcat").fontWeight(.semibold)
                            .fontDesign(isCyber ? .monospaced : .default)
                            .tracking(isCyber ? 1.6 : 0)
                            .foregroundStyle(isCyber ? accent : secondaryText)
                        Spacer()
                        if controller.isRadialList {
                            Text(controller.radialIsFollowing ? "按住 ⌘ 固定" : "松开 ⌘ 继续跟随")
                                .padding(.trailing, 6)
                        }
                        if let list = controller.radialList, list.items.count > list.visibleRows {
                            Text("\(list.items.count) 项").monospacedDigit().padding(.trailing, 6)
                        }
                        if controller.isBrowsingHistory && (!controller.isRadialList || controller.radialInputSelected) {
                            Text("↑ ↓ 历史")
                        } else if let list = controller.radialList {
                            if list.items.count > 1 { Text("↑ ↓ 选择") }
                        } else if controller.taskResults.count > 1 || controller.fileActions.count > 1 ||
                                    !controller.translationRequests.isEmpty || !controller.results.isEmpty {
                            Text("↑ ↓ 选择")
                        }
                        Text(footerAction)
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(secondaryText)
                .lineLimit(1)
                .padding(.horizontal, LauncherLayout.horizontalPadding)
                .frame(height: LauncherLayout.footerHeight)
            }
        }
        .frame(width: LauncherLayout.width, height: controller.panelHeight)
        .foregroundStyle(styled ? cyberStyle.primaryText : MonitorTheme.primaryText)
        .background {
            if !isCyber || reduceTransparency {
                let shape = RoundedRectangle(cornerRadius: LauncherLayout.cornerRadius, style: .continuous)
                if let film = cyberStyle.film {
                    if reduceTransparency {
                        shape.fill(MonitorTheme.panelFill)
                    } else {
                        shape.fill(.ultraThinMaterial)
                    }
                    film.tint.clipShape(shape)
                } else {
                    shape.fill(MonitorTheme.panelFill)
                }
            }
        }
        .overlay {
            if !isCyber {
                RoundedRectangle(cornerRadius: LauncherLayout.cornerRadius, style: .continuous)
                    .strokeBorder(MonitorTheme.frameStroke)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, controller.backdropMargins.width)
        .padding(.vertical, controller.backdropMargins.height)
        .background {
            if isCyber && !reduceTransparency {
                LauncherContentBlur(style: cyberStyle)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var cyberInputTextWidth: CGFloat {
        let text = controller.hasQuery ? String(controller.query.prefix(120)) : LauncherSearchField.cyberPlaceholder
        let font = controller.hasQuery ? LauncherSearchField.cyberInputFont : LauncherSearchField.cyberPlaceholderFont
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    private var cyberSignalLine: some View {
        Rectangle().fill(cyberStyle.signalLine)
            .frame(height: 1 / displayScale)
            .frame(width: min(164, max(80, cyberInputTextWidth)))
            .padding(.leading, LauncherLayout.horizontalPadding + 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func selectionBackground(_ selected: Bool) -> some View {
        if selected {
            if styled {
                RoundedRectangle(cornerRadius: 5).fill(cyberStyle.selection)
                    .overlay(alignment: .leading) {
                        Capsule().fill(accent).frame(width: 2, height: 16).padding(.leading, 4)
                    }
                    .padding(.horizontal, 6)
            } else {
                RoundedRectangle(cornerRadius: 6).fill(accent.opacity(0.18))
            }
        }
    }

    private var footerAction: String {
        if let layout = controller.radialList {
            return layout.items.isEmpty ? "esc 收起" : "   ↩ 执行    esc 收起"
        }
        if controller.taskSearch != nil {
            return controller.taskResults.isEmpty ? "esc 收起" : "   ↩ 打开任务    esc 收起"
        }
        if controller.fileActions.indices.contains(controller.selectedIndex) {
            return "   ↩ \(controller.fileActions[controller.selectedIndex].title)    esc 收起"
        }
        if controller.isSettingsMode { return "   ↩ 打开设置    esc 收起" }
        if controller.isTranslationMode {
            if controller.showsDictionaryDefinition { return "   ↩ 复制释义    esc 收起" }
            return controller.translationRequests.isEmpty ? "esc 收起" : "   ↩ 网页翻译    esc 收起"
        }
        if let request = controller.skydiveRequest { return "   ↩ \(request.title)    esc 收起" }
        if controller.customCommand != nil { return "   ↩ 执行命令    esc 收起" }
        if controller.webRequest != nil { return "   ↩ 打开网页    esc 收起" }
        if controller.suggestedSearch != nil { return "   ↩ 搜索    esc 收起" }
        if controller.isCalculatorMode {
            return controller.calculation?.formattedResult == nil ? "esc 收起" : "   ↩ 复制结果    esc 收起"
        }
        if controller.isTerminalMode { return "   ↩ 执行    esc 收起" }
        return controller.results.isEmpty ? "esc 收起" : "   ↩ 打开    esc 收起"
    }

    private func radialList(_ layout: LauncherRadialListLayout) -> some View {
        let items = layout.items
        let selected = max(0, controller.selectedIndex)
        return VStack(spacing: 0) {
            if let content = layout.definition {
                dictionarySection(content)
                    .frame(height: layout.definitionHeight)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        if items.isEmpty {
                            Text(controller.radialStatus)
                                .font(.callout).foregroundStyle(secondaryText)
                                .frame(maxWidth: .infinity).frame(height: LauncherLayout.rowHeight)
                        }
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            radialRow(item, selected: index == selected).id(index)
                        }
                    }
                    .background {
                        GeometryReader { geometry in
                            let scroll = -geometry.frame(in: .named("wheelRows")).minY
                            Color.clear.onChange(of: scroll) { controller.radialListScroll = max(0, $0) }
                        }
                    }
                }
                .coordinateSpace(name: "wheelRows")
                .onAppear { proxy.scrollTo(selected) }
                .onChange(of: controller.selectedIndex) { index in proxy.scrollTo(max(0, index)) }
                .onChange(of: layout.visibleRows) { _ in
                    // AppKit applies the new clip height after this update.
                    DispatchQueue.main.async {
                        proxy.scrollTo(max(0, controller.selectedIndex), anchor: .center)
                    }
                }
                .onChange(of: controller.query) { _ in proxy.scrollTo(0) }
            }
            .padding(LauncherLayout.listInset)
            .frame(height: layout.resultsHeight)
        }
    }

    private func listBox(_ color: Color, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: LauncherLayout.listRowCorner, style: .circular)
        return shape.fill(color.opacity(selected ? 0.07 : 0.035))
            .overlay(shape.strokeBorder(color.opacity(selected ? 0.30 : 0.12), lineWidth: LauncherLayout.listStroke))
    }

    private func radialRow(_ item: LauncherRadialItem, selected: Bool) -> some View {
        Button { controller.performRadialItem(id: item.id) } label: {
            HStack(spacing: 10) {
                Group {
                    if case .application(let app) = item.action {
                        Image(nsImage: controller.icon(for: app)).resizable().scaledToFit()
                    } else {
                        Image(systemName: item.symbol).font(.system(size: 17)).foregroundStyle(accent)
                    }
                }
                .frame(width: 24, height: 24)
                Text(item.title).font(.system(size: 14, weight: .medium)).layoutPriority(1)
                Text(item.listDetail).font(.system(size: 12)).foregroundStyle(secondaryText)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if selected { Image(systemName: "return").font(.system(size: 13)).foregroundStyle(accent) }
            }
            .lineLimit(1)
            .padding(.horizontal, LauncherLayout.listRowPadding).frame(height: LauncherLayout.rowHeight)
            .contentShape(Rectangle())
            .background {
                listBox(selected ? accent : cyberStyle.secondaryAccent, selected: selected && !controller.radialInputSelected)
                    .padding(.horizontal, LauncherLayout.listBoxInset).padding(.vertical, LauncherLayout.listItemInset)
            }
        }
        .buttonStyle(.plain)
        .help([item.title, item.listDetail].joined(separator: "  "))
        .accessibilityValue(selected ? "已选中" : "")
    }

    private func dictionarySection(_ content: LauncherDictionaryContent) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "character.book.closed").foregroundStyle(accent)
                Text("系统词典").fontWeight(.medium)
                Spacer()
                if !controller.isRadialList {
                    Button("网页翻译") { controller.showWebTranslations() }.buttonStyle(.plain)
                        .foregroundStyle(accent)
                }
            }
            .font(.system(size: 12)).padding(.horizontal, LauncherLayout.horizontalPadding)
            .frame(height: LauncherLayout.sectionHeaderHeight)
            DictionaryReadingText(definition: content.attributedText(style: styled ? cyberStyle : nil))
                .padding(.horizontal, LauncherLayout.horizontalPadding)
                .padding(.bottom, LauncherLayout.definitionBottomPadding)
                .id(controller.dictionaryInput?.text)
        }
    }

    private var translationContent: some View {
        VStack(spacing: 0) {
            if let content = controller.dictionaryContent, controller.showsDictionaryDefinition {
                dictionarySection(content)
            } else if controller.isLookingUpDictionary {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在查询系统词典…").font(.system(size: 14))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if controller.translationInput?.text.isEmpty == true {
                translationHint("输入要翻译的内容", detail: "例如 tran+hello 或 tran+How are you")
            } else if controller.translationRequests.isEmpty {
                translationHint("没有可用的网页翻译方式", detail: "在「设置 → 翻译」中添加或启用翻译地址")
            } else {
                Text(controller.translationInput?.isDictionaryCandidate == true && controller.dictionaryDefinition == nil
                     ? "系统词典未找到释义，选择网页翻译" : "选择网页翻译")
                    .font(.system(size: 11)).foregroundStyle(secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, LauncherLayout.horizontalPadding).frame(height: LauncherLayout.sectionHeaderHeight)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(controller.translationRequests.enumerated()), id: \.offset) { offset, request in
                                translationRow(request, selected: offset == controller.selectedIndex, isDefault: offset == 0)
                                    .id(offset)
                            }
                        }
                    }
                    .onChange(of: controller.selectedIndex) { index in proxy.scrollTo(index) }
                }.padding(LauncherLayout.listInset)
            }
        }
        .frame(height: controller.translationContentHeight)
    }

    private func translationHint(_ title: String, detail: String) -> some View {
        VStack(spacing: 3) {
            Text(title).font(.system(size: 14, weight: .medium))
            Text(detail).font(.system(size: 11)).foregroundStyle(secondaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func translationRow(_ request: LauncherWebRequest, selected: Bool, isDefault: Bool) -> some View {
        Button { controller.openWebRequest(request) } label: {
            HStack(spacing: 8) {
                Image(systemName: "character.bubble").font(.system(size: 18))
                    .foregroundStyle(accent).frame(width: 24)
                Text(request.title).font(.system(size: 14, weight: .medium)).lineLimit(1).layoutPriority(1)
                Text(request.url.host ?? "").font(.system(size: 11)).foregroundStyle(secondaryText).lineLimit(1)
                Spacer(minLength: 8)
                if isDefault { Text("默认").font(.system(size: 10)).foregroundStyle(secondaryText).fixedSize() }
                if selected { Image(systemName: "return").font(.system(size: 12)) }
            }
            .padding(.horizontal, isCyber ? 18 : 12)
            .frame(height: LauncherLayout.translationRowHeight).contentShape(Rectangle())
            .background { selectionBackground(selected) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("使用 \(request.title) 翻译")
        .accessibilityValue(selected ? "已选中" : "")
    }

    private func actionRow(icon: String, title: String, detail: String, selected: Bool? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 22)).foregroundStyle(accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    Text(detail).font(.system(size: 11)).foregroundStyle(secondaryText)
                        .lineLimit(1)
                }
                Spacer()
                if selected != false { Image(systemName: "return").font(.system(size: 13)) }
            }
            .padding(.horizontal, LauncherLayout.horizontalPadding).frame(height: LauncherLayout.actionHeight).contentShape(Rectangle())
            .background { selectionBackground(selected == true) }
        }.buttonStyle(.plain)
    }

    @ViewBuilder
    private func calculatorRow(_ calculation: LauncherCalculation) -> some View {
        if let result = calculation.formattedResult {
            Button { controller.copyCalculationResult() } label: {
                calculatorContent(calculation)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("复制计算结果 \(result)")
        } else {
            calculatorContent(calculation)
                .accessibilityElement(children: .combine)
        }
    }

    private func calculatorContent(_ calculation: LauncherCalculation) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "equal").font(.system(size: 22, weight: .regular))
                .foregroundStyle(accent)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                switch calculation {
                case .result(_, let formatted):
                    Text("计算结果").font(.system(size: 11))
                        .foregroundStyle(secondaryText)
                    Text(formatted).font(.system(size: 24, weight: .medium, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .foregroundStyle(styled ? accent : MonitorTheme.primaryText)
                case .incomplete:
                    Text("继续输入算式…").font(.system(size: 14))
                    Text("例如 sqrt(9)、abs(-5)、pow(2, 3)").font(.system(size: 11))
                        .foregroundStyle(secondaryText)
                case .error(let message):
                    Text(message).font(.system(size: 14)).foregroundStyle(styled ? cyberStyle.secondaryAccent : .orange)
                    Text("修改算式后会实时更新").font(.system(size: 11))
                        .foregroundStyle(secondaryText)
                }
            }
            Spacer(minLength: 8)
            if calculation.formattedResult != nil {
                Image(systemName: "doc.on.doc").font(.system(size: 15))
                    .foregroundStyle(secondaryText)
            }
        }
        .padding(.horizontal, LauncherLayout.horizontalPadding)
        .frame(height: LauncherLayout.actionHeight)
        .contentShape(Rectangle())
    }

    private var terminalPreviewText: String {
        guard let command = controller.terminalCommand, !command.isEmpty else {
            return "在 > 后输入命令，回车执行"
        }
        return command
    }

    private func resultRow(_ app: LauncherApplication, selected: Bool) -> some View {
        Button { controller.launch(app) } label: {
            HStack(spacing: 10) {
                Image(nsImage: controller.icon(for: app))
                    .resizable().frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).font(.system(size: 14, weight: .medium))
                    Text(app.url.deletingLastPathComponent().path)
                        .font(.system(size: 10))
                        .foregroundStyle(secondaryText)
                }
                .lineLimit(1)
                Spacer()
                if selected {
                    Image(systemName: "return").font(.system(size: 13))
                        .foregroundStyle(isCyber ? accent : secondaryText)
                }
            }
            .padding(.horizontal, isCyber ? 18 : 12)
            .frame(height: LauncherLayout.rowHeight)
            .contentShape(Rectangle())
            .background { selectionBackground(selected) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开 \(app.name)")
        .accessibilityValue(selected ? "已选中" : "")
    }
}

private struct LauncherDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> LauncherDragView { LauncherDragView() }
    func updateNSView(_ view: LauncherDragView, context: Context) {}
}

private final class LauncherDragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}

struct LauncherSearchField: NSViewRepresentable {
    static let cyberPlaceholder = "输入内容…"
    static let radialPlaceholder = cyberPlaceholder
    static let cyberPlaceholderFont = NSFont.systemFont(ofSize: 19, weight: .medium)
    static let cyberInputFont = NSFont.monospacedSystemFont(ofSize: LauncherLayout.inputFontSize, weight: .medium)

    let controller: ApplicationLauncherController
    let query: String
    let cyberStyle: LauncherCyberStyle?
    var compact = false

    final class Coordinator {
        var isStyled = false
        var cyberStyle: LauncherCyberStyle?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        let cell = LauncherSearchFieldCell(textCell: "")
        cell.onTextChange = { [weak controller, weak field] editor in
            guard let field, field.currentEditor() === editor else { return }
            controller?.searchTextDidChange(in: field)
        }
        field.cell = cell
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .left
        applySkin(to: field, coordinator: context.coordinator)
        field.setAccessibilityLabel("输入应用、算式、命令、网址或翻译")
        field.delegate = controller
        controller.searchField = field
        return field
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTextField, context: Context) -> CGSize? {
        // Keep the native text's natural line height centered in the fixed icon row.
        CGSize(width: proposal.width ?? field.fittingSize.width,
               height: controller.radialList?.textHeight ?? field.fittingSize.height)
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        field.alphaValue = compact ? 0 : 1
        let editor = field.currentEditor() as? NSTextView
        guard editor?.hasMarkedText() != true else { return }
        applySkin(to: field, coordinator: context.coordinator)
        Self.synchronize(field, query: query)
    }

    static func synchronize(_ field: NSTextField, query: String, selection: NSRange? = nil) {
        let editor = field.currentEditor() as? NSTextView
        guard selection != nil || field.stringValue != query || (editor != nil && editor?.string != query) else { return }
        if field.stringValue != query { field.stringValue = query }
        guard let editor else { return }
        if editor.string != query { editor.string = query }
        let caret = selection ?? NSRange(location: query.utf16.count, length: 0)
        editor.setSelectedRange(caret)
        editor.scrollRangeToVisible(caret)
    }

    private func applySkin(to field: NSTextField, coordinator: Coordinator) {
        let placeholderFont = compact ? NSFont.systemFont(ofSize: 14, weight: .medium) : Self.cyberPlaceholderFont
        let inputFont = controller.skin == .radial ? LauncherArcText.inputFont : Self.cyberInputFont
        let font = controller.skin == .classic ? NSFont.systemFont(ofSize: LauncherLayout.inputFontSize, weight: .regular)
            : query.isEmpty ? placeholderFont : inputFont
        guard !coordinator.isStyled || coordinator.cyberStyle != cyberStyle || field.font != font else { return }
        coordinator.isStyled = true
        coordinator.cyberStyle = cyberStyle
        // The empty field editor must use the placeholder's metrics as well.
        field.font = font
        if let cyberStyle {
            field.textColor = cyberStyle.inputText
            field.shadow = cyberStyle.textShadow
            field.placeholderAttributedString = NSAttributedString(string: compact ? Self.radialPlaceholder : Self.cyberPlaceholder, attributes: [
                .foregroundColor: cyberStyle.placeholder,
                .font: controller.skin == .classic ? font : placeholderFont,
            ])
        } else {
            field.textColor = .labelColor
            field.shadow = nil
            field.placeholderString = Self.cyberPlaceholder
        }
        if let editor = field.currentEditor() as? NSTextView {
            editor.font = field.font
            editor.textColor = field.textColor
            editor.shadow = field.shadow
            editor.insertionPointColor = cyberStyle?.caret ?? .textColor
        }
    }
}
