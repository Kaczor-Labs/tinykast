import AppKit

/// A read-only page drawn with the editor's own styler, so a preview looks like the open file.
@MainActor
final class QuickLookPreviewView: NSView {
    let content: QuickLookPreviewPolicy.Content
    private(set) var textView: NSTextView?
    private let fragments = EditorLayoutFragmentProvider()
    private var markdown: EditorMarkdown?

    init(_ content: QuickLookPreviewPolicy.Content) {
        self.content = content
        super.init(frame: NSRect(x: 0, y: 0, width: 720, height: 540))
        switch content {
        case .rendered(let text): show(text, rendered: true, note: nil)
        case .plain(let text, let isPrefix): show(text, rendered: false, note: isPrefix ? Self.prefixNote : nil)
        case .notice(let notice): show(Self.message(for: notice))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Quick Look reuses one panel for the next file, so the page before it goes first.
    static func present(_ url: URL, in container: NSView) async {
        let content = await QuickLookPreviewReader.read(url)
        guard !Task.isCancelled else { return }
        for page in container.subviews { page.removeFromSuperview() }
        let preview = QuickLookPreviewView(content)
        preview.frame = container.bounds
        preview.autoresizingMask = [.width, .height]
        container.addSubview(preview)
    }

    static var prefixNote: String {
        String(localized: "Showing the first 2 MB of this file", table: "Tinykast")
    }

    static func message(for notice: QuickLookPreviewPolicy.Notice) -> String {
        switch notice {
        case .tooLarge: String(localized: "Too large to preview (over 20 MB)", table: "Tinykast")
        case .notText: String(localized: "Not a text file", table: "Tinykast")
        case .unreadable: String(localized: "This file cannot be read", table: "Tinykast")
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    private func show(_ message: String) {
        let label = NSTextField(wrappingLabelWithString: message)
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Spacing.xl),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Spacing.xl)
        ])
    }

    private func show(_ text: String, rendered: Bool, note: String?) {
        let view = NSTextView(usingTextLayoutManager: rendered)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainerInset = NSSize(width: Theme.Size.noteEditorInset, height: Theme.Size.noteEditorInset)
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        view.textLayoutManager?.delegate = fragments
        // Asking a TextKit 2 view for its layout manager would turn it into a TextKit 1 view.
        if !rendered { view.layoutManager?.allowsNonContiguousLayout = true }
        view.string = text
        textView = view
        if rendered { markdown = EditorMarkdownParser.parse(text) }
        restyle()

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = view
        let stack = NSStackView(views: [scroll])
        if let note {
            let label = NSTextField(labelWithString: note)
            label.textColor = .secondaryLabelColor
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            stack.insertArrangedSubview(label, at: 0)
            stack.edgeInsets.top = Theme.Spacing.md
        }
        stack.orientation = .vertical
        stack.spacing = Theme.Spacing.xs
        stack.alignment = .centerX
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    /// Colours are resolved per appearance, so a switch between light and dark styles again.
    private func restyle() {
        guard let textView, let storage = textView.textStorage else { return }
        EditorMarkdownStyler.invalidateColors()
        let whole = NSRange(location: 0, length: storage.length)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            storage.beginEditing()
            if let markdown {
                let text = storage.mutableString
                for index in markdown.lines.indices {
                    let look = EditorMarkdownStyler.style(
                        at: index, in: markdown, text: text, isRevealed: false, typography: .standard)
                    storage.setAttributes(look.base, range: markdown.lines[index].range)
                    for run in look.runs { storage.addAttributes(run.attributes, range: run.range) }
                }
            } else {
                storage.setAttributes(EditorTypography.standard.plainLook, range: whole)
            }
            storage.endEditing()
        }
    }
}
