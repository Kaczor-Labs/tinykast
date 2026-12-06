import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct CaptureScreenshotTests {
    private static let code = "https://example.com/ticket"

    private static func line(_ text: String) -> ScreenTextLine {
        ScreenTextLine(text: text, box: CGRect(x: 0.1, y: 0.5, width: 0.8, height: 0.1))
    }

    private static func display(_ image: CGImage) -> ScreenshotFrozenDisplay {
        ScreenshotFrozenDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: image.width / 2, height: image.height / 2), image: image)
    }

    @Test func everyCaptureFeatureHasItsOwnSwitchAndStartsOff() throws {
        let scratch = try ScratchDefaults("capture-switches")
        let store = TinykastSwitchStore(defaults: scratch.defaults, switches: CaptureAddon.switches)
        let ids = [
            CaptureSwitch.screenshots, CaptureSwitch.scrolling, CaptureSwitch.text, CaptureSwitch.codes,
            CaptureSwitch.pins, CaptureSwitch.recording, CaptureSwitch.colorPicker,
        ]

        #expect(CaptureAddon.switches.map(\.id) == ids)
        #expect(CaptureAddon.switches.allSatisfy { !$0.defaultEnabled && !store.isOn($0.id) })
        #expect(Set(CaptureAddon.commands.map(\.switchID)) == Set(ids))
        #expect(Set(CaptureTool.allCases.map(\.switchID)) == Set(ids).subtracting([CaptureSwitch.pins]))
        #expect(CaptureAddon.switches.first { $0.id == CaptureSwitch.pins }?.dependencies == [CaptureSwitch.screenshots])
    }

    @Test func aToolAnswersOnlyToItsOwnSwitch() async throws {
        let rig = try CaptureRig("capture-one-switch", on: [CaptureSwitch.text])
        rig.screen.displays = [Self.display(try CaptureTestImage.solid(40, 40))]

        #expect(rig.coordinator.tools == [.text])
        for tool in CaptureTool.allCases where tool != .text { rig.coordinator.open(tool) }
        rig.coordinator.captureDisplay()
        rig.coordinator.record(.screen)
        await rig.coordinator.settled()
        #expect(rig.screen.freezes == 0 && rig.recorder.starts.isEmpty && !rig.coordinator.session.isActive)

        rig.coordinator.open(.text)
        await rig.coordinator.settled()
        #expect(rig.screen.freezes == 1)
        #expect(rig.screen.selections.first?.selection.tools == [.text])
        await rig.cleanUp()
    }

    @Test func thePreviewOffersOnlyWhatIsSwitchedOn() async throws {
        let rig = try CaptureRig("capture-preview-switches", on: [CaptureSwitch.screenshots])

        rig.shots.deliver((try CaptureTestImage.solid(40, 40), 2))
        await rig.shots.settled()
        let model = try #require(rig.counter.preview)
        #expect(model.preview.actions == [.copy, .save, .edit, .discard])
        #expect(!model.preview.isEnabled(.pin) && !model.preview.isEnabled(.copyText))

        model.perform(.pin)
        rig.shots.pinLast()
        await rig.shots.settled()
        #expect(rig.hud.pinCount == 0 && rig.counter.pins.isEmpty)
        await rig.cleanUp()
    }

    @Test func switchingPinsOffClosesEveryPin() async throws {
        let rig = try CaptureRig("capture-pins-off")
        rig.set("0", CapturePreferences.Key.preview)

        rig.coordinator.screenshots.deliver((try CaptureTestImage.solid(40, 40), 2))
        await rig.coordinator.settled()
        rig.coordinator.screenshots.pinLast()
        await rig.coordinator.settled()
        #expect(rig.coordinator.hud.pinCount == 1)

        rig.taps.switchStore.set(CaptureSwitch.pins, on: false)
        await CaptureManualSleep.settle()
        #expect(rig.coordinator.hud.pinCount == 0 && rig.counter.live(.pin) == 0)
        await rig.cleanUp()
    }

    @Test func aTextReadChoosesByToolAndNeverMixesTheTwo() throws {
        #expect(CaptureTextRead(tool: .text, fromChooser: false) == .text)
        #expect(CaptureTextRead(tool: .text, fromChooser: true) == .combined)
        #expect(CaptureTextRead(tool: .code, fromChooser: true) == .code)

        #expect(try CaptureTextRead.text.value(text: "Hello", codes: [Self.code]) == "Hello")
        #expect(try CaptureTextRead.code.value(text: "Hello", codes: [Self.code]) == Self.code)
        #expect(try CaptureTextRead.combined.value(text: "Hello", codes: [Self.code]) == Self.code)
        #expect(try CaptureTextRead.combined.value(text: "Hello", codes: [" "]) == "Hello")
        #expect(throws: CaptureTextRead.Failure.noText) { try CaptureTextRead.text.value(text: nil, codes: [Self.code]) }
        #expect(throws: CaptureTextRead.Failure.noCode) { try CaptureTextRead.code.value(text: "Hello", codes: []) }
    }

    @Test func copyTextNeverLooksForACodeAndAScanNeverRunsRecognition() async throws {
        let rig = try CaptureRig("capture-read")
        let image = try CaptureTestImage.solid(40, 40)
        rig.screen.lines = [Self.line("Hello")]
        rig.screen.codes = [Self.code]

        rig.shots.read(image, as: .text)
        await rig.shots.settled()
        #expect(rig.screen.texts == ["Hello"])
        #expect(rig.screen.detections == 0 && rig.screen.recognitions == 1)

        rig.shots.read(image, as: .code)
        await rig.shots.settled()
        #expect(rig.screen.texts == ["Hello", Self.code])
        #expect(rig.screen.detections == 1 && rig.screen.recognitions == 1)
        #expect(rig.counter.copied.map(\.value) == ["Hello", Self.code])
        await rig.cleanUp()
    }

    @Test func theChooserReadTakesACodeFirstAndTextOtherwise() async throws {
        let rig = try CaptureRig("capture-combined")
        let image = try CaptureTestImage.solid(40, 40)
        rig.screen.lines = [Self.line("Hello")]
        rig.screen.codes = [Self.code]

        rig.shots.read(image, as: .combined)
        await rig.shots.settled()
        #expect(rig.screen.texts == [Self.code])
        #expect(rig.screen.recognitions == 0)

        rig.screen.codes = []
        rig.shots.read(image, as: .combined)
        await rig.shots.settled()
        #expect(rig.screen.texts == [Self.code, "Hello"])
        await rig.cleanUp()
    }

    @Test func captureTextPickedInTheChooserScansNoCodeWhileScanIsOff() async throws {
        let rig = try CaptureRig("capture-chooser-text", on: [CaptureSwitch.screenshots, CaptureSwitch.text])
        rig.screen.displays = [Self.display(try CaptureTestImage.solid(40, 40))]
        rig.screen.answer = .request(.text, .rect(CGRect(x: 2, y: 2, width: 10, height: 8)))
        rig.screen.fromChooser = true
        rig.screen.lines = [Self.line("Hello")]
        rig.screen.codes = [Self.code]

        rig.coordinator.open(.screenshot)
        await rig.coordinator.settled()

        #expect(rig.screen.detections == 0 && rig.screen.recognitions == 1)
        #expect(rig.screen.texts == ["Hello"])
        await rig.cleanUp()
    }

    @Test func withNoDisplayToFreezeNoSurfaceOpens() async throws {
        let rig = try CaptureRig("capture-no-display")

        rig.coordinator.open(.screenshot)
        await rig.coordinator.settled()

        #expect(rig.screen.selections.isEmpty && !rig.coordinator.session.isActive)
        #expect(rig.messages.count == 1)
        await rig.cleanUp()
    }

    @Test func aScanWithNoCodeSaysSoAndCopiesNothing() async throws {
        let rig = try CaptureRig("capture-nocode")
        rig.screen.lines = [Self.line("Hello")]

        rig.shots.read(try CaptureTestImage.solid(40, 40), as: .code)
        await rig.shots.settled()

        #expect(rig.screen.texts.isEmpty)
        #expect(rig.messages == ["No code found in the selected area."])
        #expect(rig.counter.copied.isEmpty)
        await rig.cleanUp()
    }

    @Test func aCopiedValueOpensOnlyWhenItIsOneWebAddress() {
        #expect(CaptureCopiedValue(value: " \(Self.code)\n").link?.absoluteString == Self.code)
        #expect(CaptureCopiedValue(value: "see \(Self.code)").link == nil)
        #expect(CaptureCopiedValue(value: "ftp://example.com/file").link == nil)
        #expect(CaptureCopiedValue(value: "Hello").link == nil)
    }

    @Test func thePreviewKeepsCopyLiveAndStopsOnlyASecondSave() {
        var preview = CapturePreview(kind: .screenshot)
        #expect(preview.actions == [.copy, .save, .edit, .pin, .copyText, .discard])

        preview.didCopy()
        #expect(preview.copied && preview.isEnabled(.copy))
        preview.willSave()
        #expect(!preview.isEnabled(.save))
        preview.saveFailed()
        #expect(preview.isEnabled(.save))
        preview.didSave(to: URL(filePath: "/tmp/shot.png"))
        #expect(!preview.isEnabled(.save))
        #expect(preview.isEnabled(.copy) && preview.isEnabled(.reveal) && preview.isEnabled(.close))

        let bare = CapturePreview(kind: .screenshot, hidden: [.pin, .copyText])
        #expect(bare.actions == [.copy, .save, .edit, .discard] && !bare.isEnabled(.pin))

        let recording = CapturePreview(kind: .recording, savedFile: URL(filePath: "/tmp/clip.mov"))
        #expect(recording.actions == [.reveal, .copy, .discard])
        #expect(!recording.isEnabled(.edit))
    }

    @Test func thePreviewKeysNeverDeleteByAccident() {
        #expect(CapturePreview.action(for: .character("c"), command: true) == .copy)
        #expect(CapturePreview.action(for: .character("c"), command: false) == nil)
        #expect(CapturePreview.action(for: .character("s"), command: true) == .save)
        #expect(CapturePreview.action(for: .character("w"), command: true) == .close)
        #expect(CapturePreview.action(for: .escape, command: false) == .close)
        #expect(CapturePreview.action(for: .delete, command: false) == .discard)
        #expect(CapturePreview.action(for: .enter, command: false) == .edit)
        #expect(CapturePreview.action(for: .character("p"), command: false) == .pin)
        #expect(CapturePreview.action(for: .character("t"), command: false) == .copyText)
    }

    @Test func aCaptureIsCopiedOnceAndItsPreviewCopiesAgain() async throws {
        let rig = try CaptureRig("capture-preview")

        rig.shots.deliver((try CaptureTestImage.solid(40, 40), 2))
        await rig.shots.settled()
        let model = try #require(rig.counter.preview)
        #expect(rig.screen.clipboard.count == 1)
        #expect(model.preview.copied && model.preview.isEnabled(.copy))

        model.perform(.copy)
        #expect(rig.screen.clipboard.count == 2)
        #expect(model.preview.isEnabled(.copy))

        model.perform(.save)
        await rig.shots.settled()
        let saved = try #require(model.preview.savedFile)
        #expect(rig.files().map(\.lastPathComponent) == [saved.lastPathComponent])
        #expect(!model.preview.isEnabled(.save))
        model.perform(.save)
        await rig.shots.settled()
        #expect(rig.files().count == 1)

        model.perform(.copy)
        #expect(rig.screen.clipboard.last?.file?.lastPathComponent == saved.lastPathComponent)

        model.perform(.discard)
        #expect(rig.files().isEmpty)
        #expect(rig.counter.live(.preview) == 0)
        #expect(rig.hud.isIdle)
        await rig.cleanUp()
    }

    @Test func aSecondSavePressedBeforeTheFirstLandsWritesOneFile() async throws {
        let rig = try CaptureRig("capture-double-save")
        rig.shots.deliver((try CaptureTestImage.solid(40, 40), 2))
        await rig.shots.settled()
        let model = try #require(rig.counter.preview)

        model.perform(.save)
        #expect(!model.preview.isEnabled(.save))
        model.perform(.save)
        await rig.shots.settled()
        await CaptureManualSleep.settle(rounds: 40)

        #expect(rig.files().count == 1 && model.preview.savedFile != nil)
        await rig.cleanUp()
    }

    @Test func aPreviewThatLeavesByItselfLetsGoOfThePicture() async throws {
        let rig = try CaptureRig("capture-preview-release")
        rig.shots.deliver((try CaptureTestImage.solid(40, 40), 2))
        await rig.shots.settled()
        await CaptureManualSleep.settle()
        #expect(rig.counter.preview != nil && rig.clock.requested == [3])

        await rig.clock.fire()
        #expect(rig.counter.live(.preview) == 0)
        #expect(rig.counter.preview == nil)

        rig.recording.showPreview(rig.folder.appending(path: "clip.mov"), nil, caption: nil)
        await CaptureManualSleep.settle()
        #expect(rig.counter.preview != nil)
        await rig.clock.fire()
        #expect(rig.counter.live(.preview) == 0)
        #expect(rig.counter.preview == nil)
        await rig.cleanUp()
    }

    @Test func aClipboardTheUserChangedIsNeverOverwritten() {
        var copy = CaptureAutoCopy()
        let (first, second) = (UUID(), UUID())

        copy.schedule(first, changeCount: 5)
        let claim1 = copy.claim(first, changeCount: 6)
        #expect(!claim1)
        copy.schedule(first, changeCount: 5)
        copy.schedule(second, changeCount: 5)
        let claim2 = copy.claim(first, changeCount: 5)
        #expect(!claim2)
        let claim3 = copy.claim(second, changeCount: 5)
        #expect(claim3)
        let claim4 = copy.claim(second, changeCount: 5)
        #expect(!claim4)
    }

    @Test func aFileDestinationSavesAndLeavesTheClipboardAlone() async throws {
        let rig = try CaptureRig("capture-file")
        rig.set("file", CapturePreferences.Key.destination)
        rig.set("0", CapturePreferences.Key.preview)

        rig.shots.deliver((try CaptureTestImage.solid(40, 40), 2))
        await rig.shots.settled()

        #expect(rig.screen.clipboard.isEmpty)
        #expect(rig.files().map(\.lastPathComponent) == ["Screenshot 1970-01-01 at 00.16.40.png"])
        #expect(rig.messages == ["Saved to \(rig.folder.lastPathComponent)"])
        #expect(rig.counter.preview == nil)
        await rig.cleanUp()
    }

    @Test func aShotIsCutFromWhatTheSurfaceFroze() throws {
        let frozen = [Self.display(try CaptureTestImage.solid(400, 300))]

        let area = try ScreenshotController.shot(
            .rect(CGRect(x: 10, y: 10, width: 50, height: 40)), in: frozen, stills: [:], frames: [])
        #expect(area.image.width == 100 && area.image.height == 80 && area.scale == 2)
        let whole = try ScreenshotController.shot(.display(1), in: frozen, stills: [:], frames: [])
        #expect(whole.image.width == 400)
        #expect(throws: ScreenshotRequest.Failure.self) {
            try ScreenshotController.shot(.rect(.zero), in: frozen, stills: [:], frames: [])
        }
        #expect(throws: ScreenshotRequest.Failure.self) {
            try ScreenshotController.shot(.window(9), in: frozen, stills: [:], frames: [])
        }
    }

    @Test func screenAccessIsAskedForOnceThenExplained() {
        var permission = CapturePermission(requested: false)

        let check5 = permission.check(granted: false)
        #expect(check5 == .request)
        #expect(permission.afterRequest(granted: false) == .wait)
        let check6 = permission.check(granted: false)
        #expect(check6 == .explain)
        let check7 = permission.check(granted: true)
        #expect(check7 == .proceed)
        var asked = CapturePermission(requested: true)
        let check8 = asked.check(granted: false)
        #expect(check8 == .explain)
        #expect(CaptureTool.allCases.filter(CapturePermission.worksWithoutAccess) == [.color])
    }

    @Test func withoutAccessACaptureOpensNothingAndOffersSettings() async throws {
        let rig = try CaptureRig("capture-denied")
        rig.screen.granted = false
        rig.confirmAnswer = true

        rig.coordinator.open(.screenshot)
        await rig.coordinator.settled()
        #expect(rig.screen.requests == 1)
        #expect(rig.values.string(CapturePreferences.Key.screenAccessRequested) == "1")
        #expect(rig.confirms.isEmpty)

        rig.coordinator.open(.screenshot)
        await rig.coordinator.settled()
        rig.coordinator.record(.screen)
        await rig.coordinator.settled()
        #expect(rig.screen.requests == 1)
        #expect(rig.confirms == Array(repeating: "Screen Recording access is required", count: 2))
        #expect(rig.screen.settingsOpened == 2)
        #expect(rig.screen.freezes == 0 && rig.screen.selections.isEmpty && rig.recorder.starts.isEmpty)
        #expect(rig.hud.isIdle && !rig.coordinator.session.isActive)
        await rig.cleanUp()
    }

    @Test func withoutAccessTheColorToolFallsBackToTheSystemSampler() async throws {
        let rig = try CaptureRig("capture-sampler")
        rig.set("1", CapturePreferences.Key.screenAccessRequested)
        rig.screen.granted = false
        rig.screen.sampled = ColorValue(red: 1, green: 0.5, blue: 0)

        rig.coordinator.open(.color)
        await rig.coordinator.settled()

        #expect(rig.confirms.isEmpty)
        #expect(rig.screen.samples == 1 && rig.screen.freezes == 0)
        #expect(rig.screen.texts == ["#FF8000"])
        #expect(rig.counter.swatches == ["#FF8000"])
        await rig.cleanUp()
    }

    @Test func aPickedPixelIsCopiedInTheChosenFormatAndRemembered() async throws {
        let rig = try CaptureRig("capture-color")
        rig.set("rgb", CapturePreferences.Key.colorFormat)
        rig.screen.displays = [Self.display(try CaptureTestImage.solid(40, 40, red: 1, green: 0.5, blue: 0))]
        rig.screen.answer = .pixel(CGPoint(x: 5, y: 5))

        rig.coordinator.open(.color)
        await rig.coordinator.settled()

        #expect(rig.screen.selections.count == 1)
        #expect(rig.screen.texts == ["rgb(255, 128, 0)"])
        #expect(rig.counter.swatches == ["rgb(255, 128, 0)"])
        #expect(rig.values.string(CapturePreferences.Key.recentColors) == "#FF8000")
        #expect(!rig.coordinator.session.isActive)
        await rig.cleanUp()
    }

    @Test func theLoupeZoomIsRememberedForTheNextCapture() async throws {
        let rig = try CaptureRig("capture-zoom")
        rig.screen.displays = [Self.display(try CaptureTestImage.solid(40, 40))]

        rig.coordinator.open(.screenshot)
        await rig.coordinator.settled()
        rig.screen.selections.last?.zoomChanged(12)

        #expect(rig.values.string(CapturePreferences.Key.loupeZoom) == "12")
        #expect(CapturePreferences(read: rig.values.string).loupeZoom == 12)
        await rig.cleanUp()
    }

    @Test func aSelectedAreaIsRememberedAndDeliveredToThePreview() async throws {
        let rig = try CaptureRig("capture-area")
        let rect = CGRect(x: 2, y: 2, width: 10, height: 8)
        rig.screen.displays = [Self.display(try CaptureTestImage.solid(40, 40))]
        rig.screen.answer = .request(.screenshot, .rect(rect))

        rig.coordinator.open(.screenshot)
        await rig.coordinator.settled()

        #expect(rig.values.string(CapturePreferences.Key.lastRegion) == CapturePreferences.string(rect))
        #expect(rig.screen.clipboard.count == 1)
        #expect(rig.counter.preview?.image?.width == 20)
        #expect(rig.counter.live(.preview) == 1)
        await rig.cleanUp()
    }

    @Test func everyColorFormatStatesTheSamePixel() {
        let color = ColorValue(red: 1, green: 0.5, blue: 0)

        #expect(ColorPickerFormat.hex.string(for: color) == "#FF8000")
        #expect(ColorPickerFormat.hex.string(for: color, bareHex: true) == "FF8000")
        #expect(ColorPickerFormat.rgb.string(for: color, bareHex: true) == "rgb(255, 128, 0)")
        #expect(ColorPickerFormat.hsl.string(for: color) == ColorFormat.hsl.string(for: color))
        #expect(ColorPickerFormat.swiftUI.string(for: color) == "Color(red: 1.000, green: 0.500, blue: 0.000)")
        #expect(ColorPickerFormat(stored: "cmyk") == .hex)
    }

    @Test func recentColorsKeepTheNewestFiveWithoutRepeats() {
        var stored = ""
        for step in 0..<7 {
            stored = ColorPickerHistory.adding(ColorValue(red: Double(step) / 10, green: 0, blue: 0), to: stored)
        }
        stored = ColorPickerHistory.adding(ColorValue(red: 0.4, green: 0, blue: 0), to: stored)

        let colors = ColorPickerHistory.colors(stored)
        #expect(colors.count == 5)
        #expect(colors.first == ColorValue.parse("#660000"))
        #expect(Set(stored.split(separator: " ")).count == 5)
    }
}
