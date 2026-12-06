import Foundation

/// What a command, a shortcut or a link asks the player to do.
enum SpotifyAction: String, CaseIterable, Sendable {
    case playPause = "play-pause"
    case next
    case previous
    case save
    case volumeUp = "volume-up"
    case volumeDown = "volume-down"
    case status
    case search
    case setUp = "set-up"
}

/// The add-on's running half. It exists only while the switch is on, and everything it starts (Soloist,
/// the WebSocket, the helper, the Now Playing registration) is stopped when it stops.
@MainActor
final class SpotifyModule: TinykastModule {
    static let volumeStep = 10
    static let searchLimit = 4
    static let offeredResults = 8
    static let maximumQueryLength = 200

    let supervisor: SoloistSupervisor
    let player: SpotifyPlayer
    let engine: SpotifyEngineSession
    let catalog: any SpotifyCatalogClient
    var feedback: TinykastFeedback
    private let context: TinykastContext
    private let environment: SpotifyEnvironment
    private let nowPlaying: SpotifyNowPlayingCenter
    private var lifetime: UUID?
    private var valuesToken: UUID?
    private var keyRevision: String?
    private var lastFailure: SoloistSupervisor.Failure?
    /// The one search, save or setup in flight; a newer one replaces it.
    private var flow: Task<Void, Never>?
    /// Names that flow, so a dialog or HUD button an earlier one left behind cannot touch this one.
    private var flowID: UUID?
    private var pairing: Task<Void, Never>?

    init(_ context: TinykastContext, environment: SpotifyEnvironment) {
        self.context = context
        self.environment = environment
        feedback = context.feedback
        supervisor = SoloistSupervisor(environment.supervisor)
        let directory = environment.soloistDirectory
        let socket = SoloistSocket(
            endpoint: { SoloistEndpoint.discover(in: directory, read: Self.read) }, sleep: environment.sleep)
        player = SpotifyPlayer(socket: socket, nowMS: { [now = environment.now] in now().timeIntervalSince1970 * 1000 })
        engine = SpotifyEngineSession(executable: environment.engine, arguments: environment.sessionArguments)
        catalog = SpotifyEngineCatalog(session: engine)
        nowPlaying = SpotifyNowPlayingCenter(surface: environment.surface)
    }

    func start() {
        let identity = UUID()
        lifetime = identity
        supervisor.onChange = { [weak self] in self?.supervisorChanged() }
        supervisor.onRenewalWarning = { [weak self] in self?.warn($0) }
        player.onChange = { [weak self] in self?.playerChanged() }
        keyRevision = context.values.string(SpotifyAddon.keyRevisionKey)
        valuesToken = context.values.observe { [weak self] in self?.valuesChanged(identity) }
        context.handleLinks { [weak self] in self?.open($0) ?? false }
        supervisor.start()
        publishStatus()
    }

    func stop() {
        lifetime = nil
        abandonFlow()
        if let valuesToken { context.values.removeObserver(valuesToken) }
        valuesToken = nil
        context.handleLinks(nil)
        (supervisor.onChange, supervisor.onRenewalWarning, player.onChange) = (nil, nil, nil)
        player.stop()
        nowPlaying.clear()
        catalog.stop()
        supervisor.stop()
        context.values.set(nil, for: SpotifyAddon.statusKey)
    }

    func run(_ action: SpotifyAction) {
        supervisor.noteActivity()
        switch action {
        case .search: begin { await $0.search(nil, flow: $1) }
        case .setUp: begin { await $0.setUp(flow: $1) }
        case .save: begin { module, _ in await module.saveCurrentTrack() }
        case .status: showStatus()
        case .playPause, .next, .previous, .volumeUp, .volumeDown: control(action)
        }
    }

    /// False for a link that is not this add-on's: `<scheme>://addons/spotify/<action>`.
    func open(_ url: URL) -> Bool {
        let path = url.pathComponents.filter { $0 != "/" }
        guard path.count == 2, path[0] == "spotify" else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if path[1] == "play" {
            guard let uri = value("uri"), SoloistCommand.isPlayable(uri) else { return false }
            if !player.play(uri: uri) { feedback.message(blocker ?? Text.notRunning, .neutral) }
            return true
        }
        guard let action = SpotifyAction(rawValue: path[1]) else { return false }
        if action == .search, let query = value("q") {
            begin { await $0.search(query, flow: $1) }
        } else {
            run(action)
        }
        return true
    }

