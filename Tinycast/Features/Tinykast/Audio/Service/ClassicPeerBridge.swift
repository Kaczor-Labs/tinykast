import Foundation

/// The system's classic Bluetooth peer for one headset: its live state, and the door to its mode.
struct ClassicPeerBridge {
    static let reads: [(selector: String, signature: String)] = [
        ("listeningMode", "C@:"), ("appleFeatureBitMask", "I@:"), ("isAACPCapabilityBit:", "B@:I"),
        ("inEarDetectionEnabled", "B@:"), ("oneBudANCMode", "C@:"), ("primaryInEarStatus", "C@:"),
        ("secondaryInEarStatus", "C@:"), ("vendorID", "S@:"), ("productID", "S@:")
    ]
    private static let setter = (selector: "setListeningMode:", signature: "v@:C")
    private static let message = (selector: "sendMsg:args:", signature: "v@:i@")
    static let writes = [setter, message]
    private static let listeningModeMessage: Int32 = 0x30
    private static let listeningModeArgument = "kCBMsgArgListeningMode"

    private let peer: NSObject

    init?(peer: NSObject) {
        guard Self.isUsable(type(of: peer)) else { return nil }
        self.peer = peer
    }

    /// A peer that reports its mode: the read-back needs it, and the direct route can do the writing.
    static func isUsable(_ peer: AnyClass) -> Bool {
        ObjCDispatch.signature(of: reads[0].selector, in: peer) == reads[0].signature
    }

    var listeningMode: NoiseControlMode? {
        ObjCDispatch.byte("listeningMode", on: peer).flatMap(NoiseControlMode.init)
    }

    func state(address: String, name: String, audioDeviceID: UInt32) -> NoiseControlHeadsetState {
        NoiseControlHeadsetState(
            address: address, name: name, audioDeviceID: audioDeviceID, currentMode: listeningMode,
            supportedModes: NoiseControlPolicy.supportedModes(
                appleFeatureBitMask: ObjCDispatch.word("appleFeatureBitMask", on: peer),
                hasAdaptive: hasCapability(NoiseControlPolicy.adaptiveCapability),
                vendorID: ObjCDispatch.short("vendorID", on: peer),
                productID: ObjCDispatch.short("productID", on: peer)),
            inEarDetectionEnabled: ObjCDispatch.flag("inEarDetectionEnabled", on: peer),
            oneBudANCEnabled: ObjCDispatch.byte("oneBudANCMode", on: peer) ?? 0 != 0,
            primaryInEar: ear("primaryInEarStatus"), secondaryInEar: ear("secondaryInEarStatus"))
    }

    /// The setter skips a mode the peer already caches, so the caller sends only a change.
    func send(_ mode: NoiseControlMode) throws {
        if let (selector, method) = ObjCDispatch.method(Self.setter.selector, Self.setter.signature, on: peer) {
            typealias Setter = @convention(c) (AnyObject, Selector, UInt8) -> Void
            unsafeBitCast(method, to: Setter.self)(peer, selector, mode.rawValue)
        } else if let (selector, method) = ObjCDispatch.method(
            Self.message.selector, Self.message.signature, on: peer)
        {
            typealias Message = @convention(c) (AnyObject, Selector, Int32, NSDictionary) -> Void
            let arguments: NSDictionary = [Self.listeningModeArgument: NSNumber(value: mode.rawValue)]
            unsafeBitCast(method, to: Message.self)(peer, selector, Self.listeningModeMessage, arguments)
        } else {
            throw NoiseControlError.channelUnavailable
        }
    }

    private func hasCapability(_ bit: UInt32) -> Bool {
        guard let (selector, method) = ObjCDispatch.method("isAACPCapabilityBit:", "B@:I", on: peer)
        else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector, UInt32) -> ObjCBool
        return unsafeBitCast(method, to: Getter.self)(peer, selector, bit).boolValue
    }

    /// A status this build does not know reads as unknown, which blocks nothing.
    private func ear(_ name: String) -> InEarStatus {
        ObjCDispatch.byte(name, on: peer).flatMap(InEarStatus.init) ?? .unknown
    }
}
