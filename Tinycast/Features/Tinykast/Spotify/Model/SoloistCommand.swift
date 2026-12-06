import Foundation

/// A command frame for Soloist's WebSocket.
enum SoloistCommand: Equatable, Sendable {
    case getState
    case play(uri: String?)
    case pause
    case skipNext
    case skipPrevious
    case seek(positionMS: Int)
    case setVolume(Int)

    var frame: String {
        var fields: [String: Any] = ["type": "command", "command": name]
        switch self {
        case .play(let uri?): fields["uri"] = uri
        case .seek(let positionMS): fields["position_ms"] = max(0, positionMS)
        case .setVolume(let volume): fields["volume"] = min(max(0, volume), 100)
        default: break
        }
        let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// Only a URI Soloist can start is sent to it: a kind it plays, and a plain base-62 id.
    static func isPlayable(_ uri: String) -> Bool {
        let parts = uri.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "spotify",
            ["track", "album", "playlist", "episode", "show", "artist"].contains(String(parts[1]))
        else { return false }
        let id = parts[2].utf8
        return (1...64).contains(id.count) && id.allSatisfy { UInt8(ascii: "0")...UInt8(ascii: "9") ~= $0 || isLetter($0) }
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        UInt8(ascii: "a")...UInt8(ascii: "z") ~= byte || UInt8(ascii: "A")...UInt8(ascii: "Z") ~= byte
    }

    private var name: String {
        switch self {
        case .getState: "get_state"
        case .play: "play"
        case .pause: "pause"
        case .skipNext: "skip_next"
        case .skipPrevious: "skip_prev"
        case .seek: "seek"
        case .setVolume: "set_volume"
        }
    }
}

/// Where Soloist listens, read from the runtime files it writes into its data directory.
enum SoloistEndpoint {
    static let host = "127.0.0.1"

    /// Soloist's WebSocket has no authentication, so only the IPv4 loopback is ever dialled.
    static func url(address: String, port: String) -> URL? {
        guard address.trimmingCharacters(in: .whitespacesAndNewlines) == host,
            let port = UInt16(port.trimmingCharacters(in: .whitespacesAndNewlines)), port != 0
        else { return nil }
        return URL(string: "ws://\(host):\(port)")
    }

    static func isLoopback(_ url: URL) -> Bool {
        url.scheme == "ws" && url.host(percentEncoded: false) == host && url.port != nil && url.user == nil
    }

    /// Written by each run of Soloist, so one found before a run starts belongs to an earlier run.
    static let runtimeFiles = ["ws.addr", "ws.port"]

    static func discover(in dataDirectory: URL, read: (URL) -> String?) -> URL? {
        guard let address = read(dataDirectory.appending(path: runtimeFiles[0])),
            let port = read(dataDirectory.appending(path: runtimeFiles[1]))
        else { return nil }
        return url(address: address, port: port)
    }

    /// The Connect device id Soloist keeps, which lets the session bridge address it directly.
    static func deviceID(in dataDirectory: URL, read: (URL) -> String?) -> String? {
        guard let id = read(dataDirectory.appending(path: ".device_id"))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        let isPlain = id.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_")
        }
        return (1...128).contains(id.count) && isPlain ? id : nil
    }
}
