import AppKit
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct TinykastHostTests {
    private final class ProbeModule: TinykastModule {
        let context: TinykastContext
        private(set) var events: [String] = []
        var runs = 0
        private(set) var opened: [URL] = []
        var accepts = true

        init(_ context: TinykastContext) { self.context = context }

        func start() { events.append("start") }
        func stop(reason: TinykastStopReason) { events.append("stop \(reason)") }
        func switchesChanged() { events.append("switches") }

        func open(_ url: URL) -> Bool {
            opened.append(url)
            return accepts
        }

        func focusExisting() -> Bool {
            events.append("focus")
            return true
        }

        func prepareForTermination() async { events.append("quit") }
    }

    private enum ProbeAddon: TinykastAddon {
        static let section = TinykastSection.commands
        static let switches = [
            TinykastSwitch(id: "probe.main", title: "Main"),
            TinykastSwitch(id: "probe.extra", title: "Extra", dependencies: ["probe.main"])
        ]
        static let commands = [
            TinykastCommand(slug: "probe-run", name: "Run Probe", symbol: "bolt", switchID: "probe.main") {
                $0.module(ProbeModule.self)?.runs += 1
            },
            TinykastCommand(slug: "probe-extra", name: "Extra Probe", symbol: "bolt", switchID: "probe.extra") {
                $0.module(ProbeModule.self)?.runs += 1
            }
        ]

        static func claim(_ url: URL) -> String? {
            let own = url.isFileURL ? url.pathExtension == "md" : url.pathComponents.dropFirst().first == "probe"
            return own ? "probe.main" : nil
        }

        static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? { ProbeModule(context) }
    }

    private enum PlainAddon: TinykastAddon {
        static let section = TinykastSection.commands
        static let switches = [TinykastSwitch(id: "plain.main", title: "Plain", defaultEnabled: true)]
        static let commands = [
            TinykastCommand(slug: "plain-run", name: "Run Plain", symbol: "bolt", switchID: "plain.main") { _ in }
        ]
    }

    private enum ClaimAddon: TinykastAddon {
        static let section = TinykastSection.downloads
        static let switches = [TinykastSwitch(id: "claim.main", title: "Claimed Files")]

        static func claim(_ url: URL) -> String? { url.pathExtension == "torrent" ? "claim.main" : nil }
    }

    private final class Messages {
        var shown: [String] = []
    }

    private let scratch: ScratchDefaults
    private let messages = Messages()
    private let host: TinykastHost

    init() throws {
        scratch = try ScratchDefaults("tinykast-host")
        var feedback = TinykastFeedback()
        feedback.message = { [messages] text, _ in messages.shown.append(text) }
        host = TinykastHost(
            addons: [ProbeAddon.self, PlainAddon.self], defaults: scratch.defaults, feedback: feedback)
    }

    private var probe: TinykastContext { host.slots[0].context }

    private func runningModule() throws -> ProbeModule { try #require(probe.module(ProbeModule.self)) }

    @Test func aModuleRunsOnlyWhileOneOfItsSwitchesIsEnabled() throws {
        host.start()
        #expect(probe.module == nil)

        host.switchStore.set("probe.main", on: true)
        let module = try runningModule()
        #expect(module.events == ["start"])

        host.switchStore.set("probe.extra", on: true)
        #expect(module.events == ["start", "switches"])

        host.switchStore.set("probe.main", on: false)
        #expect(module.events == ["start", "switches", "stop disabled"])
        #expect(probe.module == nil)
    }

    @Test func nothingRunsBeforeStartAndEverythingStopsWithTheHost() throws {
        host.switchStore.set("probe.main", on: true)
        #expect(probe.module == nil)
        #expect(host.launcherCommands.isEmpty)

        host.start()
        let module = try runningModule()
        host.stop()

        #expect(module.events == ["start", "stop terminating"])
        #expect(host.launcherCommands.isEmpty)
        #expect(!host.run(entryID: "command:tk-probe-run"))
    }

    @Test func aCommandIsListedOnlyWhileItsSwitchIsEnabled() {
        var published: [[String]] = []
        host.onLauncherCommandsChanged = { published.append($0.map(\.id)) }

        host.start()
        host.switchStore.set("probe.main", on: true)
        host.switchStore.set("probe.extra", on: true)
        host.switchStore.set("probe.main", on: false)

        #expect(
            published == [
                ["command:tk-plain-run"],
                ["command:tk-probe-run", "command:tk-plain-run"],
                ["command:tk-probe-run", "command:tk-probe-extra", "command:tk-plain-run"],
                ["command:tk-plain-run"]
            ])
        #expect(host.launcherCommands.map(\.id) == ["command:tk-plain-run"])
    }

    @Test func aCommandRunsOnlyWhileItsSwitchIsEnabled() throws {
        host.start()
        #expect(!host.run(entryID: "command:tk-probe-run"))

        host.switchStore.set("probe.main", on: true)
        #expect(host.run(entryID: "command:tk-probe-run"))
        #expect(try runningModule().runs == 1)
        #expect(!host.run(entryID: "command:tk-probe-extra"))
        #expect(!host.run(entryID: "command:tk-unknown"))
    }

    @Test func pressingAnOffCommandSaysSoInsteadOfRunningIt() {
        host.start()

        host.press(entryID: "command:tk-probe-run")
        host.press(entryID: "command:tk-unknown")

        #expect(messages.shown == ["Run Probe is off"])
    }

    @Test func anUnavailableCommandLeavesTheLauncherAndKeepsItsShortcut() throws {
        host.start()
        host.switchStore.set("probe.main", on: true)

        probe.setUnavailable(["command:tk-probe-run"])
        #expect(host.launcherCommands.map(\.id) == ["command:tk-plain-run"])
        #expect(host.run(entryID: "command:tk-probe-run"))

        host.switchStore.set("probe.main", on: false)
        host.switchStore.set("probe.main", on: true)
        #expect(host.launcherCommands.map(\.id) == ["command:tk-probe-run", "command:tk-plain-run"])
    }

    @Test func aSwitchTheOtherProcessTurnedOnStartsItsModuleOnReload() throws {
        host.start()

        scratch.defaults.set(true, forKey: "probe.main")
        host.switchStore.reload()

        #expect(try runningModule().events == ["start"])
    }

    @Test func aLinkReachesModulesOnlyInsideTheAddonCorner() throws {
        host.start()
        host.switchStore.set("probe.main", on: true)
        let addon = try #require(URL(string: "tinykast://addons/probe/open?x=1"))
        let stock = try #require(URL(string: "tinykast://command/tk-probe-run"))
        let foreign = try #require(URL(string: "other://addons/probe"))

        #expect(host.open(addon, scheme: "tinykast"))
        #expect(!host.open(stock, scheme: "tinykast"))
        #expect(!host.open(foreign, scheme: "tinykast"))
        #expect(try runningModule().opened == [addon])
        #expect(messages.shown.isEmpty)
    }

    @Test func aLinkNoModuleClaimsIsReportedAndStillConsumed() throws {
        host.start()
        let url = try #require(URL(string: "tinykast://addons/nobody"))

        #expect(host.open(url, scheme: "tinykast"))
        #expect(messages.shown == ["No add-on opens this link"])
    }

    @Test func aClaimedLinkTheModuleDeclinesIsReportedAndStillConsumed() throws {
        host.start()
        host.switchStore.set("probe.main", on: true)
        let module = try runningModule()
        module.accepts = false
        let url = try #require(URL(string: "tinykast://addons/probe/unknown"))

        #expect(host.open(url, scheme: "tinykast"))
        #expect(module.opened == [url])
        #expect(messages.shown == ["No add-on opens this link"])
    }

    @Test func aFileReachesTheModuleThatClaimsIt() throws {
        host.start()
        host.switchStore.set("probe.main", on: true)
        let file = URL(fileURLWithPath: "/tmp/notes/a.md")

        #expect(host.open(file, scheme: "tinykast"))
        #expect(try runningModule().opened == [file])
        #expect(messages.shown.isEmpty)
    }

    @Test func aFileNoAddonClaimsIsReportedAndStillConsumed() {
        host.start()
        host.switchStore.set("probe.main", on: true)

        #expect(host.open(URL(fileURLWithPath: "/tmp/notes/a.txt"), scheme: "tinykast"))
        #expect(messages.shown == ["No add-on opens this link"])
    }

    @Test func aFileClaimedByAnOffSwitchSaysSoAndReachesNoOtherModule() throws {
        var feedback = TinykastFeedback()
        feedback.message = { [messages] text, _ in messages.shown.append(text) }
        let host = TinykastHost(
            addons: [ProbeAddon.self, ClaimAddon.self], defaults: scratch.defaults, feedback: feedback)
        host.start()
        host.switchStore.set("probe.main", on: true)

        #expect(host.open(URL(fileURLWithPath: "/tmp/a.torrent"), scheme: "tinykast"))
        #expect(try #require(host.slots[0].context.module(ProbeModule.self)).opened.isEmpty)
        #expect(messages.shown == ["Claimed Files is off"])
    }

    @Test func aStoppedModuleNoLongerTakesFilesFocusOrTheQuit() async throws {
        host.start()
        host.switchStore.set("probe.main", on: true)
        let module = try runningModule()

        #expect(host.focusExisting())
        await host.prepareForTermination()
        host.switchStore.set("probe.main", on: false)

        #expect(!host.focusExisting())
        await host.prepareForTermination()
        #expect(host.open(URL(fileURLWithPath: "/tmp/notes/a.md"), scheme: "tinykast"))
        #expect(module.events == ["start", "focus", "quit", "stop disabled"])
        #expect(module.opened.isEmpty)
        #expect(messages.shown == ["Main is off"])
    }

    @Test func theEditorTakesAFileTheAppWasAskedToOpen() async throws {
        let rig = try EditorModuleRig("editor-dispatch")
        let path = try rig.files.write("doc.md", "# Title")

        #expect(rig.module.open(URL(fileURLWithPath: path)))
        await rig.module.quiesce()

        #expect(rig.module.controllers.map(\.session.path) == [path])
    }
}

@MainActor
struct TinykastRetirementTests {
    @Test func aFadeNobodyReportsStillLetsThePresenterGoAtTheBound() async {
        let clock = TinykastTestClock()
        let retirement = TinykastRetirement(holding: NSObject(), sleep: { try await clock.pause() }) { false }
        let expiry = retirement.expiry
        #expect(retirement.isHolding)

        clock.tick()
        await expiry?.value

        #expect(!retirement.isHolding)
    }
}
