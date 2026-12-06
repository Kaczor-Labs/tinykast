import Foundation

/// An add-on's running half: everything it starts, it stops.
@MainActor
protocol TinykastModule: AnyObject {
    func start()
    func stop()
}
