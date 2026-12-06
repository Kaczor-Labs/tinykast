import AppKit
import Foundation
import Observation
import Synchronization
import Testing

@testable import Tinycast

/// Named one-shot signals between a test and its fakes; a wait on an opened one returns at once.
private final class BitwardenSignals: Sendable {
    private let state = Mutex<(opened: Set<String>, waiters: [String: [CheckedContinuation<Void, Never>]])>(([], [:]))

    func open(_ name: String) {
        let waiters = state.withLock { state in
            state.opened.insert(name)
            return state.waiters.removeValue(forKey: name) ?? []
        }
        for waiter in waiters { waiter.resume() }
    }

    func wait(_ name: String) async {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state in
                if state.opened.contains(name) { return true }
                state.waiters[name, default: []].append(continuation)
                return false
            }
            if ready { continuation.resume() }
        }
    }
}

/// A scripted `bw`: records every call and answers, fails, hangs until killed, or answers late.
private final class FakeBitwarden: BitwardenBackend {
    enum Behaviour: Sendable {
        case reply(Data)
        case fail(BitwardenErrorCode)
        /// Signals `killed:<name>` when cancelled, then ends only after `reaped:<name>` opens.
        case hang
        /// Ignores a kill and answers once `release:<name>` opens.
        case late(Data)
    }

    struct Call: Sendable, Equatable {
        let name: String
        let session: String?
        let input: [UInt8]?
    }

    let signals = BitwardenSignals()
    private let state = Mutex<(calls: [Call], behaviours: [String: Behaviour])>(([], [:]))

    init(_ behaviours: [String: Behaviour] = [:]) {
        var all: [String: Behaviour] = [
            "--version": .reply(Data("2025.1.3\n".utf8)),
            "status": .reply(Data(#"{"userEmail":"fixture-account","serverUrl":null,"status":"locked"}"#.utf8)),
            "unlock": .reply(Data(BitwardenModuleTests.session.utf8)),
            "lock": .reply(Data()),
            "sync": .reply(Data()),
            "list": .reply(BitwardenModelTests.vault)
        ]
        all.merge(behaviours) { $1 }
        state.withLock { $0.behaviours = all }
    }

    var calls: [Call] { state.withLock { $0.calls } }
    var names: [String] { calls.map(\.name) }

    func set(_ name: String, _ behaviour: Behaviour) { state.withLock { $0.behaviours[name] = behaviour } }

    func run(_ command: BitwardenCommand, session: String?, input: BitwardenPasswordLine?) async throws -> Data {
        let name = command.arguments[0]
        let bytes = try input?.withBytes { $0 }
        let behaviour = state.withLock { state in
            state.calls.append(Call(name: name, session: session, input: bytes))
            return state.behaviours[name] ?? .reply(Data())
        }
        signals.open("started:\(name)")
        switch behaviour {
        case .reply(let data):
            return data
        case .fail(let code):
            throw BitwardenFailure(code: code)
        case .hang:
            await withTaskCancellationHandler {
                await signals.wait("killed:\(name)")
            } onCancel: {
                signals.open("killed:\(name)")
            }
            await signals.wait("reaped:\(name)")
            throw CancellationError()
        case .late(let data):
            await signals.wait("release:\(name)")
            return data
        }
    }
}

/// The clock a test moves by hand, and timers that fire only when the test says so.
private final class FakeTime: Sendable {
    let signals = BitwardenSignals()
    private let state = Mutex<(now: ContinuousClock.Instant, sleeps: Int)>((ContinuousClock.now, 0))

    var now: ContinuousClock.Instant { state.withLock { $0.now } }

    func advance(_ duration: Duration) { state.withLock { $0.now += duration } }

    func sleep() async throws {
        let index = state.withLock { state in
            state.sleeps += 1
            return state.sleeps
        }
        signals.open("slept-\(index)")
        await withTaskCancellationHandler {
            await signals.wait("fire-\(index)")
        } onCancel: {
            signals.open("fire-\(index)")
        }
        try Task.checkCancellation()
    }
}

/// The module against a fake `bw`, clock and timer; nothing spawns and nothing waits on real time.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct BitwardenModuleTests {
    nonisolated static let session = "c2Vzc2lvbktleUZpeHR1cmVBQkNERUZHSElKS0xNTk9QUVJTVFVWV1hZWjAxMjM0NTY3"

    private let scratch: ScratchDefaults
    private let folder: ScratchDirectory
    private let backend: FakeBitwarden
    private let time = FakeTime()
    private let context: TinykastContext
    private let module: BitwardenModule

    init() throws { try self.init([:], setup: nil) }

    fileprivate init(_ behaviours: [String: FakeBitwarden.Behaviour], setup: BitwardenErrorCode? = nil) throws {
        scratch = try ScratchDefaults("tinykast-bitwarden")
        folder = try ScratchDirectory("bitwarden-module")
        backend = FakeBitwarden(behaviours)
        context = TinykastContext(
            switchStore: TinykastSwitchStore(defaults: scratch.defaults, switches: BitwardenAddon.switches),
            values: TinykastValueStore(defaults: scratch.defaults), feedback: TinykastFeedback(), hub: .unavailable,
            now: { Date(timeIntervalSince1970: 1000) }, onTapsChanged: {}, onCommandsChanged: {})
        let backend = backend
        let time = time
        let appData = folder.url
        module = BitwardenModule(
            context: context,
            system: BitwardenSystem(
                prepare: {
                    if let setup { return .failure(setup) }
                    return .success(BitwardenSetup(backend: backend, appData: appData) {
                        backend.signals.open("released")
                    })
                },
                now: { time.now },
                sleep: { _ in try await time.sleep() }),
            policy: BitwardenLockPolicy(idle: .seconds(300), maxAge: .seconds(3600)))
    }

    /// Returns once `condition` holds, woken by the module's own observable changes.
    private func until(_ condition: @escaping @MainActor () -> Bool) async {
        while !condition() {
            await withCheckedContinuation { continuation in
                withObservationTracking { _ = condition() } onChange: { continuation.resume() }
            }
        }
    }

    private var published: [String: String] {
        scratch.defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("bitwarden.") }
            .compactMapValues { $0 as? String }
    }

