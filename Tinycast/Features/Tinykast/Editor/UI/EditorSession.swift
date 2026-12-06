import Foundation
import Observation

/// The view that holds a session's text; the session reads it to save and replaces it to reload.
@MainActor
protocol EditorTextHost: AnyObject {
    var text: String { get }
    /// Replaces the whole text outside the undo stack, keeping the caret's line and column.
    func load(_ text: String)
}

/// One open document: what it is, how it compares with the disk, and every read and write of it.
@MainActor
@Observable
final class EditorSession {
    /// What a session needs from outside itself; a suite passes scratch paths and its own clock.
    struct Environment {
        var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        var now: @MainActor () -> Date = { Date() }
        var recovery: EditorRecoveryStore
        var recents: EditorRecentStore
        var notesFolder: @MainActor () -> EditorNotesFolder
        /// The Notes switch; while it is off a file in the notes folder is an ordinary file.
        var notesAreOn: @MainActor () -> Bool = { true }
        var watcher: EditorFileWatcher
        /// Asked once, on the first save of a file whose line endings are mixed.
        var confirmNormalize: @MainActor (EditorLineEnding) async -> Bool = { _ in false }
        var report: @MainActor (String) -> Void = { _ in }
    }

    enum Disk: Sendable, Equatable { case inSync, changed, deleted }
    enum Banner: Sendable, Equatable { case deleted, changed, readOnly, largeFile }
    enum SaveResult: Sendable, Equatable { case saved, clean, blocked, cancelled, failed }

    private(set) var kind: EditorDocumentKind
    /// The path the user opened, which a link keeps even though saves go to its target.
    private(set) var displayPath: String
    /// The resolved file; nil for a new note that has no character yet.
    private(set) var path: String?
    private(set) var mode: EditorViewMode
    let tier: EditorSizePolicy.Tier
    private(set) var isReadOnly: Bool
    /// False for any other encoding, which is shown and never written.
    private(set) var isUTF8: Bool
    private(set) var hasBOM: Bool
    private(set) var lineEnding: EditorLineEnding
    private(set) var disk = Disk.inSync
    private(set) var isDirty = false
    private(set) var stats = EditorTextStats()
    private(set) var justReloaded = false
    private var isLargeFileNoteDismissed = false

    /// A restored draft is never autosaved over its file.
    @ObservationIgnored private(set) var isRecovered = false
    /// Bumped by every save and close, so a read that overlapped one is dropped, not applied.
    @ObservationIgnored private(set) var ioGeneration = 0
    @ObservationIgnored private(set) var baseline: EditorBaseline?
    @ObservationIgnored weak var host: (any EditorTextHost)? {
        didSet { scheduleRecount(after: .zero) }
    }
    /// Runs after anything the window's title or controls show has changed.
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private let environment: Environment
    @ObservationIgnored private var changeCount = 0
    @ObservationIgnored private var savedChangeCount = 0
    @ObservationIgnored private var byteSize: Int
    @ObservationIgnored private var watch: UUID?
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var needsCheck = false
    @ObservationIgnored private var saveTask: Task<SaveResult, Never>?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    @ObservationIgnored private var recountTask: Task<Void, Never>?
    @ObservationIgnored private var reloadedTask: Task<Void, Never>?

    /// An existing file, as `EditorFileIO.load` read it.
    init(loaded: EditorFileIO.Loaded, openedPath: String, environment: Environment) {
        self.environment = environment
        let fileExtension = (loaded.path as NSString).pathExtension
        tier = EditorSizePolicy.tier(bytes: loaded.size)
        kind = Self.kind(ofPath: loaded.path, environment)
        displayPath = openedPath
        path = loaded.path
        mode = EditorViewMode.initial(pathExtension: fileExtension, tier: tier)
        isReadOnly = !loaded.bytes.isEditable || !loaded.isWritable
        isUTF8 = loaded.bytes.isEditable
        hasBOM = loaded.bytes.hasBOM
        lineEnding = loaded.bytes.lineEnding
        baseline = loaded.baseline
        byteSize = loaded.size
    }

