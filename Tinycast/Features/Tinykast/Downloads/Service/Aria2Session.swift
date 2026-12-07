import Darwin
import Foundation
import Synchronization

/// One aria2c child answering JSON-RPC on a loopback port only it may own.
final class Aria2Session: TorrentSession {
    private let child: ChildProcess
    private let running: Task<Void, Never>
    private let exited: Locked<Bool>
    private let endpoint: URL
    private let secret: String
    private let http: URLSession
    private let proxy: PublicWebProxy

    private init(
        child: ChildProcess, running: Task<Void, Never>, exited: Locked<Bool>, port: Int, secret: String,
        proxy: PublicWebProxy
    ) {
        self.child = child
        self.proxy = proxy
        self.running = running
        self.exited = exited
        endpoint = URL(string: "http://127.0.0.1:\(port)/jsonrpc")!
        self.secret = secret
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 10
        http = URLSession(configuration: configuration)
    }

    /// Starts aria2c and returns once the listener on its port is proven to be that child.
    @concurrent
    static func start(
        tools: ToolLocator, downloads: URL, state: URL, extra: [String],
        resolve: @escaping PublicWebProxy.Resolve = PublicWebProxy.anyPort
    ) async throws -> Aria2Session {
        guard let executable = await tools.resolve(.aria2c) else { throw TorrentEngineMissing() }
        let port = try freePort()
        var generator = SystemRandomNumberGenerator()
        let secret = (0..<4).map { _ in String(format: "%016llx", generator.next() as UInt64) }.joined()
        let proxy = try PublicWebProxy(resolve: resolve)
        let arguments: Aria2Arguments
        do {
            arguments = Aria2Arguments(port: port, secret: secret, stateDirectory: state, downloads: downloads,
                                       parent: getpid(), proxy: try await proxy.startHTTP(), extra: extra)
            try writeSecret(arguments)
        } catch {
            proxy.stop()
            throw error
        }
        let child = ChildProcess(executable: executable, arguments: arguments.arguments,
                                 environment: Aria2Arguments.environment(tools.environment(running: executable)),
                                 reaper: tools.children)
        let exited = Locked(false)
        let marker = Aria2Arguments.listeningLine(port: port)
        let (ready, signal) = AsyncStream<Bool>.makeStream()
        let running = Task.detached {
            _ = try? await child.run { if $0.contains(marker) { signal.yield(true) } }
            exited.withLock { $0 = true }
            signal.yield(false)
            signal.finish()
        }
        let session = Aria2Session(
            child: child, running: running, exited: exited, port: port, secret: secret, proxy: proxy)
        do {
            try await session.waitUntilReady(port: port, tools: tools, ready: ready)
        } catch {
            await session.stop()
            throw error
        }
        return session
    }

    /// A folder and file only the user can read, tightened even when an earlier run left them looser.
    static func writeSecret(_ arguments: Aria2Arguments) throws {
        let state = arguments.stateDirectory
        try PrivateStorage.directory(state)
        guard FileManager.default.createFile(
            atPath: arguments.configuration.path, contents: Data(arguments.configurationText.utf8),
            attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: arguments.configuration.path)
    }

    var isAlive: Bool { !exited.value }

    func add(_ source: TorrentSource, options: [String: String]) async throws -> String {
        switch source {
        case .magnet(let link): try await call("aria2.addUri", [[link], options])
        case .torrent(let data): try await call("aria2.addTorrent", [data.base64EncodedString(), [String](), options])
        }
    }

    func status(_ gid: String) async throws -> TorrentStatus {
        try await call("aria2.tellStatus", [gid, [
            "status", "completedLength", "totalLength", "downloadSpeed", "connections", "numSeeders", "seeder",
            "errorMessage", "followedBy", "files", "bittorrent",
        ]])
    }

    func remove(_ gid: String) async {
        let _: String? = try? await call("aria2.forceRemove", [gid])
        let _: String? = try? await call("aria2.removeDownloadResult", [gid])
    }

    /// Interrupt so aria2c saves its DHT state, then terminate; a cancelled caller skips the grace.
    func stop() async {
        defer { proxy.stop() }
        guard !Task.isCancelled, let pid = child.pid else {
            child.cancel()
            return await running.value
        }
        kill(pid, SIGINT)
        let grace = Task { [child] in
            guard (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            child.cancel()
        }
        await running.value
        grace.cancel()
    }

    /// Waits for aria2c's own word that it listens, then checks the listener is that child and no other.
    private func waitUntilReady(port: Int, tools: ToolLocator, ready: AsyncStream<Bool>) async throws {
        let deadline = Task { [child] in
            guard (try? await Task.sleep(for: .seconds(10))) != nil else { return }
            child.cancel()
        }
        defer { deadline.cancel() }
        var signals = ready.makeAsyncIterator()
        let listening = await signals.next() == true
        try Task.checkCancellation()
        guard listening, let pid = child.pid, try await Self.listeners(on: port, tools: tools) == [pid] else {
            throw Aria2Failure(message: String(localized: "aria2c could not start.", table: "Tinykast"))
        }
        let _: Aria2Version = try await call("aria2.getVersion", [])
    }

    /// The pids `lsof` names as listening on the loopback port; anything but our child means stop.
    private static func listeners(on port: Int, tools: ToolLocator) async throws -> Set<pid_t> {
        let result = try await ChildProcess(
            executable: URL(filePath: "/usr/sbin/lsof"),
            arguments: ["-nP", "-a", "-iTCP@127.0.0.1:\(port)", "-sTCP:LISTEN", "-Fp"],
            environment: tools.environment, limits: .init(deadline: .seconds(10))).run()
        let lines = result.output.split(separator: "\n")
        return Set(lines.compactMap { line -> pid_t? in line.hasPrefix("p") ? pid_t(String(line.dropFirst())) : nil })
    }

    private static func freePort() throws -> Int {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { throw POSIXError(.EIO) }
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, length) == 0 && getsockname(socket, $0, &length) == 0
            }
        }
        guard bound else { throw POSIXError(.EADDRNOTAVAIL) }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    private func call<Value: Decodable>(_ method: String, _ params: [Any]) async throws -> Value {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": "tinykast", "method": method, "params": ["token:" + secret] + params,
        ])
        let (data, _) = try await http.data(for: request)
        let reply = try JSONDecoder().decode(Aria2Reply<Value>.self, from: data)
        if let error = reply.error { throw Aria2Failure(message: error.message) }
        guard let result = reply.result else { throw Aria2Failure(message: method) }
        return result
    }
}

private struct Aria2Version: Decodable { let version: String }

private struct Aria2Reply<Value: Decodable>: Decodable {
    struct Failure: Decodable { let message: String }
    let result: Value?
    let error: Failure?
}
