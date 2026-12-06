import Foundation

/// The system side of the image paste, injected so a suite can fake it; `.live` is in `+Live`.
struct PasteImageSystem: Sendable {
    /// Finder's pid while it is the front app, else nil.
    let frontFinder: @MainActor @Sendable () -> Int32?
    let commandCharacter: @MainActor @Sendable (Int) -> String?
    /// Main actor only: the shared pasteboard's type cache is not safe to read from the tap thread.
    let clipboardTypes: @MainActor @Sendable () -> [String]
    let clipboardImage: @MainActor @Sendable () -> PasteImageClip?
    /// Nil when the focus cannot be read.
    let focus: @Sendable () async -> PasteImageFocus?
    /// Converts to PNG and writes it where Finder would paste, off the main actor; nil once saved.
    let save: @Sendable (PasteImageClip, Date) async -> PasteImageFailure?
    /// Posts ⌘V back to whatever holds the keys, tagged so no tap of ours takes it again.
    let replay: @MainActor @Sendable (_ keyCode: Int) -> Void
    let openAutomationSettings: @MainActor @Sendable () -> Void
}
