import AppKit

/// The editor's fonts, all scaled from one body size that the zoom commands move.
@MainActor
enum EditorMarkdownTypography {
    static let defaultBodySize: CGFloat = 15
    static let bodySizes: ClosedRange<CGFloat> = 10...32

    /// One size for every window, since zoom is remembered per app.
    static var bodySize = defaultBodySize {
        didSet {
            if bodySize != oldValue { fonts = Fonts(bodySize) }
        }
    }

    private struct Fonts {
        let body: NSFont
        let heading1: NSFont
        let heading2: NSFont
        let heading3: NSFont
        let inlineCode: NSFont
        let codeBlock: NSFont

        init(_ size: CGFloat) {
            body = .systemFont(ofSize: size)
            heading1 = .systemFont(ofSize: (size * 26 / 15).rounded(), weight: .bold)
            heading2 = .systemFont(ofSize: (size * 22 / 15).rounded(), weight: .bold)
            heading3 = .systemFont(ofSize: (size * 17 / 15).rounded(), weight: .semibold)
            inlineCode = .monospacedSystemFont(ofSize: size, weight: .regular)
            codeBlock = .monospacedSystemFont(ofSize: size - 1, weight: .regular)
        }
    }

    private static var fonts = Fonts(defaultBodySize)

    static var body: NSFont { fonts.body }
    static var inlineCode: NSFont { fonts.inlineCode }
    static var codeBlock: NSFont { fonts.codeBlock }
    /// Plain view's font, and the large-file view's.
    static var plain: NSFont { fonts.codeBlock }
    /// Small enough that a hidden marker leaves no visible gap, while staying a real glyph run.
    static let hidden = NSFont.systemFont(ofSize: 0.01)

    /// Levels 4 to 6 share the third heading's style.
    static func heading(_ level: Int) -> NSFont {
        switch level {
        case 1: fonts.heading1
        case 2: fonts.heading2
        default: fonts.heading3
        }
    }

    static func adding(_ traits: NSFontDescriptor.SymbolicTraits, to font: NSFont) -> NSFont {
        let current = font.fontDescriptor.symbolicTraits
        let descriptor = font.fontDescriptor.withSymbolicTraits(current.union(traits))
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }

    static func inlineCode(matching font: NSFont) -> NSFont {
        font.pointSize == body.pointSize
            ? inlineCode : NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
    }
}