    /// A new note: a window and a name, and no file until its first character.
    init(newNoteNamed name: String, environment: Environment) {
        self.environment = environment
        tier = .full
        kind = .note
        displayPath = (environment.notesFolder().path as NSString).appendingPathComponent(name)
        mode = .rendered
        isReadOnly = false
        isUTF8 = true
        hasBOM = false
        lineEnding = .lf
        byteSize = 0
    }

    /// A draft from the last run; only a file that is gone may be written again without a check.
    convenience init(
        draft: EditorDraft, loaded: EditorFileIO.Loaded?, fileIsGone: Bool, environment: Environment
    ) {
        if let loaded {
            self.init(loaded: loaded, openedPath: draft.path, environment: environment)
            if loaded.baseline.digest != draft.baselineDigest { disk = .changed }
        } else {
            self.init(newNoteNamed: (draft.path as NSString).lastPathComponent, environment: environment)
            path = draft.path
            displayPath = draft.path
            mode = EditorViewMode.initial(pathExtension: (draft.path as NSString).pathExtension, tier: .full)
            disk = fileIsGone ? .deleted : .changed
        }
        kind = draft.kind
        baseline = EditorBaseline(identity: loaded?.baseline.identity, digest: draft.baselineDigest ?? "")
        isRecovered = true
        changeCount = 1
        isDirty = true
    }

    var isMarkdown: Bool { EditorViewMode.isMarkdown(pathExtension: (displayPath as NSString).pathExtension) }
    var canToggleMode: Bool { tier == .full }
    var canSave: Bool { !isReadOnly }
    var isAutosavePaused: Bool { disk != .inSync || isRecovered || lineEnding.isMixed }

