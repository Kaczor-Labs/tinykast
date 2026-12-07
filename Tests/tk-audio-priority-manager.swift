import CoreAudio
import Foundation
import Synchronization
import Testing

@testable import Tinycast

/// An audio system that records where each call ran and replays what the test tells it.
private final class FakeAudioHAL: AudioPriorityHAL {
    private struct State {
        var snapshot = AudioPrioritySnapshot()
        var handlers: [UUID: @Sendable () -> Void] = [:]
        var ranOnMain = false
        var failsToSwitch = false
    }

    private let state = Mutex(State())
    private let stream = AsyncStream<String>.makeStream()
    private let gate = DispatchSemaphore(value: 0)
    private let held = Mutex(false)
    private let writeGate = DispatchSemaphore(value: 0)
    private let writesHeld = Mutex(false)

    var events: AsyncStream<String>.Iterator { stream.stream.makeAsyncIterator() }
    var ranOnMain: Bool { state.withLock { $0.ranOnMain } }
    var isListening: Bool { state.withLock { !$0.handlers.isEmpty } }

    func set(_ devices: [AudioPriorityDevice], output: String? = nil, input: String? = nil) {
        state.withLock {
            $0.snapshot = AudioPrioritySnapshot(devices: devices)
            $0.snapshot.current[.output] = output
            $0.snapshot.current[.input] = input
        }
    }

    func failToSwitch() { state.withLock { $0.failsToSwitch = true } }
    func fire() { state.withLock { Array($0.handlers.values) }.forEach { $0() } }
    func holdReads() { held.withLock { $0 = true } }
    func releaseRead() { gate.signal() }
    func holdWrites() { writesHeld.withLock { $0 = true } }
    func releaseWrite() { writeGate.signal() }

    func snapshot() throws -> AudioPrioritySnapshot {
        record("snapshot")
        if held.withLock({ $0 }) { gate.wait() }
        return state.withLock { $0.snapshot }
    }

    func setDefault(uid: String, for direction: AudioPriorityDevice.Direction) throws {
        record("set \(uid) \(direction.rawValue)")
        if writesHeld.withLock({ $0 }) { writeGate.wait() }
        if state.withLock({ $0.failsToSwitch }) { throw CocoaError(.featureUnsupported) }
    }

    func listen(_ id: UUID, onChange: @escaping @Sendable () -> Void) throws {
        state.withLock { $0.handlers[id] = onChange }
        record("listen")
    }

    func unlisten(_ id: UUID) throws {
        state.withLock { $0.handlers[id] = nil }
        record("unlisten")
    }

    private func record(_ event: String) {
        if Thread.isMainThread { state.withLock { $0.ranOnMain = true } }
        stream.continuation.yield(event)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AudioPriorityManagerTests {
    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 0)
        var failures = 0
    }

    private final class Counter: Sendable {
        let value = Mutex(0)
    }

    private static let speakers = AudioPriorityDevice(uid: "speakers", name: "Speakers", direction: .output, tier: .builtIn)
    private static let dac = AudioPriorityDevice(uid: "dac", name: "DAC", direction: .output)

    private let scratch: ScratchDefaults
    private let hal = FakeAudioHAL()
    private let clock = Clock()
    private let waits = ControlledWaits()
    private let store: AudioPriorityStore
    private let manager: AudioPriorityManager

    init() throws {
        scratch = try ScratchDefaults("tinykast-audio")
        store = AudioPriorityStore(values: TinykastValueStore(defaults: scratch.defaults))
        manager = AudioPriorityManager(
            transport: AudioPriorityTransport(hal: hal), store: store, now: { [clock] in clock.now },
            sleep: { [waits] in try await waits.suspend(for: $0) }, report: { [clock] in clock.failures += 1 })
    }

    @Test func everyCallIntoTheAudioSystemLeavesTheMainActor() async throws {
        let transport = AudioPriorityTransport(hal: hal)
        var events = hal.events

        try await Task { for try await _ in transport.changes() { break } }.value
        #expect(await events.next() == "listen")
        #expect(await events.next() == "unlisten")
        _ = try await transport.snapshot()
        try await transport.setDefault(uid: "dac", for: .output)

        #expect(!hal.ranOnMain)
    }

