import Observation
import SwiftUI

/// Owns the downloads queue, the Distill queue and the torrents; each of the last two follows its own switch.
@MainActor
final class DownloadsModule: TinykastModule {
    enum Action: CaseIterable {
        case video, audio, transcript, webpage, addDistill, runDistill

        /// The job kind a copied link becomes in the downloads queue; nil for every other command.
        var kind: String? {
            switch self {
            case .video: MediaArguments.Format.video.kind
            case .audio: MediaArguments.Format.audio.kind
            case .transcript: TranscriptDownloadRunner.kind
            case .webpage: WebpageRunner.kind
            case .addDistill, .runDistill: nil
            }
        }

        var switchID: String {
            switch self {
            case .addDistill, .runDistill: DownloadsAddon.distillSwitchID
            default: DownloadsAddon.switchID
            }
        }
    }

    enum QueueCommand: CaseIterable {
        case show, cancelAll
    }

    /// Everything the module takes from the Mac; the suites hand in scratch folders and fakes.
    struct Environment {
        /// Read when a queue starts and again when a preference changes.
        var downloads: @MainActor () -> URL
        var queues: URL
        var tools: ToolLocator
        var clipboard: @MainActor () -> String
        var copy: @MainActor (String) -> Void = { _ in }
        var reveal: @MainActor ([URL]) -> Void = { _ in }
        /// Nil gives an engine that never starts, so a suite that ignores torrents needs nothing.
        var torrents: TorrentManager.Environment?
        /// The Mac's network interfaces, read when a download starts and while it shows the iPhone mark.
        var interfaces: @MainActor () -> [BondingInterface] = { [] }
        /// Nil never asks Launch Services who opens torrents.
        var defaultApp: TorrentDefaultHandler.System?
        /// Where a converted drop goes; a suite records it, so the user's Trash stays out of a test run.
        var trash: DistillNotes.Trash = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
        /// Scratch audio for Distill; each run removes its own folder when it ends.
        var work = FileManager.default.temporaryDirectory.appending(path: "Tinykast Distill", directoryHint: .isDirectory)
    }

    let downloads: DownloadsQueueController
    let distill: DownloadsQueueController
    let torrents: TorrentManager
    var torrentPicker: Task<Void, Never>?
    let bonding: BondingState
    let defaultApp: TorrentDefaultHandler?
    private let drops: DistillDropWatcher
    private let hud: DownloadsHUD
    private let pill: TinykastHUDPill<DownloadsPillContent>?
    private let actions: DownloadsPillActions
    private var window: AppWindowController?
    private var valuesToken: UUID?
    let context: TinykastContext
    let environment: Environment
    private(set) var running = false
    private var active = (downloads: false, distill: false, torrents: false)

    /// `pill` stands in for the app's own in a suite; nil asks the host for one.
    init(
        context: TinykastContext, environment: Environment,
        pill: (any TinykastPillPresenting<DownloadsPillContent>)? = nil
    ) {
        self.context = context
        self.environment = environment
        let feedback = context.feedback
        let report: @MainActor (String) -> Void = { feedback.message($0, .danger) }
        let folder = environment.downloads()
        downloads = DownloadsQueueController(
            file: environment.queues.appending(path: "downloads.json"), destination: folder,
            tools: environment.tools, report: report)
        distill = DownloadsQueueController(
            file: environment.queues.appending(path: "distill.json"), destination: DownloadsFolders.distill(in: folder),
            maxConcurrent: 1, tools: environment.tools, report: report)
        let bonding = BondingState(interfaces: environment.interfaces, now: context.now)
        self.bonding = bonding
        drops = DistillDropWatcher(values: context.values, now: context.now, distill: distill)
        var engine = environment.torrents ?? .init(downloads: environment.downloads)
        engine.downloads = environment.downloads
        engine.extraArguments = { [context] in
            bonding.startTorrents(enabled: context.isEnabled(DownloadsAddon.bondingSwitchID))
        }
        torrents = TorrentManager(
            environment: engine, now: context.now,
            keepSharing: { [context] in context.isEnabled(DownloadsAddon.keepSharingSwitchID) })
        defaultApp = environment.defaultApp.map {
            TorrentDefaultHandler(values: context.values, system: $0, report: report)
        }
        let actions = DownloadsPillActions()
        self.actions = actions
        let render: @MainActor (DownloadsPillContent) -> TinykastPillFace = { content in
            var dwells = false
            if case .result = content { dwells = true }
            return TinykastPillFace(
                view: AnyView(DownloadsPillView(content: content, actions: actions)), dwells: dwells, interactive: true)
        }
        let own = pill == nil ? context.services.hud?.pill(dwell: DownloadsPillActions.resultDwell, render: render) : nil
        self.pill = own
        hud = DownloadsHUD(
            downloads: downloads, distill: distill, torrents: torrents, bonding: bonding, pill: pill ?? own,
            message: feedback.message)
    }

