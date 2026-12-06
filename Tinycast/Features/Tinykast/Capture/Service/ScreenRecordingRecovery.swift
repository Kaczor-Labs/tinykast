import AVFoundation

/// Where a clip goes when its export cannot run: whole, under a free name, in the first folder.
enum RecordingRescue {
    @concurrent
    static func keep(_ clip: URL, in folders: [URL], date: Date, timeZone: TimeZone) async -> URL? {
        for folder in folders {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = freeName(in: folder, date: date, timeZone: timeZone, fileExtension: clip.pathExtension)
            if (try? FileManager.default.moveItem(at: clip, to: destination)) != nil { return destination }
        }
        return nil
    }

    static func freeName(in folder: URL, date: Date, timeZone: TimeZone, fileExtension: String) -> URL {
        var collision = 0
        while true {
            let url = folder.appending(path: RecordingFileName.name(
                date: date, timeZone: timeZone, fileExtension: fileExtension, collision: collision))
            if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { return url }
            collision += 1
        }
    }
}

/// Runs when the recorder turns on: clips a quit left in its work folder reach the user.
@MainActor
final class ScreenRecordingRecovery {
    private let context: TinykastContext
    private let system: RecordingSystem
    private let timeZone: TimeZone
    private let recovered: @MainActor (URL) async -> Void
    private var moving: Task<Void, Never>?

    init(
        context: TinykastContext, system: RecordingSystem, timeZone: TimeZone = .current,
        recovered: @escaping @MainActor (URL) async -> Void
    ) {
        self.context = context
        self.system = system
        self.timeZone = timeZone
        self.recovered = recovered
    }

    func start() {
        let abandoned = system.abandonedWorkFolders()
        guard !abandoned.isEmpty else { return }
        let clips = abandoned.flatMap(RecordingWorkFolder.clips)
        let chosen = RecordingOptions(read: context.values.string).folder
            .map { URL(filePath: $0, directoryHint: .isDirectory) }
        let folders = [chosen, (try? system.desktop())].compactMap { $0 }
        let (date, zone) = (context.now(), timeZone)
        moving = Task {
            var kept: [URL] = []
            for clip in clips {
                if await isStub(clip) {
                    try? FileManager.default.removeItem(at: clip)
                    continue
                }
                if let url = await RecordingRescue.keep(clip, in: folders, date: date, timeZone: zone) {
                    kept.append(url)
                }
            }
            abandoned.forEach(RecordingWorkFolder.removeIfEmpty)
            guard let last = kept.last, !Task.isCancelled else { return }
            await recovered(last)
        }
    }

    /// A quit before the first fragment leaves a file that is not a movie yet, or one that reads 0.
    private func isStub(_ clip: URL) async -> Bool {
        do {
            return try await system.duration(clip) <= 0
        } catch let error as AVError {
            return error.code == .fileFailedToParse
        } catch {
            return false
        }
    }

    func stop() {
        moving?.cancel()
        moving = nil
    }

    /// Waits out the moves in hand, so a suite never sleeps.
    func settled() async { await moving?.value }
}
