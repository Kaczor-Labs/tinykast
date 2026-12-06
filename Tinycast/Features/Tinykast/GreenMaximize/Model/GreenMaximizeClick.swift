import Foundation

enum GreenMaximizeClick {
    /// The top-left corner of every window, where traffic lights sit; the tap looks no further.
    struct PointerGate: Sendable {
        var zones: [CGRect] = []
        var zone: Int?

        mutating func moved(to point: CGPoint) -> Bool {
            let next = zones.firstIndex { $0.contains(point) }
            guard next != zone else { return false }
            zone = next
            return true
        }

        @discardableResult
        mutating func replace(zones: [CGRect], at point: CGPoint) -> Bool {
            self.zones = zones
            return moved(to: point)
        }

        static func zone(bounds: CGRect, layer: Int) -> CGRect? {
            guard layer == 0, !bounds.isEmpty else { return nil }
            return bounds.intersection(CGRect(origin: bounds.origin, size: CGSize(width: 100, height: 40)))
        }
    }

    static func target<T>(pointer: T?, frontmost: T?, hit: (T) -> Bool) -> T? {
        if let pointer, hit(pointer) { return pointer }
        if let frontmost, hit(frontmost) { return frontmost }
        return nil
    }

    enum Event { case down, up, move, drag }

    /// A consumed press owns its drag and release, even after maximizing moved the button.
    struct Session: Sendable {
        var pressed = false

        mutating func decide(_ event: Event, hit: Bool) -> (swallow: Bool, maximize: Bool) {
            switch event {
            case .up:
                let owned = pressed
                pressed = false
                return (owned, false)
            case .drag: return (pressed, false)
            case .move: return (hit, false)
            case .down:
                pressed = hit
                return (hit, hit)
            }
        }
    }

    static let snapshotLifetime: TimeInterval = 2

    static func intercept(
        point: CGPoint, rect: CGRect?, age: TimeInterval, option: Bool, bundleID: String?, exclusions: Set<String>
    ) -> Bool {
        guard !option, age >= 0, age < snapshotLifetime, let rect, !rect.isEmpty, let bundleID,
            !exclusions.contains(bundleID)
        else { return false }
        return rect.contains(point)
    }

    static func exclusions(_ text: String) -> Set<String> {
        Set(text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }
}