    /// One at a time, the most urgent first.
    var banner: Banner? {
        switch disk {
        case .deleted: .deleted
        case .changed: .changed
        case .inSync:
            if isReadOnly { .readOnly } else if tier == .plainOnly, !isLargeFileNoteDismissed { .largeFile } else { nil }
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard let path else { return }
        startWatching(path)
        let kind = kind
        environment.recents.update { $0.record(path: path, kind: kind, openedAt: self.environment.now()) }
    }

    /// Stops every source, timer and read; nothing of the session runs after this returns.
    func close() {
        isClosed = true
        ioGeneration += 1
        if let watch { environment.watcher.cancel(watch) }
        watch = nil
        for task in [settleTask, autosaveTask, draftTask, recountTask, reloadedTask] { task?.cancel() }
    }

    /// Waits for the reads and writes in flight; a suite calls it instead of sleeping.
    func quiesce() async {
        while true {
            let running = [settleTask, autosaveTask, draftTask, recountTask, reloadedTask].compactMap { $0 }
            if let saveTask { _ = await saveTask.value }
            for task in running { await task.value }
            let after = [settleTask, autosaveTask, draftTask, recountTask, reloadedTask].compactMap { $0 }
            if after == running, saveTask == nil { return }
        }
    }

    // MARK: - Editing

    /// Dirty state is a change count, never a text comparison: equal strings can differ in bytes.
    func textDidChange() {
        guard !isReadOnly, !isClosed else { return }
        changeCount += 1
        if path == nil { createNoteIfWritten() }
        refreshDirty()
        scheduleAutosave()
        scheduleDraft()
        scheduleRecount(after: .milliseconds(EditorSizePolicy.recountDelayMs(bytes: byteSize)))
    }

    func toggleMode() {
        guard canToggleMode else { return }
        mode = mode.toggled
        onChange?()
    }

    func dismissLargeFileNote() { isLargeFileNoteDismissed = true }

    private func createNoteIfWritten() {
        guard kind == .note, let host, host.text.contains(where: { !$0.isWhitespace }) else { return }
        guard let created = environment.notesFolder().createNote() else {
            path = displayPath
            disk = .deleted
            environment.report(String(localized: "Could not create the note", table: "Tinykast"))
            return
        }
        path = created
        displayPath = created
        if case .present(let identity) = EditorFileIO.probe(created) {
            baseline = EditorBaseline(identity: identity, digest: EditorBaseline.digest(of: Data()))
        }
        start()
    }

    private func refreshDirty() {
        let dirty = path != nil && changeCount != savedChangeCount
        if dirty != isDirty { isDirty = dirty }
        onChange?()
    }

    // MARK: - Saving

    /// The explicit Save: a clean buffer writes nothing, and a conflict stops before the first byte.
    @discardableResult
    func save() async -> SaveResult {
        while let saveTask { _ = await saveTask.value }
        guard canSave, let path, let host, !isClosed else { return .blocked }
        guard isDirty else { return .clean }
        if disk == .deleted, kind.canRecreate { return await write(to: path, baseline: nil, host: host) }
        guard disk == .inSync, let baseline else { return .blocked }
        if lineEnding.isMixed {
            guard await environment.confirmNormalize(lineEnding.written) else { return .cancelled }
            lineEnding = lineEnding.written
        }
        return await write(to: path, baseline: baseline, host: host)
    }

    func autosave() async {
        guard kind.autosaves, isDirty, !isAutosavePaused else { return }
        await save()
    }

    /// Writes another path, which the window then edits; the old file keeps what it last held.
    @discardableResult
    func saveAs(_ chosenPath: String) async -> Bool {
        while let saveTask { _ = await saveTask.value }
        guard let host, !isClosed else { return false }
        let target = EditorFileIO.resolveForWriting(chosenPath)
        guard await write(to: target, baseline: nil, host: host) == .saved else { return false }
        lineEnding = lineEnding.written
        isReadOnly = false
        isUTF8 = true
        adopt(target, displayed: chosenPath)
        return true
    }

    private func write(to target: String, baseline: EditorBaseline?, host: any EditorTextHost) async -> SaveResult {
        let task = Task {
            let result = await performWrite(to: target, baseline: baseline, host: host)
            // A waiter in `save` resumes before this caller does, and must find the slot empty.
            saveTask = nil
            return result
        }
        saveTask = task
        let result = await task.value
        if needsCheck, !isClosed {
            needsCheck = false
            diskEvent(.folder)
        }
        return result
    }

    private func performWrite(
        to target: String, baseline: EditorBaseline?, host: any EditorTextHost
    ) async -> SaveResult {
        let count = changeCount
        let text = host.text
        let data = EditorFileBytes.encode(text, hasBOM: hasBOM, lineEnding: lineEnding)
        ioGeneration += 1
        let generation = ioGeneration
        let recovery = environment.recovery
        let draft = EditorDraft(
            path: target, kind: kind, baselineDigest: baseline?.digest, text: text, savedAt: environment.now())
        let outcome = await EditorFileIO.save(data, to: target, baseline: baseline) { recovery.write(draft) }
        guard generation == ioGeneration, !isClosed else { return .failed }
        switch outcome {
        case .saved(let written):
            ioGeneration += 1
            self.baseline = written
            byteSize = data.count
            savedChangeCount = count
            disk = .inSync
            isRecovered = false
            refreshDirty()
            if !isDirty {
                draftTask?.cancel()
                recovery.delete(path: target)
            }
            if let watch { environment.watcher.rearm(watch) }
            return .saved
        case .changed:
            disk = .changed
        case .deleted:
            markDeleted()
        case .failed:
            environment.report(String(localized: "Could not save the file", table: "Tinykast"))
            return .failed
        }
        onChange?()
        return .blocked
    }

    private static func kind(ofPath path: String, _ environment: Environment) -> EditorDocumentKind {
        guard environment.notesAreOn() else { return .external }
        return EditorDocumentKind.kind(ofPath: path, notesFolder: environment.notesFolder().resolvedPath)
    }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        // Notes switched off under an open note: from here it is saved when asked, like any file.
        if kind == .note, path != nil, !environment.notesAreOn() { kind = .external }
        guard kind.autosaves else { return }
        autosaveTask = delayed(.milliseconds(EditorDocumentKind.autosaveDelayMs)) { await $0.autosave() }
    }

    // MARK: - Recovery drafts

    /// The synchronous write a closing window and a quitting app make for a buffer still dirty.
    func writeDraftNow() {
        guard let draft = makeDraft() else { return }
        environment.recovery.write(draft)
    }

