import AppKit
import SwiftUI

/// Sends the contract's window chords to the controller before any menu sees them.
private final class EditorWindow: NSWindow {
    var route: ((EditorShortcutAction) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let chord = EditorChord(event: event), let action = EditorShortcutTable.action(for: chord),
            route?(action) == true
        {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// One window for one document: its text view, its banner and footer, and what closing it asks.
@MainActor
final class EditorWindowController: NSObject, NSWindowDelegate, NSTextViewDelegate, EditorTextHost,
    EditorTextViewEditing
{
    /// What a window needs from the module that owns it.
    struct Dependencies {
        var windows: TinykastWindowHooks
        /// False where a window must exist without taking the screen, as in a suite.
        var ordersFront = true
        var feedback: TinykastFeedback
        /// New note, open, reveal and the switcher belong to the module, not to one window.
        var perform: @MainActor (EditorShortcutAction) -> Bool
        var zoom: @MainActor (Int?) -> Void
        var openURL: @MainActor (URL) -> Void
        var chooseSavePath: @MainActor (_ suggested: String) async -> String?
        var didClose: @MainActor (EditorWindowController) -> Void
        var didChange: @MainActor () -> Void
    }

    let session: EditorSession
    let textView: EditorTextView
    private(set) var window: NSWindow?
    private(set) var typography: EditorTypography
    private let dependencies: Dependencies
    private let renderer: EditorMarkdownRenderer?
    private let undo = UndoManager()
    /// Held here because the layout manager keeps its delegate weakly.
    private let fragmentProvider = EditorLayoutFragmentProvider()
    private let scrollView = NSScrollView()
    private var undoObservers: [NotificationToken] = []
    private var isLoading = false
    private var isCloseConfirmed = false
    private var closeTask: Task<Void, Never>?

    init(session: EditorSession, text: String, typography: EditorTypography, dependencies: Dependencies) {
        self.session = session
        self.typography = typography
        self.dependencies = dependencies
        if session.tier == .full {
            let view = EditorRichTextView.make(typography)
            let renderer = EditorMarkdownRenderer(
                isRendered: session.mode == .rendered, isMarkdownDocument: session.isMarkdown, typography: typography)
            textView = view
            self.renderer = renderer
            super.init()
            renderer.textView = view
            view.editing = self
            view.textLayoutManager?.delegate = fragmentProvider
        } else {
            textView = EditorPlainTextView.make(typography)
            renderer = nil
            super.init()
        }
        textView.delegate = self
        textView.editorUndoManager = undo
        textView.onZoom = { [dependencies] in dependencies.zoom($0) }
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.documentView = textView
        install(text)
        session.host = self
        session.onChange = { [weak self] in self?.sessionChanged() }
        let center = NotificationCenter.default
        undoObservers = [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange].map { name in
            let token = center.addObserver(forName: name, object: undo, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sourceDidChange() }
            }
            return NotificationToken(token, center: center)
        }
    }

    // MARK: - Window

    func show() {
        guard window == nil else { return focus() }
        dependencies.windows.willOpen()
        let window = EditorWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 360, height: 240)
        window.tabbingMode = .automatic
        window.tabbingIdentifier = "tinykast.editor"
        window.delegate = self
        window.route = { [weak self] in self?.route($0) ?? false }
        window.contentView = makeContent()
        window.center()
        window.setFrameAutosaveName("TinykastEditor")
        window.initialFirstResponder = textView
        self.window = window
        dependencies.windows.didOpen(window)
        sessionChanged()
        focus()
    }

    func focus() {
        guard let window, dependencies.ordersFront else { return }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func setTitle(_ title: String) {
        window?.title = title
        window?.representedURL = session.path.map { URL(fileURLWithPath: $0) }
        window?.isDocumentEdited = session.kind.showsDirtyDot && session.isDirty
    }

    private func makeContent() -> NSView {
        let banner = NSHostingView(
            rootView: EditorBanner(
                session: session,
                actions: EditorBanner.Actions(
                    reload: { [weak self] in self?.run { await $0.session.reloadFromDisk() } },
                    keepMine: { [weak self] in self?.run { await $0.session.keepMine() } },
                    save: { [weak self] in self?.run { await $0.session.save() } },
                    saveAs: { [weak self] in self?.run { await $0.saveAs() } },
                    close: { [weak self] in self?.closeFromBanner() })))
        let footer = NSHostingView(rootView: EditorFooter(session: session))
        let stack = NSStackView(views: [banner, scrollView, footer])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        for view in stack.arrangedSubviews {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)
        banner.setContentHuggingPriority(.required, for: .vertical)
        footer.setContentHuggingPriority(.required, for: .vertical)
        return stack
    }

    private func run(_ work: @escaping @MainActor (EditorWindowController) async -> Void) {
        Task { [weak self] in
            guard let self else { return }
            await work(self)
        }
    }

    // MARK: - Shortcuts

    /// True when the action is the window's or the module's; Markdown and undo stay with the view.
    func route(_ action: EditorShortcutAction) -> Bool {
        switch action {
        case .save: run { await $0.save() }
        case .saveAs: run { await $0.saveAs() }
        case .closeWindow: window?.performClose(nil)
        case .toggleViewMode: session.toggleMode()
        case .zoomIn: dependencies.zoom(1)
        case .zoomOut: dependencies.zoom(-1)
        case .zoomReset: dependencies.zoom(nil)
        case .find: textView.find(.showFindInterface)
        case .findNext: textView.find(.nextMatch)
        case .findPrevious: textView.find(.previousMatch)
        case .replace: textView.find(.showReplaceInterface)
        case .newNote, .openFile, .revealNotesFolder, .quickSwitcher: return dependencies.perform(action)
        default: return false
        }
        return true
    }

    /// A file that cannot be written in place is offered a new place instead.
    func save() async {
        if session.canSave { await session.save() } else { await saveAs() }
    }

    func saveAs() async {
        let suggested = (session.displayPath as NSString).lastPathComponent
        guard let chosen = await dependencies.chooseSavePath(suggested) else { return }
        await session.saveAs(chosen)
    }

    // MARK: - Closing

    /// Only a dirty external file asks; a note saves itself, and stays open when that save is refused.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard session.isDirty, !isCloseConfirmed else { return true }
        if closeTask == nil {
            closeTask = Task { [weak self] in
                await self?.confirmClose()
                self?.closeTask = nil
            }
        }
        return false
    }

    func confirmClose() async {
        guard session.kind.promptsBeforeClosingDirty else {
            await session.save()
            if !session.isDirty { closeConfirmed() }
            return
        }
        let name = (session.displayPath as NSString).lastPathComponent
        let answer = await dependencies.feedback.choose(
            String(localized: "Save changes to “\(name)”?", table: "Tinykast"),
            String(localized: "Your changes are lost if you do not save them.", table: "Tinykast"),
            [String(localized: "Save", table: "Tinykast"), String(localized: "Don’t Save", table: "Tinykast")])
        switch answer {
        case 0:
            await save()
            if !session.isDirty { closeConfirmed() }
        case 1:
            session.discardChanges()
            closeConfirmed()
        default:
            break
        }
    }

    private func closeConfirmed() {
        isCloseConfirmed = true
        window?.close()
    }

    /// A deleted note has nowhere to be saved back to, so closing its banner lets the text go.
    private func closeFromBanner() {
        if !session.kind.canRecreate { session.discardChanges() }
        window?.performClose(nil)
    }

    /// Every way a window goes ends here, a Dock Quit included, so this is where the draft is kept.
    func windowWillClose(_ notification: Notification) {
        guard let window else { return }
        session.writeDraftNow()
        session.close()
        closeTask?.cancel()
        undoObservers = []
        self.window = nil
        dependencies.windows.didClose(window)
        dependencies.didClose(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        session.diskEvent(.folder)
    }

    private func sessionChanged() {
        textView.isEditable = !session.isReadOnly
        let isRendered = session.mode == .rendered
        if let renderer, renderer.isRendered != isRendered || renderer.isMarkdownDocument != session.isMarkdown {
            renderer.isRendered = isRendered
            renderer.isMarkdownDocument = session.isMarkdown
            renderer.reset()
            textView.needsDisplay = true
        }
        dependencies.didChange()
    }

    /// A zoom changed the fonts under every window.
    func apply(_ typography: EditorTypography) {
        self.typography = typography
        renderer?.typography = typography
        (textView as? EditorRichTextView)?.typography = typography
        restyle()
    }

    private func restyle() {
        if let renderer { renderer.reset() } else { (textView as? EditorPlainTextView)?.applyFont(typography) }
    }

    // MARK: - EditorTextHost

    var text: String { textView.string }

    func load(_ text: String) {
        let caret = Self.lineAndColumn(of: textView.selectedRange().location, in: textView.string as NSString)
        let origin = scrollView.contentView.bounds.origin
        install(text)
        let location = Self.location(line: caret.line, column: caret.column, in: text as NSString)
        textView.setSelectedRange(NSRange(location: location, length: 0))
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func install(_ text: String) {
        isLoading = true
        textView.string = text
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        restyle()
        isLoading = false
        undo.removeAllActions()
        textView.needsDisplay = true
    }

    private static func lineAndColumn(of location: Int, in text: NSString) -> (line: Int, column: Int) {
        var line = 0
        var start = 0
        while start < text.length {
            let range = text.lineRange(for: NSRange(location: start, length: 0))
            if NSMaxRange(range) > location || NSMaxRange(range) == text.length { break }
            start = NSMaxRange(range)
            line += 1
        }
        return (line, max(0, location - start))
    }

    /// Clamped twice: to the last line when the text got shorter, to the line's end when it did.
    private static func location(line: Int, column: Int, in text: NSString) -> Int {
        var start = 0
        var range = text.lineRange(for: NSRange(location: 0, length: 0))
        for _ in 0..<line where NSMaxRange(range) < text.length {
            start = NSMaxRange(range)
            range = text.lineRange(for: NSRange(location: start, length: 0))
        }
        var contentEnd = 0
        text.getLineStart(nil, end: nil, contentsEnd: &contentEnd, for: NSRange(location: start, length: 0))
        return min(start + column, contentEnd)
    }

    // MARK: - NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        sourceDidChange()
    }

    private func sourceDidChange() {
        guard !isLoading else { return }
        renderer?.sourceDidChange()
        if textView.textStorage?.length ?? 0 <= 1 { textView.needsDisplay = true }
        session.textDidChange()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !isLoading else { return }
        renderer?.selectionDidChange()
    }

    func textView(
        _ textView: NSTextView, willChangeSelectionFromCharacterRange oldRange: NSRange,
        toCharacterRange newRange: NSRange
    ) -> NSRange {
        renderer?.restingCaret(newRange, from: oldRange) ?? newRange
    }

    func textView(
        _ textView: NSTextView, shouldChangeTypingAttributes oldTypingAttributes: [String: Any],
        toAttributes newTypingAttributes: [NSAttributedString.Key: Any]
    ) -> [NSAttributedString.Key: Any] {
        isRendered ? typography.literal : typography.plainLook
    }

    /// A plain click places the caret; only a Command-click follows the link.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard NSApp.currentEvent?.modifierFlags.contains(.command) == true else {
            textView.setSelectedRange(NSRange(location: charIndex, length: 0))
            return true
        }
        let url = link as? URL ?? (link as? String).flatMap { URL(string: $0) }
        if let url, let scheme = url.scheme?.lowercased(), EditorMarkdownStyler.openableSchemes.contains(scheme) {
            dependencies.openURL(url)
        }
        return true
    }

    // MARK: - EditorTextViewEditing

    var isRendered: Bool { renderer?.isRendered == true }
    var isMarkdownDocument: Bool { renderer?.isMarkdownDocument == true }
    var markdown: EditorMarkdown { renderer?.syncedMarkdown() ?? .empty }

    func focusChanged() { renderer?.selectionDidChange() }
    func appearanceChanged() { renderer?.reset() }
    func dragSelectionEnded() { renderer?.selectionDidChange() }
}