    @Test func startingListensAndTakesABaselineWithoutSwitching() async {
        var events = hal.events
        hal.set([Self.dac, Self.speakers], output: "dac")

        manager.update(enabled: [.output], atLaunch: true)
        #expect(await events.next() == "listen")
        #expect(await events.next() == "snapshot")
        hal.fire()
        #expect(await events.next() == "snapshot")

        #expect(store.list(for: .output) == ["dac", "speakers"])
        #expect(store.names == ["dac": "DAC", "speakers": "Speakers"])
        #expect(store.list(for: .input).isEmpty)
        #expect(!hal.ranOnMain)
    }

    @Test func aRankedDeviceConnectingSwitchesOffMainAfterTheSettleDelay() async throws {
        var events = hal.events
        var sleeps = waits.waits.makeAsyncIterator()
        store.save(["dac", "speakers"], for: .output)
        hal.set([Self.speakers], output: "speakers")
        manager.update(enabled: [.output], atLaunch: true)
        #expect(await events.next() == "listen")
        #expect(await events.next() == "snapshot")

        hal.set([Self.speakers, Self.dac], output: "speakers")
        hal.fire()
        #expect(await events.next() == "snapshot")
        let settle = try #require(await sleeps.next())
        #expect(settle.duration == .milliseconds(250))
        clock.now += 0.25
        settle.release()

        #expect(await events.next() == "set dac output")
        #expect(!hal.ranOnMain)
        #expect(clock.failures == 0)
    }

    @Test func aLaneTheUserTurnsOnIsEnforcedAndARefusedSwitchIsReported() async throws {
        var events = hal.events
        var sleeps = waits.waits.makeAsyncIterator()
        store.save(["dac", "speakers"], for: .output)
        hal.set([Self.speakers, Self.dac], output: "speakers")
        hal.failToSwitch()
        manager.update(enabled: [.output])
        #expect(await events.next() == "listen")
        #expect(await events.next() == "snapshot")
        let settle = try #require(await sleeps.next())
        #expect(settle.duration == .milliseconds(250))
        clock.now += 0.25
        settle.release()
        #expect(await events.next() == "set dac output")
        await manager.writing?.value

        #expect(clock.failures == 1)
    }

    @Test func aSwitchThatFailsAfterEveryLaneIsOffIsNotReported() async throws {
        var events = hal.events
        var sleeps = waits.waits.makeAsyncIterator()
        store.save(["dac", "speakers"], for: .output)
        hal.set([Self.speakers, Self.dac], output: "speakers")
        hal.failToSwitch()
        hal.holdWrites()
        manager.update(enabled: [.output])
        #expect(await events.next() == "listen")
        #expect(await events.next() == "snapshot")
        let settle = try #require(await sleeps.next())
        clock.now += 0.25
        settle.release()
        #expect(await events.next() == "set dac output")
        let write = manager.writing

        manager.update(enabled: [])
        hal.releaseWrite()
        await write?.value

        #expect(clock.failures == 0)
    }

    @Test func turningEveryLaneOffStopsListeningAndDropsAReadInFlight() async {
        var events = hal.events
        hal.set([Self.dac, Self.speakers], output: "dac")
        hal.holdReads()
        manager.update(enabled: [.output])
        #expect(await events.next() == "listen")
        #expect(await events.next() == "snapshot")
        let pump = manager.pump

        manager.update(enabled: [])
        hal.releaseRead()
        await pump?.value

        #expect(await events.next() == "unlisten")
        #expect(!hal.isListening)
        #expect(manager.pump == nil)
        #expect(store.list(for: .output).isEmpty)
    }

    @Test func theLiveAudioSystemIsReadOffMainAndItsDefaultIsLeftAlone() async throws {
        let before = try AudioHardwareSystem.shared.defaultOutputDevice?.uid

        let snapshot = try await AudioPriorityTransport.live.snapshot()

        let after = try AudioHardwareSystem.shared.defaultOutputDevice?.uid
        #expect(snapshot.current[.output] == before)
        #expect(snapshot.devices.allSatisfy { !$0.uid.isEmpty && !$0.name.isEmpty })
        #expect(after == before)
    }