    func start() {
        guard !running else { return }
        running = true
        actions.cancel = { [weak self] in self?.cancel($0) }
        actions.reveal = { [environment] in environment.reveal($0.map { URL(filePath: $0) }) }
        actions.open = { [weak self] in self?.perform(.show) }
        valuesToken = context.values.observe { [weak self] in self?.preferencesChanged() }
        hud.start()
        follow()
    }

    /// Ends every process group and writes both queues before it returns, so a quit loses neither.
    func stop(reason: TinykastStopReason) {
        guard running else { return }
        running = false
        if let valuesToken { context.values.removeObserver(valuesToken) }
        valuesToken = nil
        hud.stop()
        window?.close()
        window = nil
        if active.downloads { downloads.stop() }
        if active.distill { stopDistill() }
        // A quit cannot wait for a tidy engine stop, and keeps the default-app role for the next launch.
        stopTorrents(immediately: reason == .terminating)
        defaultApp?.follow(enabled: context.isEnabled(DownloadsAddon.torrentsSwitchID))
        active = (false, false, false)
    }

    func perform(_ action: Action) {
        guard running, context.isEnabled(action.switchID) else { return }
        if action == .runDistill { return runDistill() }
        if action == .transcript, let queue = downloads.queue,
           queue.jobs.contains(where: { $0.kind == TranscriptDownloadRunner.kind && $0.state == .held }) {
            queue.release(TranscriptDownloadRunner.kind)
            return
        }
        let links = DownloadsLinks.urls(in: environment.clipboard())
        if links.isEmpty {
            return context.feedback.message(String(localized: "No Web Links in Clipboard", table: "Tinykast"), .danger)
        }
        if action == .addDistill { return addDistill(links) }
        guard let kind = action.kind, !downloads.accept(kind: kind, sources: links) else { return }
        context.feedback.message(String(localized: "Downloads is starting. Try again.", table: "Tinykast"), .neutral)
    }

    func perform(_ command: QueueCommand) {
        guard running else { return }
        switch command {
        case .show:
            if window == nil {
                window = context.services.makeWindow?(
                    String(localized: "Downloads", table: "Tinykast"), DownloadsWindowView.initialSize,
                    "TinykastDownloadsWindow")
            }
            window?.show { DownloadsWindowView(module: self) }
        case .cancelAll:
            cancel(.everything)
        }
    }

    /// Ends what the pill or a command names; a held Distill link stays held, since it never started.
    func cancel(_ target: DownloadsPillModel.Target) {
        guard running else { return }
        switch target {
        case .job(let queue, let id):
            self.queue(queue)?.cancel(id)
        case .torrents:
            torrents.cancelAll()
        case .everything:
            let queues = DownloadsPillModel.Queue.allCases.compactMap(queue)
            let due = queues.flatMap { queue in queue.jobs.filter(\.state.isDue).map { (queue, $0.id) } }
            guard !due.isEmpty || torrents.hasActiveJobs else {
                return context.feedback.message(String(localized: "No Active Downloads", table: "Tinykast"), .neutral)
            }
            for (queue, id) in due { queue.cancel(id) }
            torrents.cancelAll()
        }
    }

    func queue(_ queue: DownloadsPillModel.Queue) -> DownloadQueue? {
        queue == .downloads ? downloads.queue : distill.queue
    }

    /// Holds new links until Run Distill; a link already held, waiting or running is not added twice.
    private func addDistill(_ links: [String]) {
        let pending = Set(distill.queue?.jobs.filter { !$0.state.isFinished }.map(\.source) ?? [])
        let fresh = links.filter { !pending.contains($0) }
        guard distill.accept(kind: DistillRunner.kind, sources: fresh, held: true) else { return distillStarting() }
        let held = distill.queue?.jobs.count { $0.state == .held } ?? 0
        context.feedback.message(
            fresh.isEmpty
                ? String(localized: "Already in Distill", table: "Tinykast")
                : String(localized: "Waiting for Distill: \(held)", table: "Tinykast"), .success)
    }