    /// Don't Save: the edits go, and so does the draft that held them.
    func discardChanges() {
        savedChangeCount = changeCount
        refreshDirty()
        draftTask?.cancel()
        if let path { environment.recovery.delete(path: path) }
    }

    private func makeDraft() -> EditorDraft? {
        guard isDirty, let path, let host else { return nil }
        return EditorDraft(
            path: path, kind: kind, baselineDigest: baseline?.digest, text: host.text, savedAt: environment.now())
    }

    private func scheduleDraft() {
        draftTask?.cancel()
        draftTask = delayed(.milliseconds(EditorDocumentKind.draftDelayMs)) { session in
            guard let draft = session.makeDraft() else { return }
            await Self.write(draft, to: session.environment.recovery)
        }
    }

    @concurrent
    private static func write(_ draft: EditorDraft, to recovery: EditorRecoveryStore) async {
        recovery.write(draft)
    }

    // MARK: - Changes on disk

    /// A change seen while a save or a settle runs is looked at once that is done.
    func diskEvent(_ event: EditorFileWatcher.Event) {
        guard let path, !isClosed else { return }
        guard saveTask == nil, settleTask == nil else {
            needsCheck = true
            return
        }
        settleTask = Task { [weak self] in
            await self?.settle(path, event: event)
            self?.settleEnded()
        }
    }

    private func settleEnded() {
        settleTask = nil
        guard needsCheck, saveTask == nil, !isClosed else { return }
        needsCheck = false
        diskEvent(.folder)
    }

    /// Samples until two in a row agree, so a file still being written is never read half-done.
    private func settle(_ path: String, event: EditorFileWatcher.Event) async {
        var rule = EditorSettleRule()
        var isFirst = true
        while !isClosed, self.path == path {
            let sample: EditorDiskIdentity?
            switch await EditorFileIO.probing(path) {
            case .unreachable: return
            case .gone: sample = nil
            case .present(let identity): sample = identity
            }
            // Folder noise and a regained focus cost this one `stat` and nothing more.
            if isFirst, event == .folder, sample != nil, sample == baseline?.identity, disk == .inSync { return }
            isFirst = false
            switch rule.observe(sample) {
            case .wait(let ms):
                guard (try? await environment.sleep(.milliseconds(ms))) != nil else { return }
            case .settled(let identity):
                await compare(path, identity: identity)
                return
            case .gone:
                vanished(from: path)
                return
            }
        }
    }

    private func compare(_ path: String, identity: EditorDiskIdentity) async {
        guard !isClosed, self.path == path, let baseline else { return }
        if saveTask != nil {
            needsCheck = true
            return
        }
        if identity == baseline.identity, disk == .inSync { return }
        let generation = ioGeneration
        let loaded = await EditorFileIO.load(path)
        guard generation == ioGeneration, self.path == path, !isClosed else { return }
        if let watch { environment.watcher.rearm(watch) }
        let event: EditorConflictPolicy.DiskEvent =
            (try? loaded.get())?.baseline.digest == baseline.digest ? .unchanged : .changed
        switch EditorConflictPolicy.action(isDirty: isDirty, event: event) {
        case .ignore:
            self.baseline?.identity = identity
            disk = .inSync
        case .reload:
            if case .success(let loaded) = loaded { apply(loaded) } else { disk = .changed }
        default:
            disk = .changed
        }
        onChange?()
    }

    /// The watched descriptor says where the inode went, whichever of the two sources spoke first.
    private func vanished(from path: String) {
        guard !isClosed, self.path == path else { return }
        var event = EditorConflictPolicy.DiskEvent.gone
        if let watch, let moved = environment.watcher.path(of: watch), moved != path,
            !EditorConflictPolicy.isInTrash(moved), case .present(let identity) = EditorFileIO.probe(moved)
        {
            event = .moved(to: moved, sameVolume: identity.device == baseline?.identity?.device)
        }
        switch EditorConflictPolicy.action(isDirty: isDirty, event: event) {
        case .follow(let moved): adopt(moved, displayed: moved)
        default: markDeleted()
        }
        onChange?()
    }

