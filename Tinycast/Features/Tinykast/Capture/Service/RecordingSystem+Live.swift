// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 89d2626's recorder service: the settle, the sleep hold, free space.

import AppKit
import AVFoundation
import UniformTypeIdentifiers

extension RecordingSystem {
    static let live = RecordingSystem(
        microphoneAccess: { await AVCaptureDevice.requestAccess(for: .audio) },
        displayUnderCursor: {
            (NSScreen.underCursor?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        },
        start: { target, options, file, excluded, ended in
            // The selection panels have just left; the stream starts once the server caught up.
            if case .display = target {} else { try await Task.sleep(for: .milliseconds(120)) }
            return try await ScreenRecordingCapture.start(target, options, file, excluded: excluded, ended: ended)
        },
        everySecond: { tick in
            let ticker = Task { @MainActor in
                while (try? await Task.sleep(for: .seconds(1))) != nil { tick() }
            }
            return { ticker.cancel() }
        },
        workFolder: { try workFolders.current() },
        abandonedWorkFolders: { workFolders.abandoned() },
        desktop: {
            try FileManager.default.url(for: .desktopDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        },
        keepAwake: {
            let activity = ProcessInfo.processInfo.beginActivity(
                options: .idleSystemSleepDisabled, reason: "Recording the screen")
            return { ProcessInfo.processInfo.endActivity(activity) }
        },
        freeBytes: { await availableBytes() },
        duration: { url in try await RecordingExporter.duration(url) },
        passthroughWorks: { url, container in await RecordingExporter.passthroughWorks(url, container) },
        export: { source, trim, plan, destination in
            try await RecordingExporter.export(source, trim, plan, destination)
        },
        exportGIF: { source, trim, plan, destination in
            try await RecordingGIFExporter.export(source, trim, plan, to: destination)
        },
        poster: { await RecordingGIFExporter.poster($0) },
        trim: { clip, duration, answer in
            let trimmer = RecordingTrimmer(clip: clip, duration: duration, answer: answer)
            return { trimmer.close() }
        },
        writeClipboard: { url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            // A GIF also travels as its bytes, so a chat field takes it without a file drop.
            if url.pathExtension == "gif",
                let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                size <= RecordingGIFPlan.clipboardByteLimit, let data = try? Data(contentsOf: url)
            {
                item.setData(data, forType: NSPasteboard.PasteboardType(UTType.gif.identifier))
            }
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.writeObjects([item])
        },
        reveal: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
        trash: { try? FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        watchClicks: { onClick in
            let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
                MainActor.assumeIsolated { onClick(NSEvent.mouseLocation) }
            }
            return { monitor.map(NSEvent.removeMonitor) }
        },
        excludedWindows: { CaptureWindows.excludedIDs() }
    )

    /// Keyed by bundle id, so a Dev build and the installed app never share clips.
    private static let workFolders = RecordingWorkFolder(root: FileManager.default.temporaryDirectory.appending(
        path: "\(Bundle.main.bundleIdentifier ?? "Tinykast")/Screen Recordings", directoryHint: .isDirectory))

    /// An unreadable volume never refuses a recording.
    @concurrent
    private static func availableBytes() async -> Int64 {
        let values = try? FileManager.default.temporaryDirectory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? .max
    }
}
