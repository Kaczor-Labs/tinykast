import Foundation

/// What the selection surface hands back: the one seam every capture tool reads.
enum ScreenshotRequest: Equatable, Sendable {
    // Quartz global points have their origin at the primary display's top left.
    case rect(CGRect)
    case window(UInt32)
    case display(UInt32)

    enum Failure: Error {
        case permissionDenied, invalidRect, targetUnavailable, encodingFailed, clipboardFailed, nothingToEdit, noText,
            noCode, recognitionFailed
    }

    /// A click: the window under it, nothing on a window without a still, else its display.
    static func click(
        at point: CGPoint, windows frontToBack: [ScreenshotWindow], stills: Set<UInt32>, display: UInt32
    ) -> ScreenshotRequest? {
        guard let window = ScreenshotExclusion.window(at: point, in: frontToBack) else { return .display(display) }
        return stills.contains(window.id) ? .window(window.id) : nil
    }

    static func isValid(rect: CGRect) -> Bool {
        [rect.origin.x, rect.origin.y, rect.width, rect.height].allSatisfy(\.isFinite)
            && rect.width > 0 && rect.height > 0
    }

    static func failureMessage(_ error: any Error) -> String {
        let failure = error as NSError
        // A folder deleted after it was chosen fails as "no such file", not as a write error.
        if failure.domain == NSCocoaErrorDomain
            && (failure.code == CocoaError.fileNoSuchFile.rawValue || (512..<1024).contains(failure.code)) {
            return String(localized: "Could not save the screenshot.", table: "Tinykast")
        }
        return switch error as? Failure {
        case .permissionDenied:
            String(localized: "Screen Recording access is required.", table: "Tinykast")
        case .clipboardFailed: String(localized: "Could not copy to clipboard.", table: "Tinykast")
        case .noText: String(localized: "No text found in the selected area.", table: "Tinykast")
        case .noCode: String(localized: "No code found in the selected area.", table: "Tinykast")
        case .recognitionFailed:
            String(localized: "Could not read text from the selection.", table: "Tinykast")
        case .invalidRect, .targetUnavailable:
            String(localized: "Capture area is unavailable.", table: "Tinykast")
        case .nothingToEdit: String(localized: "No screenshot to edit yet.", table: "Tinykast")
        case .encodingFailed, nil: String(localized: "Could not capture the screen.", table: "Tinykast")
        }
    }
}

enum ScreenshotDestination: String, CaseIterable, Sendable {
    case clipboard, file, both
}

/// macOS's own naming, so these sort beside the system's screenshots.
enum ScreenshotFileName {
    static func name(date: Date, timeZone: TimeZone, collision: Int = 0) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stem = "Screenshot \(formatter.string(from: date))"
        return collision == 0 ? "\(stem).png" : "\(stem) (\(collision)).png"
    }
}
