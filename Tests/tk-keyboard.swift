import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct HideCommandMTests {
    @MainActor
    private final class Desk {
        var front: HideCommandMTarget? = .init(
            processIdentifier: 42, bundleIdentifier: "com.example.editor", canHide: true)
        var hasWindows = true
        var hides = true
        var hidden: [Int32] = []
        var replayed: [Int32] = []
    }

    private let rig: TinykastTapRig
    private let desk = Desk()
    private let module: HideCommandMModule

    init() throws {
        rig = try TinykastTapRig("tinykast-hide", switches: HideCommandMAddon.switches)
        module = HideCommandMModule(
            context: rig.context,
            system: HideCommandMSystem(
                ownPID: 1, frontmost: { [desk] in desk.front }, commandCharacter: { $0 == 46 ? "m" : nil },
                hasWindows: { [desk] _ in desk.hasWindows },
                hide: { [desk] in
                    desk.hidden.append($0)
                    return desk.hides
                },
                replay: { [desk] pid, _ in desk.replayed.append(pid) }))
    }

    @Test func commandMHidesTheFrontAppAndIsSwallowed() async throws {
        module.start()
        #expect(try rig.press(46, flags: .maskCommand) == .swallow)
        await rig.settle()
        #expect(desk.hidden == [42] && desk.replayed.isEmpty)

        #expect(try rig.press(46, flags: .maskCommand, isRepeat: true) == .swallow)
        #expect(try rig.press(46, flags: [.maskCommand, .maskShift]) == .pass)
        #expect(try rig.press(46) == .pass)
        await rig.settle()
        #expect(desk.hidden == [42])

        module.stop(reason: .disabled)
        #expect(rig.hub.subscriberCount == 0 && !rig.hub.isLive)
    }

    @Test func aRefusedHideGivesTheKeyBack() async throws {
        desk.hides = false
        module.start()
        try rig.press(46, flags: .maskCommand)
        await rig.settle()
        #expect(desk.replayed == [42])
    }

    @Test func finderWithNoWindowKeepsItsOwnCommandM() async throws {
        desk.front = .init(
            processIdentifier: 42, bundleIdentifier: HideCommandMPolicy.finderBundleIdentifier, canHide: true)
        desk.hasWindows = false
        module.start()
        try rig.press(46, flags: .maskCommand)
        await rig.settle()
        #expect(desk.hidden.isEmpty && desk.replayed == [42])
    }

    @Test func anAppThatShowsAnotherComputerKeepsCommandM() async throws {
        module.start()
        for bundleID in ["com.utmapp.UTM", "com.apple.ScreenSharing"] {
            desk.front = .init(processIdentifier: 42, bundleIdentifier: bundleID, canHide: true)
            module.refreshTarget()
            #expect(try rig.press(46, flags: .maskCommand) == .pass)
        }
        await rig.settle()
        #expect(desk.hidden.isEmpty && desk.replayed.isEmpty)
    }

    @Test func anAccessoryAndTheAppItselfKeepTheirKey() {
        let accessory = HideCommandMTarget(processIdentifier: 42, bundleIdentifier: "a", canHide: false)
        let own = HideCommandMTarget(processIdentifier: 1, bundleIdentifier: "a", canHide: true)
        for target in [accessory, own, nil] {
            let action = HideCommandMPolicy.action(
                keyCode: 46, flags: .maskCommand, isRepeat: false, expectedKeyCode: 46, target: target, ownPID: 1)
            #expect(action == .pass)
        }
    }

    @Test func theKeyFollowsTheKeyboardLayout() {
        #expect(HideCommandMPolicy.keyCode { $0 == 41 ? "m" : nil } == 41)
        #expect(HideCommandMPolicy.keyCode { _ in nil } == HideCommandMPolicy.fallbackKeyCode)
    }
}

@MainActor
struct ShowDesktopTests {
    @MainActor
    private final class Dock {
        var toggles = 0
        var standardFunctionKeys = false
    }

    private let rig: TinykastTapRig
    private let dock = Dock()
    private let center = NotificationCenter()

    init() throws {
        rig = try TinykastTapRig("tinykast-desktop", switches: ShowDesktopAddon.switches)
    }

