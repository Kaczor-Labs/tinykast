import Foundation

/// Why a module stops: its last switch went off, or the app quits after `prepareForTermination`.
enum TinykastStopReason: Sendable, Equatable {
    case disabled
    case terminating
}

/// An add-on's running half: everything it starts, it stops.
@MainActor
protocol TinykastModule: AnyObject {
    func start()
    func stop(reason: TinykastStopReason)
    /// A switch changed while the module runs, after the host applied it; any add-on's switch.
    func switchesChanged()
    /// Takes a link or file its add-on claimed with an enabled switch; false says nothing took it.
    func open(_ url: URL) -> Bool
    /// True when the module raised a window of its own instead of the palette.
    func focusExisting() -> Bool
    /// Awaited before the app quits; it may save, and it can no longer stop the quit.
    func prepareForTermination() async
}

extension TinykastModule {
    func switchesChanged() {}
    func open(_ url: URL) -> Bool { false }
    func focusExisting() -> Bool { false }
    func prepareForTermination() async {}
}
