import SwiftUI

/// Screenshots, screen recording and the colour picker, sharing one selection surface.
enum CaptureAddon: TinykastAddon {
    static let section = TinykastSection.capture
    nonisolated static let searchKeywords = [
        "screenshot", "screen recording", "gif", "color picker", "capture text", "qr code", "pin"
    ]

    static let switches = [
        TinykastSwitch(
            id: CaptureSwitch.screenshots,
            title: String(localized: "Screenshots", table: "Tinykast"),
            subtitle: String(
                localized: "Capture an area, window or screen, then copy, save or annotate it.", table: "Tinykast")),
        TinykastSwitch(
            id: CaptureSwitch.scrolling,
            title: String(localized: "Scrolling Capture", table: "Tinykast"),
            subtitle: String(localized: "Stitch a long page into one picture while it scrolls.", table: "Tinykast")),
        TinykastSwitch(
            id: CaptureSwitch.text,
            title: String(localized: "Capture Text", table: "Tinykast"),
            subtitle: String(localized: "Copy the text in an area of the screen.", table: "Tinykast")),
        TinykastSwitch(
            id: CaptureSwitch.codes,
            title: String(localized: "Scan QR Code", table: "Tinykast"),
            subtitle: String(localized: "Copy what a QR code or barcode on the screen says.", table: "Tinykast")),
        TinykastSwitch(
            id: CaptureSwitch.pins,
            title: String(localized: "Pinned Screenshots", table: "Tinykast"),
            subtitle: String(localized: "Keep a screenshot floating above other windows.", table: "Tinykast"),
            dependencies: [CaptureSwitch.screenshots]),
        TinykastSwitch(
            id: CaptureSwitch.recording,
            title: String(localized: "Screen Recording", table: "Tinykast"),
            subtitle: String(localized: "Record an area, window or screen as a video or a GIF.", table: "Tinykast")),
        TinykastSwitch(
            id: CaptureSwitch.colorPicker,
            title: String(localized: "Color Picker", table: "Tinykast"),
            subtitle: String(localized: "Copy a color from anywhere on the screen.", table: "Tinykast")),
    ]

    static let commands = [
        command(
            "screenshot-area", String(localized: "Capture Area", table: "Tinykast"), "camera.viewfinder",
            CaptureSwitch.screenshots, ["screenshot", "window"]
        ) { $0.open(.screenshot) },
        command(
            "screenshot-display", String(localized: "Capture Screen", table: "Tinykast"), "camera",
            CaptureSwitch.screenshots, ["screenshot", "display"]
        ) { $0.captureDisplay() },
        command(
            "screenshot-scrolling", String(localized: "Capture Scrolling Area", table: "Tinykast"), "scroll",
            CaptureSwitch.scrolling, ["long screenshot", "stitch"]
        ) { $0.open(.scrolling) },
        command(
            "edit-last-screenshot", String(localized: "Edit Last Screenshot", table: "Tinykast"),
            "pencil.tip.crop.circle", CaptureSwitch.screenshots, ["annotate", "markup", "capture editor"]
        ) { $0.screenshots.editLast() },
        command(
            "pin-last-screenshot", String(localized: "Pin Last Screenshot", table: "Tinykast"), "pin",
            CaptureSwitch.pins, ["float", "always on top"]
        ) { $0.screenshots.pinLast() },
        command(
            "close-pins", String(localized: "Close All Pins", table: "Tinykast"), "pin.slash",
            CaptureSwitch.pins, ["unpin"]
        ) { $0.hud.closePins() },
        command(
            "capture-text", String(localized: "Capture Text", table: "Tinykast"), ScreenshotController.textSymbol,
            CaptureSwitch.text, ["ocr", "copy text", "recognize"]
        ) { $0.open(.text) },
        command(
            "scan-code", String(localized: "Scan QR Code", table: "Tinykast"), "qrcode.viewfinder",
            CaptureSwitch.codes, ["barcode", "qr"]
        ) { $0.open(.code) },
        command(
            "record-area", String(localized: "Record Area or Window", table: "Tinykast"),
            "rectangle.dashed.badge.record", CaptureSwitch.recording, ["screen recording", "video", "gif"]
        ) { $0.record(.pick) },
        command(
            "record-screen", String(localized: "Record Screen", table: "Tinykast"), "record.circle",
            CaptureSwitch.recording, ["screen recording", "video", "gif"]
        ) { $0.record(.screen) },
        command(
            "pause-recording", String(localized: "Pause or Resume Recording", table: "Tinykast"), "pause.circle",
            CaptureSwitch.recording, ["screen recording"]
        ) { $0.togglePause() },
        command(
            "pick-color", String(localized: "Pick Color", table: "Tinykast"), ColorPickerController.symbol,
            CaptureSwitch.colorPicker, ["eyedropper", "hex", "rgb", "hsl", "sample"]
        ) { $0.open(.color) },
    ]

    static let settings = [
        TinykastSettingsRow(switchID: CaptureSwitch.screenshots) { AnyView(ScreenshotsSettingsView(values: $0.values)) },
        TinykastSettingsRow(switchID: CaptureSwitch.scrolling) { AnyView(ScrollingCaptureSettingsView(values: $0.values)) },
        TinykastSettingsRow(switchID: CaptureSwitch.recording) {
            AnyView(ScreenRecordingSettingsView(values: $0.values))
        },
        TinykastSettingsRow(switchID: CaptureSwitch.colorPicker) { AnyView(ColorPickerSettingsView(values: $0.values)) },
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        CaptureCoordinator(context: context, system: .live, recorder: .live, factory: .live)
    }

    private static func command(
        _ slug: String, _ name: String, _ symbol: String, _ switchID: String, _ keywords: [String],
        _ run: @escaping @MainActor @Sendable (CaptureCoordinator) -> Void
    ) -> TinykastCommand {
        TinykastCommand(slug: slug, name: name, symbol: symbol, switchID: switchID, keywords: keywords) {
            $0.module(CaptureCoordinator.self).map(run)
        }
    }
}
