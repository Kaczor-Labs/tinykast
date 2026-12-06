import Foundation

/// The audio system from the main actor: every call hops off it, since a device change is when it blocks.
struct AudioPriorityTransport: Sendable {
    static let live = AudioPriorityTransport(hal: CoreAudioPriorityHAL())

    let hal: any AudioPriorityHAL

    @concurrent
    func snapshot() async throws -> AudioPrioritySnapshot { try hal.snapshot() }

    @concurrent
    func setDefault(uid: String, for direction: AudioPriorityDevice.Direction) async throws {
        try hal.setDefault(uid: uid, for: direction)
    }

    /// One element now and one per change, coalesced; the listener lives exactly as long as the iteration.
    func changes() -> AsyncThrowingStream<Void, any Error> {
        let (stream, continuation) = AsyncThrowingStream<Void, any Error>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        let attached = Task.detached { [hal] in
            do {
                try hal.listen(id) { continuation.yield() }
                continuation.yield()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { [hal] _ in
            Task.detached {
                await attached.value
                try? hal.unlisten(id)
            }
        }
        return stream
    }
}
