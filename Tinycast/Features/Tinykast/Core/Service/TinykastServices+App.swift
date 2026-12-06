import Foundation

extension TinykastServices {
    private static let hudSlotHeight: CGFloat = 52

    /// How far above the screen's edge a slot's pill sits; the message pill is at slot zero.
    static func hudInset(_ slot: TinykastHUDSlot) -> CGFloat {
        Theme.Size.hudEdgeOffset + hudSlotHeight * CGFloat(slot.rawValue)
    }

    init(core: AppCore) {
        let transcription = TinykastTranscription(core: core)
        self.init(
            prepareClipboardWrite: { [weak core] in core?.clipboardManager.prepareForTinycastPasteboardMutation() },
            didWriteClipboard: { [weak core] in
                core?.clipboardManager.synchronizeAfterTinycastPasteboardMutation(changeCount: $0)
            },
            releaseShortcut: { [weak core] entryID in
                guard let hotKeys = core?.hotKeys else { return {} }
                let action = HotKeyAction.tinykastCommand(entryID: entryID)
                guard let shortcut = hotKeys.binding(for: action)?.shortcut else { return {} }
                let center = hotKeys.tinykastRegistrar
                center.unregister(id: action.defaultsKey)
                return { [weak hotKeys] in
                    guard let hotKeys, hotKeys.binding(for: action)?.shortcut == shortcut else { return }
                    center.register(
                        id: action.defaultsKey, shortcut: shortcut,
                        onKeyDown: { [weak hotKeys] _ in hotKeys?.perform(action) }, onKeyUp: nil)
                }
            },
            transcribe: { try await transcription.transcribe($0) },
            makeHUD: { [weak core] dwell, slot in
                HUDPresenter(
                    anchor: .edgeInset(Self.hudInset(slot)), dwell: dwell,
                    screen: { core?.settings.openOnCursorScreen == true ? .underCursor : .primary })
            },
            makeWindow: { [weak core] title, size, autosaveName in
                AppWindowController(
                    title: title, contentSize: size, resizable: true, autosaveName: autosaveName,
                    activation: core?.activationPolicy, closesOnEscape: true)
            })
    }
}

/// Builds the Dictation bridge on first use, so an add-on that never transcribes never touches Dictation.
@MainActor
private final class TinykastTranscription {
    private weak var core: AppCore?
    private var runner: TinykastTranscriptionRunner?

    init(core: AppCore) { self.core = core }

    func transcribe(_ audio: URL) async throws -> String {
        guard let core else { throw TinykastTranscribeError.unavailable }
        let runner = runner ?? TinykastTranscriptionRunner(dictation: TinykastDictationBridge(core: core))
        self.runner = runner
        return try await runner.transcribe(audio)
    }
}
