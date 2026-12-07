import Foundation

/// App services an add-on borrows through its context; inert where no app runs, as in a suite.
@MainActor
struct TinykastServices {
    /// Drains clipboard history first, so a real copy reaches it before an add-on writes the board.
    var prepareClipboardWrite: @MainActor () -> Void = {}
    /// The add-on's own write landed at this change count, so history never records it.
    var didWriteClipboard: @MainActor (_ changeCount: Int) -> Void = { _ in }
    /// Takes a command's shortcut off the keyboard until the returned closure puts it back.
    var releaseShortcut: @MainActor (_ entryID: String) -> @MainActor () -> Void = { _ in {} }
    /// Speech to text through the user's own Dictation model; throws `TinykastTranscribeError`.
    var transcribe: @MainActor @Sendable (URL) async throws -> String = { _ in
        throw TinykastTranscribeError.unavailable
    }
    /// The gap the app's window commands keep, read when asked so a change in Settings counts at once.
    var windowGap: @MainActor () -> CGFloat = { 0 }
    /// The pills above the message pill; nil where no app draws, as in a suite.
    var hud: TinykastHUDStack?
    var makeWindow: (@MainActor (_ title: String, _ size: CGSize, _ autosaveName: String) -> AppWindowController)?
}
