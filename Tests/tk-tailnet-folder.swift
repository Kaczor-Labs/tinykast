import Darwin
import Foundation
import Testing

@testable import Tinycast

/// Folders through the real `/usr/bin/bsdtar` into a stand-in `tailscale`; no Tailscale is run.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TailnetFolderTests {
    private typealias Support = TailnetTestSupport

    private static let big = Support.bytes(300_000)

    /// `a.txt`, `sub/big.bin`, an empty folder and a link, in a folder called `name`.
    private static func tree(named name: String, in world: TailnetWorld) throws -> URL {
        let manager = FileManager.default
        let folder = world.files.appending(path: name, directoryHint: .isDirectory)
        try manager.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        try manager.createDirectory(at: folder.appending(path: "empty"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: folder.appending(path: "a.txt"))
        try big.write(to: folder.appending(path: "sub/big.bin"))
        try manager.createSymbolicLink(atPath: folder.appending(path: "link").path, withDestinationPath: "./a.txt")
        return folder
    }

    private static func run(_ tool: String, _ arguments: [String]) async throws -> Int32 {
        try await ChildProcess(executable: URL(filePath: tool), arguments: arguments, environment: [:])
            .capture(limit: 1 << 20).status
    }

    /// The folder the stand-in's `received.zip` unpacks to, after the zip itself was checked.
    private static func unpacked(_ world: TailnetWorld) async throws -> URL {
        let zip = world.bin.appending(path: "received.zip").path
        let folder = world.scratch.url.appending(path: "unpacked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(try await run("/usr/bin/unzip", ["-tq", zip]) == 0)
        #expect(try await run("/usr/bin/bsdtar", ["-xf", zip, "-C", folder.path]) == 0)
        return folder
    }

    @Test(arguments: ["photos", "-L", "-evil", "-Cx", "@x", "zdjęcia"])
    func aFolderArrivesAsOneStoredZipOfItsTree(_ name: String) async throws {
        let world = try TailnetWorld("tailnet-folder")
        world.selection = [try Self.tree(named: name, in: world)]
        try world.status(Support.oneDevice())
        try world.cli(send: #"/bin/cat > "$dir/received.zip""#)
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        let result = try #require(await world.pill.nextResult())

        #expect(result.tone == .success && result.text.contains(name + ".zip"))
        #expect(world.text("calls") == "--name=\(name).zip|-|192.0.2.10:\n")
        let unpacked = try await Self.unpacked(world)
        let root = unpacked.appending(path: name)
        #expect(try FileManager.default.contentsOfDirectory(atPath: unpacked.path) == [name])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["a.txt", "empty", "link", "sub"])
        #expect(try Data(contentsOf: root.appending(path: "sub/big.bin")) == Self.big)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root.appending(path: "link").path) == "./a.txt")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "empty").path).isEmpty)
        #expect(!module.isSending && world.calls.stillOpen == 0 && world.calls.peakOpen == 5)
    }

    @Test func anEmptyFolderArrivesAsAZipOfThatOneFolder() async throws {
        let world = try TailnetWorld("tailnet-folder-empty")
        let folder = world.files.appending(path: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        world.selection = [folder]
        try world.status(Support.oneDevice())
        try world.cli(send: #"/bin/cat > "$dir/received.zip""#)
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        let result = try #require(await world.pill.nextResult())

        #expect(result.tone == .success && result.text.contains("empty.zip"))
        #expect(world.pill.progress.allSatisfy { $0.phase == .finishing })
        let unpacked = try await Self.unpacked(world)
        #expect(try FileManager.default.contentsOfDirectory(atPath: unpacked.path) == ["empty"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: unpacked.appending(path: "empty").path).isEmpty)
        #expect(world.calls.stillOpen == 0)
    }

    @Test func aFoldersProgressIsWhatThePumpWroteAndEndsOnFinishing() async throws {
        let world = try TailnetWorld("tailnet-folder-progress")
        world.selection = [try Self.tree(named: "photos", in: world)]
        try world.status(Support.oneDevice())
        let gate = try world.gate("gate1")
        try world.cli(send: #"/bin/cat > /dev/null; read _ < "$dir/gate1"; exit 0"#)
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        let held = await Support.reach(gate)
        world.clock.tick()
        let finishing = await world.pill.nextProgress { $0.phase == .finishing }
        #expect(module.isSending)
        close(held)
        let result = try #require(await world.pill.nextResult())

        #expect(finishing?.name == "photos.zip" && result.tone == .success)
        #expect(world.pill.progress.compactMap(\.percent).allSatisfy { $0 <= TailnetProgress.cap })
    }

    @Test func aFolderThatBecameALinkOrAnotherFolderIsSkippedAtItsTurn() async throws {
        let world = try TailnetWorld("tailnet-folder-swap")
        let outside = try Self.tree(named: "outside", in: world)
        let swapped = try Self.tree(named: "swapped", in: world)
        let replaced = try Self.tree(named: "replaced", in: world)
        let linked = world.files.appending(path: "linked", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: outside.path)
        world.selection = [swapped, linked, replaced, try world.file("kept.txt", Data("kept".utf8))]
        try world.status(Support.oneDevice())
        try world.cli(send: #"/bin/cat > "$dir/received-$name""#)
        world.pick = { peers, _ in
            try? FileManager.default.removeItem(at: swapped)
            try? FileManager.default.createSymbolicLink(atPath: swapped.path, withDestinationPath: outside.path)
            try? FileManager.default.removeItem(at: replaced)
            try? FileManager.default.createDirectory(at: replaced, withIntermediateDirectories: true)
            return peers.first
        }
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        let result = try #require(await world.pill.nextResult())

        #expect(result.tone == .success && result.text.contains("kept.txt") && result.text.contains("3"))
        #expect(world.text("calls") == "--name=kept.txt|-|192.0.2.10:\n")
        #expect(world.calls.archivers.isEmpty && world.calls.stillOpen == 0)
    }

    @Test func cancelEndsBothChildrenWithTheirHelpersAndLeavesNoDescriptorOpen() async throws {
        let world = try TailnetWorld("tailnet-folder-cancel")
        let folder = world.files.appending(path: "big", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Support.bytes(2 << 20).write(to: folder.appending(path: "big.bin"))
        world.selection = [folder, try world.file("after.bin")]
        try world.status(Support.oneDevice())
        let gate = try world.gate("gate1")
        try world.cli(send: """
            echo $$ > "$dir/self.pid"
            /bin/sleep 300 &
            echo $! > "$dir/helper.pid"
            /bin/dd bs=65536 count=1 of=/dev/null 2>/dev/null
            read _ < "$dir/gate1"
            /bin/cat > "$dir/received.zip"
            """)
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        let held = await Support.reach(gate)
        let archiver = try #require(world.calls.archivers.first?.pid)
        #expect(module.isSending && world.calls.peakOpen == 5)
        module.cancel()
        let result = try #require(await world.pill.nextResult())
        for pid in [archiver, try world.pid("self.pid"), try world.pid("helper.pid")] {
            await DownloadsTestSupport.exit(of: pid)
        }
        close(held)
        await world.calls.settled()

        #expect(result.tone == .neutral && !module.isSending && world.calls.stillOpen == 0)
        #expect(world.calls.children == 1 && world.calls.archivers.count == 1 && world.text("received.zip").isEmpty)
        #expect(world.text("calls") == "--name=big.zip|-|192.0.2.10:\n")
    }

    @Test func anArchiveCutShortIsNeverHandedOverAsAWholeFile() async throws {
        let world = try TailnetWorld("tailnet-folder-broken")
        world.selection = [try Self.tree(named: "photos", in: world), try world.file("after.bin")]
        try world.status(Support.oneDevice())
        try world.cli(send: #"/bin/cat > "$dir/part"; echo whole > "$dir/received""#)
        var system = world.system
        system.archiver = { _, standardOutput in
            ChildProcess(
                executable: URL(filePath: "/bin/sh"), arguments: ["-c", "printf partial; exit 1"], environment: [:],
                standardOutput: standardOutput)
        }
        let module = world.module(system: system)
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        let result = try #require(await world.pill.nextResult())
        await world.calls.settled()

        #expect(result.tone == .danger && result.text == TailnetFailure.archiveFailed("photos.zip").text)
        #expect(world.text("received").isEmpty && world.calls.children == 1 && world.calls.stillOpen == 0)
        #expect(!module.isSending)
    }

    @Test(arguments: ["online", "offline", "ask every time"])
    func aDefaultDeviceThatCanReceiveIsSentToWithoutThePicker(_ situation: String) async throws {
        let world = try TailnetWorld("tailnet-default")
        world.selection = [try world.file("one.bin")]
        try world.status(Support.status(peers: [
            Support.node("linux-1", os: "linux", addresses: ["192.0.2.20"]),
            Support.node(TailnetWorld.device, target: situation == "offline" ? 5 : 1)
        ]))
        try world.cli(send: "/bin/cat > /dev/null")
        if situation != "ask every time" {
            // Settings is another process: it writes through a store of its own on the shared domain.
            TinykastValueStore(defaults: world.scratchDefaults.defaults)
                .set("n-" + TailnetWorld.device, for: TailnetAddon.defaultDeviceKey)
        }
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        let result = try #require(await world.pill.nextResult())

        #expect(result.tone == .success)
        if situation == "online" {
            #expect(world.offered.isEmpty && world.text("calls") == "--name=one.bin|-|192.0.2.10:\n")
        } else {
            let listed = situation == "offline" ? ["linux-1"] : ["linux-1", TailnetWorld.device]
            #expect(world.offered.map { $0.map(\.name) } == [listed])
            #expect(world.text("calls") == "--name=one.bin|-|192.0.2.20:\n")
        }
    }
}
