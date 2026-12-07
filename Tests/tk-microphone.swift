import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import Tinycast

/// CoreAudio as a list of inputs in memory; every call is counted with the thread it came on.
final class FakeMicrophoneAudio: MicrophoneAudioAccess {
    struct State {
        var inputs: [MicrophoneInput]
        var failing: Set<String> = []
        /// Inputs something else keeps opening: a write that silences them does not hold.
        var reopened: Set<String> = []
        var writes: [String] = []
        var calls = 0
        var mainThreadCalls = 0
        var listens = 0
        var isListening = false
        var notice: (@Sendable (MicrophoneNotice) -> Void)?

        mutating func called() {
            calls += 1
            if Thread.isMainThread { mainThreadCalls += 1 }
        }
    }

    let state: Mutex<State>

    init(_ inputs: [MicrophoneInput]) { state = Mutex(State(inputs: inputs)) }

    var current: [MicrophoneInput] { state.withLock { $0.inputs } }
    var writes: [String] { state.withLock { $0.writes } }

    func inputs() -> MicrophoneInventory {
        state.withLock { state in
            state.called()
            return MicrophoneInventory(inputs: state.inputs)
        }
    }

    func write(
        _ levels: [MicrophoneInput.Level], control: MicrophoneInput.Control, on input: MicrophoneInput
    ) throws(MicrophoneInput.Failure) {
        let written = state.withLock { state -> Bool in
            state.called()
            state.writes.append("\(input.uid) \(control) \(levels.map(\.value))")
            guard !state.failing.contains(input.uid),
                let index = state.inputs.firstIndex(where: { $0.uid == input.uid })
            else { return false }
            if state.reopened.contains(input.uid) { return true }
            if control == .mute { state.inputs[index].mute = levels } else { state.inputs[index].volume = levels }
            return true
        }
        if !written { throw MicrophoneInput.Failure.write(input.uid, -1) }
    }

    func listen(
        to inputs: [MicrophoneInput], on queue: DispatchQueue, notice: @escaping @Sendable (MicrophoneNotice) -> Void
    ) {
        state.withLock { state in
            state.called()
            state.listens += 1
            state.isListening = true
            state.notice = notice
        }
    }

    func stopListening() {
        state.withLock { state in
            state.called()
            state.isListening = false
            state.notice = nil
        }
    }

    func send(_ notice: MicrophoneNotice) {
        state.withLock { $0.notice }?(notice)
    }
}

@MainActor
struct TinykastMicrophoneTests {
    private final class Steps: Sendable {
        private let queued = Mutex<[@Sendable () -> Void]>([])

        var count: Int { queued.withLock { $0.count } }

        func add(_ block: @escaping @Sendable () -> Void) { queued.withLock { $0.append(block) } }

        func runAll() {
            while true {
                let due = queued.withLock { queued in
                    defer { queued = [] }
                    return queued
                }
                if due.isEmpty { return }
                for block in due { block() }
            }
        }
    }

    private final class Reports: Sendable {
        private let received = Mutex<[MicrophoneMuteWorker.Report]>([])

        var all: [MicrophoneMuteWorker.Report] { received.withLock { $0 } }

        func add(_ report: MicrophoneMuteWorker.Report) { received.withLock { $0.append(report) } }
    }

    private static func input(_ uid: String, mute: [Float] = [], volume: [Float] = [0.7]) -> MicrophoneInput {
        let levels: ([Float]) -> [MicrophoneInput.Level] = { values in
            values.enumerated().map { .init(element: UInt32($0.offset), value: $0.element) }
        }
        return MicrophoneInput(id: 1, uid: uid, mute: levels(mute), volume: levels(volume))
    }

    private func makeWorker(
        _ audio: FakeMicrophoneAudio, _ steps: Steps, _ reports: Reports = Reports()
    ) -> MicrophoneMuteWorker {
        MicrophoneMuteWorker(
            audio: audio, wanted: false, saved: nil,
            environment: .init(
                clock: { 1 }, enqueue: { steps.add($0) }, after: { _, _ in }, save: { _, _ in },
                report: { reports.add($0) }))
    }

    @Test func anEngagedSwitchOverALiveLevelIsNotSilence() {
        #expect(!Self.input("a", mute: [1], volume: [0.7]).isSilenced)
        #expect(Self.input("a", mute: [0], volume: [0]).isSilenced)
        #expect(Self.input("a", mute: [1], volume: []).isSilenced)
        #expect(!Self.input("a", mute: [], volume: []).isSilenced)
    }

