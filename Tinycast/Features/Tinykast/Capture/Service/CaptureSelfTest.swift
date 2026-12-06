#if DEBUG
    import AppKit
    import CoreImage
    import CoreText
    import ImageIO

    /// A Debug-only end-to-end run of the capture pipelines on made-up pictures, asked by env.
    @MainActor
    enum CaptureSelfTest {
        static let variable = "TINYKAST_CAPTURE_SELFTEST"
        static let codePayload = "https://example.com/tinykast-self-test"
        static let phrase = "TINYKAST CAPTURE 4821"

        static func runIfAsked(_ coordinator: CaptureCoordinator) {
            guard let path = ProcessInfo.processInfo.environment[variable], !path.isEmpty else { return }
            Task {
                let report = await run(coordinator.hud, folder: URL(filePath: path).deletingLastPathComponent())
                let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                try? data?.write(to: URL(filePath: path))
            }
        }

        static func run(_ hud: CaptureHUDController, folder: URL) async -> [String: Any] {
            var report: [String: Any] = [:]
            var memory = ["start": footprint() / 1024]
            report["text"] = await textAndCodes()
            memory["afterText"] = footprint() / 1024
            report["annotation"] = annotation(folder.appending(path: "annotated.png"))
            report["gif"] = gif(folder.appending(path: "frames.gif"))
            report["color"] = color()
            memory["afterExports"] = footprint() / 1024
            report["hud"] = await surfaces(hud)
            report["footprintKB"] = memory
            return report
        }

        private static func textAndCodes() async -> [String: Any] {
            guard let both = picture(text: phrase, code: codePayload), let plain = picture(text: phrase, code: nil)
            else { return ["passed": false] }
            let lines = (try? await ScreenTextRecognizer.lines(in: both, preferredLanguages: ["en-US"])) ?? []
            let text = ScreenText.join(lines)
            let codes = (try? await ScreenCodeReader.payloads(in: both)) ?? []
            let plainCodes = (try? await ScreenCodeReader.payloads(in: plain)) ?? []
            let copyText = try? CaptureTextRead.text.value(text: text, codes: codes)
            let scan = try? CaptureTextRead.code.value(text: nil, codes: codes)
            var plainScanFails = false
            do { _ = try CaptureTextRead.code.value(text: phrase, codes: plainCodes) } catch { plainScanFails = true }
            let passed =
                copyText?.contains(phrase) == true && copyText?.contains(codePayload) == false
                && scan == codePayload && plainScanFails
            return [
                "copyText": copyText ?? "", "scan": scan ?? "", "plainScanFails": plainScanFails, "passed": passed,
            ]
        }

        private static func annotation(_ file: URL) -> [String: Any] {
            guard let base = picture(text: phrase, code: nil) else { return ["passed": false] }
            var document = AnnotationDocument(image: base, scale: 2, seed: 7)
            func drag(_ tool: AnnotationTool, _ from: CGPoint, _ to: CGPoint) {
                document.pick(tool)
                document.beginDrag(at: from)
                document.continueDrag(to: to)
                document.endDrag(at: to, isTap: from == to)
            }
            drag(.arrow, CGPoint(x: 40, y: 300), CGPoint(x: 300, y: 340))
            drag(.rectangle, CGPoint(x: 320, y: 280), CGPoint(x: 520, y: 360))
            drag(.pixelate, CGPoint(x: 30, y: 30), CGPoint(x: 330, y: 110))
            drag(.counter, CGPoint(x: 560, y: 60), CGPoint(x: 560, y: 60))
            drag(.counter, CGPoint(x: 600, y: 120), CGPoint(x: 600, y: 120))
            let steps = document.marks.filter { $0.tool == .counter }.map(\.text)
            guard let data = try? AnnotationRenderer.png(document.finished()), (try? data.write(to: file)) != nil,
                let source = CGImageSourceCreateWithData(data as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return ["passed": false, "steps": steps] }
            // Beside the digit, which is as white as the page under it.
            let changed = PixelSampler.color(in: image, x: 544, y: 60) != PixelSampler.color(in: base, x: 544, y: 60)
            let passed = image.width == base.width && image.height == base.height && steps == ["1", "2"] && changed
            return [
                "bytes": data.count, "width": image.width, "height": image.height, "marks": document.marks.count,
                "steps": steps, "passed": passed,
            ]
        }

        private static func gif(_ file: URL) -> [String: Any] {
            let plan = RecordingGIFPlan(longEdge: 420, frameRate: 12)
            let size = plan.size(for: CGSize(width: 840, height: 480))
            let frames = (0..<12).compactMap { frame(index: $0, width: size.width, height: size.height) }
            guard (try? RecordingGIFExporter.write(frames, delay: plan.delay, to: file)) != nil,
                let source = CGImageSourceCreateWithURL(file as CFURL, nil)
            else { return ["passed": false] }
            let count = CGImageSourceGetCount(source)
            let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return [
                "frames": count, "bytes": bytes, "width": size.width, "height": size.height,
                "passed": count == 12 && bytes > 0,
            ]
        }

        private static func color() -> [String: Any] {
            let color = ColorValue(red: 1, green: 0.5, blue: 0)
            let values = ColorPickerFormat.allCases.map { $0.string(for: color) }
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("tinykast.capture.selftest"))
            pasteboard.clearContents()
            pasteboard.setString(values[0], forType: .string)
            let pasted = pasteboard.string(forType: .string)
            pasteboard.releaseGlobally()
            return [
                "values": values, "bare": ColorPickerFormat.hex.string(for: color, bareHex: true),
                "pasted": pasted ?? "", "passed": pasted == "#FF8000" && values.count == 4,
            ]
        }

        /// Every HUD is put up once and taken down; what matters is that nothing of them is left.
        private static func surfaces(_ hud: CaptureHUDController) async -> [String: Any] {
            func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            let existing = NSApp.windows
            let before = (windows: visibleWindows(), memory: footprint())
            guard let image = picture(text: phrase, code: nil) else { return ["passed": false] }
            let region = CGRect(x: 200, y: 200, width: 400, height: 300)
            let counting = Task { await hud.countdown(1) }
            hud.swatch(ColorValue(red: 1, green: 0.5, blue: 0), "#FF8000")
            hud.showPill(RecordingPillModel())
            hud.showScrolling(ScrollingCaptureModel(), region: region)
            hud.showRegionGuide(region, .recording)
            hud.showPreview(
                CapturePreviewModel(preview: CapturePreview(kind: .screenshot), image: image, scale: 2),
                corner: .bottomRight, seconds: 0)
            hud.showCopied(CaptureCopiedValue(value: codePayload)) { _ in }
            hud.clickRing(at: CGPoint(x: 300, y: 300))
            hud.pin(image, scale: 2, actions: CapturePinActions())
            await pause(0.4)
            let opened = (windows: visibleWindows(), isIdle: hud.isIdle, memory: footprint())
            let counted = await counting.value
            hud.dismissAll()
            await pause(1.5)
            let left = NSApp.windows.filter { window in !existing.contains { $0 === window } }
            let after = footprint()
            await pause(10)
            return [
                "windowsBefore": before.windows, "windowsOpen": opened.windows, "windowsLeft": left.count,
                "visibleWindowsLeft": left.count { $0.isVisible }, "countdownFinished": counted,
                "footprintBeforeKB": before.memory / 1024, "footprintOpenKB": opened.memory / 1024,
                "footprintAfterKB": after / 1024, "footprintSettledKB": footprint() / 1024, "idleAfter": hud.isIdle,
                "passed": opened.windows >= before.windows + 8 && !opened.isIdle && left.isEmpty && hud.isIdle,
            ]
        }

        private static func visibleWindows() -> Int { NSApp.windows.count { $0.isVisible } }

        private static func footprint() -> UInt64 {
            var usage = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
                }
            }
            return result == 0 ? usage.ri_phys_footprint : 0
        }

        /// A white page with a line of dark text and, when asked, a QR code beside it.
        private static func picture(text: String, code: String?) -> CGImage? {
            let width = 720, height = 400
            guard
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 36, nil)
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(
                    string: text, attributes: [.font: font, .foregroundColor: NSColor.black]))
            context.textPosition = CGPoint(x: 40, y: 320)
            CTLineDraw(line, context)
            if let code, let filter = CIFilter(name: "CIQRCodeGenerator") {
                filter.setValue(Data(code.utf8), forKey: "inputMessage")
                filter.setValue("M", forKey: "inputCorrectionLevel")
                if let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
                    let rendered = CIContext().createCGImage(output, from: output.extent)
                {
                    context.interpolationQuality = .none
                    context.draw(rendered, in: CGRect(x: 40, y: 30, width: 240, height: 240))
                }
            }
            return context.makeImage()
        }

        private static func frame(index: Int, width: Int, height: Int) -> CGImage? {
            guard
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.setFillColor(CGColor(red: CGFloat(index) / 12, green: 0.3, blue: 0.8, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: index * width / 12, y: height / 3, width: width / 12, height: height / 3))
            return context.makeImage()
        }
    }
#endif
