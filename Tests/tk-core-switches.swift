import Foundation
import Testing

@testable import Tinycast

@MainActor
struct TinykastSwitchStoreTests {
    private static let main = TinykastSwitch(id: "probe.main", title: "Main")
    private static let extra = TinykastSwitch(id: "probe.extra", title: "Extra", dependencies: ["probe.main"])
    private static let preset = TinykastSwitch(id: "probe.preset", title: "Preset", defaultEnabled: true)

    @Test func aSwitchIsWrittenOnlyToItsOwnDomain() throws {
        let addons = try ScratchDefaults("tinykast")
        let app = try ScratchDefaults("app")
        let store = TinykastSwitchStore(defaults: addons.defaults, switches: [Self.main])

        store.set("probe.main", on: true)

        #expect(addons.defaults.persistentDomain(forName: addons.name)?.keys.sorted() == ["probe.main"])
        #expect(app.defaults.persistentDomain(forName: app.name) == nil)
        #expect(TinykastSwitchStore(defaults: addons.defaults, switches: [Self.main]).isOn("probe.main"))
    }

    @Test(arguments: ["app.tinykast", "app.tinykast.dev"])
    func theDomainIsTheChannelsOwnAndNeverTheAppsDomain(_ bundleID: String) {
        let domain = TinykastSwitchStore.suiteName(bundleID: bundleID)
        #expect(domain == bundleID + ".tinykast")
    }

    @Test func aSwitchNoAddonDeclaresIsNeverStored() throws {
        let scratch = try ScratchDefaults()
        let store = TinykastSwitchStore(defaults: scratch.defaults, switches: [Self.main])

        store.set("probe.unknown", on: true)

        #expect(scratch.defaults.object(forKey: "probe.unknown") == nil)
        #expect(!store.isOn("probe.unknown"))
    }

    @Test func aSwitchStartsAtItsDeclaredDefault() throws {
        let scratch = try ScratchDefaults()
        let store = TinykastSwitchStore(defaults: scratch.defaults, switches: [Self.main, Self.preset])

        #expect(!store.isOn("probe.main"))
        #expect(store.isOn("probe.preset"))
    }

    @Test func aSwitchIsEnabledOnlyWhileItsDependencyIs() throws {
        let scratch = try ScratchDefaults()
        let store = TinykastSwitchStore(defaults: scratch.defaults, switches: [Self.main, Self.extra])

        store.set("probe.extra", on: true)
        #expect(store.isOn("probe.extra"))
        #expect(!store.isEnabled("probe.extra"))

        store.set("probe.main", on: true)
        #expect(store.isEnabled("probe.extra"))
    }

    @Test func aDependencyCycleIsOffRatherThanEndless() throws {
        let scratch = try ScratchDefaults()
        let first = TinykastSwitch(id: "probe.a", title: "A", defaultEnabled: true, dependencies: ["probe.b"])
        let second = TinykastSwitch(id: "probe.b", title: "B", defaultEnabled: true, dependencies: ["probe.a"])
        let store = TinykastSwitchStore(defaults: scratch.defaults, switches: [first, second])

        #expect(!store.isEnabled("probe.a"))
    }

    @Test func reloadAdoptsWhatTheOtherProcessWrote() throws {
        let scratch = try ScratchDefaults()
        let store = TinykastSwitchStore(defaults: scratch.defaults, switches: [Self.main])
        var changes = 0
        store.onChange = { changes += 1 }

        scratch.defaults.set(true, forKey: "probe.main")
        store.reload()
        store.reload()

        #expect(store.isOn("probe.main"))
        #expect(changes == 1)
    }
}
