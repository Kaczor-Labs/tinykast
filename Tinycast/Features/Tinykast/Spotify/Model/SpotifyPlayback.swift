import Foundation

/// What Soloist is doing, rebuilt from its events; the default value is a player nobody is logged in to.
struct SpotifyPlayback: Equatable, Sendable {
    enum Status: String, Sendable {
        case idle, playing, paused, buffering
    }

    struct Item: Equatable, Sendable {
        let uri: String
        let title: String
        let artists: [String]
        let album: String
        /// Zero when Soloist does not know it.
        let durationMS: Double
    }

    /// A position that was true at `timestampMS` and advances with `speed`.
    struct Anchor: Equatable, Sendable {
        var positionMS: Double = 0
        var timestampMS: Double = 0
        var speed: Double = 0
    }

    var isLoggedIn = false
    var isActive = false
    var deviceName = ""
    var status = Status.idle
    var item: Item?
    var anchor = Anchor()
    /// 0 to 100.
    var volume = 0

    var isPlaying: Bool { status == .playing || status == .buffering }

    /// True when Soloist just logged in, so the caller asks it for the full state.
    @discardableResult
    mutating func apply(_ event: SoloistEvent, nowMS: Double) -> Bool {
        switch event.type {
        case "auth_state":
            guard event.isLoggedIn == true else {
                self = SpotifyPlayback()
                return false
            }
            let isFirst = !isLoggedIn
            isLoggedIn = true
            isActive = event.isActive ?? isActive
            deviceName = event.deviceName ?? deviceName
            return isFirst
        case "playback_state":
            isLoggedIn = true
            status = Self.status(event.status)
            item = Self.item(event.item)
            isActive = event.isActive ?? isActive
            setVolume(event.volume)
            setAnchor(event.position)
        case "track_changed": item = Self.item(event.item)
        case "playback_changed": setStatus(Self.status(event.status), nowMS: nowMS)
        case "volume_changed": setVolume(event.volume)
        case "position_sync": setAnchor(event.position)
        case "device_changed":
            isActive = event.isActive ?? isActive
            deviceName = event.deviceName ?? deviceName
        default: break
        }
        return false
    }

    /// The position now, inside the track.
    func positionMS(at nowMS: Double) -> Double {
        let moved = anchor.positionMS + max(0, nowMS - anchor.timestampMS) * anchor.speed
        let end = item.map(\.durationMS).flatMap { $0 > 0 ? $0 : nil } ?? .greatestFiniteMagnitude
        return min(max(0, moved), end)
    }

    /// Soloist may sync the position later; until then it must not run on while paused, nor stand still.
    private mutating func setStatus(_ new: Status, nowMS: Double) {
        status = new
        let speed: Double? = isPlaying ? (anchor.speed == 0 ? 1 : nil) : 0
        guard let speed else { return }
        anchor = Anchor(positionMS: positionMS(at: nowMS), timestampMS: nowMS, speed: speed)
    }

    private mutating func setVolume(_ value: Double?) {
        guard let value, value.isFinite else { return }
        volume = Int(min(max(0, value), 100).rounded())
    }

    private mutating func setAnchor(_ position: SoloistEvent.Position?) {
        guard let position, position.positionMS.isFinite, position.timestampMS.isFinite else { return }
        let speed = position.speed.flatMap { $0.isFinite ? $0 : nil } ?? 0
        anchor = Anchor(
            positionMS: position.positionMS, timestampMS: position.timestampMS, speed: min(max(0, speed), 8))
    }

    private static func status(_ value: String?) -> Status { value.flatMap(Status.init(rawValue:)) ?? .idle }

    private static func item(_ entity: SoloistEvent.Entity?) -> Item? {
        guard let entity, let uri = entity.uri, !uri.isEmpty else { return nil }
        let decorations = entity.decorations
        let duration = decorations?.playback?.durationMS ?? 0
        return Item(
            uri: uri, title: decorations?.identity?.name ?? "",
            artists: (decorations?.creators ?? []).compactMap { $0.entity?.name }.filter { !$0.isEmpty },
            album: decorations?.parent?.entity?.name ?? "", durationMS: duration.isFinite ? max(0, duration) : 0)
    }
}

/// What the system's Now Playing surface shows; nil while there is nothing to show.
struct SpotifyNowPlaying: Equatable, Sendable {
    let title: String
    let artist: String
    let album: String
    /// Seconds; nil when Soloist does not know it.
    let duration: TimeInterval?
    let elapsed: TimeInterval
    let rate: Double
    let isPlaying: Bool
}

extension SpotifyNowPlaying {
    init?(_ playback: SpotifyPlayback, nowMS: Double) {
        guard playback.isLoggedIn, let item = playback.item else { return nil }
        self.init(
            title: item.title, artist: item.artists.joined(separator: ", "), album: item.album,
            duration: item.durationMS > 0 ? item.durationMS / 1000 : nil,
            elapsed: playback.positionMS(at: nowMS) / 1000, rate: playback.isPlaying ? playback.anchor.speed : 0,
            isPlaying: playback.isPlaying)
    }
}

/// A press on a media key or in Control Center, as the add-on hears it.
enum SpotifyRemoteCommand: Equatable, Sendable {
    case play, pause, toggle, next, previous
    case seek(TimeInterval)
}