    private func started() async {
        module.start()
        await until { module.state.phase == .locked && !module.state.lockPending }
    }

    private func unlocked() async {
        await started()
        module.unlock(password: "right-password")
        await until { module.state.phase == .unlocked }
    }

    @Test func startLocksFirstThenProbesAndPublishesLocked() async {
        await started()
        #expect(backend.names == ["lock", "--version", "status"])
        #expect(backend.calls.allSatisfy { $0.session == nil })
        #expect(published[BitwardenStatus.stateKey] == "locked")
        #expect(published[BitwardenStatus.versionKey] == "2025.1.3")
    }

    @Test func aFailedSetupSpawnsNothing() async throws {
        let suite = try BitwardenModuleTests([:], setup: .binaryUnsafe)
        suite.module.start()
        #expect(suite.module.state.phase == .unconfigured(.binaryUnsafe))
        #expect(suite.backend.calls.isEmpty)
        #expect(suite.published[BitwardenStatus.lastErrorKey] == "binaryUnsafe")
    }

    @Test func unlockSyncsListsAndSearchesTheIndexWithTheSessionOnlyWhereItBelongs() async {
        await unlocked()

        #expect(backend.names == ["lock", "--version", "status", "unlock", "sync", "list"])
        let unlock = backend.calls[3]
        #expect(unlock.input == Array("right-password\n".utf8) && unlock.session == nil)
        #expect(backend.calls[4].session == Self.session && backend.calls[5].session == Self.session)
        #expect(module.results.map(\.name) == ["Example Mail", "Bank Of Fixture", "Zeta Shop"])
        module.query = "shop"
        #expect(module.results.map(\.name) == ["Zeta Shop"])
        module.query = "no such item"
        #expect(module.results.isEmpty)
        #expect(published[BitwardenStatus.stateKey] == "unlocked")
        let values = published.values.joined(separator: " ")
        for leak in ["Example", "Zeta", "fixture-account", Self.session] { #expect(!values.contains(leak)) }
        #expect(Set(published.keys).isSubset(of: [
            BitwardenStatus.stateKey, BitwardenStatus.versionKey, BitwardenStatus.lastErrorKey,
            BitwardenStatus.updatedAtKey
        ]))
    }

    @Test func aLockDuringTheStartupProbeEndsTheProbeAndProbesAgain() async throws {
        let suite = try BitwardenModuleTests(["--version": .hang])
        suite.module.start()
        await suite.backend.signals.wait("started:--version")
        suite.module.lock()
        await suite.backend.signals.wait("killed:--version")
        suite.backend.set("--version", .reply(Data("2025.1.3\n".utf8)))
        suite.backend.signals.open("reaped:--version")
        await suite.until { suite.module.state.phase == .locked && !suite.module.state.lockPending }
        #expect(suite.backend.names == ["lock", "--version", "lock", "--version", "status"])
    }

    @Test func aBadPasswordIsRejectedBeforeAnySpawn() async {
        await started()
        module.unlock(password: "two\nlines")
        module.unlock(password: "")
        #expect(module.state.lastError == .invalidPassword && module.state.phase == .locked)
        #expect(!backend.names.contains("unlock"))
    }

    @Test func aWrongPasswordStaysLocked() async throws {
        let suite = try BitwardenModuleTests(["unlock": .fail(.wrongPassword)])
        await suite.started()
        suite.module.unlock(password: "wrong")
        await suite.until { suite.module.state.lastError == .wrongPassword }
        #expect(suite.module.state.phase == .locked && suite.module.results.isEmpty)
    }

    @Test func aFailedSyncBuildsTheIndexFromTheLocalCopy() async throws {
        let suite = try BitwardenModuleTests(["sync": .fail(.cliFailed)])
        await suite.unlocked()
        #expect(suite.module.state.offline && suite.module.indexCount == 3)
    }

    @Test func aLockDuringAHangingSyncWipesAtOnceAndLocksOnlyAfterTheReap() async {
        await unlocked()
        backend.set("sync", .hang)
        module.sync()
        await backend.signals.wait("started:sync")

        module.lock()

        #expect(module.state.phase == .locked && module.indexCount == 0 && module.results.isEmpty)
        await backend.signals.wait("killed:sync")
        #expect(backend.names.last == "sync")
        backend.signals.open("reaped:sync")
        await until { !module.state.lockPending }
        #expect(backend.names.suffix(2) == ["sync", "lock"])
        #expect(backend.calls.last?.session == nil)
    }

    @Test func aKeyThatArrivesAfterALockIsDropped() async throws {
        let suite = try BitwardenModuleTests(["unlock": .late(Data(Self.session.utf8))])
        await suite.started()
        suite.module.unlock(password: "right-password")
        await suite.backend.signals.wait("started:unlock")
        suite.module.lock()
        suite.backend.signals.open("release:unlock")
        await suite.until { !suite.module.state.lockPending }
        #expect(suite.module.state.phase == .locked)
        #expect(!suite.backend.names.contains("sync"))
    }

    @Test func idleLocksWhenTheTimerFiresPastTheLimit() async {
        await unlocked()
        let lockedBefore = backend.names.filter { $0 == "lock" }.count
        await time.signals.wait("slept-1")
        time.advance(.seconds(301))
        time.signals.open("fire-1")
        await until { module.state.phase == .locked && !module.state.lockPending }
        #expect(module.indexCount == 0)
        #expect(backend.names.filter { $0 == "lock" }.count == lockedBefore + 1)
    }

    @Test func switchingOffWipesLocksAndThenGivesTheFolderUp() async {
        await unlocked()
        module.stop()
        #expect(module.state.phase == .locked && module.indexCount == 0)
        await until { !module.state.lockPending }
        #expect(backend.names.last == "lock")
        await backend.signals.wait("released")
    }

    @Test func theWindowGuardTurnsCaptureOffWhenItsViewJoinsAWindow() {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: [], backing: .buffered,
                              defer: true)
        window.isReleasedWhenClosed = false
        #expect(window.sharingType != .none)
        window.contentView?.addSubview(BitwardenWindowGuardView())
        #expect(window.sharingType == .none)
    }
}
