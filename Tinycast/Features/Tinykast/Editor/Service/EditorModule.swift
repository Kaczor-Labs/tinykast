import AppKit
import UniformTypeIdentifiers

/// The running editor: every open window, the one file watcher, and what the app asks of them.
@MainActor
final class EditorModule: TinykastModule {
    /// Everything outside the process that the editor touches, so a suite can hand it scratch ones.
    struct Environment {
        var recoveryDirectory: URL
        var recentURL: URL
        var home: String
        var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        var openURL: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
        var chooseFiles: @MainActor () -> [URL] = EditorModule.runOpenPanel
        var chooseSavePath: @MainActor (String, String) async -> String? = EditorModule.runSavePanel
        /// False where windows must exist without taking the screen.
        var ordersWindowsFront = true

        static func live(bundleID: String = Bundle.main.bundleIdentifier ?? "app.tinykast") -> Environment {
            let root = AppPaths.applicationSupport(bundleID: bundleID).appending(path: "Tinykast/Editor")
            return Environment(
                recoveryDirectory: root.appending(path: "Recovery"), recentURL: root.appending(path: "recent.json"),
                home: NSHomeDirectory())
        }
    }

    static let fontSizeKey = "editor.fontSize"

    private let context: TinykastContext
    private let environment: Environment
    private let watcher = EditorFileWatcher()
    private let switcher = EditorSwitcherController()
    private let recovery: EditorRecoveryStore
    private let recents: EditorRecentStore
    private(set) var controllers: [EditorWindowController] = []
    private var opening: [UUID: Task<Void, Never>] = [:]
    private var isRunning = false

    init(context: TinykastContext, environment: Environment = .live()) {
        self.context = context
        self.environment = environment
        recovery = EditorRecoveryStore(directory: environment.recoveryDirectory)
        recents = EditorRecentStore(url: environment.recentURL)
    }

    /// Live kqueue sources, for the check that a closed editor watches nothing.
    var watchedSourceCount: Int { watcher.sourceCount }

    var notesAreOn: Bool { context.isEnabled(EditorAddon.notesSwitchID) }

    var notesFolder: EditorNotesFolder {
        EditorNotesFolder(configured: context.values.string(EditorNotesFolder.valueKey), home: environment.home)
    }

    // MARK: - TinykastModule

    func start() {
        guard !isRunning else { return }
        isRunning = true
        context.handleFiles { [weak self] urls in
            self?.open(urls)
            return self != nil
        }
        context.onFocusExisting { [weak self] in self?.focusExisting() ?? false }
        context.onTermination { [weak self] in await self?.prepareForTermination() }
        if let stored = context.values.string(Self.fontSizeKey).flatMap(Double.init) {
            EditorMarkdownTypography.bodySize = CGFloat(stored).clamped(to: EditorMarkdownTypography.bodySizes)
        }
        track { await $0.restoreDrafts() }
    }

