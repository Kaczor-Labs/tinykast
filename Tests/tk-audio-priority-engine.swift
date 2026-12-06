import Foundation
import Testing

@testable import Tinycast

struct AudioPriorityEngineTests {
    private typealias Device = AudioPriorityDevice

    private static let speakers = Device(uid: "speakers", name: "Speakers", direction: .output, tier: .builtIn)
    private static let dac = Device(uid: "dac", name: "DAC", direction: .output)
    private static let display = Device(uid: "display", name: "Display", direction: .output)
    private static let pods = Device(uid: "pods", name: "Earbuds", direction: .output)
    private static let loopback = Device(uid: "loopback", name: "Loopback", direction: .output, tier: .virtual)
    private static let microphone = Device(uid: "mic", name: "Microphone", direction: .input, tier: .builtIn)

    private static func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    private static func inventory(_ devices: [Device], output: String? = nil, input: String? = nil) -> AudioPrioritySnapshot {
        var snapshot = AudioPrioritySnapshot(devices: devices)
        snapshot.current[.output] = output
        snapshot.current[.input] = input
        return snapshot
    }

    /// An engine whose output lane already took `devices` as its baseline.
    private static func settled(_ list: [String], _ devices: [Device], current: String) -> AudioPriorityEngine {
        var engine = AudioPriorityEngine(lists: [.output: list], enabled: [.output])
        engine.ingest(inventory(devices, output: current), now: at(-10))
        return engine
    }

    private static func to(_ uid: String) -> [AudioPriorityEngine.Switch] { [.init(uid: uid, direction: .output)] }

    @Test func theFirstInventoryIsABaselineThatSwitchesNothing() {
        var engine = Self.settled(["dac", "speakers"], [Self.speakers, Self.dac], current: "speakers")

        #expect(engine.nextWake == nil)
        #expect(engine.tick(now: Self.at(60)).isEmpty)
    }

    @Test func anEmptyFirstInventoryIsNotTheBaseline() {
        var engine = AudioPriorityEngine(lists: [.output: ["dac", "speakers"]], enabled: [.output])
        engine.ingest(Self.inventory([]), now: Self.at(0))
        engine.ingest(Self.inventory([Self.speakers, Self.dac], output: "speakers"), now: Self.at(1))

        #expect(engine.nextWake == nil)
        #expect(engine.tick(now: Self.at(60)).isEmpty)
    }

    @Test func aNeverRankedDeviceIsLeftAloneForTwoSecondsThenRankedFirst() {
        var engine = Self.settled(["speakers", "dac"], [Self.speakers, Self.dac], current: "speakers")

        engine.ingest(Self.inventory([Self.speakers, Self.dac, Self.pods], output: "pods"), now: Self.at(0))
        #expect(engine.nextWake == Self.at(0.25))
        #expect(engine.tick(now: Self.at(0.25)).isEmpty)
        #expect(engine.nextWake == Self.at(2))
        #expect(engine.tick(now: Self.at(1.99)).isEmpty)
        #expect(engine.list(for: .output) == ["speakers", "dac"])

        #expect(engine.tick(now: Self.at(2)).isEmpty)
        #expect(engine.list(for: .output) == ["pods", "speakers", "dac"])
        #expect(engine.nextWake == nil)
    }

    @Test func aNeverRankedDeviceMacOSSwitchesToLateIsStillLeftAlone() {
        var engine = Self.settled(["speakers", "dac"], [Self.speakers, Self.dac], current: "speakers")
        let connected = [Self.speakers, Self.dac, Self.pods]

        engine.ingest(Self.inventory(connected, output: "speakers"), now: Self.at(0))
        #expect(engine.tick(now: Self.at(0.25)).isEmpty)
        engine.ingest(Self.inventory(connected, output: "pods"), now: Self.at(1))
        #expect(engine.tick(now: Self.at(1.25)).isEmpty)

        #expect(engine.tick(now: Self.at(2)).isEmpty)
        #expect(engine.list(for: .output) == ["pods", "speakers", "dac"])
    }

