// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's mic mute service: the daemon-restart listener and device skip.

import CoreAudio
import Foundation

/// The HAL calls behind the mute. Not thread-safe: the worker's serial queue is its only caller.
final class CoreMicrophoneAudio: MicrophoneAudioAccess, @unchecked Sendable {
    private typealias Failure = MicrophoneInput.Failure

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private var listeners: [Listener] = []

    func inputs() -> MicrophoneInventory {
        let devices: [AudioObjectID]
        do {
            devices = try Self.list(Self.system, Self.address(kAudioHardwarePropertyDevices))
        } catch {
            return MicrophoneInventory(failure: error)
        }
        return .collect(devices) { device throws(MicrophoneInput.Failure) in try Self.input(device) }
    }

    func write(
        _ levels: [MicrophoneInput.Level], control: MicrophoneInput.Control, on input: MicrophoneInput
    ) throws(MicrophoneInput.Failure) {
        guard MicrophoneInput.valid(levels) else { throw .changedControls(input.uid) }
        guard let current = try Self.input(input.id), current.uid == input.uid else {
            throw .unavailable(input.uid)
        }
        let before = control == .mute ? current.mute : current.volume
        guard Set(before.map(\.element)) == Set(levels.map(\.element)) else { throw .changedControls(input.uid) }
        let selector = control == .mute ? kAudioDevicePropertyMute : kAudioDevicePropertyVolumeScalar
        var written: Set<UInt32> = []
        for level in levels {
            let status = Self.write(level, selector: selector, to: input.id)
            guard status == noErr else {
                // A half-applied change is undone, so a mixed per-channel state never sticks.
                for previous in before where written.contains(previous.element) {
                    _ = Self.write(previous, selector: selector, to: input.id)
                }
                throw .write(input.uid, status)
            }
            written.insert(level.element)
        }
    }

    func listen(
        to inputs: [MicrophoneInput], on queue: DispatchQueue, notice: @escaping @Sendable (MicrophoneNotice) -> Void
    ) {
        stopListening()
        let systemWide: [(AudioObjectPropertySelector, MicrophoneNotice)] = [
            (kAudioHardwarePropertyServiceRestarted, .restarted), (kAudioHardwarePropertyDevices, .topology),
            (kAudioHardwarePropertyDefaultInputDevice, .topology),
        ]
        for (selector, kind) in systemWide {
            listeners.append(Listener(Self.system, Self.address(selector), queue: queue) { notice(kind) })
        }
        for input in inputs {
            let streams = Self.inputAddress(kAudioDevicePropertyStreamConfiguration)
            listeners.append(Listener(input.id, streams, queue: queue) { notice(.topology) })
            for (selector, levels) in [
                (kAudioDevicePropertyMute, input.mute), (kAudioDevicePropertyVolumeScalar, input.volume),
            ] {
                for level in levels {
                    let address = Self.inputAddress(selector, element: level.element)
                    listeners.append(Listener(input.id, address, queue: queue) { notice(.control) })
                }
            }
        }
    }

    func stopListening() { listeners = [] }

    /// Nil for a device with no input channels.
    private static func input(_ device: AudioObjectID) throws(MicrophoneInput.Failure) -> MicrophoneInput? {
        let channels = try channelCount(device)
        guard channels > 0 else { return nil }
        guard let uid = try text(device, kAudioDevicePropertyDeviceUID), !uid.isEmpty else {
            throw .unavailable(String(device))
        }
        return MicrophoneInput(
            id: device, uid: uid,
            mute: try levels(device, selector: kAudioDevicePropertyMute, channels: channels),
            volume: try levels(device, selector: kAudioDevicePropertyVolumeScalar, channels: channels))
    }

    private static func write(
        _ level: MicrophoneInput.Level, selector: AudioObjectPropertySelector, to device: AudioObjectID
    ) -> OSStatus {
        var property = inputAddress(selector, element: level.element)
        guard isSettable(device, property) else { return kAudioHardwareUnsupportedOperationError }
        if selector == kAudioDevicePropertyMute {
            var value: UInt32 = level.value != 0 ? 1 : 0
            return AudioObjectSetPropertyData(device, &property, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        }
        var value = level.value
        return AudioObjectSetPropertyData(device, &property, 0, nil, UInt32(MemoryLayout<Float>.size), &value)
    }

    private static func address(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: UInt32 = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: element)
    }

    private static func inputAddress(
        _ selector: AudioObjectPropertySelector, element: UInt32 = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        address(selector, scope: kAudioDevicePropertyScopeInput, element: element)
    }

