import AppKit

/// The editor's fonts for one body size; a zoom builds a new value, so no window shares a global.
@MainActor
struct EditorTypography {
    typealias Attributes = [NSAttributedString.Key: Any]

    static let defaultBodySize: CGFloat = 15
    static let bodySizes: ClosedRange<CGFloat> = 10...32
    static let standard = EditorTypography(bodySize: defaultBodySize)
    /// Small enough that a hidden marker leaves no visible gap, while staying a real glyph run.
    static let hidden = NSFont.systemFont(ofSize: 0.01)

    let bodySize: CGFloat
    let body: NSFont
    let inlineCode: NSFont
    let codeBlock: NSFont
    private let headings: [NSFont]
    /// The base every rendered line starts from, and what newly typed text carries.
    let literal: Attributes
    /// Plain view: monospace, every character as typed.
    let plainLook: Attributes
    let hiddenEmptyListMarker: Attributes
    let listSlot: CGFloat

    init(bodySize: CGFloat) {
        let size = min(max(bodySize, Self.bodySizes.lowerBound), Self.bodySizes.upperBound)
        self.bodySize = size
        body = .systemFont(ofSize: size)
        headings = [
            .systemFont(ofSize: (size * 26 / 15).rounded(), weight: .bold),
            .systemFont(ofSize: (size * 22 / 15).rounded(), weight: .bold),
            .systemFont(ofSize: (size * 17 / 15).rounded(), weight: .semibold),
        ]
        inlineCode = .monospacedSystemFont(ofSize: size, weight: .regular)
        codeBlock = .monospacedSystemFont(ofSize: size - 1, weight: .regular)
        let text = NSColor(Theme.Colors.noteText)
        literal = [.font: body, .foregroundColor: text]
        plainLook = [.font: codeBlock, .foregroundColor: text]
        hiddenEmptyListMarker = [.font: body, .foregroundColor: NSColor.clear]
        listSlot = EditorCheckboxGeometry.slot(bodyPointSize: size)
    }

    /// Plain view's font, and the large-file view's.
    var plain: NSFont { codeBlock }

    /// Levels 4 to 6 share the third heading's style.
    func heading(_ level: Int) -> NSFont { headings[min(max(level, 1), 3) - 1] }

    func inlineCode(matching font: NSFont) -> NSFont {
        font.pointSize == body.pointSize
            ? inlineCode : NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
    }

    static func adding(_ traits: NSFontDescriptor.SymbolicTraits, to font: NSFont) -> NSFont {
        let current = font.fontDescriptor.symbolicTraits
        let descriptor = font.fontDescriptor.withSymbolicTraits(current.union(traits))
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }
}
