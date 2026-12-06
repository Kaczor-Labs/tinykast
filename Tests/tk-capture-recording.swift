import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Tinycast

@MainActor
struct CaptureRecordingTests {
    private static func rig(_ label: String) throws -> CaptureRig {
        let rig = try CaptureRig(label)
        rig.set("0", RecordingOptions.Keys.countdown)
        rig.set("0", RecordingOptions.Keys.opensEditor)
        return rig
    }

    @Test func hudsAndCaptureSurfacesAreLeftOutButPinsStayIn() {
        let own: [CaptureWindowExclusion.Window] = [
            .init(id: 1, kind: .hud), .init(id: 2, kind: .captureUI), .init(id: 3, kind: .pin), .init(id: 4, kind: .other),
        ]

        #expect(CaptureWindowExclusion.excludedIDs(own) == [1, 2])
    }

    @Test(arguments: [0, -1, Int.min, 1 << 32, Int.max, Int(UInt32.max) + 1])
    func aWindowNumberThatIsNoWindowIDIsSkipped(_ number: Int) {
        #expect(CaptureWindowExclusion.Window(windowNumber: number, kind: .hud) == nil)
    }

    @Test func aWindowNumberThatFitsAWindowIDKeepsItsIDAndKind() {
        let own = [1, 1 << 32, 42, 0, Int(UInt32.max), -7].compactMap {
            CaptureWindowExclusion.Window(windowNumber: $0, kind: .captureUI)
        }

        #expect(own == [.init(id: 1, kind: .captureUI), .init(id: 42, kind: .captureUI), .init(id: .max, kind: .captureUI)])
        #expect(CaptureWindowExclusion.excludedIDs(own) == [1, 42, .max])
    }

    @Test func theFilterTakesOnlyTheListedWindowsInServerOrder() {
        let shareable: [UInt32] = [5, 2, 9, 1]

        #expect(CaptureWindowExclusion.excluded(shareable, id: { $0 }, ids: [1, 2]) == [2, 1])
        #expect(CaptureWindowExclusion.excluded(shareable, id: { $0 }, ids: []).isEmpty)
    }

    @Test func onlyAWindowNotYetExcludedRebuildsTheFilter() {
        #expect(CaptureWindowExclusion.needsRefresh(current: [1, 2], applied: [1]))
        #expect(!CaptureWindowExclusion.needsRefresh(current: [1], applied: [1, 2]))
        #expect(!CaptureWindowExclusion.needsRefresh(current: [], applied: []))
    }

    @Test func aRecordingStartsWithItsOwnWindowsExcludedAndAddsLaterOnes() async throws {
        let rig = try Self.rig("record-exclude")
        rig.recorder.windows = [11, 12]

        rig.recording.begin(.display(1))
        await rig.recording.settled()
        #expect(rig.recorder.starts.map(\.excluded) == [[11, 12]])
        #expect(rig.recording.state.isRecording)
        #expect(rig.counter.pill?.state == .recording)

        rig.recorder.windows = [11, 12, 13]
        rig.hud.message("Copied")
        await rig.recording.settled()
        #expect(rig.recorder.capture.exclusions == [[11, 12, 13]])

        rig.hud.message("Copied")
        await rig.recording.settled()
        #expect(rig.recorder.capture.exclusions.count == 1)

        rig.recorder.windows = [14]
        rig.recorder.tick?()
        await rig.recording.settled()
        #expect(rig.recorder.capture.exclusions.last == [11, 12, 13, 14])
        await rig.cleanUp()
    }

    @Test func exclusionUpdatesReachTheStreamInTheOrderTheyWereAsked() async throws {
        let rig = try Self.rig("record-exclude-order")
        rig.recording.begin(.display(1))
        await rig.recording.settled()

        rig.recorder.capture.holdNextExclusion()
        rig.recorder.windows = [11]
        rig.hud.message("Copied")
        await CaptureManualSleep.settle()
        rig.recorder.windows = [11, 12]
        rig.hud.message("Copied")
        await CaptureManualSleep.settle()
        #expect(rig.recorder.capture.exclusions.isEmpty)

        rig.recorder.capture.releaseExclusion()
        await rig.recording.settled()
        #expect(rig.recorder.capture.exclusions == [[11], [11, 12]])
        await rig.cleanUp()
    }

