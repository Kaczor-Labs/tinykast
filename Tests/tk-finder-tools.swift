import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct FinderToolsTests {
    /// Finder in front with pid 7, two files in its list, and the clipboard as Finder's ⌘C leaves it.
    @MainActor
    private final class Desk {
        var finderPID: Int32? = 7
        var changeCount = 10
        var files = 0
        /// Files Finder's ⌘C puts on the board; 0 means that copy never lands.
        var landing = 2
        var chain: [FinderToolsFocus.Element]? = [.init(role: "AXOutline", hasSelection: true)]
        var posts: [String] = []
        var clipboardTypes = ["public.utf8-plain-text"]
        var typeReads = 0
        var replays: [Int] = []
        var saves = 0
        var focus: PasteImageFocus? = .init(pid: 7, role: "AXOutline")
    }

    private static let keys: [Int: String] = [7: "x", 8: "c", 9: "v"]

    private let rig: TinykastTapRig
    private let desk = Desk()
    private let module: FinderToolsModule

    init() throws {
        rig = try TinykastTapRig("tinykast-finder", switches: FinderToolsAddon.switches)
        let desk = desk
        module = FinderToolsModule(
            context: rig.context,
            system: FinderToolsSystem(
                syntheticTag: TinykastTapRig.syntheticTag, frontmostFinderPID: { desk.finderPID },
                frontmostPID: { desk.finderPID ?? 3 }, changeCount: { desk.changeCount }, fileCount: { desk.files },
                commandCharacter: { Self.keys[$0] }, focus: { _ in await MainActor.run { desk.chain } },
                post: { pid, key, modifiers in
                    desk.posts.append("\(pid):\(key):\(modifiers.rawValue)")
                    guard key == 8, modifiers == .command, desk.landing > 0 else { return }
                    desk.changeCount += 1
                    desk.files = desk.landing
                },
                sleep: { _ in }),
            images: PasteImageSystem(
                frontFinder: { desk.finderPID }, commandCharacter: { Self.keys[$0] },
                clipboardTypes: {
                    desk.typeReads += 1
                    return desk.clipboardTypes
                },
                clipboardImage: { PasteImageClip(data: Data([1]), isPNG: true) },
                focus: { await MainActor.run { desk.focus } },
                save: { _, _ in
                    await MainActor.run { desk.saves += 1 }
                    return nil
                },
                replay: { desk.replays.append($0) }, openAutomationSettings: {}))
        module.start()
    }

    /// ⌘X in Finder: Finder's own ⌘C goes out, and the cut is checked once that copy had time to land.
    private func cut(landing files: Int = 2) async throws {
        desk.landing = files
        #expect(try rig.press(7, flags: .maskCommand) == .swallow)
        #expect(try rig.press(7, down: false, flags: .maskCommand) == .swallow)
        await rig.settle()
        await module.worker?.value
        #expect(desk.posts.last == "7:8:1")
        await rig.settle()
        await module.confirmation?.value
    }

    @Test func cutThenPasteMovesTheFilesWithFinder() async throws {
        try await cut()
        #expect(rig.messages == [String(localized: "Items to move: 2", table: "Tinykast")])
        #expect(try rig.press(9, flags: .maskCommand) == .swallow)
        await rig.settle()
        await module.worker?.value
        #expect(desk.posts.last == "7:9:5")
        #expect(!module.hasPendingCut)
    }

    @Test func aCopyThatNeverLandedDropsTheCut() async throws {
        try await cut(landing: 0)
        #expect(rig.messages.isEmpty && !module.hasPendingCut)
        #expect(try rig.press(9, flags: .maskCommand) == .swallow)
        await rig.settle()
        await module.images.work?.value
        #expect(desk.replays == [9])
        #expect(desk.posts.allSatisfy { !$0.hasSuffix(":5") })
    }

    @Test func aForeignCopyOnThePredictedCountNeverMoves() {
        var policy = FinderToolsPolicy()
        policy.finderPID = 7
        policy.characters = [7: "x", 9: "v"]
        #expect(policy.keyDown(7, .command, isRepeat: false, isSynthetic: false) == .swallow)
        let cut = policy.takeRequests()[0]
        #expect(policy.resolve(cut, focus: .fileList, changeCount: 10, hasFiles: true) == .copy)
        #expect(policy.keyUp(7) == .swallow)
        #expect(policy.keyDown(9, .command, isRepeat: false, isSynthetic: false) == .swallow)
        let paste = policy.takeRequests()[0]
        #expect(policy.resolve(paste, focus: .fileList, changeCount: 11, hasFiles: false) == .replay)
    }

    @Test func aSecureFieldKeepsItsOwnCutAndPaste() {
        #expect(FinderToolsFocus(chain: [.init(role: "AXSecureTextField")]) == .text)
        #expect(FinderToolsFocus(chain: [.init(role: "AXOutline", hasSelection: false)]) == .emptyFileList)
        #expect(FinderToolsFocus(chain: [.init(role: "AXOutline"), .init(role: "AXSheet")]) == .blocked)
    }

    @Test func theTapNeverReadsTheClipboard() async throws {
        #expect(try rig.press(9, flags: .maskCommand) == .swallow)
        #expect(desk.typeReads == 0)
        await rig.settle()
        #expect(desk.typeReads == 1)
        #expect(desk.replays == [9] && desk.saves == 0)
        #expect(try rig.press(9, down: false, flags: .maskCommand) == .swallow)
        #expect(try rig.press(9, flags: [.maskCommand, .maskShift]) == .pass)
    }

    @Test func aCopiedImageIsSavedInsteadOfPasted() async throws {
        desk.clipboardTypes = ["public.png"]
        try rig.press(9, flags: .maskCommand)
        await rig.settle()
        await module.images.work?.value
        #expect(desk.saves == 1 && desk.replays.isEmpty)
    }

    @Test func aTextFieldInFinderGetsItsCommandVBack() async throws {
        desk.clipboardTypes = ["public.png"]
        desk.focus = .init(pid: 7, role: "AXTextField")
        try rig.press(9, flags: .maskCommand)
        await rig.settle()
        await module.images.work?.value
        #expect(desk.saves == 0 && desk.replays == [9])
    }

    @Test func aPendingCutKeepsCommandVForTheMove() async throws {
        try await cut()
        #expect(try rig.press(9, flags: .maskCommand) == .swallow)
        await rig.settle()
        await module.worker?.value
        #expect(desk.typeReads == 0 && desk.replays.isEmpty)
        #expect(desk.posts.last == "7:9:5")
    }

    @Test func outsideFinderEveryKeyPasses() throws {
        desk.finderPID = nil
        module.applicationActivated()
        #expect(try rig.press(7, flags: .maskCommand) == .pass)
        #expect(try rig.press(9, flags: .maskCommand) == .pass)
        #expect(desk.typeReads == 0)
    }

    @Test func theSystemWideElementKeepsItsTimeout() {
        var capped: [String] = []
        let reader = PasteImageFocusReader<String>(
            systemWide: { "system" }, setTimeout: { element, _ in capped.append(element) },
            focused: { $0 == "system" ? "field" : nil }, pid: { _ in 7 }, role: { _ in "AXTextField" })
        #expect(reader.read() == PasteImageFocus(pid: 7, role: "AXTextField"))
        #expect(capped == ["field"])
    }

    @Test func stoppingLeavesNoTap() {
        #expect(rig.hub.subscriberCount == 2)
        module.stop()
        #expect(rig.hub.subscriberCount == 0 && !rig.hub.isLive)
    }
}

