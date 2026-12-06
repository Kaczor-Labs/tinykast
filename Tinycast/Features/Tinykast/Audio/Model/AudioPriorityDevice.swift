import Foundation

/// One audio device in one direction; a device with both kinds of stream is listed twice.
struct AudioPriorityDevice: Equatable, Sendable {
    enum Direction: String, CaseIterable, Sendable {
        case output, input
    }

    /// Where an unranked device joins a list: a virtual or aggregate one never outranks hardware.
    enum Tier: Int, Sendable {
        case builtIn, hardware, virtual
    }

    let uid: String
    let name: String
    let direction: Direction
    var tier = Tier.hardware
    var isAirPlay = false
}

/// One read of the audio system: every device that can be a default, and each direction's default.
struct AudioPrioritySnapshot: Equatable, Sendable {
    var devices: [AudioPriorityDevice] = []
    var current: [AudioPriorityDevice.Direction: String] = [:]

    func devices(_ direction: AudioPriorityDevice.Direction) -> [AudioPriorityDevice] {
        devices.filter { $0.direction == direction }
    }
}
