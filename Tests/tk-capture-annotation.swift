import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Tinycast

struct CaptureAnnotationTests {
    private static func tap(_ document: inout AnnotationDocument, _ x: CGFloat, _ y: CGFloat) {
        let point = CGPoint(x: x, y: y)
        document.beginDrag(at: point)
        document.endDrag(at: point, isTap: true)
    }

    private static func drag(_ document: inout AnnotationDocument, _ tool: AnnotationTool, _ from: CGPoint, _ to: CGPoint) {
        document.pick(tool)
        document.beginDrag(at: from)
        document.continueDrag(to: to)
        document.endDrag(at: to, isTap: false)
        document.deselect()
    }

    private static func steps(_ document: AnnotationDocument) -> [String] {
        document.marks.filter { $0.tool == .counter }.map(\.text)
    }

    @Test func numberedStepsCountUpAndNeverRepeatAfterADelete() throws {
        var document = AnnotationDocument(image: try CaptureTestImage.solid(200, 120))
        document.pick(.counter)
        Self.tap(&document, 30, 30)
        Self.tap(&document, 80, 30)
        Self.tap(&document, 130, 30)
        #expect(Self.steps(document) == ["1", "2", "3"])
        #expect(document.marks[0].rect == CGRect(x: 17, y: 17, width: 26, height: 26))

        document.pick(.select)
        Self.tap(&document, 80, 30)
        document.deleteSelected()
        document.pick(.counter)
        Self.tap(&document, 160, 80)
        #expect(Self.steps(document) == ["1", "3", "4"])

        document.undo()
        #expect(Self.steps(document) == ["1", "3"])
    }

    @Test func aStepScalesWithTheCaptureAndPicksAReadableDigit() {
        #expect(AnnotationCounter.rect(at: CGPoint(x: 100, y: 100), scale: 2) == CGRect(x: 74, y: 74, width: 52, height: 52))
        #expect(AnnotationCounter.digitIsDark(on: .yellow))
        #expect(!AnnotationCounter.digitIsDark(on: .red))
    }

    @Test func aStepDrawsAFilledDiscOnThePicture() throws {
        let base = try CaptureTestImage.solid(200, 120)
        var document = AnnotationDocument(image: base)
        document.pick(.counter)
        Self.tap(&document, 100, 60)

        let image = try AnnotationRenderer.image(document.finished())
        let disc = try #require(PixelSampler.color(in: image, x: 90, y: 60))
        let outside = try #require(PixelSampler.color(in: image, x: 120, y: 60))

        #expect(disc.red > 0.7 && disc.green < 0.5)
        #expect(outside == ColorValue(red: 1, green: 1, blue: 1))
    }

    @Test func theToolsKeepTheirNumberKeys() {
        #expect(AnnotationTool.allCases.count == 10)
        #expect(AnnotationTool.select.number == 1)
        #expect(AnnotationTool.line.number == 9)
        #expect(AnnotationTool.counter.number == 0)
        #expect(AnnotationTool.line.joinsPoints && AnnotationTool.arrow.joinsPoints)
        #expect(AnnotationTool.counter.usesColor && !AnnotationTool.counter.usesStroke)
    }

    @Test func arrowsLinesAndShapesAreDrawnWhereTheyWereDragged() throws {
        var document = AnnotationDocument(image: try CaptureTestImage.solid(200, 120))
        Self.drag(&document, .line, CGPoint(x: 10, y: 20), CGPoint(x: 190, y: 20))
        Self.drag(&document, .arrow, CGPoint(x: 10, y: 60), CGPoint(x: 190, y: 60))
        Self.drag(&document, .rectangle, CGPoint(x: 20, y: 80), CGPoint(x: 180, y: 110))
        #expect(document.marks.map(\.tool) == [.line, .arrow, .rectangle])

        let image = try AnnotationRenderer.image(document.finished())
        let white = ColorValue(red: 1, green: 1, blue: 1)

        #expect(PixelSampler.color(in: image, x: 100, y: 20) != white)
        #expect(PixelSampler.color(in: image, x: 100, y: 60) != white)
        #expect(PixelSampler.color(in: image, x: 100, y: 80) != white)
        #expect(PixelSampler.color(in: image, x: 100, y: 95) == white)
        #expect(PixelSampler.color(in: image, x: 100, y: 40) == white)
    }

    @Test func aBlurAreaHidesItsPixelsAndLeavesTheRestExact() throws {
        let base = try CaptureTestImage.stripes(240, 160)
        var document = AnnotationDocument(image: base, seed: 3)
        Self.drag(&document, .pixelate, CGPoint(x: 40, y: 40), CGPoint(x: 160, y: 120))

        let image = try AnnotationRenderer.image(document.finished())
        let inside = try #require(PixelSampler.color(in: image, x: 100, y: 80))

        #expect(inside.red > 0.2 && inside.red < 0.8)
        #expect(PixelSampler.color(in: image, x: 200, y: 80) == PixelSampler.color(in: base, x: 200, y: 80))
    }

    @Test func theExportIsAPNGAtTheCapturesPixelsAndDensity() throws {
        var document = AnnotationDocument(image: try CaptureTestImage.solid(200, 120), scale: 2)
        document.pick(.counter)
        Self.tap(&document, 100, 60)

        let data = try AnnotationRenderer.png(document.finished())
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])

        #expect(CGImageSourceGetType(source) as String? == "public.png")
        #expect(image.width == 200 && image.height == 120)
        #expect(properties[kCGImagePropertyDPIWidth] as? Double == 144)
    }
}
