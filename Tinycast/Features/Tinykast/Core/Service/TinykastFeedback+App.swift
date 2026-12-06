import Foundation

extension TinykastFeedback {
    init(core: AppCore) {
        self.init(
            message: { [weak core] in core?.showMessage($0, tone: $1) },
            progress: { [weak core] in core?.showProgress($0, onCancel: $1) },
            endProgress: { [weak core] in core?.hideProgress() },
            confirm: { [weak core] title, message, confirmTitle in
                await core?.confirm(
                    title: title, message: message, symbol: nil, confirmTitle: confirmTitle,
                    tone: .neutral, confirmRole: .standard) ?? false
            },
            confirmDestructive: { [weak core] title, message, confirmTitle in
                await core?.confirm(title: title, message: message, symbol: nil, confirmTitle: confirmTitle) ?? false
            },
            reportFailure: { [weak core] title, message, symbol in
                _ = await core?.reportFailure(title: title, message: message, symbol: symbol, recovery: nil)
            },
            ask: { [weak core] title, confirmTitle in
                let name = SnippetTemplateEngine.defaultArgumentName
                let state = SnippetArgumentsState(arguments: [.init(name: name, options: [])])
                let request = DialogRequest(
                    title: title, message: nil, symbol: nil, tone: .neutral,
                    actions: [DialogAction(title: confirmTitle), Self.cancel], defaultIndex: 0, cancelIndex: 1,
                    accessory: .snippetArguments(state))
                guard await core?.tinykastPresent(request) == 0 else { return nil }
                return state.values[name]
            },
            choose: { [weak core] title, message, options in
                let actions = options.map { DialogAction(title: $0) } + [Self.cancel]
                let index = await core?.choose(
                    title: title, message: message, symbol: nil, options: actions, defaultIndex: 0)
                return index.flatMap { options.indices.contains($0) ? $0 : nil }
            })
    }

    private static var cancel: DialogAction { DialogAction(title: String(localized: "Cancel"), role: .cancel) }
}
