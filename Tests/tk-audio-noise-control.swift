import Foundation
import Synchronization
import Testing

@testable import Tinycast

/// A headset that changes mode only over the routes the test allows.
private final class FakeHeadset: Sendable {
    struct State {
        var headset: NoiseControlHeadsetState?
        var denied = false
        var working: Set<NoiseControlBackend.Route> = [.classicPeer, .aacp]
        var broken: Set<NoiseControlBackend.Route> = []
        var readsUntilChange = 0
        var pending: NoiseControlMode?
        var applied: [String] = []
        var sleeps: [Duration] = []
        var headsetReads = 0
    }

    let state: Mutex<State>

    init(_ headset: NoiseControlHeadsetState?) { state = Mutex(State(headset: headset)) }

    var backend: NoiseControlBackend {
        NoiseControlBackend(
            bluetoothDenied: { self.state.withLock { $0.denied } },
            headset: {
                self.state.withLock {
                    $0.headsetReads += 1
                    return $0.headset
                }
            },
            apply: { _, mode, route in
                try self.state.withLock {
                    $0.applied.append("\(route) \(mode.rawValue)")
                    if $0.broken.contains(route) { throw NoiseControlError.channelUnavailable }
                    if $0.working.contains(route) { $0.pending = mode }
                }
            },
            currentMode: { _ in
                self.state.withLock {
                    if let pending = $0.pending {
                        if $0.readsUntilChange > 0 {
                            $0.readsUntilChange -= 1
                        } else {
                            $0.headset?.currentMode = pending
                            $0.pending = nil
                        }
                    }
                    return $0.headset?.currentMode
                }
            },
            sleep: { duration in self.state.withLock { $0.sleeps.append(duration) } })
    }
}

struct NoiseControlTests {
    private static let all: [NoiseControlMode] = [.noiseCancellation, .transparency, .adaptive, .off]

    private static func buds(
        _ mode: NoiseControlMode? = .noiseCancellation, modes: [NoiseControlMode] = all,
        id: UInt32 = 71, address: String = "aa-bb-cc-dd-ee-01"
    ) -> NoiseControlHeadsetState {
        NoiseControlHeadsetState(
            address: address, name: "Earbuds", audioDeviceID: id, currentMode: mode, supportedModes: modes,
            inEarDetectionEnabled: true, primaryInEar: .inEar, secondaryInEar: .inEar)
    }

    private static func target(
        _ request: NoiseControlRequest, _ state: NoiseControlHeadsetState
    ) -> Result<NoiseControlMode, NoiseControlError> {
        NoiseControlPolicy.target(for: request, state: state)
    }

    @Test(arguments: [
        (UInt32(0x30000), true, all), (0x30000, false, [.noiseCancellation, .transparency, .off]),
        (0x10000, false, [.noiseCancellation, .off]), (0x20000, true, [.transparency, .adaptive, .off])
    ])
    func theHeadsetsOwnFeatureBitsDecideItsModes(_ features: UInt32, _ adaptive: Bool, _ expected: [NoiseControlMode]) {
        let modes = NoiseControlPolicy.supportedModes(
            appleFeatureBitMask: features, hasAdaptive: adaptive, vendorID: 0x1234, productID: 1)
        #expect(modes == expected)
    }

    @Test(arguments: [
        (UInt16(0x004C), UInt16(0x2014), all), (0x004C, 0x200E, [.noiseCancellation, .transparency, .off]),
        (0x004C, 0x9999, []), (0x1234, 0x2014, [])
    ])
    func aHeadsetWithNoFeatureBitsYetFallsBackToItsProduct(_ vendor: UInt16, _ product: UInt16, _ expected: [NoiseControlMode]) {
        let modes = NoiseControlPolicy.supportedModes(
            appleFeatureBitMask: 0, hasAdaptive: true, vendorID: vendor, productID: product)
        #expect(modes == expected)
    }

    @Test(arguments: [
        (NoiseControlMode.noiseCancellation, NoiseControlMode.transparency), (.transparency, .adaptive),
        (.adaptive, .noiseCancellation), (.off, .noiseCancellation)
    ])
    func cyclingWalksTheRingAndSkipsOff(_ current: NoiseControlMode, _ next: NoiseControlMode) {
        #expect(Self.target(.cycle, Self.buds(current)) == .success(next))
    }

    @Test func cyclingWithoutAdaptiveAlternatesAndAnUnknownModeStartsTheRing() {
        let modes: [NoiseControlMode] = [.noiseCancellation, .transparency, .off]
        #expect(Self.target(.cycle, Self.buds(.transparency, modes: modes)) == .success(.noiseCancellation))
        #expect(Self.target(.cycle, Self.buds(nil)) == .success(.noiseCancellation))
        #expect(Self.target(.cycle, Self.buds(.off, modes: [.noiseCancellation, .off])) == .failure(.noCapableHeadset))
    }