    @Test func mutingZeroesTheVolumeAlongsideTheSwitchAndUnmutingGivesBothBack() {
        let before = Self.input("usb", mute: [0], volume: [0.7])
        let audio = FakeMicrophoneAudio([before])
        var engine = MicrophoneMuteEngine(wanted: false, saved: nil)
        engine.request(muted: true)
        #expect(engine.sweep(audio, now: 1).outcome == .init(isMuted: true))
        #expect(audio.writes == ["usb mute [1.0]", "usb volume [0.0]"])

        var relaunched = MicrophoneMuteEngine(wanted: true, saved: engine.saved)
        #expect(!relaunched.isIdle)
        relaunched.request(muted: false)
        let restored = relaunched.sweep(audio, now: 2)
        #expect(restored.outcome == .init())
        #expect(restored.inputs == [before])
        #expect(relaunched.isIdle && relaunched.saved == nil)
    }

    @Test func anInputTheUserSilencedIsNeverOpened() {
        let quiet = Self.input("quiet", volume: [0])
        let audio = FakeMicrophoneAudio([quiet])
        var engine = MicrophoneMuteEngine(wanted: false, saved: nil)
        engine.request(muted: true)
        #expect(engine.sweep(audio, now: 1).outcome.isMuted)
        engine.request(muted: false)
        _ = engine.sweep(audio, unmuteUntracked: true, now: 2)
        #expect(audio.writes.isEmpty && audio.current == [quiet])
    }

    @Test func anInputThatKeepsReopeningIsRetriedWithABackoff() {
        let audio = FakeMicrophoneAudio([Self.input("fought")])
        audio.state.withLock { $0.reopened = ["fought"] }
        var engine = MicrophoneMuteEngine(wanted: false, saved: nil)
        engine.request(muted: true)
        for _ in 0...MicrophoneRetry.freeAttempts { _ = engine.sweep(audio, now: 10) }
        #expect(audio.writes.count == MicrophoneRetry.freeAttempts + 1)

        let held = engine.sweep(audio, now: 10).outcome
        #expect(audio.writes.count == MicrophoneRetry.freeAttempts + 1)
        #expect(held.retryAt == 10.25 && !held.isMuted)

        #expect(engine.sweep(audio, now: 10.25).outcome.retryAt == nil)
        #expect(audio.writes.count == MicrophoneRetry.freeAttempts + 2)
        #expect(engine.sweep(audio, now: 10.3).outcome.retryAt == 10.75)
    }

    @Test func aRetryLimitEndsTimedRetriesAndAHeldWriteForgetsTheFight() {
        var retry = MicrophoneRetry()
        for _ in 0..<MicrophoneRetry.maximumAttempts { retry.wrote(at: 0) }
        #expect(!retry.isTimed && retry.notBefore == MicrophoneRetry.longestWait)
        retry.sawSilence(at: MicrophoneRetry.settle)
        let allowed = retry.allows(at: MicrophoneRetry.settle)
        #expect(retry.isTimed && allowed)
    }

    @Test func oneUnreadableDeviceDoesNotStopTheSweep() {
        func read(_ device: Int) throws(MicrophoneInput.Failure) -> MicrophoneInput? {
            if device == 2 { throw .read(-1) }
            return MicrophoneInput(id: UInt32(device), uid: "\(device)", mute: [], volume: [])
        }
        let inventory = MicrophoneInventory.collect([1, 2, 3], read: read)
        #expect(inventory.inputs.map(\.uid) == ["1", "3"])
        #expect(inventory.unreadable == 1 && inventory.failure == nil)
    }

    @Test func aFailedWriteIsReportedAndTheOtherInputsStillMute() {
        let audio = FakeMicrophoneAudio([Self.input("a"), Self.input("b")])
        audio.state.withLock { $0.failing = ["a"] }
        var engine = MicrophoneMuteEngine(wanted: false, saved: nil)
        engine.request(muted: true)
        let outcome = engine.sweep(audio, now: 1).outcome
        #expect(outcome.failures == [.write("a", -1)] && !outcome.isMuted)
        #expect(audio.current.map(\.isSilenced) == [false, true])
    }

    @Test func noInputAndAnUnreadableSaveAreFailures() {
        var engine = MicrophoneMuteEngine(wanted: true, saved: Data("junk".utf8))
        #expect(engine.sweep(FakeMicrophoneAudio([]), now: 1).outcome.failures == [.invalidSavedLevels, .noInputs])
    }

