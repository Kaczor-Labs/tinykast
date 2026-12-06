import Foundation
import Testing

@testable import Tinycast

@MainActor
struct EditorWatchTests {
    private static func sample(_ size: Int64, inode: UInt64 = 1) -> EditorDiskIdentity {
        EditorDiskIdentity(device: 1, inode: inode, size: size, mtimeNanoseconds: size)
    }

    // MARK: - Settle rule

    @Test func twoEqualSamplesOneHundredFiftyMillisecondsApartSettle() {
        var rule = EditorSettleRule()
        let file = Self.sample(10)

        #expect(rule.observe(file) == .wait(ms: 150))
        #expect(rule.observe(file) == .settled(file))
    }

    @Test func aFileStillBeingWrittenIsNotSettledUntilItStopsChanging() {
        var rule = EditorSettleRule()

        #expect(rule.observe(Self.sample(0)) == .wait(ms: 150))
        #expect(rule.observe(Self.sample(65_536)) == .wait(ms: 150))
        #expect(rule.observe(Self.sample(1_048_576)) == .wait(ms: 150))
        #expect(rule.observe(Self.sample(1_048_576)) == .settled(Self.sample(1_048_576)))
    }

    @Test func anEmptyFileIsARealFileAndNeverMeansDeleted() {
        var rule = EditorSettleRule()
        let empty = Self.sample(0)

        #expect(rule.observe(empty) == .wait(ms: 150))
        #expect(rule.observe(empty) == .settled(empty))
    }

    @Test func onlyAPathThatStaysMissingIsGone() {
        var rule = EditorSettleRule()

        #expect(rule.observe(nil) == .wait(ms: 150))
        #expect(rule.observe(nil) == .gone)
    }

    @Test func aFileDeletedAndCreatedAgainSettlesOnTheNewOne() {
        var rule = EditorSettleRule()
        let recreated = Self.sample(10, inode: 2)

        #expect(rule.observe(Self.sample(10)) == .wait(ms: 150))
        #expect(rule.observe(nil) == .wait(ms: 150))
        #expect(rule.observe(recreated) == .wait(ms: 150))
        #expect(rule.observe(recreated) == .settled(recreated))
    }

    @Test func waitingStopsAfterTwoSecondsAndActsOnTheLastSample() {
        var rule = EditorSettleRule()
        var waited = 0
        var size: Int64 = 0
        var verdict: EditorSettleRule.Step?
        while verdict == nil {
            size += 1
            switch rule.observe(Self.sample(size)) {
            case .wait(let ms): waited += ms
            case let step: verdict = step
            }
        }

        #expect(waited == 2000)
        #expect(verdict == .settled(Self.sample(size)))
    }

    // MARK: - Conflict policy

    @Test(arguments: [
        (false, EditorConflictPolicy.DiskEvent.unchanged, EditorConflictPolicy.Action.ignore),
        (true, .unchanged, .ignore), (false, .changed, .reload), (true, .changed, .banner(.changed)),
        (false, .gone, .banner(.deleted)), (true, .gone, .banner(.deleted)),
        (true, .moved(to: "/b", sameVolume: true), .follow("/b")),
        (false, .moved(to: "/b", sameVolume: false), .banner(.deleted))
    ])
    func aDiskEventMapsToOneAction(
        _ row: (isDirty: Bool, event: EditorConflictPolicy.DiskEvent, action: EditorConflictPolicy.Action)
    ) {
        #expect(EditorConflictPolicy.action(isDirty: row.isDirty, event: row.event) == row.action)
    }

    // MARK: - Live kqueue

    private func events(
        _ watcher: EditorFileWatcher, _ path: String
    ) -> (id: UUID, stream: AsyncStream<EditorFileWatcher.Event>) {
        let (stream, continuation) = AsyncStream<EditorFileWatcher.Event>.makeStream()
        return (watcher.watch(path) { continuation.yield($0) }, stream)
    }

    private func first(
        _ wanted: EditorFileWatcher.Event, in stream: AsyncStream<EditorFileWatcher.Event>
    ) async -> EditorFileWatcher.Event? {
        for await event in stream where event == wanted { return event }
        return nil
    }

    @Test(.timeLimit(.minutes(1)))
    func aWriteThroughTheSameInodeIsSeenOnTheFile() async throws {
        let rig = try EditorRig("editor-kqueue")
        let path = try rig.write("doc.md", "one")
        let watch = events(rig.watcher, path)

        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(" two".utf8))
        try handle.close()

