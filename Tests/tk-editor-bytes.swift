import Foundation
import Testing

@testable import Tinycast

struct EditorBytesTests {
    static let bom = Data([0xEF, 0xBB, 0xBF])
    static let corpus: [(name: String, data: Data)] = [
        ("lf", Data("one\ntwo\n".utf8)),
        ("crlf", Data("one\r\ntwo\r\n".utf8)),
        ("cr", Data("one\rtwo\r".utf8)),
        ("no trailing newline", Data("one\ntwo".utf8)),
        ("bom", bom + Data("one\n".utf8)),
        ("nfd next to nfc", Data("e\u{301} \u{e9}\n".utf8)),
        ("emoji with zwj", Data("👨‍👩‍👧 👍🏽\n".utf8)),
        ("empty", Data()),
        ("one line", Data("x".utf8))
    ]

    @Test(arguments: corpus.map(\.name))
    func aUniformFileRoundTripsByteForByte(_ name: String) throws {
        let data = try #require(Self.corpus.first { $0.name == name }).data
        let decoded = try EditorFileBytes.decode(data)

        #expect(decoded.isEditable)
        #expect(!decoded.text.contains("\r"))
        #expect(EditorFileBytes.encode(decoded.text, hasBOM: decoded.hasBOM, lineEnding: decoded.lineEnding) == data)
    }

    @Test(arguments: [
        ("a\nb\n", EditorLineEnding.lf), ("a\r\nb\r\n", .crlf), ("a\rb\r", .cr), ("ab", .lf),
        ("a\r\nb\r\nc\n", .mixed(dominant: .crlf)), ("a\nb\nc\r", .mixed(dominant: .lf)),
        ("a\nb\r\n", .mixed(dominant: .lf))
    ])
    func theLineEndingIsCountedOnOpen(_ source: String, _ expected: EditorLineEnding) throws {
        #expect(try EditorFileBytes.decode(Data(source.utf8)).lineEnding == expected)
    }

    @Test func aMixedFileIsWrittenWithItsDominantEndingOnly() throws {
        let decoded = try EditorFileBytes.decode(Data("a\r\nb\r\nc\n".utf8))

        let written = EditorFileBytes.encode(decoded.text, hasBOM: false, lineEnding: decoded.lineEnding)

        #expect(written == Data("a\r\nb\r\nc\r\n".utf8))
    }

    @Test func aTerminatorPastedIntoTheBufferIsWrittenAsTheFilesOwn() {
        #expect(EditorFileBytes.encode("a\r\nb\rc\n", hasBOM: false, lineEnding: .lf) == Data("a\nb\nc\n".utf8))
    }

    @Test func invalidUTF8OpensButIsNotEditable() throws {
        let decoded = try EditorFileBytes.decode(Data([0x61, 0xFF, 0xFE, 0x62, 0x0A]))

        #expect(!decoded.isEditable)
        #expect(decoded.text.hasPrefix("a"))
    }

    @Test(arguments: [String.Encoding.utf16LittleEndian, .utf16BigEndian])
    func utf16OpensButIsNotEditable(_ encoding: String.Encoding) throws {
        let mark = encoding == .utf16LittleEndian ? Data([0xFF, 0xFE]) : Data([0xFE, 0xFF])
        let data = mark + (try #require("héllo\r\nworld".data(using: encoding)))

        let decoded = try EditorFileBytes.decode(data)

        #expect(!decoded.isEditable)
        #expect(decoded.text == "héllo\nworld")
    }

    @Test func aNulByteInTheFirstEightKilobytesIsRefusedAsBinary() {
        var data = Data(repeating: 0x61, count: 8000)
        data.append(0)

        #expect(throws: EditorFileBytes.Refusal.binary) { try EditorFileBytes.decode(data) }
    }

    @Test func aNulByteAfterTheSniffedPartDoesNotRefuseTheFile() throws {
        var data = Data(repeating: 0x61, count: EditorSizePolicy.binarySniffLength)
        data.append(0)

        #expect(try EditorFileBytes.decode(data).isEditable)
    }

    @Test func theSharedFixtureCountsFiveWordsAndThirtyThreeCharacters() {
        let stats = EditorTextStats.count("Zażółć gęślą jaźń — 👍🏽 #x [ ] 2026")

        #expect(stats == EditorTextStats(words: 5, characters: 33))
        #expect(EditorFooter.counts(stats) == "5 words · 33 characters")
    }

    @Test(arguments: [
        ("", 0, 0), ("\n\n", 0, 0), ("a\nb", 2, 2), ("— - *", 0, 5), ("e\u{301}", 1, 1), ("x1 2y\t3", 3, 7),
        ("**bold**", 1, 8)
    ])
    func countingFollowsTheContractAlgorithm(_ sample: (text: String, words: Int, characters: Int)) {
        #expect(
            EditorTextStats.count(sample.text) == EditorTextStats(words: sample.words, characters: sample.characters))
    }

