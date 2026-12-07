import Foundation
import SwiftUI
import Testing

@testable import Tinycast

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TailnetSwitchTests {
    private typealias Support = TailnetTestSupport

    @Test func noSettingsFileKeyCarriesATailnetSwitch() {
        #expect(!SettingsFileKey.allCases.contains { $0.rawValue.lowercased().contains("tailnet") })
    }

    @Test func aModuleWithReceiveOffStartsNoWaiterAndMirrorsNoStatus() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-off", send: true)
        rig.module.start()
        defer { rig.module.stop(reason: .disabled) }

        rig.world.context.values.signal(TailnetAddon.retrySignal)
        rig.wake?()
        await Task.yield()

        #expect(rig.module.isSendActive && !rig.module.isReceiveActive && rig.wake == nil)
        #expect(rig.daemon.requests.isEmpty && rig.storedStatus.isEmpty && rig.clock.slept.isEmpty)
        #expect(rig.world.context.unavailableCommands == [TinykastCommand.idPrefix + TailnetAddon.cancelSlug])
    }

    @Test func aCommandDoesNothingWhileTheSwitchIsOff() throws {
        let world = try TailnetWorld("tailnet-disabled", enabled: false)
        world.selection = [try world.file("one.bin")]
        try world.status(Support.oneDevice())
        try world.cli(send: "exit 0")
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)

        #expect(!module.isSendActive && world.calls.captures == 0 && world.calls.children == 0 && world.feedback.shown.isEmpty)
    }

    @Test func eachShowingPillHoldsItsOwnRowAndADismissedRowIsTakenAgain() {
        var insets: [CGFloat] = []
        let stack = TinykastHUDStack { inset in
            insets.append(inset)
            return HUDPresenter(anchor: .edgeInset(inset), dwell: 0, screen: { nil })
        }
        let face: @MainActor (String) -> TinykastPillFace = { TinykastPillFace(view: AnyView(Text($0))) }
        let downloads = stack.pill(dwell: 5, render: face)
        let tailnet = stack.pill(dwell: 5, render: face)
        let third = stack.pill(dwell: 5, render: face)
        #expect(stack.takenRows.isEmpty)

        downloads.show("a")
        tailnet.show("b")
        downloads.show("c")
        #expect(downloads.row == 1 && tailnet.row == 2)

        downloads.dismiss()
        third.show("d")
        #expect(third.row == 1 && downloads.row == nil && stack.takenRows == [1, 2])
        #expect(insets == [1, 2, 1].map(TinykastHUDStack.inset(row:)))
        #expect(insets.allSatisfy { $0 > Theme.Size.hudEdgeOffset } && insets[1] - insets[0] >= 52)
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