@MainActor
struct TinykastIssueThreeLifecycleTests {
    private static let addons: [any TinykastAddon.Type] = [
        FinderToolsAddon.self, CopyPathAddon.self, PastePlainTextAddon.self, SmallCommandsAddon.self,
    ]

    @Test func aTapLivesOnlyWhileItsSwitchIsOn() throws {
        let rig = try TinykastTapRig("tinykast-issue-three")
        let scratch = try ScratchDefaults("tinykast-issue-three-host")
        let host = TinykastHost(addons: Self.addons, defaults: scratch.defaults, tapHub: rig.hub)
        host.start()
        host.switchStore.set(FinderToolsAddon.cutPasteSwitchID, on: true)
        #expect(rig.hub.subscriberCount == 1 && rig.hub.isLive)
        host.switchStore.set(FinderToolsAddon.pasteImageSwitchID, on: true)
        #expect(rig.hub.subscriberCount == 2)
        host.switchStore.set(CopyPathAddon.switchID, on: true)
        host.switchStore.set(SmallCommandsAddon.passwordSwitchID, on: true)
        host.switchStore.set(SmallCommandsAddon.airDropSwitchID, on: true)
        #expect(rig.hub.subscriberCount == 2)
        #expect(Set(host.launcherCommands.map(\.slug)).isSuperset(of: ["copy-path", "generate-password"]))
        for item in host.switches { host.switchStore.set(item.id, on: false) }
        #expect(host.slots.allSatisfy { $0.context.module == nil })
        #expect(rig.hub.subscriberCount == 0 && !rig.hub.isLive)
        #expect(rig.sessions.allSatisfy { !$0.isRunning })
        host.stop()
    }
}