    @Test func aMicrophoneThatWillNotStartCostsOnlyTheNarration() async throws {
        let rig = try Self.rig("record-no-microphone")
        rig.recorder.capture.droppedMicrophone = true

        rig.recording.begin(.display(1))
        await rig.recording.settled()

        #expect(rig.recording.state.isRecording)
        #expect(rig.messages == ["Recording without microphone"])
        await rig.cleanUp()
    }

    @Test func pausingStopsTheClockAndTheCapture() async throws {
        let rig = try Self.rig("record-pause")
        rig.recording.begin(.display(1))
        await rig.recording.settled()

        rig.now += 10
        rig.recording.togglePause()
        rig.now += 30
        rig.recorder.tick?()
        #expect(rig.recorder.capture.pauses == [true])
        #expect(rig.counter.pill?.state == .paused)
        #expect(rig.counter.pill?.elapsed == 10)

        rig.recording.togglePause()
        rig.now += 5
        rig.recorder.tick?()
        #expect(rig.recorder.capture.pauses == [true, false])
        #expect(rig.counter.pill?.state == .recording)
        #expect(rig.counter.pill?.elapsed == 15)
        await rig.cleanUp()
    }

    @Test func aClickLeavesARingOnlyWhileTheRecordingRuns() async throws {
        let rig = try Self.rig("record-clicks")
        rig.recording.begin(.display(1))
        await rig.recording.settled()

        rig.recorder.click?(CGPoint(x: 40, y: 50))
        #expect(rig.counter.rings == [CGPoint(x: 40, y: 50)])

        rig.recording.togglePause()
        rig.recorder.click?(CGPoint(x: 60, y: 70))
        #expect(rig.counter.rings.count == 1)
        await rig.cleanUp()
    }

    @Test func anAreaRecordingShowsItsOutlineAndStoppingSavesAndClearsUp() async throws {
        let rig = try Self.rig("record-stop")
        let area = CGRect(x: 10, y: 10, width: 200, height: 100)

        rig.recording.begin(.area(area))
        await rig.recording.settled()
        #expect(rig.counter.guides == [area])
        #expect(rig.counter.guideStyles == [.recording])
        #expect(rig.recorder.awake == 1 && rig.recorder.tick != nil && rig.recorder.click != nil)

        rig.recording.stopRecording()
        await rig.recording.settled()
        let model = try #require(rig.counter.preview)
        #expect(rig.recorder.capture.stops == 1)
        #expect(rig.recording.isIdle)
        #expect(rig.files().map(\.lastPathComponent) == ["Screen Recording 1970-01-01 at 00.16.40.mov"])
        #expect(model.preview.kind == .recording)
        #expect(model.preview.savedFile?.lastPathComponent == rig.files().first?.lastPathComponent)
        #expect(rig.recorder.awake == 0 && rig.recorder.tick == nil && rig.recorder.click == nil)
        #expect(rig.counter.live(.recordingPill) == 0 && rig.counter.live(.regionGuide) == 0)

        model.perform(.close)
        #expect(rig.hud.isIdle && rig.counter.live == 0)
        await rig.cleanUp()
    }

    @Test func aGIFRecordingExportsAGIF() async throws {
        let rig = try Self.rig("record-gif")
        rig.set("gif", RecordingOptions.Keys.format)

        rig.recording.begin(.display(1))
        await rig.recording.settled()
        rig.recording.stopRecording()
        await rig.recording.settled()

        #expect(rig.files().map(\.pathExtension) == ["gif"])
        #expect(rig.counter.preview?.preview.caption == nil)
        await rig.cleanUp()
    }

    @Test func aGIFCutShortAtItsFrameLimitKeepsTheWholeRecordingAndSaysSo() async throws {
        let rig = try Self.rig("record-gif-cut")
        rig.set("gif", RecordingOptions.Keys.format)
        rig.recorder.gifTruncated = true

        rig.recording.begin(.display(1))
        await rig.recording.settled()
        rig.recording.stopRecording()
        await rig.recording.settled()

        let model = try #require(rig.counter.preview)
        #expect(rig.files().map(\.pathExtension).sorted() == ["gif", "mov"])
        #expect(model.preview.savedFile?.pathExtension == "gif")
        #expect(model.preview.caption != nil)
        await rig.cleanUp()
    }

