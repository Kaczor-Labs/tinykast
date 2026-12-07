import Darwin
import Foundation
import Synchronization
import Testing

@testable import Tinycast

/// A stand-in for the Tailscale daemon's local socket: lists at once, holds a long-poll until told.
final class TailnetFakeDaemon: Sendable {
    struct Request: Sendable {
        let path: String
        let head: String
        /// The process on the other end, so a test can wait for that very `curl` to be gone.
        let pid: pid_t
    }

    private struct State {
        var source: (any DispatchSourceRead)?
        var held: [Int32] = []
        var inbox = "[]"
        var listStatus = 200
        var requests: [Request] = []
    }

    /// Under `/tmp`, because a socket path holds 103 bytes and a scratch folder's own is longer.
    let folder = URL(filePath: "/tmp/tk-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    private let state = Mutex(State())
    private let arrivals = AsyncStream<Request>.makeStream()
    private let queue = DispatchQueue(label: "tinykast.tests.tailnet-daemon")

    var socket: String { folder.appending(path: "d").path }
    var requests: [Request] { state.withLock { $0.requests } }
    var held: Int { state.withLock { $0.held.count } }

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try start()
    }

    deinit {
        stop()
        try? FileManager.default.removeItem(at: folder)
    }

    func start() throws {
        let listener = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        var address = try #require(TailnetReceiveSystem.address(socket))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(listener >= 0 && bound == 0 && listen(listener, 16) == 0)
        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        source.setEventHandler { [weak self] in self?.accepted(accept(listener, nil, nil)) }
        source.setCancelHandler { close(listener) }
        state.withLock { $0.source = source }
        source.activate()
    }

    /// The daemon stops: its socket is gone and every held long-poll ends without an answer.
    func stop() {
        let (source, held) = state.withLock { state in
            defer { (state.source, state.held) = (nil, []) }
            return (state.source, state.held)
        }
        source?.cancel()
        unlink(socket)
        for connection in held { close(connection) }
    }

    func setInbox(_ files: [(name: String, size: Int)], status: Int = 200) {
        let list = files.map { #"{"Name":"\#($0.name)","Size":\#($0.size)}"# }.joined(separator: ",")
        state.withLock { ($0.inbox, $0.listStatus) = ("[\(list)]", status) }
    }

    /// Answers the oldest long-poll whose `curl` is still there; false when none is held.
    @discardableResult
    func release(_ status: Int, _ body: String? = nil) -> Bool {
        while let connection = state.withLock({ $0.held.isEmpty ? nil : $0.held.removeFirst() }) {
            var probe: UInt8 = 0
            let alive = recv(connection, &probe, 1, MSG_PEEK | MSG_DONTWAIT) != 0
            if alive { Self.answer(connection, status, body ?? state.withLock { $0.inbox }) }
            close(connection)
            if alive { return true }
        }
        return false
    }

    /// The next request not yet handed to a test whose path `matches`.
    func next(where matches: (Request) -> Bool = { _ in true }) async -> Request? {
        for await request in arrivals.stream where matches(request) { return request }
        return nil
    }

    /// The next long-poll, which is the receiver saying that it waits.
    func nextWait() async -> Request? { await next { $0.path.contains("waitsec=") } }

    private func accepted(_ connection: Int32) {
        guard connection >= 0 else { return }
        var enabled: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        var head = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while head.range(of: Data("\r\n\r\n".utf8)) == nil {
            let count = read(connection, &buffer, buffer.count)
            // A probe connects and leaves without a word.
            guard count > 0 else { return _ = close(connection) }
            head.append(contentsOf: buffer[..<count])
        }
        let text = String(decoding: head, as: UTF8.self)
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        getsockopt(connection, SOL_LOCAL, LOCAL_PEERPID, &pid, &size)
        let request = Request(path: String(text.split(separator: " ").dropFirst().first ?? ""), head: text, pid: pid)
        let immediate = state.withLock { state -> (Int, String)? in
            state.requests.append(request)
            if request.path.contains("waitsec=") {
                state.held.append(connection)
                return nil
            }
            return (state.listStatus, state.inbox)
        }
        if let immediate {
            Self.answer(connection, immediate.0, immediate.1)
            close(connection)
        }
        arrivals.continuation.yield(request)
    }

    private static func answer(_ connection: Int32, _ status: Int, _ body: String) {
        let payload = Data(body.utf8)
        var message = Data("HTTP/1.1 \(status) X\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n".utf8)
        message.append(payload)
        message.withUnsafeBytes { _ = write(connection, $0.baseAddress, $0.count) }
    }
}

/// The receiver's backoff and watchdog sleeps, held until a test lets one go.
final class TailnetReceiveClock: Sendable {
    private let base = TinykastTestClock(1_000)
    private let asked = Mutex<[Duration]>([])
    private let pending = Mutex(0)
    private let requests = AsyncStream<Duration>.makeStream()

