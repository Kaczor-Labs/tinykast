import Darwin
import Foundation
import Synchronization
import Testing

@testable import Tinycast

/// The sender's progress timer and uptime, moved by hand: a tick lets it read the offset once.
final class TailnetTestClock: Sendable {
    private struct State {
        var permits = 0
        var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
        var now: TimeInterval = 1_000
        var pauses = 0
    }

    private let state = Mutex(State())

    var now: TimeInterval { state.withLock { $0.now } }
    /// How often a timer asked to wait; zero means none was ever armed.
    var pauses: Int { state.withLock { $0.pauses } }

    func advance(_ seconds: TimeInterval) { state.withLock { $0.now += seconds } }

    func tick() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, any Error>? in
            guard let id = state.waiters.keys.first else {
                state.permits += 1
                return nil
            }
            return state.waiters.removeValue(forKey: id)
        }
        waiter?.resume()
    }

    func pause() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let proceed = state.withLock { state -> Bool in
                    state.pauses += 1
                    guard state.permits == 0 else {
                        state.permits -= 1
                        return true
                    }
                    state.waiters[id] = continuation
                    return false
                }
                if proceed {
                    continuation.resume()
                } else if Task.isCancelled {
                    state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }
}

/// Records what the sender would put on its pill, and lets a test wait for one.
@MainActor
final class TailnetRecordingPill: TailnetPillPresenting {
    private(set) var shown: [TailnetPillContent] = []
    private(set) var dismissals = 0
    private let stream = AsyncStream<TailnetPillContent>.makeStream()

    var progress: [TailnetProgress] {
        shown.compactMap { if case .sending(let value) = $0 { value } else { nil } }
    }

    func show(_ content: TailnetPillContent) {
        shown.append(content)
        stream.continuation.yield(content)
    }

    func dismiss() { dismissals += 1 }

    /// The next progress not yet handed to a test that `matches`.
    func nextProgress(where matches: (TailnetProgress) -> Bool) async -> TailnetProgress? {
        for await content in stream.stream {
            if case .sending(let value) = content, matches(value) { return value }
        }
        return nil
    }

    /// The next content not yet handed to a test that `matches`.
    func next(where matches: (TailnetPillContent) -> Bool) async -> TailnetPillContent? {
        for await content in stream.stream where matches(content) { return content }
        return nil
    }

    /// The next result not yet handed to a test.
    func nextResult() async -> (text: String, tone: TailnetPillContent.Tone)? {
        for await content in stream.stream {
            if case .result(let text, let tone) = content { return (text, tone) }
        }
        return nil
    }
}

/// Counts what the system side was asked for, so a test can say that idle is idle.
final class TailnetCalls: Sendable {
    private struct State {
        var open = 0
        var peak = 0
        var opened = 0
        var children = 0
        var captures = 0
        var offsets = 0
        var clocks = 0
        var archivers: [ChildProcess] = []
        var settled: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    var peakOpen: Int { state.withLock { $0.peak } }
    var opened: Int { state.withLock { $0.opened } }
    var stillOpen: Int { state.withLock { $0.open } }
    var children: Int { state.withLock { $0.children } }
    var captures: Int { state.withLock { $0.captures } }
    var offsetReads: Int { state.withLock { $0.offsets } }
    var clockReads: Int { state.withLock { $0.clocks } }
    /// Every `bsdtar` child that was made, in order.
    var archivers: [ChildProcess] { state.withLock { $0.archivers } }

    func didOpen() {
        state.withLock {
            $0.open += 1
            $0.opened += 1
            $0.peak = max($0.peak, $0.open)
        }
    }

    func didClose() {
        let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.open -= 1
            guard state.open == 0 else { return [] }
            defer { state.settled = [] }
            return state.settled
        }
        for waiter in waiting { waiter.resume() }
    }

    /// Returns once every descriptor that was opened is closed again; a leak never returns.
    func settled() async {
        await withCheckedContinuation { continuation in
            let closed = state.withLock { state -> Bool in
                guard state.open > 0 else { return true }
                state.settled.append(continuation)
                return false
            }
            if closed { continuation.resume() }
        }
    }

