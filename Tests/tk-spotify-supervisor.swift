import Foundation
import Testing

@testable import Tinycast

/// The Soloist supervisor against stub executables: a helper that reports an install, and a player.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SoloistSupervisorTests {
    private static let key = "soloist-test-key-7f3a9c"
    private static let built: TimeInterval = 1_796_342_530

    private let scratch: SpotifyScratch
    private let sleeps = SpotifySleeps()
    private let phases = SpotifySignal<SoloistSupervisor.Phase>()

    init() throws {
        scratch = try SpotifyScratch("supervisor")
    }

    private func supervisor(
        key: String? = SoloistSupervisorTests.key, engine: Bool = true, crashes: Int = 0, age: TimeInterval = 86_400,
        usable: Bool = true, status: String = "ok", clock: SpotifyBox<Date>? = nil,
        processPath: (@MainActor (pid_t) -> String?)? = nil,
        verify: @escaping @Sendable (URL) async throws -> Void = { _ in }
    ) throws -> SoloistSupervisor {
        let soloist = try scratch.soloistStub(crashes: crashes)
        let stub = try scratch.engineStub()
        try scratch.writeInstall(binary: soloist, status: status, usable: usable, builtAt: Self.built)
        let now = Date(timeIntervalSince1970: Self.built + age)
        var environment = SoloistSupervisor.Environment(
            engine: { engine ? stub : nil }, apiKey: { key }, verify: verify,
            sleep: { [sleeps] in try await sleeps.sleep($0) }, now: { clock?.value ?? now },
            storeDirectory: scratch.url("store"), dataDirectory: scratch.url("data"),
            cacheDirectory: scratch.url("cache"), deviceName: "Tinykast")
        if let processPath { environment.processPath = processPath }
        let supervisor = SoloistSupervisor(environment)
        supervisor.onChange = { [phases, weak supervisor] in
            guard let supervisor else { return }
            phases.send(supervisor.phase)
        }
        return supervisor
    }

    private func running(_ supervisor: SoloistSupervisor) async throws -> pid_t {
        guard case .running(let pid) = await phases.next(where: { if case .running = $0 { true } else { false } })
        else { throw CancellationError() }
        return pid
    }

    @Test func theKeyReachesSoloistOnStandardInputAndNowhereElse() async throws {
        let supervisor = try supervisor()
        supervisor.start()
        defer { supervisor.stop() }
        _ = try await running(supervisor)
        _ = await scratch.written("soloist-pid")

        #expect(scratch.text("setup-stdin") == Self.key)
        #expect(scratch.text("setup-args") == "setup-api-key --data-dir \(scratch.url("data").path)\n")
        for record in ["setup-args", "setup-env", "run-args", "run-env", "engine-args"] {
            #expect(try #require(scratch.text(record)).contains(Self.key) == false, "\(record) holds the key")
        }
        #expect(String(describing: supervisor.phase).contains(Self.key) == false)
        #expect(supervisor.detail?.contains(Self.key) != true)
    }

    @Test func soloistStartsOnTheLoopbackWithItsOwnFolders() async throws {
        let supervisor = try supervisor()
        supervisor.start()
        defer { supervisor.stop() }
        let pid = try await running(supervisor)
        _ = await scratch.written("soloist-pid")

        #expect(supervisor.processID == pid)
        #expect(
            scratch.text("run-args")
                == "--device-name Tinykast --data-dir \(scratch.url("data").path) "
                + "--cache-dir \(scratch.url("cache").path) --cache-size 1024 --ws 127.0.0.1:0\n")
        #expect(
            scratch.text("engine-args")
                == "soloist ensure --json --launch --data-dir \(scratch.url("store").path)\n")
        #expect(supervisor.install?.build?.version == "2.0.0.5")
        #expect(supervisor.renewal == .fresh(daysLeft: 89))
        let mode = try FileManager.default.attributesOfItem(atPath: scratch.url("data").path)[.posixPermissions]
        #expect(mode as? Int == 0o700)
    }

    @Test func stoppingEndsTheWholeProcessGroup() async throws {
        let supervisor = try supervisor()
        supervisor.start()
        let pid = try await running(supervisor)
        let grandchild = try await spotifyPID(scratch.written("soloist-grandchild"))
        #expect(kill(grandchild, 0) == 0)

        supervisor.stop()
        #expect(supervisor.phase == .stopped)
        #expect(supervisor.processID == nil)
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        await spotifyProcessExited(grandchild)
        #expect(sleeps.asked.isEmpty)
    }

    @Test func aCrashIsReportedAndRestartedWithBackoff() async throws {
        let supervisor = try supervisor(crashes: 2)
        supervisor.start()
        defer { supervisor.stop() }
        _ = try await running(supervisor)
        _ = try await running(supervisor)
        let third = try await running(supervisor)

        #expect(kill(third, 0) == 0)
        #expect(sleeps.asked == [.seconds(1), .seconds(2)])
        let calls = try #require(scratch.text("engine-args")).split(separator: "\n")
        #expect(calls.filter { $0.hasPrefix("soloist ensure") }.count == 3)
        #expect(calls.filter { $0 == "soloist exited --data-dir \(scratch.url("store").path) --code 1" }.count == 2)
    }

    @Test func aBuildThatKeepsCrashingIsGivenUp() async throws {
        let supervisor = try supervisor(crashes: 99)
        supervisor.start()
        defer { supervisor.stop() }
        #expect(await phases.next { $0 == .failed(.crashing) } == .failed(.crashing))
        #expect(sleeps.asked.count == SoloistSupervisor.maximumRestarts)
        #expect(supervisor.processID == nil)
    }

    @Test func withoutAKeyNothingIsStarted() async throws {
        let supervisor = try supervisor(key: nil)
        supervisor.start()
        #expect(supervisor.phase == .failed(.needsKey))
        #expect(scratch.text("engine-args") == nil)
        #expect(scratch.text("run-args") == nil)
    }

    @Test func withoutTheHelperNothingIsStarted() async throws {
        let supervisor = try supervisor(engine: false)
        supervisor.start()
        #expect(supervisor.phase == .failed(.helperMissing))
        #expect(scratch.text("run-args") == nil)
    }

    @Test func anExpiredBuildIsNotStarted() async throws {
        let supervisor = try supervisor(age: 91 * 86_400, usable: false, status: "expired")
        supervisor.start()
        #expect(await phases.next { $0 == .failed(.expired) } == .failed(.expired))
        #expect(scratch.text("run-args") == nil)
        #expect(scratch.text("setup-stdin") == nil)
    }

    @Test func aBuildWithTheWrongSignatureIsNotStarted() async throws {
        let supervisor = try supervisor(verify: { _ in throw SoloistCodeSignature.Failure.rejected(-67050) })
        supervisor.start()
        #expect(await phases.next { $0 == .failed(.signature) } == .failed(.signature))
        #expect(scratch.text("run-args") == nil)
        #expect(scratch.text("setup-stdin") == nil)
    }

    @Test func aBuildInItsLastThirtyDaysWarnsOnce() async throws {
        let supervisor = try supervisor(age: 70 * 86_400, status: "renewal_due")
        var warnings: [SoloistRenewal] = []
        supervisor.onRenewalWarning = { warnings.append($0) }
        supervisor.start()
        defer { supervisor.stop() }
        _ = try await running(supervisor)
        #expect(supervisor.renewal == .due(daysLeft: 20))
        #expect(warnings == [.due(daysLeft: 20)])
    }

    @Test func theBuildsAgeIsLookedAtAgainWhenThePlayerIsUsed() async throws {
        let clock = SpotifyBox(Date(timeIntervalSince1970: Self.built + 59 * 86_400))
        let supervisor = try supervisor(clock: clock)
        var warnings: [SoloistRenewal] = []
        supervisor.onRenewalWarning = { warnings.append($0) }
        supervisor.start()
        defer { supervisor.stop() }
        _ = try await running(supervisor)
        #expect(supervisor.renewal == .fresh(daysLeft: 31))

        supervisor.noteActivity()
        clock.value += 2 * 86_400
        supervisor.noteActivity()
        while supervisor.renewal != .due(daysLeft: 29) { await Task.yield() }
        #expect(warnings == [.due(daysLeft: 29)])
        let store = scratch.url("store").path
        #expect(
            scratch.text("engine-args")
                == "soloist ensure --json --launch --data-dir \(store)\nsoloist ensure --json --data-dir \(store)\n")
        #expect(!supervisor.wantsRestart)
    }

    @Test func runtimeFilesOfAnEarlierRunAreGoneBeforeSoloistStarts() async throws {
        try FileManager.default.createDirectory(at: scratch.url("data"), withIntermediateDirectories: true)
        try Data("127.0.0.1".utf8).write(to: scratch.url("data/ws.addr"))
        try Data("9".utf8).write(to: scratch.url("data/ws.port"))
        let supervisor = try supervisor()
        supervisor.start()
        defer { supervisor.stop() }
        _ = try await running(supervisor)
        _ = await scratch.written("soloist-pid")
        #expect(scratch.text("stale-runtime") == nil)
    }

    @Test func aPlayerLeftByACrashedAppIsEndedEvenWhenItIgnoresTheRequest() async throws {
        for folder in ["store", "data"] {
            try FileManager.default.createDirectory(at: scratch.url(folder), withIntermediateDirectories: true)
        }
        let stubborn = try scratch.script("left", "trap '' TERM\necho ready\nread line")
        let events = SpotifySignal<Bool>()
        let report: @Sendable (Bool) -> Void = { isUp in
            DispatchQueue.main.async { MainActor.assumeIsolated { events.send(isUp) } }
        }
        let left = try SpotifyChild.spawn(
            stubborn, arguments: [], onOutput: { _ in report(true) }, onExit: { _ in report(false) })
        defer { left.terminate() }
        await events.next { $0 }
        try Data("\(left.processID)\n".utf8).write(to: scratch.url("data/soloist.pid"))
        let store = try #require(realpath(scratch.url("store").path, nil))
        defer { free(store) }
        let build = String(cString: store) + "/2.0.0.5/soloist"

        let supervisor = try supervisor(processPath: { [pid = left.processID] in $0 == pid ? build : nil })
        supervisor.start()
        defer { supervisor.stop() }
        _ = try await running(supervisor)
        await events.next { !$0 }
        #expect(!left.isRunning)
    }

    @Test func aRestartAfterStopStartsCleanly() async throws {
        let supervisor = try supervisor()
        supervisor.start()
        let first = try await running(supervisor)
        supervisor.stop()
        supervisor.start()
        defer { supervisor.stop() }
        let second = try await running(supervisor)
        #expect(first != second)
        #expect(kill(first, 0) == -1)
    }
}