    @Test func theLiveListenerHearsADeviceArriveAndNothingOnceRemoved() async throws {
        let hal = CoreAudioPriorityHAL()
        let first = (id: UUID(), heard: AsyncStream<Void>.makeStream(), count: Counter())
        let second = (id: UUID(), heard: AsyncStream<Void>.makeStream())
        try hal.listen(first.id) {
            first.count.value.withLock { $0 += 1 }
            first.heard.continuation.yield()
        }
        try Self.withPrivateDevice {}
        var firstChanges = first.heard.stream.makeAsyncIterator()
        await firstChanges.next()

        try hal.unlisten(first.id)
        first.count.value.withLock { $0 = 0 }
        try hal.listen(second.id) { second.heard.continuation.yield() }
        try Self.withPrivateDevice {}
        var secondChanges = second.heard.stream.makeAsyncIterator()
        await secondChanges.next()
        try hal.unlisten(second.id)

        #expect(first.count.value.withLock { $0 } == 0)
        #expect(!CoreAudioPriorityHAL.isAttached)
    }

    @Test func aSelectorThatWillNotAttachLeavesNothingBehind() {
        let log = Mutex<[String]>([])
        let relay = CoreAudioListenerRelay(
            add: { property in
                log.withLock { $0.append("add \(property.selector)") }
                return property.selector == 2 ? kAudioHardwareUnspecifiedError : noErr
            },
            remove: { property in
                log.withLock { $0.append("remove \(property.selector)") }
                return noErr
            })
        let properties = [1, 2, 3].map { CoreAudioListenerRelay.Property(7, selector: $0) }
        let heard = Counter()

        #expect(throws: AudioHardwareError.self) {
            try relay.listen(UUID(), to: properties) { heard.value.withLock { $0 += 1 } }
        }
        relay.notify(7, properties.map(\.address))

        #expect(log.withLock { $0 } == ["add 1", "add 2", "remove 1"])
        #expect(!relay.isAttached(properties))
        #expect(heard.value.withLock { $0 } == 0)
    }

    @Test func aVanishedDeviceIsDetachedAndItsRecycledIDListensAgain() throws {
        let added = Mutex<[AudioObjectPropertySelector]>([])
        let relay = CoreAudioListenerRelay(
            add: { property in
                added.withLock { $0.append(property.selector) }
                return noErr
            },
            remove: { $0.selector == 1 ? kAudioHardwareBadObjectError : kAudioHardwareUnknownPropertyError })
        let properties = [1, 2].map { CoreAudioListenerRelay.Property(7, selector: $0) }
        let first = UUID()
        try relay.listen(first, to: properties) {}

        try relay.unlisten(first)
        #expect(!relay.isAttached(properties))
        try relay.listen(UUID(), to: properties) {}

        #expect(added.withLock { $0 } == [1, 2, 1, 2])
        #expect(relay.isAttached(properties))
    }

    /// Removing a listener waits for a call in flight, as the audio system's own removal may.
    @Test func removingAListenerNeverWaitsOnACallItBlocks() throws {
        let properties = [1, 2].map { CoreAudioListenerRelay.Property(7, selector: $0) }
        let box = Mutex<CoreAudioListenerRelay?>(nil)
        let relay = CoreAudioListenerRelay(
            add: { _ in noErr },
            remove: { _ in
                let relay = box.withLock { $0 }
                let returned = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    relay?.notify(7, properties.map(\.address))
                    returned.signal()
                }
                let waited = returned.wait(timeout: .now() + .seconds(1))
                return waited == .success ? noErr : kAudioHardwareUnspecifiedError
            })
        box.withLock { $0 = relay }
        let (kept, left) = (UUID(), UUID())
        try relay.listen(kept, to: properties) {}
        try relay.listen(left, to: properties) {}

        try relay.unlisten(left)
        #expect(relay.isAttached(properties))
        try relay.unlisten(kept)

        #expect(!relay.isAttached(properties))
    }

    @Test(arguments: [
        (kAudioDeviceTransportTypeBuiltIn, AudioPriorityDevice.Tier.builtIn),
        (kAudioDeviceTransportTypeVirtual, .virtual), (kAudioDeviceTransportTypeAggregate, .virtual),
        (kAudioDeviceTransportTypeAutoAggregate, .virtual), (kAudioDeviceTransportTypeBluetooth, .hardware),
        (kAudioDeviceTransportTypeAirPlay, .hardware), (0, .hardware)
    ])
    func theTierComesFromTheTransportType(_ transport: UInt32, _ tier: AudioPriorityDevice.Tier) {
        #expect(AudioPriorityDevice.Tier(transportType: transport) == tier)
    }

    /// A device only this process sees, so the machine's defaults never move.
    private static func withPrivateDevice(_ body: () throws -> Void) throws {
        let device = try #require(
            try AudioHardwareSystem.shared.makeAggregateDevice(description: [
                kAudioAggregateDeviceNameKey: "Suite device", kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: 1
            ]))
        defer { AudioHardwareDestroyAggregateDevice(device.id) }
        try body()
    }
}

