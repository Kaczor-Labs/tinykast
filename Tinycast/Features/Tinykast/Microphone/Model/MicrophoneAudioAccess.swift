import Foundation

/// Why the worker should look at the inputs again.
enum MicrophoneNotice: Sendable {
    /// A mute switch or a volume moved.
    case control
    /// A device came, went or changed its streams.
    case topology
    /// The audio daemon restarted, and every registration died with it.
    case restarted
}

/// The inputs one sweep could read; a device that failed is counted, never fatal.
struct MicrophoneInventory: Equatable, Sendable {
    var inputs: [MicrophoneInput] = []
    var unreadable = 0
    /// Set when the device list itself could not be read.
    var failure: MicrophoneInput.Failure?

    static func collect<Device>(
        _ devices: [Device], read: (Device) throws(MicrophoneInput.Failure) -> MicrophoneInput?
    ) -> MicrophoneInventory {
        var inventory = MicrophoneInventory()
        for device in devices {
            do {
                if let input = try read(device) { inventory.inputs.append(input) }
            } catch {
                inventory.unreadable += 1
            }
        }
        return inventory
    }
}

/// CoreAudio as the mute needs it. Every call blocks, so only the worker's queue makes one.
protocol MicrophoneAudioAccess: AnyObject, Sendable {
    func inputs() -> MicrophoneInventory
    func write(
        _ levels: [MicrophoneInput.Level], control: MicrophoneInput.Control, on input: MicrophoneInput
    ) throws(MicrophoneInput.Failure)
    /// Replaces every registration; notices arrive on `queue`.
    func listen(
        to inputs: [MicrophoneInput], on queue: DispatchQueue, notice: @escaping @Sendable (MicrophoneNotice) -> Void)
    func stopListening()
}
