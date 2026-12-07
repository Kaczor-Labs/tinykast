import AppKit

/// Keeps a document's parse and reveal state in step with its text view, restyling only what changed.
@MainActor
final class EditorMarkdownRenderer: NSObject, @MainActor NSTextStorageDelegate {
    private(set) var markdown = EditorMarkdown.empty
    private(set) var revealed = IndexSet()
    /// Rendered or Plain view; flipping it takes effect on the next `reset()`.
    var isRendered: Bool
    /// A Markdown file is parsed in Plain view too, because its editing commands still work there.
    var isMarkdownDocument: Bool
    /// The fonts the next restyle draws with; a zoom swaps it, then resets.
    var typography: EditorTypography
    weak var textView: EditorRichTextView? {
        didSet { textView?.textStorage?.delegate = self }
    }

    /// The edit not yet parsed, as the range it covered in `markdown` and the one it covers now.
    private var pendingEdit: (old: NSRange, new: NSRange)?
    private var isStyling = false

    init(isRendered: Bool, isMarkdownDocument: Bool, typography: EditorTypography) {
        self.isRendered = isRendered
        self.isMarkdownDocument = isMarkdownDocument
        self.typography = typography
        super.init()
    }

    private var parses: Bool { isRendered || isMarkdownDocument }

    /// A full parse and restyle, after a load, a view toggle, a zoom or an appearance change.
    func reset() {
        guard let textView, let storage = textView.textStorage else { return }
        EditorMarkdownStyler.invalidateColors()
        pendingEdit = nil
        let whole = NSRange(location: 0, length: storage.length)
        markdown = parses ? EditorMarkdownParser.parse(units: Self.units(of: storage, in: whole)) : .empty
        guard isRendered else {
            revealed = []
            restyle(whole) { storage.setAttributes(typography.plainLook, range: $0) }
            textView.typingAttributes = typography.plainLook
            return
        }
        revealed = nextRevealed()
        apply(IndexSet(integersIn: markdown.lines.indices))
        textView.typingAttributes = typography.literal
    }

    func sourceDidChange() {
        syncSource()
        selectionDidChange()
    }

    func selectionDidChange() {
        guard isRendered, !isStyling, let textView else { return }
        syncSource()
        guard !textView.isDragSelecting else { return }
        let next = nextRevealed()
        let changed = revealed.symmetricDifference(next)
        revealed = next
        if !changed.isEmpty { apply(changed) }
        textView.typingAttributes = typography.literal
    }

    /// Left alone mid-edit: a pending edit means the parse no longer matches the text.
    func restingCaret(_ proposed: NSRange, from previous: NSRange) -> NSRange {
        guard isRendered, pendingEdit == nil, proposed.length == 0 else { return proposed }
        let location = EditorRevealPolicy.restingCaret(
            proposed.location, from: previous.location,
            steppingByCharacter: textView?.isSteppingByCharacter == true, markdown: markdown,
            revealed: revealed)
        return NSRange(location: location, length: 0)
    }

    /// The parse of the source as it is right now, for edit plans that must not act on a stale one.
    func syncedMarkdown() -> EditorMarkdown {
        syncSource()
        return markdown
    }

    // MARK: - Edits

    /// Undo and marked text change storage without `textDidChange`, so every callback checks here.
    private func syncSource() {
        guard parses, !isStyling, let edit = pendingEdit, let storage = textView?.textStorage else { return }
        pendingEdit = nil
        guard let change = markdown.replace(edit.old, with: Self.units(of: storage, in: edit.new)) else {
            reset()
            return
        }
        guard isRendered else { return }
        revealed = EditorRevealPolicy.shifted(revealed, editedOldLines: change.old, editedNewLines: change.new)
        // One line each side: a neighbour's code-band corner or heading gap follows what changed.
        let lower = max(0, change.new.lowerBound - 1)
        let upper = min(markdown.lines.count, change.new.upperBound + 1)
        apply(IndexSet(integersIn: lower..<max(lower, upper)))
    }

    /// Storage reports every mutation here, undo and marked text included; styling never does.
    func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing edited: NSTextStorageEditActions,
        range: NSRange, changeInLength delta: Int
    ) {
        guard parses, edited.contains(.editedCharacters) else { return }
        let before = NSRange(location: range.location, length: range.length - delta)
        guard let pending = pendingEdit else {
            pendingEdit = (old: before, new: range)
            return
        }
        let lower = min(pending.old.location, before.location)
        let upper = max(NSMaxRange(pending.new), NSMaxRange(before))
        let shift = pending.new.length - pending.old.length
        pendingEdit = (old: NSRange(lower..<(upper - shift)), new: NSRange(lower..<(upper + delta)))
    }

    /// Only the edited range leaves the storage; the rest of the parse's source stays where it is.
    private static func units(of storage: NSTextStorage, in range: NSRange) -> [UInt16] {
        let string = storage.mutableString
        return [UInt16](unsafeUninitializedCapacity: range.length) { buffer, count in
            if let base = buffer.baseAddress { string.getCharacters(base, range: range) }
            count = range.length
        }
    }

    // MARK: - Styling

    private func nextRevealed() -> IndexSet {
        guard let textView else { return [] }
        return EditorRevealPolicy.revealedLines(
            selection: textView.selectedRange(), markdown: markdown, isFocused: textView.isFocused)
    }

    private func apply(_ indexes: IndexSet) {
        guard let textView, let text = textView.textStorage?.mutableString else { return }
        for range in indexes.rangeView where range.lowerBound < markdown.lines.count {
            let lines = range.clamped(to: markdown.lines.indices)
            guard !lines.isEmpty else { continue }
            let span = NSUnionRange(
                markdown.lines[lines.lowerBound].range, markdown.lines[lines.upperBound - 1].range)
            restyle(span) { _ in
                for index in lines {
                    let style = EditorMarkdownStyler.style(
                        at: index, in: markdown, text: text, isRevealed: revealed.contains(index),
                        typography: typography)
                    textView.textStorage?.setAttributes(style.base, range: markdown.lines[index].range)
                    for run in style.runs {
                        textView.textStorage?.addAttributes(run.attributes, range: run.range)
                    }
                }
            }
        }
    }

    /// Attribute writes skip `shouldChangeText`, which is what keeps styling off the undo stack.
    private func restyle(_ range: NSRange, _ write: (NSRange) -> Void) {
        guard let textView, let storage = textView.textStorage else { return }
        let range = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard range.length > 0 else { return }
        isStyling = true
        textView.effectiveAppearance.performAsCurrentDrawingAppearance {
            storage.beginEditing()
            write(range)
            storage.endEditing()
        }
        isStyling = false
        invalidateLayout(range)
    }

    /// Without this, a paragraph keeps the fragment it was vended before its decoration changed.
    private func invalidateLayout(_ range: NSRange) {
        guard let textView, let content = textView.textContentStorage,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length),
            let textRange = NSTextRange(location: start, end: end)
        else { return }
        textView.textLayoutManager?.invalidateLayout(for: textRange)
    }
}