    private func makeModule(available: Bool = true) -> ShowDesktopModule {
        ShowDesktopModule(
            context: rig.context,
            system: ShowDesktopSystem(
                isAvailable: available, standardFunctionKeys: { [dock] in dock.standardFunctionKeys },
                preferenceCenter: center, toggleDesktop: { [dock] in dock.toggles += 1 }))
    }

    @Test func f3TogglesTheDesktopOncePerPress() async throws {
        let module = makeModule()
        module.start()
        #expect(try rig.press(ShowDesktopPolicy.missionControlKeyCode) == .swallow)
        #expect(try rig.press(ShowDesktopPolicy.missionControlKeyCode, isRepeat: true) == .swallow)
        #expect(try rig.press(ShowDesktopPolicy.missionControlKeyCode, flags: .maskCommand) == .pass)
        #expect(try rig.press(ShowDesktopPolicy.functionKeyCode) == .pass)
        await rig.settle()
        #expect(dock.toggles == 1)

        module.stop(reason: .disabled)
        #expect(rig.hub.subscriberCount == 0 && !rig.hub.isLive)
    }

    @Test func plainF3CountsOnlyWhileFunctionKeysAreStandard() async throws {
        dock.standardFunctionKeys = true
        let module = makeModule()
        module.start()
        #expect(try rig.press(ShowDesktopPolicy.functionKeyCode) == .swallow)

        dock.standardFunctionKeys = false
        center.post(name: Notification.Name(ShowDesktopPolicy.standardFunctionKeysChanged), object: nil)
        await rig.settle()
        #expect(try rig.press(ShowDesktopPolicy.functionKeyCode) == .pass)
        module.stop(reason: .disabled)
    }

    @Test func f3StaysMissionControlsWhenTheDockCallIsMissing() {
        let module = makeModule(available: false)
        module.start()
        #expect(rig.hub.subscriberCount == 0 && rig.sessions.isEmpty)
        #expect(
            rig.messages == [String(localized: "Show Desktop isn't available on this macOS", table: "Tinykast")])
        module.stop(reason: .disabled)
    }
}

@MainActor
struct QuitProtectionTests {
    @MainActor
    private final class Desk {
        var front: QuitProtectionEngine.Target? = .init(processIdentifier: 42, bundleIdentifier: "com.example.editor")
        var terminates = true
        var terminated: [Int32] = []
        var replayed: [Int32] = []
    }

    private static let quit = QuitProtectionEngine.Key(code: 12, commandCharacter: "q")
    private static let target = QuitProtectionEngine.Target(processIdentifier: 42, bundleIdentifier: "com.example.editor")

    private let rig: TinykastTapRig
    private let desk = Desk()
    private let clock = TinykastTestClock()
    private let module: QuitProtectionModule

    init() throws {
        rig = try TinykastTapRig("tinykast-quit", switches: QuitProtectionAddon.switches)
        let center = NotificationCenter()
        module = QuitProtectionModule(
            context: rig.context,
            system: QuitProtectionSystem(
                uptime: { [clock] in clock.now }, frontmost: { [desk] in desk.front },
                workspaceNotifications: { center }, commandCharacter: { $0 == 12 ? "q" : nil },
                terminate: { [desk] in
                    desk.terminated.append($0)
                    return desk.terminates
                },
                replay: { [desk] pid, _ in desk.replayed.append(pid) },
                // The suite steps the module itself, so the ticker only ever waits to be cancelled.
                sleep: { _ in try await Task.sleep(for: .seconds(3600)) }))
    }

    private func holdCommandQ() async throws -> TinykastTapRouter.Outcome {
        let outcome = try rig.press(12, flags: .maskCommand)
        await rig.settle()
        clock.now += QuitProtectionEngine.holdInterval
        module.update()
        return outcome
    }

    @Test func aHeldCommandQQuitsTheFrontAppOnce() async throws {
        module.start()
        #expect(try await holdCommandQ() == .swallow)
        #expect(desk.terminated == [42] && desk.replayed.isEmpty)
        module.update()
        #expect(desk.terminated == [42])
        module.stop(reason: .disabled)
        #expect(rig.hub.subscriberCount == 0 && !rig.hub.isLive)
    }

    @Test func aSingleSlipQuitsNothing() async throws {
        module.start()
        #expect(try rig.press(12, flags: .maskCommand) == .swallow)
        clock.now += 0.2
        #expect(try rig.press(12, down: false, flags: .maskCommand) == .swallow)
        await rig.settle()
        clock.now += 2
        module.update()
        #expect(desk.terminated.isEmpty && desk.replayed.isEmpty)
        module.stop(reason: .disabled)
    }

