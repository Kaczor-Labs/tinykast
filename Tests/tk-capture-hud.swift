import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct CaptureHUDTests {
    private static let orange = ColorValue(red: 1, green: 0.5, blue: 0)

    private static func preview() -> CapturePreviewModel {
        CapturePreviewModel(preview: CapturePreview(kind: .screenshot), image: nil, scale: 2)
    }

    @Test func aToastIsBuiltShownForItsDwellAndReleased() async throws {
        let rig = try CaptureRig("hud-toast")

        rig.hud.swatch(Self.orange, "#FF8000")
        await CaptureManualSleep.settle()
        #expect(rig.counter.swatches == ["#FF8000"])
        #expect(rig.hud.ledger.isOpen(.toast) && rig.clock.requested == [CaptureHUDController.toastDwell])

        await rig.clock.fire()
        #expect(rig.counter.live == 0 && rig.hud.isIdle)
        await rig.cleanUp()
    }

    @Test func aNewToastReplacesTheOneBefore() async throws {
        let rig = try CaptureRig("hud-replace")

        rig.hud.swatch(Self.orange, "#FF8000")
        rig.hud.swatch(Self.orange, "#FF8001")
        await CaptureManualSleep.settle()

        #expect(rig.counter.opened[.toast] == 2 && rig.counter.closed[.toast] == 1)
        await rig.clock.fire()
        #expect(rig.counter.live == 0)
        await rig.cleanUp()
    }

    @Test func theCountdownShowsEachSecondThenLeavesBeforeTheCapture() async throws {
        let rig = try CaptureRig("hud-countdown")

        let counting = Task { await rig.hud.countdown(3) }
        await CaptureManualSleep.settle()
        #expect(rig.counter.countdown?.remaining == 3 && rig.hud.isCountingDown)
        await rig.clock.fire()
        #expect(rig.counter.countdown?.remaining == 2)
        await rig.clock.fire()
        #expect(rig.counter.countdown?.remaining == 1)
        await rig.clock.fire()
        #expect(rig.counter.live(.countdown) == 0)
        #expect(rig.clock.requested == [CaptureHUDController.settle])
        await rig.clock.fire()

        #expect(await counting.value)
        #expect(rig.hud.isIdle && !rig.hud.isCountingDown)
        await rig.cleanUp()
    }

    @Test func aSecondPressCancelsTheCountdownAndNoCountdownShowsNothing() async throws {
        let rig = try CaptureRig("hud-cancel")

        let counting = Task { await rig.hud.countdown(3) }
        await CaptureManualSleep.settle()
        rig.hud.cancelCountdown()
        await rig.clock.fire()
        #expect(await counting.value == false)
        #expect(rig.counter.live == 0 && rig.hud.isIdle)

        #expect(await rig.hud.countdown(0))
        #expect(rig.counter.opened[.countdown] == 1)
        await rig.cleanUp()
    }

    @Test func thePreviewWaitsWhileThePointerIsInside() async throws {
        let rig = try CaptureRig("hud-preview")
        let model = Self.preview()

        rig.hud.showPreview(model, corner: .topLeft, seconds: 3)
        await CaptureManualSleep.settle()
        #expect(rig.counter.corner == .topLeft && rig.clock.requested == [3])

        model.onHover(true)
        await rig.clock.fire()
        #expect(rig.counter.live(.preview) == 1)

        model.onHover(false)
        await CaptureManualSleep.settle()
        #expect(rig.clock.requested == [3])
        await rig.clock.fire()
        #expect(rig.counter.live(.preview) == 0 && rig.hud.isIdle)
        await rig.cleanUp()
    }

    @Test func aPreviewSetToStayNeverArmsATimer() async throws {
        let rig = try CaptureRig("hud-stay")
        let model = Self.preview()

        rig.hud.showPreview(model, corner: .bottomRight, seconds: 0)
        model.onHover(true)
        model.onHover(false)
        await CaptureManualSleep.settle()

        #expect(rig.clock.requested.isEmpty && rig.counter.live(.preview) == 1)
        rig.hud.dismiss(.preview)
        #expect(rig.hud.isIdle)
        await rig.cleanUp()
    }

    @Test func pinsStackAndCloseOneByOneOrTogether() async throws {
        let rig = try CaptureRig("hud-pins")
        let image = try CaptureTestImage.solid(20, 20)

        for _ in 0..<3 { rig.hud.pin(image, scale: 2, actions: CapturePinActions()) }
        #expect(rig.hud.pinCount == 3 && rig.hud.ledger.isOpen(.pin))

        rig.counter.pins[0].close()
        #expect(rig.hud.pinCount == 2 && rig.counter.closed[.pin] == 1)
        rig.counter.pins[1].closeAll()
        #expect(rig.hud.pinCount == 0 && rig.counter.closed[.pin] == 3 && rig.hud.isIdle)
        await rig.cleanUp()
    }

    @Test func theCopiedCardOpensItsLinkAndLeaves() async throws {
        let rig = try CaptureRig("hud-copied")
        let url = try #require(URL(string: "https://example.com/ticket"))
        var opened: [URL] = []

        rig.hud.showCopied(CaptureCopiedValue(value: url.absoluteString)) { opened.append($0) }
        await CaptureManualSleep.settle()
        #expect(rig.clock.requested == [CaptureCopiedValue.dwell])
        rig.counter.openCopied?(url)

        #expect(opened == [url])
        #expect(rig.counter.live(.copiedCard) == 0 && rig.hud.isIdle)
        await rig.cleanUp()
    }

    @Test func everySurfaceAnnouncesItselfExceptTheClickRing() async throws {
        let rig = try CaptureRig("hud-announce")
        var announced = 0
        rig.hud.onSurfacesChanged = { announced += 1 }

        rig.hud.swatch(Self.orange, "#FF8000")
        rig.hud.showPill(RecordingPillModel())
        rig.hud.message("Copied")
        #expect(announced == 3)
        rig.hud.clickRing(at: .zero)
        #expect(announced == 3 && rig.counter.rings == [.zero])
        rig.hud.note(.editor, open: true)
        #expect(announced == 4)
        rig.hud.note(.editor, open: false)
        #expect(announced == 4)
        await rig.cleanUp()
    }

    @Test func dismissingEverythingLeavesNothingBehind() async throws {
        let rig = try CaptureRig("hud-all")
        let region = CGRect(x: 10, y: 10, width: 100, height: 80)
        let image = try CaptureTestImage.solid(20, 20)

        let counting = Task { await rig.hud.countdown(3) }
        await CaptureManualSleep.settle()
        rig.hud.swatch(Self.orange, "#FF8000")
        rig.hud.showPill(RecordingPillModel())
        rig.hud.showScrolling(ScrollingCaptureModel(), region: region)
        rig.hud.showRegionGuide(region, .scrolling)
        rig.hud.showPreview(Self.preview(), corner: .bottomRight, seconds: 0)
        rig.hud.showCopied(CaptureCopiedValue(value: "Hello")) { _ in }
        rig.hud.clickRing(at: .zero)
        rig.hud.pin(image, scale: 2, actions: CapturePinActions())
        rig.hud.note(.selection, open: true)
        #expect(rig.counter.live == 9 && !rig.hud.isIdle)
        #expect(Set(rig.counter.opened.keys).count == 9)

        rig.hud.note(.selection, open: false)
        rig.hud.dismissAll()
        await rig.clock.fire()

        #expect(await counting.value == false)
        #expect(rig.counter.live == 0 && rig.hud.isIdle && rig.hud.pinCount == 0)
        #expect(rig.progressEnds == 1)
        await rig.cleanUp()
    }

    @Test func theLedgerCountsASurfaceOpenUntilItsLastCopyCloses() {
        var ledger = CaptureSurfaceLedger()

        ledger.opened(.pin)
        ledger.opened(.pin)
        ledger.closed(.pin)
        #expect(ledger.isOpen(.pin) && !ledger.isIdle)
        ledger.closed(.pin)
        ledger.closed(.pin)
        #expect(ledger.isIdle)
    }

    @Test func aScrollingModelLetsACancelWinOverDone() {
        let model = ScrollingCaptureModel()

        model.done()
        #expect(model.ending == .done)
        model.cancel()
        model.done()
        #expect(model.ending == .cancelled)
    }

    @Test func thePreviewSitsInItsCornerAndItsThumbnailNeverGrows() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 240, height: 200)
        let box = CGSize(width: 220, height: 140)

        #expect(CapturePreviewPlacement.origin(size, corner: .bottomRight, in: visible, inset: 20) == CGPoint(x: 740, y: 20))
        #expect(CapturePreviewPlacement.origin(size, corner: .topLeft, in: visible, inset: 20) == CGPoint(x: 20, y: 580))
        #expect(
            CapturePreviewPlacement.thumbnail(pixels: CGSize(width: 2000, height: 1000), scale: 2, in: box)
                == CGSize(width: 220, height: 110))
        #expect(
            CapturePreviewPlacement.thumbnail(pixels: CGSize(width: 100, height: 60), scale: 2, in: box)
                == CGSize(width: 50, height: 30))
    }

    @Test func aPinOpensAtASaneSizeAndCascades() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)

        #expect(
            CapturePinGeometry.size(pixels: CGSize(width: 4000, height: 2000), scale: 2, in: visible)
                == CGSize(width: 600, height: 300))
        #expect(
            CapturePinGeometry.size(pixels: CGSize(width: 40, height: 40), scale: 2, in: visible)
                == CGSize(width: 90, height: 90))
        let size = CGSize(width: 200, height: 100)
        let first = CapturePinGeometry.origin(index: 0, size: size, in: visible, step: 28)
        let second = CapturePinGeometry.origin(index: 1, size: size, in: visible, step: 28)
        #expect(first == CGPoint(x: 400, y: 350))
        #expect(second == CGPoint(x: 428, y: 322))
    }

    @Test func theScrollingBarSitsOutsideTheAreaItStitches() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 300, height: 40)

        let below = ScrollingCapturePanel.origin(size, beside: CGRect(x: 100, y: 200, width: 400, height: 300), in: visible)
        let above = ScrollingCapturePanel.origin(size, beside: CGRect(x: 100, y: 20, width: 400, height: 300), in: visible)
        let inside = ScrollingCapturePanel.origin(size, beside: visible, in: visible)

        let bars = [below, above, inside].map { CGRect(origin: $0, size: size) }
        #expect(bars[0].maxY <= 200 && bars[1].minY >= 320)
        #expect(bars.allSatisfy { visible.contains($0) } && bars[0].midX == 300 && bars[2].midX == 500)
    }
}
