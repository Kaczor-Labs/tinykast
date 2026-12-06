// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 89d2626's capture engine: excluded windows left out, front to back.
// Window stills adapted from Vorssaint 1dca3339's capture engine: composited through the display.

import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

extension ScreenshotSystem {
    static let live = ScreenshotSystem(
        hasAccess: { CGPreflightScreenCaptureAccess() },
        requestAccess: { CGRequestScreenCaptureAccess() },
        freeze: { point, exclusion, pointer in
            try await freezeDisplays(
                under: point, excluding: exclusion, captureUI: CaptureWindows.excludedIDs(), pointer: pointer)
        },
        windows: windowsFrontToBack,
        freezeWindows: { chosen in try await freezeWindows(chosen) },
        captureArea: { rect, exclusion in
            try await area(rect, excluding: exclusion, captureUI: CaptureWindows.excludedIDs())
        },
        cursor: { CGEvent(source: nil)?.location ?? .zero },
        warpCursor: { CGWarpMouseCursorPosition($0) },
        clipboardChangeCount: { NSPasteboard.general.changeCount },
        writeClipboard: { data, file in write(data, file: file, to: .general) },
        writeText: { text in
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        },
        recognizeText: { image in
            try await ScreenTextRecognizer.lines(in: image, preferredLanguages: Locale.preferredLanguages)
        },
        detectCodes: { image in try await ScreenCodeReader.payloads(in: image) },
        openScreenRecordingSettings: {
            guard
                let url = URL(
                    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            else { return }
            NSWorkspace.shared.open(url)
        },
        desktop: {
            try FileManager.default.url(for: .desktopDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        },
        chooseSaveFile: { name in
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = name
            panel.canCreateDirectories = true
            // The editor floats; a panel at the normal level would open behind it.
            panel.level = .modalPanel
            NSApp.activate()
            return panel.runModal() == .OK ? panel.url : nil
        },
        select: { setup, copyColor, completion in
            let surface = CaptureSelectionSurface(setup: setup, copyColor: copyColor, completion: completion)
            return { surface.finish(nil) }
        },
        edit: { image, scale, finish in CaptureEditorPanel.open(image, scale: scale, finish: finish) },
        sampleColor: { completion in
            NSColorSampler().show { color in
                let value = color.flatMap(screenValue)
                Task { @MainActor in completion(value) }
            }
        },
        reveal: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
        open: { NSWorkspace.shared.open($0) },
        trash: { try? FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        scroll: { point, pixels in
            guard
                let event = CGEvent(
                    scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-pixels), wheel2: 0,
                    wheel3: 0)
            else { return }
            event.location = point
            event.post(tap: .cghidEventTap)
        }
    )

    /// PNG for every app, and the saved file beside it for those that want a file.
    @MainActor
    static func write(_ data: Data, file: URL?, to pasteboard: NSPasteboard) -> Bool {
        let item = NSPasteboardItem()
        guard item.setData(data, forType: .png) else { return false }
        if let file { item.setString(file.absoluteString, forType: .fileURL) }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    /// The system sampler answers in the display's space; formats state sRGB, so it converts.
    nonisolated static func screenValue(_ color: NSColor) -> ColorValue? {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        return ColorValue(red: srgb.redComponent, green: srgb.greenComponent, blue: srgb.blueComponent)
    }

    private static func configuration(pointer: Bool) -> SCScreenshotConfiguration {
        let configuration = SCScreenshotConfiguration()
        configuration.showsCursor = pointer
        configuration.ignoreShadows = true
        configuration.dynamicRange = .sdr
        return configuration
    }

    private static func ownWindows(
        in content: SCShareableContent, excluding exclusion: ScreenshotExclusion, captureUI: Set<UInt32>
    ) -> [SCWindow] {
        let unshared = unsharedWindowIDs()
        return content.windows.filter {
            exclusion.excludes(ScreenshotWindow(
                id: $0.windowID, ownerPID: $0.owningApplication?.processID ?? 0,
                bundleID: $0.owningApplication?.bundleIdentifier, frame: $0.frame, layer: $0.windowLayer,
                isShared: !unshared.contains($0.windowID), isCaptureUI: captureUI.contains($0.windowID)))
        }
    }

    @concurrent
    private static func freezeDisplays(
        under point: CGPoint?, excluding exclusion: ScreenshotExclusion, captureUI: Set<UInt32>, pointer: Bool
    ) async throws -> [ScreenshotFrozenDisplay] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let own = ownWindows(in: content, excluding: exclusion, captureUI: captureUI)
        var frozen: [ScreenshotFrozenDisplay] = []
        for display in content.displays where point.map(display.frame.contains) ?? true {
            try Task.checkCancellation()
            let output = try await SCScreenshotManager.captureScreenshot(
                contentFilter: SCContentFilter(display: display, excludingWindows: own),
                configuration: configuration(pointer: pointer))
            guard let image = output.sdrImage else { throw ScreenshotRequest.Failure.encodingFailed }
            frozen.append(ScreenshotFrozenDisplay(id: display.displayID, frame: display.frame, image: image))
        }
        return frozen
    }

    /// One area of one display as it is now, at the display's own pixel scale.
    @concurrent
    private static func area(
        _ rect: CGRect, excluding exclusion: ScreenshotExclusion, captureUI: Set<UInt32>
    ) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.frame.contains(rect) }) else {
            throw ScreenshotRequest.Failure.targetUnavailable
        }
        let filter = SCContentFilter(
            display: display, excludingWindows: ownWindows(in: content, excluding: exclusion, captureUI: captureUI))
        let scale = CGFloat(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        (configuration.width, configuration.height) = ScreenshotWindowCapture.pixelSize(of: rect, scale: scale)
        configuration.showsCursor = false
        configuration.colorSpaceName = CGColorSpace.sRGB
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    @concurrent
    private static func freezeWindows(_ chosen: [ScreenshotWindow]) async throws -> [UInt32: CGImage] {
        let frames = frameByID(chosen)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let windows = content.windows.filter { frames[$0.windowID] != nil }
        let byID = Dictionary(windows.map { ($0.windowID, $0) }) { first, _ in first }
        let images = await ScreenshotWindowCapture.stills(
            of: windows.map { ($0.windowID, $0.frame) }, chosen: frames, displays: content.displays, frame: \.frame,
            composited: { id, display in
                guard let window = byID[id] else { return nil }
                return await shot(of: display.frame, SCContentFilter(display: display, including: [window])) {
                    $0.ignoreShadowsDisplay = true
                }
            },
            isolated: { id in
                guard let window = byID[id] else { return nil }
                return await shot(of: window.frame, SCContentFilter(desktopIndependentWindow: window)) {
                    $0.captureResolution = .best
                    $0.ignoreShadowsSingleWindow = true
                    $0.ignoreGlobalClipSingleWindow = true
                }
            },
            framesAfter: { frameByID(await windowsFrontToBack()) })
        try Task.checkCancellation()
        return images
    }

    private static func frameByID(_ windows: [ScreenshotWindow]) -> [UInt32: CGRect] {
        Dictionary(windows.map { ($0.id, $0.frame) }) { first, _ in first }
    }

    /// A stream configuration: the screenshot one cannot unclip a window past a display edge.
    private static func shot(
        of frame: CGRect, _ filter: SCContentFilter, configure: (SCStreamConfiguration) -> Void
    ) async -> ScreenshotWindowCapture.Shot? {
        let scale = CGFloat(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        (configuration.width, configuration.height) = ScreenshotWindowCapture.pixelSize(of: frame, scale: scale)
        configuration.showsCursor = false
        configure(configuration)
        let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        return image.map { ($0, scale) }
    }

    /// Read from WindowServer, because AppKit's getter can keep answering none after a change.
    private static func unsharedWindowIDs() -> Set<UInt32> {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return Set((info as? [[String: Any]] ?? []).compactMap { entry in
            let sharing = (entry[kCGWindowSharingState as String] as? NSNumber)?.uint32Value
            guard sharing == CGWindowSharingType.none.rawValue else { return nil }
            return (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        })
    }

    @MainActor private static func windowsFrontToBack() -> [ScreenshotWindow] {
        let captureUI = CaptureWindows.excludedIDs()
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (info as? [[String: Any]] ?? []).compactMap { entry in
            guard let layer = entry[kCGWindowLayer as String] as? Int,
                let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            let sharing = (entry[kCGWindowSharingState as String] as? NSNumber)?.uint32Value
            return ScreenshotWindow(id: id, ownerPID: pid, frame: frame, layer: layer,
                                    alpha: entry[kCGWindowAlpha as String] as? Double ?? 1,
                                    isShared: sharing != CGWindowSharingType.none.rawValue,
                                    isCaptureUI: captureUI.contains(id))
        }
    }
}
