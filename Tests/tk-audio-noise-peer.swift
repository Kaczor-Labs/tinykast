import Foundation
import Testing

@testable import Tinycast

/// Answers the selectors the system's classic peer answers, with the same C types.
private class ReadOnlyPeer: NSObject {
    var mode: UInt8 = 2
    var features: UInt32 = 0x30000
    var capabilities: Set<UInt32> = [0xB0]
    var ears: (primary: UInt8, secondary: UInt8) = (0, 0)
    var oneBud: UInt8 = 0
    var vendor: UInt16 = 0x004C
    var product: UInt16 = 0x2014

    @objc func state() -> Int { 2 }
    @objc func listeningMode() -> UInt8 { mode }
    @objc func appleFeatureBitMask() -> UInt32 { features }
    @objc(isAACPCapabilityBit:) func isAACPCapabilityBit(_ bit: UInt32) -> Bool { capabilities.contains(bit) }
    @objc func inEarDetectionEnabled() -> Bool { true }
    @objc func oneBudANCMode() -> UInt8 { oneBud }
    @objc func primaryInEarStatus() -> UInt8 { ears.primary }
    @objc func secondaryInEarStatus() -> UInt8 { ears.secondary }
    @objc func vendorID() -> UInt16 { vendor }
    @objc func productID() -> UInt16 { product }
}

private class MessagePeer: ReadOnlyPeer {
    var messages: [String] = []

    @objc(sendMsg:args:) func sendMsg(_ message: Int32, args: NSDictionary) {
        let value = (args["kCBMsgArgListeningMode"] as? NSNumber)?.uint8Value
        messages.append("\(message) \(args.count) \(value ?? 0)")
        if let value { mode = value }
    }
}

private final class SetterPeer: MessagePeer {
    @objc(setListeningMode:) func setListeningMode(_ mode: UInt8) { self.mode = mode }
}

private final class ForeignPeer: NSObject {
    @objc func listeningMode() -> Int { 2 }
    @objc(setListeningMode:) func setListeningMode(_ mode: Int) {}
}

private final class FakeLink: AACPLink {
    var events: [String] = []
    var failsToOpen = false
    var failingWrite: Int?
    private var writes = 0

    func open(psm: UInt16) throws {
        if failsToOpen { throw NoiseControlError.channelUnavailable }
        events.append("open \(psm)")
    }

    func write(_ data: Data) throws {
        writes += 1
        if writes == failingWrite { throw NoiseControlError.channelUnavailable }
        events.append(data.map { String(format: "%02x", $0) }.joined(separator: " "))
    }

    func close() { events.append("close") }
}

struct NoiseControlPeerTests {
    private static let handshake = "00 00 04 00 01 00 02 00 00 00 00 00 00 00 00 00"

    private static func state(_ peer: NSObject) throws -> NoiseControlHeadsetState {
        try #require(ClassicPeerBridge(peer: peer)).state(address: "aa-bb-cc-dd-ee-01", name: "Earbuds", audioDeviceID: 71)
    }

    @Test(arguments: NoiseControlMode.allCases)
    func aModeGoesThroughThePeersSetterAndReadsBack(_ mode: NoiseControlMode) throws {
        let peer = SetterPeer()
        peer.mode = mode == .off ? 2 : 1
        let bridge = try #require(ClassicPeerBridge(peer: peer))

        try bridge.send(mode)

        #expect(peer.mode == mode.rawValue)
        #expect(bridge.listeningMode == mode)
        #expect(peer.messages.isEmpty)
    }

    @Test(arguments: NoiseControlMode.allCases)
    func aPeerWithoutTheSetterGetsTheListeningModeMessage(_ mode: NoiseControlMode) throws {
        let peer = MessagePeer()
        peer.mode = 0

        try #require(ClassicPeerBridge(peer: peer)).send(mode)

        #expect(peer.messages == ["48 1 \(mode.rawValue)"])
    }

    @Test func aPeerThatTakesNoModeIsStillReadAndLeavesTheSwitchToTheDirectRoute() throws {
        let peer = ReadOnlyPeer()
        peer.mode = 3
        let bridge = try #require(ClassicPeerBridge(peer: peer))

        #expect(bridge.listeningMode == .transparency)
        #expect(throws: NoiseControlError.channelUnavailable) { try bridge.send(.off) }
        #expect(peer.mode == 3)
    }

    @Test func aModeThePeerReportsOutsideTheKnownFourIsUnknown() throws {
        let peer = SetterPeer()
        peer.mode = 0
        #expect(try #require(ClassicPeerBridge(peer: peer)).listeningMode == nil)
    }

    @Test func thePeersCapabilityBitsGateTheModes() throws {
        let peer = SetterPeer()
        #expect(try Self.state(peer).supportedModes == [.noiseCancellation, .transparency, .adaptive, .off])

        peer.capabilities = []
        #expect(try Self.state(peer).supportedModes == [.noiseCancellation, .transparency, .off])

        peer.features = 0
        peer.vendor = 0x1234
        #expect(try Self.state(peer).supportedModes.isEmpty)
    }