    @Test func f4F5AndTheRemappedDictationKeyToggleOncePerPress() {
        for code in [MicrophoneKeyPolicy.f4KeyCode, MicrophoneKeyPolicy.f5KeyCode, MicrophoneKeyPolicy.f20KeyCode] {
            #expect(MicrophoneKeyPolicy.action(keyCode: code, flags: [], isDown: true, isRepeat: false) == .toggle)
            #expect(MicrophoneKeyPolicy.action(keyCode: code, flags: [], isDown: true, isRepeat: true) == .swallow)
            #expect(MicrophoneKeyPolicy.action(keyCode: code, flags: [], isDown: false, isRepeat: false) == .swallow)
            #expect(
                MicrophoneKeyPolicy.action(keyCode: code, flags: .maskCommand, isDown: true, isRepeat: false) == .pass)
        }
        #expect(MicrophoneKeyPolicy.action(keyCode: 97, flags: [], isDown: true, isRepeat: false) == .pass)
        #expect(MicrophoneKeyPolicy.dictationKeyUsage == 0xC_0000_00CF && MicrophoneKeyPolicy.f20Usage == 0x7_0000_006F)
    }

    @Test func anIdleWorkerTouchesNoAudioAndListensOnlyWhileItOwnsAnInput() {
        let audio = FakeMicrophoneAudio([Self.input("a")])
        let steps = Steps()
        let reports = Reports()
        let worker = makeWorker(audio, steps, reports)
        worker.start()
        steps.runAll()
        #expect(audio.state.withLock { $0.calls } == 0)

        worker.request(muted: true, unmuteUntracked: false, id: 1)
        steps.runAll()
        #expect(audio.state.withLock { $0.isListening })
        #expect(reports.all == [.init(outcome: .init(isMuted: true), request: 1)])

        worker.request(muted: false, unmuteUntracked: true, id: 2)
        steps.runAll()
        #expect(!audio.state.withLock { $0.isListening })
        #expect(audio.current == [Self.input("a")])
    }

    @Test func aBurstOfNoticesBecomesOneSweep() {
        let audio = FakeMicrophoneAudio([Self.input("a")])
        let steps = Steps()
        let reports = Reports()
        let worker = makeWorker(audio, steps, reports)
        worker.request(muted: true, unmuteUntracked: false, id: 1)
        steps.runAll()

        for _ in 0..<3 { audio.send(.control) }
        #expect(steps.count == 1)
        steps.runAll()
        #expect(reports.all.count == 2 && reports.all.last?.request == nil)
        #expect(audio.state.withLock { $0.listens } == 1)
    }

    @Test func aRestartedAudioDaemonGetsItsListenersAndItsSilenceBack() {
        let audio = FakeMicrophoneAudio([Self.input("a")])
        let steps = Steps()
        let worker = makeWorker(audio, steps)
        worker.request(muted: true, unmuteUntracked: false, id: 1)
        steps.runAll()

        audio.state.withLock { $0.inputs = [Self.input("a")] }
        audio.send(.restarted)
        steps.runAll()
        #expect(audio.state.withLock { $0.listens } == 2)
        #expect(audio.current.map(\.isSilenced) == [true])
    }

    @Test func stoppingGivesEveryInputBackAndDropsTheListeners() {
        let audio = FakeMicrophoneAudio([Self.input("a")])
        let steps = Steps()
        let reports = Reports()
        let worker = makeWorker(audio, steps, reports)
        worker.request(muted: true, unmuteUntracked: false, id: 1)
        steps.runAll()
        let notice = audio.state.withLock { $0.notice }

        worker.stop(id: 2)
        steps.runAll()
        #expect(audio.current == [Self.input("a")])
        #expect(!audio.state.withLock { $0.isListening })
        #expect(reports.all.last == .init(outcome: .init(), request: 2))

        notice?(.control)
        steps.runAll()
        #expect(reports.all.count == 2)
    }

    @Test func coreAudioIsNeverCalledOnTheMainThread() async {
        let audio = FakeMicrophoneAudio([Self.input("a")])
        let (stream, continuation) = AsyncStream.makeStream(of: MicrophoneMuteWorker.Report.self)
        let worker = MicrophoneMuteWorker(
            audio: audio, wanted: false, saved: nil,
            environment: .init(save: { _, _ in }, report: { continuation.yield($0) }))
        worker.request(muted: true, unmuteUntracked: false, id: 1)
        var reports = stream.makeAsyncIterator()
        let report = await reports.next()
        #expect(report?.outcome.isMuted == true)
        #expect(audio.state.withLock { $0.calls } > 0)
        #expect(audio.state.withLock { $0.mainThreadCalls } == 0)
        worker.stop(id: 2)
    }
}

@MainActor
struct TinykastMicrophoneModuleTests {
    @MainActor
    private final class Remaps {
        var calls: [Bool] = []
    }

    private static let loud = [
        MicrophoneInput(id: 1, uid: "a", mute: [.init(element: 0, value: 0)], volume: [.init(element: 0, value: 0.7)]),
        MicrophoneInput(id: 2, uid: "b", mute: [], volume: [.init(element: 0, value: 0.4)]),
    ]

