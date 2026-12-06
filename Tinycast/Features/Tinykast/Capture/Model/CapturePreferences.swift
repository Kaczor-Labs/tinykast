import CoreGraphics
import Foundation

/// The add-on's preferences, kept as strings beside its switches and parsed in one place.
struct CapturePreferences {
    enum Key {
        static let destination = "capture.screenshot.destination"
        static let folder = "capture.screenshot.folder"
        static let editAfterCapture = "capture.screenshot.editAfterCapture"
        static let preview = "capture.screenshot.preview"
        static let previewSeconds = "capture.screenshot.previewSeconds"
        static let previewCorner = "capture.screenshot.previewCorner"
        static let delay = "capture.screenshot.delay"
        static let pointer = "capture.screenshot.pointer"
        static let loupe = "capture.screenshot.loupe"
        static let loupeZoom = "capture.screenshot.loupeZoom"
        static let lastRegion = "capture.screenshot.lastRegion"
        static let autoScroll = "capture.scrolling.auto"
        static let screenAccessRequested = "capture.screenAccessRequested"
        static let colorFormat = "capture.color.format"
        static let bareHex = "capture.color.bareHex"
        static let recentColors = "capture.color.recent"
    }

    let read: (String) -> String?

    func flag(_ key: String, default fallback: Bool = false) -> Bool {
        read(key).map { $0 == "1" } ?? fallback
    }

    var destination: ScreenshotDestination {
        read(Key.destination).flatMap(ScreenshotDestination.init(rawValue:)) ?? .clipboard
    }
    var folder: String? { read(Key.folder).flatMap { $0.isEmpty ? nil : $0 } }
    var editAfterCapture: Bool { flag(Key.editAfterCapture) }
    var showsPreview: Bool { flag(Key.preview, default: true) }
    /// Zero keeps the preview up until it is dismissed.
    var previewSeconds: Int {
        read(Key.previewSeconds).flatMap(Int.init).flatMap { CapturePreview.dwells.contains($0) ? $0 : nil } ?? 3
    }
    var previewCorner: CapturePreviewPlacement.Corner {
        read(Key.previewCorner).flatMap(CapturePreviewPlacement.Corner.init(rawValue:)) ?? .bottomRight
    }
    var delay: Int { CaptureCountdown.delay(stored: read(Key.delay), fallback: 0) }
    var includesPointer: Bool { flag(Key.pointer) }
    var startsWithLoupe: Bool { flag(Key.loupe) }
    var loupeZoom: Int {
        read(Key.loupeZoom).flatMap(Int.init).flatMap { CaptureLoupe.zoomSteps.contains($0) ? $0 : nil }
            ?? CaptureLoupe.standardZoom
    }
    var autoScrolls: Bool { flag(Key.autoScroll) }
    var colorFormat: ColorPickerFormat { ColorPickerFormat(stored: read(Key.colorFormat)) }
    var bareHex: Bool { flag(Key.bareHex) }

    var lastRegion: CGRect? { read(Key.lastRegion).flatMap(Self.rect) }

    static func string(_ rect: CGRect) -> String {
        [rect.minX, rect.minY, rect.width, rect.height].map { String(Double($0)) }.joined(separator: ",")
    }

    static func rect(_ stored: String) -> CGRect? {
        let parts = stored.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4, parts.allSatisfy(\.isFinite), parts[2] > 0, parts[3] > 0 else { return nil }
        return CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    }
}
