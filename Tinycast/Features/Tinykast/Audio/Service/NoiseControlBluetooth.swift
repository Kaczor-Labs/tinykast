import CoreAudio
import Darwin
import Foundation

extension NoiseControlBackend {
    static let live = NoiseControlBackend(
        bluetoothDenied: { NoiseControlBluetooth.isDenied },
        headset: { NoiseControlBluetooth.preferredHeadset() },
        apply: { try await NoiseControlBluetooth.apply($1, to: $0, over: $2) },
        currentMode: { NoiseControlBluetooth.headset(at: $0)?.bridge.listeningMode },
        sleep: { try await Task.sleep(for: $0) })
}

/// The connected headsets, read through Bluetooth frameworks the first command loads.
enum NoiseControlBluetooth {
    struct Headset {
        let device: AnyObject
        let bridge: ClassicPeerBridge
        let address: String

        var state: NoiseControlHeadsetState {
            bridge.state(
                address: address, name: ObjCDispatch.object("name", on: device) as? String ?? "",
                audioDeviceID: ObjCDispatch.word("outputAudioDeviceID", on: device))
        }
    }

    /// Opened rather than linked, so the binary gains no Bluetooth dependency of its own.
    static let isLoaded = ["IOBluetooth", "CoreBluetooth"].allSatisfy {
        dlopen("/System/Library/Frameworks/\($0).framework/\($0)", RTLD_LAZY) != nil
    }

    /// Reading the authorization never prompts; only the first device read does.
    static var isDenied: Bool {
        guard isLoaded, let manager = NSClassFromString("CBManager"),
            let (selector, method) = ObjCDispatch.method("authorization", "q@:", on: manager)
        else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Int
        let authorization = unsafeBitCast(method, to: Getter.self)(manager, selector)
        return authorization == restricted || authorization == denied
    }

    static func preferredHeadset() -> NoiseControlHeadsetState? {
        let output = try? AudioHardwareSystem.shared.defaultOutputDevice
        return NoiseControlPolicy.preferredHeadset(
            from: headsets().map(\.state), defaultOutputID: output?.id ?? 0, defaultOutputUID: try? output?.uid)
    }

    static func headset(at address: String) -> Headset? { headsets().first { $0.address == address } }

    static func apply(
        _ mode: NoiseControlMode, to address: String, over route: NoiseControlBackend.Route
    ) async throws {
        guard let headset = headset(at: address) else { throw NoiseControlError.noCapableHeadset }
        switch route {
        case .classicPeer: try headset.bridge.send(mode)
        case .aacp:
            try await AACPFallback.send(mode, over: L2CAPLink(device: headset.device)) {
                try await Task.sleep(for: $0)
            }
        }
    }

    private static let restricted = 1
    private static let denied = 2

    private static func headsets() -> [Headset] {
        guard isLoaded, let type = NSClassFromString("IOBluetoothDevice"),
            let paired = ObjCDispatch.object("pairedDevices", on: type) as? [AnyObject]
        else { return [] }
        return paired.compactMap { device in
            guard ObjCDispatch.flag("isConnected", on: device),
                let peer = ObjCDispatch.object("classicPeer", on: device) as? NSObject,
                let bridge = ClassicPeerBridge(peer: peer),
                let address = ObjCDispatch.object("addressString", on: device) as? String
            else { return nil }
            return Headset(device: device, bridge: bridge, address: address)
        }
    }
}

/// A direct L2CAP channel to one headset, opened beside the system's own session.
private final class L2CAPLink: AACPLink {
    private static let success: Int32 = 0

    private let device: AnyObject
    private var channel: AnyObject?

    init(device: AnyObject) { self.device = device }

    func open(psm: UInt16) throws {
        guard
            let (selector, method) = ObjCDispatch.method(
                "openL2CAPChannelSync:withPSM:delegate:", "i@:^@S@", on: device)
        else { throw NoiseControlError.channelUnavailable }
        typealias Open =
            @convention(c) (
                AnyObject, Selector, AutoreleasingUnsafeMutablePointer<AnyObject?>, UInt16, AnyObject?
            ) -> Int32
        var opened: AnyObject?
        let status = unsafeBitCast(method, to: Open.self)(device, selector, &opened, psm, nil)
        guard status == Self.success, let opened else { throw NoiseControlError.channelUnavailable }
        channel = opened
    }

    func write(_ data: Data) throws {
        guard let channel, let length = UInt16(exactly: data.count),
            let (selector, method) = ObjCDispatch.method("writeSync:length:", "i@:^vS", on: channel)
        else { throw NoiseControlError.channelUnavailable }
        typealias Write = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer?, UInt16) -> Int32
        var bytes = [UInt8](data)
        let status = bytes.withUnsafeMutableBytes {
            unsafeBitCast(method, to: Write.self)(channel, selector, $0.baseAddress, length)
        }
        guard status == Self.success else { throw NoiseControlError.channelUnavailable }
    }

    func close() {
        guard let channel, let (selector, method) = ObjCDispatch.method("closeChannel", "i@:", on: channel)
        else { return }
        typealias Close = @convention(c) (AnyObject, Selector) -> Int32
        _ = unsafeBitCast(method, to: Close.self)(channel, selector)
        self.channel = nil
    }
}