    @Test(arguments: [
        (0, EditorSizePolicy.Tier.full), (2_097_152, .full), (2_097_153, .plainOnly), (20_971_520, .plainOnly),
        (20_971_521, .refused)
    ])
    func theSizeCapsSplitAtTwoAndTwentyMegabytes(_ bytes: Int, _ tier: EditorSizePolicy.Tier) {
        #expect(EditorSizePolicy.tier(bytes: bytes) == tier)
    }

    @Test(arguments: [
        ("md", EditorViewMode.rendered), ("MARKDOWN", .rendered), ("mkdn", .rendered), ("txt", .plain),
        ("log", .plain), ("", .plain)
    ])
    func theViewModeFollowsTheExtension(_ pathExtension: String, _ mode: EditorViewMode) {
        #expect(EditorViewMode.initial(pathExtension: pathExtension, tier: .full) == mode)
        #expect(EditorViewMode.initial(pathExtension: pathExtension, tier: .plainOnly) == .plain)
    }

    // MARK: - recent.json

    @Test func recentJSONIsVersionOneWithResolvedPathsKindsAndISODates() throws {
        var list = EditorRecentList()
        list.record(path: "/notes/a.md", kind: .note, openedAt: Date(timeIntervalSince1970: 1_796_523_600))

        let object = try #require(try JSONSerialization.jsonObject(with: list.encoded()) as? [String: Any])
        let items = try #require(object["items"] as? [[String: String]])

        #expect(object["version"] as? Int == 1)
        #expect(items == [["path": "/notes/a.md", "kind": "note", "openedAt": "2026-12-06T02:20:00Z"]])
        #expect(EditorRecentList.decode(try list.encoded()) == list)
    }

    @Test func theSpecsOwnExampleDecodes() {
        let json = #"""
            { "version": 1,
              "items": [ { "path": "/abs/resolved/path.md", "kind": "note", "openedAt": "2026-12-06T02:40:00Z" } ] }
            """#

        let list = EditorRecentList.decode(Data(json.utf8))

        #expect(list.items.map(\.path) == ["/abs/resolved/path.md"])
        #expect(list.items.first?.kind == .note)
        #expect(list.items.first?.openedAt == Date(timeIntervalSince1970: 1_796_524_800))
    }

    @Test func recentFilesAreNewestFirstOncePerPathAndCappedAtFifty() {
        var list = EditorRecentList()
        for index in 0..<60 {
            list.record(path: "/f/\(index).txt", kind: .external, openedAt: Date(timeIntervalSince1970: 0))
        }
        list.record(path: "/f/30.txt", kind: .external, openedAt: Date(timeIntervalSince1970: 1))

        #expect(list.items.count == EditorRecentList.cap)
        #expect(list.items.first?.path == "/f/30.txt")
        #expect(list.items.count { $0.path == "/f/30.txt" } == 1)
        #expect(!list.items.contains { $0.path == "/f/9.txt" })
    }

    @Test(arguments: [#"{"version":2,"items":[]}"#, "not json", #"{"items":[]}"#])
    func anotherSchemaReadsAsEmpty(_ json: String) {
        #expect(EditorRecentList.decode(Data(json.utf8)) == EditorRecentList())
    }

    @Test func theStoreWritesTheFileOnlyWhenTheListChanges() throws {
        let scratch = try ScratchDirectory("editor-recent")
        let store = EditorRecentStore(url: scratch.url.appending(path: "state/recent.json"))

        store.update { $0.remove(path: "/nothing") }
        #expect(!FileManager.default.fileExists(atPath: store.url.path))

        store.update { $0.record(path: "/a.md", kind: .external, openedAt: Date(timeIntervalSince1970: 0)) }
        #expect(store.load().items.map(\.path) == ["/a.md"])
    }
}