    func didArchive(_ child: ChildProcess) { state.withLock { $0.archivers.append(child) } }
    func didSpawn() { state.withLock { $0.children += 1 } }
    func didCapture() { state.withLock { $0.captures += 1 } }
    func didReadOffset() { state.withLock { $0.offsets += 1 } }
    func didReadClock() { state.withLock { $0.clocks += 1 } }
}

/// Scratch folders, a stand-in `tailscale`, a clock and an add-on context of a suite's own.
@MainActor
final class TailnetWorld {
    @MainActor
    final class Feedback {
        private(set) var shown: [String] = []
        private let changes = AsyncStream<Void>.makeStream()

        func say(_ text: String) {
            shown.append(text)
            changes.continuation.yield()
        }

        /// Returns once `text` was said.
        func said(_ text: String) async {
            if shown.contains(text) { return }
            for await _ in changes.stream where shown.contains(text) { return }
        }
    }

    nonisolated static let device = "mac-1"

    let scratch: ScratchDirectory
    let scratchDefaults: ScratchDefaults
    let store: TinykastSwitchStore
    let context: TinykastContext
    let feedback = Feedback()
    let clock = TailnetTestClock()
    let pill = TailnetRecordingPill()
    let calls = TailnetCalls()
    var selection: [URL] = []
    var clipboard: [URL] = []
    /// Runs after planning and before the first file is opened; nil picks the first device.
    var pick: TailnetModule.Pick?
    /// The receive side a suite built; nil uses `idleReceive`.
    var receive: TailnetReceiveSystem?
    private(set) var offered: [[TailnetPeer]] = []

    init(_ label: String, services: TinykastServices = TinykastServices(), enabled: Bool = true) throws {
        scratch = try ScratchDirectory(label)
        scratchDefaults = try ScratchDefaults(label)
        store = TinykastSwitchStore(defaults: scratchDefaults.defaults, switches: TailnetAddon.switches)
        var replies = TinykastFeedback()
        replies.message = { [feedback] text, _ in feedback.say(text) }
        context = TinykastContext(
            switchStore: store, values: TinykastValueStore(defaults: scratchDefaults.defaults), feedback: replies,
            services: services, hub: .unavailable, now: { Date(timeIntervalSince1970: 0) }, onTapsChanged: {},
            onCommandsChanged: {})
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        if enabled { store.set(TailnetModule.sendSwitchID, on: true) }
    }

    var bin: URL { scratch.url.appending(path: "bin", directoryHint: .isDirectory) }
    var files: URL { scratch.url.appending(path: "files", directoryHint: .isDirectory) }

    /// Only the scratch `bin`, so a suite never runs the Tailscale the machine happens to have.
    var tools: DownloadToolLookup { DownloadToolLookup(directories: [bin], home: scratch.url, environment: [:]) }

    /// The real files, descriptors and children; the clock, the selection and the counts are the suite's.
    var system: TailnetSystem {
        var system = TailnetSystem.live(tools: tools)
        let live = system
        system.capture = { [calls] cli, arguments in
            calls.didCapture()
            return try await live.capture(cli, arguments)
        }
        system.child = { [calls] cli, arguments, standardInput in
            calls.didSpawn()
            return live.child(cli, arguments, standardInput)
        }
        system.archiver = { [calls] arguments, standardOutput in
            let child = live.archiver(arguments, standardOutput)
            calls.didArchive(child)
            return child
        }
        system.pipe = { [calls] in
            guard let pipe = live.pipe() else { return nil }
            calls.didOpen()
            calls.didOpen()
            return pipe
        }
        system.open = { [calls] path in
            guard let file = live.open(path) else { return nil }
            calls.didOpen()
            return file
        }
        system.close = { [calls] descriptor in
            calls.didClose()
            live.close(descriptor)
        }
        system.pause = { [clock] in try await clock.pause() }
        system.offset = { [calls] descriptor in
            calls.didReadOffset()
            return live.offset(descriptor)
        }
        system.uptime = { [clock, calls] in
            calls.didReadClock()
            return clock.now
        }
        system.selection = { [weak self] in await self?.selection ?? [] }
        system.clipboardFiles = { [weak self] in self?.clipboard ?? [] }
        system.chooseFiles = { [] }
        system.openAutomationSettings = {}
        return system
    }

