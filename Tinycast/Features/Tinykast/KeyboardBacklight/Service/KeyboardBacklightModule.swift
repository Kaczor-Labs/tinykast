import Foundation

/// Runs the two commands; it keeps no client, timer or observer, so the keyboard is read only by a run.
@MainActor
final class KeyboardBacklightModule: TinykastModule {
    static let levelKey = "keyboardBacklight.level"

    private let context: TinykastContext
    private let system: KeyboardBacklightSystem
    private(set) var askTask: Task<Void, Never>?
    private var isRunning = false

    init(context: TinykastContext, system: KeyboardBacklightSystem) {
        self.context = context
        self.system = system
    }

    func start() { isRunning = true }

    func stop(reason: TinykastStopReason) {
        isRunning = false
        askTask?.cancel()
        askTask = nil
    }

    func toggle() {
        guard isRunning else { return }
        guard let current = system.read() else { return fail(Text.noBacklight) }
        let next = KeyboardBacklightEngine.toggled(from: current, remembered: context.values.string(Self.levelKey))
        apply(next, remembering: current > 0 ? current : next)
    }

    func askLevel() {
        guard isRunning else { return }
        guard system.read() != nil else { return fail(Text.noBacklight) }
        askTask?.cancel()
        askTask = Task { [weak self, ask = context.feedback.ask] in
            let answer = await ask(Text.question, Text.confirm)
            guard let self, let answer, !Task.isCancelled, isRunning else { return }
            guard let percent = KeyboardBacklightEngine.percent(answer) else { return fail(Text.invalid) }
            apply(percent, remembering: percent)
        }
    }

    private func apply(_ percent: Int, remembering level: Int) {
        guard system.write(percent) else { return fail(Text.unavailable) }
        if level > 0 { context.values.set(String(level), for: Self.levelKey) }
        context.feedback.message(percent == 0 ? Text.off : Text.level(percent), .success)
    }

    private func fail(_ text: String) { context.feedback.message(text, .danger) }

    private enum Text {
        static var question: String { String(localized: "Keyboard backlight percentage, 0 to 100", table: "Tinykast") }
        static var confirm: String { String(localized: "Set", table: "Tinykast") }
        static var off: String { String(localized: "Keyboard Backlight: Off", table: "Tinykast") }
        static var invalid: String { String(localized: "Enter a whole number from 0 to 100.", table: "Tinykast") }
        static var noBacklight: String { String(localized: "This Mac has no keyboard backlight.", table: "Tinykast") }
        static var unavailable: String { String(localized: "Unavailable", table: "Tinykast") }
        static func level(_ percent: Int) -> String {
            String(localized: "Keyboard Backlight: \(percent)%", table: "Tinykast")
        }
    }
}
