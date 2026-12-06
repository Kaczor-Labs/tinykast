import CoreGraphics
import Foundation

/// A running capture; `stop` finishes its file, and a capture that ends on its own reports once.
@MainActor
protocol RecordingCapture: AnyObject {
    /// The microphone was asked for and would not start, so the file has no narration.
    var droppedMicrophone: Bool { get }
    func stop() async throws
    /// Frames and sound taken while paused are dropped, and the file closes up over the gap.
    func setPaused(_ paused: Bool)
    /// Rebuilds the stream's filter, so a HUD that appeared mid-recording stays out of the picture.
    func exclude(_ windows: Set<UInt32>) async
}

/// The Mac side of Screen Recording, injected so a suite fakes it; `.live` is in `+Live`.
struct RecordingSystem: Sendable {
    /// Asks once when not yet decided; false leaves the recording without a microphone.
    let microphoneAccess: @MainActor @Sendable () async -> Bool
    let displayUnderCursor: @MainActor @Sendable () -> UInt32?
    /// Writes to `file` until stopped; `ended` runs if the capture stops itself (a window closed).
    let start: @MainActor @Sendable (
        RecordingTarget, RecordingOptions, _ file: URL, _ excluded: Set<UInt32>,
        _ ended: @escaping @MainActor (any Error) -> Void
    ) async throws -> any RecordingCapture
    /// Runs `tick` about once a second until the returned closure cancels it.
    let everySecond: @MainActor @Sendable (_ tick: @escaping @MainActor () -> Void) -> @MainActor () -> Void
    /// This run's own folder, where unfinished clips live.
    let workFolder: @Sendable () throws -> URL
    /// The work folders of runs that ended, never one a running copy still writes to.
    let abandonedWorkFolders: @Sendable () -> [URL]
    let desktop: @Sendable () throws -> URL
    /// Holds off idle sleep until the returned closure runs.
    let keepAwake: @MainActor @Sendable () -> @MainActor () -> Void
    /// Space left where clips are written.
    let freeBytes: @Sendable () async -> Int64
    let duration: @Sendable (URL) async throws -> TimeInterval
    /// Whether the clip can be cut without re-encoding into the given container.
    let passthroughWorks: @Sendable (URL, RecordingOptions.Container) async -> Bool
    let export: @Sendable (_ source: URL, RecordingTrim, RecordingExport, _ to: URL) async throws -> Void
    /// True when the GIF stopped at its frame limit before the clip's end.
    let exportGIF: @Sendable (_ source: URL, RecordingTrim, RecordingGIFPlan, _ to: URL) async throws -> Bool
    /// The clip's first frame, for the preview.
    let poster: @Sendable (URL) async -> CGImage?
    /// Shows the trimmer; the returned closure closes it without an answer.
    let trim: @MainActor @Sendable (
        _ clip: URL, TimeInterval, @escaping @MainActor (RecordingTrimmerAnswer) -> Void
    ) -> @MainActor () -> Void
    let writeClipboard: @MainActor @Sendable (URL) -> Bool
    let reveal: @MainActor @Sendable (URL) -> Void
    let trash: @Sendable (URL) -> Void
    /// Reports each click's place in Cocoa global points until the returned closure runs.
    let watchClicks: @MainActor @Sendable (@escaping @MainActor (CGPoint) -> Void) -> @MainActor () -> Void
    /// The app's own windows that no frame may show, as they stand now.
    let excludedWindows: @MainActor @Sendable () -> Set<UInt32>
}