    @Test func aModeTheHeadsetLacksIsRefused() {
        let state = Self.buds(modes: [.noiseCancellation, .transparency, .off])
        #expect(Self.target(.set(.adaptive), state) == .failure(.modeUnsupported(.adaptive)))
        #expect(Self.target(.set(.off), state) == .success(.off))
    }

    @Test(arguments: [InEarStatus.outOfEar, .inCase])
    func oneEarbudOutBlocksNoiseCancellationAndAdaptiveOnly(_ secondary: InEarStatus) {
        var state = Self.buds(.transparency)
        state.secondaryInEar = secondary

        #expect(Self.target(.set(.noiseCancellation), state) == .failure(.requiresBothEars(.noiseCancellation)))
        #expect(Self.target(.set(.adaptive), state) == .failure(.requiresBothEars(.adaptive)))
        #expect(Self.target(.set(.off), state) == .success(.off))
        #expect(Self.target(.cycle, state) == .failure(.requiresBothEars(.adaptive)))

        state.oneBudANCEnabled = true
        #expect(Self.target(.set(.noiseCancellation), state) == .success(.noiseCancellation))
        state.oneBudANCEnabled = false
        state.inEarDetectionEnabled = false
        #expect(Self.target(.set(.noiseCancellation), state) == .success(.noiseCancellation))
    }

    @Test(arguments: [
        (InEarStatus.onEar, InEarStatus.unknown, true), (.inEar, .unknown, true), (.offEar, .unknown, false),
        (.onNeck, .unknown, false)
    ])
    func anOverEarHeadsetCountsAsWornByItsOneSensor(_ primary: InEarStatus, _ secondary: InEarStatus, _ allowed: Bool) {
        var state = Self.buds(.transparency)
        state.primaryInEar = primary
        state.secondaryInEar = secondary

        let expected: Result<NoiseControlMode, NoiseControlError> =
            allowed ? .success(.noiseCancellation) : .failure(.requiresBothEars(.noiseCancellation))
        #expect(Self.target(.set(.noiseCancellation), state) == expected)
    }

    @Test func theHeadsetPlayingNowIsPreferredThenTheOnlyOneConnected() {
        let first = Self.buds(id: 71, address: "aa-bb-cc-dd-ee-01")
        let second = Self.buds(id: 72, address: "aa-bb-cc-dd-ee-02")
        let plain = Self.buds(modes: [], id: 73, address: "aa-bb-cc-dd-ee-03")
        func preferred(_ connected: [NoiseControlHeadsetState], id: UInt32 = 0, uid: String? = nil) -> String? {
            NoiseControlPolicy.preferredHeadset(from: connected, defaultOutputID: id, defaultOutputUID: uid)?.address
        }

        #expect(preferred([first, second], id: 72) == second.address)
        #expect(preferred([first, second], id: 9, uid: "AA-BB-CC-DD-EE-02:output") == second.address)
        #expect(preferred([first, plain], id: 73) == first.address)
        #expect(preferred([first, second], id: 9, uid: "BuiltInSpeakerDevice") == nil)
        #expect(preferred([plain]) == nil)
    }

    @Test func aModeAlreadyActiveSendsNothing() async throws {
        let fake = FakeHeadset(Self.buds(.transparency))

        let outcome = try await NoiseControlSwitcher.run(.set(.transparency), backend: fake.backend)

        #expect(outcome == .init(headset: "Earbuds", mode: .transparency))
        #expect(fake.state.withLock { $0.applied.isEmpty && $0.sleeps.isEmpty })
    }

    @Test func aSwitchIsConfirmedByReadingTheModeBack() async throws {
        let fake = FakeHeadset(Self.buds(.noiseCancellation))
        fake.state.withLock { $0.readsUntilChange = 2 }

        let outcome = try await NoiseControlSwitcher.run(.cycle, backend: fake.backend)

        #expect(outcome.mode == .transparency)
        #expect(fake.state.withLock { $0.applied } == ["classicPeer 3"])
        #expect(fake.state.withLock { $0.sleeps } == [.milliseconds(40), .milliseconds(40)])
    }

    @Test(arguments: [false, true])
    func theDirectChannelIsTriedWhenTheSystemRouteChangesNothing(_ systemRouteThrows: Bool) async throws {
        let fake = FakeHeadset(Self.buds(.transparency))
        fake.state.withLock {
            $0.working = [.aacp]
            if systemRouteThrows { $0.broken = [.classicPeer] }
        }

        let outcome = try await NoiseControlSwitcher.run(.set(.adaptive), backend: fake.backend)

        #expect(outcome.mode == .adaptive)
        #expect(fake.state.withLock { $0.applied } == ["classicPeer 4", "aacp 4"])
        #expect(fake.state.withLock { $0.sleeps.count } == (systemRouteThrows ? 0 : 30))
    }

