import Foundation
import Network
import Synchronization
import Testing

@testable import Tinycast

/// A folder of the suite's own, with the stub executables a Spotify suite runs instead of the real ones.
final class SpotifyScratch: Sendable {
    let root: URL

    init(_ label: String) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "tk-spotify-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func url(_ name: String) -> URL { root.appending(path: name) }

    func text(_ name: String) -> String? { try? String(contentsOf: url(name), encoding: .utf8) }

    /// What a stub wrote once it was up; a stub starts on its own time, so the file is waited for.
    @MainActor
    func written(_ name: String) async -> String {
        while true {
            if let text = text(name), text.hasSuffix("\n") { return text }
            await Task.yield()
        }
    }

    @discardableResult
    func script(_ name: String, _ body: String) throws -> URL {
        let file = url(name)
        try Data(("#!/bin/sh\nDIR='\(root.path)'\n" + body + "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    /// Stands in for the session bridge: logs each request line, then answers by what the line holds.
    func engineStub(loggedIn: Bool = true) throws -> URL {
        try script(
            "engine",
            #"""
            printf '%s\n' "$*" >> "$DIR/engine-args"
            if [ "$1" = soloist ]; then cat "$DIR/ensure.json"; exit 0; fi
            sleep 600 &
            grandchild=$!
            echo $grandchild > "$DIR/engine-grandchild"
            reply() { printf '{"type":"response","id":%s,"status":%s,"data":%s,"error":"%s"}\n' "$id" "$1" "$2" "$3"; }
            while IFS= read -r line; do
                printf '%s\n' "$line" >> "$DIR/engine-requests"
                id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
                case "$line" in
                    *'"command":"status"'*) reply 200 '{"logged_in":\#(loggedIn)}' '' ;;
                    *'"command":"login"'*)
                        printf '{"type":"pairing","id":%s,"url":"https://spotify.com/pair","code":"ABCD"}\n' "$id"
                        if \#(loggedIn); then reply 200 '{"logged_in":true}' ''; fi ;;
                    *'"command":"cancel_request"'*) reply 200 null '' ;;
                    *'"q":"hang"'*) ;;
                    *'"q":"garbage"'*) printf 'this is not json\n' ;;
                    *'"q":"exit"'*) kill $grandchild; exit 0 ;;
                    *'"q":"free"'*) reply 403 null 'Spotify Premium is required' ;;
                    *'"path":"/search"'*) reply 200 "$(tr -d '\n' < "$DIR/search.json")" '' ;;
                    *'"path":"/me/player/play"'*)
                        index=$(printf '%s' "$line" | sed -n 's/.*"position":\([0-9]*\).*/\1/p')
                        reply 200 "{\"skip_to\":{\"track_index\":${index:-null}}}" '' ;;
                    *) reply 200 null '' ;;
                esac
            done
            """#)
    }

    /// Stands in for Soloist: `setup-api-key` keeps what stdin held, the player mode records how it was started.
    func soloistStub(webSocketPort: UInt16 = 0, crashes: Int = 0) throws -> URL {
        try script(
            "soloist",
            #"""
            if [ "$1" = setup-api-key ]; then
                printf '%s\n' "$*" > "$DIR/setup-args"
                env > "$DIR/setup-env"
                cat > "$DIR/setup-stdin"
                exit 0
            fi
            printf '%s\n' "$*" >> "$DIR/run-args"
            env > "$DIR/run-env"
            runs=$(wc -l < "$DIR/run-args")
            if [ "$runs" -le \#(crashes) ]; then exit 1; fi
            data=""
            while [ $# -gt 0 ]; do
                if [ "$1" = --data-dir ]; then data="$2"; fi
                shift
            done
            if [ -e "$data/ws.port" ] || [ -e "$data/ws.addr" ]; then echo found >> "$DIR/stale-runtime"; fi
            printf '127.0.0.1' > "$data/ws.addr"
            printf '\#(webSocketPort)' > "$data/ws.port"
            printf 'stub-device-1' > "$data/.device_id"
            sleep 600 &
            echo $! > "$DIR/soloist-grandchild"
            echo $$ > "$DIR/soloist-pid"
            wait
            """#)
    }

    func writeInstall(
        binary: URL, status: String = "ok", usable: Bool = true, action: String = "none", builtAt: TimeInterval
    ) throws {
        let report = """
            {"status":"\(status)","usable":\(usable),"action":"\(action)","data_dir":"\(root.path)",\
            "binary":"\(binary.path)","build":{"sha256":"abc","version":"2.0.0.5","artifact":"a",\
            "built_at":\(Int(builtAt)),"expires_at":0,"days_left":0,"bad":false},"previous":null,\
            "verified_by":"codesign","detail":null}
            """
        try Data(report.utf8).write(to: url("ensure.json"))
    }
}

/// Values a suite waits on: a test awaits the one it needs instead of sleeping until it is probably there.
@MainActor
final class SpotifySignal<Value: Sendable> {
    private(set) var values: [Value] = []
    private var waiters: [(matches: (Value) -> Bool, resume: CheckedContinuation<Value, Never>)] = []
    private var cursor = 0

    func send(_ value: Value) {
        values.append(value)
        guard let index = waiters.firstIndex(where: { $0.matches(value) }) else { return }
        cursor = values.count
        waiters.remove(at: index).resume.resume(returning: value)
    }

    /// The first value not yet handed out that matches; earlier ones are skipped for good.
    @discardableResult
    func next(where matches: @escaping (Value) -> Bool = { _ in true }) async -> Value {
        if let index = values[cursor...].firstIndex(where: matches) {
            cursor = index + 1
            return values[index]
        }
        return await withCheckedContinuation { waiters.append((matches, $0)) }
    }
}

/// Resumes once the process is gone; a pid that already left returns at once.
func spotifyProcessExited(_ pid: pid_t) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
        let resumed = Mutex(false)
        let finish: @Sendable () -> Void = {
            guard resumed.withLock({ done in
                defer { done = true }
                return !done
            }) else { return }
            source.cancel()
            continuation.resume()
        }
        source.setEventHandler(handler: finish)
        source.resume()
        if kill(pid, 0) != 0, errno == ESRCH { finish() }
    }
}

func spotifyPID(_ text: String?) throws -> pid_t {
    try #require(text.flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
}

/// A real WebSocket server on the loopback, speaking Soloist's side of the protocol as the test scripts it.
final class SoloistMockServer: Sendable {
    enum Event: Sendable, Equatable {
        case connected
        case text(String)
        case closed
    }

    let port: UInt16
    let events: SpotifySignal<Event>
    private let listener: NWListener
    private let queue = DispatchQueue(label: "tk-soloist-mock")
    private let connections = Mutex<[NWConnection]>([])
    private let greeting: [String]

    @MainActor
    init(greeting: [String] = []) async throws {
        self.greeting = greeting
        let events = SpotifySignal<Event>()
        self.events = events
        let parameters = NWParameters.tcp
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { _ in }
            listener.start(queue: DispatchQueue(label: "tk-soloist-mock-listen"))
        }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
    }

    deinit { listener.cancel() }

    var url: URL { URL(string: "ws://127.0.0.1:\(port)")! }

    func send(_ text: String) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        for connection in connections.withLock({ $0 }) {
            connection.send(content: Data(text.utf8), contentContext: context, completion: .idempotent)
        }
    }

    /// What a Soloist that quits or restarts does to its clients.
    func dropConnections() {
        for connection in connections.withLock({ taken in
            defer { taken = [] }
            return taken
        }) { connection.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        connections.withLock { $0.append(connection) }
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, case .ready = state else { return }
            self.report(.connected)
            for text in self.greeting { self.send(text) }
            self.receive(on: connection)
        }
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
            let opcode = (metadata as? NWProtocolWebSocket.Metadata)?.opcode
            if opcode == .text, let data { self.report(.text(String(decoding: data, as: UTF8.self))) }
            if error != nil || opcode == .close || (data == nil && context == nil) {
                self.connections.withLock { $0.removeAll { $0 === connection } }
                connection.cancel()
                self.report(.closed)
                return
            }
            self.receive(on: connection)
        }
    }

    private func report(_ event: Event) {
        DispatchQueue.main.async { [events] in MainActor.assumeIsolated { events.send(event) } }
    }
}

/// A value a stub closure reads and the test changes.
@MainActor
final class SpotifyBox<Value> {
    var value: Value

    init(_ value: Value) { self.value = value }
}

/// A dialog the test answers when it chooses to, as a user who leaves one open would.
@MainActor
final class SpotifyDialog<Answer: Sendable> {
    let shown = SpotifySignal<Bool>()
    private var waiting: [CheckedContinuation<Answer, Never>] = []

    func ask() async -> Answer {
        await withCheckedContinuation {
            waiting.append($0)
            shown.send(true)
        }
    }

    func answer(_ value: Answer) { waiting.removeFirst().resume(returning: value) }
}

/// A sleep the suite owns: it records what was asked for and returns at once.
@MainActor
final class SpotifySleeps {
    private(set) var asked: [Duration] = []
    /// How many sleeps return at once; a later one lasts until its task is cancelled.
    var immediate = Int.max

    func sleep(_ duration: Duration) async throws {
        asked.append(duration)
        try Task.checkCancellation()
        if asked.count > immediate { try await Task.sleep(for: .seconds(86_400)) }
        await Task.yield()
    }
}

/// The system's Now Playing surface, replaced so a suite never touches the machine's own.
@MainActor
final class SpotifyFakeSurface: SpotifyNowPlayingSurface {
    private(set) var shown: SpotifyNowPlaying?
    private(set) var handler: (@MainActor (SpotifyRemoteCommand) -> Bool)?
    private(set) var registrations = 0

    var isRegistered: Bool { handler != nil }

    func show(_ info: SpotifyNowPlaying?) { shown = info }

    func register(_ handler: @escaping @MainActor (SpotifyRemoteCommand) -> Bool) {
        registrations += 1
        self.handler = handler
    }

    func unregister() { handler = nil }
}

enum SpotifyFixture {
    static let authState = #"{"type":"auth_state","logged_in":true,"is_active":true,"device_name":"Tinykast"}"#

    static func entity(_ title: String, uri: String = "spotify:track:one", durationMS: Int = 210_000) -> String {
        """
        {"uri":"\(uri)","entity_type":"track","decorations":{"identity":{"name":"\(title)"},\
        "parent":{"entity":{"uri":"spotify:album:a","decorations":{"identity":{"name":"Album"}}}},\
        "creators":[{"entity":{"decorations":{"identity":{"name":"First"}}}},\
        {"entity":{"decorations":{"identity":{"name":"Second"}}}}],\
        "playback":{"duration_ms":\(durationMS),"content_ratings":[]}}}
        """
    }

    static func playbackState(_ title: String = "My Song", status: String = "playing", volume: Int = 65) -> String {
        """
        {"type":"playback_state","status":"\(status)","item":\(entity(title)),\
        "position":{"position_ms":45000,"timestamp_ms":1000000,"speed":1.0},"volume":\(volume),\
        "is_active":true,"options":{"shuffle":false,"repeat":"off"}}
        """
    }
}
