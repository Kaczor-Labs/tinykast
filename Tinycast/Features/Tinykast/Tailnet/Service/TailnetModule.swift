import Observation
import SwiftUI

/// Owns the send queue and the receiver, each while its own switch is on; idle, Send holds nothing.
@MainActor
final class TailnetModule: TinykastModule {
    enum Source: Sendable {
        case selection, clipboard, file
    }

    /// Asks which device gets the files; nil when the user closed the picker.
    typealias Pick = @MainActor (_ peers: [TailnetPeer], _ fileCount: Int) async -> TailnetPeer?

    let context: TinykastContext
    private let system: TailnetSystem
    private let receive: TailnetReceiveSystem
    private let sender: TailnetSender
    private let receiver: TailnetReceiver
    private let pill: TinykastHUDPill<TailnetPillContent>?
    private let buttons: TailnetPillButtons
    private let picker: TailnetPicker?
    private let pick: Pick
    private var preparing: Task<Void, Never>?
    private var operation = UUID()
    private(set) var running = false
    private(set) var isSendActive = false
    private(set) var isReceiveActive = false
    private var valuesToken: UUID?
    private var retryToken: UUID?
    private var receiveFolder: String?

    /// `pill` and `pick` stand in for the app's own in a suite; nil asks the host for them.
    init(
        context: TinykastContext, system: TailnetSystem, receive: TailnetReceiveSystem,
        pill: (any TinykastPillPresenting<TailnetPillContent>)? = nil, pick: Pick? = nil
    ) {
        self.context = context
        self.system = system
        self.receive = receive
        let buttons = TailnetPillButtons()
        self.buttons = buttons
        let render: @MainActor (TailnetPillContent) -> TinykastPillFace = { content in
            TinykastPillFace(
                view: AnyView(TailnetPillView(
                    content: content, cancel: { buttons.cancel() },
                    reveal: { urls in
                        receive.reveal(urls)
                        buttons.dismiss()
                    },
                    open: { url in
                        receive.open(url)
                        buttons.dismiss()
                    })),
                dwells: !content.isRunning, interactive: content.takesClicks)
        }
        let own = pill == nil ? context.services.hud?.pill(dwell: TailnetPillButtons.resultDwell, render: render) : nil
        buttons.dismiss = { [weak own] in own?.dismiss() }
        self.pill = own
        let picker = pick == nil ? TailnetPicker(makeWindow: context.services.makeWindow) : nil
        self.picker = picker
        self.pick = pick ?? { peers, count in await picker?.pick(from: peers, fileCount: count) }
        sender = TailnetSender(system: system, pill: pill ?? own)
        let values = context.values
        receiver = TailnetReceiver(system: receive, pill: pill ?? own, feedback: context.feedback) {
            FilePublisher.destination(chosen: values.string(TailnetAddon.receiveFolderKey), fallback: receive.downloads)
        }
    }

    var isSending: Bool { sender.isSending }

    func start() {
        guard !running else { return }
        running = true
        buttons.cancel = { [weak self] in self?.cancel() }
        sender.onChange = { [weak self] in self?.publishAvailability() }
        receiver.onReceived = { [weak self] in self?.publishAvailability() }
        receiver.isPillBusy = { [weak self] in self?.sender.isSending == true }
        receiver.onStatus = { [weak self] in self?.context.values.set($0?.stored, for: TailnetAddon.receiveStatusKey) }
        follow()
    }

    func prepareForTermination() async {
        system.terminateAll()
        receive.terminateAll()
    }

    func switchesChanged() { follow() }

    /// Ends every child's process group before it returns, so a quit or a switch leaves no orphan.
    func stop(reason: TinykastStopReason) {
        guard running else { return }
        running = false
        stopSend()
        stopReceive()
        (isSendActive, isReceiveActive) = (false, false)
        system.terminateAll()
    }

    func send(_ source: Source) {
        guard running, isSendActive else { return }
        receiver.nudge()
        guard !sender.isSending else { return report(.busy) }
        preparing?.cancel()
        picker?.close()
        let operation = UUID()
        self.operation = operation
        preparing = Task { [weak self] in
            await self?.prepare(source, operation: operation)
            guard let self, self.operation == operation else { return }
            preparing = nil
        }
    }

    func cancel() {
        guard running else { return }
        guard sender.isSending else {
            return context.feedback.message(String(localized: "No Tailnet Transfer Running", table: "Tinykast"), .neutral)
        }
        sender.cancel()
    }

    func revealLastReceived() {
        guard running, isReceiveActive else { return }
        let files = receiver.lastReceived.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !files.isEmpty else {
            return context.feedback.message(String(localized: "No Received File to Reveal", table: "Tinykast"), .neutral)
        }
        receive.reveal(files)
    }