    var now: TimeInterval { base.now }
    var slept: [Duration] { asked.withLock { $0 } }
    /// Sleeps nobody has let go yet: zero means no timer is armed.
    var sleepers: Int { pending.withLock { $0 } }

    func advance(_ seconds: TimeInterval) { base.advance(seconds) }
    func tick() { base.tick() }

    func sleep(_ duration: Duration) async throws {
        asked.withLock { $0.append(duration) }
        pending.withLock { $0 += 1 }
        defer { pending.withLock { $0 -= 1 } }
        requests.continuation.yield(duration)
        try await base.pause()
    }

    /// The next sleep not yet handed to a test.
    func nextSleep() async -> Duration? {
        for await duration in requests.stream { return duration }
        return nil
    }

    /// The next backoff not yet handed to a test; the watchdog of a mover that ran is skipped.
    func nextBackoff() async -> Duration? {
        for await duration in requests.stream where duration != TailnetReceiveSystem.watchdogTick { return duration }
        return nil
    }
}

/// What a suite decides about the machine instead of the machine.
final class TailnetReceiveKnobs: Sendable {
    struct Values {
        /// Nil asks the fake daemon's socket for real.
        var connects: Bool?
        var hasApp = false
        var free: Int64 = .max
        var destinationFree: Int64?
        var twoVolumes = false
        /// Thrown in place of writing a batch's manifest.
        var manifestError: (any Error)?
    }

    private let values = Mutex(Values())

    var current: Values { values.withLock { $0 } }
    func set(_ change: (inout Values) -> Void) { values.withLock { change(&$0) } }
}

/// A Tailnet module with Receive on, against a fake daemon, a stand-in CLI and a clock of its own.
@MainActor
final class TailnetReceiveRig {
    let world: TailnetWorld
    let daemon: TailnetFakeDaemon
    let clock = TailnetReceiveClock()
    let knobs = TailnetReceiveKnobs()
    private(set) var revealed: [[URL]] = []
    private(set) var wake: (@MainActor () -> Void)?
    private(set) var socketChanged: (@MainActor () -> Void)?
    /// The system before the knobs and the clock replaced parts of it.
    private(set) var live: TailnetReceiveSystem?
    private(set) lazy var module = world.module()
    private let changes = AsyncStream<Void>.makeStream()
    private var observer: UUID?

    init(_ label: String, send: Bool = false) throws {
        world = try TailnetWorld(label, enabled: send)
        daemon = try TailnetFakeDaemon()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        var system = TailnetReceiveSystem.live(
            tools: world.tools.withOwnChildren(), socket: daemon.socket, curl: URL(filePath: "/usr/bin/curl"),
            pgrep: world.bin.appending(path: "pgrep"), root: root, downloads: folder,
            hasApp: { [knobs] in knobs.current.hasApp })
        let live = system
        self.live = live
        system.writeManifest = { [knobs] data, url in
            if let error = knobs.current.manifestError { throw error }
            try live.writeManifest(data, url)
        }
        system.socketConnects = { [knobs] in knobs.current.connects ?? live.socketConnects() }
        system.freeSpace = { [knobs, folder] url in
            let values = knobs.current
            return url.path.hasPrefix(folder.path) ? values.destinationFree ?? values.free : values.free
        }
        system.volume = { [knobs, folder] url in
            knobs.current.twoVolumes && url.path.hasPrefix(folder.path) ? -1 : live.volume(url)
        }
        system.sleep = { [clock] in try await clock.sleep($0) }
        system.uptime = { [clock] in clock.now }
        system.onWake = { [weak self] handler in
            self?.wake = handler
            return nil
        }
        system.onSocketFolderChange = { [weak self] handler in
            self?.socketChanged = handler
            return nil
        }
        system.reveal = { [weak self] in self?.revealed.append($0) }
        system.open = { _ in }
        world.receive = system
        observer = world.context.values.observe { [changes] in changes.continuation.yield() }
        try cli()
    }

