import Foundation

/// One search hit the user can play.
struct SpotifySearchItem: Sendable, Equatable, Identifiable {
    enum Kind: String, Sendable {
        case track, album, playlist
    }

    let kind: Kind
    let uri: String
    let title: String
    /// The artists, or a playlist's owner.
    let subtitle: String
    /// A track's album and its zero-based place in it, so the album plays on after the track.
    var albumURI: String?
    var albumPosition: Int?

    var id: String { uri }

    var label: String { subtitle.isEmpty ? title : "\(title) — \(subtitle)" }
}

/// What to start: a context, optionally from a place inside it, or loose tracks.
struct SpotifyPlayTarget: Sendable, Equatable {
    var contextURI: String?
    var offsetPosition: Int?
    var offsetURI: String?
    var uris: [String] = []
}

extension SpotifyPlayTarget {
    init(_ item: SpotifySearchItem) {
        switch item.kind {
        case .album, .playlist: self.init(contextURI: item.uri)
        case .track:
            if let album = item.albumURI, let position = item.albumPosition {
                self.init(contextURI: album, offsetPosition: position, offsetURI: item.uri)
            } else {
                self.init(uris: [item.uri])
            }
        }
    }
}

enum SpotifyCatalogError: Error, Equatable, Sendable {
    /// No helper binary is bundled or configured.
    case helperMissing
    case notLoggedIn
    case notPremium
    case timedOut
    /// The helper wrote something that is not its protocol.
    case malformed
    /// The helper ended before it answered.
    case exited
    case refused(status: Int, message: String)

    init(status: Int, message: String) {
        switch status {
        case 401: self = .notLoggedIn
        case 403: self = .notPremium
        default: self = .refused(status: status, message: message)
        }
    }
}

/// Search, library and play-at-offset. The helper answers it today; a Web API client can answer the same calls.
@MainActor
protocol SpotifyCatalogClient: AnyObject {
    func isLoggedIn() async throws -> Bool
    /// `onPairing` gets the page to open and the code to confirm there; the call returns once approved.
    func logIn(onPairing: @escaping @MainActor (URL, String) -> Void) async throws
    func search(_ query: String, limit: Int) async throws -> [SpotifySearchItem]
    /// `deviceID` names the player; without one the active Connect device is used.
    func play(_ target: SpotifyPlayTarget, deviceID: String?) async throws
    func save(uri: String) async throws
    func stop()
}

/// One Web-API-shaped call: the shape both the helper and Spotify's own Web API take.
struct SpotifyWebRequest: Sendable, Equatable {
    let method: String
    let path: String
    var query: [String: String] = [:]
    var body: SpotifyJSON?
}

/// A JSON value, for the request bodies the Web API shape needs.
enum SpotifyJSON: Sendable, Equatable, Encodable {
    case string(String)
    case integer(Int)
    case array([SpotifyJSON])
    case object([String: SpotifyJSON])

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

enum SpotifyWebAPI {
    struct SearchPayload: Decodable, Sendable {
        struct Named: Decodable, Sendable {
            let name: String?
        }

        struct Owner: Decodable, Sendable {
            let displayName: String?

            enum CodingKeys: String, CodingKey {
                case displayName = "display_name"
            }
        }

        struct Album: Decodable, Sendable {
            let uri: String?
            let name: String?
            let artists: [Named]?
        }

        struct Track: Decodable, Sendable {
            let uri: String?
            let name: String?
            let artists: [Named]?
            let album: Album?
            let trackNumber: Int?
            let discNumber: Int?

            enum CodingKeys: String, CodingKey {
                case uri, name, artists, album
                case trackNumber = "track_number"
                case discNumber = "disc_number"
            }
        }

        struct Playlist: Decodable, Sendable {
            let uri: String?
            let name: String?
            let owner: Owner?
        }

        /// Spotify lists a removed item as `null`, so every element is optional.
        struct Page<Item: Decodable & Sendable>: Decodable, Sendable {
            let items: [Item?]?
        }

        let tracks: Page<Track>?
        let albums: Page<Album>?
        let playlists: Page<Playlist>?
    }

    static func search(_ query: String, limit: Int) -> SpotifyWebRequest {
        SpotifyWebRequest(
            method: "GET", path: "/search",
            query: [
                "q": query.trimmingCharacters(in: .whitespacesAndNewlines), "type": "track,album,playlist",
                "limit": String(min(max(1, limit), 20))
            ])
    }

    static func play(_ target: SpotifyPlayTarget, deviceID: String?) -> SpotifyWebRequest {
        var body: [String: SpotifyJSON] = [:]
        if let context = target.contextURI { body["context_uri"] = .string(context) }
        if !target.uris.isEmpty { body["uris"] = .array(target.uris.map(SpotifyJSON.string)) }
        var offset: [String: SpotifyJSON] = [:]
        if let position = target.offsetPosition { offset["position"] = .integer(max(0, position)) }
        if let uri = target.offsetURI { offset["uri"] = .string(uri) }
        if !offset.isEmpty { body["offset"] = .object(offset) }
        return SpotifyWebRequest(
            method: "PUT", path: "/me/player/play", query: deviceID.map { ["device_id": $0] } ?? [:],
            body: .object(body))
    }

    static func save(uri: String) -> SpotifyWebRequest {
        SpotifyWebRequest(method: "PUT", path: "/me/library", body: .object(["uris": .array([.string(uri)])]))
    }

    /// Tracks first, then albums, then playlists, each in Spotify's own order.
    static func items(from payload: SearchPayload) -> [SpotifySearchItem] {
        func names(_ artists: [SearchPayload.Named]?) -> String {
            (artists ?? []).compactMap(\.name).joined(separator: ", ")
        }
        let tracks = (payload.tracks?.items ?? []).compactMap { track -> SpotifySearchItem? in
            guard let track, let uri = track.uri, let name = track.name else { return nil }
            // A track number restarts on each disc, so only the first disc gives a place in the album.
            let position = track.discNumber == 1 ? track.trackNumber.map { $0 - 1 } : nil
            let album = position.flatMap { $0 >= 0 ? track.album?.uri : nil }
            return SpotifySearchItem(
                kind: .track, uri: uri, title: name, subtitle: names(track.artists), albumURI: album,
                albumPosition: album == nil ? nil : position)
        }
        let albums = (payload.albums?.items ?? []).compactMap { album -> SpotifySearchItem? in
            guard let album, let uri = album.uri, let name = album.name else { return nil }
            return SpotifySearchItem(kind: .album, uri: uri, title: name, subtitle: names(album.artists))
        }
        let playlists = (payload.playlists?.items ?? []).compactMap { playlist -> SpotifySearchItem? in
            guard let playlist, let uri = playlist.uri, let name = playlist.name else { return nil }
            return SpotifySearchItem(kind: .playlist, uri: uri, title: name, subtitle: playlist.owner?.displayName ?? "")
        }
        return tracks + albums + playlists
    }
}
