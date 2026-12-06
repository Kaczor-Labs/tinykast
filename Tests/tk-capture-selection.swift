import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

struct CaptureSelectionTests {
    private static let frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
    private static let screen = CaptureSelection.Screen(id: 1, frame: frame, scale: 2)
    private static let window = ScreenshotWindow(id: 7, ownerPID: 1, frame: CGRect(x: 100, y: 100, width: 300, height: 200))

    private static func make(
        _ tool: CaptureTool, tools: [CaptureTool] = CaptureTool.allCases, lastRegion: CGRect? = nil
    ) -> CaptureSelection {
        CaptureSelection(
            screens: [screen], tools: tools, tool: tool, windows: [window], stills: [7], lastRegion: lastRegion)
    }

    private static func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    @Test func aDragBecomesARectOnItsDisplay() {
        var selection = Self.make(.screenshot)
        let rect = CGRect(x: 100, y: 100, width: 200, height: 150)

        selection.dragBegan(at: Self.point(100, 100))
        selection.dragMoved(to: Self.point(300, 250))

        #expect(selection.area == rect)
        #expect(selection.highlight == .area(rect))
        let dragEnded1 = selection.dragEnded(at: Self.point(300, 250))
        #expect(dragEnded1 == .finish(.request(.screenshot, .rect(rect))))
        #expect(!selection.isDragging)
    }

    @Test func spaceHeldMovesTheSelectionAtItsSize() throws {
        var selection = Self.make(.screenshot)
        selection.dragBegan(at: Self.point(100, 100))
        selection.dragMoved(to: Self.point(300, 250))

        let down = try #require(CaptureSelectionKeyMap.action(for: .space, context: selection.keyContext))
        #expect(down == .hold(true))
        let handle2 = selection.handle(down)
        #expect(handle2 == .none)
        selection.dragMoved(to: Self.point(350, 300))
        #expect(selection.area == CGRect(x: 150, y: 150, width: 200, height: 150))

        let up = try #require(CaptureSelectionKeyMap.action(for: .space, isDown: false, context: selection.keyContext))
        #expect(up == .hold(false))
        _ = selection.handle(up)
        selection.dragMoved(to: Self.point(400, 300))
        #expect(selection.area == CGRect(x: 150, y: 150, width: 250, height: 150))
    }

    @Test func spaceOutsideADragIsLeftAlone() {
        let selection = Self.make(.screenshot)

        #expect(CaptureSelectionKeyMap.action(for: .space, context: selection.keyContext) == nil)
    }

    @Test func aMovedSelectionStopsAtTheDisplayEdge() {
        var drag = CaptureSelectionDrag(at: Self.point(800, 600))
        drag.update(to: Self.point(950, 750), moving: false, in: Self.frame)

        drag.update(to: Self.point(1200, 900), moving: true, in: Self.frame)

        #expect(drag.rect(in: Self.frame) == CGRect(x: 850, y: 650, width: 150, height: 150))
    }

    @Test func shiftSquaresAndOptionGrowsFromTheCentre() {
        var drag = CaptureSelectionDrag(at: Self.point(400, 400))
        drag.update(to: Self.point(500, 440), moving: false, in: Self.frame)

        #expect(drag.rect([.square], in: Self.frame) == CGRect(x: 400, y: 400, width: 100, height: 100))
        #expect(drag.rect([.fromCentre], in: Self.frame) == CGRect(x: 300, y: 360, width: 200, height: 80))
    }

    @Test func aClickPicksTheWindowUnderItOrTheDisplay() {
        var selection = Self.make(.screenshot)

        selection.pointerMoved(to: Self.point(150, 150))
        #expect(selection.highlight == .window(Self.window.frame))
        selection.dragBegan(at: Self.point(150, 150))
        let dragEnded3 = selection.dragEnded(at: Self.point(151, 151))
        #expect(dragEnded3 == .finish(.request(.screenshot, .window(7))))

        selection.pointerMoved(to: Self.point(600, 600))
        #expect(selection.highlight == .display(1))
        selection.dragBegan(at: Self.point(600, 600))
        let dragEnded4 = selection.dragEnded(at: Self.point(600, 600))
        #expect(dragEnded4 == .finish(.request(.screenshot, .display(1))))
    }

    @Test func aRecordingAreaIsCutToEvenPixelsAndNeverTheBareDesktop() {
        var selection = Self.make(.recording)

        selection.dragBegan(at: Self.point(10, 10))
        selection.dragMoved(to: Self.point(110.75, 60.25))
        #expect(selection.area == CGRect(x: 10, y: 10, width: 100, height: 50))
        _ = selection.dragEnded(at: Self.point(110.75, 60.25))

        selection.dragBegan(at: Self.point(600, 600))
        let dragEnded5 = selection.dragEnded(at: Self.point(600, 600))
        #expect(dragEnded5 == .none)
    }

