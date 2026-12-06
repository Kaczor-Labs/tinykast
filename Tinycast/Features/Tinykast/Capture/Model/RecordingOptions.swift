import Foundation

/// The recorder's preferences, read once per recording from the add-on's string store.
struct RecordingOptions: Equatable, Sendable {
    enum Codec: String, CaseIterable, Sendable { case h264, hevc }
    enum Container: String, CaseIterable, Sendable {
        case mov, mp4
        var fileExtension: String { rawValue }
    }

    static let frameRates = [30, 60]

    var systemAudio = true
    var microphone = false
    var codec = Codec.h264
    var container = Container.mov
    /// nil saves to the Desktop.
    var folder: String?
    var countdown = 3
    var frameRate = 60
    var format = RecordingFormat.video
    var gif = RecordingGIFPlan()
    /// Off saves straight to disk, with no trimmer in between.
    var opensEditor = true
    var showsClicks = true

    enum Keys {
        static let systemAudio = "capture.recording.systemAudio"
        static let microphone = "capture.recording.microphone"
        static let codec = "capture.recording.codec"
        static let container = "capture.recording.container"
        static let folder = "capture.recording.folder"
        static let countdown = "capture.recording.countdown"
        static let frameRate = "capture.recording.frameRate"
        static let format = "capture.recording.format"
        static let gifLongEdge = "capture.recording.gifLongEdge"
        static let gifFrameRate = "capture.recording.gifFrameRate"
        static let opensEditor = "capture.recording.opensEditor"
        static let showsClicks = "capture.recording.showsClicks"
    }

    init() {}

    init(read: (String) -> String?) {
        func flag(_ key: String, _ fallback: Bool) -> Bool { read(key).map { $0 == "1" } ?? fallback }
        systemAudio = flag(Keys.systemAudio, true)
        microphone = flag(Keys.microphone, false)
        codec = read(Keys.codec).flatMap(Codec.init(rawValue:)) ?? .h264
        container = read(Keys.container).flatMap(Container.init(rawValue:)) ?? .mov
        folder = read(Keys.folder).flatMap { $0.isEmpty ? nil : $0 }
        countdown = CaptureCountdown.delay(stored: read(Keys.countdown), fallback: 3)
        frameRate = read(Keys.frameRate).flatMap(Int.init).flatMap { Self.frameRates.contains($0) ? $0 : nil } ?? 60
        format = read(Keys.format).flatMap(RecordingFormat.init(rawValue:)) ?? .video
        gif = RecordingGIFPlan(
            longEdge: read(Keys.gifLongEdge).flatMap(Int.init) ?? 600,
            frameRate: read(Keys.gifFrameRate).flatMap(Int.init) ?? 12)
        opensEditor = flag(Keys.opensEditor, true)
        showsClicks = flag(Keys.showsClicks, true)
    }
}

/// macOS's own naming, so these sort beside the system's screen recordings.
enum RecordingFileName {
    static func name(date: Date, timeZone: TimeZone, fileExtension: String, collision: Int = 0) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stem = "Screen Recording \(formatter.string(from: date))"
        return (collision == 0 ? stem : "\(stem) (\(collision))") + "." + fileExtension
    }
}