    var root: URL { world.scratch.url.appending(path: "state", directoryHint: .isDirectory) }
    var incoming: URL { root.appending(path: "incoming", directoryHint: .isDirectory) }
    var unconfirmed: URL { root.appending(path: "unconfirmed", directoryHint: .isDirectory) }
    var folder: URL { world.scratch.url.appending(path: "received", directoryHint: .isDirectory) }
    /// What the stand-in CLI treats as the daemon's inbox.
    var inbox: URL { world.bin.appending(path: "inbox", directoryHint: .isDirectory) }

    var status: TailnetReceiveStatus? {
        world.context.values.string(TailnetAddon.receiveStatusKey).flatMap(TailnetReceiveStatus.init(stored:))
    }

    var storedStatus: String { world.context.values.string(TailnetAddon.receiveStatusKey) ?? "" }

    /// The mover every test starts from: it moves the inbox into staging, as `tailscale file get` does.
    static let move = """
        for file in "$dir"/inbox/*; do
        [ -e "$file" ] || continue
        name=$(/usr/bin/basename "$file")
        /bin/mv "$file" "$staging/$name"
        echo "wrote $name as $staging/$name ($(/usr/bin/stat -f %z "$staging/$name") bytes)"
        done
        """

    /// A stand-in `tailscale`: status from `status.json`, `file cp` succeeds, `file get` runs `get`.
    func cli(get: String = TailnetReceiveRig.move) throws {
        try world.cli("""
            case "$1 $2" in
            "status --json") /bin/cat "$dir/status.json" ;;
            "file cp") /bin/cat > /dev/null ;;
            "file get")
            for staging; do :; done
            echo "$*" >> "$dir/gets"
            /usr/bin/stat -f %Lp "$staging" > "$dir/staging-mode"
            /bin/ls -A "$staging" > "$dir/staging-before"
            \(get)
            ;;
            esac
            """)
    }

    /// A stand-in `pgrep` that prints `listing`, one process a line, as `pgrep -fl` does.
    func readers(_ listing: String) throws {
        let url = world.bin.appending(path: "pgrep")
        let script = "#!/bin/sh\necho \"$*\" > \"$(/usr/bin/dirname \"$0\")/pgrep-args\"\n/bin/cat <<'EOF'\n\(listing)\nEOF\n"
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// Puts `files` in the stand-in inbox and in the daemon's list.
    func deliver(_ files: [String: Data]) throws {
        for (name, data) in files { try data.write(to: inbox.appending(path: name)) }
        daemon.setInbox(files.sorted { $0.key < $1.key }.map { ($0.key, $0.value.count) })
    }

    /// Turns Receive on and starts the module; the receiver probes at once.
    func start() {
        world.store.set(TailnetAddon.receiveSwitchID, on: true)
        module.start()
    }

    /// Returns once the mirrored status `matches`, read as Settings reads it.
    @discardableResult
    func status(where matches: (TailnetReceiveStatus) -> Bool) async -> TailnetReceiveStatus? {
        if let status, matches(status) { return status }
        for await _ in changes.stream {
            if let status, matches(status) { return status }
        }
        return nil
    }

    /// What `tailscale file get` was called with, the staging path cut to its place under the state.
    var gets: [String] {
        world.text("gets").split(whereSeparator: \.isNewline).map {
            String($0).replacing(root.path, with: "").replacing(/incoming\/[0-9A-F-]{36}/, with: "incoming/<uuid>")
        }
    }

    func names(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    nonisolated static func mode(_ url: URL) -> Int {
        var info = stat()
        return lstat(url.path, &info) == 0 ? Int(info.st_mode & 0o7777) : -1
    }

    nonisolated static func isQuarantined(_ url: URL) -> Bool {
        getxattr(url.path, FilePublisher.quarantineName, nil, 0, 0, XATTR_NOFOLLOW) > 0
    }
}