    @Test func aCopiedGIFCutShortPreviewsTheRescuedRecordingNotTheClipboardCopy() async throws {
        let rig = try Self.rig("record-gif-cut-copy")
        rig.set("gif", RecordingOptions.Keys.format)
        rig.set("1", RecordingOptions.Keys.opensEditor)
        rig.recorder.gifTruncated = true

        rig.recording.begin(.display(1))
        await rig.recording.settled()
        rig.recording.stopRecording()
        await rig.recording.settled()
        let answer = try #require(rig.recorder.trimmerAnswer)
        answer(.copy(RecordingTrim(duration: 5)))
        await rig.recording.settled()

        let model = try #require(rig.counter.preview)
        let rescued = try #require(model.preview.savedFile)
        #expect(rescued.pathExtension == "mov")
        #expect(rig.files().map(\.lastPathComponent) == [rescued.lastPathComponent])
        let kept = "The GIF stopped at its length limit, so the whole recording is kept as a video."
        #expect(model.preview.caption == String(localized: String.LocalizationValue(kept), table: "Tinykast"))
        await rig.cleanUp()
    }

    @Test func aGIFIsSizedByItsLongEdgeAndTimedInHundredths() {
        let plan = RecordingGIFPlan(longEdge: 600, frameRate: 12)
        let size = plan.size(for: CGSize(width: 1920, height: 1080))
        let small = plan.size(for: CGSize(width: 300, height: 200))

        #expect(size.width == 600 && size.height == 338)
        #expect(small.width == 300 && small.height == 200)
        #expect(plan.delay == 0.08)
        #expect(RecordingGIFPlan(longEdge: 999, frameRate: 99) == RecordingGIFPlan())
        #expect(plan.frameTimes(from: 0, to: 1).count == 12)
        #expect(plan.frameTimes(from: 2, to: 3).first == 2)
        #expect(plan.frameTimes(from: 0, to: 1000).count == RecordingGIFPlan.maximumFrames)
        #expect(plan.frameTimes(from: 3, to: 3).isEmpty)
        #expect(plan.truncates(from: 0, to: 1000) && !plan.truncates(from: 0, to: 100) && !plan.truncates(from: 3, to: 3))
    }