    @Test func theColorToolAnswersWithOnePixelAndNudgesInsideTheDisplay() {
        var selection = Self.make(.color)
        selection.pointerMoved(to: Self.point(10, 10))

        #expect(selection.loupeVisible)
        #expect(selection.highlight == .nothing)
        let handle6 = selection.handle(.copyColor)
        #expect(handle6 == .copyColor(Self.point(10, 10)))
        let handle7 = selection.handle(.nudge(dx: 1, dy: 0))
        #expect(handle7 == .warp(Self.point(10.5, 10)))
        let handle8 = selection.handle(.confirm)
        #expect(handle8 == .finish(.pixel(Self.point(10.5, 10))))

        selection.pointerMoved(to: Self.point(999.5, 0))
        let handle9 = selection.handle(.nudge(dx: 10, dy: 0))
        #expect(handle9 == .warp(Self.point(999.5, 0)))
    }

    @Test func scrollingNeedsADraggedArea() {
        var selection = Self.make(.scrolling)
        selection.pointerMoved(to: Self.point(600, 600))

        let handle10 = selection.handle(.confirm)
        #expect(handle10 == .none)
        selection.dragBegan(at: Self.point(600, 600))
        let dragEnded11 = selection.dragEnded(at: Self.point(600, 600))
        #expect(dragEnded11 == .none)

        let rect = CGRect(x: 500, y: 500, width: 200, height: 100)
        selection.dragBegan(at: rect.origin)
        let dragEnded12 = selection.dragEnded(at: Self.point(700, 600))
        #expect(dragEnded12 == .finish(.request(.scrolling, .rect(rect))))
    }

    @Test func keysPickToolsOnlyAmongTheEnabledOnes() {
        var context = CaptureSelectionKeyMap.Context(tools: [.screenshot, .color])

        #expect(CaptureSelectionKeyMap.action(for: .character("4"), context: context) == .tool(.color))
        #expect(CaptureSelectionKeyMap.action(for: .character("2"), context: context) == nil)
        #expect(CaptureSelectionKeyMap.action(for: .character("s"), context: context) == nil)
        #expect(CaptureSelectionKeyMap.action(for: .character("1"), command: true, context: context) == nil)
        #expect(CaptureSelectionKeyMap.action(for: .escape, context: context) == .cancel)
        #expect(CaptureSelectionKeyMap.action(for: .character("r"), context: context) == nil)
        #expect(CaptureSelectionKeyMap.action(for: .left, context: context) == nil)
        #expect(CaptureSelectionKeyMap.action(for: .character("c"), context: context) == nil)

        context = CaptureSelectionKeyMap.Context(loupeVisible: true, hasLastRegion: true)
        #expect(CaptureSelectionKeyMap.action(for: .character("S"), context: context) == .tool(.scrolling))
        #expect(CaptureSelectionKeyMap.action(for: .character("6"), context: context) == .tool(.code))
        #expect(CaptureSelectionKeyMap.action(for: .character("r"), context: context) == .repeatLast)
        #expect(CaptureSelectionKeyMap.action(for: .character("z"), context: context) == .toggleLoupe)
        #expect(CaptureSelectionKeyMap.action(for: .character("c"), context: context) == .copyColor)
        #expect(CaptureSelectionKeyMap.action(for: .left, context: context) == .nudge(dx: -1, dy: 0))
        #expect(CaptureSelectionKeyMap.action(for: .down, shift: true, context: context) == .nudge(dx: 0, dy: 10))

        context.isDragging = true
        #expect(CaptureSelectionKeyMap.action(for: .enter, context: context) == nil)
        #expect(CaptureSelectionKeyMap.action(for: .character("4"), context: context) == nil)
    }

    @Test func switchingToolsDropsTheDragAndShowsTheLoupeForColor() {
        var selection = Self.make(.screenshot)
        selection.dragBegan(at: Self.point(10, 10))

        let handle13 = selection.handle(.tool(.color))
        #expect(handle13 == .toolChanged)
        #expect(selection.tool == .color)
        #expect(!selection.isDragging)
        #expect(selection.loupeVisible)
        let handle14 = selection.handle(.tool(.color))
        #expect(handle14 == .none)
    }