    @Test func aHeadsetThatNeverChangesTimesOutWithWhatItStillReports() async {
        let fake = FakeHeadset(Self.buds(.transparency))
        fake.state.withLock { $0.working = [] }

        await #expect(throws: NoiseControlError.verificationTimedOut(expected: .off, actual: .transparency)) {
            try await NoiseControlSwitcher.run(.set(.off), backend: fake.backend)
        }
        #expect(fake.state.withLock { $0.applied } == ["classicPeer 1", "aacp 1"])
        #expect(fake.state.withLock { $0.sleeps.count } == 60)
    }

    @Test func deniedBluetoothFailsBeforeAnyDeviceIsRead() async {
        let fake = FakeHeadset(Self.buds())
        fake.state.withLock { $0.denied = true }

        await #expect(throws: NoiseControlError.bluetoothPermissionDenied) {
            try await NoiseControlSwitcher.run(.cycle, backend: fake.backend)
        }
        #expect(fake.state.withLock { $0.headsetReads } == 0)
    }

    @Test func noHeadsetAndAnUnwearableModeFailWithoutSending() async {
        let none = FakeHeadset(nil)
        var oneOut = Self.buds(.transparency)
        oneOut.secondaryInEar = .inCase
        let half = FakeHeadset(oneOut)

        await #expect(throws: NoiseControlError.noCapableHeadset) {
            try await NoiseControlSwitcher.run(.cycle, backend: none.backend)
        }
        await #expect(throws: NoiseControlError.requiresBothEars(.noiseCancellation)) {
            try await NoiseControlSwitcher.run(.set(.noiseCancellation), backend: half.backend)
        }
        #expect(half.state.withLock { $0.applied.isEmpty })
    }
}

@MainActor
struct NoiseControlFeedbackTests {
    private final class Messages {
        var shown: [String] = []
        var tones: [DialogTone] = []
    }

    private let messages = Messages()

    private func coordinator(_ fake: FakeHeadset) -> NoiseControlCoordinator {
        var feedback = TinykastFeedback()
        feedback.message = { [messages] text, tone in
            messages.shown.append(text)
            messages.tones.append(tone)
        }
        return NoiseControlCoordinator(backend: fake.backend, feedback: feedback)
    }

    private static func buds(_ mode: NoiseControlMode) -> NoiseControlHeadsetState {
        NoiseControlHeadsetState(
            address: "aa-bb-cc-dd-ee-01", name: "Earbuds", currentMode: mode,
            supportedModes: [.noiseCancellation, .transparency, .off], inEarDetectionEnabled: true,
            primaryInEar: .inEar, secondaryInEar: .inEar)
    }

    @Test func aSwitchShowsTheNewModeInTheHUD() async {
        let coordinator = coordinator(FakeHeadset(Self.buds(.noiseCancellation)))

        coordinator.run(.set(.transparency))
        await coordinator.work?.value

        #expect(messages.shown == ["Transparency"])
        #expect(messages.tones == [.success])
    }

    @Test func pressesRunInOrderEachFromTheModeBeforeIt() async {
        let coordinator = coordinator(FakeHeadset(Self.buds(.noiseCancellation)))

        coordinator.run(.cycle)
        coordinator.run(.cycle)
        await coordinator.work?.value

        #expect(messages.shown == ["Transparency", "Noise Cancellation"])
    }

    @Test(arguments: [
        (NoiseControlRequest.set(.adaptive), "Adaptive is not available on these headphones"),
        (.set(.off), "Couldn’t switch to Off")
    ])
    func aFailureSaysWhatWentWrongInTheHUD(_ request: NoiseControlRequest, _ text: String) async {
        let fake = FakeHeadset(Self.buds(.transparency))
        fake.state.withLock { $0.working = [] }
        let coordinator = coordinator(fake)

        coordinator.run(request)
        await coordinator.work?.value

        #expect(messages.shown == [text])
        #expect(messages.tones == [.danger])
    }

    @Test func noHeadsetAndDeniedBluetoothEachGetTheirOwnMessage() async {
        let denied = FakeHeadset(nil)
        denied.state.withLock { $0.denied = true }
        let none = coordinator(FakeHeadset(nil))
        let blocked = coordinator(denied)

        none.run(.cycle)
        await none.work?.value
        blocked.run(.cycle)
        await blocked.work?.value

        #expect(
            messages.shown == [
                "No AirPods or Beats with noise control are connected",
                "Allow Bluetooth for Tinykast in System Settings"
            ])
    }

    @Test func stoppingDropsAPressThatHasNotRunYet() async {
        let coordinator = coordinator(FakeHeadset(Self.buds(.noiseCancellation)))

        coordinator.run(.cycle)
        let work = coordinator.work
        coordinator.stop()
        await work?.value

        #expect(messages.shown.isEmpty)
    }
}
