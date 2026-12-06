import Foundation
import Testing

@testable import Tinycast

struct EditorMarkdownTests {
    /// Lines that open, close and depend on one another, so a wrong window shows as a difference.
    private static let lines = [
        "# Heading", "plain text", "more *text* here", "", "- item", "  - nested", "    - deeper", "1. one",
        "- [ ] task", "- [x] done", "> quote", "```", "```swift", "~~~", "let x = 1", "| a | b |", "| - | - |",
        "| 1 | 2 |", "---", "   ", "\ttabbed", "text\r", "- "
    ]

    private struct Generator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state
        }
    }

    @Test(arguments: 0..<24)
    func anIncrementalReparseEqualsAFullParseAfterEveryEdit(_ seed: UInt64) throws {
        var generator = Generator(state: seed &+ 99)
        var source = (0..<Int.random(in: 0...30, using: &generator))
            .map { _ in Self.lines.randomElement(using: &generator) ?? "" }
            .joined(separator: "\n")
        var markdown = EditorMarkdownParser.parse(source)

        for _ in 0..<60 {
            let units = Array(source.utf16)
            let location = Int.random(in: 0...units.count, using: &generator)
            let length = Int.random(in: 0...min(units.count - location, 12), using: &generator)
            let pieces = (0..<Int.random(in: 0...2, using: &generator)).map { _ in
                Bool.random(using: &generator)
                    ? (Self.lines.randomElement(using: &generator) ?? "") + "\n"
                    : String(["a", " ", "\n", "`", "-", "#", "|", ">", "[", "]", "\r"].randomElement(using: &generator) ?? "")
            }
            let inserted = Array(pieces.joined().utf16)
            var next = units
            next.replaceSubrange(location..<(location + length), with: inserted)
            source = String(decoding: next, as: UTF16.self)

            let replaced = markdown.replace(NSRange(location: location, length: length), with: inserted)
            let change = try #require(replaced)

            let full = EditorMarkdownParser.parse(units: next)
            #expect(markdown == full, "seed \(seed), edit at \(location) length \(length)")
            #expect(change.new.upperBound <= markdown.lines.count)
            guard markdown == full else { return }
        }
    }

    @Test func typingInALongDocumentReadsOnlyTheParagraphsAroundTheCaret() throws {
        let paragraph = "A line of prose with *emphasis*.\nAnd a second line.\n\n"
        let source = String(repeating: paragraph, count: 2000)
        var markdown = EditorMarkdownParser.parse(source)
        let middle = (paragraph.utf16.count * 1000) + 3

        let replaced = markdown.replace(NSRange(location: middle, length: 0), with: Array("x".utf16))
        let change = try #require(replaced)

        #expect(change.new.count <= 6)
        #expect(change.old.count == change.new.count)
    }

    @Test(arguments: [
        ("**a** _b_ ***c*** ~~d~~", ["strong a", "emphasis b", "strongEmphasis c", "strikethrough d"]),
        ("``a ` **b**`` `c` \\`d`", ["code a ` **b**", "code c"]),
        ("see [**a** b](https://x.com/(y)) [c](d e) now", ["link(destination: \"https://x.com/(y)\") **a** b", "strong a"]),
        ("go https://a.com/x. or (http://b.org/p_(1)), ok", ["autolink https://a.com/x", "autolink http://b.org/p_(1)"])
    ])
    func validInlineMarkdownKeepsItsSpans(source: String, expected: [String]) throws {
        let markdown = EditorMarkdownParser.parse(source)
        let line = try #require(markdown.lines.first)
        let spans = markdown.inlines(of: line).map { "\($0.kind) \((source as NSString).substring(with: $0.contentRange))" }
        #expect(spans == expected)
    }

    @Test(arguments: [
        String(repeating: "[", count: 80_000), "x" + String(repeating: "*", count: 80_000),
        String(repeating: "*a ", count: 40_000) + String(repeating: "a~~ ", count: 20_000),
        String(repeating: "\\``", count: 40_000), String(repeating: "[](", count: 8_000),
        "http://a" + String(repeating: ")", count: 80_000)
    ])
    func unclosedDelimitersScanALongLineInLinearTime(source: String) throws {
        let markdown = EditorMarkdownParser.parse(source)
        let line = try #require(markdown.lines.first)
        #expect(line.kind == .paragraph)
        let elapsed = ContinuousClock().measure { _ = markdown.inlines(of: line) }
        #expect(elapsed < .seconds(1))
    }

    @Test func anEditOutsideTheSourceIsRefused() {
        var markdown = EditorMarkdownParser.parse("abc")

        #expect(markdown.replace(NSRange(location: 2, length: 5), with: []) == nil)
    }

    @Test func commandEnterFlipsEveryTaskTheSelectionTouchesAndNothingElse() throws {
        let source = "- [ ] one\ntext\n- [x] two\n- [ ] three\n"
        let text = source as NSString
        let selection = NSRange(location: 2, length: text.range(of: "two").location)

        let plan = try #require(
            EditorMarkdownEditing.plan(
                .toggleTaskState, text: text, selection: selection, markdown: EditorMarkdownParser.parse(source)))

        #expect(text.replacingCharacters(in: plan.range, with: plan.replacement) == "- [x] one\ntext\n- [ ] two\n- [ ] three\n")
        #expect(plan.selection == selection)
    }

    @Test func commandEnterDoesNothingOffATaskLine() {
        let source = "plain\n- bullet\n"

        let plan = EditorMarkdownEditing.plan(
            .toggleTaskState, text: source as NSString, selection: NSRange(location: 0, length: source.utf16.count),
            markdown: EditorMarkdownParser.parse(source))

        #expect(plan == nil)
    }

    @Test func theTaskListCommandMakesAnUncheckedTask() throws {
        let source = "buy milk"

        let plan = try #require(
            EditorMarkdownEditing.plan(
                .toggleList(.task), text: source as NSString, selection: NSRange(location: 0, length: 0),
                markdown: EditorMarkdownParser.parse(source)))

        #expect((source as NSString).replacingCharacters(in: plan.range, with: plan.replacement) == "- [ ] buy milk")
    }
}
