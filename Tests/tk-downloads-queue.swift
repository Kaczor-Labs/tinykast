import Foundation
import Testing

@testable import Tinycast

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DownloadsQueueTests {
    private let world: DownloadsWorld
    private let pill = RecordingPill()
    private let gates = GatedRunner.Gates()
    private let module: DownloadsModule

    init() throws {
        world = try DownloadsWorld("queue")
        module = DownloadsModule(context: world.context, environment: world.environment(), pill: pill)
    }

    /// The loaded downloads queue, with a runner of kind `gated` whose jobs end when the test says.
    private func started(reports: [Double] = [], failing: Set<String> = []) async throws -> DownloadQueue {
        world.enable(DownloadsModule.switchID)
        module.start()
        let queue = try await world.queue(module)
        queue.register(GatedRunner(kind: "gated", gates: gates, reports: reports, failing: failing))
        return queue
    }

    private func job(_ id: String, _ state: DownloadState, output: String? = nil) -> DownloadJob {
        DownloadJob(
            id: id, kind: "video", source: "https://example.com/\(id)", title: id, state: state, output: output,
            created: world.clock.now, finished: state.isFinished ? world.clock.now : nil)
    }

    @Test func everySwitchShipsOffAndFollowsTheMainOne() {
        let ids = DownloadsAddon.switches.map(\.id)
        #expect(DownloadsAddon.switches.allSatisfy { !$0.defaultEnabled })

        for id in ids where id != DownloadsModule.switchID { world.store.set(id, on: true) }

        #expect(ids.allSatisfy { !world.store.isEnabled($0) })
        #expect(Set(DownloadsAddon.commands.map(\.switchID)).isSubset(of: Set(ids)))
    }

    @Test func noModuleExistsWhileEverySwitchIsOff() {
        let host = TinykastHost(addons: [DownloadsAddon.self], defaults: world.defaults)

        host.start()

        #expect(host.slots[0].context.module == nil)
        #expect(host.launcherCommands.isEmpty)
        host.stop()
    }

    @Test func anIdleModuleShowsNothingAndStartsNoEngine() async throws {
        _ = try await started()
        defer { module.stop() }

        #expect(pill.shown.isEmpty)
        #expect(module.queue(.distill) == nil)
        #expect(!module.torrents.isRunning)
        #expect(world.feedback.shown.isEmpty)
    }

    @Test func jobsRunThreeAtATimeAndTheRestStartInTheOrderQueued() async throws {
        let queue = try await started()
        defer { module.stop() }

        queue.enqueue(kind: "gated", sources: ["a", "b", "c", "d", "e"])
        for source in ["a", "b", "c"] { await gates.begun(source) }
        #expect(queue.jobs.map(\.state) == [.running, .running, .running, .waiting, .waiting])
        #expect(Set(gates.started) == ["a", "b", "c"])

        gates.release("b")
        await gates.begun("d")
        #expect(gates.started.last == "d")
        #expect(queue.jobs.map(\.state) == [.running, .done, .running, .running, .waiting])

        gates.release("a")
        await gates.begun("e")
        #expect(gates.started == gates.started.prefix(3) + ["d", "e"])
    }

    @Test func thePillShowsEachPercentOnceAndOneResultPerBatch() async throws {
        let queue = try await started(reports: [0.101, 0.102, 0.103, 0.104])
        defer { module.stop() }

        queue.enqueue(kind: "gated", sources: ["a"])
        let line = await pill.nextProgress { $0.percent == 10 }
        #expect(line == .init(text: "a", percent: 10, target: .job(.downloads, queue.jobs[0].id)))

        await gates.begun("a")
        gates.release("a")
        let file = world.downloads.appending(path: "a.txt").path
        #expect(await pill.nextResult() == .init(text: "Saved a.txt", tone: .success, files: [file]))
        #expect(pill.progress.count { $0.percent == 10 } == 1)
        #expect(FileManager.default.fileExists(atPath: file))

        queue.enqueue(kind: "gated", sources: ["b"])
        await gates.begun("b")
        gates.release("b")
        #expect(await pill.nextResult()?.text == "Saved b.txt")
        #expect(pill.results.count == 2)
    }

    @Test func thePillsCancelEndsTheJobItNamesAndLeavesTheRest() async throws {
        let queue = try await started()
        defer { module.stop() }
        queue.enqueue(kind: "gated", sources: ["a", "b"])
        let line = try #require(await pill.nextProgress())
        #expect(line.target == .job(.downloads, queue.jobs[0].id))

        module.cancel(line.target)

        try #require(queue.jobs.map(\.state) == [.cancelled, .running])
        await gates.begun("b")
        gates.release("b")
        #expect(await pill.nextResult()?.text == "Saved b.txt")
    }

    @Test func cancelDownloadsEndsEveryRunningJobAndKeepsHeldDistillLinks() async throws {
        world.enable(DownloadsModule.distillSwitchID)
        let queue = try await started()
        defer { module.stop() }
        let distill = try await world.queue(module, .distill)
        queue.enqueue(kind: "gated", sources: ["a", "b", "c", "d"])
        world.clipboard = "https://example.com/later"
        module.perform(.addDistill)
        await gates.begun("a")

        module.perform(DownloadsModule.QueueCommand.cancelAll)

        try #require(queue.jobs.map(\.state) == [.cancelled, .cancelled, .cancelled, .cancelled])
        #expect(distill.jobs.map(\.state) == [.held])
        #expect(await pill.nextResult() == .init(text: "Cancelled", tone: .neutral))
        #expect(world.feedback.shown == ["Waiting for Distill: 1"])

        module.perform(DownloadsModule.QueueCommand.cancelAll)
        #expect(world.feedback.shown.last == "No Active Downloads")
    }

    @Test func aFailureIsSaidAtOnceWithItsReason() async throws {
        let queue = try await started(failing: ["a"])
        defer { module.stop() }
        queue.enqueue(kind: "gated", sources: ["a", "b"])
        for source in ["a", "b"] { await gates.begun(source) }

        gates.release("a")
        await world.feedback.said("a: boom")
        #expect(world.feedback.tones == [.danger])

        gates.release("b")
        #expect(await pill.nextResult()?.text == "Saved b.txt · 1 failed")
    }

    @Test func aCommandTakesEachCopiedLinkOnceAndSaysWhatIsMissing() async throws {
        let queue = try await started()
        defer { module.stop() }

        module.perform(.video)
        #expect(world.feedback.shown == ["No Web Links in Clipboard"])

        world.clipboard = "watch https://example.com/a and https://example.com/a, not example.org"
        module.perform(.audio)
        await world.feedback.said("https://example.com/a: yt-dlp is not installed. Install it with: brew install yt-dlp")
        #expect(queue.jobs.map(\.kind) == ["audio"])
        #expect(queue.jobs.map(\.state) == [.failed])
    }

    @Test func stoppingInterruptsWhatRunsAndWritesTheQueueBeforeItReturns() async throws {
        let queue = try await started()
        defer { module.stop() }
        queue.enqueue(kind: "gated", sources: ["a", "b", "c", "d"])
        await gates.begun("a")

        module.stop()

        let file = world.scratch.url.appending(path: "state/downloads.json")
        let saved = try JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: file))
        #expect(saved.map(\.state) == [.interrupted, .interrupted, .interrupted, .waiting])
        #expect(module.queue(.downloads) == nil)
        #expect(pill.dismissals == 1)
        #expect(pill.results.isEmpty)
        #expect(world.feedback.shown.isEmpty)
    }

    @Test func theListOffersEachRowOnlyWhatItsStateAllows() {
        let magnet = "magnet:?xt=urn:btih:\(String(repeating: "a", count: 40))&dn=Disk+Image"
        var torrent = TorrentJob(
            input: .magnet(magnet), infoHash: String(repeating: "a", count: 40), name: "Disk Image",
            started: world.clock.now)
        torrent.state = .failed("No peers found in 10 minutes.")

        let rows = DownloadsList.rows(
            downloads: [job("bad", .failed), job("ok", .done, output: "/tmp/ok.mp4"), job("run", .running)],
            distill: [job("held", .held)], torrents: [torrent])

        #expect(rows.filter { $0.section != .distill }.map(\.title) == ["run", "bad", "ok", "Disk Image"])
        #expect(
            rows.map(\.actions) == [
                [.cancel, .copyLink], [.retry, .copyLink, .remove], [.reveal, .copyLink, .remove],
                [.cancel, .copyLink], [.copyLink, .retry, .remove]
            ])
        #expect(rows.map(\.section) == [.downloads, .downloads, .downloads, .distill, .torrents])
        #expect(rows[2].files == ["/tmp/ok.mp4"])
        #expect(DownloadsList.countLine(rows) == "2 active · 2 failed")
    }

    @Test func aRowsActionsReachTheQueueAndClearingAsksOnce() async throws {
        let queue = try await started()
        defer { module.stop() }
        queue.enqueue(kind: "gated", sources: ["a", "b", "c"])
        for source in ["a", "b", "c"] { await gates.begun(source) }

        module.perform(.remove, on: module.rows[2])
        #expect(queue.jobs.count == 3)
        module.perform(.cancel, on: module.rows[2])
        #expect(queue.jobs.map(\.state) == [.running, .running, .cancelled])

        gates.release("a")
        gates.release("b")
        _ = await pill.nextResult()
        let saved = try #require(module.rows.first { $0.title == "a" })
        module.perform(.reveal, on: saved)
        module.perform(.copyLink, on: saved)
        #expect(world.revealed.map { $0.map(\.path) } == [[world.downloads.appending(path: "a.txt").path]])
        #expect(world.copied == ["a"])

        module.clear(module.rows)
        await world.feedback.asked("Remove 3 items from the list?")
        _ = await DownloadsTestSupport.value { queue.jobs.isEmpty ? true : nil }
        #expect(FileManager.default.fileExists(atPath: world.downloads.appending(path: "a.txt").path))
    }

    @Test func severalSourcesAtOnceBecomeOneCountedLine() {
        var model = DownloadsPillModel()
        var half = job("a", .running)
        half.progress = DownloadProgress(fraction: 0.5)
        var torrent = TorrentJob(input: .magnet("magnet:?x"), infoHash: "h", name: "Disk Image", started: world.clock.now)
        torrent.state = .downloading
        torrent.completed = 30
        torrent.total = 100

        let update = model.update(downloads: [half, job("b", .waiting)], distill: nil, torrents: [torrent])

        #expect(update.progress == .init(text: "3 downloads", percent: 40, target: .everything))
    }

    @Test func aTorrentThatOnlySharesIsSavedAndStaysOffThePill() {
        var model = DownloadsPillModel()
        var torrent = TorrentJob(input: .magnet("magnet:?x"), infoHash: "h", name: "Disk Image", started: world.clock.now)
        _ = model.update(downloads: [], distill: nil, torrents: [torrent])
        torrent.state = .sharing
        torrent.files = [URL(filePath: "/tmp/Disk Image.iso")]

        let update = model.update(downloads: [], distill: nil, torrents: [torrent])

        #expect(update.progress == nil)
        #expect(update.result == .init(text: "Saved Disk Image", tone: .success, files: ["/tmp/Disk Image.iso"]))
        #expect(model.update(downloads: [], distill: nil, torrents: [torrent]).result == nil)
    }

    @Test func aQueueThatGoesAwayWhileShowingIsSaidAsStopped() {
        var model = DownloadsPillModel()
        _ = model.update(downloads: [job("a", .running)], distill: nil, torrents: [])

        let update = model.update(downloads: nil, distill: nil, torrents: [])

        #expect(update.stopped)
        #expect(update.progress == nil)
    }
}
