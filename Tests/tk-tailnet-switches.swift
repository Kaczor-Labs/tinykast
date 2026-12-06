import Foundation
import Testing

@testable import Tinycast

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TailnetSwitchTests {
    private typealias Support = TailnetTestSupport

    @Test func bothSwitchesShipOffIndependentAndNoSettingsFileKeyCarriesThem() {
        #expect(TailnetAddon.switches.map(\.id) == ["tailnetSend", "tailnetReceive"])
        #expect(TailnetAddon.switches.allSatisfy { !$0.defaultEnabled && $0.dependencies.isEmpty && !$0.needsAccessibility })
        #expect(!SettingsFileKey.allCases.contains { $0.rawValue.lowercased().contains("tailnet") })
        #expect(TailnetAddon.commands.map(\.slug) == [
            "tailnet-send-selection", "tailnet-send-clipboard", "tailnet-send-file", "tailnet-cancel-transfer",
            "tailnet-reveal-last-received"
        ])
        #expect(TailnetAddon.commands.map(\.switchID) == Array(repeating: "tailnetSend", count: 4) + ["tailnetReceive"])
        #expect(Set(TailnetAddon.settings.map(\.switchID)) == ["tailnetSend", "tailnetReceive"])
        #expect(TinykastRegistry.addons.contains { $0 == TailnetAddon.self })
        let stores = [TailnetAddon.receiveStatusKey, TailnetAddon.retryTokenKey, TailnetAddon.receiveFolderKey]
        #expect(stores == ["tailnet.receiveStatus", "tailnet.retryToken", "tailnet.receiveFolder"])
    }

    @Test func aModuleWithReceiveOffStartsNoWaiterAndMirrorsNoStatus() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-off", send: true)
        rig.module.start()
        defer { rig.module.stop() }

        rig.world.context.values.set(UUID().uuidString, for: TailnetAddon.retryTokenKey)
        rig.wake?()
        await Task.yield()

        #expect(rig.module.isSendActive && !rig.module.isReceiveActive && rig.wake == nil)
        #expect(rig.daemon.requests.isEmpty && rig.storedStatus.isEmpty && rig.clock.slept.isEmpty)
        #expect(rig.world.context.unavailableCommands == [TinykastCommand.idPrefix + TailnetModule.cancelSlug])
    }

    @Test func noModuleExistsUntilTheSwitchIsOnAndItGoesWithTheSwitch() throws {
        let scratch = try ScratchDefaults("tailnet-host")
        let host = TinykastHost(addons: [TailnetAddon.self], defaults: scratch.defaults)
        let context = host.slots[0].context
        host.start()
        defer { host.stop() }

        #expect(context.module == nil && host.launcherCommands.isEmpty)
        #expect(!host.switchStore.isEnabled("tailnetSend") && !host.switchStore.isEnabled("tailnetReceive"))
        host.switchStore.set("tailnetSend", on: true)
        let module = try #require(context.module(TailnetModule.self))
        #expect(module.running && !module.isSending)
        #expect(host.launcherCommands.map(\.slug) == [
            "tailnet-send-selection", "tailnet-send-clipboard", "tailnet-send-file"
        ])
        host.switchStore.set("tailnetSend", on: false)

        #expect(context.module == nil && !module.running && host.launcherCommands.isEmpty)
    }

    @Test func anIdleModuleStartsNoChildOpensNoFileAndArmsNoTimer() throws {
        let world = try TailnetWorld("tailnet-idle")
        try world.status(Support.oneDevice())
        try world.cli(send: "exit 0")
        let module = world.module()

        module.start()
        module.stop()

        #expect(world.calls.children == 0 && world.calls.captures == 0 && world.calls.opened == 0)
        #expect(world.clock.pauses == 0 && world.pill.shown.isEmpty && world.feedback.shown.isEmpty)
    }

    @Test func aCommandDoesNothingWhileTheSwitchIsOff() throws {
        let world = try TailnetWorld("tailnet-disabled", enabled: false)
        world.selection = [try world.file("one.bin")]
        try world.status(Support.oneDevice())
        try world.cli(send: "exit 0")
        let module = world.module()
        module.start()
        defer { module.stop() }

        module.send(.selection)

        #expect(!module.isSendActive && world.calls.captures == 0 && world.calls.children == 0 && world.feedback.shown.isEmpty)
    }

    @Test func theTailnetPillAndTheDownloadsPillSitInDifferentSlots() throws {
        var asked: [TinykastHUDSlot] = []
        var services = TinykastServices()
        services.makeHUD = { dwell, slot in
            asked.append(slot)
            return HUDPresenter(anchor: .edgeInset(TinykastServices.hudInset(slot)), dwell: dwell, screen: { nil })
        }
        let downloads = try DownloadsWorld("tailnet-slots", services: services)
        let tailnet = try TailnetWorld("tailnet-slots", services: services)

        _ = DownloadsModule(context: downloads.context, environment: downloads.environment())
        _ = TailnetModule(context: tailnet.context, system: tailnet.system, receive: tailnet.idleReceive)

        #expect(asked == [.downloads, .tailnet])
        let insets = TinykastHUDSlot.allCases.map(TinykastServices.hudInset)
        #expect(Set(insets).count == insets.count && insets == insets.sorted())
        #expect(zip(insets, insets.dropFirst()).allSatisfy { $1 - $0 >= 52 })
        #expect(insets.allSatisfy { $0 > Theme.Size.hudEdgeOffset })
    }

    @Test func theDefaultDeviceMenuListsAskingTheDevicesAndASavedOneThatIsAway() async throws {
        let world = try TailnetWorld("tailnet-default-menu")
        try world.status(Support.status(peers: [Support.node(TailnetWorld.device), Support.node("linux-1", os: "linux")]))
        try world.cli(send: "exit 0")

        let devices = try await world.system.peers().get().list.peers
        let ask = TailnetDefaultDevice.options(saved: "", devices: devices, checking: false)
        let away = TailnetDefaultDevice.options(saved: "n-gone", devices: devices, checking: false)
        let checking = TailnetDefaultDevice.options(saved: "n-gone", devices: [], checking: true)

        #expect(ask.map(\.id) == ["", "n-linux-1", "n-mac-1"] && ask.dropFirst().map(\.title) == ["linux-1", "mac-1"])
        #expect(TailnetDefaultDevice.options(saved: "n-mac-1", devices: devices, checking: false) == ask)
        #expect(away.map(\.id) == ["", "n-linux-1", "n-mac-1", "n-gone"] && checking.map(\.id) == ["", "n-gone"])
        #expect(away.last?.title != checking.last?.title)
        #expect(world.calls.captures == 1 && world.calls.children == 0 && world.context.module == nil)
        #expect(TailnetAddon.defaultDeviceKey == "tailnet.defaultDevice")
    }

    @Test(arguments: ["ready", "stopped", "no tool", "nobody"])
    func theSettingsRowAsksTheCLIItselfAndSaysWhatItFound(_ situation: String) async throws {
        let world = try TailnetWorld("tailnet-settings")
        let expected: TailnetReadiness
        switch situation {
        case "ready":
            try world.status(Support.status(peers: [
                Support.node(TailnetWorld.device), Support.node("linux-1", os: "linux"), Support.node("away", target: 5)
            ]))
            expected = .ready(devices: 2)
        case "stopped":
            try world.status(Support.status(backend: "Stopped", peers: []))
            expected = .unavailable(.notRunning)
        case "nobody":
            try world.status(Support.status(peers: []))
            expected = .unavailable(.noDevices)
        default:
            expected = .unavailable(.toolMissing)
        }
        if situation != "no tool" { try world.cli(send: "exit 0") }

        let readiness = TailnetReadiness(await world.system.peers())

        #expect(readiness == expected && !readiness.text.isEmpty)
        #expect(world.calls.captures == (situation == "no tool" ? 0 : 1) && world.calls.children == 0)
    }
}
