import AppKit

/// AppKit can withhold text-change notifications until an IME confirms its text.
/// Publish the live editor contents after each input-client update as well.
final class LauncherSearchFieldEditor: NSTextView {
    var onTextChange: ((NSTextView) -> Void)?
    private var inputUpdateDepth = 0

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        inputUpdateDepth += 1
        defer { finishInputUpdate() }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        inputUpdateDepth += 1
        defer { finishInputUpdate() }
        super.insertText(string, replacementRange: replacementRange)
    }

    override func unmarkText() {
        inputUpdateDepth += 1
        defer { finishInputUpdate() }
        super.unmarkText()
    }

    private func finishInputUpdate() {
        inputUpdateDepth -= 1
        if inputUpdateDepth == 0 { onTextChange?(self) }
    }
}

final class LauncherSearchFieldCell: NSTextFieldCell {
    private let liveEditor = LauncherSearchFieldEditor()
    var onTextChange: ((NSTextView) -> Void)?

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        liveEditor.isFieldEditor = true
        liveEditor.isRichText = false
        liveEditor.onTextChange = onTextChange
        return liveEditor
    }
}
