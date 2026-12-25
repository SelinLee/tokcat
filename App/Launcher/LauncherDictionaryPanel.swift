import AppKit
import SwiftUI

/// Long definitions have their own readable surface instead of filling the wheel.
@MainActor
final class LauncherDictionaryPanel: NSPanel {
    private let readingText = NSTextView()
    private var word = ""
    private weak var readingContent: LauncherDictionaryContent?
    private var palette: LauncherCyberStyle?
    private(set) var preferredSize = CGSize(width: LauncherLayout.dictionaryPanelWidth, height: 180)

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "tokcat 词典释义"
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    func update(word: String, content: LauncherDictionaryContent, style: LauncherCyberStyle) {
        guard self.word != word || readingContent !== content || palette != style else { return }
        self.word = word
        readingContent = content
        palette = style
        let definition = content.attributedText(style: style, title: word)
        let measured = LauncherDictionaryContent.height(of: definition, width: LauncherLayout.dictionaryTextWidth)
        let bodyHeight = min(LauncherLayout.maxDefinitionHeight, measured)
        let showsScrollHint = measured > bodyHeight
        preferredSize.height = bodyHeight + (showsScrollHint ? 92 : 70)
        let surface = DictionaryReadingSurface(word: word, definition: definition, style: style,
                                              textView: readingText, bodyHeight: bodyHeight, showsScrollHint: showsScrollHint)
        if let host = contentView as? NSHostingView<DictionaryReadingSurface> {
            host.rootView = surface
        } else { contentView = NSHostingView(rootView: surface) }
    }

    func scroll(by delta: CGFloat) {
        guard let scroll = readingText.enclosingScrollView else { return }
        let clip = scroll.contentView
        let maxY = max(0, readingText.bounds.height - clip.bounds.height)
        let y = min(maxY, max(0, clip.bounds.minY + delta))
        clip.scroll(to: CGPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    #if DEBUG
    var previewScrollOffset: CGFloat { readingText.enclosingScrollView?.contentView.bounds.minY ?? 0 }
    var previewTextLayout: [String: Any] {
        ["viewport": readingText.enclosingScrollView?.contentSize.width ?? 0,
         "document": readingText.frame.width,
         "container": readingText.textContainer?.containerSize.width ?? 0]
    }
    #endif
}

private struct DictionaryReadingSurface: View {
    let word: String
    let definition: NSAttributedString
    let style: LauncherCyberStyle
    let textView: NSTextView
    let bodyHeight: CGFloat
    let showsScrollHint: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(word).font(.system(size: 18, weight: .semibold))
                .foregroundStyle(style.primaryText).lineLimit(1)
            DictionaryReadingText(textView: textView, definition: definition)
                .frame(height: bodyHeight)
            if showsScrollHint {
                Text("按住 ⌘ · 双指上下滚动阅读")
                    .font(.system(size: 11)).foregroundStyle(style.secondaryText)
            }
        }
        .padding(.horizontal, LauncherLayout.dictionaryPanelInset).padding(.vertical, 20)
        .frame(width: LauncherLayout.dictionaryPanelWidth)
        .background { LauncherContentBlur(style: style).allowsHitTesting(false).accessibilityHidden(true) }
    }
}

struct DictionaryReadingText: NSViewRepresentable {
    var textView: NSTextView?
    let definition: NSAttributedString

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = DictionaryScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.contentView.drawsBackground = false
        let textView = textView ?? NSTextView()
        textView.frame = CGRect(x: 0, y: 0, width: LauncherLayout.dictionaryTextWidth, height: 64)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = .zero
        textView.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = []
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.textContainer?.containerSize = CGSize(width: textView.frame.width, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityLabel("词典释义")
        scroll.documentView = textView
        updateNSView(scroll, context: context)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let scroll = scroll as? DictionaryScrollView, scroll.definition !== definition,
              let textView = scroll.documentView as? NSTextView else { return }
        // The backdrop can switch palettes while the user is reading.
        let recoloring = scroll.definition?.string == definition.string
        let origin = recoloring ? scroll.contentView.bounds.origin : .zero
        let selection = recoloring ? textView.selectedRange() : NSRange(location: 0, length: 0)
        scroll.definition = definition
        textView.textStorage?.setAttributedString(definition)
        textView.setSelectedRange(selection)
        scroll.sizeDocument()
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

/// Keep the document at the viewport width so long definitions wrap, including
/// when AppKit installs the initially zero-sized scroll view into SwiftUI.
private final class DictionaryScrollView: NSScrollView {
    var definition: NSAttributedString?
    private var sizingDocument = false

    override func tile() {
        super.tile()
        sizeDocument()
    }

    func sizeDocument() {
        guard !sizingDocument, contentSize.width > 0, let text = documentView as? NSTextView,
              let container = text.textContainer, let manager = text.layoutManager else { return }
        sizingDocument = true
        defer { sizingDocument = false }
        if abs(text.frame.width - contentSize.width) > 0.5 {
            text.setFrameSize(CGSize(width: contentSize.width, height: text.frame.height))
        }
        container.containerSize = CGSize(width: contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let height = max(contentSize.height, ceil(manager.usedRect(for: container).height) + 2)
        if abs(text.frame.height - height) > 0.5 {
            text.setFrameSize(CGSize(width: contentSize.width, height: height))
        }
    }
}
