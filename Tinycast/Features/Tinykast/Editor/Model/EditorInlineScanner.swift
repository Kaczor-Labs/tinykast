import Foundation

/// Finds the inline spans of one line's content; the parser never hands it more than one line.
struct EditorInlineScanner {
    let units: [UInt16]

    private typealias Unit = EditorMarkdownParser.Unit

    /// A bare URL is recognised only when it states its scheme, never from a bare domain.
    static let webPrefixes = ["https://", "http://"]

    /// GFM's trailing punctuation that never belongs to a bare URL.
    private static let autolinkTrailing: Set<UInt16> = Set(".,;:!?*_~".utf16)

    /// Sorted by location, outer spans before inner ones.
    func inlines(in content: Range<Int>) -> [EditorMarkdown.Inline] {
        guard units[content].contains(where: Self.mayStartInline) else { return [] }
        return scan(content, inLabel: false).sorted {
            ($0.range.location, -$0.range.length) < ($1.range.location, -$1.range.length)
        }
    }

    private static func mayStartInline(_ unit: UInt16) -> Bool {
        switch unit {
        case Unit.asterisk, Unit.underscore, Unit.tilde, Unit.backtick, Unit.openBracket,
            Unit.backslash, Unit.colon:
            true
        default:
            false
        }
    }

    private func scan(_ content: Range<Int>, inLabel: Bool) -> [EditorMarkdown.Inline] {
        var found: [EditorMarkdown.Inline] = []
        var blocked = [Bool](repeating: false, count: content.count)
        func block(_ range: Range<Int>) {
            for index in range.clamped(to: content) { blocked[index - content.lowerBound] = true }
        }
        lazy var closers = matchingClosers(in: content)
        lazy var backtickRuns = BacktickRuns(units, in: content)
        var index = content.lowerBound
        while index < content.upperBound {
            let unit = units[index]
            if unit == Unit.backslash, index + 1 < content.upperBound,
                Unit.isASCIIPunctuation(units[index + 1])
            {
                block(index..<index + 2)
                index += 2
            } else if unit == Unit.backtick {
                let span = codeSpan(at: index, in: content, runs: &backtickRuns)
                if let inline = span.inline { found.append(inline) }
                block(index..<span.end)
                index = span.end
            } else if unit == Unit.openBracket, !inLabel, let link = link(at: index, in: content, closers: closers) {
                let isImage = index > content.lowerBound && units[index - 1] == Unit.exclamation
                if isImage {
                    block((index - 1)..<link.end)
                } else {
                    let label = (index + 1)..<link.labelEnd
                    found.append(
                        EditorMarkdown.Inline(
                            kind: .link(destination: link.destination),
                            range: NSRange(index..<link.end), contentRange: NSRange(label),
                            markerRanges: [
                                NSRange(location: index, length: 1), NSRange(link.labelEnd..<link.end)
                            ]))
                    found += scan(label, inLabel: true)
                    block(index..<link.end)
                }
                index = link.end
            } else if !inLabel, let end = autolinkEnd(at: index, in: content) {
                found.append(
                    EditorMarkdown.Inline(
                        kind: .autolink, range: NSRange(index..<end), contentRange: NSRange(index..<end),
                        markerRanges: []))
                block(index..<end)
                index = end
            } else {
                index += 1
            }
        }
        return found + emphasis(in: content, blocked: blocked)
    }

    // MARK: - Code, links, bare URLs

    /// An unclosed backtick run is plain text, and its end is still where scanning resumes.
    private func codeSpan(
        at start: Int, in content: Range<Int>, runs: inout BacktickRuns
    ) -> (inline: EditorMarkdown.Inline?, end: Int) {
        let openEnd = runEnd(of: Unit.backtick, from: start, in: content)
        let length = openEnd - start
        guard let index = runs.next(length: length, from: openEnd) else { return (nil, openEnd) }
        let closeEnd = index + length
        let inline = EditorMarkdown.Inline(
            kind: .code, range: NSRange(start..<closeEnd), contentRange: NSRange(openEnd..<index),
            markerRanges: [NSRange(start..<openEnd), NSRange(index..<closeEnd)])
        return (inline, closeEnd)
    }

    /// Every backtick run by length, read left to right, so an unclosed run never rescans the line.
    private struct BacktickRuns {
        private var starts: [Int: [Int]] = [:]
        private var cursors: [Int: Int] = [:]

        init(_ units: [UInt16], in content: Range<Int>) {
            var index = content.lowerBound
            while index < content.upperBound {
                guard units[index] == Unit.backtick else {
                    index += 1
                    continue
                }
                var end = index + 1
                while end < content.upperBound, units[end] == Unit.backtick { end += 1 }
                starts[end - index, default: []].append(index)
                index = end
            }
        }

        /// Callers ask with a rising `index`, so each length's cursor only moves forward.
        mutating func next(length: Int, from index: Int) -> Int? {
            guard let list = starts[length] else { return nil }
            var cursor = cursors[length, default: 0]
            while cursor < list.count, list[cursor] < index { cursor += 1 }
            cursors[length] = cursor
            return cursor < list.count ? list[cursor] : nil
        }
    }

    /// One pass pairs every `[` and `(` with its closer, so an unclosed one never rescans the line.
    private func matchingClosers(in content: Range<Int>) -> [Int: Int] {
        var closers: [Int: Int] = [:]
        var brackets: [Int] = []
        var parentheses: [Int] = []
        var index = content.lowerBound
        while index < content.upperBound {
            switch units[index] {
            case Unit.backslash: index += 1
            case Unit.openBracket: brackets.append(index)
            case Unit.closeBracket: if let open = brackets.popLast() { closers[open] = index }
            case Unit.openParen: parentheses.append(index)
            case Unit.closeParen: if let open = parentheses.popLast() { closers[open] = index }
            case let unit where Unit.isWhitespace(unit): parentheses.removeAll()
            default: break
            }
            index += 1
        }
        return closers
    }

