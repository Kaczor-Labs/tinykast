import AppKit
import Darwin
import Foundation
import Network
import Synchronization
import Testing

@testable import Tinycast

/// Scratch folders, a preferences domain and an add-on context of a suite's own.
@MainActor
final class DownloadsWorld {
    /// What the add-on said and asked, and a way to wait for either.
    @MainActor
    final class Feedback {
        private(set) var shown: [String] = []
        private(set) var tones: [DialogTone] = []
        private(set) var confirms: [String] = []
        var answer = true
        private let changes = AsyncStream<Void>.makeStream()

        func say(_ text: String, _ tone: DialogTone) {
            shown.append(text)
            tones.append(tone)
            changes.continuation.yield()
        }

        func ask(_ title: String) -> Bool {
            confirms.append(title)
            changes.continuation.yield()
            return answer
        }

        /// Returns once `text` was said `times` times.
        func said(_ text: String, times: Int = 1) async {
            if shown.count(where: { $0 == text }) >= times { return }
            for await _ in changes.stream where shown.count(where: { $0 == text }) >= times { return }
        }

        func asked(_ title: String) async {
            if confirms.contains(title) { return }
            for await _ in changes.stream where confirms.contains(title) { return }
        }
    }

    @MainActor
    final class Clock {
        var now = Date(timeIntervalSince1970: 1_700_000_000)
    }

    /// Stands in for the Trash: the file goes, and the suite sees which one.
    final class Trashed: Sendable {
        private let taken = Mutex<[String]>([])

        var names: [String] { taken.withLock { $0 } }

        func take(_ url: URL) throws {
            try FileManager.default.removeItem(at: url)
            taken.withLock { $0.append(url.lastPathComponent) }
        }
    }

    let scratch: ScratchDirectory
    let scratchDefaults: ScratchDefaults
    let store: TinykastSwitchStore
    let context: TinykastContext
    let replies: TinykastFeedback
    let feedback = Feedback()
    let clock = Clock()
    let trashed = Trashed()
    var clipboard = ""
    var copied: [String] = []
    var revealed: [[URL]] = []

    init(_ label: String = "downloads", services: TinykastServices = TinykastServices()) throws {
        scratch = try ScratchDirectory(label)
        scratchDefaults = try ScratchDefaults(label)
        store = TinykastSwitchStore(defaults: scratchDefaults.defaults, switches: DownloadsAddon.switches)
        var replies = TinykastFeedback()
        replies.message = { [feedback] in feedback.say($0, $1) }
        replies.confirm = { [feedback] title, _, _ in feedback.ask(title) }
        self.replies = replies
        context = TinykastContext(
            switchStore: store, values: TinykastValueStore(defaults: scratchDefaults.defaults), feedback: replies,
            services: services, hub: .unavailable, now: { [clock] in clock.now }, onTapsChanged: {},
            onCommandsChanged: {})
    }

    var defaults: UserDefaults { scratchDefaults.defaults }
    var downloads: URL { scratch.url.appending(path: "Downloads", directoryHint: .isDirectory) }
    var bin: URL { scratch.url.appending(path: "bin", directoryHint: .isDirectory) }

    /// Only the scratch `bin`, so a suite never runs a tool the machine happens to have.
    var tools: DownloadToolLookup { DownloadToolLookup(directories: [bin], home: scratch.url, environment: [:]) }