    /// Closing a window keeps its unsaved text as a draft, so turning the editor off loses nothing.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        for task in opening.values { task.cancel() }
        opening = [:]
        switcher.close()
        for controller in controllers { controller.window?.close() }
        controllers = []
        watcher.cancelAll()
    }

    /// Waits for opens in flight; a suite calls it instead of sleeping.
    func quiesce() async {
        while let task = opening.values.first { await task.value }
        for controller in controllers { await controller.session.quiesce() }
    }

    // MARK: - Commands

    func open(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            track { await $0.open(url.path) }
        }
    }

    /// One window per file: a second open of the same file raises the first.
    @discardableResult
    func open(_ path: String) async -> EditorWindowController? {
        if let existing = controller(forPath: EditorFileIO.resolve(path) ?? path) {
            existing.focus()
            return existing
        }
        switch await EditorFileIO.load(path) {
        case .failure(let error):
            if error == .unreadable || error == .dangling { recents.update { $0.remove(path: path) } }
            context.feedback.message(Self.message(for: error), .danger)
            return nil
        case .success(let loaded):
            guard isRunning else { return nil }
            if let existing = controller(forPath: loaded.path) {
                existing.focus()
                return existing
            }
            let session = EditorSession(loaded: loaded, openedPath: path, environment: sessionEnvironment)
            return present(session, text: loaded.bytes.text)
        }
    }

    @discardableResult
    func newNote() -> EditorWindowController {
        present(EditorSession(newNoteNamed: notesFolder.nextName(), environment: sessionEnvironment), text: "")
    }

    func openFile() {
        open(environment.chooseFiles())
    }

    func revealNotesFolder() {
        let folder = notesFolder
        try? FileManager.default.createDirectory(atPath: folder.path, withIntermediateDirectories: true)
        environment.openURL(URL(fileURLWithPath: folder.path, isDirectory: true))
    }

    /// `recentOnly` is the launcher's Recent Files; the window chord lists everything.
    func showSwitcher(recentOnly: Bool = false) {
        switcher.show(switcherItems(recentOnly: recentOnly)) { [weak self] item in
            self?.track { await $0.open(item.path) }
        }
    }

    func switcherItems(recentOnly: Bool) -> [EditorSwitcherItem] {
        let recent = recents.load().items.map(\.path)
        guard !recentOnly else { return EditorSwitcherList.items(open: [], notes: [], recent: recent) }
        return EditorSwitcherList.items(
            open: controllers.compactMap(\.session.path), notes: notesAreOn ? notesFolder.notes() : [],
            recent: recent)
    }

    func focusExisting() -> Bool {
        guard let controller = controllers.last(where: { $0.window != nil }) else { return false }
        controller.focus()
        return true
    }

    /// A quit never asks: notes get their last save, and every buffer still dirty keeps a draft.
    func prepareForTermination() async {
        for controller in controllers {
            await controller.session.autosave()
            controller.session.writeDraftNow()
        }
    }

    // MARK: - Windows

    private func restoreDrafts() async {
        for draft in await Self.drafts(in: recovery) where controller(forPath: draft.path) == nil {
            let loaded = try? await EditorFileIO.load(draft.path).get()
            let isGone = loaded == nil ? await EditorFileIO.probing(draft.path) == .gone : false
            guard isRunning else { return }
            guard controller(forPath: draft.path) == nil else { continue }
            present(
                EditorSession(draft: draft, loaded: loaded, fileIsGone: isGone, environment: sessionEnvironment),
                text: draft.text)
        }
    }

    @concurrent
    private static func drafts(in recovery: EditorRecoveryStore) async -> [EditorDraft] { recovery.drafts() }

    @discardableResult
    private func present(_ session: EditorSession, text: String) -> EditorWindowController {
        let controller = EditorWindowController(
            session: session, text: text,
            dependencies: EditorWindowController.Dependencies(
                windows: context.windows, ordersFront: environment.ordersWindowsFront, feedback: context.feedback,
                perform: { [weak self] in self?.perform($0) ?? false },
                zoom: { [weak self] in self?.zoom($0) },
                openURL: environment.openURL,
                chooseSavePath: { [environment, weak session] suggested in
                    let folder = ((session?.displayPath ?? "") as NSString).deletingLastPathComponent
                    return await environment.chooseSavePath(suggested, folder)
                },
                didClose: { [weak self] closed in
                    self?.controllers.removeAll { $0 === closed }
                    self?.refreshTitles()
                },
                didChange: { [weak self] in self?.refreshTitles() }))
        controllers.append(controller)
        controller.show()
        session.start()
        refreshTitles()
        return controller
    }

    private func perform(_ action: EditorShortcutAction) -> Bool {
        switch action {
        case .newNote, .revealNotesFolder:
            guard notesAreOn else {
                context.feedback.message(String(localized: "Notes are off", table: "Tinykast"), .neutral)
                return true
            }
            if action == .newNote { newNote() } else { revealNotesFolder() }
        case .openFile: openFile()
        case .quickSwitcher: showSwitcher()
        default: return false
        }
        return true
    }

    /// A step either way, or nil for the default size; every window follows, and the size is kept.
    private func zoom(_ step: Int?) {
        let size =
            step.map { EditorMarkdownTypography.bodySize + CGFloat($0) } ?? EditorMarkdownTypography.defaultBodySize
        let clamped = size.clamped(to: EditorMarkdownTypography.bodySizes)
        guard clamped != EditorMarkdownTypography.bodySize else { return }
        EditorMarkdownTypography.bodySize = clamped
        context.values.set(String(Double(clamped)), for: Self.fontSizeKey)
        for controller in controllers { controller.restyle() }
    }

    private func refreshTitles() {
        let titles = EditorWindowTitle.titles(forPaths: controllers.map(\.session.displayPath))
        for (controller, title) in zip(controllers, titles) { controller.setTitle(title) }
    }

    private func controller(forPath path: String) -> EditorWindowController? {
        controllers.first { $0.session.path == path }
    }

    private func track(_ work: @escaping @MainActor (EditorModule) async -> Void) {
        let id = UUID()
        opening[id] = Task { [weak self] in
            guard let self else { return }
            if self.isRunning { await work(self) }
            self.opening[id] = nil
        }
    }

    private var sessionEnvironment: EditorSession.Environment {
        let feedback = context.feedback
        return EditorSession.Environment(
            sleep: environment.sleep, now: context.now, recovery: recovery, recents: recents,
            notesFolder: { [weak self, home = environment.home] in
                self?.notesFolder ?? EditorNotesFolder(configured: nil, home: home)
            },
            notesAreOn: { [weak self] in self?.notesAreOn ?? false },
            watcher: watcher,
            confirmNormalize: { ending in
                await feedback.choose(
                    String(localized: "Normalize line endings to \(ending.label)?", table: "Tinykast"),
                    String(localized: "This file mixes line endings. Saving writes one kind.", table: "Tinykast"),
                    [String(localized: "Normalize", table: "Tinykast")]
                ) == 0
            },
            report: { feedback.message($0, .danger) })
    }

    static func message(for error: EditorFileError) -> String {
        switch error {
        case .tooLarge: String(localized: "Too large to open (over 20 MB)", table: "Tinykast")
        case .binary: String(localized: "Not a text file", table: "Tinykast")
        case .directory: String(localized: "A folder cannot be opened", table: "Tinykast")
        case .unreadable: String(localized: "Could not read the file", table: "Tinykast")
        case .dangling: String(localized: "The link points to a missing file", table: "Tinykast")
        }
    }

    // MARK: - File panels

    private static func runOpenPanel() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.plainText]
        return panel.runModal() == .OK ? panel.urls : []
    }

    private static func runSavePanel(suggested: String, folder: String) async -> String? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggested
        if !folder.isEmpty { panel.directoryURL = URL(fileURLWithPath: folder, isDirectory: true) }
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

extension Comparable {
    fileprivate func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