    /// Marked dirty, so the text that now exists nowhere else is asked about and drafted.
    private func markDeleted() {
        guard disk != .deleted else { return }
        disk = .deleted
        changeCount += 1
        refreshDirty()
        scheduleDraft()
    }

    private func apply(_ loaded: EditorFileIO.Loaded) {
        host?.load(loaded.bytes.text)
        baseline = loaded.baseline
        byteSize = loaded.size
        hasBOM = loaded.bytes.hasBOM
        lineEnding = loaded.bytes.lineEnding
        isReadOnly = !loaded.bytes.isEditable || !loaded.isWritable
        isUTF8 = loaded.bytes.isEditable
        savedChangeCount = changeCount
        disk = .inSync
        isRecovered = false
        draftTask?.cancel()
        autosaveTask?.cancel()
        environment.recovery.delete(path: loaded.path)
        refreshDirty()
        scheduleRecount(after: .zero)
        justReloaded = true
        reloadedTask?.cancel()
        reloadedTask = delayed(.milliseconds(1500)) { $0.justReloaded = false }
    }

    /// The window now edits `target`: a Save As, or a rename it followed.
    private func adopt(_ target: String, displayed: String) {
        if let path, path != target { environment.recovery.delete(path: path) }
        path = target
        displayPath = displayed
        kind = Self.kind(ofPath: target, environment)
        if let watch {
            environment.watcher.move(watch, to: target)
        } else {
            startWatching(target)
        }
        let kind = kind
        environment.recents.update { $0.record(path: target, kind: kind, openedAt: self.environment.now()) }
        if isDirty { scheduleDraft() }
        onChange?()
    }

    private func startWatching(_ path: String) {
        watch = environment.watcher.watch(path) { [weak self] in self?.diskEvent($0) }
    }

    // MARK: - Banner choices

    /// Reload: the disk wins and the edits are dropped.
    func reloadFromDisk() async {
        guard let path, !isClosed else { return }
        ioGeneration += 1
        let generation = ioGeneration
        let loaded = await EditorFileIO.load(path)
        guard generation == ioGeneration, !isClosed else { return }
        guard case .success(let loaded) = loaded else {
            environment.report(String(localized: "Could not read the file", table: "Tinykast"))
            return
        }
        apply(loaded)
        if let watch { environment.watcher.rearm(watch) }
        onChange?()
    }

    /// Keep mine: the buffer stays dirty and its next save overwrites the disk on purpose.
    func keepMine() async {
        guard let path, !isClosed, disk == .changed else { return }
        ioGeneration += 1
        let generation = ioGeneration
        let current = await EditorFileIO.baseline(of: path)
        guard generation == ioGeneration, !isClosed else { return }
        guard let current else {
            markDeleted()
            return
        }
        baseline = current
        disk = .inSync
        isRecovered = false
        if let watch { environment.watcher.rearm(watch) }
        scheduleAutosave()
        onChange?()
    }

    // MARK: - Counting

    private func scheduleRecount(after delay: Duration) {
        recountTask?.cancel()
        recountTask = delayed(delay) { session in
            guard let text = session.host?.text else { return }
            let counted = await EditorTextStats.counting(text)
            guard !Task.isCancelled else { return }
            session.stats = counted
        }
    }

    private func delayed(
        _ delay: Duration, _ work: @escaping @MainActor (EditorSession) async -> Void
    ) -> Task<Void, Never> {
        Task { [weak self, sleep = environment.sleep] in
            if delay != .zero {
                guard (try? await sleep(delay)) != nil else { return }
            }
            guard !Task.isCancelled, let self, !self.isClosed else { return }
            await work(self)
        }
    }
}

extension EditorFileIO {
    @concurrent
    static func probing(_ path: String) async -> Probe { probe(path) }

    @concurrent
    static func baseline(of path: String) async -> EditorBaseline? {
        read(path).map { EditorBaseline(identity: $0.identity, digest: EditorBaseline.digest(of: $0.data)) }
    }
}

extension EditorTextStats {
    @concurrent
    static func counting(_ text: String) async -> EditorTextStats { count(text) }
}