    @Test func theLastAreaIsOfferedOnlyWhileADisplayHoldsIt() {
        let region = CGRect(x: 10, y: 10, width: 50, height: 50)
        var held = Self.make(.screenshot, lastRegion: region)
        let gone = Self.make(.screenshot, lastRegion: region.offsetBy(dx: 2000, dy: 0))

        let handle15 = held.handle(.repeatLast)
        #expect(handle15 == .finish(.request(.screenshot, .rect(region))))
        #expect(!gone.keyContext.hasLastRegion)
    }

    @Test func theLoupeSamplesAnOddSquareAndStaysOnTheDisplay() {
        #expect(CaptureLoupe.pixelsAcross(side: 132, zoom: 8) == 17)
        #expect(CaptureLoupe.pixelsAcross(side: 132, zoom: 12) == 11)
        #expect(CaptureLoupe.stepped(8, up: true) == 12)
        #expect(CaptureLoupe.stepped(24, up: true) == 24)
        #expect(CaptureLoupe.stepped(4, up: false) == 4)

        let pixel = CaptureLoupe.pixel(at: Self.point(10.4, 20.9), in: Self.frame, scale: 2, size: (2000, 1600))
        #expect(pixel.x == 20 && pixel.y == 41)
        let edge = CaptureLoupe.pixel(at: Self.point(5000, 5000), in: Self.frame, scale: 2, size: (2000, 1600))
        #expect(edge.x == 1999 && edge.y == 1599)
        #expect(CaptureLoupe.sampleRect(around: pixel, across: 17) == CGRect(x: 12, y: 33, width: 17, height: 17))

        let size = CGSize(width: 132, height: 164)
        #expect(CaptureLoupe.origin(pointer: Self.point(100, 100), size: size, in: Self.frame) == Self.point(116, 116))
        #expect(CaptureLoupe.origin(pointer: Self.point(950, 750), size: size, in: Self.frame) == Self.point(802, 570))
    }

    @Test func theScrollWheelZoomsOnlyAVisibleLoupe() {
        var selection = Self.make(.screenshot)

        selection.scrolled(up: true)
        #expect(selection.zoom == 8)
        _ = selection.handle(.toggleLoupe)
        selection.scrolled(up: true)
        #expect(selection.zoom == 12)
    }

    @Test func theBadgeReadsDevicePixelsAndQuartzFlipsToCocoa() {
        #expect(ScreenshotGeometry.badge(CGRect(x: 0, y: 0, width: 100.4, height: 50), scale: 2) == "201 × 100")
        #expect(
            ScreenshotGeometry.cocoaRect(fromQuartz: CGRect(x: 10, y: 20, width: 100, height: 50), primaryHeight: 800)
                == CGRect(x: 10, y: 730, width: 100, height: 50))
    }

    @Test func oneCaptureHoldsTheScreenAtATime() throws {
        var session = CaptureSession()
        let begun = session.begin()
        let first = try #require(begun)

        let again = session.begin()
        #expect(again == nil)
        session.end(UUID())
        #expect(session.isActive)
        session.end(first)
        #expect(!session.isActive)
    }

    @Test func aCountdownTicksDownToOneAndUnknownDelaysFallBack() {
        #expect(CaptureCountdown.ticks(3) == [3, 2, 1])
        #expect(CaptureCountdown.ticks(0).isEmpty)
        #expect(CaptureCountdown.delay(stored: "5", fallback: 3) == 5)
        #expect(CaptureCountdown.delay(stored: "7", fallback: 3) == 3)
    }

    @Test func preferencesParseTheirStringsAndDefaultWhenUnset() {
        let stored = [
            CapturePreferences.Key.destination: "both", CapturePreferences.Key.preview: "0",
            CapturePreferences.Key.previewSeconds: "4", CapturePreferences.Key.loupeZoom: "16",
            CapturePreferences.Key.lastRegion: CapturePreferences.string(CGRect(x: 1, y: 2, width: 30, height: 40)),
        ]
        let set = CapturePreferences(read: { stored[$0] })
        let unset = CapturePreferences(read: { _ in nil })

        #expect(set.destination == .both)
        #expect(!set.showsPreview)
        #expect(set.previewSeconds == 3)
        #expect(set.loupeZoom == 16)
        #expect(set.lastRegion == CGRect(x: 1, y: 2, width: 30, height: 40))
        #expect(unset.destination == .clipboard)
        #expect(unset.showsPreview)
        #expect(unset.loupeZoom == 8)
        #expect(unset.colorFormat == .hex)
        #expect(CapturePreferences.rect("1,2,0,4") == nil)
    }
}
