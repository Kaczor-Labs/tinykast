import Foundation

/// The switches the capture add-on declares; each id is a persisted key, frozen once shipped.
enum CaptureSwitch {
    static let screenshots = "capture.screenshots"
    static let scrolling = "capture.scrolling"
    static let text = "capture.text"
    static let codes = "capture.codes"
    static let pins = "capture.pins"
    static let recording = "capture.recording"
    static let colorPicker = "capture.colorPicker"

    /// The switches whose features end in a still picture, and so share the screenshot controller.
    static let stills = [screenshots, scrolling, text, codes, pins]
}

/// The tools of the one selection surface, in digit-key order.
enum CaptureTool: String, CaseIterable, Sendable {
    case screenshot, recording, text, color, scrolling, code

    var number: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }

    var switchID: String {
        switch self {
        case .screenshot: CaptureSwitch.screenshots
        case .scrolling: CaptureSwitch.scrolling
        case .text: CaptureSwitch.text
        case .code: CaptureSwitch.codes
        case .recording: CaptureSwitch.recording
        case .color: CaptureSwitch.colorPicker
        }
    }

    /// Ends in a still picture, so it waits out the capture delay and a capture being written.
    var takesStill: Bool { self != .recording && self != .color }

    /// Answers with one pixel instead of an area, a window or a display.
    var picksPixel: Bool { self == .color }

    /// Only a dragged area can be stitched, so a click or Return picks nothing.
    var needsArea: Bool { self == .scrolling }

    static func numbered(_ number: Int, among tools: [CaptureTool]) -> CaptureTool? {
        guard allCases.indices.contains(number - 1), tools.contains(allCases[number - 1]) else { return nil }
        return allCases[number - 1]
    }
}

/// One capture surface at a time, whichever tool asked: a second command meanwhile is refused.
struct CaptureSession: Equatable, Sendable {
    private(set) var owner: UUID?

    var isActive: Bool { owner != nil }

    /// Nil while another capture holds the screen.
    mutating func begin() -> UUID? {
        guard owner == nil else { return nil }
        let id = UUID()
        owner = id
        return id
    }

    /// A stale holder ends nothing, so a late callback cannot free a newer capture's session.
    mutating func end(_ id: UUID) {
        if owner == id { owner = nil }
    }

    mutating func reset() { owner = nil }
}

/// The seconds a capture or a recording waits before it starts.
enum CaptureCountdown {
    static let delays = [0, 3, 5, 10]
    /// The ring drains a little faster than the second, so each number lands on an empty ring.
    static let ringSeconds = 0.92

    static func delay(stored: String?, fallback: Int) -> Int {
        stored.flatMap(Int.init).flatMap { delays.contains($0) ? $0 : nil } ?? fallback
    }

    /// The numbers shown, one a second, ending at 1.
    static func ticks(_ delay: Int) -> [Int] { delay > 0 ? Array((1...delay).reversed()) : [] }
}

/// Every capture surface the add-on can put on screen; idle means the set is empty.
enum CaptureSurface: String, CaseIterable, Sendable {
    case toast, countdown, recordingPill, scrollingPill, preview, pin, selection, regionGuide, dialog, copiedCard
    case clickRing, editor, trimmer
}

/// Which surfaces are up, so "nothing left behind" is a fact a suite can read.
struct CaptureSurfaceLedger: Equatable, Sendable {
    private(set) var open: [CaptureSurface: Int] = [:]

    var isIdle: Bool { open.isEmpty }

    func isOpen(_ surface: CaptureSurface) -> Bool { open[surface] != nil }

    mutating func opened(_ surface: CaptureSurface) { open[surface, default: 0] += 1 }

    mutating func closed(_ surface: CaptureSurface) {
        guard let count = open[surface] else { return }
        open[surface] = count > 1 ? count - 1 : nil
    }
}