extension NoiseControlBackend {
    fileprivate static let unreachable = NoiseControlBackend(
        bluetoothDenied: { false }, headset: { nil }, apply: { _, _, _ in }, currentMode: { _ in nil },
        sleep: { _ in })
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AudioModuleTests {
    private let scratch: ScratchDefaults
    private let hal = FakeAudioHAL()
    private let switches: TinykastSwitchStore
    private let values: TinykastValueStore
    private let clock = TinykastTestClock()
    private let waits = ControlledWaits()
    private let module: AudioModule

    init() throws {
        scratch = try ScratchDefaults("tinykast-audio-module")
        switches = TinykastSwitchStore(defaults: scratch.defaults, switches: AudioAddon.switches)
        values = TinykastValueStore(defaults: scratch.defaults)
        let context = TinykastContext(
            switchStore: switches, values: values, feedback: TinykastFeedback(), hub: .unavailable,
            now: { [clock] in Date(timeIntervalSinceReferenceDate: clock.now) }, onTapsChanged: {},
            onCommandsChanged: {})
        module = AudioModule(
            context, hal: hal, backend: .unreachable, sleep: { [waits] in try await waits.suspend(for: $0) })
    }

    @Test func theAudioSystemIsListenedToOnlyWhileAPrioritySwitchIsOn() async {
        var events = hal.events
        switches.set(AudioAddon.noiseControl, on: true)
        module.start()
        #expect(module.priority.pump == nil)

        switches.set(AudioAddon.microphonePriority, on: true)
        module.switchesChanged()
        #expect(await events.next() == "listen")
        #expect(await events.next() == "snapshot")
        let pump = module.priority.pump

        switches.set(AudioAddon.microphonePriority, on: false)
        module.switchesChanged()
        #expect(await events.next() == "unlisten")
        await pump?.value
        #expect(module.priority.pump == nil)
        #expect(!hal.isListening)
        module.stop(reason: .disabled)
    }

    @Test func anOrderEditedInSettingsIsEnforcedByTheRunningModule() async throws {
        var events = hal.events
        var sleeps = waits.waits.makeAsyncIterator()
        let store = AudioPriorityStore(values: values)
        store.save(["speakers", "dac"], for: .output)
        hal.set(
            [
                AudioPriorityDevice(uid: "speakers", name: "Speakers", direction: .output, tier: .builtIn),
                AudioPriorityDevice(uid: "dac", name: "DAC", direction: .output)
            ], output: "speakers")
        hal.holdReads()
        switches.set(AudioAddon.outputPriority, on: true)
        module.start()
        #expect(await events.next() == "listen")
        #expect(await events.next() == "snapshot")

        store.save(["dac", "speakers"], for: .output)
        _ = try #require(await sleeps.next())
        hal.releaseRead()
        let settle = try #require(await sleeps.next())
        clock.now += 0.25
        settle.release()

        #expect(await events.next() == "set dac output")
        module.stop(reason: .disabled)
    }

    @Test(arguments: ["{", "42", "\"speakers\"", "{\"dac\": 1}", "[1, null, [\"dac\"]]"])
    func aStoredValueThatIsNoListReadsAsEmptyAndIsReplaced(_ text: String) {
        values.set(text, for: "audio.priority.output.list")
        values.set(text, for: "audio.priority.names")
        let store = AudioPriorityStore(values: values)

        #expect(store.list(for: .output).isEmpty)
        #expect(store.names.isEmpty)

        store.save([.output: ["dac"]], names: ["dac": "DAC"])
        #expect(store.list(for: .output) == ["dac"])
        #expect(store.names == ["dac": "DAC"])
    }

    @Test func stoppingTheModuleStopsListening() async {
        var events = hal.events
        switches.set(AudioAddon.outputPriority, on: true)
        module.start()
        #expect(await events.next() == "listen")
        #expect(await events.next() == "snapshot")

        module.stop(reason: .disabled)

        #expect(await events.next() == "unlisten")
        #expect(module.priority.pump == nil)
    }
}
