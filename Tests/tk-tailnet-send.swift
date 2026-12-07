import Darwin
import Foundation
import Testing

@testable import Tinycast

/// Real files, descriptors and children against a stand-in `tailscale`; no Tailscale is ever run.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TailnetSendTests {
    private typealias Support = TailnetTestSupport

    private static let block = 65_536

    @Test nonisolated func aChildReadsThePassedDescriptorAndMovesItsSharedOffset() async throws {
        let scratch = try ScratchDirectory("tailnet-stdin")
        let file = scratch.url.appending(path: "in.bin")
        let bytes = Support.bytes(100_000)
        try bytes.write(to: file)
        let descriptor = open(file.path, O_RDONLY | O_CLOEXEC)
        try #require(descriptor >= 0)
        defer { close(descriptor) }

        let answer = try await ChildProcess(
            executable: URL(filePath: "/bin/cat"), arguments: [], environment: [:], input: .descriptor(descriptor)
        ).capture(limit: 1 << 20)

        #expect(answer.status == 0 && answer.data == bytes)
        #expect(lseek(descriptor, 0, SEEK_CUR) == 100_000)
    }

    @Test func oneFileIsSentThroughStandardInputWithProgressThatNeverReachesAHundred() async throws {
        let world = try TailnetWorld("tailnet-send")
        let bytes = Support.bytes(300_000)
        world.selection = [try world.file("photo.bin", bytes)]
        try world.status(Support.oneDevice())
        let first = try world.gate("gate1")
        let second = try world.gate("gate2")
        try world.cli(send: """
            /bin/dd bs=\(Self.block) count=1 of="$dir/part1" 2>/dev/null
            read _ < "$dir/gate1"
            /bin/cat > "$dir/part2"
            read _ < "$dir/gate2"
            /bin/cat "$dir/part1" "$dir/part2" > "$dir/received"
            """)
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        let atFirst = await Support.reach(first)
        world.clock.tick()
        let partial = await world.pill.nextProgress { $0.percent == 21 }
        close(atFirst)
        let atSecond = await Support.reach(second)
        world.clock.tick()
        let finishing = await world.pill.nextProgress { $0.phase == .finishing }
        #expect(module.isSending)
        close(atSecond)
        let result = try #require(await world.pill.nextResult())

        #expect(partial?.name == "photo.bin" && finishing != nil)
        #expect(result.tone == .success && result.text.contains("photo.bin") && result.text.contains(TailnetWorld.device))
        #expect(try Data(contentsOf: world.bin.appending(path: "received")) == bytes)
        #expect(world.text("calls") == "--name=photo.bin|-|192.0.2.10:\n")
        let percents = world.pill.progress.compactMap(\.percent)
        #expect(percents == percents.sorted() && percents.allSatisfy { $0 <= TailnetProgress.cap })
        #expect(!module.isSending && world.calls.stillOpen == 0 && world.calls.peakOpen == 1)
        #expect(world.calls.offsetReads == world.calls.clockReads)
    }

    @Test func twoThousandFilesAreSentWithOneDescriptorOpenAtATime() async throws {
        let world = try TailnetWorld("tailnet-many")
        let paths = try (0..<2_000).map { try world.file("\($0).bin", Data([UInt8(truncatingIfNeeded: $0)])).path }
        let system = world.system
        let plan = TailnetSendPlan(paths: paths, lstat: system.lstat, list: system.list)
        #expect(plan.items.count == 2_000 && world.calls.opened == 0)
        let sender = TailnetSender(system: system, pill: world.pill)
        defer { sender.stop() }
        let peer = TailnetPeer(id: "n1", name: TailnetWorld.device, os: "macOS", address: "192.0.2.10", isRelayed: false)

        sender.send(plan, to: peer, cli: URL(filePath: "/usr/bin/true"))
        let result = try #require(await world.pill.nextResult())

        let expected = TailnetProgress.summary(sent: 2_000, skipped: 0, lastName: "1999.bin", device: TailnetWorld.device)
        #expect(result.tone == .success && result.text == expected.text)
        #expect(world.calls.children == 2_000 && world.calls.opened == 2_000)
        #expect(world.calls.peakOpen == 1 && world.calls.stillOpen == 0)
    }

    @Test func aLinkOrPipeSwappedInAndAReplacedFileAreSkippedAtTheirTurn() async throws {
        let world = try TailnetWorld("tailnet-swap")
        let kept = try world.file("kept.txt", Data("kept".utf8))
        let swapped = try world.file("swapped.txt", Data("swapped".utf8))
        let replaced = try world.file("replaced.txt", Data("replaced".utf8))
        let piped = try world.file("piped.txt", Data("piped".utf8))
        let secret = try world.file("secret.txt", Data("secret".utf8))
        let link = world.files.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        world.selection = [swapped, link, replaced, piped, kept]
        try world.status(Support.oneDevice())
        try world.cli(send: #"/bin/cat > "$dir/received-$name""#)
        world.pick = { peers, _ in
            try? FileManager.default.removeItem(at: swapped)
            try? FileManager.default.createSymbolicLink(at: swapped, withDestinationURL: secret)
            try? FileManager.default.removeItem(at: replaced)
            try? Data("other".utf8).write(to: replaced)
            try? FileManager.default.removeItem(at: piped)
            mkfifo(piped.path, 0o600)
            return peers.first
        }
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        let result = try #require(await world.pill.nextResult())

        #expect(result.tone == .success && result.text.contains("kept.txt") && result.text.contains("4"))
        #expect(world.text("calls") == "--name=kept.txt|-|192.0.2.10:\n")
        #expect(world.text("received-kept.txt") == "kept")
        #expect(world.calls.stillOpen == 0)
    }

    @Test func aSlowTransferRunsOnAndAStalledOneIsEndedWithItsHelpers() async throws {
        let world = try TailnetWorld("tailnet-stall")
        world.selection = [try world.file("big.bin", Support.bytes(Self.block * 6))]
        try world.status(Support.oneDevice())
        let gates = try (1...4).map { try world.gate("gate\($0)") }
        try world.cli(send: """
            echo $$ > "$dir/self.pid"
            /bin/sleep 300 &
            echo $! > "$dir/helper.pid"
            for gate in 1 2 3 4; do
            /bin/dd bs=\(Self.block) count=1 of=/dev/null 2>/dev/null
            read _ < "$dir/gate$gate"
            done
            """)
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        var held: [Int32] = []
        for (index, gate) in gates.enumerated() {
            held.append(await Support.reach(gate))
            world.clock.advance(200)
            world.clock.tick()
            let percent = (index + 1) * Self.block * 100 / (Self.block * 6)
            #expect(await world.pill.nextProgress { $0.percent == percent } != nil)
            if index < 3 { close(held[index]) }
        }
        #expect(module.isSending)
        world.clock.advance(TailnetStallWatch.limit - 1)
        world.clock.tick()
        #expect(await world.pill.nextProgress { $0.phase == .waiting(device: TailnetWorld.device) } != nil)
        world.clock.advance(1)
        world.clock.tick()
        let result = try #require(await world.pill.nextResult())
        close(held[3])

        #expect(result.tone == .danger && result.text == TailnetFailure.stalled(TailnetWorld.device).text)
        await DownloadsTestSupport.exit(of: try world.pid("self.pid"))
        await DownloadsTestSupport.exit(of: try world.pid("helper.pid"))
        #expect(!module.isSending && world.calls.stillOpen == 0)
    }

    @Test func cancelEndsTheChildWithItsHelpersAndDropsTheRestOfTheQueue() async throws {
        let world = try TailnetWorld("tailnet-cancel")
        world.clipboard = [try world.file("one.bin"), try world.file("two.bin")]
        try world.status(Support.oneDevice())
        let gate = try world.gate("gate1")
        try world.cli(send: """
            echo $$ > "$dir/self.pid"
            /bin/sleep 300 &
            echo $! > "$dir/helper.pid"
            read _ < "$dir/gate1"
            """)
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }
        let cancelID = TinykastCommand.idPrefix + TailnetAddon.cancelSlug
        #expect(world.context.unavailableCommands == [cancelID])

        module.send(.clipboard)
        let held = await Support.reach(gate)
        #expect(module.isSending && world.context.unavailableCommands.isEmpty)
        module.cancel()
        let result = try #require(await world.pill.nextResult())
        await DownloadsTestSupport.exit(of: try world.pid("self.pid"))
        await DownloadsTestSupport.exit(of: try world.pid("helper.pid"))
        close(held)

        #expect(result.tone == .neutral)
        #expect(!module.isSending && world.context.unavailableCommands == [cancelID])
        #expect(world.text("calls") == "--name=one.bin|-|192.0.2.10:\n")
        #expect(world.calls.children == 1)
    }

    @Test func theSwitchGoingOffEndsTheTransferWhileTheModuleStays() async throws {
        let world = try TailnetWorld("tailnet-off")
        world.selection = [try world.file("one.bin")]
        try world.status(Support.oneDevice())
        let gate = try world.gate("gate1")
        try world.cli(send: #"echo $$ > "$dir/self.pid"; read _ < "$dir/gate1""#)
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        let held = await Support.reach(gate)
        world.store.set(TailnetAddon.sendSwitchID, on: false)
        module.switchesChanged()
        await DownloadsTestSupport.exit(of: try world.pid("self.pid"))
        close(held)
        // The old reader may still hold the FIFO after its exit, so the next send gets a new one.
        try FileManager.default.removeItem(at: gate)
        let next = try world.gate("gate1")

        #expect(module.running && !module.isSending && world.pill.dismissals == 1)
        module.send(.selection)
        world.store.set(TailnetAddon.sendSwitchID, on: true)
        module.switchesChanged()
        while !module.isSendActive { await Task.yield() }
        module.send(.selection)
        let again = await Support.reach(next)
        #expect(module.isSending && world.calls.children == 2)
        close(again)
    }

    @Test(arguments: [true, false])
    func aChildThatCannotStartEndsThePillWithTheReason(_ missing: Bool) async throws {
        let world = try TailnetWorld("tailnet-spawn")
        world.selection = [try world.file("one.bin"), try world.file("two.bin")]
        try world.status(Support.oneDevice())
        try world.cli(send: "exit 0")
        let broken = world.bin.appending(path: "broken")
        if !missing { try Data("#!/bin/sh\n".utf8).write(to: broken) }
        var system = world.system
        let counted = system.child
        system.child = { _, arguments, standardInput in counted(broken, arguments, standardInput) }
        let module = world.module(system: system)
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        let result = try #require(await world.pill.nextResult())

        let expected: TailnetFailure = missing ? .toolMissing : .sendFailed(TailnetWorld.device)
        #expect(result.tone == .danger && result.text == expected.text)
        #expect(world.pill.shown.last == .result(expected.text, .danger))
        #expect(!module.isSending && world.calls.children == 1 && world.calls.stillOpen == 0)
    }

    @Test(arguments: ["still there", "gone", "daemon stopped"])
    func aFailedSendIsExplainedByAFreshLookAtTheDevice(_ after: String) async throws {
        let world = try TailnetWorld("tailnet-fail")
        world.selection = [try world.file("one.bin"), try world.file("two.bin")]
        try world.status(Support.oneDevice())
        let node = Support.node(TailnetWorld.device, target: after == "gone" ? 5 : 1)
        try world.status(
            Support.status(backend: after == "daemon stopped" ? "Stopped" : "Running", peers: [node]), as: "after.json")
        try world.cli(send: #"/bin/cp "$dir/after.json" "$dir/status.json"; echo "no such peer" >&2; exit 1"#)
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        let result = try #require(await world.pill.nextResult())

        let expected: TailnetFailure = switch after {
        case "still there": .sendFailed(TailnetWorld.device)
        case "gone": .deviceUnavailable(TailnetWorld.device)
        default: .notRunning
        }
        #expect(result.tone == .danger && result.text == expected.text)
        #expect(world.calls.children == 1 && world.calls.stillOpen == 0)
    }

    @Test(arguments: ["no tool", "stopped", "no daemon", "nobody", "nothing selected", "empty clipboard"])
    func aSendThatCannotStartSaysWhyAndStartsNoChild(_ reason: String) async throws {
        let world = try TailnetWorld("tailnet-preflight")
        world.selection = [try world.file("one.bin")]
        var source = TailnetModule.Source.selection
        let expected: String
        switch reason {
        case "no tool":
            expected = TailnetFailure.toolMissing.text
        case "stopped":
            try world.status(Support.status(backend: "Stopped", peers: [Support.node(TailnetWorld.device)]))
            try world.cli(send: "exit 0")
            expected = TailnetFailure.notRunning.text
        case "no daemon":
            try world.cli("echo 'failed to connect to local tailscaled' >&2; exit 1")
            expected = TailnetFailure.notRunning.text
        case "nobody":
            try world.status(Support.status(peers: [Support.node(TailnetWorld.device, target: 5)]))
            try world.cli(send: "exit 0")
            expected = TailnetFailure.noDevices.text
        case "nothing selected":
            world.selection = []
            expected = String(localized: "Select files in Finder first.", table: "Tinykast")
        default:
            source = .clipboard
            expected = String(localized: "No Files in Clipboard", table: "Tinykast")
        }
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(source)
        await world.feedback.said(expected)

        #expect(world.calls.children == 0 && world.calls.opened == 0 && world.pill.shown.isEmpty)
        #expect(world.offered.isEmpty && !module.isSending)
    }

    @Test func aClosedPickerSendsNothing() async throws {
        let world = try TailnetWorld("tailnet-closed")
        world.selection = [try world.file("one.bin")]
        try world.status(Support.status(peers: [Support.node(TailnetWorld.device), Support.node("linux-1", os: "linux")]))
        try world.cli(send: "exit 0")
        let asked = AsyncStream<Void>.makeStream()
        world.pick = { _, _ in
            asked.continuation.yield()
            return nil
        }
        let module = world.module()
        module.start()
        defer { module.stop(reason: .disabled) }

        module.send(.selection)
        for await _ in asked.stream { break }

        #expect(world.offered.first?.map(\.name) == ["linux-1", TailnetWorld.device])
        #expect(world.calls.children == 0 && world.pill.shown.isEmpty && world.feedback.shown.isEmpty)
    }
}
