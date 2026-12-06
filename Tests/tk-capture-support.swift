import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

/// Pictures a suite draws for itself, so no test reads the screen.
enum CaptureTestImage {
    static func context(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func solid(_ width: Int, _ height: Int, red: CGFloat = 1, green: CGFloat = 1, blue: CGFloat = 1) throws
        -> CGImage
    {
        let context = try #require(context(width, height))
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    /// Every row its own colour, so a scrolled copy lines up at exactly one offset.
    static func rows(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try #require(context(width, height))
        for row in 0..<height {
            context.setFillColor(
                CGColor(
                    srgbRed: CGFloat(row * 37 % 256) / 255, green: CGFloat(row * 91 % 256) / 255,
                    blue: CGFloat(row * 53 % 256) / 255, alpha: 1))
            context.fill(CGRect(x: 0, y: height - 1 - row, width: width, height: 1))
        }
        return try #require(context.makeImage())
    }

    static func stripes(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try #require(context(width, height))
        for column in 0..<width {
            context.setFillColor(CGColor(gray: column / 2 % 2 == 0 ? 0 : 1, alpha: 1))
            context.fill(CGRect(x: column, y: 0, width: 1, height: height))
        }
        return try #require(context.makeImage())
    }
}

/// Sleeps that end only when a suite says so.
@MainActor
final class CaptureManualSleep {
    private var waiters: [(seconds: TimeInterval, resume: CheckedContinuation<Void, Never>)] = []

    var requested: [TimeInterval] { waiters.map(\.seconds) }

    func sleep(_ seconds: TimeInterval) async {
        await withCheckedContinuation { waiters.append((seconds, $0)) }
    }

    /// Ends every sleep in hand and lets what they held up run.
    func fire() async {
        let due = waiters
        waiters = []
        for waiter in due { waiter.resume.resume() }
        await Self.settle()
    }

    static func settle(rounds: Int = 6) async {
        for _ in 0..<rounds {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }
}

/// A HUD factory that builds no window: it counts what was put up and what was taken down.
@MainActor
final class CaptureHUDCounter {
    private(set) var opened: [CaptureSurface: Int] = [:]
    private(set) var closed: [CaptureSurface: Int] = [:]
    private(set) var swatches: [String] = []
    private(set) var countdown: CaptureCountdownModel?
    private(set) var pill: RecordingPillModel?
    private(set) var scrolling: ScrollingCaptureModel?
    /// Weak, so a suite sees when the capture code itself lets a preview's picture go.
    private(set) weak var preview: CapturePreviewModel?
    private(set) var corner: CapturePreviewPlacement.Corner?
    private(set) var pins: [CapturePinActions] = []
    private(set) var guides: [CGRect] = []
    private(set) var guideStyles: [CaptureRegionGuideStyle] = []
    private(set) var copied: [CaptureCopiedValue] = []
    private(set) var openCopied: (@MainActor (URL) -> Void)?
    private(set) var rings: [CGPoint] = []

    var live: Int { opened.values.reduce(0, +) - closed.values.reduce(0, +) }

    func live(_ surface: CaptureSurface) -> Int { opened[surface, default: 0] - closed[surface, default: 0] }

    private func handle(_ surface: CaptureSurface) -> CaptureHUDHandle {
        opened[surface, default: 0] += 1
        return CaptureHUDHandle { self.closed[surface, default: 0] += 1 }
    }

    var factory: CaptureHUDFactory {
        CaptureHUDFactory(
            swatchToast: { _, text in
                self.swatches.append(text)
                return self.handle(.toast)
            },
            countdown: {
                self.countdown = $0
                return self.handle(.countdown)
            },
            pill: {
                self.pill = $0
                return self.handle(.recordingPill)
            },
            scrolling: { model, _ in
                self.scrolling = model
                return self.handle(.scrollingPill)
            },
            preview: { model, corner in
                self.preview = model
                self.corner = corner
                return self.handle(.preview)
            },
            pin: { _, _, _, actions in
                self.pins.append(actions)
                return self.handle(.pin)
            },
            regionGuide: { rect, style in
                self.guides.append(rect)
                self.guideStyles.append(style)
                return self.handle(.regionGuide)
            },
            copiedCard: { value, open, _ in
                self.copied.append(value)
                self.openCopied = open
                return self.handle(.copiedCard)
            },
            clickRing: {
                self.rings.append($0)
                return self.handle(.clickRing)
            })
    }
}

/// The Mac side of screenshots, answering from what a suite set.
@MainActor
final class CaptureFakeScreen {
    var granted = true
    var requestGrants = false
    private(set) var requests = 0
    var displays: [ScreenshotFrozenDisplay] = []
    private(set) var freezes = 0
    private(set) var changeCount = 0
    private(set) var clipboard: [(data: Data, file: URL?)] = []
    private(set) var texts: [String] = []
    var lines: [ScreenTextLine] = []
    var codes: [String] = []
    private(set) var recognitions = 0
    private(set) var detections = 0
    var answer: CaptureSelection.Outcome?
    var fromChooser = false
    private(set) var selections: [CaptureSelectionSetup] = []
    private(set) var settingsOpened = 0
    var sampled: ColorValue?
    private(set) var samples = 0
    private(set) var opened: [URL] = []
    let folder: URL

    init(folder: URL) { self.folder = folder }

    private func recognise() -> [ScreenTextLine] {
        recognitions += 1
        return lines
    }

    private func detect() -> [String] {
        detections += 1
        return codes
    }

    var system: ScreenshotSystem {
        ScreenshotSystem(
            hasAccess: { self.granted },
            requestAccess: {
                self.requests += 1
                return self.requestGrants
            },
            freeze: { _, _, _ in
                self.freezes += 1
                return self.displays
            },
            windows: { [] },
            freezeWindows: { _ in [:] },
            captureArea: { _, _ in throw ScreenshotRequest.Failure.targetUnavailable },
            cursor: { .zero },
            warpCursor: { _ in },
            clipboardChangeCount: { self.changeCount },
            writeClipboard: { data, file in
                self.clipboard.append((data, file))
                self.changeCount += 1
                return true
            },
            writeText: {
                self.texts.append($0)
                self.changeCount += 1
                return true
            },
            recognizeText: { _ in await self.recognise() },
            detectCodes: { _ in await self.detect() },
            openScreenRecordingSettings: { self.settingsOpened += 1 },
            desktop: { [folder] in folder },
            chooseSaveFile: { _ in nil },
            select: { setup, _, completion in
                self.selections.append(setup)
                let (answer, fromChooser) = (self.answer, self.fromChooser)
                Task { @MainActor in completion(answer, fromChooser) }
                return {}
            },
            edit: { _, _, _ in {} },
            sampleColor: { done in
                self.samples += 1
                done(self.sampled)
            },
            reveal: { _ in },
            open: { self.opened.append($0) },
            trash: { try? FileManager.default.removeItem(at: $0) },
            scroll: { _, _ in })
    }
}

/// A recording that writes nothing: it notes what it was asked.
@MainActor
final class CaptureFakeCapture: RecordingCapture {
    private(set) var stops = 0
    private(set) var pauses: [Bool] = []
    private(set) var exclusions: [Set<UInt32>] = []
    var droppedMicrophone = false
    private var holdsNext = false
    private var held: CheckedContinuation<Void, Never>?

    func stop() async throws { stops += 1 }

    func setPaused(_ paused: Bool) { pauses.append(paused) }

    /// The next update waits for `releaseExclusion`, as a slow filter rebuild would.
    func holdNextExclusion() { holdsNext = true }

    func releaseExclusion() {
        held?.resume()
        held = nil
    }

    func exclude(_ windows: Set<UInt32>) async {
        if holdsNext {
            holdsNext = false
            await withCheckedContinuation { held = $0 }
        }
        exclusions.append(windows)
    }
}

@MainActor
final class CaptureFakeRecorder {
    var windows: Set<UInt32> = []
    private(set) var starts: [(target: RecordingTarget, options: RecordingOptions, excluded: Set<UInt32>)] = []
    private(set) var capture = CaptureFakeCapture()
    private(set) var tick: (@MainActor () -> Void)?
    private(set) var click: (@MainActor (CGPoint) -> Void)?
    private(set) var awake = 0
    var gifTruncated = false
    private(set) var trimmerAnswer: (@MainActor (RecordingTrimmerAnswer) -> Void)?
    let folder: URL
    let work: URL

    init(folder: URL) {
        self.folder = folder
        work = folder.appending(path: "work")
    }

    var system: RecordingSystem {
        RecordingSystem(
            microphoneAccess: { true },
            displayUnderCursor: { 1 },
            start: { target, options, file, excluded, _ in
                self.starts.append((target, options, excluded))
                try Data("clip".utf8).write(to: file)
                return self.capture
            },
            everySecond: { tick in
                self.tick = tick
                return { self.tick = nil }
            },
            workFolder: { [work] in work },
            abandonedWorkFolders: { [] },
            desktop: { [folder] in folder },
            keepAwake: {
                self.awake += 1
                return { self.awake -= 1 }
            },
            freeBytes: { 10_000_000_000 },
            duration: { _ in 5 },
            passthroughWorks: { _, _ in true },
            export: { source, _, _, destination in try FileManager.default.copyItem(at: source, to: destination) },
            exportGIF: { source, _, _, destination in
                try FileManager.default.copyItem(at: source, to: destination)
                return await self.gifTruncated
            },
            poster: { _ in nil },
            trim: { _, _, answer in
                self.trimmerAnswer = answer
                return {}
            },
            writeClipboard: { _ in true },
            reveal: { _ in },
            trash: { try? FileManager.default.removeItem(at: $0) },
            watchClicks: { onClick in
                self.click = onClick
                return { self.click = nil }
            },
            excludedWindows: { self.windows })
    }
}

/// One capture add-on on fakes: its own preferences, folder, clock and feedback.
@MainActor
final class CaptureRig {
    let taps: TinykastTapRig
    let folder: URL
    let screen: CaptureFakeScreen
    let recorder: CaptureFakeRecorder
    let counter = CaptureHUDCounter()
    let clock = CaptureManualSleep()
    var now = Date(timeIntervalSince1970: 1_000)
    private(set) var messages: [String] = []
    private(set) var confirms: [String] = []
    var confirmAnswer = false
    private(set) var progressEnds = 0

    var values: TinykastValueStore { taps.values }

    private(set) lazy var context: TinykastContext = {
        var feedback = TinykastFeedback()
        feedback.message = { [unowned self] text, _ in self.messages.append(text) }
        feedback.endProgress = { [unowned self] in self.progressEnds += 1 }
        feedback.confirm = { [unowned self] title, _, _ in
            self.confirms.append(title)
            return self.confirmAnswer
        }
        return TinykastContext(
            switchStore: taps.switchStore, values: taps.values, feedback: feedback, hub: taps.hub,
            now: { [unowned self] in self.now }, onTapsChanged: {}, onCommandsChanged: {})
    }()

    private(set) lazy var hud = CaptureHUDController(
        feedback: context.feedback, factory: counter.factory, sleep: { [clock] in await clock.sleep($0) })
    private(set) lazy var shots: ScreenshotController = {
        let controller = ScreenshotController(
            context: context, system: screen.system, hud: hud, timeZone: TimeZone(identifier: "UTC") ?? .current)
        controller.start()
        return controller
    }()
    private(set) lazy var recording: RecordingController = {
        let controller = RecordingController(
            context: context, system: recorder.system, hud: hud, timeZone: TimeZone(identifier: "UTC") ?? .current)
        controller.start()
        hud.onSurfacesChanged = { [weak controller] in controller?.surfacesChanged() }
        return controller
    }()
    private(set) lazy var coordinator: CaptureCoordinator = {
        let coordinator = CaptureCoordinator(
            context: context, system: screen.system, recorder: recorder.system, factory: counter.factory,
            exclusion: ScreenshotExclusion(pid: 1, bundleID: nil), sleep: { [clock] in await clock.sleep($0) })
        coordinator.start()
        return coordinator
    }()

    init(_ label: String, on switches: [String] = CaptureAddon.switches.map(\.id)) throws {
        taps = try TinykastTapRig(label, switches: CaptureAddon.switches.filter { switches.contains($0.id) })
        folder = FileManager.default.temporaryDirectory.appending(path: "tinykast-capture-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: folder.appending(path: "work"), withIntermediateDirectories: true)
        screen = CaptureFakeScreen(folder: folder)
        recorder = CaptureFakeRecorder(folder: folder)
    }

    func set(_ value: String, _ key: String) { values.set(value, for: key) }

    /// Every file a capture left in the rig's folder, the work folder aside.
    func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent != "work" }
    }

    func cleanUp() async {
        await clock.fire()
        try? FileManager.default.removeItem(at: folder)
    }
}