    private let rig: TinykastTapRig
    private let audio = FakeMicrophoneAudio(Self.loud)
    private let remaps = Remaps()

    init() throws {
        rig = try TinykastTapRig("tinykast-microphone", switches: MicrophoneAddon.switches)
    }

    private func makeModule() -> MicrophoneMuteModule {
        MicrophoneMuteModule(context: rig.context, audio: audio, remap: { [remaps] in remaps.calls.append($0) }) {
            var environment = $0
            environment.enqueue = { $0() }
            return environment
        }
    }

    @Test func f5MutesEveryMicrophoneAndF4GivesThemBack() async throws {
        let module = makeModule()
        module.start()
        #expect(try rig.press(MicrophoneKeyPolicy.f5KeyCode) == .swallow)
        #expect(try rig.press(MicrophoneKeyPolicy.f5KeyCode, down: false) == .swallow)
        await rig.settle()
        #expect(audio.current.map(\.isSilenced) == [true, true] && module.isMuted)
        #expect(rig.messages == [String(localized: "Microphone Muted", table: "Tinykast")])
        #expect(rig.scratch.defaults.bool(forKey: MicrophoneMuteModule.mutedKey))
        #expect(rig.scratch.defaults.data(forKey: MicrophoneMuteModule.restoreKey) != nil)

        #expect(try rig.press(MicrophoneKeyPolicy.f4KeyCode) == .swallow)
        await rig.settle()
        #expect(audio.current == Self.loud && !module.isMuted)
        #expect(rig.messages.last == String(localized: "Microphone Unmuted", table: "Tinykast"))
        #expect(rig.scratch.defaults.data(forKey: MicrophoneMuteModule.restoreKey) == nil)
        module.stop(reason: .disabled)
    }

    @Test func theDictationKeyIsTakenOnlyWhileTheTapIsLive() async {
        rig.trusted = false
        let module = makeModule()
        module.start()
        #expect(remaps.calls.isEmpty)

        rig.trusted = true
        rig.hub.refreshPermission()
        await rig.settle()
        #expect(remaps.calls == [true])

        module.stop(reason: .disabled)
        #expect(remaps.calls == [true, false])
        #expect(rig.hub.subscriberCount == 0 && !rig.hub.isLive)
    }

    @Test func aDictationKeyLeftOnF20ByACrashIsGivenBackAtTheNextLaunch() throws {
        typealias Key = MicrophoneDictationKey<FakeKeyboardHardware.Client>
        let directory = try ScratchDirectory("tinykast-dictation-key")
        let hardware = FakeKeyboardHardware()
        let original = [HIDKeyMapping(source: HIDKeyMapping.capsLock, destination: 0x7_0000_006F)]
        hardware.mappings[1] = original
        let launch = { [defaults = rig.scratch.defaults] in
            Key(defaults: defaults, lock: directory.url.appending(path: "dictation.lock")) {
                FakeKeyboardHardware.Client(hardware: hardware)
            }
        }
        var crashed: Key? = launch()
        crashed?.apply(true)
        #expect(hardware.mappings[1] == original + [Key.mapping])
        crashed = nil

        launch().clearLeftovers()

        #expect(hardware.mappings[1] == original)
    }

    @Test func turningTheSwitchOffUnmutesAndStopsListening() async {
        let module = makeModule()
        module.start()
        module.setMuted(true)
        await rig.settle()
        #expect(audio.current.map(\.isSilenced) == [true, true])

        module.stop(reason: .disabled)
        await rig.settle()
        #expect(audio.current == Self.loud)
        #expect(!audio.state.withLock { $0.isListening })
        #expect(!rig.scratch.defaults.bool(forKey: MicrophoneMuteModule.mutedKey))
    }

    @Test func aMuteKeptAcrossARelaunchIsEnforcedAgain() async {
        rig.scratch.defaults.set(true, forKey: MicrophoneMuteModule.mutedKey)
        let module = makeModule()
        module.start()
        await rig.settle()
        #expect(audio.current.map(\.isSilenced) == [true, true] && module.isMuted)
        #expect(rig.messages.isEmpty)
        module.stop(reason: .disabled)
    }

    @Test func aMicrophoneThatCannotBeMutedIsReported() async {
        audio.state.withLock { $0.failing = ["b"] }
        let module = makeModule()
        module.start()
        module.setMuted(true)
        await rig.settle()
        #expect(rig.messages == [String(localized: "Couldn't mute every microphone", table: "Tinykast")])
        module.stop(reason: .disabled)
    }
}
