import Foundation

/// A document's Markdown as ranged lines; one line is one TextKit paragraph and one restyle unit.
struct EditorMarkdown: Sendable, Equatable {
    struct Line: Sendable, Equatable {
        enum Kind: Sendable, Equatable {
            case blank
            case paragraph
            case heading(level: Int)
            case bullet
            case ordered(number: Int)
            case task(checked: Bool)
            case quote(depth: Int)
            case rule
            case fenceOpen(language: String?)
            case fenceClose
            case code
            /// A row of a GFM table, which stays literal: no inline spans, no block syntax.
            case table

            var isList: Bool {
                switch self {
                case .bullet, .ordered, .task: true
                default: false
                }
            }

            /// A table is found among consecutive paragraphs, so both count as one run.
            var isTableCandidate: Bool { self == .paragraph || self == .table }

            var isFenced: Bool {
                switch self {
                case .fenceOpen, .fenceClose, .code: true
                default: false
                }
            }
        }

        var kind: Kind
        /// The whole line including its terminator, so ranges tile the source with no gaps.
        var range: NSRange
        /// The line without leading block syntax and without its terminator.
        var contentRange: NSRange
        /// Leading indentation plus block marker plus the space after it; nil when there is none.
        var markerRange: NSRange?
        /// The three characters `[ ]` or `[x]` of a task; nil otherwise.
        var checkboxRange: NSRange?
        /// List nesting depth from the indent stack, 0 for top level and for non-list lines.
        var level: Int

        mutating func shift(by delta: Int) {
            range.location += delta
            contentRange.location += delta
            markerRange?.location += delta
            checkboxRange?.location += delta
        }
    }

    struct Inline: Sendable, Equatable {
        enum Kind: Sendable, Equatable {
            case strong, emphasis, strongEmphasis, strikethrough, code
            case link(destination: String)
            case autolink
        }

        let kind: Kind
        let range: NSRange
        let contentRange: NSRange
        /// Every syntax run to hide: opening and closing delimiters, and `](url)` for a link.
        let markerRanges: [NSRange]
    }

    /// What opened a fenced block, which is all a later line needs to know to close it.
    struct Fence: Sendable, Equatable {
        let marker: UInt16
        let length: Int
    }

    /// The source the lines were parsed from; an edit splices it in place rather than copying it.
    var units: [UInt16]
    var lines: [Line]
    /// Line index ranges of fenced blocks, open line through close line (or last line if unclosed).
    var fenceBlocks: [ClosedRange<Int>]
    /// One per fenced block, in the same order.
    var fences: [Fence]

    static let empty = EditorMarkdown(units: [], lines: [], fenceBlocks: [], fences: [])

    /// Scanned on demand: every consumer wants one line, and storing all of them costs more.
    func inlines(of line: Line) -> [Inline] {
        switch line.kind {
        case .paragraph, .heading, .quote, .bullet, .ordered, .task:
            EditorInlineScanner(units: units)
                .inlines(in: line.contentRange.location..<NSMaxRange(line.contentRange))
        default:
            []
        }
    }

    /// Binary search; the parser's trailing empty line is what a caret at the very end lands on.
    func lineIndex(at location: Int) -> Int? {
        guard let last = lines.last, 0...NSMaxRange(last.range) ~= location else { return nil }
        var low = 0
        var high = lines.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lines[middle].range.location <= location {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return low
    }

    /// An empty range touches its own line; a range ending at a line start does not reach it.
    func lineIndexes(intersecting range: NSRange) -> Range<Int> {
        guard let first = lineIndex(at: range.location) else { return 0..<0 }
        guard range.length > 0, let last = lineIndex(at: NSMaxRange(range) - 1) else {
            return first..<(first + 1)
        }
        return first..<(max(first, last) + 1)
    }
}
