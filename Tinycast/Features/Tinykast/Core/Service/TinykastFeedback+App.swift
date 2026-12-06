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
            choose: { [weak core] title, message, options in
                let actions = options.enumerated().map { index, option in
                    DialogAction(title: option, role: index == options.count - 1 ? .cancel : .standard)
                }
                return await core?.choose(
                    title: title, message: message, symbol: nil, options: actions, defaultIndex: 0)
            },
            reportFailure: { [weak core] title, message, symbol in
                _ = await core?.reportFailure(title: title, message: message, symbol: symbol, recovery: nil)
            })
    }
}