    /// Asks for the words when `query` is nil, lists what Spotify found, and plays the one picked.
    func search(_ query: String?, flow token: UUID? = nil) async {
        var words = query
        if words == nil { words = await feedback.ask(Text.searchTitle, Text.searchConfirm) }
        guard !Task.isCancelled, let words = words?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty,
            words.count <= Self.maximumQueryLength
        else { return }
        feedback.progress(Text.searching) { [weak self] in self?.cancelFlow(token) }
        let found: [SpotifySearchItem]
        do {
            found = try await catalog.search(words, limit: Self.searchLimit)
        } catch {
            return report(error)
        }
        feedback.endProgress()
        let offered = Array(found.prefix(Self.offeredResults))
        guard !offered.isEmpty else { return feedback.message(Text.noResults(words), .neutral) }
        guard let index = await feedback.choose(Text.results(words), nil, offered.map(\.label)),
            offered.indices.contains(index)
        else { return }
        await play(offered[index])
    }

    private func play(_ item: SpotifySearchItem) async {
        let device = SoloistEndpoint.deviceID(in: environment.soloistDirectory, read: Self.read)
        do {
            try await catalog.play(SpotifyPlayTarget(item), deviceID: device)
        } catch is CancellationError {
            return
        } catch {
            // Soloist starts a whole track, album or playlist itself; only the place inside one needs the helper.
            guard player.play(uri: item.uri) else { return report(error) }
        }
        feedback.message(Text.playing(item.title), .success)
    }

    private func saveCurrentTrack() async {
        if let blocker { return feedback.message(blocker, .neutral) }
        guard let item = player.playback.item, item.uri.hasPrefix("spotify:track:") else {
            return feedback.message(Text.nothingPlaying, .neutral)
        }
        do {
            try await catalog.save(uri: item.uri)
            feedback.message(Text.saved(item.title), .success)
        } catch {
            report(error)
        }
    }

    /// Walks what is still missing: the key, the Connect pairing of Soloist, then the login for search.
    private func setUp(flow token: UUID) async {
        if supervisor.phase == .failed(.needsKey) {
            if let settings = URL(string: "\(AppURLScheme.current)://settings/tinykast") { environment.open(settings) }
            return feedback.message(Text.needsKey, .neutral)
        }
        if let blocker { feedback.message(blocker, .neutral) }
        do {
            if try await catalog.isLoggedIn() {
                if blocker == nil { feedback.message(Text.ready, .success) }
                return
            }
            feedback.progress(Text.waiting) { [weak self] in self?.cancelFlow(token) }
            try await catalog.logIn { [weak self] url, code in self?.pair(url, code, flow: token) }
            feedback.message(Text.searchConnected, .success)
        } catch {
            report(error)
        }
    }