    @Test func twoPressesQuitInDoublePressMode() async throws {
        rig.values.set(QuitProtectionEngine.Mode.doublePress.rawValue, for: QuitProtectionAddon.modeKey)
        module.start()
        try rig.press(12, flags: .maskCommand)
        try rig.press(12, down: false, flags: .maskCommand)
        await rig.settle()
        #expect(desk.terminated.isEmpty)

        clock.now += 0.3
        #expect(try rig.press(12, flags: .maskCommand) == .swallow)
        await rig.settle()
        #expect(desk.terminated == [42])
        module.stop(reason: .disabled)
    }

    @Test func anAppThatPassesKeysOnGetsTheKeyBackInsteadOfAQuitRequest() async throws {
        desk.front = .init(processIdentifier: 42, bundleIdentifier: "com.utmapp.UTM")
        module.start()
        #expect(try await holdCommandQ() == .swallow)
        #expect(desk.terminated.isEmpty)
        #expect(desk.replayed == [42])
        module.stop(reason: .disabled)
    }

    @Test func aRefusedQuitRequestFallsBackToTheKey() async throws {
        desk.terminates = false
        module.start()
        _ = try await holdCommandQ()
        #expect(desk.terminated == [42] && desk.replayed == [42])
        module.stop(reason: .disabled)
    }

    @Test func finderIsNeverHeldBackOrQuit() async throws {
        desk.front = .init(processIdentifier: 42, bundleIdentifier: QuitProtectionPolicy.finderBundleIdentifier)
        module.start()
        #expect(try await holdCommandQ() == .pass)
        #expect(desk.terminated.isEmpty && desk.replayed.isEmpty)
        module.stop(reason: .disabled)
    }

    @Test func aRemoteScreenAndSteamGetTheKeyBackAndOtherAppsQuit() {
        let replayed = ["com.valvesoftware.steam", "com.apple.ScreenSharing", "com.microsoft.rdc.macos", "com.utmapp.UTM"]
        for bundleID in replayed {
            #expect(QuitProtectionPolicy.route(bundleIdentifier: bundleID) == .replay, "\(bundleID)")
        }
        #expect(QuitProtectionPolicy.route(bundleIdentifier: "com.apple.Safari") == .terminate)
        #expect(QuitProtectionPolicy.protects(bundleIdentifier: "com.apple.Safari"))
    }

    @Test func qBelongsToTheAppSwitcherWhileCommandTabIsHeld() {
        var engine = QuitProtectionEngine()
        let tab = QuitProtectionEngine.Key(code: QuitProtectionEngine.tabKeyCode, commandCharacter: nil)
        #expect(engine.consume(.keyDown(tab, .command, isRepeat: false), at: 1, target: Self.target) == .pass)
        #expect(engine.consume(.keyDown(Self.quit, .command, isRepeat: false), at: 1.1, target: Self.target) == .pass)
        #expect(engine.consume(.modifiersChanged([]), at: 1.2, target: Self.target) == .pass)
        #expect(
            engine.consume(.keyDown(Self.quit, .command, isRepeat: false), at: 1.3, target: Self.target) == .swallow)
    }

    @Test func escapeAndAnAppSwitchCancelAPendingQuit() {
        let escape = QuitProtectionEngine.Key(code: QuitProtectionEngine.escapeKeyCode, commandCharacter: nil)
        var engine = QuitProtectionEngine()
        #expect(engine.consume(.keyDown(Self.quit, .command, isRepeat: false), at: 1, target: Self.target) == .swallow)
        #expect(engine.consume(.keyDown(Self.quit, .command, isRepeat: true), at: 1.1, target: Self.target) == .swallow)
        #expect(engine.consume(.keyDown(escape, .command, isRepeat: false), at: 1.2, target: Self.target) == .swallow)
        #expect(engine.consume(.tick, at: 2, target: Self.target) == .pass)

        let other = QuitProtectionEngine.Target(processIdentifier: 43, bundleIdentifier: "com.example.other")
        #expect(engine.consume(.keyDown(Self.quit, .command, isRepeat: false), at: 3, target: Self.target) == .swallow)
        #expect(engine.consume(.tick, at: 4, target: other) == .pass)
        #expect(engine.deadline == nil)
    }
}