    private func isCurrent(_ operation: UUID) -> Bool {
        !Task.isCancelled && running && isSendActive && self.operation == operation
    }

    private func prepare(_ source: Source, operation: UUID) async {
        let urls: [URL]
        do {
            urls = try await collect(source)
        } catch {
            if isCurrent(operation) { selectionFailed(error) }
            return
        }
        guard isCurrent(operation) else { return }
        let paths = urls.filter(\.isFileURL).map { $0.path(percentEncoded: false) }
        guard !paths.isEmpty else {
            // A closed Open panel is an answer, not a failure.
            if source != .file { context.feedback.message(Self.emptyText(source), .danger) }
            return
        }
        let plan = await Self.plan(paths, system: system)
        guard isCurrent(operation) else { return }
        guard !plan.items.isEmpty else { return report(.nothingToSend) }
        let answer = await system.peers()
        guard isCurrent(operation) else { return }
        switch answer {
        case .failure(let failure): report(failure)
        case .success(let found):
            // Read at each send, so a choice the Settings process just made already holds.
            var chosen = found.list.defaultPeer(id: context.values.string(TailnetAddon.defaultDeviceKey))
            if chosen == nil { chosen = await pick(found.list.peers, plan.items.count) }
            guard let peer = chosen, isCurrent(operation) else { return }
            guard !sender.isSending else { return report(.busy) }
            sender.send(plan, to: peer, cli: found.cli)
        }
    }

    private func collect(_ source: Source) async throws -> [URL] {
        switch source {
        case .selection: try await system.selection()
        case .clipboard: system.clipboardFiles()
        case .file: await system.chooseFiles()
        }
    }

    @concurrent
    private static func plan(_ paths: [String], system: TailnetSystem) async -> TailnetSendPlan {
        TailnetSendPlan(paths: paths, lstat: system.lstat, list: system.list)
    }

    private static func emptyText(_ source: Source) -> String {
        source == .clipboard
            ? String(localized: "No Files in Clipboard", table: "Tinykast")
            : String(localized: "Select files in Finder first.", table: "Tinykast")
    }

    private func report(_ failure: TailnetFailure) {
        context.feedback.message(failure.text, .danger)
    }

    private func selectionFailed(_ error: any Error) {
        TinykastFinder.reportFailure(error, feedback: context.feedback, openSettings: system.openAutomationSettings)
    }

    /// Each half follows its own switch, so one going off never stops the other.
    private func follow() {
        guard running else { return }
        let enabled = (
            send: context.isEnabled(TailnetAddon.sendSwitchID), receive: context.isEnabled(TailnetAddon.receiveSwitchID))
        let wasReceiving = isReceiveActive
        if enabled.send != isSendActive {
            isSendActive = enabled.send
            if !enabled.send { stopSend() }
            // Either switch is a reason to look at Tailscale again; a receiver that waits ignores it.
            if wasReceiving { receiver.nudge() }
        }
        if enabled.receive != isReceiveActive {
            isReceiveActive = enabled.receive
            if enabled.receive { startReceive() } else { stopReceive() }
        }
        publishAvailability()
    }

    private func startReceive() {
        receiveFolder = context.values.string(TailnetAddon.receiveFolderKey)
        valuesToken = context.values.observe { [weak self] in self?.valuesChanged() }
        retryToken = context.values.onSignal(TailnetAddon.retrySignal) { [weak self] in self?.receiver.nudge() }
        receiver.start()
    }

    /// Ends the waiter or mover before it returns; Send and its transfer are not touched.
    private func stopReceive() {
        for token in [valuesToken, retryToken].compactMap(\.self) { context.values.removeObserver(token) }
        (valuesToken, retryToken) = (nil, nil)
        receiver.stop()
    }

    /// Settings runs in another process: its new folder arrives in the values.
    private func valuesChanged() {
        let folder = context.values.string(TailnetAddon.receiveFolderKey)
        guard folder != receiveFolder else { return }
        receiveFolder = folder
        receiver.folderChanged()
    }

    private func stopSend() {
        preparing?.cancel()
        preparing = nil
        operation = UUID()
        picker?.close()
        sender.stop()
    }

    /// Cancel and Reveal are listed only while there is something for them; a shortcut still answers.
    private func publishAvailability() {
        var unavailable: Set<String> = sender.isSending ? [] : [TinykastCommand.idPrefix + TailnetAddon.cancelSlug]
        if isReceiveActive, receiver.lastReceived.isEmpty { unavailable.insert(TinykastCommand.idPrefix + TailnetAddon.revealSlug) }
        context.setUnavailable(unavailable)
    }
}
