import Foundation
import Observation

/// The only owner of the session key and the metadata index; both live in RAM and die on any lock.
@MainActor
@Observable
final class BitwardenModule: TinykastModule {
    static let switchID = "bitwarden.enabled"
    static let pickerSlug = "bitwarden-search"
    static let lockSlug = "bitwarden-lock"
    static let setupSlug = "bitwarden-setup"

    private(set) var state: BitwardenState
    private(set) var results: [BitwardenItemSummary] = []
    /// The picker's search text; every change is activity for the idle lock.
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            if state.hasSession { send(.activity) }
            refreshResults()
        }
    }
    /// The picker's chosen item; a change drops its code and any pending master password prompt.
    var selection: String? {
        didSet {
            guard selection != oldValue else { return }
            dropCode()
            endReprompt()
        }
    }
    /// The item whose code the picker shows; its seed stays in `codeSource`, never in a view.
    private(set) var codeItemID: String?
    /// A secret of a `reprompt` item waits for the master password again.
    private(set) var reprompt: BitwardenRequest?
    private(set) var repromptError: BitwardenErrorCode?
    private(set) var verifying = false
    private(set) var showsSetup = false
    @ObservationIgnored private let context: TinykastContext
    @ObservationIgnored private let system: BitwardenSystem
    @ObservationIgnored private let runner = BitwardenCallRunner()
    @ObservationIgnored private var setup: BitwardenSetup?
    @ObservationIgnored private var session: String?
    @ObservationIgnored private var matcher: BitwardenMatcher?
    @ObservationIgnored private var version: String?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var lastLock: Task<Void, Never>?
    @ObservationIgnored private var picker: BitwardenPicker?
    @ObservationIgnored private var started = false
    /// Internal for a suite to check the wipe; never read by a view.
    @ObservationIgnored private(set) var codeSource: BitwardenCodeSource?
    /// Bumped whenever a prompt starts or ends, so a late check can never answer a newer prompt.
    @ObservationIgnored private var repromptToken = 0
    @ObservationIgnored private var clipboard = ClipboardClearPolicy()
    @ObservationIgnored private var clearTimer: Task<Void, Never>?
    @ObservationIgnored private var monitor: BitwardenLockMonitor?

    init(context: TinykastContext, system: BitwardenSystem, policy: BitwardenLockPolicy = BitwardenLockPolicy()) {
        self.context = context
        self.system = system
        state = BitwardenState(policy: policy)
    }

    /// The folder `bw login` must be pointed at, shown when the user is not logged in.
    var appData: URL? { setup?.appData }

    var indexCount: Int { matcher?.count ?? 0 }

    func start() {
        guard !started else { return }
        started = true
        if picker == nil, let makeWindow = context.services.makeWindow {
            picker = BitwardenPicker(module: self, makeWindow: makeWindow)
        }
        context.onTermination { [weak self] in await self?.lockForQuit() }
        monitor = BitwardenLockMonitor(centers: system.notificationCenters()) { [weak self] in self?.handle($0) }
        switch system.prepare() {
        case .success(let setup):
            self.setup = setup
            send(.start)
        case .failure(let code):
            send(.setupFailed(code))
        }
    }

    /// Switch off: wiped at once; the folder is given up after the trailing `bw lock`.
    func stop() {
        guard started else { return }
        started = false
        send(.lock(.switchOff))
        monitor?.stop()
        monitor = nil
        timer?.cancel()
        timer = nil
        guard let setup else { return }
        self.setup = nil
        let lastLock = lastLock
        Task {
            await lastLock?.value
            setup.release()
        }
    }

    func lockForQuit() async {
        send(.lock(.quit))
        await lastLock?.value
    }

    func openPicker() {
        send(.activity)
        if selection == nil { selection = results.first?.id }
        picker?.show()
    }

    func openSetup() {
        showsSetup = true
        picker?.show()
    }

    func lock() { send(.lock(.explicit)) }

    func sync() {
        endReprompt()
        dropCode()
        send(.syncRequested)
    }

    /// The picker's window closed: the code it showed and any prompt go with it.
    func pickerClosed() {
        showsSetup = false
        selection = nil
        dropCode()
        endReprompt()
    }

    func copy(_ field: BitwardenField, itemID: String) { request(BitwardenRequest(itemID: itemID, action: .copy(field))) }

    func showCode(itemID: String) { request(BitwardenRequest(itemID: itemID, action: .showCode)) }

    /// The shown code and the seconds it has left, made from the seed in RAM on every call.
    func codeReading(at date: Date) -> BitwardenCodeReading? { codeSource.flatMap { Self.reading($0, at: date) } }

    private static func reading(_ source: BitwardenCodeSource, at date: Date) -> BitwardenCodeReading? {
        switch source {
        case .seed(let uri):
            return BitwardenCodeReading(
                code: TOTPGenerator.code(uri, at: date), remaining: TOTPGenerator.remaining(period: uri.period, at: date))
        case .fetched(let code, let until):
            let left = until.timeIntervalSince(date)
            return left > 0 ? BitwardenCodeReading(code: code, remaining: Int(left.rounded(.up))) : nil
        }
    }

    func cancelReprompt() { endReprompt() }

    /// `bw unlock` again, the password on stdin as for the first unlock; its new key replaces the old.
    func confirmReprompt(password: String) {
        guard let request = reprompt, !verifying, let backend = setup?.backend, fresh() else { return }
        let line: BitwardenPasswordLine
        do throws(BitwardenPassword.Rejected) {
            line = BitwardenPasswordLine(try BitwardenPassword.line(password))
        } catch {
            repromptError = .invalidPassword
            return
        }
        repromptError = nil
        verifying = true
        let generation = state.generation
        let token = repromptToken
        // The key is taken inside the queue slot, so no later call can start with the replaced one.
        let task = runner.enqueue { [weak self] () -> Bool in
            let data = try await backend.run(.unlock, session: nil, input: line)
            return await self?.adoptSession(data, generation: generation) ?? false
        }
        Task { [weak self] in
            let result = await task.result
            line.wipe()
            guard let self, self.isCurrent(generation) else { return }
            if case .failure(let error) = result, error is CancellationError { return }
            guard self.repromptToken == token, self.reprompt == request else { return }
            self.verifying = false
            switch result {
            case .success(true):
                self.reprompt = nil
                self.fetch(request, repromptConfirmed: true)
            case .success(false):
                self.send(.lock(.explicit))
            case .failure(let error):
                let code = (error as? BitwardenFailure)?.code ?? .cliFailed
                guard BitwardenState.unlockLeftLocked.contains(code) else { return self.send(.lock(.explicit)) }
                self.repromptError = code
            }
        }
    }

    /// The SwiftUI field's copy of the password cannot be wiped; the bytes made from it are.
    func unlock(password: String) {
        guard setup != nil else { return }
        do throws(BitwardenPassword.Rejected) {
            send(.unlockRequested, password: BitwardenPasswordLine(try BitwardenPassword.line(password)))
        } catch {
            send(.passwordRejected)
        }
    }

    private func handle(_ signal: BitwardenSystemSignal) {
        switch signal {
        case .willSleep, .screensDidSleep: send(.lock(.sleep))
        case .screenLocked, .screensaverStarted: send(.lock(.screenLock))
        case .sessionResigned: send(.lock(.sessionResigned))
        case .didWake: send(.woke)
        }
    }

    /// Activity that also checks the idle and age limits first; false once that locked the vault.
    private func fresh() -> Bool {
        send(.activity)
        return state.phase == .unlocked && session != nil
    }

    /// The session for a fetch about to spawn: the limits are checked again right before `bw` runs.
    private func sessionForFetch(generation: Int) throws -> String {
        guard isCurrent(generation), fresh(), isCurrent(generation), let session else { throw CancellationError() }
        return session
    }

    /// A reprompt's `bw unlock` replaced the key; false when its answer is no key or a lock came first.
    private func adoptSession(_ data: Data, generation: Int) -> Bool {
        guard isCurrent(generation), let key = BitwardenReply.session(from: data) else { return false }
        session = key
        return true
    }

    private func startReprompt(_ request: BitwardenRequest) {
        repromptToken += 1
        reprompt = request
        repromptError = nil
        verifying = false
    }

    private func endReprompt() {
        repromptToken += 1
        reprompt = nil
        repromptError = nil
        verifying = false
    }

    private func request(_ request: BitwardenRequest) {
        guard let item = matcher?.item(request.itemID), fresh() else { return }
        switch request.action {
        case .copy(.username):
            guard let username = item.username else { return }
            copySecret(username, message: String(localized: "Username Copied", table: "Tinykast"))
        case .copy(.totp) where codeItemID == item.id:
            if let reading = codeReading(at: context.now()) {
                return copySecret(reading.code, message: String(localized: "Code Copied", table: "Tinykast"))
            }
            fallthrough
        case .copy, .showCode:
            guard request.action == .copy(.password) || item.hasTotp else { return }
            guard !item.reprompt else { return startReprompt(request) }
            fetch(request, repromptConfirmed: false)
        }
    }

    /// One `bw get item`, read down to the one field and zeroed; a result from before a lock is dropped.
    private func fetch(_ request: BitwardenRequest, repromptConfirmed: Bool) {
        guard fresh(), let backend = setup?.backend, let command = BitwardenCommand.getItem(request.itemID)
        else { return }
        let field = request.field
        let generation = state.generation
        let task = runner.enqueue { [weak self] () -> BitwardenSecretReader.Reading in
            guard let self else { throw CancellationError() }
            let session = try await self.sessionForFetch(generation: generation)
            var data = try await backend.run(command, session: session, input: nil)
            defer { BitwardenSecretReader.wipe(&data) }
            return BitwardenSecretReader.read(field, from: data, repromptConfirmed: repromptConfirmed)
        }
        Task { [weak self] in
            let result = await task.result
            guard let self, self.isCurrent(generation) else { return }
            switch result {
            case .success(.value(let value)): self.received(value, for: request)
            case .success(.repromptRequired): self.startReprompt(request)
            case .success(.missing): self.failed(.decodeFailed)
            case .failure(is CancellationError): return
            case .failure(let error): self.failed((error as? BitwardenFailure)?.code ?? .cliFailed)
            }
        }
    }

    private func received(_ value: String, for request: BitwardenRequest) {
        switch request.action {
        case .copy(.username):
            copySecret(value, message: String(localized: "Username Copied", table: "Tinykast"))
        case .copy(.password):
            copySecret(value, message: String(localized: "Password Copied", table: "Tinykast"))
        case .copy(.totp), .showCode:
            guard let uri = OTPAuthURI.parse(value) else { return fetchCode(request) }
            deliverCode(.seed(uri), for: request)
        }
    }

    /// `bw get totp` for a seed `OTPAuthURI` cannot read; the code is shown only for its 30 s window.
    private func fetchCode(_ request: BitwardenRequest) {
        guard fresh(), let backend = setup?.backend, let command = BitwardenCommand.getTotp(request.itemID)
        else { return }
        let generation = state.generation
        let task = runner.enqueue { [weak self] () -> String? in
            guard let self else { throw CancellationError() }
            let session = try await self.sessionForFetch(generation: generation)
            var data = try await backend.run(command, session: session, input: nil)
            defer { BitwardenSecretReader.wipe(&data) }
            return BitwardenSecretReader.code(from: data)
        }
        Task { [weak self] in
            let result = await task.result
            guard let self, self.isCurrent(generation) else { return }
            switch result {
            case .success(let code?):
                let now = self.context.now()
                let until = now.addingTimeInterval(TimeInterval(TOTPGenerator.remaining(period: 30, at: now)))
                self.deliverCode(.fetched(code: code, until: until), for: request)
            case .success(nil): self.failed(.decodeFailed)
            case .failure(is CancellationError): return
            case .failure(let error): self.failed((error as? BitwardenFailure)?.code ?? .cliFailed)
            }
        }
    }

    private func deliverCode(_ source: BitwardenCodeSource, for request: BitwardenRequest) {
        switch request.action {
        case .showCode:
            guard selection == request.itemID else { return source.wipe() }
            dropCode()
            codeSource = source
            codeItemID = request.itemID
        case .copy:
            guard let reading = Self.copyReading(source, at: context.now()) else { return }
            copySecret(reading.code, message: String(localized: "Code Copied", table: "Tinykast"))
        }
    }

    /// One code for a copy; the seed it came from is zeroed before this returns.
    static func copyReading(_ source: BitwardenCodeSource, at date: Date) -> BitwardenCodeReading? {
        defer { source.wipe() }
        return reading(source, at: date)
    }

    private func isCurrent(_ generation: Int) -> Bool { state.generation == generation && state.hasSession }

    private func failed(_ code: BitwardenErrorCode) {
        context.feedback.message(code.message, .danger)
    }

    private func copySecret(_ text: String, message: String) {
        let board = system.pasteboard()
        guard let changeCount = SecretPasteboard.copy(text, to: board, services: context.services) else {
            return context.feedback.message(String(localized: "Could not copy to the clipboard.", table: "Tinykast"), .danger)
        }
        clearTimer?.cancel()
        clearTimer = nil
        let seconds = ClipboardClearPolicy.seconds(stored: context.values.string(ClipboardClearPolicy.settingKey))
        if let deadline = clipboard.arm(changeCount: changeCount, now: system.now(), seconds: seconds) {
            let sleep = system.sleep
            clearTimer = Task { [weak self] in
                do {
                    try await sleep(deadline)
                } catch {
                    return
                }
                self?.clearClipboard(force: false)
            }
        }
        context.feedback.message(message, .success)
        picker?.close()
    }

    /// Clears only while the board still holds our copy; a newer copy by any app is left alone.
    private func clearClipboard(force: Bool) {
        defer {
            if clipboard.armed == nil {
                clearTimer?.cancel()
                clearTimer = nil
            }
        }
        guard clipboard.armed != nil else { return }
        let board = system.pasteboard()
        guard clipboard.shouldClear(changeCount: board.changeCount, now: system.now(), force: force) else { return }
        context.services.prepareClipboardWrite()
        board.clearContents()
        context.services.didWriteClipboard(board.changeCount)
    }

    private func dropCode() {
        codeSource?.wipe()
        codeSource = nil
        codeItemID = nil
    }

    private func send(_ event: BitwardenState.Event, password: BitwardenPasswordLine? = nil) {
        for effect in state.handle(event, now: system.now()) { perform(effect, password: password) }
    }

    private func perform(_ effect: BitwardenState.Effect, password: BitwardenPasswordLine?) {
        switch effect {
        case .wipe: wipe()
        case .publish: publish()
        case .schedule(let deadline): schedule(deadline)
        case .lockCLI(let generation): runLock(generation)
        case .probe(let generation): probe(generation)
        case .unlockCLI(let generation): runUnlock(generation, password: password)
        case .syncCLI(let generation): runSync(generation)
        case .listCLI(let generation): runList(generation)
        }
    }

    private func wipe() {
        session = nil
        matcher = nil
        results = []
        if !query.isEmpty { query = "" }
        selection = nil
        dropCode()
        endReprompt()
        showsSetup = false
        clearClipboard(force: true)
        clearTimer?.cancel()
        clearTimer = nil
        timer?.cancel()
        timer = nil
        picker?.close()
    }

    private func runLock(_ generation: Int) {
        guard let backend = setup?.backend else { return }
        let task = runner.lock { _ = try await backend.run(.lock, session: nil, input: nil) }
        lastLock = Task { [weak self] in
            let ok = (try? await task.value) != nil
            self?.send(.lockFinished(generation: generation, ok: ok))
        }
    }

    private func probe(_ generation: Int) {
        guard let backend = setup?.backend else { return }
        let task = runner.enqueue { () -> (String?, BitwardenErrorCode?) in
            let version = try? await backend.run(.version, session: nil, input: nil)
            try Task.checkCancellation()
            let status = try await backend.run(.status, session: nil, input: nil)
            return (version.flatMap { BitwardenStatus.version(from: String(decoding: $0, as: UTF8.self)) },
                    BitwardenReply.loginError(fromStatus: status))
        }
        Task { [weak self] in
            let code: BitwardenErrorCode?
            do {
                let answer = try await task.value
                self?.version = answer.0
                code = answer.1
            } catch is CancellationError {
                return
            } catch {
                code = (error as? BitwardenFailure)?.code ?? .cliFailed
            }
            self?.send(.probed(generation: generation, code))
        }
    }

    private func runUnlock(_ generation: Int, password: BitwardenPasswordLine?) {
        guard let backend = setup?.backend, let password else { return }
        let task = runner.enqueue { try await backend.run(.unlock, session: nil, input: password) }
        Task { [weak self] in
            let result = await task.result
            password.wipe()
            do {
                let data = try result.get()
                guard let self, self.state.generation == generation else { return }
                guard let key = BitwardenReply.session(from: data) else {
                    return self.send(.unlockFailed(generation: generation, .cliFailed))
                }
                self.session = key
                self.send(.unlocked(generation: generation))
            } catch is CancellationError {
                return
            } catch {
                self?.send(.unlockFailed(generation: generation, (error as? BitwardenFailure)?.code ?? .cliFailed))
            }
        }
    }

    private func runSync(_ generation: Int) {
        guard let backend = setup?.backend, let session else { return }
        let task = runner.enqueue { _ = try await backend.run(.sync, session: session, input: nil) }
        Task { [weak self] in
            let result = await task.result
            if case .failure(let error) = result, error is CancellationError { return }
            guard let self, self.state.generation == generation else { return }
            self.send(.synced(generation: generation, ok: (try? result.get()) != nil))
        }
    }

    private func runList(_ generation: Int) {
        guard let backend = setup?.backend, let session else { return }
        let task = runner.enqueue {
            try BitwardenItemDecoder.summaries(from: try await backend.run(.listItems, session: session, input: nil))
        }
        Task { [weak self] in
            do {
                let items = try await task.value
                guard let self, self.state.generation == generation else { return }
                self.matcher = BitwardenMatcher(items: items)
                self.refreshResults()
                self.send(.listed(generation: generation))
            } catch is CancellationError {
                return
            } catch {
                let code = (error as? BitwardenFailure)?.code ?? .decodeFailed
                self?.send(.listFailed(generation: generation, code))
            }
        }
    }

    private func refreshResults() {
        results = matcher?.search(query) ?? []
        if let selection, results.contains(where: { $0.id == selection }) { return }
        selection = results.first?.id
    }

    private func schedule(_ deadline: ContinuousClock.Instant) {
        timer?.cancel()
        let sleep = system.sleep
        timer = Task { [weak self] in
            do {
                try await sleep(deadline)
            } catch {
                return
            }
            self?.send(.tick)
        }
    }

    private func publish() {
        let status = BitwardenStatus(
            state: state.status, bwVersion: version, lastError: state.lastError, updatedAt: context.now())
        for (key, value) in status.published { context.values.set(value, for: key) }
    }
}

/// What the picker asked for one item; the item's UUID is the only handle `bw` is given.
struct BitwardenRequest: Sendable, Equatable {
    enum Action: Sendable, Equatable {
        case copy(BitwardenField)
        case showCode
    }

    let itemID: String
    let action: Action

    var field: BitwardenField {
        switch action {
        case .copy(let field): field
        case .showCode: .totp
        }
    }
}

/// A code as the picker shows it: never the seed it came from.
struct BitwardenCodeReading: Sendable, Equatable {
    let code: String
    let remaining: Int
}

/// Where the shown code comes from: the seed in RAM, or one code `bw get totp` made.
enum BitwardenCodeSource {
    case seed(OTPAuthURI)
    case fetched(code: String, until: Date)

    func wipe() {
        if case .seed(let uri) = self { uri.secret.wipe() }
    }
}
