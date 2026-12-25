import AppKit
import TokcatKit

/// Shared by the panel and its content so each state fits without extra space.
enum LauncherLayout {
    static let width: CGFloat = 560
    static let horizontalPadding: CGFloat = 16
    static let inputIconWidth: CGFloat = 24
    static let inputSpacing: CGFloat = 10
    static let wheelButtonWidth: CGFloat = 80
    static let listInputWidth = width - 2 * horizontalPadding - inputIconWidth - 2 * inputSpacing - wheelButtonWidth
    static let listInputInset = horizontalPadding + inputIconWidth + inputSpacing
    static let listRowPadding: CGFloat = 18
    static let listRowCorner: CGFloat = 9
    static let listStroke: CGFloat = 0.8
    static let listBoxInset: CGFloat = 6
    static let listHeaderInset: CGFloat = 3
    static let listItemInset: CGFloat = 2
    static let listPointerGap: CGFloat = 16
    static let inputHeight: CGFloat = 54
    static let inputFontSize: CGFloat = 22
    static let rowHeight: CGFloat = 44
    static let actionHeight: CGFloat = 56
    static let translationRowHeight: CGFloat = 36
    static let sectionHeaderHeight: CGFloat = 26
    static let listInset: CGFloat = 4
    static let footerHeight: CGFloat = 22
    static let definitionFontSize: CGFloat = 14
    static let definitionBottomPadding: CGFloat = 8
    static let maxDefinitionHeight: CGFloat = 320
    static let dictionaryPanelWidth: CGFloat = 420
    static let dictionaryPanelInset: CGFloat = 32
    static let dictionaryTextWidth = dictionaryPanelWidth - 2 * dictionaryPanelInset
    static let cornerRadius: CGFloat = 10
    static let cyberBackdropMargins = CGSize(width: 16, height: 26)

    static var chromeHeight: CGFloat { inputHeight + footerHeight + 2 }
    static var singleResultHeight: CGFloat { chromeHeight + actionHeight }
}

/// Measure once per query so the field, scrollable results and panel agree.
@MainActor
struct LauncherRadialListLayout {
    let items: [LauncherRadialItem]
    let hasQuery: Bool
    let definition: LauncherDictionaryContent?
    let textHeight: CGFloat
    let inputHeight: CGFloat
    private var fullDefinitionHeight: CGFloat { definition?.linearHeight ?? 0 }
    private(set) var definitionHeight: CGFloat
    private(set) var visibleRows: Int
    var resultsHeight: CGFloat { CGFloat(visibleRows) * LauncherLayout.rowHeight + 2 * LauncherLayout.listInset }
    var panelHeight: CGFloat { inputHeight + definitionHeight + resultsHeight + LauncherLayout.footerHeight + 2 }

    var panelSize: CGSize {
        let margins = LauncherLayout.cyberBackdropMargins
        return CGSize(width: LauncherLayout.width + 2 * margins.width,
                      height: (hasQuery ? panelHeight : inputHeight) + 2 * margins.height)
    }

    init(query: String, items: [LauncherRadialItem], definition: LauncherDictionaryContent?) {
        self.items = items
        self.definition = definition
        hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Match NSTextField's word wrapping and insets, including mixed CJK and emoji.
        // Beyond four lines AppKit scrolls the editor to keep the caret visible.
        let cell = NSTextFieldCell(textCell: "M")
        cell.font = LauncherArcText.inputFont
        let lineHeight = cell.cellSize.height
        cell.stringValue = String(query.prefix(256))
        let bounds = CGRect(x: 0, y: 0, width: LauncherLayout.listInputWidth, height: .greatestFiniteMagnitude)
        textHeight = min(4 * lineHeight, max(lineHeight, cell.cellSize(forBounds: bounds).height))
        inputHeight = LauncherLayout.inputHeight + textHeight - lineHeight
        definitionHeight = definition?.linearHeight ?? 0
        visibleRows = min(definition == nil ? 6 : 3, max(1, items.count))
    }

    /// Shrink the scrolling viewports before letting the bottom edge push the
    /// field above the pointer. Moving the panel never remeasures its text.
    func fitted(below pointer: CGPoint, in screen: CGRect) -> Self {
        let available = floor(min(screen.height - 2 * LauncherLayout.cyberBackdropMargins.height,
                                  pointer.y - screen.minY - LauncherLayout.listPointerGap - LauncherLayout.cyberBackdropMargins.height))
            - inputHeight - LauncherLayout.footerHeight - 2 - 2 * LauncherLayout.listInset
        let row = LauncherLayout.rowHeight
        var result = self
        let room = max(88, floor((available - row) / 20) * 20)
        result.definitionHeight = min(fullDefinitionHeight, room)
        let rows = max(1, Int((available - result.definitionHeight) / row))
        result.visibleRows = min(fullDefinitionHeight > 0 ? 3 : 6, max(1, items.count), rows)
        return result
    }

    static func frame(below pointer: CGPoint, size: CGSize, in screen: CGRect) -> CGRect {
        let anchor = LauncherWindowPosition(x: pointer.x - size.width / 2,
            top: pointer.y - LauncherLayout.listPointerGap + LauncherLayout.cyberBackdropMargins.height)
        return LauncherWindowPlacement.frame(anchor: anchor, size: size, visibleFrames: [screen])
    }
}