    @Test func framesBecomeALoopingGIFWithEveryFrameTimed() throws {
        let rig = try CaptureRig("record-gif-file")
        let file = rig.folder.appending(path: "frames.gif")
        let frames = try (0..<6).map { try CaptureTestImage.solid(60, 40, red: CGFloat($0) / 6, green: 0.2, blue: 0.8) }

        try RecordingGIFExporter.write(frames, delay: 0.08, to: file)
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let container = try #require(CGImageSourceCopyProperties(source, nil) as? [CFString: Any])
        let frame = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let loop = (container[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount]
        let delay = (frame[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFUnclampedDelayTime]

        #expect(CGImageSourceGetCount(source) == 6)
        #expect(loop as? Int == 0)
        #expect(delay as? Double == 0.08)
        #expect(throws: RecordingTarget.Failure.exportFailed) { try RecordingGIFExporter.write([], delay: 0.08, to: file) }
        try FileManager.default.removeItem(at: rig.folder)
    }

    @Test func aGIFMissingAFrameIsNotFinished() throws {
        let rig = try CaptureRig("record-gif-short")
        let writer = try #require(RecordingGIFExporter.Writer(url: rig.folder.appending(path: "short.gif"), frameCount: 2))

        writer.add(try CaptureTestImage.solid(20, 20), delay: 0.1)

        #expect(!writer.finish())
        try FileManager.default.removeItem(at: rig.folder)
    }

    @Test func aPausedSpanTakesNoRoomInTheFile() {
        var clock = RecordingPauseClock()

        clock.pause(at: 10)
        #expect(clock.fileTime(for: 12) == nil)
        #expect(clock.fileTime(for: 9) == 9)
        clock.resume(at: 15)
        #expect(clock.fileTime(for: 16) == 11)
        #expect(clock.length(at: 20) == 15)
        clock.pause(at: 20)
        #expect(clock.length(at: 25) == 15)
    }

    @Test func aSampleStampedInsideAFinishedPauseIsDroppedHoweverLateItArrives() {
        var clock = RecordingPauseClock()
        clock.pause(at: 10)
        clock.resume(at: 15)

        #expect(clock.fileTime(for: 12) == nil)
        #expect(clock.fileTime(for: 9) == 9 && clock.fileTime(for: 15) == 10)

        clock.pause(at: 20)
        clock.resume(at: 22)
        #expect(clock.fileTime(for: 21) == nil && clock.fileTime(for: 13) == nil)
        #expect(clock.fileTime(for: 18) == 13 && clock.fileTime(for: 30) == 23)
        #expect(clock.length(at: 30) == 23)
    }

    @Test func theClockShowsMinutesThenHours() {
        #expect(RecordingClock.text(0) == "0:00")
        #expect(RecordingClock.text(65) == "1:05")
        #expect(RecordingClock.text(3725) == "1:02:05")
        #expect(RecordingClock.text(-.infinity) == "0:00")
    }

    @Test func oneCommandStartsCancelsAndStops() {
        var state = RecordingState()
        let start = Date(timeIntervalSince1970: 0)

        let command1 = state.command()
        #expect(command1 == .begin)
        let picked2 = state.picked(countdown: true)
        #expect(picked2)
        #expect(state.pill == nil)
        let command3 = state.command()
        #expect(command3 == .cancelCountdown)
        let picked4 = state.picked(countdown: false)
        #expect(picked4 && state.pill == .starting)
        let command5 = state.command()
        #expect(command5 == .ignore)
        let togglePause6 = state.togglePause(at: start)
        #expect(togglePause6 == nil)
        let started7 = state.started(at: start)
        #expect(started7)
        let togglePause8 = state.togglePause(at: start.addingTimeInterval(4))
        #expect(togglePause8 == true)
        #expect(state.elapsed(at: start.addingTimeInterval(60)) == 4)
        let togglePause9 = state.togglePause(at: start.addingTimeInterval(10))
        #expect(togglePause9 == false)
        #expect(state.elapsed(at: start.addingTimeInterval(12)) == 6)
        let command10 = state.command()
        #expect(command10 == .stop && state.pill == .saving)
        let finished11 = state.finished()
        #expect(finished11)
    }

    @Test func thePillAnswersOnlyWhileThereIsSomethingToStop() {
        #expect(RecordingPillState.recording.buttonsEnabled && RecordingPillState.paused.buttonsEnabled)
        #expect(!RecordingPillState.starting.buttonsEnabled && !RecordingPillState.saving.buttonsEnabled)
        #expect(RecordingPillState.saving.showsSpinner && !RecordingPillState.recording.showsSpinner)
    }

    @Test func theClickRingGrowsFadesAndCentresOnTheClick() {
        #expect(ClickRing.diameter(progress: 0) == 14)
        #expect(ClickRing.diameter(progress: 1) == 46)
        #expect(ClickRing.diameter(progress: 9) == 46)
        #expect(ClickRing.opacity(progress: 0) == 1 && ClickRing.opacity(progress: 1) == 0)
        #expect(ClickRing.frame(around: CGPoint(x: 100, y: 100)) == CGRect(x: 74.5, y: 74.5, width: 51, height: 51))
    }

    @Test func recordingOptionsReadTheirStrings() {
        let stored = [
            RecordingOptions.Keys.format: "gif", RecordingOptions.Keys.gifLongEdge: "800",
            RecordingOptions.Keys.countdown: "5", RecordingOptions.Keys.showsClicks: "0",
            RecordingOptions.Keys.frameRate: "24",
        ]
        let options = RecordingOptions(read: { stored[$0] })

        #expect(options.format == .gif && options.gif.longEdge == 800 && options.gif.frameRate == 12)
        #expect(options.countdown == 5 && !options.showsClicks && options.frameRate == 60)
        #expect(RecordingOptions(read: { _ in nil }) == RecordingOptions())
    }

    @Test func scrolledCapturesJoinIntoOneTallPicture() throws {
        let page = try CaptureTestImage.rows(80, 600)
        func frame(_ top: Int) throws -> CGImage {
            try #require(page.cropping(to: CGRect(x: 0, y: top, width: 80, height: 200)))
        }
        var stitch = ScrollingStitch()

        let add12 = stitch.add(try frame(0))
        #expect(add12 == .started)
        let add13 = stitch.add(try frame(50))
        #expect(add13 == .appended(rows: 50))
        let add14 = stitch.add(try frame(50))
        #expect(add14 == .unchanged)
        let add15 = stitch.add(try frame(120))
        #expect(add15 == .appended(rows: 70))
        let add16 = stitch.add(try CaptureTestImage.solid(80, 200))
        #expect(add16 == .lost)

        let image = try #require(stitch.image())
        #expect(stitch.height == 320 && image.height == 320 && image.width == 80)
        #expect(PixelSampler.color(in: image, x: 40, y: 300) == PixelSampler.color(in: page, x: 40, y: 300))
    }
}
