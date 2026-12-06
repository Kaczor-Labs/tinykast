import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension TinykastValueStore {
    /// A switch kept as "1" or "0", so the app's own process reads the same string.
    func captureFlag(_ key: String, default fallback: Bool = false) -> Binding<Bool> {
        Binding(
            get: {
                _ = self.revision
                return self.string(key).map { $0 == "1" } ?? fallback
            },
            set: { self.set($0 ? "1" : "0", for: key) })
    }

    /// A choice parsed by the same code the capture reads it with.
    func captureChoice<Value: Hashable>(
        _ key: String, read: @escaping @MainActor (CapturePreferences) -> Value,
        write: @escaping @MainActor (Value) -> String
    ) -> Binding<Value> {
        Binding(
            get: {
                _ = self.revision
                return read(CapturePreferences(read: self.string))
            },
            set: { self.set(write($0), for: key) })
    }

    func recordingChoice<Value: Hashable>(
        _ key: String, read: @escaping @MainActor (RecordingOptions) -> Value,
        write: @escaping @MainActor (Value) -> String
    ) -> Binding<Value> {
        Binding(
            get: {
                _ = self.revision
                return read(RecordingOptions(read: self.string))
            },
            set: { self.set(write($0), for: key) })
    }
}

/// Where captures are saved: the folder's name, a chooser, and a way back to the default.
struct CaptureFolderRow: View {
    let values: TinykastValueStore
    let key: String
    let title: String
    let fallback: String
    @State private var choosing = false

    var body: some View {
        let folder = values.revision >= 0 ? values.string(key).flatMap { $0.isEmpty ? nil : $0 } : nil
        LabeledContent {
            if folder != nil {
                Button(String(localized: "Reset", table: "Tinykast")) { values.set(nil, for: key) }
            }
            Button(String(localized: "Choose…", table: "Tinykast")) { choosing = true }
        } label: {
            Text(verbatim: title)
            Text(verbatim: folder.map { URL(filePath: $0).lastPathComponent } ?? fallback)
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { values.set(url.path(percentEncoded: false), for: key) }
        }
    }
}

struct CaptureDelayPicker: View {
    let title: String
    let selection: Binding<Int>

    var body: some View {
        Picker(title, selection: selection) {
            ForEach(CaptureCountdown.delays, id: \.self) { seconds in
                if seconds == 0 {
                    Text("None", tableName: "Tinykast").tag(seconds)
                } else {
                    Text("\(seconds) seconds", tableName: "Tinykast").tag(seconds)
                }
            }
        }
    }
}

struct ScreenshotsSettingsView: View {
    let values: TinykastValueStore
    private typealias Key = CapturePreferences.Key

    var body: some View {
        let preferences = values.revision >= 0 ? CapturePreferences(read: values.string) : CapturePreferences(read: { _ in nil })
        Picker(
            String(localized: "Screenshot destination", table: "Tinykast"),
            selection: values.captureChoice(Key.destination, read: \.destination, write: \.rawValue)
        ) {
            Text("Clipboard", tableName: "Tinykast").tag(ScreenshotDestination.clipboard)
            Text("File", tableName: "Tinykast").tag(ScreenshotDestination.file)
            Text("Clipboard and file", tableName: "Tinykast").tag(ScreenshotDestination.both)
        }
        CaptureFolderRow(
            values: values, key: Key.folder, title: String(localized: "Screenshot folder", table: "Tinykast"),
            fallback: String(localized: "Desktop", table: "Tinykast"))
        Toggle(isOn: values.captureFlag(Key.editAfterCapture)) {
            Text("Edit after capture", tableName: "Tinykast")
            Text("Open each new screenshot in the editor before it is copied or saved.", tableName: "Tinykast")
        }
        Toggle(isOn: values.captureFlag(Key.preview, default: true)) {
            Text("Show a preview after capture", tableName: "Tinykast")
            Text("A floating thumbnail with Copy, Save, Edit and Discard.", tableName: "Tinykast")
        }
        if preferences.showsPreview {
            Picker(
                String(localized: "Preview stays for", table: "Tinykast"),
                selection: values.captureChoice(Key.previewSeconds, read: \.previewSeconds) { String($0) }
            ) {
                ForEach(CapturePreview.dwells, id: \.self) { seconds in
                    if seconds == 0 {
                        Text("Until dismissed", tableName: "Tinykast").tag(seconds)
                    } else {
                        Text("\(seconds) seconds", tableName: "Tinykast").tag(seconds)
                    }
                }
            }
            Picker(
                String(localized: "Preview corner", table: "Tinykast"),
                selection: values.captureChoice(Key.previewCorner, read: \.previewCorner, write: \.rawValue)
            ) {
                Text("Bottom right", tableName: "Tinykast").tag(CapturePreviewPlacement.Corner.bottomRight)
                Text("Bottom left", tableName: "Tinykast").tag(CapturePreviewPlacement.Corner.bottomLeft)
                Text("Top right", tableName: "Tinykast").tag(CapturePreviewPlacement.Corner.topRight)
                Text("Top left", tableName: "Tinykast").tag(CapturePreviewPlacement.Corner.topLeft)
            }
        }
        CaptureDelayPicker(
            title: String(localized: "Screenshot delay", table: "Tinykast"),
            selection: values.captureChoice(Key.delay, read: \.delay) { String($0) })
        Toggle(isOn: values.captureFlag(Key.pointer)) {
            Text("Show the pointer in Capture Screen", tableName: "Tinykast")
        }
        Toggle(isOn: values.captureFlag(Key.loupe)) {
            Text("Start with the loupe", tableName: "Tinykast")
            Text("Press Z while selecting to show or hide it.", tableName: "Tinykast")
        }
    }
}