struct SoloistCodeSignatureTests {
    @Test func aBinarySpotifyDidNotSignIsRejected() async {
        await #expect(throws: SoloistCodeSignature.Failure.self) {
            try await SoloistCodeSignature.verify(URL(filePath: "/usr/bin/true"))
        }
    }

    @Test func theSameCheckAcceptsABinaryThatMeetsItsRequirement() async throws {
        try await SoloistCodeSignature.verify(URL(filePath: "/usr/bin/true"), requirement: "anchor apple")
    }

    @Test func anUnsignedFileIsRejected() async throws {
        let scratch = try SpotifyScratch("signature")
        let script = try scratch.script("unsigned", "exit 0")
        await #expect(throws: SoloistCodeSignature.Failure.self) {
            try await SoloistCodeSignature.verify(script, requirement: "anchor apple")
        }
    }

    @Test func aMissingFileIsRejected() async {
        await #expect(throws: SoloistCodeSignature.Failure.self) {
            try await SoloistCodeSignature.verify(URL(filePath: "/nonexistent/soloist"))
        }
    }

    @Test func aRequirementThatDoesNotParseIsAnError() async {
        await #expect(throws: SoloistCodeSignature.Failure.self) {
            try await SoloistCodeSignature.verify(URL(filePath: "/usr/bin/true"), requirement: "not a requirement (")
        }
    }

    @Test func theRequirementNamesSpotifysTeam() {
        #expect(SoloistCodeSignature.requirement.contains(#"certificate leaf[subject.OU] = "2FNC3A47ZF""#))
        #expect(SoloistCodeSignature.requirement.hasPrefix("anchor apple generic"))
    }
}
