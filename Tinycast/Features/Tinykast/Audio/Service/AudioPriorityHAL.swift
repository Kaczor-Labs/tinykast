import Foundation

/// The audio system's blocking calls; `AudioPriorityTransport` is the only caller, off the main actor.
protocol AudioPriorityHAL: Sendable {
    func snapshot() throws -> AudioPrioritySnapshot
    func setDefault(uid: String, for direction: AudioPriorityDevice.Direction) throws
    func listen(_ id: UUID, onChange: @escaping @Sendable () -> Void) throws
    func unlisten(_ id: UUID) throws
}
