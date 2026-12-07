import Foundation

/// The helper's `session` mode over its standard input and output: started by the first request, gone
/// again when it idles out, is stopped, or writes something that is not its protocol.
@MainActor
final class SpotifyEngineSession {
    private struct Pending {
        let resume: CheckedContinuation<SpotifyEngineResponse, any Error>
        let onPairing: (@MainActor (String, String) -> Void)?
        let deadline: Task<Void, Never>
    }

    /// The helper leaves on its own after this long without a request, so an idle app runs no helper.
    nonisolated static let idleTimeout = 300
    /// A search page is tens of kilobytes; nothing the add-on asks for comes near this.
    nonisolated static let lineLimit = 4_194_304

    private let executable: @MainActor () -> URL?
    private let arguments: [String]
    private let lineLimit: Int
    private let sleep: @MainActor (Duration) async throws -> Void
    private var child: ChildProcess?
    private(set) var processID: pid_t?
    private var buffer: SpotifyLineBuffer
    private var pending: [UInt64: Pending] = [:]
    private var nextID: UInt64 = 1
    /// Names the running helper, so output and an exit from an earlier one are dropped.
    private var launch: UUID?

    init(
        executable: @escaping @MainActor () -> URL?, arguments: [String], lineLimit: Int = SpotifyEngineSession.lineLimit,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.executable = executable
        self.arguments = arguments
        self.lineLimit = lineLimit
        self.sleep = sleep
        buffer = SpotifyLineBuffer(limit: lineLimit)
    }

    nonisolated static func arguments(
        stateDirectory: URL, deviceName: String = "Tinykast", idleTimeout: Int = SpotifyEngineSession.idleTimeout
    ) -> [String] {
        [
            "session", "--idle-timeout", String(idleTimeout), "--device-name", deviceName, "--state-dir",
            stateDirectory.path
        ]
    }

    var isRunning: Bool { child != nil }
    var pendingCount: Int { pending.count }

    /// Starts the helper when none runs. Throws when the answer does not come within `timeout`.
    func send(
        _ command: SpotifyEngineCommand, timeout: Duration, onPairing: (@MainActor (String, String) -> Void)? = nil
    ) async throws -> SpotifyEngineResponse {
        try Task.checkCancellation()
        let child = try running()
        let id = nextID
        nextID += 1
        let line = try command.line(id: id)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let deadline = Task { [weak self, sleep] in
                    guard (try? await sleep(timeout)) != nil else { return }
                    self?.abandon(id, with: SpotifyCatalogError.timedOut)
                }
                pending[id] = Pending(resume: continuation, onPairing: onPairing, deadline: deadline)
                if Task.isCancelled {
                    abandon(id, with: CancellationError())
                } else if !child.write(line) {
                    fail(SpotifyCatalogError.exited)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.abandon(id, with: CancellationError()) }
        }
    }

    func stop() {
        guard let child else { return }
        (self.child, processID) = (nil, nil)
        child.terminate()
        failPending(SpotifyCatalogError.exited)
    }

    private func running() throws -> ChildProcess {
        if let child { return child }
        guard let executable = executable() else { throw SpotifyCatalogError.helperMissing }
        buffer = SpotifyLineBuffer(limit: lineLimit)
        let token = UUID()
        launch = token
        do {
            let child = ChildProcess(
                executable: executable, arguments: arguments, environment: ProcessInfo.processInfo.environment,
                input: .pipe)
            processID = try child.start(
                onOutput: { [weak self] chunk in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(chunk, from: token) } }
                },
                onExit: { [weak self] _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.exited(token) } }
                })
            self.child = child
            return child
        } catch {
            throw SpotifyCatalogError.helperMissing
        }
    }

    private func receive(_ chunk: Data, from token: UUID) {
        guard token == launch, child != nil else { return }
        guard let lines = try? buffer.append(chunk) else { return fail(SpotifyCatalogError.malformed) }
        for line in lines {
            switch SpotifyEngineMessage.parse(line) {
            case .response(let id, let response):
                guard let waiting = pending.removeValue(forKey: id) else { continue }
                waiting.deadline.cancel()
                waiting.resume.resume(returning: response)
            case .pairing(let id, let url, let code): pending[id]?.onPairing?(url, code)
            case nil: return fail(SpotifyCatalogError.malformed)
            }
        }
    }

    private func exited(_ token: UUID) {
        guard token == launch, child != nil else { return }
        (child, processID) = (nil, nil)
        failPending(SpotifyCatalogError.exited)
    }

    /// One request stops waiting; the helper is told to drop it and keeps serving the others.
    private func abandon(_ id: UInt64, with error: any Error) {
        guard let waiting = pending.removeValue(forKey: id) else { return }
        waiting.deadline.cancel()
        if let line = try? SpotifyEngineCommand.cancel(requestID: id).line(id: nextID) {
            nextID += 1
            child?.write(line)
        }
        waiting.resume.resume(throwing: error)
    }

    /// The helper can no longer be trusted to answer: it is ended, and the next request starts another.
    private func fail(_ error: any Error) {
        let child = child
        (self.child, processID) = (nil, nil)
        child?.terminate()
        failPending(error)
    }

    private func failPending(_ error: any Error) {
        let waiting = pending
        pending = [:]
        for request in waiting.values {
            request.deadline.cancel()
            request.resume.resume(throwing: error)
        }
    }
}