    @Test func aNeverRankedDeviceMacOSDidNotPickJoinsBelowTheHardware() {
        var engine = Self.settled(["speakers", "loopback"], [Self.speakers, Self.loopback], current: "speakers")

        engine.ingest(Self.inventory([Self.speakers, Self.loopback, Self.dac], output: "speakers"), now: Self.at(0))
        #expect(engine.tick(now: Self.at(0.25)).isEmpty)
        #expect(engine.tick(now: Self.at(2)).isEmpty)

        #expect(engine.list(for: .output) == ["speakers", "dac", "loopback"])
    }

    @Test func aNeverRankedDeviceThatLeftBeforeItsTurnIsNotRanked() {
        var engine = Self.settled(["speakers"], [Self.speakers], current: "speakers")

        engine.ingest(Self.inventory([Self.speakers, Self.pods], output: "pods"), now: Self.at(0))
        engine.ingest(Self.inventory([Self.speakers], output: "speakers"), now: Self.at(1))

        #expect(engine.tick(now: Self.at(2)).isEmpty)
        #expect(engine.list(for: .output) == ["speakers"])
    }

    @Test func aRankedDeviceConnectingTakesOverOnceTheSetHasSettled() {
        var engine = Self.settled(["dac", "speakers"], [Self.speakers], current: "speakers")

        engine.ingest(Self.inventory([Self.speakers, Self.dac], output: "speakers"), now: Self.at(0))

        #expect(engine.tick(now: Self.at(0.24)).isEmpty)
        #expect(engine.tick(now: Self.at(0.25)) == Self.to("dac"))
        #expect(engine.tick(now: Self.at(60)).isEmpty)
    }

    @Test func aBurstRestartsTheSettleDelayAndAPassingGapUndoesNoManualPick() {
        let both = [Self.speakers, Self.dac]
        var engine = Self.settled(["dac", "speakers"], both, current: "speakers")

        engine.ingest(Self.inventory([Self.speakers], output: "speakers"), now: Self.at(0))
        engine.ingest(Self.inventory(both, output: "speakers"), now: Self.at(0.2))

        #expect(engine.tick(now: Self.at(0.25)).isEmpty)
        #expect(engine.nextWake == Self.at(0.45))
        #expect(engine.tick(now: Self.at(0.45)).isEmpty)
    }

    @Test func changingOnlyTheDefaultKeepsAManualPick() {
        let both = [Self.speakers, Self.dac]
        var engine = Self.settled(["dac", "speakers"], both, current: "dac")

        engine.ingest(Self.inventory(both, output: "speakers"), now: Self.at(0))

        #expect(engine.tick(now: Self.at(0.25)).isEmpty)
    }

    @Test func theDeviceInUseDisconnectingFallsToTheNextRankedOne() {
        var engine = Self.settled(
            ["dac", "speakers", "display"], [Self.dac, Self.speakers, Self.display], current: "dac")

        engine.ingest(Self.inventory([Self.speakers, Self.display], output: "display"), now: Self.at(0))

        #expect(engine.tick(now: Self.at(0.25)) == Self.to("speakers"))
    }

    @Test func whenNoRankedDeviceIsLeftTheSystemsChoiceStands() {
        var engine = Self.settled(["dac"], [Self.dac], current: "dac")

        engine.ingest(Self.inventory([Self.speakers], output: "speakers"), now: Self.at(0))

        #expect(engine.tick(now: Self.at(0.25)).isEmpty)
        #expect(engine.tick(now: Self.at(2)).isEmpty)
        #expect(engine.list(for: .output) == ["speakers", "dac"])
    }

    @Test func anEmptyListIsBuiltFromTheFirstInventory() {
        let engine = Self.settled([], [Self.loopback, Self.display, Self.speakers, Self.dac], current: "dac")

        #expect(engine.list(for: .output) == ["dac", "speakers", "display", "loopback"])
        #expect(engine.names == ["dac": "DAC", "speakers": "Speakers", "display": "Display", "loopback": "Loopback"])
    }

    @Test func turningALaneOnEnforcesItsListAfterTheSettleDelay() {
        var engine = AudioPriorityEngine(lists: [.output: ["dac", "speakers"]], enabled: [.input])
        engine.ingest(Self.inventory([Self.speakers, Self.dac, Self.microphone], output: "speakers"), now: Self.at(-1))

        engine.setEnabled([.input, .output], now: Self.at(0))

        #expect(engine.nextWake == Self.at(0.25))
        #expect(engine.tick(now: Self.at(0.25)) == Self.to("dac"))
    }

