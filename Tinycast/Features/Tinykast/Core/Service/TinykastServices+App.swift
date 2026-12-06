import Foundation

extension TinykastServices {
    init(core: AppCore) {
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
            })
    }
}
