import Foundation

/// The formatting a selection already carries; each flag means that toggle would remove it.
struct EditorFormatting: Sendable, Equatable {
    /// 1 to 6 when every heading-able line is that heading, 0 when every one is a paragraph.
    var headingLevel: Int?
    var inlineStyles: Set<EditorEditAction.InlineStyle>
    var isLink: Bool
    var isCodeBlock: Bool
    var isQuote: Bool
    var list: EditorEditAction.ListStyle?

    static let plain = EditorFormatting(
        headingLevel: nil, inlineStyles: [], isLink: false, isCodeBlock: false, isQuote: false, list: nil)
}
