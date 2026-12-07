import AppKit

extension EditorChord {
    private static let digitKeyCodes: [UInt16: Int] = [
        0x1D: 0, 0x12: 1, 0x13: 2, 0x14: 3, 0x15: 4, 0x17: 5, 0x16: 6, 0x1A: 7, 0x1C: 8, 0x19: 9
    ]

    /// Digits match by key code, since shifted and optioned digits vary by keyboard layout.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard !flags.contains(.control) else { return nil }
        var modifiers: Modifiers = []
        if flags.contains(.command) { modifiers.insert(.mod) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.alt) }
        if let digit = Self.digitKeyCodes[event.keyCode] {
            self.init(modifiers, .digit(digit))
        } else if event.keyCode == 0x24 || event.keyCode == 0x4C {
            self.init(modifiers, .enter)
        } else if let character = event.charactersIgnoringModifiers?.lowercased().first {
            self.init(modifiers, .character(character))
        } else {
            return nil
        }
    }
}

/// What both text views share: their own undo stack on ⌘Z, zoom on ⌘-scroll, and the find bar.
@MainActor
class EditorTextView: NSTextView, InjectableTextView {
    var editorUndoManager: UndoManager?
    /// Steps the body size for every window; positive is larger.
    var onZoom: ((Int) -> Void)?

    override var undoManager: UndoManager? { editorUndoManager }

    func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let chord = EditorChord(event: event),
            let action = EditorShortcutTable.action(for: chord), action == .undo || action == .redo
        else { return super.performKeyEquivalent(with: event) }
        guard !event.isARepeat else { return true }
        breakUndoCoalescing()
        if action == .undo { editorUndoManager?.undo() } else { editorUndoManager?.redo() }
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), event.scrollingDeltaY != 0 else {
            return super.scrollWheel(with: event)
        }
        onZoom?(event.scrollingDeltaY > 0 ? 1 : -1)
    }

    func configure() {
        isRichText = false
        importsGraphics = false
        drawsBackground = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainerInset = NSSize(width: Theme.Size.noteEditorInset, height: Theme.Size.noteEditorInset)
        textContainer?.widthTracksTextView = true
        textContainer?.lineFragmentPadding = 0
        textColor = NSColor(Theme.Colors.noteText)
        insertionPointColor = NSColor(Theme.Colors.noteText)
        selectedTextAttributes = [
            .backgroundColor: NSColor(Theme.Colors.selection),
            .foregroundColor: NSColor(Theme.Colors.noteText)
        ]
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        smartInsertDeleteEnabled = false
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        writingToolsBehavior = .none
        allowsUndo = true
        linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
    }
}

/// The TextKit 1 view for files over 2 MB: Plain only, laid out where it is looked at.
@MainActor
final class EditorPlainTextView: EditorTextView {
    static func make(_ typography: EditorTypography) -> EditorPlainTextView {
        let view = EditorPlainTextView(usingTextLayoutManager: false)
        view.configure()
        view.layoutManager?.allowsNonContiguousLayout = true
        view.applyFont(typography)
        return view
    }

    /// The whole text takes the font at once; nothing in this view is styled line by line.
    func applyFont(_ typography: EditorTypography) {
        font = typography.plain
        typingAttributes = typography.plainLook
    }
}
