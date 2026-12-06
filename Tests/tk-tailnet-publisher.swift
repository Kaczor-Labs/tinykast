import Darwin
import Foundation
import Synchronization
import Testing

@testable import Tinycast

/// Real files on the scratch volume; a cross-volume move is a rename that answers `EXDEV`.
@Suite(.timeLimit(.minutes(1)))
struct TailnetPublisherTests {
    private struct Folders {
        let scratch: ScratchDirectory
        var staging: URL { scratch.url.appending(path: "staging", directoryHint: .isDirectory) }
        var folder: URL { scratch.url.appending(path: "received", directoryHint: .isDirectory) }

        init(_ label: String) throws {
            scratch = try ScratchDirectory(label)
            for url in [staging, folder] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        }

        func staged(_ name: String, _ text: String = "hello", mode: Int = 0o644) throws -> URL {
            let url = staging.appending(path: name)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            return url
        }

        func names(_ url: URL) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
        }
    }

    private static func inode(_ url: URL) -> UInt64 {
        var info = stat()
        return lstat(url.path, &info) == 0 ? UInt64(info.st_ino) : 0
    }

    private static func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    @Test func aStagedFileTakesItsNameByRenameWithTheMarkAndNoExecutableBit() throws {
        let folders = try Folders("tailnet-publish")
        let staged = try folders.staged("run.command", "#!/bin/sh\n", mode: 0o4755)
        let inode = Self.inode(staged)

        let outcome = try TailnetPublisher().publish(staged, into: folders.folder)

        let target = folders.folder.appending(path: "run.command")
        #expect(outcome == .published(target, marked: true))
        #expect(Self.inode(target) == inode && TailnetReceiveRig.mode(target) == 0o644)
        #expect(TailnetReceiveRig.isQuarantined(target))
        #expect(folders.names(folders.staging).isEmpty && folders.names(folders.folder) == ["run.command"])
    }

    @Test func aMarkTheCLIAlreadySetIsKept() throws {
        let folders = try Folders("tailnet-publish-mark")
        let staged = try folders.staged("a.txt")
        let mark = "0083;00000000;Tailscale;"
        #expect(setxattr(staged.path, TailnetPublisher.quarantineName, mark, mark.utf8.count, 0, 0) == 0)

        _ = try TailnetPublisher().publish(staged, into: folders.folder)

        var buffer = [UInt8](repeating: 0, count: 64)
        let count = getxattr(folders.folder.appending(path: "a.txt").path, TailnetPublisher.quarantineName, &buffer, 64, 0, 0)
        #expect(count > 0 && String(decoding: buffer[..<max(0, count)], as: UTF8.self) == mark)
    }

    @Test func aTakenNameIsNeverReplacedAlsoWhenItDiffersOnlyInCase() throws {
        let folders = try Folders("tailnet-publish-collision")
        try Data("old".utf8).write(to: folders.folder.appending(path: "report.pdf"))

        let same = try TailnetPublisher().publish(try folders.staged("report.pdf", "new"), into: folders.folder)
        let cased = try TailnetPublisher().publish(try folders.staged("Report.PDF", "cased"), into: folders.folder)
        let plain = try TailnetPublisher().publish(try folders.staged("report", "plain"), into: folders.folder)

        #expect(same == .published(folders.folder.appending(path: "report (2).pdf"), marked: true))
        #expect(cased == .published(folders.folder.appending(path: "Report (2).PDF"), marked: true)
            || cased == .published(folders.folder.appending(path: "Report (3).PDF"), marked: true)
            || cased == .published(folders.folder.appending(path: "Report.PDF"), marked: true))
        #expect(plain == .published(folders.folder.appending(path: "report"), marked: true))
        #expect(Self.text(folders.folder.appending(path: "report.pdf")) == "old")
        #expect(Self.text(folders.folder.appending(path: "report (2).pdf")) == "new")
        #expect(folders.names(folders.folder).count == 4 && folders.names(folders.staging).isEmpty)
        if case .published(let url, _) = cased { #expect(Self.text(url) == "cased") }
    }

    @Test func aLinkAFolderAPipeAndAHardLinkedFileAreRefusedAndRemoved() throws {
        let folders = try Folders("tailnet-publish-hostile")
        let secret = folders.scratch.url.appending(path: "secret.txt")
        try Data("secret".utf8).write(to: secret)
        let link = folders.staging.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        let directory = folders.staging.appending(path: "folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data("inner".utf8).write(to: directory.appending(path: "inner.txt"))
        let pipe = folders.staging.appending(path: "pipe")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        let twice = try folders.staged("twice.txt")
        let other = folders.scratch.url.appending(path: "other-name.txt")
        #expect(Darwin.link(twice.path, other.path) == 0)

        for entry in [link, directory, pipe, twice] {
            #expect(try TailnetPublisher().publish(entry, into: folders.folder) == .refused)
        }
        let theirs = try folders.staged("theirs.txt")
        #expect(try TailnetPublisher(owner: getuid() + 1).publish(theirs, into: folders.folder) == .refused)

        #expect(folders.names(folders.staging).isEmpty && folders.names(folders.folder).isEmpty)
        #expect(Self.text(secret) == "secret" && Self.text(other) == "hello")
    }

    @Test func aNameIsCleanedAndTheFileStaysInsideTheReceiveFolder() throws {
        let folders = try Folders("tailnet-publish-name")

        let dotted = try TailnetPublisher().publish(try folders.staged(".zshrc"), into: folders.folder)
        let hidden = try TailnetPublisher().publish(try folders.staged("in\u{202E}voice\u{7}.txt"), into: folders.folder)

        #expect(dotted == .published(folders.folder.appending(path: "_zshrc"), marked: true))
        #expect(hidden == .published(folders.folder.appending(path: "invoice.txt"), marked: true))
        #expect(folders.names(folders.folder) == ["_zshrc", "invoice.txt"])
    }

    @Test func anotherVolumeGetsAnExclusiveSyncedCopyAndTheStagedFileGoesLast() throws {
        let folders = try Folders("tailnet-publish-exdev")
        try Data("old".utf8).write(to: folders.folder.appending(path: "big.bin"))
        let bytes = TailnetTestSupport.bytes(300_000)
        let staged = folders.staging.appending(path: "big.bin")
        try bytes.write(to: staged)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
        let inode = Self.inode(staged)
        let staging = folders.staging.path
        let steps = Mutex<[String]>([])
        var publisher = TailnetPublisher()
        publisher.exclusiveRename = { from, to in
            guard !from.hasPrefix(staging) else {
                errno = EXDEV
                return -1
            }
            return renamex_np(from, to, UInt32(RENAME_EXCL))
        }
        let (mark, sync) = (publisher.setMark, publisher.sync)
        publisher.setMark = { descriptor, value in
            steps.withLock { $0.append("mark") }
            return mark(descriptor, value)
        }
        publisher.sync = { descriptor in
            steps.withLock { $0.append("sync") }
            return sync(descriptor)
        }

        let outcome = try publisher.publish(staged, into: folders.folder)

        let target = folders.folder.appending(path: "big (2).bin")
        #expect(outcome == .published(target, marked: true))
        #expect(steps.withLock { $0 } == ["mark", "mark", "sync"])
        #expect(try Data(contentsOf: target) == bytes && Self.inode(target) != inode)
        #expect(TailnetReceiveRig.mode(target) == 0o644 && TailnetReceiveRig.isQuarantined(target))
        #expect(Self.text(folders.folder.appending(path: "big.bin")) == "old")
        #expect(folders.names(folders.folder) == ["big (2).bin", "big.bin"] && folders.names(folders.staging).isEmpty)
    }

    @Test(arguments: [false, true])
    func aVolumeThatKeepsNoMarkStillGetsTheFileAndSaysSo(_ otherVolume: Bool) throws {
        let folders = try Folders("tailnet-publish-unmarked")
        let staged = try folders.staged("a.txt")
        let staging = folders.staging.path
        var publisher = TailnetPublisher()
        publisher.setMark = { _, _ in false }
        if otherVolume {
            publisher.exclusiveRename = { from, to in
                guard !from.hasPrefix(staging) else {
                    errno = EXDEV
                    return -1
                }
                return renamex_np(from, to, UInt32(RENAME_EXCL))
            }
        }

        let outcome = try publisher.publish(staged, into: folders.folder)

        #expect(outcome == .published(folders.folder.appending(path: "a.txt"), marked: false))
        #expect(Self.text(folders.folder.appending(path: "a.txt")) == "hello")
    }

    @Test func aFailedCopyLeavesTheStagedFileAndNoPartialBehind() throws {
        let folders = try Folders("tailnet-publish-failed")
        let staged = try folders.staged("a.txt")
        var publisher = TailnetPublisher()
        publisher.exclusiveRename = { from, _ in
            errno = from.hasSuffix(".partial") ? EIO : EXDEV
            return -1
        }

        #expect(throws: POSIXError.self) { try publisher.publish(staged, into: folders.folder) }

        #expect(folders.names(folders.folder).isEmpty && Self.text(staged) == "hello")
    }

    @Test func aFileSwappedInAfterTheChecksNeverKeepsTheName() throws {
        let folders = try Folders("tailnet-publish-swap")
        let staged = try folders.staged("a.txt", "checked")
        var publisher = TailnetPublisher()
        publisher.exclusiveRename = { from, to in
            if from == staged.path, !to.hasPrefix(from) {
                unlink(from)
                FileManager.default.createFile(atPath: from, contents: Data("swapped".utf8))
            }
            return renamex_np(from, to, UInt32(RENAME_EXCL))
        }

        #expect(throws: TailnetPublisher.Swapped.self) { try publisher.publish(staged, into: folders.folder) }

        #expect(folders.names(folders.folder).isEmpty && Self.text(staged) == "swapped")
    }
}