    @Test func aLaneTurnedOnBeforeAnyInventoryIsEnforcedOnceOneArrives() {
        var engine = AudioPriorityEngine(lists: [.output: ["dac", "speakers"]], enabled: [])
        engine.setEnabled([.output], now: Self.at(0))
        #expect(engine.tick(now: Self.at(0.5)).isEmpty)

        engine.ingest(Self.inventory([Self.speakers, Self.dac], output: "speakers"), now: Self.at(1))

        #expect(engine.nextWake == Self.at(1.25))
        #expect(engine.tick(now: Self.at(1.25)) == Self.to("dac"))
    }

    @Test func reorderingAListEnforcesItAfterTheSettleDelay() {
        var engine = Self.settled(["speakers", "dac"], [Self.speakers, Self.dac], current: "speakers")

        engine.setList(["dac", "speakers"], for: .output, now: Self.at(0))

        #expect(engine.tick(now: Self.at(0.25)) == Self.to("dac"))
    }

    @Test func aLaneThatIsOffIsNeverTouched() {
        var engine = AudioPriorityEngine(lists: [.input: ["usb", "mic"]], enabled: [.output])
        let usb = AudioPriorityDevice(uid: "usb", name: "USB", direction: .input)
        engine.ingest(Self.inventory([Self.speakers, Self.microphone], output: "speakers", input: "mic"), now: Self.at(-1))

        engine.ingest(Self.inventory([Self.speakers, Self.microphone, usb], output: "speakers", input: "mic"), now: Self.at(0))

        #expect(engine.tick(now: Self.at(0.25)).isEmpty)
        #expect(engine.tick(now: Self.at(2)).isEmpty)
        #expect(engine.list(for: .input) == ["usb", "mic"])
    }

    @Test func microphonesAreRankedOnTheirOwnList() {
        let usb = AudioPriorityDevice(uid: "usb", name: "USB", direction: .input)
        var engine = AudioPriorityEngine(lists: [.input: ["usb", "mic"]], enabled: [.input])
        engine.ingest(Self.inventory([Self.speakers, Self.microphone], output: "speakers", input: "mic"), now: Self.at(-1))

        engine.ingest(Self.inventory([Self.speakers, Self.microphone, usb], output: "speakers", input: "mic"), now: Self.at(0))

        #expect(engine.tick(now: Self.at(0.25)) == [.init(uid: "usb", direction: .input)])
        #expect(engine.list(for: .output).isEmpty)
    }

    @Test func anAirPlayReceiverReclaimsItsSlotUnderANewSessionIdentifier() {
        let receiver = "E8C4B808-3A80-4A04-A1C2-61F7A8526DF9"
        let session = AudioPriorityDevice(
            uid: "\(receiver)-7-Audio", name: "Living Room", direction: .output, isAirPlay: true)
        var engine = AudioPriorityEngine(
            lists: [.output: ["\(receiver)-3-Audio", "speakers"]], names: ["\(receiver)-3-Audio": "Living Room"],
            enabled: [.output])

        engine.ingest(Self.inventory([Self.speakers, session], output: "speakers"), now: Self.at(0))

        #expect(engine.list(for: .output) == [session.uid, "speakers"])
        #expect(engine.names == [session.uid: "Living Room", "speakers": "Speakers"])
        #expect(engine.nextWake == nil)
    }

    @Test func namesAreKeptOnlyForRankedDevices() {
        var engine = AudioPriorityEngine(
            lists: [.output: ["speakers", "offline"]], names: ["offline": "Old DAC", "gone": "Forgotten"],
            enabled: [.output])

        engine.ingest(Self.inventory([Self.speakers], output: "speakers"), now: Self.at(0))

        #expect(engine.names == ["speakers": "Speakers", "offline": "Old DAC"])
    }

    @Test func aDeviceWithAnUnusableIdentifierNeverJoinsAList() {
        let broken = AudioPriorityDevice(uid: "bad\u{7}uid", name: "Broken", direction: .output)
        var engine = Self.settled(["speakers"], [Self.speakers], current: "speakers")

        engine.ingest(Self.inventory([Self.speakers, broken], output: "speakers"), now: Self.at(0))

        #expect(engine.tick(now: Self.at(2.25)).isEmpty)
        #expect(engine.list(for: .output) == ["speakers"])
        #expect(engine.nextWake == nil)
    }
}
