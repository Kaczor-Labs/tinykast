import Foundation

/// The WebSocket to a running Soloist: connects, reads events until stopped, and reconnects with backoff.
@MainActor
final class SoloistSocket {
    var onEvent: (@MainActor (SoloistEvent) -> Void)?
    var onConnection: (@MainActor (Bool) -> Void)?
    private(set) var isConnected = false
    private let endpoint: @MainActor () -> URL?
    private let sleep: @MainActor (Duration) async throws -> Void
    private var loop: Task<Void, Never>?
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?

    /// `endpoint` is asked before every attempt, since Soloist picks a new port each time it starts.
    init(
        endpoint: @escaping @MainActor () -> URL?,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.endpoint = endpoint
        self.sleep = sleep
    }

    var isRunning: Bool { loop != nil }

    func start() {
        guard loop == nil else { return }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 5
        let session = URLSession(configuration: configuration)
        self.session = session
        loop = Task { [weak self] in await self?.run(session) }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        setConnected(false)
    }

    /// False while there is no connection to send on.
    @discardableResult
    func send(_ command: SoloistCommand) -> Bool {
        guard isConnected, let task else { return false }
        task.send(.string(command.frame)) { _ in }
        return true
    }

    private func run(_ session: URLSession) async {
        var backoff = ExponentialBackoff(base: .milliseconds(250), cap: .seconds(5))
        while !Task.isCancelled {
            if let url = endpoint(), SoloistEndpoint.isLoopback(url) {
                let task = session.webSocketTask(with: url)
                task.maximumMessageSize = SoloistEvent.maximumBytes
                self.task = task
                task.resume()
                if await receive(on: task) { backoff.reset() }
                guard !Task.isCancelled else { return }
                task.cancel(with: .goingAway, reason: nil)
                self.task = nil
                setConnected(false)
            }
            do { try await sleep(backoff.next()) } catch { return }
        }
    }

    /// Returns when the connection ends; true if it ever carried a message.
    private func receive(on task: URLSessionWebSocketTask) async -> Bool {
        var carried = false
        while let message = try? await task.receive() {
            guard !Task.isCancelled, self.task === task else { return carried }
            carried = true
            setConnected(true)
            guard case .string(let text) = message, let event = SoloistEvent.decode(text) else { continue }
            onEvent?(event)
        }
        return carried
    }

    private func setConnected(_ connected: Bool) {
        guard connected != isConnected else { return }
        isConnected = connected
        onConnection?(connected)
    }
}

/// The player as the add-on sees it: Soloist's state, and the commands that change it.
@MainActor
final class SpotifyPlayer {
    private(set) var playback = SpotifyPlayback()
    var onChange: (@MainActor () -> Void)?
    private let socket: SoloistSocket
    private let nowMS: @MainActor () -> Double

    init(socket: SoloistSocket, nowMS: @escaping @MainActor () -> Double = { Date().timeIntervalSince1970 * 1000 }) {
        self.socket = socket
        self.nowMS = nowMS
        socket.onEvent = { [weak self] in self?.receive($0) }
        socket.onConnection = { [weak self] in self?.connectionChanged($0) }
    }

    var isConnected: Bool { socket.isConnected }
    var isRunning: Bool { socket.isRunning }
    var now: Double { nowMS() }

    func start() { socket.start() }

    func stop() {
        socket.stop()
        playback = SpotifyPlayback()
    }

    @discardableResult
    func togglePlayPause() -> Bool { socket.send(playback.isPlaying ? .pause : .play(uri: nil)) }

    @discardableResult
    func play() -> Bool { socket.send(.play(uri: nil)) }

    @discardableResult
    func pause() -> Bool { socket.send(.pause) }

    @discardableResult
    func next() -> Bool { socket.send(.skipNext) }

    @discardableResult
    func previous() -> Bool { socket.send(.skipPrevious) }

    @discardableResult
    func play(uri: String) -> Bool { SoloistCommand.isPlayable(uri) && socket.send(.play(uri: uri)) }

    /// False for a position outside the current track.
    @discardableResult
    func seek(toMS position: Double) -> Bool {
        guard let item = playback.item, position >= 0, item.durationMS == 0 || position <= item.durationMS
        else { return false }
        return socket.send(.seek(positionMS: Int(position)))
    }

    @discardableResult
    func changeVolume(by step: Int) -> Bool { socket.send(.setVolume(playback.volume + step)) }

    private func receive(_ event: SoloistEvent) {
        let before = playback
        if playback.apply(event, nowMS: nowMS()) { socket.send(.getState) }
        if playback != before { onChange?() }
    }

    private func connectionChanged(_ connected: Bool) {
        if !connected { playback = SpotifyPlayback() }
        onChange?()
    }
}
