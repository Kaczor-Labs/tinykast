import Darwin
import Foundation
import Testing

@testable import Tinycast

/// The two parts a folder is streamed with, on their own: a child's passed output, and the pump.
@Suite(.timeLimit(.minutes(1)))
struct TailnetPumpTests {
    private typealias Support = TailnetTestSupport

    private static func pipe() throws -> (read: Int32, write: Int32) {
        var fds: [Int32] = [0, 0]
        try #require(Darwin.pipe(&fds) == 0)
        return (fds[0], fds[1])
    }

    /// What `descriptor` gives, a few KB at a time, until its end or until `limit` bytes came.
    private static func drain(_ descriptor: Int32, limit: Int = .max) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4_096)
                while data.count < limit {
                    let wanted = min(buffer.count, limit - data.count)
                    let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, wanted) }
                    if count > 0 { data.append(contentsOf: buffer[..<count]) } else if count == 0 || errno != EINTR { break }
                }
                continuation.resume(returning: data)
            }
        }
    }

    @Test func aChildWritesToThePassedDescriptorAndItsErrorsAreStillCollected() async throws {
        let pipe = try Self.pipe()
        defer { close(pipe.read) }
        let child = ChildProcess(
            executable: URL(filePath: "/bin/sh"), arguments: ["-c", "printf out; printf err >&2; exit 3"],
            environment: [:], standardOutput: pipe.write)

        let result = try await child.run()
        close(pipe.write)

        #expect(result == DownloadProcessResult(status: 3, output: "", errors: "err"))
        #expect(await Self.drain(pipe.read) == Data("out".utf8))
    }

    @Test func thePumpCopiesEveryByteFromOneChildAndNeverHoldsMoreThanOneBlock() async throws {
        let scratch = try ScratchDirectory("tailnet-pump")
        let bytes = Support.bytes(2 << 20)
        let file = scratch.url.appending(path: "in.bin")
        try bytes.write(to: file)
        let input = try Self.pipe()
        let output = try Self.pipe()
        let pump = TailnetPump(from: input.read, to: output.write)
        let cat = ChildProcess(
            executable: URL(filePath: "/bin/cat"), arguments: [file.path], environment: [:], standardOutput: input.write)

        async let received = Self.drain(output.read)
        async let copied = pump.run()
        let status = try await cat.run().status
        close(input.write)
        let end = await copied
        close(output.write)
        let data = await received
        close(input.read)
        close(output.read)

        #expect(status == 0 && end == .endOfInput && data == bytes)
        #expect(pump.written == Int64(bytes.count))
        #expect(pump.peakHeld > 0 && pump.peakHeld <= TailnetPump.highWater)
    }

    @Test func aReaderThatIsGoneEndsThePumpWithAnErrorAndNoSignal() async throws {
        let scratch = try ScratchDirectory("tailnet-pump-gone")
        let file = scratch.url.appending(path: "in.bin")
        try Support.bytes(1 << 20).write(to: file)
        let source = open(file.path, O_RDONLY | O_CLOEXEC)
        try #require(source >= 0)
        let output = try Self.pipe()
        close(output.read)

        let end = await TailnetPump(from: source, to: output.write).run()
        close(source)
        close(output.write)

        #expect(end == .failed(EPIPE))
    }

    @Test(arguments: [true, false])
    func cancelEndsAPumpThatWaitsForItsInputAndLeavesTheDescriptorsToItsCaller(_ byTask: Bool) async throws {
        let input = try Self.pipe()
        let output = try Self.pipe()
        let all = [input.read, input.write, output.read, output.write]
        let pump = TailnetPump(from: input.read, to: output.write)
        let run = Task { await pump.run() }
        let first = Data("first".utf8)
        try #require(first.withUnsafeBytes { write(input.write, $0.baseAddress, $0.count) } == first.count)
        // A short block comes through at once, and the pump is back to waiting for its input.
        #expect(await Self.drain(output.read, limit: first.count) == first)

        if byTask { run.cancel() } else { pump.cancel() }
        let end = await run.value

        #expect(end == .cancelled && pump.written == Int64(first.count))
        #expect(all.allSatisfy { fcntl($0, F_GETFD) != -1 })
        for descriptor in all { close(descriptor) }
    }
}
