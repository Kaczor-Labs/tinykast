import Foundation
import Observation

/// The only owner of the session key and the metadata index; both live in RAM and die on any lock.
@MainActor
@Observable
final class BitwardenModule: TinykastModule {
    static let switchID = "bitwarden.enabled"
    static let pickerSlug = "bitwarden-search"
    static let lockSlug = "bitwarden-lock"

    private(set) var state: BitwardenState
    private(set) var results: [BitwardenItemSummary] = []
    /// The picker's search text; every change is activity for the idle lock.
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            send(.activity)
            refreshResults()
        }
    }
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
        picker?.show()
    }

    func lock() { send(.lock(.explicit)) }

    func sync() { send(.syncRequested) }

    /// The SwiftUI field's copy of the password cannot be wiped; the bytes made from it are.
    func unlock(password: String) {
        guard setup != nil else { return }
        do throws(BitwardenPassword.Rejected) {
            send(.unlockRequested, password: BitwardenPasswordLine(try BitwardenPassword.line(password)))
        } catch {
            send(.passwordRejected)
        }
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
