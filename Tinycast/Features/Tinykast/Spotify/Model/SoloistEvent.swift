import Foundation

/// One JSON text frame from Soloist's WebSocket; only `type` is in every event.
struct SoloistEvent: Decodable, Sendable, Equatable {
    struct Identity: Decodable, Sendable, Equatable {
        let name: String?
    }

    /// A parent or creator: named, never walked further, so the envelope cannot nest without end.
    struct Related: Decodable, Sendable, Equatable {
        struct Decorations: Decodable, Sendable, Equatable {
            let identity: Identity?
        }

        struct Link: Decodable, Sendable, Equatable {
            let entity: Related?
        }

        let uri: String?
        let decorations: Decorations?

        var name: String { decorations?.identity?.name ?? "" }
    }

    struct Entity: Decodable, Sendable, Equatable {
        struct Playback: Decodable, Sendable, Equatable {
            let durationMS: Double?

            enum CodingKeys: String, CodingKey {
                case durationMS = "duration_ms"
            }
        }

        struct Decorations: Decodable, Sendable, Equatable {
            let identity: Identity?
            let parent: Related.Link?
            let creators: [Related.Link]?
            let playback: Playback?
        }

        let uri: String?
        let decorations: Decorations?
    }

    struct Position: Decodable, Sendable, Equatable {
        let positionMS: Double
        let timestampMS: Double
        let speed: Double?

        enum CodingKeys: String, CodingKey {
            case positionMS = "position_ms"
            case timestampMS = "timestamp_ms"
            case speed
        }
    }

    /// A frame larger than this is dropped unread; a full snapshot is a few kilobytes.
    static let maximumBytes = 1_048_576

    let type: String
    var isLoggedIn: Bool?
    var isActive: Bool?
    var deviceName: String?
    var status: String?
    var item: Entity?
    var position: Position?
    var volume: Double?
    var message: String?

    enum CodingKeys: String, CodingKey {
        case type, status, item, position, volume, message
        case isLoggedIn = "logged_in"
        case isActive = "is_active"
        case deviceName = "device_name"
    }

    /// Nil for anything that is not one well-formed event.
    static func decode(_ text: String) -> SoloistEvent? {
        guard text.utf8.count <= maximumBytes else { return nil }
        return try? JSONDecoder().decode(SoloistEvent.self, from: Data(text.utf8))
    }
}