    /// The dialog belongs to the setup that asked for it: answered after that one ended, it does nothing.
    private func pair(_ url: URL, _ code: String, flow token: UUID) {
        guard flowID == token else { return }
        pairing?.cancel()
        pairing = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.feedback.endProgress()
            let confirmed = await self.feedback.confirm(Text.pairTitle, Text.pairMessage(code), Text.pairConfirm)
            guard !Task.isCancelled, self.flowID == token else { return }
            guard confirmed else { return self.cancelFlow(token) }
            self.environment.open(url)
            self.feedback.progress(Text.waiting) { [weak self] in self?.cancelFlow(token) }
        }
    }

    private func control(_ action: SpotifyAction) {
        if let blocker { return feedback.message(blocker, .neutral) }
        let volume = player.playback.volume
        let sent =
            switch action {
            case .playPause: player.togglePlayPause()
            case .next: player.next()
            case .previous: player.previous()
            case .volumeUp: player.changeVolume(by: Self.volumeStep)
            case .volumeDown: player.changeVolume(by: -Self.volumeStep)
            case .save, .status, .search, .setUp: false
            }
        guard sent else { return feedback.message(Text.notRunning, .neutral) }
        switch action {
        case .volumeUp: feedback.message(Text.volume(min(volume + Self.volumeStep, 100)), .neutral)
        case .volumeDown: feedback.message(Text.volume(max(volume - Self.volumeStep, 0)), .neutral)
        default: break
        }
    }

    private func showStatus() {
        if let blocker { return feedback.message(blocker, .neutral) }
        let playback = player.playback
        feedback.message(Text.status(playback.deviceName, playback.volume, playback.item?.title), .neutral)
    }

    /// What stops a player command right now, in words for the HUD; nil when Soloist is ready.
    private var blocker: String? {
        switch supervisor.phase {
        case .failed(.needsKey): Text.needsKey
        case .failed(.helperMissing): Text.helperMissing
        case .failed(.expired): Text.expired
        case .failed: Text.failed
        case .stopped, .preparing, .waiting: Text.starting
        case .running:
            if player.playback.isLoggedIn { nil } else { player.isConnected ? Text.needsPairing : Text.starting }
        }
    }

    private func begin(_ work: @escaping @MainActor (SpotifyModule, UUID) async -> Void) {
        abandonFlow()
        let token = UUID()
        flowID = token
        flow = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await work(self, token)
            if self.flowID == token { self.endFlow() }
        }
    }

    private func endFlow() {
        flow?.cancel()
        pairing?.cancel()
        (flow, flowID, pairing) = (nil, nil, nil)
    }

    /// A flow that is replaced, cancelled or stopped never gets to take its own spinner down.
    private func abandonFlow() {
        if flowID != nil { feedback.endProgress() }
        endFlow()
    }

    /// The HUD's cancel button and a dismissed pairing dialog end only the flow they belong to.
    private func cancelFlow(_ token: UUID?) {
        if let token, flowID == token { abandonFlow() }
    }

    private func report(_ error: any Error) {
        // Whatever cancelled the flow took its spinner down, and the HUD may be a newer flow's by now.
        if error is CancellationError { return }
        feedback.endProgress()
        switch error {
        case SpotifyCatalogError.helperMissing: feedback.message(Text.helperMissing, .danger)
        case SpotifyCatalogError.notLoggedIn: feedback.message(Text.needsLogin, .neutral)
        case SpotifyCatalogError.notPremium: feedback.message(Text.needsPremium, .danger)
        case SpotifyCatalogError.timedOut: feedback.message(Text.timedOut, .danger)
        default: feedback.message(Text.unreachable, .danger)
        }
    }

    private func warn(_ renewal: SoloistRenewal) {
        guard case .due(let daysLeft) = renewal else { return }
        feedback.message(Text.renewalDue(daysLeft), .neutral)
    }

    private func supervisorChanged() {
        if supervisor.wantsRestart, !player.playback.isPlaying { return supervisor.restart() }
        if case .running = supervisor.phase {
            player.start()
        } else {
            player.stop()
            nowPlaying.clear()
        }
        if case .failed(let failure) = supervisor.phase {
            // A missing key or helper is told when a command needs it, not on every launch.
            let isLoud = [.expired, .signature, .keyRejected, .crashing].contains(failure)
            if isLoud, failure != lastFailure { feedback.message(blocker ?? Text.failed, .danger) }
            lastFailure = failure
        } else if case .running = supervisor.phase {
            lastFailure = nil
        }
        publishStatus()
    }

    private func playerChanged() {
        let playback = player.playback
        nowPlaying.update(SpotifyNowPlaying(playback, nowMS: player.now)) { [weak self] in
            self?.remote($0) ?? false
        }
        publishStatus()
        if supervisor.wantsRestart, !playback.isPlaying { supervisor.restart() }
    }

    private func remote(_ command: SpotifyRemoteCommand) -> Bool {
        switch command {
        case .play: player.play()
        case .pause: player.pause()
        case .toggle: player.togglePlayPause()
        case .next: player.next()
        case .previous: player.previous()
        case .seek(let seconds): player.seek(toMS: seconds * 1000)
        }
    }

    /// Hops first, so the key the Settings pane just stored is in the Keychain before it is read.
    private func valuesChanged(_ identity: UUID) {
        Task { @MainActor [weak self] in
            guard let self, self.lifetime == identity else { return }
            let revision = self.context.values.string(SpotifyAddon.keyRevisionKey)
            guard revision != self.keyRevision else { return }
            self.keyRevision = revision
            self.supervisor.restart()
        }
    }

    private func publishStatus() {
        guard lifetime != nil else { return }
        let phase: SpotifyStatus.Phase =
            switch supervisor.phase {
            case .failed(.needsKey): .needsKey
            case .failed(.helperMissing): .helperMissing
            case .failed(.expired): .expired
            case .failed: .failed
            case .stopped, .preparing, .waiting: .starting
            case .running:
                if player.playback.isLoggedIn { .ready } else { player.isConnected ? .needsPairing : .starting }
            }
        var daysLeft: Int?
        if case .fresh(let days) = supervisor.renewal { daysLeft = days }
        if case .due(let days) = supervisor.renewal { daysLeft = days }
        let status = SpotifyStatus(phase: phase, version: supervisor.install?.build?.version, daysLeft: daysLeft)
        context.values.set(status.stored, for: SpotifyAddon.statusKey)
    }

    /// Soloist's runtime files are a few bytes; anything larger is not one of them.
    private static func read(_ file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 256)).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) }
    }

    private typealias Text = SpotifyText
}
