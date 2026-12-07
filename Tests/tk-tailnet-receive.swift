import Darwin
import Foundation
import Testing

@testable import Tinycast

/// The real `curl` against a fake daemon socket and a stand-in `tailscale`; no Tailscale ever runs.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TailnetReceiveTests {
    private typealias Support = TailnetTestSupport

    private static let revealID = TinykastCommand.idPrefix + TailnetAddon.revealSlug

    private static func isReceived(_ content: TailnetPillContent) -> Bool {
        if case .received = content { true } else { false }
    }

    @Test func twoFilesArriveMarkedInTheReceiveFolderThroughFreshPrivateStaging() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive")
        rig.start()
        defer { rig.module.stop(reason: .disabled) }
        let wait = try #require(await rig.daemon.nextWait())
        #expect(rig.status == TailnetReceiveStatus(state: .waiting))
        #expect(wait.head.contains("Sec-Tailscale: localapi") && wait.path == "/localapi/v0/files/?waitsec=3600")
        #expect(rig.world.context.unavailableCommands.contains(Self.revealID))
        #expect(rig.clock.sleepers == 0 && rig.world.text("gets").isEmpty)

        try rig.deliver(["report.pdf": Data("pdf".utf8), "run.sh": Data("#!/bin/sh\n".utf8)])
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: rig.inbox.appending(path: "run.sh").path)
        rig.daemon.release(200)
        let shown = await rig.world.pill.next(where: Self.isReceived)
        _ = await rig.daemon.nextWait()

        let files = ["report.pdf", "run.sh"].map { rig.folder.appending(path: $0) }
        #expect(shown == .received(files))
        #expect(rig.names(in: rig.folder) == ["report.pdf", "run.sh"])
        #expect(files.allSatisfy { TailnetReceiveRig.isQuarantined($0) && TailnetReceiveRig.mode($0) == 0o644 })
        #expect(rig.gets == ["file get --verbose --conflict=rename /incoming/<uuid>"])
        #expect(rig.world.text("staging-mode") == "700\n" && rig.world.text("staging-before") == ".manifest\n")
        #expect(rig.names(in: rig.incoming).isEmpty && TailnetReceiveRig.mode(rig.incoming) == 0o700)
        #expect(rig.status == TailnetReceiveStatus(state: .waiting))
        #expect(!rig.storedStatus.contains("report") && !rig.storedStatus.contains("run.sh"))
        #expect(!rig.world.context.unavailableCommands.contains(Self.revealID))
        rig.module.revealLastReceived()
        #expect(rig.revealed == [files] && rig.world.feedback.shown.isEmpty)
    }

    @Test(arguments: [401, 403])
    func noWriteAccessPausesAtOnceWithTheFixAndNeverStartsTheCLI(_ status: Int) async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-denied", send: true)
        rig.start()
        defer { rig.module.stop(reason: .disabled) }
        _ = await rig.daemon.nextWait()

        rig.daemon.release(status, "access denied")
        let paused = await rig.status { $0.isStopped }

        #expect(paused == TailnetReceiveStatus(state: .paused, reason: .permission))
        #expect(rig.world.feedback.shown == [paused?.text ?? ""])
        #expect(rig.world.text("gets").isEmpty && rig.clock.slept.isEmpty && rig.clock.sleepers == 0)
        #expect(rig.daemon.requests.count == 1 && rig.daemon.held == 0)

        rig.module.send(.selection)
        _ = await rig.daemon.nextWait()
        #expect(rig.status == TailnetReceiveStatus(state: .waiting) && rig.world.text("gets").isEmpty)
    }

    @Test(arguments: [400, 404, 405])
    func anUnknownEndpointHandsTheWaitToTheCLIForThisStart(_ status: Int) async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-r1")
        let gate = try rig.world.gate("gate1")
        try rig.cli(get: #"read _ < "$dir/gate1""# + "\n" + TailnetReceiveRig.move)
        rig.start()
        _ = await rig.daemon.nextWait()
        try rig.deliver(["notes.txt": Data("notes".utf8)])

        rig.daemon.release(status, "404 page not found")
        let held = await Support.reach(gate)
        #expect(rig.status == TailnetReceiveStatus(state: .waiting, compatibility: true))
        #expect(rig.gets == ["file get --wait --verbose --conflict=rename /incoming/<uuid>"])
        #expect(rig.world.text("staging-before").isEmpty && rig.clock.sleepers == 0)
        close(held)
        let shown = await rig.world.pill.next(where: Self.isReceived)
        let again = await Support.reach(gate)

        #expect(shown == .received([rig.folder.appending(path: "notes.txt")]))
        #expect(rig.gets.count == 2 && rig.daemon.requests.count == 1 && rig.clock.slept.isEmpty)
        rig.module.stop(reason: .disabled)
        close(again)
    }

    @Test func inCompatibilityModeAFailedBatchPublishesOnlyWhatTheCLIConfirmed() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-r1-failed")
        try rig.cli(get: """
            printf yes > "$staging/sure.txt"; printf maybe > "$staging/unsure.txt"; printf short > "$staging/cut.txt"
            echo "wrote sure.txt as $staging/sure.txt (3 bytes)"
            echo "wrote cut.txt as $staging/cut.txt (500 bytes)"
            exit 1
            """)
        rig.start()
        defer { rig.module.stop(reason: .disabled) }
        _ = await rig.daemon.nextWait()

        rig.daemon.release(404, "404 page not found")
        let shown = await rig.world.pill.next(where: Self.isReceived)
        let status = await rig.status { $0.unconfirmed == 2 }

        #expect(shown == .received([rig.folder.appending(path: "sure.txt")]))
        #expect(status == TailnetReceiveStatus(state: .waiting, compatibility: true, unconfirmed: 2))
        #expect(await rig.clock.nextSleep() == .seconds(1))
        let aside = rig.names(in: rig.unconfirmed)
        #expect(aside.count == 1 && rig.names(in: rig.unconfirmed.appending(path: aside[0])) == ["cut.txt", "unsure.txt"])
        #expect(rig.names(in: rig.folder) == ["sure.txt"] && rig.names(in: rig.incoming).isEmpty)
    }

    @Test func aRefusedConnectionBacksOffFiveTimesThenPausesAndNeverStartsTheCLI() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-refused")
        rig.daemon.stop()
        rig.knobs.set { $0.connects = true }
        rig.start()
        defer { rig.module.stop(reason: .disabled) }

        for _ in 1...5 {
            _ = await rig.clock.nextSleep()
            #expect(rig.status?.state == .waiting)
            rig.clock.tick()
        }
        let paused = await rig.status { $0.isStopped }

        #expect(paused == TailnetReceiveStatus(state: .paused, reason: .failing))
        #expect(rig.clock.slept == [1, 2, 4, 8, 16].map { Duration.seconds($0) } && rig.clock.sleepers == 0)
        #expect(rig.world.text("gets").isEmpty && rig.world.feedback.shown == [paused?.text ?? ""])

        try rig.daemon.start()
        rig.knobs.set { $0.connects = nil }
        rig.world.context.values.signal(TailnetAddon.retrySignal)
        _ = await rig.daemon.nextWait()
        #expect(rig.status == TailnetReceiveStatus(state: .waiting) && rig.clock.slept.count == 5)
    }

    @Test func aDaemonErrorBacksOffAndAWaitOfThirtySecondsStartsTheCountAgain() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-5xx")
        rig.start()
        defer { rig.module.stop(reason: .disabled) }

        for expected in [1, 2] {
            _ = await rig.daemon.nextWait()
            rig.daemon.release(500, "boom")
            #expect(await rig.clock.nextSleep() == .seconds(expected))
            rig.clock.tick()
        }
        _ = await rig.daemon.nextWait()
        rig.clock.advance(TailnetReceiver.provenWait)
        rig.daemon.release(502, "boom")
        #expect(await rig.clock.nextSleep() == .seconds(1))
        rig.clock.tick()
        _ = await rig.daemon.nextWait()
        rig.clock.advance(3_600)
        rig.daemon.release(200, "null\n")
        _ = await rig.daemon.nextWait()

        #expect(rig.clock.slept.count == 3 && rig.world.text("gets").isEmpty && rig.world.feedback.shown.isEmpty)
        #expect(rig.status == TailnetReceiveStatus(state: .waiting))
    }

    @Test func aStoppedDaemonIsNotRunningUntilItsSocketIsBack() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-stopped")
        rig.start()
        defer { rig.module.stop(reason: .disabled) }
        let wait = try #require(await rig.daemon.nextWait())

        rig.daemon.stop()
        #expect(await rig.clock.nextSleep() == .seconds(1))
        rig.clock.tick()
        let stopped = await rig.status { $0.isStopped }
        await DownloadsTestSupport.exit(of: wait.pid)

        #expect(stopped == TailnetReceiveStatus(state: .notRunning))
        #expect(rig.clock.sleepers == 0 && rig.world.text("gets").isEmpty && rig.world.feedback.shown.isEmpty)
        let socketChanged = try #require(rig.socketChanged)
        socketChanged()
        try rig.daemon.start()
        socketChanged()
        _ = await rig.daemon.nextWait()
        #expect(rig.status == TailnetReceiveStatus(state: .waiting) && rig.clock.slept.count == 1)
    }

    @Test func besideTailscalesOwnAppTheReceiverStaysInertAndStartsNothing() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-inert")
        rig.daemon.stop()
        rig.knobs.set { $0.hasApp = true }
        try rig.world.status(Support.oneDevice())
        rig.start()
        defer { rig.module.stop(reason: .disabled) }

        #expect(await rig.status { $0.isStopped } == TailnetReceiveStatus(state: .inert))
        #expect(rig.daemon.requests.isEmpty && rig.world.text("gets").isEmpty && rig.clock.slept.isEmpty)
        let wake = try #require(rig.wake)

        try FileManager.default.removeItem(at: rig.world.bin.appending(path: "status.json"))
        wake()
        #expect(await rig.status { $0.state != .inert } == TailnetReceiveStatus(state: .notRunning))
        try FileManager.default.removeItem(at: rig.world.bin.appending(path: "tailscale"))
        wake()
        #expect(await rig.status { $0.state != .notRunning } == TailnetReceiveStatus(state: .unavailable))
        #expect(rig.daemon.requests.isEmpty && rig.world.feedback.shown.isEmpty && rig.clock.sleepers == 0)

        try rig.cli()
        try rig.daemon.start()
        wake()
        _ = await rig.daemon.nextWait()
        #expect(rig.status == TailnetReceiveStatus(state: .waiting))
    }

    @Test func receiveGoingOffEndsTheWaiterWhileSendStaysAndSendGoingOffLeavesTheWaiter() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-switches", send: true)
        rig.world.selection = [try rig.world.file("one.bin")]
        try rig.world.status(Support.oneDevice())
        rig.start()
        defer { rig.module.stop(reason: .disabled) }
        let first = try #require(await rig.daemon.nextWait())
        #expect(rig.module.isReceiveActive && rig.module.isSendActive)

        rig.world.store.set(TailnetAddon.receiveSwitchID, on: false)
        rig.module.switchesChanged()
        await DownloadsTestSupport.exit(of: first.pid)

        #expect(rig.module.running && rig.module.isSendActive && !rig.module.isReceiveActive)
        #expect(rig.status == nil && rig.storedStatus.isEmpty)
        #expect(rig.clock.sleepers == 0 && rig.clock.slept.isEmpty && rig.daemon.requests.count == 1)
        #expect(!rig.daemon.release(200))
        rig.module.send(.selection)
        let sent = try #require(await rig.world.pill.nextResult())
        #expect(sent.tone == .success && rig.daemon.requests.count == 1 && rig.world.text("gets").isEmpty)

        rig.world.store.set(TailnetAddon.receiveSwitchID, on: true)
        rig.module.switchesChanged()
        let second = try #require(await rig.daemon.nextWait())
        rig.world.store.set(TailnetAddon.sendSwitchID, on: false)
        rig.module.switchesChanged()
        while rig.module.isSendActive { await Task.yield() }
        #expect(rig.module.isReceiveActive && kill(second.pid, 0) == 0 && rig.daemon.requests.count == 2)
        try rig.deliver(["a.txt": Data("a".utf8)])
        #expect(rig.daemon.release(200))
        #expect(await rig.world.pill.next(where: Self.isReceived) == .received([rig.folder.appending(path: "a.txt")]))
    }

    @Test(arguments: [false, true])
    func anUnfinishedBatchIsResolvedByTheRecoveryTable(_ foundAtStart: Bool) async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-recovery")
        let batch = rig.incoming.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let manifest = #"[{"Name":"done.bin","Size":4},{"Name":"partial.bin","Size":9},{"Name":"odd.bin","Size":7}]"#
        rig.daemon.setInbox([("partial.bin", 9)])
        if foundAtStart {
            try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
            try Data(manifest.utf8).write(to: batch.appending(path: ".manifest"))
            for (name, text) in [("done.bin", "done"), ("partial.bin", "par"), ("odd.bin", "odd")] {
                try Data(text.utf8).write(to: batch.appending(path: name))
            }
        } else {
            try rig.cli(get: """
                printf done > "$staging/done.bin"; printf par > "$staging/partial.bin"; printf odd > "$staging/odd.bin"
                exit 1
                """)
        }
        rig.start()
        defer { rig.module.stop(reason: .disabled) }
        if !foundAtStart {
            _ = await rig.daemon.nextWait()
            rig.daemon.release(200, manifest)
        }

        let shown = await rig.world.pill.next(where: Self.isReceived)
        let status = await rig.status { $0.unconfirmed == 1 }

        #expect(shown == .received([rig.folder.appending(path: "done.bin")]))
        #expect(rig.names(in: rig.folder) == ["done.bin"] && rig.names(in: rig.incoming).isEmpty)
        let aside = rig.names(in: rig.unconfirmed)
        #expect(aside.count == 1 && rig.names(in: rig.unconfirmed.appending(path: aside[0])) == ["odd.bin"])
        #expect(status == TailnetReceiveStatus(state: .waiting, unconfirmed: 1) && !rig.storedStatus.contains("odd"))
        if foundAtStart {
            #expect(aside == [batch.lastPathComponent] && rig.world.text("gets").isEmpty)
            _ = await rig.daemon.nextWait()
            #expect(rig.daemon.requests.map(\.path) == ["/localapi/v0/files/", "/localapi/v0/files/?waitsec=3600"])
        } else {
            #expect(await rig.clock.nextBackoff() == .seconds(1))
        }
    }

    @Test func aLeftoverBatchWaitsUntouchedWhileTheInboxCannotBeListed() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-unlisted")
        let batch = rig.incoming.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        try Data(#"[{"Name":"done.bin","Size":4}]"#.utf8).write(to: batch.appending(path: ".manifest"))
        try Data("done".utf8).write(to: batch.appending(path: "done.bin"))
        rig.daemon.setInbox([], status: 500)
        rig.start()
        defer { rig.module.stop(reason: .disabled) }

        #expect(await rig.clock.nextSleep() == .seconds(1))
        #expect(rig.names(in: batch) == [".manifest", "done.bin"] && rig.names(in: rig.folder).isEmpty)
        #expect(rig.names(in: rig.unconfirmed).isEmpty)
        rig.daemon.setInbox([])
        rig.clock.tick()

        #expect(await rig.world.pill.next(where: Self.isReceived) == .received([rig.folder.appending(path: "done.bin")]))
        _ = await rig.daemon.nextWait()
        #expect(rig.names(in: rig.incoming).isEmpty)
    }

    @Test func aSlowMoverRunsOnWhileBytesGrowAndAStalledOneIsEndedWithItsHelpers() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-stall")
        let gates = try (1...3).map { try rig.world.gate("gate\($0)") }
        try rig.cli(get: """
            echo $$ > "$dir/self.pid"
            /bin/sleep 300 &
            echo $! > "$dir/helper.pid"
            for gate in 1 2 3; do
            printf 0123456789 >> "$staging/big.bin"
            read _ < "$dir/gate$gate"
            done
            """)
        rig.start()
        defer { rig.module.stop(reason: .disabled) }
        _ = await rig.daemon.nextWait()
        rig.daemon.setInbox([("big.bin", 40)])
        rig.daemon.release(200)

        var held: [Int32] = []
        for (index, gate) in gates.enumerated() {
            held.append(await Support.reach(gate))
            #expect(await rig.clock.nextSleep() == .seconds(2))
            rig.clock.advance(400)
            rig.clock.tick()
            let percent = (index + 1) * 25
            #expect(await rig.world.pill.next { $0 == .receiving(count: 1, percent: percent) } != nil)
            if index < 2 { close(held[index]) }
        }
        _ = await rig.clock.nextSleep()
        rig.clock.advance(TailnetReceiver.stallLimit - 1)
        rig.clock.tick()
        _ = await rig.clock.nextSleep()
        #expect(kill(try rig.world.pid("self.pid"), 0) == 0)
        rig.clock.advance(1)
        rig.clock.tick()

        #expect(await rig.clock.nextSleep() == .seconds(1))
        await DownloadsTestSupport.exit(of: try rig.world.pid("self.pid"))
        await DownloadsTestSupport.exit(of: try rig.world.pid("helper.pid"))
        close(held[2])
        #expect(rig.names(in: rig.incoming).isEmpty && rig.names(in: rig.folder).isEmpty)
        #expect(rig.names(in: rig.unconfirmed).isEmpty && rig.status == TailnetReceiveStatus(state: .waiting))
    }

    @Test(arguments: [false, true])
    func aBatchThatDoesNotFitStaysInTheInboxAndPausesWithOneMessage(_ otherVolume: Bool) async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-space")
        let needed = 1_000 + TailnetInbox.spaceFloor
        rig.knobs.set {
            $0.twoVolumes = otherVolume
            $0.free = otherVolume ? .max : needed - 1
            $0.destinationFree = otherVolume ? needed - 1 : nil
        }
        rig.start()
        defer { rig.module.stop(reason: .disabled) }
        _ = await rig.daemon.nextWait()
        try rig.deliver(["big.bin": Data(count: 1_000)])

        rig.daemon.release(200)
        let paused = await rig.status { $0.isStopped }

        #expect(paused == TailnetReceiveStatus(state: .paused, reason: .noSpace))
        #expect(rig.world.text("gets").isEmpty && rig.names(in: rig.inbox) == ["big.bin"])
        #expect(rig.names(in: rig.incoming).isEmpty && rig.clock.sleepers == 0)
        #expect(rig.world.feedback.shown == [paused?.text ?? ""])

        rig.knobs.set { ($0.free, $0.destinationFree) = (.max, needed) }
        let wake = try #require(rig.wake)
        wake()
        _ = await rig.daemon.nextWait()
        rig.daemon.release(200)
        #expect(await rig.world.pill.next(where: Self.isReceived) == .received([rig.folder.appending(path: "big.bin")]))
    }

    @Test func theChosenReceiveFolderIsUsedAndAMissingOneLeavesTheInboxAlone() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-folder")
        let chosen = rig.world.scratch.url.appending(path: "chosen", directoryHint: .isDirectory)
        rig.world.context.values.set(chosen.path, for: TailnetAddon.receiveFolderKey)
        rig.start()
        defer { rig.module.stop(reason: .disabled) }
        _ = await rig.daemon.nextWait()
        try rig.deliver(["a.txt": Data("a".utf8)])

        rig.daemon.release(200)
        let paused = await rig.status { $0.isStopped }

        #expect(paused == TailnetReceiveStatus(state: .paused, reason: .folder))
        #expect(rig.world.text("gets").isEmpty && rig.names(in: rig.inbox) == ["a.txt"])

        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: false)
        rig.world.context.values.signal(TailnetAddon.retrySignal)
        _ = await rig.daemon.nextWait()
        rig.daemon.release(200)
        #expect(await rig.world.pill.next(where: Self.isReceived) == .received([chosen.appending(path: "a.txt")]))
        #expect(rig.names(in: rig.folder).isEmpty && rig.names(in: chosen) == ["a.txt"])
    }

    @Test func anotherInboxReaderIsFlaggedWithoutBlockingAndThisAppsOwnChildIsNot() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-readers")
        let system = try #require(rig.world.receive)
        try rig.readers("410 tailscale file get --wait --verbose --conflict=rename \(rig.incoming.path)/B")
        #expect(await system.hasOtherReader() == false)
        #expect(rig.world.text("pgrep-args") == "-fl tailscale file get\n")

        try rig.readers("410 tailscale file get --wait \(rig.incoming.path)/B\n77 tailscale file get --loop /tmp/drop")
        rig.start()
        defer { rig.module.stop(reason: .disabled) }

        let flagged = await rig.status { $0.otherReader }
        _ = await rig.daemon.nextWait()
        #expect(flagged?.state == .waiting && rig.status == TailnetReceiveStatus(state: .waiting, otherReader: true))
        #expect(rig.world.feedback.shown.isEmpty)
    }

    @Test func aFailedMoveThatMayNotListTheInboxPausesAtOnceAndKeepsItsBatch() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-recover-denied")
        try rig.cli(get: #"printf done > "$staging/done.bin"; exit 1"#)
        rig.start()
        defer { rig.module.stop(reason: .disabled) }
        _ = await rig.daemon.nextWait()
        rig.daemon.setInbox([("done.bin", 4)], status: 403)

        rig.daemon.release(200, #"[{"Name":"done.bin","Size":4}]"#)
        let paused = await rig.status { $0.isStopped }

        #expect(paused == TailnetReceiveStatus(state: .paused, reason: .permission))
        #expect(!rig.clock.slept.contains(.seconds(1)) && rig.world.feedback.shown == [paused?.text ?? ""])
        let batches = rig.names(in: rig.incoming).map { rig.names(in: rig.incoming.appending(path: $0)) }
        #expect(batches == [[".manifest", "done.bin"]])
        #expect(rig.names(in: rig.folder).isEmpty && rig.names(in: rig.unconfirmed).isEmpty)
    }

    @Test func inCompatibilityModeAConfirmedFileIsPublishedOnceItsMissingFolderIsBack() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-r1-folder")
        let gate = try rig.world.gate("gate1")
        try rig.cli(get: """
            if [ -e "$dir/ran" ]; then read _ < "$dir/gate1"; exit 0; fi
            : > "$dir/ran"
            printf yes > "$staging/sure.txt"
            echo "wrote sure.txt as $staging/sure.txt (3 bytes)"
            /bin/rmdir '\(rig.folder.path)'
            exit 1
            """)
        rig.daemon.setInbox([], status: 404)
        rig.start()
        _ = await rig.daemon.nextWait()

        rig.daemon.release(404, "404 page not found")
        let paused = await rig.status { $0.isStopped }

        #expect(paused == TailnetReceiveStatus(state: .paused, reason: .folder))
        #expect(rig.clock.slept.isEmpty && rig.names(in: rig.unconfirmed).isEmpty)
        #expect(rig.names(in: rig.incoming).map { rig.names(in: rig.incoming.appending(path: $0)) } == [["sure.txt"]])

        try FileManager.default.createDirectory(at: rig.folder, withIntermediateDirectories: false)
        rig.world.context.values.signal(TailnetAddon.retrySignal)
        let shown = await rig.world.pill.next(where: Self.isReceived)
        let again = await Support.reach(gate)

        #expect(shown == .received([rig.folder.appending(path: "sure.txt")]))
        #expect(rig.names(in: rig.unconfirmed).isEmpty && rig.names(in: rig.incoming).count == 1)
        #expect(rig.status == TailnetReceiveStatus(state: .waiting, compatibility: true))
        rig.module.stop(reason: .disabled)
        close(again)
    }

    @Test(arguments: [0, 1, 2])
    func aBatchFolderThatCannotBeOpenedLeavesNoneBehindAndAFullDiskPauses(_ kind: Int) async throws {
        let errors: [any Error] = [POSIXError(.ENOSPC), CocoaError(.fileWriteOutOfSpace), POSIXError(.EIO)]
        let rig = try TailnetReceiveRig("tailnet-receive-manifest")
        rig.knobs.set { $0.manifestError = errors[kind] }
        rig.start()
        defer { rig.module.stop(reason: .disabled) }
        _ = await rig.daemon.nextWait()
        try rig.deliver(["a.txt": Data("a".utf8)])

        rig.daemon.release(200)
        if kind < 2 {
            #expect(await rig.status { $0.isStopped } == TailnetReceiveStatus(state: .paused, reason: .noSpace))
            #expect(rig.clock.slept.isEmpty)
        } else {
            #expect(await rig.clock.nextSleep() == .seconds(1))
            #expect(rig.status == TailnetReceiveStatus(state: .waiting))
        }
        #expect(rig.names(in: rig.incoming).isEmpty && rig.world.text("gets").isEmpty)
        #expect(rig.names(in: rig.inbox) == ["a.txt"])
    }

    @Test func aFolderWhoseFreeSpaceCannotBeReadHasNone() throws {
        let rig = try TailnetReceiveRig("tailnet-receive-free")
        let live = try #require(rig.live)

        #expect(live.freeSpace(rig.folder) > 0)
        #expect(live.freeSpace(rig.folder.appending(path: "missing")) == 0)
    }

    @Test func aNewReceiveFolderEndsAPauseAndDropsTheNoteAboutTheOldVolume() async throws {
        let rig = try TailnetReceiveRig("tailnet-receive-folder-change")
        rig.world.receive?.publisher.setMark = { _, _ in false }
        let chosen = rig.world.scratch.url.appending(path: "chosen", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: false)
        rig.start()
        defer { rig.module.stop(reason: .disabled) }
        _ = await rig.daemon.nextWait()
        try rig.deliver(["a.txt": Data("a".utf8)])
        rig.daemon.release(200)
        _ = await rig.daemon.nextWait()
        #expect(rig.status == TailnetReceiveStatus(state: .waiting, unmarked: true))

        rig.world.context.values.set(chosen.appending(path: "missing").path, for: TailnetAddon.receiveFolderKey)
        #expect(rig.status == TailnetReceiveStatus(state: .waiting))
        try rig.deliver(["b.txt": Data("b".utf8)])
        rig.daemon.release(200)
        #expect(await rig.status { $0.isStopped } == TailnetReceiveStatus(state: .paused, reason: .folder))

        rig.world.context.values.set(chosen.path, for: TailnetAddon.receiveFolderKey)
        _ = await rig.daemon.nextWait()
        rig.daemon.release(200)
        _ = await rig.daemon.nextWait()
        #expect(rig.names(in: chosen) == ["b.txt"] && rig.names(in: rig.folder) == ["a.txt"])
        #expect(rig.status == TailnetReceiveStatus(state: .waiting, unmarked: true))
    }
}
