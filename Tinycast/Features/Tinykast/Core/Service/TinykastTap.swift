import AppKit
import CoreGraphics

enum TinykastTapVerdict: Sendable {
    case pass
    case swallow
}

/// What an observing tap receives on the main actor, copied out of the CGEvent on the tap thread.
struct TinykastTapEvent: Sendable {
    let type: CGEventType
    let flags: CGEventFlags
    let keyCode: Int64
    let isRepeat: Bool
    let timestamp: CGEventTimestamp
    let mediaKey: TinykastMediaKey?

    init(type: CGEventType, event: CGEvent) {
        self.type = type
        flags = event.flags
        keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        timestamp = event.timestamp
        mediaKey = Self.mediaKey(type: type, event: event)
    }

    /// `data1` has no CGEventField, so NSEvent is the only public reader of a media key.
    static func mediaKey(type: CGEventType, event: CGEvent) -> TinykastMediaKey? {
        guard type.rawValue == TinykastMediaKey.eventType, let ns = NSEvent(cgEvent: event) else { return nil }
        return TinykastMediaKey(subtype: Int(ns.subtype.rawValue), data1: ns.data1)
    }
}

/// One subscription to the shared tap, owned by a switch: it lives only while that switch is on.
struct TinykastTap: Sendable {
    /// Runs on the tap thread: never wait for the main actor, retain the event, or block.
    typealias Synchronous = @Sendable (CGEventType, CGEvent) -> TinykastTapVerdict
    typealias Observer = @MainActor @Sendable (TinykastTapEvent) -> Void

    enum Handler: Sendable {
        case synchronous(Synchronous)
        case observe(Observer)
    }

    let switchID: String
    let mask: CGEventMask
    var skipsSynthetic = true
    let handler: Handler
    /// Events were lost: the tap was disabled and came back, or it ended (reread `isTapLive`).
    var reset: (@MainActor @Sendable () -> Void)?
}
