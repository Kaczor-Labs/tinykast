import Foundation
import Testing

@testable import Tinycast

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DownloadsDistillTests {
    /// Answers the runner's "is this folder still watched?" in the order given, then keeps the last.
    @MainActor
    private final class Watched {
        private var answers: [URL?]
        init(_ answers: [URL?]) { self.answers = answers }
        func next() -> URL? { answers.count > 1 ? answers.removeFirst() : answers.first.flatMap { $0 } }
    }

    @MainActor
    private final class FakeDictation: TinykastTranscribing {
        var isDictating = false
        private(set) var userStarted: (@MainActor () async -> Void)?
        private(set) var prepared = 0
        let entered = AsyncStream<Void>.makeStream()
        private let gate = AsyncStream<Void>.makeStream()

        func onUserStart(_ hook: @escaping @MainActor () async -> Void) { userStarted = hook }
        func prepareModel() async throws { prepared += 1 }

        func transcribe(
            _ audioURL: URL, language: String?, isInterrupted: @escaping @MainActor @Sendable () -> Bool
        ) async throws -> String {
            entered.continuation.yield()
            for await _ in gate.stream {}
            try Task.checkCancellation()
            return "text"
        }
    }

    private static let page = """
        <html><head><title>ignored</title><style>p { color: red }</style></head>
        <body><h1>Field Notes</h1><p>Rain &amp; wind.</p><script>track()</script></body></html>
        """
    private static let note = """
        ---
        title: "Field Notes"
        source: "Field Notes.html"
        saved: 2023-11-14
        ---

        # Field Notes

        Rain & wind.

        """

    private let world: DownloadsWorld
    private let notes: URL

    init() throws {
        world = try DownloadsWorld("distill")
        notes = world.scratch.url.appending(path: "Notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
    }

    private var now: Date { world.clock.now }
    private var listing: [String] { (try? FileManager.default.contentsOfDirectory(atPath: notes.path).sorted()) ?? [] }

    private var distillNotes: DistillNotes {
        DistillNotes(folder: notes, saved: now, timeZone: .gmt, trash: { [trashed = world.trashed] in try trashed.take($0) })
    }

    private func entry(_ name: String, file: UInt64 = 1, size: UInt64 = 10) -> DistillDrop.Entry {
        .init(path: notes.appending(path: name).path, stamp: .init(file: file, size: size, modified: now))
    }

    private func plan(
        _ entries: [DistillDrop.Entry], jobs: [DownloadJob] = [], seen: [String: DistillDrop.Sighting] = [:],
        existing: [String: UInt64]? = [:], after seconds: TimeInterval = 0, retryFailed: Bool = false
    ) -> DistillDrop.Plan {
        DistillDrop.plan(
            entries, jobs: jobs, seen: seen, existing: existing, now: now + seconds, retryFailed: retryFailed)
    }

    /// Writes `name` into the Markdown folder and converts it as a queued drop would be.
    private func convert(
        _ name: String, _ data: Data, watched: [URL?]? = nil, notes custom: DistillNotes? = nil,
        changedTo later: Data? = nil
    ) async throws -> URL {
        let file = notes.appending(path: name)
        try data.write(to: file)
        let stamp = DistillDrop.stamp(at: file.path)
        if let later { try later.write(to: file) }
        let answers = Watched(watched ?? [notes])
        let runner = DistillRunner(
            workDirectory: world.scratch.url.appending(path: "work"), transcribe: { _ in "" }, timestamps: { false },
            holdRemaining: {}, dropFolder: { answers.next() })
        return try await runner.convert(
            file, stamp: stamp, notes: custom ?? distillNotes, times: false,
            context: DownloadRunContext(destination: world.downloads, tools: world.tools))
    }

    @Test func theFirstLookAtAFolderConvertsNothingEverAfter() {
        let first = plan([entry("old.pdf", file: 7)], existing: nil)
        #expect(first.ready.isEmpty)
        #expect(first.recheck == nil)
        #expect(first.existing == [entry("old.pdf").path: 7])

        let renamed = plan([entry("renamed.pdf", file: 7)], existing: first.existing, after: 3600, retryFailed: true)
        #expect(renamed.ready.isEmpty)
        #expect(renamed.existing == [entry("renamed.pdf").path: 7])
    }

    @Test func aNewFileIsConvertedOnlyAfterThirtySecondsUnchanged() {
        let file = entry("new.pdf", file: 9)
        let first = plan([file])
        #expect(first.ready.isEmpty)
        #expect(first.recheck == now + 30)

        #expect(plan([file], seen: first.seen, after: 29).ready.isEmpty)
        #expect(plan([file], seen: first.seen, after: 30).ready == [file])

        let grown = plan([entry("new.pdf", file: 9, size: 99)], seen: first.seen, after: 31)
        #expect(grown.ready.isEmpty)
        #expect(grown.recheck == now + 61)
    }

    @Test func notesHiddenFilesLinksAndOtherTypesAreNeverConverted() {
        let entries = [
            entry("note.md", file: 1), entry(".partial.pdf", file: 2), entry("archive.zip", file: 3),
            DistillDrop.Entry(path: notes.appending(path: "link.pdf").path, stamp: nil)
        ]

        let first = plan(entries)

        #expect(first.seen.isEmpty)
        #expect(first.recheck == nil)
        #expect(plan(entries, seen: first.seen, after: 600, retryFailed: true).ready.isEmpty)
    }

    @Test func aQueuedFileIsNotQueuedTwiceAndAFailedOneWaitsForRunDistill() throws {
        let file = entry("talk.mp3", file: 4)
        let stamp = try #require(file.stamp)
        let seen = [file.path: DistillDrop.Sighting(stamp: stamp, since: now - 60)]
        let failed = DownloadJob(
            id: "1", kind: DistillRunner.kind, source: file.path, title: "talk", state: .failed, created: now,
            encodedOptions: try DownloadJob.encode(stamp))
        var running = failed
        running.state = .running

        #expect(plan([file], jobs: [failed], seen: seen).ready.isEmpty)
        #expect(plan([file], jobs: [failed], seen: seen, retryFailed: true).ready == [file])
        #expect(plan([file], jobs: [running], seen: seen, retryFailed: true).ready.isEmpty)
        #expect(plan([entry("talk.mp3", file: 5)], jobs: [failed], seen: [:], after: 0).recheck == now + 30)
    }

    @Test func aQueuedFileOutsideTheWatchedFolderIsAnOrphan() {
        let inside = DownloadJob(id: "in", kind: DistillRunner.kind, source: entry("a.pdf").path, title: "a", created: now)
        let nested = DownloadJob(
            id: "nested", kind: DistillRunner.kind, source: notes.appending(path: "sub/b.pdf").path, title: "b",
            created: now)
        let link = DownloadJob(id: "link", kind: DistillRunner.kind, source: "https://example.com", title: "c", created: now)

        #expect(DistillDrop.orphans([inside, nested, link], kind: DistillRunner.kind, folder: notes) == ["nested"])
        #expect(DistillDrop.orphans([inside, nested, link], kind: DistillRunner.kind, folder: nil) == ["in", "nested"])
        #expect(DistillDrop.isDirectlyInside(notes.appending(path: "sub/../a.pdf").path, notes))
    }

    @Test func aDroppedHTMLFileBecomesANoteAndGoesToTheTrash() async throws {
        let note = try await convert("Field Notes.html", Data(Self.page.utf8))

        #expect(note.lastPathComponent == "Field Notes.md")
        #expect(try String(contentsOf: note, encoding: .utf8) == Self.note)
        #expect(world.trashed.names == ["Field Notes.html"])
        #expect(listing == ["Field Notes.md"])
    }

    @Test func aDroppedPDFBecomesANoteThroughPDFKit() async throws {
        let pdf = try DownloadsTestSupport.pdf(pages: [["Quarterly Report", "Revenue grew 12 percent."], ["# Appendix"]])

        let note = try await convert("report.pdf", pdf)

        let text = try String(contentsOf: note, encoding: .utf8)
        #expect(text.hasPrefix("---\ntitle: \"report\"\nsource: \"report.pdf\"\nsaved: 2023-11-14\n---\n\n"))
        #expect(text.contains("Quarterly Report"))
        #expect(text.contains("Revenue grew 12 percent."))
        #expect(text.contains("\\# Appendix"))
        #expect(world.trashed.names == ["report.pdf"])
    }

    @Test func aFileThatChangedAfterItWasQueuedIsLeftAlone() async throws {
        await #expect(throws: DistillFailure.changed) {
            try await convert("Field Notes.html", Data(Self.page.utf8), changedTo: Data("<p>Still being written</p>".utf8))
        }

        #expect(world.trashed.names.isEmpty)
        #expect(listing == ["Field Notes.html"])
    }

    @Test func turningConvertOffOrMovingTheFolderStopsAQueuedFile() async throws {
        let elsewhere = world.scratch.url.appending(path: "Elsewhere", directoryHint: .isDirectory)

        for watched in [nil, elsewhere] {
            await #expect(throws: CancellationError.self) {
                try await convert("Field Notes.html", Data(Self.page.utf8), watched: [watched])
            }
        }

        #expect(world.trashed.names.isEmpty)
        #expect(listing == ["Field Notes.html"])
    }

    @Test func theFolderIsAskedAgainJustBeforeTheOriginalIsTrashed() async throws {
        await #expect(throws: CancellationError.self) {
            try await convert("Field Notes.html", Data(Self.page.utf8), watched: [notes, nil])
        }

        #expect(world.trashed.names.isEmpty)
        #expect(listing == ["Field Notes.html"])
    }

    @Test func aNoteIsRemovedWhenItsOriginalCannotBeTrashed() async throws {
        var refusing = distillNotes
        refusing.trash = { _ in throw CocoaError(.fileWriteNoPermission) }

        await #expect(throws: CocoaError.self) {
            try await convert("Field Notes.html", Data(Self.page.utf8), notes: refusing)
        }

        #expect(listing == ["Field Notes.html"])
    }

    @Test func aFileWithNothingToReadKeepsItsOriginal() async throws {
        await #expect(throws: DistillFailure.unreadable) {
            try await convert("empty.html", Data("<script>track()</script>".utf8))
        }
        await #expect(throws: DistillFailure.unreadable) {
            try await convert("scan.pdf", try DownloadsTestSupport.pdf(pages: [[]]))
        }

        #expect(world.trashed.names.isEmpty)
        #expect(listing == ["empty.html", "scan.pdf"])
    }

    @Test func aFileDroppedIntoTheMarkdownFolderIsConvertedOnceItHasSettled() async throws {
        let old = notes.appending(path: "already-here.html")
        try Data("<p>Old</p>".utf8).write(to: old)
        world.defaults.set(notes.path, forKey: DistillNotes.folderKey)
        world.defaults.set(true, forKey: DistillNotes.convertKey)
        world.enable(DownloadsAddon.switchID, DownloadsAddon.distillSwitchID)
        let pill = RecordingPill()
        let module = DownloadsModule(context: world.context, environment: world.environment(), pill: pill)
        module.start()
        defer { module.stop(reason: .disabled) }
        let queue = try await world.queue(module, .distill)
        let nothing = "No Links Waiting for Distill"

        module.perform(.runDistill)
        await world.feedback.said(nothing)
        try Data(Self.page.utf8).write(to: notes.appending(path: "Field Notes.html"))
        module.perform(.runDistill)
        await world.feedback.said(nothing, times: 2)

        world.clock.now += DistillDrop.settle - 1
        module.perform(.runDistill)
        await world.feedback.said(nothing, times: 3)
        #expect(queue.jobs.isEmpty)

        world.clock.now += 1
        module.perform(.runDistill)
        let done = try #require(await DownloadsTestSupport.value { queue.jobs.first { $0.state.isFinished } })

        #expect(done.state == .done, "\(done.detail ?? "")")
        #expect(world.trashed.names == ["Field Notes.html"])
        #expect(listing == ["Field Notes.md", "already-here.html"])
        #expect(await pill.nextResult()?.text == "Saved Field Notes.md")
    }

    @Test func distillHoldsLinksUntilRunAndRefusesAPrivateOne() async throws {
        world.enable(DownloadsAddon.switchID, DownloadsAddon.distillSwitchID)
        let module = DownloadsModule(context: world.context, environment: world.environment(), pill: RecordingPill())
        module.start()
        defer { module.stop(reason: .disabled) }
        let queue = try await world.queue(module, .distill)
        let router = "http://\(DownloadsTestSupport.ipv4(192, 168, 1, 1))/router"
        world.clipboard = router

        module.perform(.addDistill)
        module.perform(.addDistill)
        #expect(world.feedback.shown == ["Waiting for Distill: 1", "Already in Distill"])
        #expect(queue.jobs.map(\.state) == [.held])

        module.perform(.runDistill)
        await world.feedback.said("\(router): Private and loopback addresses cannot be saved as webpages.")
        #expect(queue.jobs.map(\.state) == [.failed])
    }

    @Test func aTranscriptionYieldsToTheUsersOwnDictation() async throws {
        let dictation = FakeDictation()
        let runner = TinykastTranscriptionRunner(dictation: dictation)
        let audio = URL(filePath: "/tmp/audio.wav")

        let ours = Task { try await runner.transcribe(audio) }
        var entered = dictation.entered.stream.makeAsyncIterator()
        _ = await entered.next()
        await dictation.userStarted?()
        await #expect(throws: TinykastTranscribeError.busy) { try await ours.value }

        dictation.isDictating = true
        await #expect(throws: TinykastTranscribeError.busy) { try await runner.transcribe(audio) }
        #expect(dictation.prepared == 1)
    }
}