struct ScrollingCaptureSettingsView: View {
    let values: TinykastValueStore

    var body: some View {
        Toggle(isOn: values.captureFlag(CapturePreferences.Key.autoScroll)) {
            Text("Scroll automatically", tableName: "Tinykast")
            Text("Needs Accessibility access. Off, you scroll and the capture follows.", tableName: "Tinykast")
        }
    }
}

struct ScreenRecordingSettingsView: View {
    let values: TinykastValueStore
    private typealias Keys = RecordingOptions.Keys

    var body: some View {
        let options = values.revision >= 0 ? RecordingOptions(read: values.string) : RecordingOptions()
        Picker(
            String(localized: "Record as", table: "Tinykast"),
            selection: values.recordingChoice(Keys.format, read: \.format, write: \.rawValue)
        ) {
            Text("Video", tableName: "Tinykast").tag(RecordingFormat.video)
            Text("GIF", tableName: "Tinykast").tag(RecordingFormat.gif)
        }
        if options.format == .gif {
            Picker(
                String(localized: "GIF size", table: "Tinykast"),
                selection: values.recordingChoice(Keys.gifLongEdge, read: \.gif.longEdge) { String($0) }
            ) {
                ForEach(RecordingGIFPlan.longEdges, id: \.self) { Text(verbatim: "\($0) px").tag($0) }
            }
            Picker(
                String(localized: "GIF frame rate", table: "Tinykast"),
                selection: values.recordingChoice(Keys.gifFrameRate, read: \.gif.frameRate) { String($0) }
            ) {
                ForEach(RecordingGIFPlan.frameRates, id: \.self) { Text(verbatim: "\($0) fps").tag($0) }
            }
        } else {
            Picker(selection: values.recordingChoice(Keys.codec, read: \.codec, write: \.rawValue)) {
                Text(verbatim: "H.264").tag(RecordingOptions.Codec.h264)
                Text(verbatim: "HEVC").tag(RecordingOptions.Codec.hevc)
            } label: {
                Text("Video codec", tableName: "Tinykast")
                Text("HEVC files are smaller; H.264 plays everywhere.", tableName: "Tinykast")
            }
            Picker(
                String(localized: "File format", table: "Tinykast"),
                selection: values.recordingChoice(Keys.container, read: \.container, write: \.rawValue)
            ) {
                Text(verbatim: "MOV").tag(RecordingOptions.Container.mov)
                Text(verbatim: "MP4").tag(RecordingOptions.Container.mp4)
            }
        }
        Picker(
            String(localized: "Frame rate", table: "Tinykast"),
            selection: values.recordingChoice(Keys.frameRate, read: \.frameRate) { String($0) }
        ) {
            ForEach(RecordingOptions.frameRates, id: \.self) { Text(verbatim: "\($0) fps").tag($0) }
        }
        CaptureDelayPicker(
            title: String(localized: "Countdown", table: "Tinykast"),
            selection: values.recordingChoice(Keys.countdown, read: \.countdown) { String($0) })
        Toggle(isOn: values.captureFlag(Keys.systemAudio, default: true)) {
            Text("Record system audio", tableName: "Tinykast")
            Text("Sound from other apps.", tableName: "Tinykast")
        }
        Toggle(isOn: values.captureFlag(Keys.microphone)) {
            Text("Record microphone", tableName: "Tinykast")
            Text("Asks for Microphone access the first time.", tableName: "Tinykast")
        }
        Toggle(isOn: values.captureFlag(Keys.showsClicks, default: true)) {
            Text("Show clicks", tableName: "Tinykast")
            Text("A ring where the pointer clicks.", tableName: "Tinykast")
        }
        Toggle(isOn: values.captureFlag(Keys.opensEditor, default: true)) {
            Text("Trim before saving", tableName: "Tinykast")
            Text("Off saves each recording as soon as it stops.", tableName: "Tinykast")
        }
        CaptureFolderRow(
            values: values, key: Keys.folder, title: String(localized: "Recording folder", table: "Tinykast"),
            fallback: String(localized: "Desktop", table: "Tinykast"))
    }
}

struct ColorPickerSettingsView: View {
    let values: TinykastValueStore
    private typealias Key = CapturePreferences.Key

    var body: some View {
        let preferences = values.revision >= 0 ? CapturePreferences(read: values.string) : CapturePreferences(read: { _ in nil })
        Picker(
            String(localized: "Color format", table: "Tinykast"),
            selection: values.captureChoice(Key.colorFormat, read: \.colorFormat, write: \.rawValue)
        ) {
            Text(verbatim: "#RRGGBB").tag(ColorPickerFormat.hex)
            Text(verbatim: "rgb()").tag(ColorPickerFormat.rgb)
            Text(verbatim: "hsl()").tag(ColorPickerFormat.hsl)
            Text(verbatim: "SwiftUI Color()").tag(ColorPickerFormat.swiftUI)
        }
        if preferences.colorFormat == .hex {
            Toggle(isOn: values.captureFlag(Key.bareHex)) {
                Text("Copy hex without #", tableName: "Tinykast")
            }
        }
        let colors = ColorPickerHistory.colors(values.string(Key.recentColors) ?? "")
        ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
            let value = preferences.colorFormat.string(for: color, bareHex: preferences.bareHex)
            LabeledContent {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                } label: {
                    Text("Copy", tableName: "Tinykast")
                }
                .accessibilityLabel(Text("Copy \(value)", tableName: "Tinykast"))
            } label: {
                HStack(spacing: Theme.Spacing.sm) {
                    ColorSwatch(color: color)
                        .frame(width: Theme.Size.rowIcon, height: Theme.Size.rowIcon)
                    Text(verbatim: value)
                        .textSelection(.enabled)
                }
            }
        }
    }
}
