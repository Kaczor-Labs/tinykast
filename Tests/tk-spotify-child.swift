import Foundation
import Synchronization
import Testing

@testable import Tinycast

/// A real child that ignores SIGTERM, ended from several threads at once.
@Suite(.timeLimit(.minutes(1)))
struct SpotifyChildTests {
    @Test func endingItFromSeveralThreadsSignalsItsGroupOnce() async throws {
        let scratch = try SpotifyScratch("child")
        let stubborn = try scratch.script("stubborn", "trap '' TERM\necho ready\nwhile :; do sleep 600; done")
        let sent = Mutex<[Int32]>([])
        let (output, ready) = AsyncStream<Void>.makeStream()
        let child = try SpotifyChild.spawn(
            stubborn, arguments: [], onOutput: { _ in ready.finish() }, onExit: { _ in },
            signal: { group, signal in
                sent.withLock { $0.append(signal) }
                killpg(group, signal)
            })
        for await _ in output {}

        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                DispatchQueue.concurrentPerform(iterations: 8) { _ in child.terminate(grace: 0.05) }
                done.resume()
            }
        }
        #expect(sent.withLock { $0 } == [SIGTERM, SIGKILL])
        #expect(!child.isRunning)
        #expect(kill(child.processID, 0) == -1 && errno == ESRCH)
    }
}
