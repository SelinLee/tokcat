import AppKit
import TokcatKit

/// The list and the wheel use the same typography and selectable text.
@MainActor
final class LauncherDictionaryContent {
    let entry: LauncherDictionaryEntry
    private var rendered: (style: LauncherCyberStyle?, title: String?, text: NSAttributedString)?

    init(_ entry: LauncherDictionaryEntry) {
        self.entry = entry
    }

    lazy var linearHeight: CGFloat = {
        let width = LauncherLayout.width - LauncherLayout.horizontalPadding * 2
        let height = Self.height(of: attributedText(style: nil), width: width)
        return LauncherLayout.sectionHeaderHeight
            + min(LauncherLayout.maxDefinitionHeight, height + LauncherLayout.definitionBottomPadding)
    }()

    static func height(of text: NSAttributedString, width: CGFloat) -> CGFloat {
        let bounds = text.boundingRect(with: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(bounds.height) + 2
    }

    func attributedText(style: LauncherCyberStyle?, title: String? = nil) -> NSAttributedString {
        if let rendered, rendered.style == style, rendered.title == title { return rendered.text }
        let primary = style?.inputText ?? NSColor(MonitorTheme.primaryText)
        let secondary = style?.placeholder ?? NSColor(MonitorTheme.secondaryText)
        let accent = style?.caret ?? primary
        let detailSize = LauncherLayout.definitionFontSize - 1
        let result = NSMutableAttributedString()

        func append(_ text: String, size: CGFloat = LauncherLayout.definitionFontSize, weight: NSFont.Weight = .regular,
                    color: NSColor, spacing: CGFloat = 4, indent: CGFloat = 0,
                    marker: String = "") {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            paragraph.paragraphSpacingBefore = result.length == 0 ? 0 : spacing
            paragraph.firstLineHeadIndent = indent
            let font = NSFont.systemFont(ofSize: size, weight: weight)
            let markerFont = NSFont.systemFont(ofSize: size, weight: .semibold)
            paragraph.headIndent = indent + ceil((marker as NSString).size(withAttributes: [.font: markerFont]).width)
            let line = NSMutableAttributedString(string: marker + text, attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: paragraph
            ])
            if !marker.isEmpty {
                line.addAttributes([.font: markerFont, .foregroundColor: accent],
                                   range: NSRange(location: 0, length: marker.utf16.count))
            }
            if result.length > 0 { result.mutableString.append("\n") }
            result.append(line)
        }

        for row in entry.paragraphs {
            switch row {
            case let .pronunciation(word, phonetics):
                let prefix = word == title ? "" : word + "   "
                append(prefix + phonetics, size: detailSize, color: secondary)
            case let .partOfSpeech(label):
                append(label, size: LauncherLayout.definitionFontSize + 1, weight: .semibold, color: accent, spacing: 9)
            case let .sense(marker, text):
                append(text, color: primary, spacing: 6, marker: marker + "  ")
            case let .example(text):
                append(text, size: detailSize, color: secondary, spacing: 3, indent: 20, marker: "▸  ")
            case let .text(text):
                append(text, color: primary)
            }
        }
        rendered = (style, title, result)
        return result
    }
}