    /// Starts the held links, and tries again any dropped file that failed.
    private func runDistill() {
        guard let queue = distill.queue else { return distillStarting() }
        let held = queue.jobs.contains { $0.state == .held }
        if held { queue.release(DistillRunner.kind) }
        drops.rescan(retryFailed: true) { [weak self] added in
            guard !held, added == 0 else { return }
            self?.context.feedback.message(
                String(localized: "No Links Waiting for Distill", table: "Tinykast"), .neutral)
        }
    }

    private func stopDistill() {
        drops.stop()
        distill.stop()
    }

    private func distillStarting() {
        context.feedback.message(String(localized: "Distill is starting. Try again.", table: "Tinykast"), .neutral)
    }

    func switchesChanged() { follow() }

    /// The downloads queue runs with the module; Distill and torrents follow their own switches.
    private func follow() {
        guard running else { return }
        let enabled = (
            downloads: true, distill: context.isEnabled(DownloadsAddon.distillSwitchID),
            torrents: context.isEnabled(DownloadsAddon.torrentsSwitchID))
        if enabled.downloads != active.downloads { downloads.start(configure: configure) }
        if enabled.distill != active.distill {
            if enabled.distill { distill.start(configure: configureDistill) } else { stopDistill() }
        }
        if enabled.torrents != active.torrents {
            if enabled.torrents { torrents.start() } else { stopTorrents(immediately: false) }
        }
        defaultApp?.follow(enabled: enabled.torrents)
        active = enabled
    }

    /// A new folder serves the jobs that start after it; a torrent session keeps the one it began with.
    private func preferencesChanged() {
        guard running else { return }
        let folder = environment.downloads()
        downloads.destination = folder
        distill.destination = DownloadsFolders.distill(in: folder)
    }

    private func stopTorrents(immediately: Bool) {
        torrentPicker?.cancel()
        torrentPicker = nil
        torrents.stop(immediately: immediately)
    }

    private func configureDistill(_ queue: DownloadQueue) {
        queue.register(DistillRunner(
            workDirectory: environment.work,
            transcribe: context.services.transcribe,
            timestamps: { [context] in context.isEnabled(DownloadsAddon.timestampsSwitchID) },
            holdRemaining: { [weak queue] in queue?.hold(DistillRunner.kind) },
            notes: { [context, trash = environment.trash] in
                DistillNotes.folder(in: context.values).map {
                    DistillNotes(folder: $0, saved: context.now(), trash: trash)
                }
            },
            dropFolder: { [context] in DistillNotes.dropFolder(in: context.values) }))
        drops.start()
    }

    private func configure(_ queue: DownloadQueue) {
        let context = context
        let bonding = bonding
        let wanted: @MainActor @Sendable () -> Bool = { context.isEnabled(DownloadsAddon.bondingSwitchID) }
        for format in [MediaArguments.Format.video, .audio] {
            queue.register(MediaDownloadRunner(format: format, aria2Enabled: {
                context.isEnabled(DownloadsAddon.aria2SwitchID)
            }, bonding: .init(
                begin: { bonding.startDownload($0, enabled: wanted()) },
                end: { bonding.endDownload($0) })))
        }
        let speech = DistillRunner(
            workDirectory: environment.work, transcribe: context.services.transcribe,
            timestamps: { false }, holdRemaining: {})
        queue.register(TranscriptDownloadRunner(transcribeAudio: { [weak queue] source, context in
            do {
                return try await speech.transcript(of: source, times: false, notes: nil, context: context)
            } catch DistillFailure.unavailable {
                await queue?.hold(TranscriptDownloadRunner.kind)
                throw DownloadRunPause(detail: DistillFailure.unavailable.localizedDescription)
            } catch DistillFailure.busy {
                throw MediaFailure(detail: String(
                    localized: "Dictation is in use. Choose Download Transcript when it is free.",
                    table: "Tinykast"))
            }
        }))
        queue.register(WebpageRunner())
    }
}
