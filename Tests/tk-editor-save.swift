import Foundation
import Testing

@testable import Tinycast

@MainActor
struct EditorSaveTests {
    private let rig: EditorRig

    init() throws {
        rig = try EditorRig("editor-save")
    }

    private func mode(_ path: String) throws -> mode_t {
        var info = stat()
        try #require(lstat(path, &info) == 0)
        return info.st_mode
    }

    private func attribute(_ name: String, of path: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: 256)
        let length = getxattr(path, name, &buffer, buffer.count, 0, 0)
        return length < 0 ? nil : String(decoding: buffer.prefix(length), as: UTF8.self)
    }

    @Test func anAtomicSaveReplacesTheInodeAndLeavesNoTemporaryFile() throws {
        let path = try rig.write("a/doc.md", "old")
        let before = try EditorRig.identity(path)

        let strategy = try EditorFileIO.write(Data("new text".utf8), to: path)

        #expect(strategy == .atomic)
        #expect(try rig.bytes(path) == Data("new text".utf8))
        #expect(try EditorRig.identity(path).inode != before.inode)
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.root + "/a") == ["doc.md"])
    }

    @Test(arguments: [mode_t(0o600), 0o755, 0o640])
    func anAtomicSaveKeepsTheFilesPermissions(_ permissions: mode_t) throws {
        let path = try rig.write("doc.md", "old")
        try #require(chmod(path, permissions) == 0)

        #expect(try EditorFileIO.write(Data("new".utf8), to: path) == .atomic)

        #expect(try mode(path) & 0o7777 == permissions)
    }

    @Test(arguments: ["user.test", "com.apple.metadata:_kMDItemUserTags"])
    func anAtomicSaveKeepsExtendedAttributes(_ name: String) throws {
        let path = try rig.write("doc.md", "old")
        try #require(setxattr(path, name, "1", 1, 0, 0) == 0)

        #expect(try EditorFileIO.write(Data("new".utf8), to: path) == .atomic)

        #expect(attribute(name, of: path) == "1")
    }

    @Test func anAtomicSaveKeepsTheCreationDateAndMovesTheModificationDate() throws {
        let path = try rig.write("doc.md", "old")
        let long = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.creationDate: long, .modificationDate: long], ofItemAtPath: path)

        try EditorFileIO.write(Data("new".utf8), to: path)

        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect(attributes[.creationDate] as? Date == long)
        #expect(try #require(attributes[.modificationDate] as? Date) > long)
    }

    @Test func aSymbolicLinkIsKeptAndItsTargetTakesTheBytes() async throws {
        let target = try rig.write("real/doc.md", "old")
        let link = rig.root + "/link.md"
        try #require(symlink("real/doc.md", link) == 0)
        let pair = try await rig.session(link)

        rig.type(" and new", into: pair)
        #expect(await pair.session.save() == .saved)

        #expect(pair.session.path == target)
        #expect(pair.session.displayPath == link)
        #expect(try mode(link) & S_IFMT == S_IFLNK)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == "real/doc.md")
        #expect(try rig.bytes(target) == Data("old and new".utf8))
    }

    @Test func aChainOfLinksResolvesToTheFileOnce() async throws {
        let target = try rig.write("real/doc.md", "x")
        try #require(symlink(target, rig.root + "/first.md") == 0)
        try #require(symlink("first.md", rig.root + "/second.md") == 0)

        #expect(try await EditorFileIO.load(rig.root + "/second.md").get().path == target)
    }

    @Test func aDanglingLinkRefusesToOpen() async throws {
        try #require(symlink("missing.md", rig.root + "/link.md") == 0)

        #expect(await EditorFileIO.load(rig.root + "/link.md") == .failure(.dangling))
    }

    @Test func aHardLinkedFileIsWrittenInPlaceSoBothNamesSeeIt() throws {
        let path = try rig.write("doc.md", "old content")
        let other = rig.root + "/other.md"
        try #require(link(path, other) == 0)
        let before = try EditorRig.identity(path)
        var drafted = false

        let strategy = try EditorFileIO.write(Data("new".utf8), to: path) {
            drafted = true
            return true
        }

        #expect(strategy == .inPlace)
        #expect(drafted)
        #expect(try EditorRig.identity(path).inode == before.inode)
        #expect(try rig.bytes(path) == Data("new".utf8))
        #expect(try rig.bytes(other) == Data("new".utf8))
    }

    @Test func anInPlaceSaveStopsWhenItsDraftCannotBeWritten() throws {
        let path = try rig.write("doc.md", "old")
        try #require(link(path, rig.root + "/other.md") == 0)

        #expect(throws: EditorFileIO.WriteError.self) {
            try EditorFileIO.write(Data("new".utf8), to: path) { false }
        }
        #expect(try rig.bytes(path) == Data("old".utf8))
    }

    @Test func aFileInAFolderThatCannotTakeASiblingIsWrittenInPlace() throws {
        let path = try rig.write("locked/doc.md", "old")
        try #require(chmod(rig.root + "/locked", 0o555) == 0)
        defer { chmod(rig.root + "/locked", 0o755) }

        #expect(try EditorFileIO.write(Data("new".utf8), to: path) == .inPlace)
        #expect(try rig.bytes(path) == Data("new".utf8))
    }

    @Test func aMissingTargetIsCreated() throws {
        let path = rig.root + "/fresh.md"

        #expect(try EditorFileIO.write(Data("hello".utf8), to: path) == .created)
        #expect(try rig.bytes(path) == Data("hello".utf8))
        #expect(try mode(path) & 0o777 == 0o644)
    }

    @Test func theSavedBaselineIsTheDigestOfTheBytesWritten() async throws {
        let path = try rig.write("doc.md", "old")
        let loaded = try await EditorFileIO.load(path).get()
        let data = Data("new".utf8)

        let outcome = await EditorFileIO.save(data, to: path, baseline: loaded.baseline) { true }

        #expect(
            outcome
                == .saved(EditorBaseline(identity: try EditorRig.identity(path), digest: EditorBaseline.digest(of: data))))
    }

    @Test func aSaveOverAFileThatChangedWritesNothing() async throws {
        let path = try rig.write("doc.md", "old")
        let loaded = try await EditorFileIO.load(path).get()
        try rig.replace(path, with: "theirs")

        #expect(await EditorFileIO.save(Data("mine".utf8), to: path, baseline: loaded.baseline) { true } == .changed)
        #expect(try rig.bytes(path) == Data("theirs".utf8))
    }

    @Test func aSaveOverAFileThatWasOnlyTouchedGoesThrough() async throws {
        let path = try rig.write("doc.md", "old")
        let loaded = try await EditorFileIO.load(path).get()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 5)], ofItemAtPath: path)

        #expect(EditorFileIO.preSaveCheck(path, baseline: loaded.baseline) == .clear)
    }

    @Test func aSaveOverADeletedFileWritesNothing() async throws {
        let path = try rig.write("doc.md", "old")
        let loaded = try await EditorFileIO.load(path).get()
        try FileManager.default.removeItem(atPath: path)

        #expect(await EditorFileIO.save(Data("mine".utf8), to: path, baseline: loaded.baseline) { true } == .deleted)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func anEmptyFileIsPresentAndOnlyAMissingOneIsGone() throws {
        let path = try rig.write("empty.md", "")

        #expect(EditorFileIO.probe(path) == .present(try EditorRig.identity(path)))
        #expect(try EditorRig.identity(path).size == 0)
        #expect(EditorFileIO.probe(rig.root + "/missing.md") == .gone)
    }

    @Test func aReadStopsOneByteOverTheCapSoAHugeReplacementIsNeverLoadedWhole() throws {
        let path = try rig.write("doc.md", "one")
        let baseline = try #require(EditorFileIO.read(path)).data
        try #require(truncate(path, off_t(EditorSizePolicy.openLimit + 4096)) == 0)

        #expect(EditorFileIO.read(path)?.data.count == EditorSizePolicy.openLimit + 1)
        let stale = EditorBaseline(identity: nil, digest: EditorBaseline.digest(of: baseline))
        #expect(EditorFileIO.preSaveCheck(path, baseline: stale) == .changed)
    }

    @Test(arguments: [(20_971_521, false), (20_971_520, true)])
    func aFileOverTwentyMegabytesIsRefusedBeforeItIsRead(_ size: Int, _ opens: Bool) async throws {
        let path = rig.root + "/big.txt"
        FileManager.default.createFile(atPath: path, contents: nil)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try handle.truncate(atOffset: UInt64(size - 1))
        try handle.write(contentsOf: Data("a".utf8))
        try handle.close()

        let result = await EditorFileIO.load(path)

        // A sparse file reads as zeroes, so the one under the cap is refused as binary instead.
        #expect(result == .failure(opens ? .binary : .tooLarge))
    }

    @Test func aFolderAndAMissingFileAreRefused() async {
        #expect(await EditorFileIO.load(rig.root) == .failure(.directory))
        #expect(await EditorFileIO.load(rig.root + "/missing.md") == .failure(.unreadable))
    }

    @Test func aFileWithoutWritePermissionLoadsAsUnwritable() async throws {
        let path = try rig.write("locked.md", "text")
        try #require(chmod(path, 0o444) == 0)

        #expect(try await EditorFileIO.load(path).get().isWritable == false)
        #expect(try mode(path) & 0o777 == 0o444)
    }
}
