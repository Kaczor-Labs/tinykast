import CoreGraphics
import Foundation

/// What the selection surface is opened with.
struct CaptureSelectionSetup: Sendable {
    let frozen: [ScreenshotFrozenDisplay]
    let selection: CaptureSelection
    let format: ColorPickerFormat
    let bareHex: Bool
    /// Told each new loupe zoom, so the next capture starts where this one was left.
    var zoomChanged: @MainActor @Sendable (Int) -> Void = { _ in }
}

/// The Mac side of screenshots and selection, injected so a suite fakes it; `.live` is in `+Live`.
struct ScreenshotSystem: Sendable {
    let hasAccess: @MainActor @Sendable () -> Bool
    /// Raises macOS's one prompt; true only when access is already there.
    let requestAccess: @MainActor @Sendable () -> Bool
    /// Every display, or only the one holding the point, captured in one pass without `exclusion`.
    let freeze: @MainActor @Sendable (_ under: CGPoint?, _ exclusion: ScreenshotExclusion, _ pointer: Bool) async throws
        -> [ScreenshotFrozenDisplay]
    let windows: @MainActor @Sendable () -> [ScreenshotWindow]
    /// Each window's own picture at its chooser frame, taken first; a failed one is left out.
    let freezeWindows: @MainActor @Sendable ([ScreenshotWindow]) async throws -> [UInt32: CGImage]
    /// A live picture of one area, without the app's own capture surfaces.
    let captureArea: @MainActor @Sendable (CGRect, ScreenshotExclusion) async throws -> CGImage
    let cursor: @MainActor @Sendable () -> CGPoint
    let warpCursor: @MainActor @Sendable (CGPoint) -> Void
    let clipboardChangeCount: @MainActor @Sendable () -> Int
    /// The picture as PNG, with its saved file beside it when one exists.
    let writeClipboard: @MainActor @Sendable (Data, URL?) -> Bool
    let writeText: @MainActor @Sendable (String) -> Bool
    let recognizeText: @Sendable (CGImage) async throws -> [ScreenTextLine]
    let detectCodes: @Sendable (CGImage) async throws -> [String]
    let openScreenRecordingSettings: @MainActor @Sendable () -> Void
    let desktop: @Sendable () throws -> URL
    /// The system save panel for Save As; nil when it is cancelled.
    let chooseSaveFile: @MainActor @Sendable (_ suggestedName: String) -> URL?
    /// Shows the selection surface; `copyColor` runs for C, and closing the surface answers nil.
    let select: @MainActor @Sendable (
        CaptureSelectionSetup, _ copyColor: @escaping @MainActor (CGPoint) -> String?,
        @escaping @MainActor (CaptureSelection.Outcome?, _ fromChooser: Bool) -> Void
    ) -> @MainActor () -> Void
    /// Opens the editor on a capture and its pixels per point; it answers per way out.
    let edit: @MainActor @Sendable (CGImage, CGFloat, @escaping @MainActor (CaptureEditorOutcome) -> Void)
        -> @MainActor () -> Void
    /// The system colour sampler, for a Mac that has not granted Screen Recording.
    let sampleColor: @MainActor @Sendable (@escaping @MainActor @Sendable (ColorValue?) -> Void) -> Void
    let reveal: @MainActor @Sendable (URL) -> Void
    let open: @MainActor @Sendable (URL) -> Void
    let trash: @Sendable (URL) -> Void
    /// Scrolls whatever is under the point down by a number of pixels; needs Accessibility.
    let scroll: @MainActor @Sendable (_ at: CGPoint, _ pixels: Int) -> Void
}