/// The catalog answered by the helper.
@MainActor
final class SpotifyEngineCatalog: SpotifyCatalogClient {
    private struct LoginState: Decodable {
        let isLoggedIn: Bool

        enum CodingKeys: String, CodingKey {
            case isLoggedIn = "logged_in"
        }
    }

    /// Longer than the helper's own 40 seconds per request, so its answer wins over this one.
    static let requestTimeout = Duration.seconds(45)
    /// A login waits for the user to confirm a code in a browser.
    static let loginTimeout = Duration.seconds(600)

    private let session: SpotifyEngineSession

    init(session: SpotifyEngineSession) {
        self.session = session
    }

    func isLoggedIn() async throws -> Bool {
        try await checked(session.send(.status, timeout: Self.requestTimeout)).data(LoginState.self).isLoggedIn
    }

    func logIn(onPairing: @escaping @MainActor (URL, String) -> Void) async throws {
        _ = try await checked(
            session.send(.login, timeout: Self.loginTimeout) { url, code in
                guard let url = Self.pairingURL(url) else { return }
                onPairing(url, code)
            })
    }

    func search(_ query: String, limit: Int) async throws -> [SpotifySearchItem] {
        let response = try await checked(
            session.send(.request(SpotifyWebAPI.search(query, limit: limit)), timeout: Self.requestTimeout))
        do {
            return SpotifyWebAPI.items(from: try response.data(SpotifyWebAPI.SearchPayload.self))
        } catch {
            throw SpotifyCatalogError.malformed
        }
    }

    func play(_ target: SpotifyPlayTarget, deviceID: String?) async throws {
        _ = try await checked(
            session.send(.request(SpotifyWebAPI.play(target, deviceID: deviceID)), timeout: Self.requestTimeout))
    }

    func save(uri: String) async throws {
        _ = try await checked(session.send(.request(SpotifyWebAPI.save(uri: uri)), timeout: Self.requestTimeout))
    }

    func stop() { session.stop() }

    /// Only an https page on Spotify's own domain is ever opened for a login.
    static func pairingURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https", url.user == nil,
            let host = url.host(percentEncoded: false)?.lowercased(),
            host == "spotify.com" || host.hasSuffix(".spotify.com")
        else { return nil }
        return url
    }

    private func checked(_ response: SpotifyEngineResponse) throws -> SpotifyEngineResponse {
        guard (200..<300).contains(response.status) else {
            throw SpotifyCatalogError(status: response.status, message: response.error)
        }
        return response
    }
}
