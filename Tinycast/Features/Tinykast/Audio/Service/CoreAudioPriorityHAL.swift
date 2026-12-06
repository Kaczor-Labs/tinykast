// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's audio device priority: the device inventory and its tiers.
import CoreAudio
import Foundation
import Synchronization

struct CoreAudioPriorityHAL: AudioPriorityHAL {
    private struct Relay {
        var handlers: [UUID: @Sendable () -> Void] = [:]
        var attached: [AudioObjectPropertySelector] = []
    }

    private static let selectors = [
        kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyDefaultInputDevice
    ]
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    /// Process-wide and never freed: a C listener may still be mid-call when its last handler leaves.
    private static let relay = Mutex(Relay())
    /// A function pointer, because a block listener is copied per call and can never be removed again.
    private static let notify: AudioObjectPropertyListenerProc = { _, _, _, _ in
        for handler in CoreAudioPriorityHAL.relay.withLock({ Array($0.handlers.values) }) { handler() }
        return noErr
    }

    static var isAttached: Bool { relay.withLock { !$0.attached.isEmpty } }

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
        try Self.relay.withLock { relay in
            relay.handlers[id] = onChange
            for selector in Self.selectors where !relay.attached.contains(selector) {
                var address = PropertyAddress(selector)
                let status = AudioObjectAddPropertyListener(Self.system, &address, Self.notify, nil)
                guard status == noErr else { throw AudioHardwareError(status) }
                relay.attached.append(selector)
            }
        }
    }

    func unlisten(_ id: UUID) throws {
        try Self.relay.withLock { relay in
            relay.handlers[id] = nil
            guard relay.handlers.isEmpty else { return }
            var failure: OSStatus?
            relay.attached.removeAll { selector in
                var address = PropertyAddress(selector)
                let status = AudioObjectRemovePropertyListener(Self.system, &address, Self.notify, nil)
                if status != noErr { failure = status }
                return status == noErr
            }
            if let failure { throw AudioHardwareError(failure) }
        }
    }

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