        #expect(await first(.file, in: watch.stream) == .file)
    }

    @Test(.timeLimit(.minutes(1)))
    func aReplacementByRenameIsSeenThroughTheFolder() async throws {
        let rig = try EditorRig("editor-kqueue")
        let path = try rig.write("doc.md", "one")
        let watch = events(rig.watcher, path)

        try rig.replace(path, with: "two")

        #expect(await first(.folder, in: watch.stream) == .folder)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRenamedFileReportsWhereItWent() async throws {
        let rig = try EditorRig("editor-kqueue")
        let path = try rig.write("doc.md", "one")
        let watch = events(rig.watcher, path)

        #expect(rename(path, rig.root + "/moved.md") == 0)

        #expect(await first(.renamed, in: watch.stream) == .renamed)
        #expect(rig.watcher.path(of: watch.id) == rig.root + "/moved.md")
    }

    @Test func filesInOneFolderShareItsSourceAndCancellingClosesEveryDescriptor() async throws {
        let rig = try EditorRig("editor-kqueue")
        let first = rig.watcher.watch(try rig.write("a/one.md", "")) { _ in }
        let second = rig.watcher.watch(try rig.write("a/two.md", "")) { _ in }
        let third = rig.watcher.watch(try rig.write("b/three.md", "")) { _ in }

        #expect(rig.watcher.sourceCount == 5)
        #expect(rig.openDescriptors() == 5)

        for id in [first, second, third] { rig.watcher.cancel(id) }
        await rig.drain()

        #expect(rig.watcher.sourceCount == 0)
        #expect(rig.openDescriptors() == 0)
    }

    // MARK: - A session and the disk

    @Test(.timeLimit(.minutes(1)))
    func anExternalReplaceOfACleanBufferReloadsItWithNoBanner() async throws {
        let rig = try EditorRig("editor-watch", passesTime: false)
        let path = try rig.write("doc.md", "one")
        let pair = try await rig.session(path)
        var waits = rig.waits.waits.makeAsyncIterator()

        try rig.replace(path, with: "two")
        try #require(await waits.next()).release()

        #expect(await pair.host.nextLoad() == "two")
        let flash = try #require(await waits.next())
        #expect(flash.duration == .milliseconds(1500))
        #expect(pair.session.justReloaded)
        #expect(pair.session.banner == nil)
        #expect(!pair.session.isDirty)
        rig.waits.releaseAll()
        await pair.session.quiesce()
        #expect(!pair.session.justReloaded)
    }

    @Test(.timeLimit(.minutes(1)))
    func anExternalReplaceOfADirtyBufferShowsTheBannerAndLeavesTheText() async throws {
        let rig = try EditorRig("editor-watch")
        let path = try rig.write("doc.md", "one")
        let pair = try await rig.session(path)
        rig.type(" mine", into: pair)

        try rig.replace(path, with: "theirs")
        await rig.until { pair.session.banner == .changed }

        #expect(pair.host.text == "one mine")
        #expect(pair.host.loads.isEmpty)
        #expect(await pair.session.save() == .blocked)
        #expect(try rig.bytes(path) == Data("theirs".utf8))
    }

    @Test func keepMineMakesTheNextSaveOverwriteOnPurpose() async throws {
        let rig = try EditorRig("editor-watch")
        let path = try rig.write("doc.md", "one")
        let pair = try await rig.session(path)
        rig.type(" mine", into: pair)
        try rig.replace(path, with: "theirs")
        #expect(await pair.session.save() == .blocked)

        await pair.session.keepMine()

        #expect(pair.session.banner == nil)
        #expect(pair.session.isDirty)
        #expect(await pair.session.save() == .saved)
        #expect(try rig.bytes(path) == Data("one mine".utf8))
    }

    @Test func reloadDropsTheEditsAndTheirDraft() async throws {
        let rig = try EditorRig("editor-watch")
        let path = try rig.write("doc.md", "one")
        let pair = try await rig.session(path)
        rig.type(" mine", into: pair)
        pair.session.writeDraftNow()
        try rig.replace(path, with: "theirs")
        #expect(await pair.session.save() == .blocked)

        await pair.session.reloadFromDisk()

        #expect(pair.host.text == "theirs")
        #expect(!pair.session.isDirty)
        #expect(pair.session.banner == nil)
        #expect(rig.recovery.drafts().isEmpty)
    }

    @Test func aSaveAfterTheDiskChangedWritesNothingAndShowsTheBanner() async throws {
        let rig = try EditorRig("editor-watch")
        let path = try rig.write("doc.md", "one")
        let pair = try await rig.session(path)
        rig.type(" mine", into: pair)
        try rig.replace(path, with: "theirs")

        #expect(await pair.session.save() == .blocked)

        #expect(pair.session.banner == .changed)
        #expect(try rig.bytes(path) == Data("theirs".utf8))
    }

    @Test(.timeLimit(.minutes(1)))
    func aTruncateThenWriteNeverShowsAnEmptyOrPartialBuffer() async throws {
        let rig = try EditorRig("editor-watch", passesTime: false)
        let path = try rig.write("doc.md", "before")
        let pair = try await rig.session(path)
        let chunk = String(repeating: "0123456789abcdef", count: 4096)
        let chunks = 16
        var waits = rig.waits.waits.makeAsyncIterator()

        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try handle.truncate(atOffset: 0)
        // The writer puts down a chunk every 50 ms, so three land between two samples.
        for written in stride(from: 0, to: chunks, by: 3) {
            let wait = try #require(await waits.next())
            #expect(wait.duration == .milliseconds(150))
            for _ in written..<min(written + 3, chunks) { try handle.write(contentsOf: Data(chunk.utf8)) }
            wait.release()
        }
        try handle.close()
        try #require(await waits.next()).release()

        #expect(await pair.host.nextLoad() == String(repeating: chunk, count: chunks))
        rig.waits.releaseAll()
        await pair.session.quiesce()
        #expect(pair.host.loads.count == 1)
        #expect(pair.session.banner == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFileDeletedAndRecreatedWithTheSameBytesChangesNothing() async throws {
        let rig = try EditorRig("editor-watch", passesTime: false)
        let path = try rig.write("doc.md", "same")
        let pair = try await rig.session(path)
        var waits = rig.waits.waits.makeAsyncIterator()

        try FileManager.default.removeItem(atPath: path)
        let missing = try #require(await waits.next())
        try rig.write("doc.md", "same")
        missing.release()
        try #require(await waits.next()).release()
        rig.waits.releaseAll()
        await pair.session.quiesce()

        #expect(pair.session.banner == nil)
        #expect(pair.host.loads.isEmpty)
        #expect(!pair.session.isDirty)
        #expect(pair.session.baseline?.identity == (try EditorRig.identity(path)))
    }

    @Test(.timeLimit(.minutes(1)))
    func aDeletedExternalFileShowsTheBannerAndSaveCreatesItAgain() async throws {
        let rig = try EditorRig("editor-watch")
        let path = try rig.write("doc.md", "one")
        let pair = try await rig.session(path)

        try FileManager.default.removeItem(atPath: path)
        await rig.until { pair.session.banner == .deleted }

        #expect(pair.session.isDirty)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(await pair.session.save() == .saved)
        #expect(try rig.bytes(path) == Data("one".utf8))
        #expect(pair.session.banner == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRenameOnTheSameVolumeIsFollowed() async throws {
        let rig = try EditorRig("editor-watch")
        let path = try rig.write("doc.md", "one")
        let moved = rig.root + "/renamed.md"
        let pair = try await rig.session(path)

        #expect(rename(path, moved) == 0)
        await rig.until { pair.session.path == moved }

        #expect(pair.session.displayPath == moved)
        #expect(pair.session.banner == nil)
        rig.type(" two", into: pair)
        #expect(await pair.session.save() == .saved)
        #expect(try rig.bytes(moved) == Data("one two".utf8))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [".Trash", ".Trashes/501"])
    func aFileMovedToTheTrashIsDeletedNotFollowed(_ trash: String) async throws {
        let rig = try EditorRig("editor-watch")
        let path = try rig.write("doc.md", "one")
        try FileManager.default.createDirectory(atPath: rig.root + "/" + trash, withIntermediateDirectories: true)
        let pair = try await rig.session(path)

        #expect(rename(path, rig.root + "/" + trash + "/doc.md") == 0)
        await rig.until { pair.session.banner == .deleted }

        #expect(pair.session.path == path)
    }

    @Test(.timeLimit(.minutes(2)))
    func aHundredSavesBesideAnotherProcessTouchingTheFileRaiseNoFalseBanner() async throws {
        let rig = try EditorRig("editor-watch")
        let path = try rig.write("doc.md", "")
        let pair = try await rig.session(path)
        let toucher = Task.detached {
            while !Task.isCancelled {
                utimes(path, nil)
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        defer { toucher.cancel() }

        for round in 0..<100 {
            rig.type("x", into: pair)
            #expect(await pair.session.save() == .saved, "round \(round)")
            #expect(pair.session.banner == nil, "round \(round)")
        }
        toucher.cancel()
        await pair.session.quiesce()

        #expect(pair.session.banner == nil)
        #expect(pair.host.loads.isEmpty)
        #expect(try rig.bytes(path) == Data(String(repeating: "x", count: 100).utf8))
    }

    @Test func aClosedSessionWatchesNothing() async throws {
        let rig = try EditorRig("editor-watch")
        let pair = try await rig.session(try rig.write("doc.md", "one"))
        #expect(rig.watcher.sourceCount == 2)

        pair.session.close()
        await rig.drain()

        #expect(rig.watcher.sourceCount == 0)
        #expect(rig.openDescriptors() == 0)
    }
}
