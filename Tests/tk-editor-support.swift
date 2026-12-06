import AppKit
import Foundation
import Testing

@testable import Tinycast

/// A scratch folder, a hand-driven clock and the editor's stores, all of one test's own.
@MainActor
final class EditorRig {
    /// Stands in for the text view: a string the test types into and the session reloads.
    final class Host: EditorTextHost {
        var text: String
        private(set) var loads: [String] = []
        private let reloads = AsyncStream<String>.makeStream()

        init(_ text: String = "") { self.text = text }

        func load(_ text: String) {
            self.text = text
            loads.append(text)
            reloads.continuation.yield(text)
        }

        func nextLoad() async -> String? {
            var iterator = reloads.stream.makeAsyncIterator()
            return await iterator.next()
        }
    }

    let scratch: ScratchDirectory
    /// The scratch folder with its links resolved, which is how the editor names every file.
    let root: String
    let waits = ControlledWaits()
    let watcher = EditorFileWatcher()
    let recovery: EditorRecoveryStore
    let recents: EditorRecentStore
    var normalizes = false
    private(set) var normalizeQuestions = 0
    private(set) var messages: [String] = []

    /// With `passesTime` every delay ends at once; without it the test releases each wait itself.
    init(_ label: String, passesTime: Bool = true) throws {
        scratch = try ScratchDirectory(label)
        root = try #require(EditorFileIO.resolve(scratch.url.path))
        recovery = EditorRecoveryStore(directory: URL(fileURLWithPath: root + "/Recovery"))
        recents = EditorRecentStore(url: URL(fileURLWithPath: root + "/State/recent.json"))
        if passesTime { waits.releaseAll() }
    }

    isolated deinit { watcher.cancelAll() }

    var notesPath: String { root + "/Notes" }

    var environment: EditorSession.Environment {
        EditorSession.Environment(
            sleep: { [waits] in try await waits.suspend(for: $0) },
            now: { Date(timeIntervalSince1970: 1_796_523_600) },
            recovery: recovery, recents: recents,
            notesFolder: { [notesPath] in EditorNotesFolder(configured: notesPath, home: "/nonexistent") },
            watcher: watcher,
            confirmNormalize: { [unowned self] _ in
                self.normalizeQuestions += 1
                return self.normalizes
            },
            report: { [unowned self] in self.messages.append($0) })
    }

    @discardableResult
    func write(_ name: String, _ data: Data) throws -> String {
        let path = root + "/" + name
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: path))
        return path
    }

    @discardableResult
    func write(_ name: String, _ text: String) throws -> String { try write(name, Data(text.utf8)) }

    func bytes(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }

    /// A session over a real file, with a string for its text view.
    func session(_ path: String) async throws -> (session: EditorSession, host: Host) {
        let loaded = try await EditorFileIO.load(path).get()
        let session = EditorSession(loaded: loaded, openedPath: path, environment: environment)
        let host = Host(loaded.bytes.text)
        session.host = host
        session.start()
        return (session, host)
    }

    func type(_ text: String, into pair: (session: EditorSession, host: Host)) {
        pair.host.text += text
        pair.session.textDidChange()
    }

    /// What another program's atomic save looks like: a sibling file renamed over the target.
    func replace(_ path: String, with text: String) throws {
        let sibling = path + ".other"
        try Data(text.utf8).write(to: URL(fileURLWithPath: sibling))
        #expect(rename(sibling, path) == 0)
    }

    /// Lets everything already queued for the main actor run, a cancelled source's close included.
    func drain(rounds: Int = 3) async {
        for _ in 0..<rounds {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    /// Descriptors this process holds on anything inside the scratch folder.
    func openDescriptors() -> Int {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return (0..<getdtablesize()).count { descriptor in
            guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return false }
            let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            return path.hasPrefix(root)
        }
    }

    static func identity(_ path: String) throws -> EditorDiskIdentity {
        guard case .present(let identity) = EditorFileIO.probe(path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return identity
    }
}

extension EditorRig {
    /// Waits for observable state to reach a condition, with no polling and no sleep.
    func until(_ condition: @escaping @MainActor @Sendable () -> Bool) async {
        for await met in Observations({ condition() }) where met { return }
    }
}

/// A running editor module on scratch paths, with its windows built and never brought forward.
@MainActor
final class EditorModuleRig {
    final class Answers {
        var messages: [String] = []
        var choice: Int?
        var savePath: String?
        var questions: [String] = []
        var opened: [URL] = []
    }

    let files: EditorRig
    let answers = Answers()
    let context: TinykastContext
    private let defaults: ScratchDefaults
    private(set) var module: EditorModule

    init(_ label: String) throws {
        files = try EditorRig(label)
        defaults = try ScratchDefaults(label)
        var feedback = TinykastFeedback()
        feedback.message = { [answers] text, _ in answers.messages.append(text) }
        feedback.choose = { [answers] title, _, _ in
            answers.questions.append(title)
            return answers.choice
        }
        context = TinykastContext(
            switchStore: TinykastSwitchStore(defaults: defaults.defaults, switches: EditorAddon.switches),
            values: TinykastValueStore(defaults: defaults.defaults), feedback: feedback, hub: .unavailable,
            now: { Date(timeIntervalSince1970: 1_796_523_600) }, onTapsChanged: {}, onCommandsChanged: {})
        context.values.set(files.notesPath, for: EditorNotesFolder.valueKey)
        context.switchStore.set(EditorAddon.switchID, on: true)
        context.switchStore.set(EditorAddon.notesSwitchID, on: true)
        module = Self.makeModule(context, files, answers)
        module.start()
    }

    isolated deinit { module.stop() }

    /// A second launch: the module is stopped and a new one starts over the same stores.
    func relaunch() {
        module.stop()
        module = Self.makeModule(context, files, answers)
        module.start()
    }

    func open(_ path: String) async throws -> EditorWindowController {
        try #require(await module.open(path))
    }

    func type(_ text: String, in controller: EditorWindowController) {
        controller.textView.insertText(text, replacementRange: controller.textView.selectedRange())
    }

    private static func makeModule(_ context: TinykastContext, _ files: EditorRig, _ answers: Answers) -> EditorModule {
        EditorModule(
            context: context,
            environment: EditorModule.Environment(
                recoveryDirectory: files.recovery.directory, recentURL: files.recents.url, home: files.root,
                sleep: { [waits = files.waits] in try await waits.suspend(for: $0) },
                openURL: { [answers] in answers.opened.append($0) }, chooseFiles: { [] },
                chooseSavePath: { [answers] _, _ in answers.savePath }, ordersWindowsFront: false))
    }
}
