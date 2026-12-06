import Foundation
import Testing

@testable import Tinycast

@MainActor
struct CopyPathTests {
    @MainActor
    private final class Desk {
        var finderIsFront = true
        var files: Result<[URL], any Error> = .success([])
        var copied: [String] = []
        var log: [String] = []
        var messages: [String] = []
        var confirms: [String] = []
        var opened = 0
    }

    private static let folder = URL(filePath: "/Volumes/Data/My Folder/", directoryHint: .isDirectory)
    private static let quoteFile = URL(filePath: "/tmp/it's here.txt")

    private let desk = Desk()
    private let scratch: ScratchDefaults
    private let module: CopyPathModule

    init() throws {
        scratch = try ScratchDefaults("tinykast-copy-path")
        let desk = desk
        var feedback = TinykastFeedback()
        feedback.message = { text, _ in desk.messages.append(text) }
        feedback.confirm = { title, _, _ in
            desk.confirms.append(title)
            return true
        }
        var services = TinykastServices()
        services.prepareClipboardWrite = { desk.log.append("prepare") }
        let context = TinykastContext(
            switchStore: TinykastSwitchStore(defaults: scratch.defaults, switches: CopyPathAddon.switches),
            values: TinykastValueStore(defaults: scratch.defaults), feedback: feedback, services: services,
            hub: .unavailable, now: { Date(timeIntervalSince1970: 0) }, onTapsChanged: {}, onCommandsChanged: {})
        module = CopyPathModule(
            context: context,
            system: CopyPathSystem(
                finderIsFront: { desk.finderIsFront },
                files: { try await MainActor.run { try desk.files.get() } },
                copy: { text in
                    desk.log.append("copy")
                    desk.copied.append(text)
                    return true
                },
                openAutomationSettings: { desk.opened += 1 }))
        module.start()
    }

    @Test func eachFormatWritesPathsAsAShellOrABrowserReadsThem() {
        let urls = [Self.folder, Self.quoteFile, URL(string: "https://example.com/a")!]
        #expect(CopyPathFormat.posix.text(for: urls) == "/Volumes/Data/My Folder\n/tmp/it's here.txt")
        #expect(CopyPathFormat.quoted.text(for: urls) == #"'/Volumes/Data/My Folder' '/tmp/it'\''s here.txt'"#)
        #expect(
            CopyPathFormat.link.text(for: urls) == "file:///Volumes/Data/My%20Folder\nfile:///tmp/it's%20here.txt")
        #expect(CopyPathFormat.posix.text(for: [URL(filePath: "/")]) == "/")
        #expect(CopyPathFormat.quoted.text(for: [URL(string: "https://example.com")!]) == nil)
    }

    @Test func aQuotedPathSurvivesTheShellUnchanged() throws {
        let path = "/tmp/a 'b' $HOME `c` \\d"
        let quoted = CopyPathFormat.quoted(path)
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", "printf %s \(quoted)"]
        let pipe = Pipe()
        shell.standardOutput = pipe
        try shell.run()
        shell.waitUntilExit()
        #expect(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == path)
    }

    @Test func theSelectionIsCopiedAfterHistoryHeardTheLastCopy() async {
        desk.files = .success([Self.folder, Self.quoteFile])
        module.run(.quoted)
        await module.runTask?.value
        #expect(desk.copied == [#"'/Volumes/Data/My Folder' '/tmp/it'\''s here.txt'"#])
        #expect(desk.log == ["prepare", "copy"])
        #expect(desk.messages == [String(localized: "Copied paths: 2", table: "Tinykast")])
    }

    @Test func outsideFinderNothingIsReadOrCopied() async {
        desk.finderIsFront = false
        module.run(.posix)
        await module.runTask?.value
        #expect(desk.copied.isEmpty)
        #expect(desk.messages == [String(localized: "Select files in Finder first.", table: "Tinykast")])
    }

    @Test func aRefusedFinderOffersAutomationSettings() async {
        desk.files = .failure(TinykastFinderStatus.Failure.refused)
        module.run(.posix)
        await module.runTask?.value
        await Task.yield()
        for _ in 0..<5 where desk.opened == 0 { await Task.yield() }
        #expect(desk.confirms == [String(localized: "Allow Automation access for Finder.", table: "Tinykast")])
        #expect(desk.opened == 1 && desk.copied.isEmpty)
    }

    @Test func finderStatusesStopOrFallThrough() throws {
        #expect(try TinykastFinderStatus.check(0))
        #expect(try !TinykastFinderStatus.check(-1728))
        #expect(throws: TinykastFinderStatus.Failure.refused) { try TinykastFinderStatus.check(-1743) }
        #expect(throws: TinykastFinderStatus.Failure.timedOut) { try TinykastFinderStatus.check(-1712) }
    }
}
