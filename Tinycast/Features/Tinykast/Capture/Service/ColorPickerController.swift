import CoreGraphics
import Foundation

/// Copies a picked colour in the chosen format, shows it, and keeps the last few picks.
@MainActor
final class ColorPickerController {
    static let symbol = "eyedropper"

    private let context: TinykastContext
    private let system: ScreenshotSystem
    private let hud: CaptureHUDController
    private var running = false
    private var sampling: UUID?

    init(context: TinykastContext, system: ScreenshotSystem, hud: CaptureHUDController) {
        self.context = context
        self.system = system
        self.hud = hud
    }

    func start() { running = true }

    func stop() {
        running = false
        sampling = nil
    }

    /// The copied value, or nil when the point is off every display or the clipboard refused it.
    @discardableResult
    func pick(at point: CGPoint, in frozen: [ScreenshotFrozenDisplay], announce: Bool = true) -> String? {
        guard let color = PixelSampler.color(at: point, in: frozen) else { return nil }
        return copy(color, announce: announce)
    }

    /// Without Screen Recording access no pixel can be read, so macOS's own sampler picks instead.
    func sampleWithSystem() {
        guard running, sampling == nil else { return }
        let id = UUID()
        sampling = id
        system.sampleColor { [weak self] color in
            guard let self, sampling == id else { return }
            sampling = nil
            if let color { copy(color) }
        }
    }

    @discardableResult
    func copy(_ color: ColorValue, announce: Bool = true) -> String? {
        let preferences = CapturePreferences(read: context.values.string)
        let value = preferences.colorFormat.string(for: color, bareHex: preferences.bareHex)
        guard system.writeText(value) else {
            hud.message(String(localized: "Could not copy to clipboard.", table: "Tinykast"), .danger)
            return nil
        }
        let key = CapturePreferences.Key.recentColors
        context.values.set(ColorPickerHistory.adding(color, to: context.values.string(key) ?? ""), for: key)
        if announce { hud.swatch(color, value) }
        return value
    }
}