    @Test func eachEarIsReadOnItsOwn() throws {
        let peer = SetterPeer()
        peer.ears = (0, 1)
        var state = try Self.state(peer)
        #expect(state.primaryInEar == .inEar)
        #expect(state.secondaryInEar == .outOfEar)
        #expect(state.inEarDetectionEnabled)
        #expect(state.blockedByInEarForANC)

        peer.oneBud = 1
        state = try Self.state(peer)
        #expect(state.oneBudANCEnabled)
        #expect(!state.blockedByInEarForANC)
    }

    @Test func anOverEarHeadsetReportsOnEarAndIsNotBlocked() throws {
        let peer = SetterPeer()
        peer.ears = (10, 3)

        let state = try Self.state(peer)

        #expect(state.primaryInEar == .onEar)
        #expect(state.secondaryInEar == .unknown)
        #expect(!state.blockedByInEarForANC)
        #expect(state.audioDeviceID == 71)
        #expect(state.currentMode == .noiseCancellation)
    }

    @Test func anObjectThatIsNoClassicPeerIsRefused() {
        #expect(ClassicPeerBridge(peer: NSObject()) == nil)
        #expect(ClassicPeerBridge(peer: ForeignPeer()) == nil)
    }

    @Test func theSystemsClassicPeerStillAnswersWhatTheBridgeSends() throws {
        #expect(NoiseControlBluetooth.isLoaded)
        let peer: AnyClass = try #require(NSClassFromString("CBClassicPeer"))
        #expect(ClassicPeerBridge.isUsable(peer))
        #expect(ClassicPeerBridge.writes.contains { ObjCDispatch.signature(of: $0.selector, in: peer) == $0.signature })
        for read in ClassicPeerBridge.reads {
            #expect(ObjCDispatch.signature(of: read.selector, in: peer) == read.signature, "\(read.selector)")
        }
    }

    @Test(arguments: [
        ("IOBluetoothDevice", "isConnected", "B@:"), ("IOBluetoothDevice", "addressString", "@@:"),
        ("IOBluetoothDevice", "name", "@@:"), ("IOBluetoothDevice", "classicPeer", "@@:"),
        ("IOBluetoothDevice", "outputAudioDeviceID", "I@:"),
        ("IOBluetoothDevice", "openL2CAPChannelSync:withPSM:delegate:", "i@:^@S@"),
        ("IOBluetoothL2CAPChannel", "writeSync:length:", "i@:^vS"), ("IOBluetoothL2CAPChannel", "closeChannel", "i@:")
    ])
    func theSystemsBluetoothClassesStillAnswerWhatTheBackendSends(
        _ type: String, _ selector: String, _ signature: String
    ) throws {
        #expect(NoiseControlBluetooth.isLoaded)
        #expect(ObjCDispatch.signature(of: selector, in: try #require(NSClassFromString(type))) == signature)
    }

    @Test func readingTheBluetoothAuthorizationNeedsNoDevice() throws {
        #expect(NoiseControlBluetooth.isLoaded)
        let manager: AnyClass = try #require(NSClassFromString("CBManager"))
        #expect(ObjCDispatch.method("authorization", "q@:", on: manager) != nil)
        #expect(ObjCDispatch.method("pairedDevices", "@@:", on: try #require(NSClassFromString("IOBluetoothDevice"))) != nil)
    }

    @Test(arguments: NoiseControlMode.allCases)
    func theDirectCommandCarriesTheModeInItsEighthByte(_ mode: NoiseControlMode) {
        #expect(
            AACPPacket.setListeningMode(mode)
                == Data([0x04, 0x00, 0x04, 0x00, 0x09, 0x00, 0x0D, mode.rawValue, 0x00, 0x00, 0x00]))
    }

    @Test func theDirectRouteShakesHandsThenSendsTheCommandAndCloses() async throws {
        let link = FakeLink()
        var pauses: [Duration] = []

        try await AACPFallback.send(.transparency, over: link) { pauses.append($0) }

        #expect(link.events == ["open 4097", Self.handshake, "04 00 04 00 09 00 0d 03 00 00 00", "close"])
        #expect(pauses == [.milliseconds(50)])
    }

    @Test(arguments: [1, 2])
    func aFailedWriteStillClosesTheChannel(_ failing: Int) async {
        let link = FakeLink()
        link.failingWrite = failing

        await #expect(throws: NoiseControlError.channelUnavailable) {
            try await AACPFallback.send(.adaptive, over: link) { _ in }
        }
        #expect(link.events.first == "open 4097")
        #expect(link.events.last == "close")
        #expect(link.events.count == failing + 1)
    }

    @Test func aChannelThatWillNotOpenIsNeverWrittenOrClosed() async {
        let link = FakeLink()
        link.failsToOpen = true

        await #expect(throws: NoiseControlError.channelUnavailable) {
            try await AACPFallback.send(.off, over: link) { _ in }
        }
        #expect(link.events.isEmpty)
    }
}