    /// The machine's own yt-dlp, ffmpeg and aria2c, with a scratch home for whatever they cache.
    var installedTools: DownloadToolLookup {
        DownloadToolLookup(home: scratch.url, environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"])
    }

    func environment(
        tools: DownloadToolLookup? = nil, torrents: TorrentManager.Environment? = nil,
        interfaces: [BondingInterface] = []
    ) -> DownloadsModule.Environment {
        DownloadsModule.Environment(
            downloads: { [downloads] in downloads }, queues: scratch.url.appending(path: "state"),
            tools: tools ?? self.tools, clipboard: { [unowned self] in clipboard },
            copy: { [unowned self] in copied.append($0) }, reveal: { [unowned self] in revealed.append($0) },
            torrents: torrents, interfaces: { interfaces }, trash: { [trashed] in try trashed.take($0) },
            work: scratch.url.appending(path: "work", directoryHint: .isDirectory))
    }

    func enable(_ ids: String...) {
        for id in ids { store.set(id, on: true) }
    }

    /// The module's queue once it has loaded.
    func queue(_ module: DownloadsModule, _ which: DownloadsPillModel.Queue = .downloads) async throws -> DownloadQueue {
        try #require(await DownloadsTestSupport.value { module.queue(which) })
    }

    /// An executable shell script named `name` in the scratch `bin`.
    @discardableResult
    func tool(_ name: String, _ script: String) throws -> URL {
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let url = bin.appending(path: name)
        try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
}

/// Records what the module would put on its pill, and lets a test wait for one.
@MainActor
final class RecordingPill: DownloadsPillPresenting {
    private(set) var shown: [DownloadsPillContent] = []
    private(set) var dismissals = 0
    private let stream = AsyncStream<DownloadsPillContent>.makeStream()

    var progress: [DownloadsPillModel.Progress] {
        shown.compactMap { if case .progress(let value) = $0 { value } else { nil } }
    }

    var results: [DownloadsPillModel.Result] {
        shown.compactMap { if case .result(let value) = $0 { value } else { nil } }
    }

    func show(_ content: DownloadsPillContent) {
        shown.append(content)
        stream.continuation.yield(content)
    }

    func dismiss() { dismissals += 1 }

    /// The next progress line not yet handed to a test that `matches`.
    func nextProgress(
        where matches: (DownloadsPillModel.Progress) -> Bool = { _ in true }
    ) async -> DownloadsPillModel.Progress? {
        for await content in stream.stream {
            if case .progress(let value) = content, matches(value) { return value }
        }
        return nil
    }

    /// The next result not yet handed to a test.
    func nextResult() async -> DownloadsPillModel.Result? {
        for await content in stream.stream {
            if case .result(let value) = content { return value }
        }
        return nil
    }
}

/// A runner that waits at a gate per source, so a test decides when each job ends.
struct GatedRunner: DownloadRunner {
    final class Gates: Sendable {
        private let open = Mutex<[String: AsyncStream<Void>.Continuation]>([:])
        private let order = Mutex<[String]>([])
        private let changes = AsyncStream<Void>.makeStream()

        /// The sources in the order their runs began.
        var started: [String] { order.withLock { $0 } }

        func wait(_ source: String) async {
            let gate = AsyncStream<Void>.makeStream()
            open.withLock { $0[source] = gate.continuation }
            order.withLock { $0.append(source) }
            changes.continuation.yield()
            for await _ in gate.stream {}
        }

        /// Returns once the run of `source` is waiting at its gate.
        func begun(_ source: String) async {
            if started.contains(source) { return }
            for await _ in changes.stream where started.contains(source) { return }
        }

        func release(_ source: String) { open.withLock { $0.removeValue(forKey: source) }?.finish() }
    }

    let kind: String
    let tools: [DownloadTool] = []
    let gates: Gates
    /// Reported in order before the gate, as a tool prints progress.
    var reports: [Double] = []
    var failing: Set<String> = []

    func run(_ job: DownloadJob, context: DownloadRunContext) async throws -> URL? {
        for fraction in reports { await context.report(DownloadProgress(fraction: fraction)) }
        await gates.wait(job.source)
        try Task.checkCancellation()
        if failing.contains(job.source) { throw MediaFailure(detail: "boom") }
        return try JobOutput.publish(Data(job.source.utf8), in: context.destination, stem: job.source, suffix: ".txt")
    }
}

enum DownloadsTestSupport {
    /// A private-range fixture for the address guard, built from octets so no literal one sits in the repository.
    static func ipv4(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> String { "\(a).\(b).\(c).\(d)" }

    /// True when Homebrew holds every named tool, which is what gates a suite that runs the real ones.
    static func installed(_ names: String...) -> Bool {
        names.allSatisfy { name in
            ["/opt/homebrew/bin", "/usr/local/bin"].contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(name)") }
        }
    }

    /// Returns once `pid` has exited; a process that outlives its test holds it until the time limit.
    static func exit(of pid: pid_t) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
            source.setEventHandler { source.cancel() }
            source.setCancelHandler { done.resume() }
            source.activate()
            if kill(pid, 0) == -1, errno == ESRCH { source.cancel() }
        }
    }

    /// The first value `read` gives that is not nil, re-read as the observed state changes.
    @MainActor
    static func value<Value: Sendable>(_ read: @escaping @MainActor @Sendable () -> Value?) async -> Value? {
        for await value in Observations({ read() }) {
            if let value { return value }
        }
        return nil
    }

    /// `pid command` of every process whose command line holds `marker`.
    static func processes(matching marker: String) async throws -> [String] {
        let result = try await ChildProcess(
            executable: URL(filePath: "/usr/bin/pgrep"), arguments: ["-fl", marker], environment: [:],
            limits: .init(deadline: .seconds(10))
        ).run()
        return result.output.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// A PDF with a real text layer: each page is its lines, drawn in Helvetica.
    static func pdf(pages: [[String]], title: String? = nil) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try #require(CGDataConsumer(data: data))
        let info = title.map { [kCGPDFContextTitle: $0] as CFDictionary }
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, info))
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for lines in pages {
            context.beginPDFPage(nil)
            for (index, text) in lines.enumerated() {
                let line = CTLineCreateWithAttributedString(NSAttributedString(
                    string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
                context.textPosition = CGPoint(x: 72, y: 700 - CGFloat(index) * 24)
                CTLineDraw(line, context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}

/// A loopback HTTP/1.1 server of a test's own: fixed bodies, byte ranges, and a body that never ends.
final class LocalHTTPServer: Sendable {
    struct Route: Sendable {
        var type: String
        var body = Data()
        /// Sends a kilobyte at a time, forever, so a client is still mid-download when the test cancels it.
        var trickles = false
        /// Answers 302 with this as its `Location`.
        var redirect: URL?
    }

    private let listener: NWListener
    private let routes: [String: Route]
    private let requests = Mutex<[String]>([])
    private let arrivals = AsyncStream<String>.makeStream()
    private static let queue = DispatchQueue(label: "tinykast.tests.http")

    private init(listener: NWListener, routes: [String: Route]) {
        self.listener = listener
        self.routes = routes
    }

    deinit { listener.cancel() }

    var port: UInt16 { listener.port?.rawValue ?? 0 }

    /// The method and path of every request so far.
    var seen: [String] { requests.withLock { $0 } }

    /// The same, as each arrives.
    var incoming: AsyncStream<String> { arrivals.stream }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    static func start(_ routes: [String: Route]) async throws -> LocalHTTPServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let server = LocalHTTPServer(listener: listener, routes: routes)
        let ready = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { ready.continuation.yield($0) }
        listener.newConnectionHandler = { [weak server] connection in
            connection.start(queue: queue)
            server?.read(connection, Data())
        }
        listener.start(queue: queue)
        for await state in ready.stream {
            if case .ready = state { break }
            if case .failed(let error) = state { throw error }
        }
        return server
    }

    private func read(_ connection: NWConnection, _ buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, isComplete, error in
            var buffered = buffered
            buffered.append(data ?? Data())
            guard let end = buffered.firstRange(of: Data("\r\n\r\n".utf8)) else {
                if isComplete || error != nil { return connection.cancel() }
                return read(connection, buffered)
            }
            answer(connection, String(decoding: buffered[..<end.lowerBound], as: UTF8.self))
        }
    }

    private func answer(_ connection: NWConnection, _ head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ").map(String.init) ?? []
        guard parts.count >= 2 else { return connection.cancel() }
        let path = parts[1].split(separator: "?").first.map(String.init) ?? parts[1]
        requests.withLock { $0.append("\(parts[0]) \(path)") }
        arrivals.continuation.yield("\(parts[0]) \(path)")
        guard let route = routes[path] else {
            return send(connection, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", Data())
        }
        if let redirect = route.redirect {
            let head = "HTTP/1.1 302 Found\r\nLocation: \(redirect.absoluteString)\r\nContent-Length: 0\r\n"
            return send(connection, head + "Connection: close\r\n\r\n", Data())
        }
        if route.trickles {
            let head = "HTTP/1.1 200 OK\r\nContent-Type: \(route.type)\r\nContent-Length: 1073741824\r\n"
                + "Connection: close\r\n\r\n"
            return connection.send(content: Data(head.utf8), completion: .contentProcessed { [self] _ in
                if parts[0] == "HEAD" { connection.cancel() } else { trickle(connection) }
            })
        }
        var body = route.body
        var status = "200 OK"
        var extra = "Accept-Ranges: bytes\r\n"
        let range = lines.first { $0.lowercased().hasPrefix("range: bytes=") }?.dropFirst("range: bytes=".count)
        if let range, let dash = range.firstIndex(of: "-"), let from = Int(range[..<dash]), from < body.count {
            let to = min(Int(range[range.index(after: dash)...]) ?? body.count - 1, body.count - 1)
            extra += "Content-Range: bytes \(from)-\(to)/\(body.count)\r\n"
            body = body.subdata(in: from..<(to + 1))
            status = "206 Partial Content"
        }
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(route.type)\r\nContent-Length: \(body.count)\r\n"
            + extra + "Connection: close\r\n\r\n"
        send(connection, head, parts[0] == "HEAD" ? Data() : body)
    }

    private func send(_ connection: NWConnection, _ head: String, _ body: Data) {
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func trickle(_ connection: NWConnection) {
        connection.send(content: Data(repeating: 0x41, count: 1024), completion: .contentProcessed { [self] error in
            guard error == nil else { return connection.cancel() }
            Self.queue.asyncAfter(deadline: .now() + .milliseconds(50)) { [self] in trickle(connection) }
        })
    }
}
