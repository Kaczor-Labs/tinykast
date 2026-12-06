import Foundation
import Network
import Synchronization

/// A SOCKS5 or `CONNECT` proxy, off the main actor: `queue` alone touches what follows `refused`.
nonisolated final class PublicWebProxy: @unchecked Sendable {
    /// The addresses a host may be reached at, or a throw; the proxy connects to nothing else.
    typealias Resolve = @Sendable (_ host: String, _ port: UInt16) async throws -> [String]

    /// A torrent engine's rule: a public address on any port, as a tracker listens where it likes.
    static let anyPort: Resolve = { try await PublicWebAddress.resolve($0, port: $1, anyPort: true) }

    enum Dialect {
        case socks5, connect

        var accepted: [UInt8] {
            switch self {
            case .socks5: [5, 0, 0, 1, 0, 0, 0, 0, 0, 0]
            case .connect: Array("HTTP/1.1 200 Connection established\r\n\r\n".utf8)
            }
        }

        func refused(asPrivate: Bool) -> [UInt8] {
            switch self {
            case .socks5: [5, asPrivate ? 2 : 1, 0, 1, 0, 0, 0, 0, 0, 0]
            case .connect:
                Array("HTTP/1.1 \(asPrivate ? "403 Forbidden" : "502 Bad Gateway")\r\nContent-Length: 0\r\n\r\n".utf8)
            }
        }
    }

    var refusal: PublicWebAddress.Refusal? { refused.withLock { $0 } }
    private let queue = DispatchQueue(label: "tinykast.downloads.web-proxy")
    private let refused = Mutex<PublicWebAddress.Refusal?>(nil)
    private let listener: NWListener
    private let resolve: Resolve
    private let username = UUID().uuidString
    private let password = UUID().uuidString + UUID().uuidString
    private var tunnels: [UUID: Tunnel] = [:]
    /// An engine's proxy lives for days, so its budget is per tunnel; a page's is one in all.
    private static let tunnelBytes = 16 * 1_024 * 1_024
    private var remainingBytes = 200 * 1_024 * 1_024
    private var startContinuation: CheckedContinuation<NWEndpoint.Port, any Error>?
    private var dialect = Dialect.socks5
    private var stopped = false

    init(resolve: @escaping Resolve = { try await PublicWebAddress.resolve($0, port: $1) }) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.resolve = resolve
    }

    func start() async throws -> ProxyConfiguration {
        let port = try await listen(.socks5)
        var configuration = ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: port))
        configuration.allowFailover = false
        configuration.matchDomains = [""]
        configuration.excludedDomains = []
        configuration.applyCredential(username: username, password: password)
        return configuration
    }

    /// For aria2c, which speaks no SOCKS: it tunnels each request, a redirect's too, with `CONNECT`.
    func startHTTP() async throws -> Aria2Arguments.Proxy {
        Aria2Arguments.Proxy(port: Int(try await listen(.connect).rawValue), username: username, password: password)
    }

    private func listen(_ dialect: Dialect) async throws -> NWEndpoint.Port {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard !stopped else { return continuation.resume(throwing: CancellationError()) }
                self.dialect = dialect
                startContinuation = continuation
                listener.stateUpdateHandler = { [weak self] in self?.listenerChanged($0) }
                listener.newConnectionHandler = { [weak self] in self?.accept($0) }
                listener.start(queue: queue)
            }
        }
    }

    func stop() {
        queue.async { [self] in shutDown() }
    }

    private func shutDown() {
        guard !stopped else { return }
        stopped = true
        listener.cancel()
        startContinuation?.resume(throwing: CancellationError())
        startContinuation = nil
        let active = Array(tunnels.values)
        tunnels.removeAll()
        for tunnel in active { tunnel.close() }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            guard let port = listener.port, !stopped else { return }
            startContinuation?.resume(returning: port)
            startContinuation = nil
        case .failed(let error):
            startContinuation?.resume(throwing: error)
            startContinuation = nil
            shutDown()
        default: break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped, tunnels.count < 32, remainingBytes > 0 else { connection.cancel(); return }
        let id = UUID()
        var own = Self.tunnelBytes
        let tunnel = Tunnel(
            queue: queue, connection: connection, dialect: dialect, username: username, password: password,
            resolve: resolve,
            consume: { [weak self, dialect] count in
                guard let self, !stopped else { return false }
                guard dialect == .socks5 else {
                    own -= count
                    return own >= 0
                }
                guard count <= remainingBytes else { return false }
                remainingBytes -= count
                return true
            },
            refused: { [weak self] refusal in self?.refused.withLock { $0 = refusal } },
            finished: { [weak self] in self?.tunnels[id] = nil })
        tunnels[id] = tunnel
        tunnel.start()
    }

    /// One client connection, from its first greeting to its last relayed byte, on the proxy's queue.
    nonisolated private final class Tunnel: @unchecked Sendable {
        private let queue: DispatchQueue
        private let client: NWConnection
        private let dialect: Dialect
        private var upstream: NWConnection?
        private let username: [UInt8]
        private let password: [UInt8]
        private let resolve: Resolve
        private let consume: (Int) -> Bool
        private let refused: (PublicWebAddress.Refusal) -> Void
        private let finished: () -> Void
        private var resolving: Task<Void, Never>?
        private var deadline: DispatchWorkItem?
        private var closed = false

        init(queue: DispatchQueue, connection: NWConnection, dialect: Dialect, username: String, password: String,
             resolve: @escaping Resolve, consume: @escaping (Int) -> Bool,
             refused: @escaping (PublicWebAddress.Refusal) -> Void, finished: @escaping () -> Void) {
            self.queue = queue
            client = connection
            self.dialect = dialect
            self.username = Array(username.utf8)
            self.password = Array(password.utf8)
            self.resolve = resolve
            self.consume = consume
            self.refused = refused
            self.finished = finished
        }

        func start() {
            client.start(queue: queue)
            let deadline = DispatchWorkItem { [weak self] in self?.close() }
            self.deadline = deadline
            queue.asyncAfter(deadline: .now() + .seconds(60), execute: deadline)
            if dialect == .socks5 { greet() } else { tunnel(Data()) }
        }

        func close() {
            guard !closed else { return }
            closed = true
            resolving?.cancel()
            deadline?.cancel()
            upstream?.stateUpdateHandler = nil
            client.cancel()
            upstream?.cancel()
            finished()
        }

        private func read(_ count: Int, then next: @escaping @Sendable ([UInt8]) -> Void) {
            guard !closed, count > 0 else { return close() }
            client.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, _, error in
                guard let self, !closed else { return }
                guard error == nil, let data, data.count == count else { return close() }
                next(Array(data))
            }
        }

        private func send(_ bytes: [UInt8], then next: @escaping @Sendable () -> Void) {
            client.send(content: Data(bytes), completion: .contentProcessed { [weak self] error in
                guard let self, !closed else { return }
                if error == nil { next() } else { close() }
            })
        }

        private func greet() {
            read(2) { [self] greeting in
                guard greeting[0] == 5 else { return close() }
                read(Int(greeting[1])) { [self] methods in
                    guard methods.contains(2) else { return close() }
                    send([5, 2]) { [self] in authenticate() }
                }
            }
        }

        /// A `CONNECT` client waits for the reply, so a byte after its head is not one of ours.
        private func tunnel(_ buffered: Data) {
            client.receive(minimumIncompleteLength: 1, maximumLength: 8_192 - buffered.count) { [weak self] data, _, _, error in
                guard let self, !closed else { return }
                guard error == nil, let data, !data.isEmpty else { return close() }
                let head = buffered + data
                guard let end = head.firstRange(of: Data("\r\n\r\n".utf8)) else {
                    return head.count < 8_192 ? tunnel(head) : close()
                }
                guard end.upperBound == head.endIndex else { return close() }
                let lines = String(decoding: head[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let request = lines[0].split(separator: " ")
                let secret = "Basic " + Data(username + [UInt8(ascii: ":")] + password).base64EncodedString()
                let authorized = lines.dropFirst().contains { line in
                    let field = line.split(separator: ":", maxSplits: 1)
                    return field.count == 2 && field[0].lowercased() == "proxy-authorization"
                        && field[1].trimmingCharacters(in: .whitespaces) == secret
                }
                guard request.count == 3, request[0] == "CONNECT", authorized,
                      let colon = request[1].lastIndex(of: ":"),
                      let port = UInt16(request[1][request[1].index(after: colon)...]) else { return close() }
                resolve(String(request[1][..<colon]), port: port)
            }
        }

        private func authenticate() {
            read(2) { [self] header in
                guard header[0] == 1 else { return close() }
                read(Int(header[1])) { [self] user in
                    read(1) { [self] length in
                        read(Int(length[0])) { [self] secret in
                            guard user == username, secret == password else { return close() }
                            send([1, 0]) { [self] in request() }
                        }
                    }
                }
            }
        }

        private func request() {
            read(4) { [self] header in
                guard header[0] == 5, header[1] == 1, header[2] == 0 else { return close() }
                destination(header[3]) { [self] host in
                    read(2) { [self] port in resolve(host, port: UInt16(port[0]) * 256 + UInt16(port[1])) }
                }
            }
        }

        private func destination(_ type: UInt8, then next: @escaping @Sendable (String) -> Void) {
            switch type {
            case 1:
                read(4) { next($0.map(String.init).joined(separator: ".")) }
            case 3:
                read(1) { [self] length in
                    read(Int(length[0])) { [self] bytes in
                        guard let host = String(bytes: bytes, encoding: .utf8) else { return close() }
                        next(host)
                    }
                }
            case 4:
                read(16) { bytes in
                    next(stride(from: 0, to: 16, by: 2).map {
                        String(UInt16(bytes[$0]) * 256 + UInt16(bytes[$0 + 1]), radix: 16)
                    }.joined(separator: ":"))
                }
            default: close()
            }
        }

        private func resolve(_ host: String, port: UInt16) {
            resolving = Task { [weak self, resolve, queue] in
                let answer: Result<[String], any Error>
                do {
                    answer = .success(try await resolve(host, port))
                } catch {
                    answer = .failure(error)
                }
                queue.async { [weak self] in self?.resolved(answer, port: port) }
            }
        }

        private func resolved(_ answer: Result<[String], any Error>, port: UInt16) {
            guard !closed else { return }
            switch answer {
            case .success(let addresses):
                guard let port = NWEndpoint.Port(rawValue: port) else { return refuse(URLError(.badURL)) }
                connect(addresses[...], port: port, lastError: URLError(.cannotConnectToHost))
            case .failure(let error):
                refuse(error)
            }
        }

        private func connect(_ addresses: ArraySlice<String>, port: NWEndpoint.Port, lastError: any Error) {
            guard let address = addresses.first else { return refuse(lastError) }
            let parameters = NWParameters.tcp
            parameters.preferNoProxies = true
            let connection = NWConnection(host: NWEndpoint.Host(address), port: port, using: parameters)
            upstream = connection
            connection.stateUpdateHandler = { [weak self] state in
                guard let self, !closed, upstream === connection else { return }
                switch state {
                case .ready:
                    connection.stateUpdateHandler = nil
                    send(dialect.accepted) { [self] in
                        relay(from: client, to: connection)
                        relay(from: connection, to: client)
                    }
                case .failed(let error), .waiting(let error):
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    connect(addresses.dropFirst(), port: port, lastError: error)
                default: break
                }
            }
            connection.start(queue: queue)
        }

        /// Without a SOCKS failure reply, WebKit retries the closed socket until its 60 s timeout.
        private func refuse(_ error: any Error) {
            let refusal = error as? PublicWebAddress.Refusal
            if let refusal { refused(refusal) }
            let reply = Data(dialect.refused(asPrivate: refusal != nil))
            client.send(content: reply, completion: .contentProcessed { [weak self] _ in self?.close() })
        }

        private func relay(from source: NWConnection, to destination: NWConnection) {
            guard !closed else { return }
            source.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
                guard let self, !closed else { return }
                guard let data, !data.isEmpty, consume(data.count) else { return close() }
                destination.send(content: data, completion: .contentProcessed { [weak self] sendError in
                    guard let self else { return }
                    if complete || error != nil || sendError != nil { close() } else { relay(from: source, to: destination) }
                })
            }
        }
    }
}
