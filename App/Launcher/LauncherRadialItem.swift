import AppKit
import TokcatKit

struct LauncherRadialItem: Identifiable {
    enum Action {
        case application(LauncherApplication), file(LauncherFileAction, URL), web(LauncherWebRequest)
        case task(AgentTaskRecord)
        case settings, terminal, skydive, command(LauncherCustomCommand), calculation
        case translate, definition, webTranslations
    }

    let id: String
    let title: String
    let detail: String
    let symbol: String
    let action: Action
    var weight: Double = 1

    var listDetail: String {
        switch action {
        case .application(let app): return app.url.deletingLastPathComponent().path
        case .web(let request) where request.translationProviderID != nil: return request.url.host ?? detail
        default: return detail
        }
    }
}

extension ApplicationLauncherController {
    var radialItems: [LauncherRadialItem] {
        let items = radialPrimaryItems + (radialSearchItem.map { [$0] } ?? [])
        return items.enumerated().sorted {
            $0.element.weight == $1.element.weight ? $0.offset < $1.offset : $0.element.weight > $1.element.weight
        }.map(\.element)
    }

    private var radialPrimaryItems: [LauncherRadialItem] {
        guard hasQuery else { return [] }
        if taskSearch != nil {
            return taskResults.map { task in
                .init(id: "task:\(task.id)", title: task.displayTitle,
                      detail: task.session.source.displayName + " · " + task.statusTitle,
                      symbol: task.session.needsAttention ? "tray.full" : "bubble.left", action: .task(task))
            }
        }
        if let url = fileURL {
            return fileActions.map { action in
                .init(id: "file:\(action.rawValue)", title: action.title, detail: url.path,
                      symbol: action.symbol, action: .file(action, url))
            }
        }
        if isSettingsMode {
            return [.init(id: "settings", title: "tokcat 设置", detail: "打开设置", symbol: "gearshape", action: .settings)]
        }
        if isTranslationMode || (prefersWebTranslation && dictionaryInput != nil) {
            return radialTranslationItems
        }
        if let request = skydiveRequest {
            return [.init(id: "skydive", title: request.title, detail: request.instruction,
                          symbol: "sparkles", action: .skydive)]
        }
        if isTerminalMode {
            guard terminalCommand?.isEmpty == false else { return [] }
            return [.init(id: "terminal", title: "执行命令", detail: "在终端中运行", symbol: "terminal", action: .terminal)]
        }
        if let command = customCommand {
            return [.init(id: "command:\(command.id)", title: command.displayName, detail: command.action.title,
                          symbol: command.action == .emptyTrash ? "trash" : command.action == .quitApplications ? "power" : "terminal",
                          action: .command(command))]
        }
        if let request = webRequest {
            return [.init(id: "web", title: request.title, detail: request.detail, symbol: "globe", action: .web(request))]
        }
        if let calculation, let result = calculation.formattedResult {
            return [.init(id: "calculation", title: result, detail: "回车复制结果", symbol: "equal", action: .calculation)]
        }
        return results.enumerated().map { rank, app in
            .init(id: "app:\(app.id)", title: app.name, detail: "打开应用", symbol: "app", action: .application(app),
                  weight: learnedWeight(.application(app.id), rank: rank))
        } + radialTranslationItems
    }

    private var radialTranslationItems: [LauncherRadialItem] {
        guard let input = dictionaryInput else { return [] }
        if input.isDictionaryCandidate, !radialTranslationIsRequested {
            return [.init(id: "translate", title: "翻译", detail: "查看 \(input.text) 的释义", symbol: "character.bubble", action: .translate, weight: 1.8)]
        }
        if isLookingUpDictionary {
            return [.init(id: "translate", title: "查询中…", detail: input.text, symbol: "hourglass", action: .translate, weight: 1.8)]
        }
        if showsDictionaryDefinition { return radialDictionaryItems }
        return translationRequests.enumerated().map { rank, request in
            .init(id: "translation:\(request.translationProviderID?.uuidString ?? request.url.absoluteString)",
                  title: request.title, detail: "网页翻译", symbol: "character.bubble", action: .web(request),
                  weight: learnedWeight(request.translationProviderID.map(LauncherUsageTarget.translation), rank: rank))
        }
    }

    private var radialDictionaryItems: [LauncherRadialItem] {
        [.init(id: "definition", title: "复制释义", detail: "系统词典", symbol: "doc.on.doc", action: .definition, weight: 1.8),
         .init(id: "web-translations", title: "网页翻译", detail: "选择翻译方式", symbol: "character.bubble", action: .webTranslations, weight: 0.8)]
    }

    private func learnedWeight(_ target: LauncherUsageTarget?, rank: Int) -> Double {
        let count = max(0, target.flatMap { usage.entry(for: $0)?.count } ?? 0)
        return 2 / (1 + Double(rank) * 0.25) + min(2.4, log2(Double(count) + 1) * 0.4)
    }

    private var radialSearchItem: LauncherRadialItem? {
        guard hasQuery, taskSearch == nil, skydiveRequest == nil, fileURL == nil else { return nil }
        let engine = defaultSearchEngine ?? LauncherWebShortcut.defaults[0]
        let content = (translationInput?.text ?? query).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let request = engine.request(for: content) else { return nil }
        return .init(id: "web-search", title: "网页搜索", detail: engine.displayName,
                     symbol: "globe", action: .web(request), weight: 0.25)
    }

    var radialStatus: String {
        if let launchError { return launchError }
        if radialIsReading { return "滚动阅读\n松开 ⌘ 返回输入" }
        if radialIsAiming, !hasQuery { return "指向模式\n松开 ⌘ 返回输入" }
        if isLookingUpDictionary { return "正在查询词典…" }
        if !hasQuery { return "输入搜索\n按住 ⌘ 指向选择" }
        if isTranslationMode, translationInput?.text.isEmpty == true { return "输入待翻译内容" }
        if isTranslationMode, radialItems.isEmpty { return "请先配置翻译方式" }
        if isTerminalMode, terminalCommand?.isEmpty != false { return "在 > 后输入命令" }
        if let calculation, calculation.formattedResult == nil {
            if case .error(let message) = calculation { return message }
            return "继续输入算式…"
        }
        if let search = taskSearch, taskResults.isEmpty {
            return search.pendingOnly ? "暂无匹配的待处理任务" : "没有匹配的本机任务"
        }
        if radialItems.isEmpty { return isIndexing ? "正在索引应用…" : "没有匹配结果" }
        if radialIsAiming { return radialAimIndex == nil ? "指向外弧\n松开 ⌘ 执行" : "松开 ⌘ 执行" }
        if radialInputSelected { return "← → 移动光标 · ↑ ↓ 翻历史" }
        return "方向键选择 · ↵ 执行"
    }

    func performRadialItem(id: String) {
        guard let item = radialItems.first(where: { $0.id == id }) else { return }
        perform(item)
    }

    func performRadialItem(at index: Int) {
        let items = radialItems
        guard items.indices.contains(index) else { return }
        perform(items[index])
    }

    private func perform(_ item: LauncherRadialItem) {
        switch item.action {
        case .task(let task): openTask(task)
        case .application(let application): launch(application)
        case .file(let action, let url): performFileAction(action, at: url)
        case .web(let request): openWebRequest(request)
        case .settings: openSettings()
        case .terminal: executeTerminalCommand()
        case .skydive: executeSkydive()
        case .command(let command): executeCustomCommand(command)
        case .calculation: copyCalculationResult()
        case .translate: revealDictionaryDefinition()
        case .definition: copyDictionaryDefinition()
        case .webTranslations: showWebTranslations()
        }
    }
}
