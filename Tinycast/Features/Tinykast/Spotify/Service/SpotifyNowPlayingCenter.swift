import Foundation
import MediaPlayer

/// The system's Now Playing surface: what Control Center shows, and where the media keys land.
@MainActor
protocol SpotifyNowPlayingSurface: AnyObject {
    /// Nil takes the app off the surface.
    func show(_ info: SpotifyNowPlaying?)
    func register(_ handler: @escaping @MainActor (SpotifyRemoteCommand) -> Bool)
    func unregister()
}

/// Puts the player on the system surface while it has something to show, and takes it off otherwise,
/// so an idle or switched-off player holds no registration with the system.
@MainActor
final class SpotifyNowPlayingCenter {
    private let surface: any SpotifyNowPlayingSurface
    private var shown: SpotifyNowPlaying?
    private var isRegistered = false

    init(surface: any SpotifyNowPlayingSurface) {
        self.surface = surface
    }

    func update(_ info: SpotifyNowPlaying?, handler: @escaping @MainActor (SpotifyRemoteCommand) -> Bool) {
        guard info != shown else { return }
        shown = info
        if info != nil, !isRegistered {
            isRegistered = true
            surface.register(handler)
        }
        surface.show(info)
        if info == nil { release() }
    }

    func clear() {
        guard shown != nil || isRegistered else { return }
        shown = nil
        surface.show(nil)
        release()
    }

    private func release() {
        guard isRegistered else { return }
        isRegistered = false
        surface.unregister()
    }
}

@MainActor
final class SystemNowPlayingSurface: SpotifyNowPlayingSurface {
    private var targets: [(command: MPRemoteCommand, target: Any)] = []

    func show(_ info: SpotifyNowPlaying?) {
        let center = MPNowPlayingInfoCenter.default()
        guard let info else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var values: [String: Any] = [
            MPMediaItemPropertyTitle: info.title, MPMediaItemPropertyArtist: info.artist,
            MPMediaItemPropertyAlbumTitle: info.album, MPNowPlayingInfoPropertyElapsedPlaybackTime: info.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: info.rate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if let duration = info.duration { values[MPMediaItemPropertyPlaybackDuration] = duration }
        center.nowPlayingInfo = values
        center.playbackState = info.isPlaying ? .playing : .paused
    }

    func register(_ handler: @escaping @MainActor (SpotifyRemoteCommand) -> Bool) {
        let center = MPRemoteCommandCenter.shared()
        add(center.playCommand, handler) { _ in .play }
        add(center.pauseCommand, handler) { _ in .pause }
        add(center.togglePlayPauseCommand, handler) { _ in .toggle }
        add(center.nextTrackCommand, handler) { _ in .next }
        add(center.previousTrackCommand, handler) { _ in .previous }
        add(center.changePlaybackPositionCommand, handler) {
            ($0 as? MPChangePlaybackPositionCommandEvent).map { .seek($0.positionTime) }
        }
    }

    func unregister() {
        for entry in targets { entry.command.removeTarget(entry.target) }
        targets = []
    }

    private func add(
        _ command: MPRemoteCommand, _ handler: @escaping @MainActor (SpotifyRemoteCommand) -> Bool,
        _ request: @escaping @Sendable (MPRemoteCommandEvent) -> SpotifyRemoteCommand?
    ) {
        targets.append((command, command.addTarget(handler: Self.target(handler, request))))
    }

    nonisolated private static func target(
        _ handler: @escaping @MainActor (SpotifyRemoteCommand) -> Bool,
        _ request: @escaping @Sendable (MPRemoteCommandEvent) -> SpotifyRemoteCommand?
    ) -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { answer(request($0), handler) }
    }

    /// Queued when off the main thread: waiting for it here could deadlock against a teardown.
    nonisolated static func answer(
        _ request: SpotifyRemoteCommand?, _ handler: @escaping @MainActor (SpotifyRemoteCommand) -> Bool
    ) -> MPRemoteCommandHandlerStatus {
        guard let request else { return .commandFailed }
        guard Thread.isMainThread else {
            Task { @MainActor in _ = handler(request) }
            return .success
        }
        return MainActor.assumeIsolated { handler(request) } ? .success : .commandFailed
    }
}
