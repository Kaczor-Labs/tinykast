import AppKit

@MainActor
protocol EditorTextViewEditing: AnyObject {
    var isRendered: Bool { get }
    /// Markdown commands act on the file's syntax, so they follow its extension, not the view.
    var isMarkdownDocument: Bool { get }
    var markdown: EditorMarkdown { get }
    func focusChanged()
    func appearanceChanged()
    func dragSelectionEnded()
}

/// The TextKit 2 view for files up to 2 MB: Rendered and Plain are two stylings of one storage.
@MainActor
final class EditorRichTextView: EditorTextView {
    weak var editing: EditorTextViewEditing?
    /// True during `mouseDown`'s drag loop; revealing mid-drag would shift text under the pointer.
    private(set) var isDragSelecting = false
    private(set) var isSteppingByCharacter = false

    /// Tracked here because the window still names this view first responder while it resigns.
    private var isFirstResponder = false
    private var keyObservers: [NotificationToken] = []

    private static let checkboxSlop: CGFloat = 3

    var isFocused: Bool { isFirstResponder && window?.isKeyWindow == true }

    private var isRendered: Bool { editing?.isRendered == true }

    var typography = EditorTypography.standard

    static func make(_ typography: EditorTypography) -> EditorRichTextView {
        let view = EditorRichTextView(usingTextLayoutManager: true)
        view.configure()
        view.typography = typography
        view.font = typography.body
        view.typingAttributes = typography.literal
        return view
    }

    /// One undoable replacement that reaches `textDidChange`, so autosave and restyling see it.
    @discardableResult
    func performEdit(_ plan: EditorEditPlan) -> Bool {
        breakUndoCoalescing()
        guard let textStorage, shouldChangeText(in: plan.range, replacementString: plan.replacement)
        else { return false }
        textStorage.replaceCharacters(in: plan.range, with: plan.replacement)
        didChangeText()
        setSelectedRange(plan.selection)
        breakUndoCoalescing()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard textStorage?.length == 0 else { return }
        NSAttributedString(
            string: String(localized: "Start writing…", table: "Tinykast"),
            attributes: [
                .font: isRendered ? typography.body : typography.plain,
                .foregroundColor: NSColor(Theme.Colors.textTertiary)
            ]
        ).draw(at: textContainerOrigin)
    }

    // MARK: - Keys

    override func insertNewline(_ sender: Any?) {
        guard !perform(.newline) else { return }
        super.insertNewline(sender)
    }

    override func deleteBackward(_ sender: Any?) {
        guard !perform(.deleteBackward) else { return }
        super.deleteBackward(sender)
    }

    /// The `[] ` input rule; the plan writes the space itself, so the typed one is dropped.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        let caret = selectedRange()
        if string as? String == " ", caret.length == 0,
            replacementRange.location == NSNotFound || replacementRange == caret,
            perform(.typedSpace)
        {
            return
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    override func moveLeft(_ sender: Any?) {
        steppingByCharacter { super.moveLeft(sender) }
    }

    override func moveRight(_ sender: Any?) {
        steppingByCharacter { super.moveRight(sender) }
    }

    override func moveBackward(_ sender: Any?) {
        steppingByCharacter { super.moveBackward(sender) }
    }

    private func steppingByCharacter(_ move: () -> Void) {
        isSteppingByCharacter = true
        defer { isSteppingByCharacter = false }
        move()
    }

    override func insertTab(_ sender: Any?) {
        guard !perform(.indent) else { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        guard !perform(.outdent) else { return }
        super.insertBacktab(sender)
    }

    /// A Markdown chord is swallowed even when it changes nothing, so it never falls through.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, editing?.isMarkdownDocument == true,
            let chord = EditorChord(event: event), let action = EditorShortcutTable.action(for: chord),
            let edit = EditorShortcutTable.edit(for: action)
        else { return super.performKeyEquivalent(with: event) }
        if !event.isARepeat { perform(edit) }
        return true
    }

    override func paste(_ sender: Any?) {
        guard !pasteLink(from: .general) else { return }
        super.paste(sender)
    }

    /// Pasting a lone URL over selected text makes a link; anything else pastes as plain text.
    func pasteLink(from pasteboard: NSPasteboard) -> Bool {
        guard let string = pasteboard.string(forType: .string) else { return false }
        return perform(.pasteURL(string))
    }

    /// Plans against the live storage, so no key press copies the document.
    @discardableResult
    func perform(_ action: EditorEditAction) -> Bool {
        guard let editing, editing.isMarkdownDocument, isEditable, !hasMarkedText(),
            let text = textStorage?.mutableString
        else { return false }
        let plan = EditorMarkdownEditing.plan(
            action, text: text, selection: selectedRange(), markdown: editing.markdown)
        guard let plan else { return false }
        performEdit(plan)
        return true
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        guard isRendered else { return super.mouseDown(with: event) }
        guard !toggleTask(atContainerPoint: containerPoint(for: event)) else { return }
        isDragSelecting = true
        super.mouseDown(with: event)
        isDragSelecting = false
        editing?.dragSelectionEnded()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard isRendered, checkboxLine(atContainerPoint: containerPoint(for: event)) != nil else { return }
        NSCursor.arrow.set()
    }

    /// Toggles the task whose drawn box is under the point, leaving the caret where it was.
    func toggleTask(atContainerPoint point: CGPoint) -> Bool {
        guard let lineIndex = checkboxLine(atContainerPoint: point) else { return false }
        return perform(.toggleTask(lineIndex: lineIndex))
    }

    func containerPoint(for event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
    }

    private func checkboxLine(atContainerPoint point: CGPoint) -> Int? {
        guard let editing, let content = textContentStorage,
            let fragment = textLayoutManager?.textLayoutFragment(for: point) as? EditorBlockLayoutFragment,
            case .task(let level, _) = fragment.decoration.shape
        else { return nil }
        let firstLine = fragment.firstLine
        let box = EditorCheckboxGeometry.rect(
            level: level, firstLineHeight: firstLine.height,
            bodyPointSize: fragment.decoration.bodyPointSize
        ).offsetBy(dx: 0, dy: fragment.layoutFragmentFrame.minY + firstLine.minY)
        guard box.insetBy(dx: -Self.checkboxSlop, dy: -Self.checkboxSlop).contains(point) else { return nil }
        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        return editing.markdown.lineIndex(at: start)
    }

    // MARK: - Focus and appearance

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        isFirstResponder = true
        editing?.focusChanged()
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        isFirstResponder = false
        editing?.focusChanged()
        return true
    }

    /// A window keeps its first responder while another app is active, so key state is focus too.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers = []
        guard let window else { return }
        let center = NotificationCenter.default
        keyObservers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
            let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.editing?.focusChanged() }
            }
            return NotificationToken(token, center: center)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        editing?.appearanceChanged()
    }
}
