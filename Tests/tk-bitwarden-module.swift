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
        let arguments: [String]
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
            "list": .reply(BitwardenModelTests.vault),
            "get item": .reply(BitwardenModuleTests.item)
        ]
        all.merge(behaviours) { $1 }
        state.withLock { $0.behaviours = all }
    }

    var calls: [Call] { state.withLock { $0.calls } }
    var names: [String] { calls.map(\.name) }

    func set(_ name: String, _ behaviour: Behaviour) { state.withLock { $0.behaviours[name] = behaviour } }

    func run(_ command: BitwardenCommand, session: String?, input: BitwardenPasswordLine?) async throws -> Data {
        let arguments = command.arguments
        let name = arguments[0] == "get" ? arguments.prefix(2).joined(separator: " ") : arguments[0]
        let bytes = try input?.withBytes { $0 }
        let behaviour = state.withLock { state in
            state.calls.append(Call(name: name, arguments: arguments, session: session, input: bytes))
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
            signals.open("cancelled-\(index)")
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
    nonisolated static let repromptSession = "UmVwcm9tcHRTZXNzaW9uRml4dHVyZTAxMjM0NTY3ODlhYmNkZWY"
    nonisolated static let mail = "0e9c5a3c-0d41-4f3e-9e8a-111111111111"
    nonisolated static let bank = "0e9c5a3c-0d41-4f3e-9e8a-222222222222"
    nonisolated static let seed = "otpauth://totp/x?secret=FIXTURESEEDAAAAA"
    nonisolated static func item(totp: String = seed, reprompt: String = "0") -> Data {
        Data("""
            {"id":"\(mail)","type":1,"name":"Example Mail","notes":"fixture-note-secret","reprompt":\(reprompt),
             "login":{"username":"fixture.user","password":"fixture-password-one","totp":"\(totp)"}}
            """.utf8)
    }
    nonisolated static var item: Data { item() }

    private let scratch: ScratchDefaults
    private let folder: ScratchDirectory
    private let backend: FakeBitwarden
    private let time = FakeTime()
    private let context: TinykastContext
    private let module: BitwardenModule
    private let board = BitwardenFakeBoard()
    private let hooks = BitwardenHookLog()
    private let workspace = NotificationCenter()
    private let distributed = NotificationCenter()

    init() throws { try self.init([:], setup: nil) }

    fileprivate init(_ behaviours: [String: FakeBitwarden.Behaviour], setup: BitwardenErrorCode? = nil) throws {
        scratch = try ScratchDefaults("tinykast-bitwarden")
        folder = try ScratchDirectory("bitwarden-module")
        backend = FakeBitwarden(behaviours)
        let hooks = hooks
        var feedback = TinykastFeedback()
        feedback.message = { text, _ in hooks.lines.append("message:\(text)") }
        var services = TinykastServices()
        services.prepareClipboardWrite = { hooks.lines.append("prepare") }
        services.didWriteClipboard = { hooks.lines.append("did:\($0)") }
        context = TinykastContext(
            switchStore: TinykastSwitchStore(defaults: scratch.defaults, switches: BitwardenAddon.switches),
            values: TinykastValueStore(defaults: scratch.defaults), feedback: feedback, services: services,
            hub: .unavailable, now: { Date(timeIntervalSince1970: 1000) }, onTapsChanged: {}, onCommandsChanged: {})
        let backend = backend
        let time = time
        let appData = folder.url
        let board = board
        let centers = BitwardenLockMonitor.Centers(workspace: workspace, distributed: distributed)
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
                sleep: { _ in try await time.sleep() },
                pasteboard: { board },
                notificationCenters: { centers }),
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

    private func copied(_ field: BitwardenField, _ id: String = mail) async {
        let writes = board.log.filter { $0 == "write" }.count
        module.copy(field, itemID: id)
        await until { board.log.filter { $0 == "write" }.count > writes }
    }

    // MARK: Copy and auto-clear (M2, M3)

    @Test func aPasswordIsFetchedOnDemandCopiedConcealedAndClearedAtTheDeadline() async {
        await unlocked()
        await time.signals.wait("slept-1")
        await copied(.password)

        let get = backend.calls.last
        #expect(get?.arguments == ["get", "item", Self.mail] && get?.session == Self.session)
        #expect(board.string == "fixture-password-one")
        #expect(board.log == ["prepare:currentHostOnly", "write"])
        #expect(Set(board.contents.keys).isSuperset(of: SecretPasteboard.markers.map(\.rawValue)))
        #expect(hooks.lines.prefix(2) == ["prepare", "did:\(board.changeCount)"])
        #expect(!hooks.lines.contains { $0.contains("fixture-password") })

        await time.signals.wait("slept-2")
        time.advance(.seconds(20))
        time.signals.open("fire-2")
        await until { board.log.last == "clear" }
        #expect(board.string == nil && module.state.phase == .unlocked)
    }

    @Test func aNewerCopyByAnotherAppIsNeverCleared() async {
        await unlocked()
        await time.signals.wait("slept-1")
        await copied(.password)
        await time.signals.wait("slept-2")
        board.anotherAppCopies()
        time.advance(.seconds(20))
        time.signals.open("fire-2")
        module.lock()
        #expect(!board.log.contains("clear") && board.string == "someone else")
    }

    @Test func aLockClearsOurCopyAtOnceWhenTheDelayIsNever() async {
        context.values.set(ClipboardClearPolicy.never, for: ClipboardClearPolicy.settingKey)
        await unlocked()
        await copied(.password)
        module.lock()
        #expect(board.log.last == "clear")
    }

    @Test func theUsernameComesFromTheIndexWithoutAFetch() async {
        await unlocked()
        let calls = backend.calls.count
        await copied(.username)
        #expect(board.string == "fixture.user" && backend.calls.count == calls)
    }

    @Test func aFetchPastTheMaxAgeLocksInsteadOfFetching() async {
        await unlocked()
        time.advance(.seconds(3601))
        module.copy(.password, itemID: Self.mail)
        #expect(module.state.phase == .locked && module.indexCount == 0)
        #expect(!backend.names.contains("get item"))
        await until { !module.state.lockPending }
    }

    @Test func aSecretThatArrivesAfterALockIsDroppedUnread() async throws {
        let suite = try BitwardenModuleTests(["get item": .late(Self.item)])
        await suite.unlocked()
        suite.module.copy(.password, itemID: Self.mail)
        await suite.backend.signals.wait("started:get item")
        suite.module.lock()
        suite.backend.signals.open("release:get item")
        await suite.until { !suite.module.state.lockPending }
        #expect(!suite.board.log.contains("write"))
    }

    // MARK: TOTP

    @Test func aShownCodeIsMadeFromTheSeedInRAMAndDroppedOnSelectionChangeAndClose() async throws {
        await unlocked()
        module.showCode(itemID: Self.mail)
        await until { module.codeItemID == Self.mail }
        let uri = try #require(OTPAuthURI.parse(Self.seed))
        let at = Date(timeIntervalSince1970: 1000)
        #expect(module.codeReading(at: at) == BitwardenCodeReading(
            code: TOTPGenerator.code(uri, at: at), remaining: TOTPGenerator.remaining(period: 30, at: at)))

        let calls = backend.calls.count
        await copied(.totp)
        #expect(board.string == TOTPGenerator.code(uri, at: at) && backend.calls.count == calls)

        module.selection = "0e9c5a3c-0d41-4f3e-9e8a-333333333333"
        #expect(module.codeItemID == nil && module.codeReading(at: at) == nil)
        module.selection = Self.mail
        module.showCode(itemID: Self.mail)
        await until { module.codeItemID == Self.mail }
        module.pickerClosed()
        #expect(module.codeItemID == nil && module.codeReading(at: at) == nil)
    }

    @Test func aSeedTheParserCannotReadFallsBackToBwGetTotp() async throws {
        let suite = try BitwardenModuleTests([
            "get item": .reply(Self.item(totp: "fixture-unknown-format:abc")), "get totp": .reply(Data("123456\n".utf8))
        ])
        await suite.unlocked()
        await suite.copied(.totp)
        #expect(suite.backend.names.suffix(2) == ["get item", "get totp"])
        #expect(suite.backend.calls.last?.arguments == ["get", "totp", Self.mail])
        #expect(suite.board.string == "123456")
    }

    // MARK: Reprompt

    @Test func aRepromptItemAsksForThePasswordAgainOnStandardInputBeforeAnyFetch() async throws {
        await unlocked()
        module.copy(.password, itemID: Self.bank)
        #expect(module.reprompt == BitwardenRequest(itemID: Self.bank, action: .copy(.password)))
        #expect(!backend.names.contains("get item"))

        module.confirmReprompt(password: "two\nlines")
        #expect(module.repromptError == .invalidPassword)

        backend.set("unlock", .fail(.wrongPassword))
        module.confirmReprompt(password: "wrong-password")
        await until { module.repromptError == .wrongPassword }
        #expect(!backend.names.contains("get item") && module.state.phase == .unlocked)

        backend.set("unlock", .reply(Data(Self.repromptSession.utf8)))
        module.confirmReprompt(password: "right-password")
        await until { board.log.contains("write") }
        let unlock = try #require(backend.calls.last { $0.name == "unlock" })
        #expect(unlock.input == Array("right-password\n".utf8) && unlock.session == nil)
        #expect(backend.calls.last?.name == "get item")
        #expect(backend.calls.last?.session == Self.repromptSession)
        #expect(module.reprompt == nil)
    }

    // MARK: System lock hooks (M7)

    @Test func sleepWipesEverythingInsideTheCallbackBeforeBwLockReturns() async {
        await unlocked()
        module.showCode(itemID: Self.mail)
        await until { module.codeItemID == Self.mail }
        await copied(.password)
        backend.set("lock", .late(Data()))
        let locks = backend.names.filter { $0 == "lock" }.count

        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)

        #expect(module.state.phase == .locked && module.state.lockPending)
        #expect(module.indexCount == 0 && module.results.isEmpty && module.selection == nil)
        #expect(module.codeItemID == nil && module.codeReading(at: Date(timeIntervalSince1970: 1000)) == nil)
        #expect(board.log.last == "clear")
        #expect(backend.names.filter { $0 == "lock" }.count == locks)
        backend.signals.open("release:lock")
        await until { !module.state.lockPending }
    }

    @Test(arguments: [
        (true, NSWorkspace.screensDidSleepNotification), (true, NSWorkspace.sessionDidResignActiveNotification),
        (false, Notification.Name("com.apple.screenIsLocked")),
        (false, Notification.Name("com.apple.screensaver.didstart"))
    ])
    func everyHardLockSourceLocksAtOnce(_ fromWorkspace: Bool, _ name: Notification.Name) async {
        await unlocked()
        (fromWorkspace ? workspace : distributed).post(name: name, object: nil)
        #expect(module.state.phase == .locked && module.indexCount == 0)
        await until { !module.state.lockPending }
    }

    @Test func wakeAfterAnUnconfirmedLockRunsBwLockAgainBeforeAnythingElse() async {
        await unlocked()
        backend.set("lock", .fail(.timedOut))
        let locks = backend.names.filter { $0 == "lock" }.count
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        await until { module.state.lockPending && backend.names.filter { $0 == "lock" }.count > locks }
        let calls = backend.calls.count
        backend.set("lock", .reply(Data()))

        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)

        await until { !module.state.lockPending }
        #expect(backend.names.dropFirst(calls).first == "lock")
    }

    @Test func wakePastTheIdleLimitLocksAtOnce() async {
        await unlocked()
        time.advance(.seconds(301))
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(module.state.phase == .locked && module.indexCount == 0)
        await until { !module.state.lockPending }
    }

    @Test func switchingOffStopsListeningToTheSystem() async {
        await unlocked()
        module.stop()
        await until { !module.state.lockPending }
        let calls = backend.calls.count
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(backend.calls.count == calls)
    }

    @Test func closingThePickerWindowTellsTheModule() async {
        await unlocked()
        module.showCode(itemID: Self.mail)
        await until { module.codeItemID == Self.mail }
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let guardView = BitwardenWindowGuardView()
        guardView.onClose = { [module] in module.pickerClosed() }
        window.contentView?.addSubview(guardView)
        window.close()
        #expect(module.codeItemID == nil)
    }

    // MARK: Leftovers and Settings (M4, M6)

    @Test func aFullCycleLeavesNoSecretInFilesValuesOrMessages() async throws {
        await unlocked()
        module.showCode(itemID: Self.mail)
        await until { module.codeItemID == Self.mail }
        await copied(.password)
        module.lock()
        await until { !module.state.lockPending }

        var text = hooks.lines.joined(separator: "\n")
        text += scratch.defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("bitwarden.") }
            .map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        let files = FileManager.default.enumerator(at: folder.url, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []
        for file in files { text += (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
        for leak in BitwardenModelTests.secrets + ["Example Mail", "fixture-account", Self.session] {
            #expect(!text.contains(leak), "\(leak)")
        }
    }

    @Test func settingsReadOnlyThePublishedStatusKeys() async throws {
        await started()
        var asked: [String] = []
        let status = BitwardenStatus { key in
            asked.append(key)
            return context.values.string(key)
        }
        #expect(status?.state == .locked && status?.bwVersion == "2025.1.3")
        #expect(Set(asked) == [
            BitwardenStatus.stateKey, BitwardenStatus.versionKey, BitwardenStatus.lastErrorKey,
            BitwardenStatus.updatedAtKey
        ])
        #expect(BitwardenStatus { [BitwardenStatus.stateKey: "open"][$0] } == nil)
        #expect(BitwardenSettingsRows.label(.unconfigured) == BitwardenSettingsRows.label(nil))
        let support = URL(filePath: "/tmp/it's", directoryHint: .isDirectory)
        #expect(BitwardenSettingsRows.loginLine(applicationSupport: support)
            == "BITWARDENCLI_APPDATA_DIR='/tmp/it'\\''s/Bitwarden/bw/' bw login")
    }

    @Test func noSettingsBackupSyncOrSettingsFileKeyCarriesBitwarden() {
        var names = Mirror(reflecting: SettingsBackup()).children.compactMap(\.label)
        names += Mirror(reflecting: SettingsBackup.SettingsData()).children.compactMap(\.label)
        names += SettingsFileKey.allCases.map(\.rawValue) + SyncSourceID.allCases.map(\.rawValue)
        names += BackupCategory.allCases.map(\.descriptor.subpath)
        names += Array(SettingsBackupCoverage.mirrored.keys)
        #expect(names.count > 50)
        #expect(!names.contains { $0.localizedCaseInsensitiveContains("bitwarden") })
    }

    // MARK: Round 1 review

    @Test func aRepromptFlagThatFlippedSinceTheListIsHonouredOnTheFetch() async throws {
        let suite = try BitwardenModuleTests(["get item": .reply(Self.item(reprompt: "1"))])
        await suite.unlocked()
        suite.module.copy(.password, itemID: Self.mail)
        await suite.until { suite.module.reprompt != nil || suite.board.log.contains("write") }
        #expect(!suite.board.log.contains("write"))
        #expect(suite.module.reprompt == BitwardenRequest(itemID: Self.mail, action: .copy(.password)))
    }

    @Test func cancellingARepromptWhileItsCheckRunsNeitherBypassesNorWedgesIt() async {
        await unlocked()
        backend.set("unlock", .late(Data(Self.repromptSession.utf8)))
        module.copy(.password, itemID: Self.bank)
        module.confirmReprompt(password: "right-password")
        #expect(module.verifying)
        module.cancelReprompt()
        #expect(!module.verifying && module.reprompt == nil)

        module.copy(.password, itemID: Self.bank)
        #expect(module.reprompt != nil && !module.verifying)
        backend.signals.open("release:unlock")
        backend.set("unlock", .reply(Data(Self.repromptSession.utf8)))
        module.confirmReprompt(password: "right-password")
        #expect(module.verifying)
        await until { board.log.contains("write") }
        #expect(backend.names.filter { $0 == "get item" }.count == 1)
        #expect(backend.calls.last?.session == Self.repromptSession && !module.verifying)
    }

    @Test func idlePastTheLimitDuringARepromptCheckLocksInsteadOfFetching() async {
        await unlocked()
        backend.set("unlock", .late(Data(Self.repromptSession.utf8)))
        module.copy(.password, itemID: Self.bank)
        module.confirmReprompt(password: "right-password")
        time.advance(.seconds(301))
        backend.signals.open("release:unlock")
        await until { module.state.phase == .locked || board.log.contains("write") }
        #expect(module.state.phase == .locked && !board.log.contains("write"))
        #expect(!backend.names.contains("get item"))
        await until { !module.state.lockPending }
    }

    @Test func idlePastTheLimitBetweenGetItemAndGetTotpLocksBeforeTheSecondFetch() async throws {
        let suite = try BitwardenModuleTests(["get item": .late(Self.item(totp: "fixture-unknown-format:abc"))])
        await suite.unlocked()
        suite.module.copy(.totp, itemID: Self.mail)
        await suite.backend.signals.wait("started:get item")
        suite.time.advance(.seconds(301))
        suite.backend.signals.open("release:get item")
        await suite.until {
            suite.module.state.phase == .locked || suite.board.log.contains("write")
                || suite.hooks.lines.contains { $0.hasPrefix("message:") }
        }
        #expect(suite.module.state.phase == .locked && !suite.backend.names.contains("get totp"))
        await suite.until { !suite.module.state.lockPending }
    }

    @Test func anUnlockThatMayHaveOpenedTheVaultLocksAgainAndWakeRetries() async throws {
        for behaviour in [FakeBitwarden.Behaviour.reply(Data("not a session".utf8)), .fail(.timedOut)] {
            let suite = try BitwardenModuleTests(["unlock": behaviour])
            await suite.started()
            suite.backend.set("lock", .fail(.timedOut))
            let locks = suite.backend.names.filter { $0 == "lock" }.count
            suite.module.unlock(password: "right-password")
            await suite.until { suite.module.state.phase == .locked && suite.module.state.lastError != nil }
            #expect(suite.module.state.lockPending)
            await suite.until {
                suite.module.state.lockPending && suite.backend.names.filter { $0 == "lock" }.count > locks
            }
            suite.backend.set("lock", .reply(Data()))
            suite.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
            await suite.until { !suite.module.state.lockPending }
            #expect(suite.backend.names.filter { $0 == "lock" }.count == locks + 2)
        }
    }

    @Test func aLockAfterAnotherAppCopiedStillEndsTheClearTimer() async {
        await unlocked()
        await time.signals.wait("slept-1")
        await copied(.password)
        await time.signals.wait("slept-2")
        board.anotherAppCopies()
        module.lock()
        await time.signals.wait("cancelled-2")
        #expect(!board.log.contains("clear"))
    }

    @Test func thePickerViewLeavingItsWindowCountsAsAClose() {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let guardView = BitwardenWindowGuardView()
        var closes = 0
        guardView.onClose = { closes += 1 }
        window.contentView?.addSubview(guardView)
        guardView.removeFromSuperview()
        #expect(closes == 1)
        guardView.removeFromSuperview()
        #expect(closes == 1)
    }

    @Test func aShownSeedIsZeroedWhenItGoesAndACopiedOneAtOnce() async throws {
        await unlocked()
        module.showCode(itemID: Self.mail)
        await until { module.codeItemID == Self.mail }
        guard case .seed(let shown) = try #require(module.codeSource) else {
            Issue.record("no seed")
            return
        }
        #expect(!shown.secret.isWiped)
        module.selection = "0e9c5a3c-0d41-4f3e-9e8a-333333333333"
        #expect(shown.secret.isWiped && module.codeSource == nil)

        let copied = try #require(OTPAuthURI.parse(Self.seed))
        let at = Date(timeIntervalSince1970: 1000)
        let expected = TOTPGenerator.code(copied, at: at)
        #expect(BitwardenModule.copyReading(.seed(copied), at: at)?.code == expected)
        #expect(copied.secret.isWiped)
    }
}
