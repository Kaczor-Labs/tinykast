import Foundation
import Synchronization
import Testing

@testable import Tinycast

/// A real child that ignores SIGTERM, ended from several threads at once.
@Suite(.timeLimit(.minutes(1)))
struct ChildProcessTerminateTests {
    @Test func endingItFromSeveralThreadsSignalsItsGroupOnce() async throws {
        let sent = Mutex<[Int32]>([])
        let (output, ready) = AsyncStream<Void>.makeStream()
        let child = ChildProcess(
            executable: URL(filePath: "/bin/sh"),
            arguments: ["-c", "trap '' TERM; echo ready; while :; do sleep 600; done"], environment: [:],
            grace: .milliseconds(50),
            signal: { group, signal in
                sent.withLock { $0.append(signal) }
                killpg(group, signal)
            })
        let pid = try child.start(onOutput: { _ in ready.finish() }, onExit: { _ in })
        for await _ in output {}

        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                DispatchQueue.concurrentPerform(iterations: 8) { _ in child.terminate() }
                done.resume()
            }
        }
        // The last SIGKILL is the reap's, for any helper left in the group.
        #expect(sent.withLock { $0 } == [SIGTERM, SIGKILL, SIGKILL])
        #expect(!child.isRunning)
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }
}

/// The kernel's word that a process left, as the supervisor waits on it after each signal.
@Suite(.timeLimit(.minutes(1)))
struct ProcessExitWatchTests {
    @Test func aWatchThatExpiredStaysExpiredAndAFreshOneHearsTheExit() async throws {
        let (output, ready) = AsyncStream<Void>.makeStream()
        let child = ChildProcess(
            executable: URL(filePath: "/bin/sh"), arguments: ["-c", "echo ready; read line"], environment: [:],
            input: .pipe)
        let pid = try child.start(onOutput: { _ in ready.finish() }, onExit: { _ in })
        defer { child.terminate() }
        for await _ in output {}
        let expired = ProcessExitWatch(pid)
        expired.expire()
        let fresh = ProcessExitWatch(pid)

        kill(pid, SIGKILL)

        #expect(await fresh.wait())
        #expect(await !expired.wait())
    }
}