    private func link(
        at open: Int, in content: Range<Int>, closers: [Int: Int]
    ) -> (labelEnd: Int, end: Int, destination: String)? {
        guard let labelEnd = closers[open], labelEnd + 1 < content.upperBound,
            units[labelEnd + 1] == Unit.openParen, let close = closers[labelEnd + 1]
        else { return nil }
        let destination = String(decoding: units[(labelEnd + 2)..<close], as: UTF16.self)
        return (labelEnd, close + 1, destination)
    }

    private func autolinkEnd(at start: Int, in content: Range<Int>) -> Int? {
        guard units[start] | 0x20 == 0x68 else { return nil }
        if start > content.lowerBound, Unit.isAlphanumeric(units[start - 1]) { return nil }
        guard
            let schemeEnd = Self.webPrefixes.lazy.compactMap({
                matchesIgnoringCase($0, at: start, in: content)
            }).first
        else { return nil }
        var end =
            units[schemeEnd..<content.upperBound].firstIndex(where: Unit.isWhitespace)
            ?? content.upperBound
        let opens = units[start..<end].count { $0 == Unit.openParen }
        var closes = units[start..<end].count { $0 == Unit.closeParen }
        while end > schemeEnd {
            let last = units[end - 1]
            if Self.autolinkTrailing.contains(last) {
                end -= 1
            } else if last == Unit.closeParen, closes > opens {
                end -= 1
                closes -= 1
            } else {
                break
            }
        }
        return end > schemeEnd ? end : nil
    }

    private func matchesIgnoringCase(_ prefix: String, at start: Int, in content: Range<Int>) -> Int? {
        var index = start
        for expected in prefix.utf16 {
            guard index < content.upperBound, units[index] | 0x20 == expected | 0x20 else { return nil }
            index += 1
        }
        return index
    }

    private func runEnd(of unit: UInt16, from start: Int, in content: Range<Int>) -> Int {
        units[start..<content.upperBound].firstIndex { $0 != unit } ?? content.upperBound
    }

    // MARK: - Emphasis and strikethrough

    private struct DelimiterRun {
        let marker: UInt16
        var start: Int
        var end: Int
        /// The open run of the same marker beneath this one, so no closer searches the whole stack.
        var below: Int?
        var length: Int { end - start }
    }

    /// Delimiter runs pair with the nearest open run of the same character, as in CommonMark.
    private func emphasis(in content: Range<Int>, blocked: [Bool]) -> [EditorMarkdown.Inline] {
        var found: [EditorMarkdown.Inline] = []
        var openers: [DelimiterRun] = []
        var top: [UInt16: Int] = [:]
        var index = content.lowerBound
        while index < content.upperBound {
            let marker = units[index]
            guard !blocked[index - content.lowerBound],
                marker == Unit.asterisk || marker == Unit.underscore || marker == Unit.tilde
            else {
                index += 1
                continue
            }
            var end = index + 1
            while end < content.upperBound, units[end] == marker, !blocked[end - content.lowerBound] {
                end += 1
            }
            defer { index = end }
            if marker == Unit.tilde, end - index != 2 { continue }

            let before = index > content.lowerBound ? units[index - 1] : nil
            let after = end < content.upperBound ? units[end] : nil
            var canOpen = after.map { !Unit.isWhitespace($0) } ?? false
            var canClose = before.map { !Unit.isWhitespace($0) } ?? false
            if marker == Unit.underscore {
                canOpen = canOpen && !(before.map(Unit.isAlphanumeric) ?? false)
                canClose = canClose && !(after.map(Unit.isAlphanumeric) ?? false)
            }

            var run = DelimiterRun(marker: marker, start: index, end: end)
            if run.length > 3, canOpen != canClose {
                if canOpen { run.start = run.end - 3 } else { run.end = run.start + 3 }
            }
            while canClose, run.length > 0, let openerIndex = top[marker] {
                var opener = openers[openerIndex]
                let use = marker == Unit.tilde ? 2 : min(opener.length, run.length, 3)
                let open = (opener.end - use)..<opener.end
                let close = run.start..<(run.start + use)
                found.append(
                    EditorMarkdown.Inline(
                        kind: Self.emphasisKind(marker: marker, length: use),
                        range: NSRange(open.lowerBound..<close.upperBound),
                        contentRange: NSRange(open.upperBound..<close.lowerBound),
                        markerRanges: [NSRange(open), NSRange(close)]))
                opener.end -= use
                run.start += use
                for (other, first) in top where first > openerIndex {
                    var below: Int? = first
                    while let current = below, current > openerIndex { below = openers[current].below }
                    top[other] = below
                }
                openers.removeSubrange((openerIndex + 1)..<openers.count)
                if opener.length > 0 {
                    openers[openerIndex] = opener
                } else {
                    openers.removeLast()
                    top[marker] = opener.below
                }
            }
            if canOpen, run.length > 0 {
                run.below = top[marker]
                top[marker] = openers.count
                openers.append(run)
            }
        }
        return found
    }

    private static func emphasisKind(marker: UInt16, length: Int) -> EditorMarkdown.Inline.Kind {
        guard marker != Unit.tilde else { return .strikethrough }
        switch length {
        case 1: return .emphasis
        case 2: return .strong
        default: return .strongEmphasis
        }
    }
}
