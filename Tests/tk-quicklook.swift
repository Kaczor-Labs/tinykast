import AppKit
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct QuickLookTests {
    typealias Policy = QuickLookPreviewPolicy

    struct Sized: Sendable {
        let bytes: Int
        let pathExtension: String
        let plan: Policy.Plan

        static let all = [
            Sized(bytes: 0, pathExtension: "md", plan: .rendered),
            Sized(bytes: 2_097_152, pathExtension: "MARKDOWN", plan: .rendered),
            Sized(bytes: 2_097_152, pathExtension: "txt", plan: .plain),
            Sized(bytes: 2_097_153, pathExtension: "md", plan: .prefix(bytes: 2_097_152)),
            Sized(bytes: 20_971_520, pathExtension: "txt", plan: .prefix(bytes: 2_097_152)),
            Sized(bytes: 20_971_521, pathExtension: "md", plan: .tooLarge)
        ]
    }

    @Test(arguments: Sized.all)
    func thePlanFollowsTheEditorsSizeTiersAndTheExtension(_ file: Sized) {
        #expect(Policy.plan(bytes: file.bytes, pathExtension: file.pathExtension) == file.plan)
    }

    @Test func aPrefixEndsAtItsLastWholeLineAndNeverPassesItsLimit() {
        let data = Data("one\ntwo\nthr".utf8)

        #expect(Policy.content(of: data, plan: .prefix(bytes: 9)) == .plain("one\ntwo\n", isPrefix: true))
        #expect(Policy.content(of: data, plan: .plain) == .plain("one\ntwo\nthr", isPrefix: false))
        #expect(Policy.content(of: data, plan: .rendered) == .rendered("one\ntwo\nthr"))
    }

    @Test func bytesThatAreNotTextBecomeANoticeAndCRLFReadsAsLines() {
        #expect(Policy.content(of: Data([0x50, 0x4B, 0x00, 0x04]), plan: .plain) == .notice(.notText))
        #expect(Policy.content(of: Data("a\r\nb".utf8), plan: .plain) == .plain("a\nb", isPrefix: false))
        #expect(Policy.content(of: Data("ignored".utf8), plan: .tooLarge) == .notice(.tooLarge))
    }

    @Test func theReaderTakesNoMoreThanThePlanAllows() throws {
        let scratch = try ScratchDirectory("quicklook-reader")
        let markdown = scratch.url.appendingPathComponent("a.md")
        let text = scratch.url.appendingPathComponent("a.txt")
        let large = scratch.url.appendingPathComponent("large.md")
        let huge = scratch.url.appendingPathComponent("huge.txt")
        try Data("# Title\n".utf8).write(to: markdown)
        try Data("# Title\n".utf8).write(to: text)
        let line = Data("0123456789abcdef0123456789abcde\n".utf8)
        try Data((0..<(3 * 32_768)).flatMap { _ in line }).write(to: large)
        #expect(FileManager.default.createFile(atPath: huge.path, contents: nil))
        #expect(truncate(huge.path, 20_971_521) == 0)

        #expect(QuickLookPreviewReader.content(of: markdown) == .rendered("# Title\n"))
        #expect(QuickLookPreviewReader.content(of: text) == .plain("# Title\n", isPrefix: false))
        #expect(QuickLookPreviewReader.content(of: huge) == .notice(.tooLarge))
        #expect(QuickLookPreviewReader.content(of: scratch.url) == .notice(.unreadable))
        let missing = scratch.url.appendingPathComponent("none.md")
        #expect(QuickLookPreviewReader.content(of: missing) == .notice(.unreadable))
        guard case .plain(let shown, isPrefix: true) = QuickLookPreviewReader.content(of: large) else {
            Issue.record("a 3 MB file must be shown as a prefix")
            return
        }
        #expect(shown.utf8.count == 2_097_152)
    }

    @Test func anEmptyFileIsShownEmptyNotAsUnreadable() throws {
        let scratch = try ScratchDirectory("quicklook-empty")
        let empty = scratch.url.appendingPathComponent("empty.md")
        #expect(FileManager.default.createFile(atPath: empty.path, contents: nil))

        #expect(QuickLookPreviewReader.content(of: empty) == .rendered(""))
    }

    @Test func aSecondFileReplacesThePageOfTheFirstAndACancelledOneChangesNothing() async throws {
        let scratch = try ScratchDirectory("quicklook-reuse")
        let first = scratch.url.appendingPathComponent("first.md")
        let second = scratch.url.appendingPathComponent("second.md")
        try Data("# First\n".utf8).write(to: first)
        try Data("# Second\n".utf8).write(to: second)
        let panel = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))

        await QuickLookPreviewView.present(first, in: panel)
        await QuickLookPreviewView.present(second, in: panel)
        #expect(panel.subviews.map { ($0 as? QuickLookPreviewView)?.content } == [.rendered("# Second\n")])

        let cancelled = Task { await QuickLookPreviewView.present(first, in: panel) }
        cancelled.cancel()
        await cancelled.value
        #expect(panel.subviews.map { ($0 as? QuickLookPreviewView)?.content } == [.rendered("# Second\n")])
    }

    @Test func aMarkdownPreviewIsStyledLikeTheEditorAndATextPreviewIsNot() throws {
        let source = "# Title\n\n- [x] done\n\n```\ncode\n```\n\n> quote\n"
        let rendered = QuickLookPreviewView(.rendered(source))
        let plain = QuickLookPreviewView(.plain(source, isPrefix: false))
        let renderedText = try #require(rendered.textView)
        let plainText = try #require(plain.textView)
        let storage = try #require(renderedText.textStorage)
        let plainStorage = try #require(plainText.textStorage)

        #expect(renderedText.textLayoutManager != nil && !renderedText.isEditable)
        #expect(renderedText.string == source && plainText.string == source)
        #expect(storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont == EditorTypography.standard.heading(1))
        let code = (source as NSString).range(of: "code").location
        #expect(storage.attribute(.editorBlockDecoration, at: code, effectiveRange: nil) != nil)
        #expect(plainStorage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont == EditorTypography.standard.plain)
        #expect(plainStorage.attribute(.editorBlockDecoration, at: code, effectiveRange: nil) == nil)
    }

    @Test func aNoticeAndAPrefixSayWhatIsShown() {
        let notice = QuickLookPreviewView(.notice(.tooLarge))
        let prefix = QuickLookPreviewView(.plain("text\n", isPrefix: true))

        #expect(notice.textView == nil)
        #expect(Self.labels(in: notice) == ["Too large to preview (over 20 MB)"])
        #expect(Self.labels(in: prefix) == ["Showing the first 2 MB of this file"])
        #expect(QuickLookPreviewView.message(for: .notText) == "Not a text file")
    }

    @Test func theSwitchTellsMacOSOnceAndRetriesAfterAFailure() async throws {
        let scratch = try ScratchDefaults("quicklook-election")
        let values = TinykastValueStore(defaults: scratch.defaults)
        let calls = Calls()
        let election = QuickLookElection(
            extensionID: "app.example.quicklook", values: values,
            runTool: { await calls.record($0, $1) })

        await calls.set(succeeds: false)
        await election.apply(isOn: false).value
        #expect(values.string(QuickLookElection.valueKey) == nil)
        await calls.set(succeeds: true)
        await election.apply(isOn: false).value
        await election.apply(isOn: false).value
        await election.apply(isOn: true, after: election.apply(isOn: false)).value
        await election.apply(isOn: true).value

        let ignore = ["/usr/bin/pluginkit", "-e", "ignore", "-i", "app.example.quicklook"]
        let use = ["/usr/bin/pluginkit", "-e", "use", "-i", "app.example.quicklook"]
        #expect(await calls.all == [ignore, ignore, use])
        #expect(values.string(QuickLookElection.valueKey) == "use")
    }

    @Test func aHostWithTheSwitchOffSaysSoAtStartAndTheSwitchFlipsIt() async throws {
        let scratch = try ScratchDefaults("quicklook-host")
        let calls = Calls()
        let host = TinykastHost(
            addons: [QuickLookAddon.self], defaults: scratch.defaults, runTool: { await calls.record($0, $1) })
        let stored: @MainActor @Sendable () -> String? = {
            _ = host.values.revision
            return host.values.string(QuickLookElection.valueKey)
        }

        host.start()
        await Self.until { stored() == "ignore" }
        #expect(host.slots[0].context.module == nil)
        host.switchStore.set(QuickLookAddon.switchID, on: true)
        await Self.until { stored() == "use" }
        host.stop()
        host.start()
        host.switchStore.set(QuickLookAddon.switchID, on: false)
        await Self.until { stored() == "ignore" }
        host.stop()

        #expect(await calls.all.map { $0[2] } == ["ignore", "use", "ignore"])
    }

    private static func until(_ condition: @escaping @MainActor @Sendable () -> Bool) async {
        for await met in Observations({ condition() }) where met { return }
    }

    private static func labels(in view: NSView) -> [String] {
        view.subviews.flatMap { subview -> [String] in
            if let label = subview as? NSTextField, !(subview is NSTextView) { return [label.stringValue] }
            return labels(in: subview)
        }
    }

    actor Calls {
        private(set) var all: [[String]] = []
        private var succeeds = true

        func set(succeeds: Bool) { self.succeeds = succeeds }

        func record(_ tool: String, _ arguments: [String]) -> Bool {
            all.append([tool] + arguments)
            return succeeds
        }
    }
}
