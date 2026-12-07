// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's audio device priority: the device inventory and its tiers.
import CoreAudio
import Foundation

struct CoreAudioPriorityHAL: AudioPriorityHAL {
    private static let watched = [
        kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyDefaultInputDevice,
    ].map { CoreAudioListenerRelay.Property(AudioObjectID(kAudioObjectSystemObject), selector: $0) }

    static var isAttached: Bool { CoreAudioListenerRelay.shared.isAttached(watched) }

    func snapshot() throws -> AudioPrioritySnapshot {
        let system = AudioHardwareSystem.shared
        var snapshot = AudioPrioritySnapshot()
        for device in try system.devices {
            snapshot.devices += Self.entries(for: device)
        }
        snapshot.current[.output] = try? system.defaultOutputDevice?.uid
        snapshot.current[.input] = try? system.defaultInputDevice?.uid
        return snapshot
    }

    func setDefault(uid: String, for direction: AudioPriorityDevice.Direction) throws {
        let system = AudioHardwareSystem.shared
        guard let device = try system.device(forUID: uid) else {
            throw AudioHardwareError(kAudioHardwareBadDeviceError)
        }
        switch direction {
        case .output: try system.setDefaultOutputDevice(device)
        case .input: try system.setDefaultInputDevice(device)
        }
    }

    func listen(_ id: UUID, onChange: @escaping @Sendable () -> Void) throws {
        try CoreAudioListenerRelay.shared.listen(id, to: Self.watched, onChange: onChange)
    }

    func unlisten(_ id: UUID) throws { try CoreAudioListenerRelay.shared.unlisten(id) }

    /// A device one read fails on is skipped, so a single broken device never empties the inventory.
    private static func entries(for device: AudioHardwareDevice) -> [AudioPriorityDevice] {
        guard (try? device.isAlive) == true, (try? device.isHidden) == false,
            let uid = try? device.uid, !uid.isEmpty, let streams = try? device.streams
        else { return [] }
        let name = (try? device.name) ?? uid
        let transport = (try? device.transportType) ?? 0
        return AudioPriorityDevice.Direction.allCases.compactMap { direction in
            let wanted: AudioHardwareDirection = direction == .output ? .output : .input
            let eligible =
                switch direction {
                case .output: try? device.canBeDefaultOutputDevice
                case .input: try? device.canBeDefaultInputDevice
                }
            guard eligible == true, streams.contains(where: { (try? $0.direction) == wanted }) else { return nil }
            return AudioPriorityDevice(
                uid: uid, name: name, direction: direction, tier: .init(transportType: transport),
                isAirPlay: transport == kAudioDeviceTransportTypeAirPlay)
        }
    }
}

extension AudioPriorityDevice.Tier {
    init(transportType: UInt32) {
        switch transportType {
        case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
            kAudioDeviceTransportTypeAutoAggregate:
            self = .virtual
        default: self = .hardware
        }
    }
}
