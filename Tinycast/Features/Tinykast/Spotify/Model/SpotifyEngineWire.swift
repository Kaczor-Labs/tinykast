import Foundation

/// One request to the helper's `session` mode, which reads a JSON object per line.
enum SpotifyEngineCommand: Sendable, Equatable {
    case status
    case login
    case request(SpotifyWebRequest)
    case cancel(requestID: UInt64)

    private struct Line: Encodable {
        let id: UInt64
        let command: String
        var requestID: UInt64?
        var method: String?
        var path: String?
        var query: [String: String]?
        var body: SpotifyJSON?

        enum CodingKeys: String, CodingKey {
            case id, command, method, path, query, body
            case requestID = "request_id"
        }
    }

    /// The request as one newline-terminated line; JSON escapes any newline inside a value.
    func line(id: UInt64) throws -> Data {
        var line: Line
        switch self {
        case .status: line = Line(id: id, command: "status")
        case .login: line = Line(id: id, command: "login")
        case .cancel(let requestID): line = Line(id: id, command: "cancel_request", requestID: requestID)
        case .request(let request):
            line = Line(
                id: id, command: "request", method: request.method, path: request.path, query: request.query,
                body: request.body)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(line) + Data([UInt8(ascii: "\n")])
    }
}

/// The helper's answer to one request; `status` is HTTP-like.
struct SpotifyEngineResponse: Sendable, Equatable {
    let status: Int
    let error: String
    let line: Data

    private struct Envelope<Payload: Decodable>: Decodable {
        let data: Payload
    }

    func data<Payload: Decodable>(_ type: Payload.Type) throws -> Payload {
        try JSONDecoder().decode(Envelope<Payload>.self, from: line).data
    }
}

/// One line the helper wrote.
enum SpotifyEngineMessage: Sendable, Equatable {
    case response(id: UInt64, SpotifyEngineResponse)
    /// A login waits for the user to confirm `code` at `url`.
    case pairing(id: UInt64, url: String, code: String)

    private struct Header: Decodable {
        let type: String
        let id: UInt64
        let status: Int?
        let error: String?
        let url: String?
        let code: String?
    }

    /// Nil for a line that is not the helper's protocol.
    static func parse(_ line: Data) -> SpotifyEngineMessage? {
        guard let header = try? JSONDecoder().decode(Header.self, from: line) else { return nil }
        switch header.type {
        case "response":
            guard let status = header.status else { return nil }
            return .response(
                id: header.id, SpotifyEngineResponse(status: status, error: header.error ?? "", line: line))
        case "pairing":
            guard let url = header.url, let code = header.code else { return nil }
            return .pairing(id: header.id, url: url, code: code)
        default: return nil
        }
    }
}

/// Splits the helper's output into lines and refuses one that outgrows the limit.
struct SpotifyLineBuffer: Sendable {
    let limit: Int
    private var pending = Data()

    init(limit: Int) {
        self.limit = limit
    }

    /// The complete, non-empty lines `chunk` finishes, in order.
    mutating func append(_ chunk: Data) throws -> [Data] {
        pending.append(chunk)
        var lines: [Data] = []
        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
            let line = pending[pending.startIndex..<newline]
            guard line.count <= limit else { throw SpotifyCatalogError.malformed }
            if !line.isEmpty { lines.append(Data(line)) }
            pending = Data(pending[pending.index(after: newline)...])
        }
        guard pending.count <= limit else { throw SpotifyCatalogError.malformed }
        return lines
    }
}

/// What the main app tells the Settings pane about the player, kept beside the add-on's switches.
struct SpotifyStatus: Codable, Sendable, Equatable {
    enum Phase: String, Codable, Sendable {
        case needsKey, helperMissing, starting, needsPairing, ready, expired, failed
    }

    var phase: Phase
    var version: String?
    var daysLeft: Int?

    init(phase: Phase, version: String? = nil, daysLeft: Int? = nil) {
        self.phase = phase
        self.version = version
        self.daysLeft = daysLeft
    }

    init?(stored: String) {
        guard let status = try? JSONDecoder().decode(SpotifyStatus.self, from: Data(stored.utf8)) else { return nil }
        self = status
    }

    var stored: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
