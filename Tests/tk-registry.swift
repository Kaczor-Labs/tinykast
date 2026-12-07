import Foundation
import Testing

@testable import Tinycast

@MainActor
struct TinykastRegistryTests {
    @Test func everySwitchShipsOffAndEachAddonOwnsItsCommandsAndRows() {
        let switches = TinykastRegistry.addons.flatMap { $0.switches }
        let commands = TinykastRegistry.addons.flatMap { $0.commands }
        #expect(Set(switches.map(\.id)).count == switches.count)
        #expect(Set(commands.map(\.id)).count == commands.count)
        #expect(switches.allSatisfy { !$0.defaultEnabled })
        #expect(switches.flatMap(\.dependencies).allSatisfy { switches.map(\.id).contains($0) })
        for addon in TinykastRegistry.addons {
            let own = Set(addon.switches.map(\.id))
            #expect(addon.commands.allSatisfy { own.contains($0.switchID) })
            #expect(addon.settings.allSatisfy { own.contains($0.switchID) })
        }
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

    private enum FirstKeys: TinykastAddon {
        static let section = TinykastSection.keyboard
        static let switches = [TinykastSwitch(id: "first", title: "First")]
    }

    private enum SecondKeys: TinykastAddon {
        static let section = TinykastSection.keyboard
        static let switches = [TinykastSwitch(id: "second", title: "Second")]
    }

    private enum Sounds: TinykastAddon {
        static let section = TinykastSection.sound
        static let switches = [TinykastSwitch(id: "third", title: "Third")]
    }

    @Test func settingsGroupAddonsThatShareASection() throws {
        let scratch = try ScratchDefaults("tinykast-sections")
        let host = TinykastHost(
            addons: [FirstKeys.self, Sounds.self, SecondKeys.self], defaults: scratch.defaults, feedback: TinykastFeedback())
        let sections = TinykastSettingsView.sections(host.slots)
        #expect(sections.map(\.section) == [.keyboard, .sound])
        #expect(sections.map { $0.slots.map { $0.addon.switches[0].id } } == [["first", "second"], ["third"]])
    }
}
