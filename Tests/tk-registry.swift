import Foundation
import Testing

@testable import Tinycast

@MainActor
struct TinykastRegistryTests {
    @Test func everySwitchShipsOffUnderItsOwnId() {
        let switches = TinykastRegistry.addons.flatMap { $0.switches }
        #expect(
            switches.map(\.id) == [
                "hideCommandM", "showDesktop", "quitProtection", "keyboardBacklight", "microphoneMute",
                "musicBlockAppleMusic", "musicBlockResumeLastPlayer", "audio.priority.outputs",
                "audio.priority.microphones", "audio.noise-control", "spotify.enabled", "middleClick",
                "greenMaximize", "finderCutPaste", "finderPasteImage", "copyPath", "pastePlainText",
                "passwordGenerator", "airDropSelection",
                "downloads.enabled", "downloads.aria2", "downloads.distill", "downloads.distillTimestamps",
                "downloads.torrents", "downloads.keepSharing", "downloads.useIPhone",
                "capture.screenshots", "capture.scrolling", "capture.text", "capture.codes", "capture.pins",
                "capture.recording", "capture.colorPicker", "editor", "editor.notes", "editor.quicklook",
                "tailnetSend", "tailnetReceive", "bitwarden.enabled",
            ])
        #expect(switches.allSatisfy { !$0.defaultEnabled })
        #expect(switches.flatMap(\.dependencies).allSatisfy { switches.map(\.id).contains($0) })

        let commands = TinykastRegistry.addons.flatMap { $0.commands }
        #expect(Set(commands.map(\.id)).count == commands.count)
        #expect(commands.allSatisfy { command in switches.contains { $0.id == command.switchID } })
    }

    @Test func nothingRunsWhileEverySwitchIsOff() throws {
        let rig = try TinykastTapRig("tinykast-registry")
        let host = TinykastHost(
            addons: TinykastRegistry.addons, defaults: rig.scratch.defaults, feedback: TinykastFeedback(),
            tapHub: rig.hub)
        host.start()
        #expect(host.slots.count == TinykastRegistry.addons.count)
        #expect(host.slots.allSatisfy { $0.context.module == nil })
        #expect(rig.sessions.isEmpty && !rig.hub.isWatching && rig.hub.subscriberCount == 0)
        host.stop()
    }

    @Test func settingsGroupAddonsThatShareATitle() throws {
        let scratch = try ScratchDefaults("tinykast-sections")
        let host = TinykastHost(
            addons: TinykastRegistry.addons, defaults: scratch.defaults, feedback: TinykastFeedback())
        let sections = TinykastSettingsView.sections(host.slots)
        #expect(sections.map { $0.slots.count } == [4, 3, 1, 1, 1, 2, 1, 1, 1, 1, 2, 1, 1])
        #expect(Set(sections.map { $0.title }).count == sections.count)
        #expect(sections.first?.title == HideCommandMAddon.title)
    }
}