    private static func levels(
        _ device: AudioObjectID, selector: AudioObjectPropertySelector, channels: UInt32
    ) throws(MicrophoneInput.Failure) -> [MicrophoneInput.Level] {
        let elements = isSettable(device, inputAddress(selector)) ? [0] : Array(1...channels)
        guard elements.allSatisfy({ isSettable(device, inputAddress(selector, element: $0)) }) else { return [] }
        return try elements.map { element throws(MicrophoneInput.Failure) in
            let property = inputAddress(selector, element: element)
            let value: Float =
                selector == kAudioDevicePropertyMute
                ? (try read(device, property, initial: UInt32(0)) != 0 ? 1 : 0)
                : try read(device, property, initial: Float(0))
            guard value.isFinite, (0...1).contains(value) else { throw .read(kAudioHardwareIllegalOperationError) }
            return .init(element: element, value: value)
        }
    }

    private static func channelCount(_ device: AudioObjectID) throws(MicrophoneInput.Failure) -> UInt32 {
        var property = inputAddress(kAudioDevicePropertyStreamConfiguration)
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(device, &property, 0, nil, &size)
        guard status == noErr else { throw .read(status) }
        guard size >= MemoryLayout<UInt32>.size, size <= 1_048_576 else {
            throw .read(kAudioHardwareBadPropertySizeError)
        }
        let memory = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { memory.deallocate() }
        let result = AudioObjectGetPropertyData(device, &property, 0, nil, &size, memory)
        guard result == noErr else { throw .read(result) }
        let list = memory.assumingMemoryBound(to: AudioBufferList.self)
        let header = MemoryLayout<AudioBufferList>.size - MemoryLayout<AudioBuffer>.size
        let required = header + Int(list.pointee.mNumberBuffers) * MemoryLayout<AudioBuffer>.stride
        guard required <= Int(size) else { throw .read(kAudioHardwareBadPropertySizeError) }
        return UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + $1.mNumberChannels }
    }

    private static func read<T: BitwiseCopyable>(
        _ object: AudioObjectID, _ property: AudioObjectPropertyAddress, initial: T
    ) throws(MicrophoneInput.Failure) -> T {
        var property = property
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value)
        guard status == noErr else { throw .read(status) }
        guard size == MemoryLayout<T>.size else { throw .read(kAudioHardwareBadPropertySizeError) }
        return value
    }

    private static func list(
        _ object: AudioObjectID, _ property: AudioObjectPropertyAddress
    ) throws(MicrophoneInput.Failure) -> [AudioObjectID] {
        var property = property
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(object, &property, 0, nil, &size)
        guard status == noErr else { throw .read(status) }
        guard size > 0 else { return [] }
        guard size <= 1_048_576, Int(size) % MemoryLayout<AudioObjectID>.stride == 0 else {
            throw .read(kAudioHardwareBadPropertySizeError)
        }
        var values = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        let result = values.withUnsafeMutableBytes { buffer in
            buffer.baseAddress.map { AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0) }
                ?? kAudioHardwareBadPropertySizeError
        }
        guard result == noErr else { throw .read(result) }
        return Array(values.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
    }

    private static func text(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector
    ) throws(MicrophoneInput.Failure) -> String? {
        var property = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        let status = AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value)
        guard status == noErr else { throw .read(status) }
        return value?.takeRetainedValue() as String?
    }

    private static func isSettable(_ object: AudioObjectID, _ property: AudioObjectPropertyAddress) -> Bool {
        var property = property
        var value: DarwinBoolean = false
        return AudioObjectHasProperty(object, &property)
            && AudioObjectIsPropertySettable(object, &property, &value) == noErr && value.boolValue
    }

    /// One HAL registration, removed when it is released.
    private final class Listener {
        private let object: AudioObjectID
        private var property: AudioObjectPropertyAddress
        private let queue: DispatchQueue
        private let block: AudioObjectPropertyListenerBlock
        private let status: OSStatus

        init(
            _ object: AudioObjectID, _ property: AudioObjectPropertyAddress, queue: DispatchQueue,
            change: @escaping @Sendable () -> Void
        ) {
            self.object = object
            self.property = property
            self.queue = queue
            let block: AudioObjectPropertyListenerBlock = { _, _ in change() }
            self.block = block
            var registration = property
            status = AudioObjectAddPropertyListenerBlock(object, &registration, queue, block)
        }

        deinit {
            if status == noErr { AudioObjectRemovePropertyListenerBlock(object, &property, queue, block) }
        }
    }
}