    /// A receive side that finds no Tailscale, for suites that only send.
    var idleReceive: TailnetReceiveSystem {
        TailnetReceiveSystem.live(
            tools: tools.withOwnChildren(), socket: bin.appending(path: "none").path, curl: bin.appending(path: "curl"),
            pgrep: bin.appending(path: "pgrep"), root: scratch.url.appending(path: "state", directoryHint: .isDirectory),
            downloads: scratch.url.appending(path: "received", directoryHint: .isDirectory))
    }

    func module(system: TailnetSystem? = nil) -> TailnetModule {
        TailnetModule(
            context: context, system: system ?? self.system, receive: receive ?? idleReceive, pill: pill
        ) { [weak self] peers, count in
            guard let self else { return nil }
            offered.append(peers)
            if let pick { return await pick(peers, count) }
            return peers.first
        }
    }

    /// An executable shell script named `tailscale` in the scratch `bin`; `$dir` is that folder.
    func cli(_ script: String) throws {
        let url = bin.appending(path: "tailscale")
        try Data(("#!/bin/sh\ndir=$(/usr/bin/dirname \"$0\")\n" + script + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// A stand-in that answers `status --json` from `status.json` and runs `send` for `file cp`.
    func cli(send: String) throws {
        try cli("""
            case "$1" in
            status) /bin/cat "$dir/status.json" ;;
            file)
            name=${3#--name=}
            echo "$3|$4|$5" >> "$dir/calls"
            \(send)
            ;;
            esac
            """)
    }

    func status(_ data: Data, as name: String = "status.json") throws {
        try data.write(to: bin.appending(path: name))
    }

    @discardableResult
    func file(_ name: String, _ data: Data = Data("hello".utf8)) throws -> URL {
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let url = files.appending(path: name)
        try data.write(to: url)
        return url
    }

    /// A FIFO the stand-in stops at with `read _ < "$dir/<name>"`.
    func gate(_ name: String) throws -> URL {
        let url = bin.appending(path: name)
        try #require(mkfifo(url.path, 0o600) == 0)
        return url
    }

    func text(_ name: String) -> String {
        (try? String(contentsOf: bin.appending(path: name), encoding: .utf8)) ?? ""
    }

    func pid(_ name: String) throws -> pid_t {
        try #require(pid_t(text(name).trimmingCharacters(in: .whitespacesAndNewlines)))
    }
}

enum TailnetTestSupport {
    static let ownUser = 7

    /// One node of a status answer; documentation addresses and example names only.
    static func node(
        _ name: String, id: String? = nil, os: String = "macOS", user: Int = ownUser, target: Int = 1,
        addresses: [String] = ["192.0.2.10", "2001:db8::10"], direct: Bool = true, tags: [String]? = nil,
        sharee: Bool? = nil, hostName: String? = nil
    ) -> [String: Any] {
        var node: [String: Any] = [
            "ID": id ?? "n-" + name, "HostName": hostName ?? name, "DNSName": name.isEmpty ? "" : name + ".tailnet.example.",
            "OS": os, "UserID": user, "TailscaleIPs": addresses, "Online": target == 1,
            "CurAddr": direct ? "198.51.100.7:41641" : "", "Relay": "fra", "TaildropTarget": target
        ]
        if let tags { node["Tags"] = tags }
        if let sharee { node["ShareeNode"] = sharee }
        return node
    }

    static func status(backend: String = "Running", peers: [[String: Any]]) throws -> Data {
        var map: [String: Any] = [:]
        for (index, peer) in peers.enumerated() { map["nodekey:\(index)"] = peer }
        return try JSONSerialization.data(withJSONObject: [
            "BackendState": backend,
            "Self": node("this-mac", target: 0),
            "Peer": map,
            "User": [:] as [String: Any]
        ])
    }

    /// One eligible device named `mac-1`.
    static func oneDevice() throws -> Data { try status(peers: [node(TailnetWorld.device)]) }

    /// Returns the write end once the stand-in waits at `gate`; closing it lets the stand-in go on.
    static func reach(_ gate: URL) async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: open(gate.path, O_WRONLY)) }
        }
    }

    static func bytes(_ count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    }
}
