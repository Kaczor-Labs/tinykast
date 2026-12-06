import Foundation

enum NoiseControlPolicy {
    /// The order a press-and-hold on the stem walks; Off is reached only by name.
    static let ring: [NoiseControlMode] = [.noiseCancellation, .transparency, .adaptive]
    static let noiseCancellationFeature: UInt32 = 1 << 16
    static let transparencyFeature: UInt32 = 1 << 17
    static let adaptiveCapability: UInt32 = 0xB0
    static let confirmInterval = Duration.milliseconds(40)
    static let confirmAttempts = 30

    private static let appleVendorID: UInt16 = 0x004C
    private static let adaptiveProducts: Set<UInt16> = [0x2014, 0x2024, 0x2027, 0x201B, 0x202D]
    private static let basicProducts: Set<UInt16> = [
        0x200E, 0x200A, 0x201F, 0x200C, 0x2017, 0x2011, 0x2016, 0x2012, 0x201D, 0x202F
    ]

    /// The product table is read only while the headset has reported no feature bits yet.
    static func supportedModes(
        appleFeatureBitMask: UInt32, hasAdaptive: Bool, vendorID: UInt16, productID: UInt16
    ) -> [NoiseControlMode] {
        let cancels = appleFeatureBitMask & noiseCancellationFeature != 0
        let passes = appleFeatureBitMask & transparencyFeature != 0
        if cancels || passes {
            return (cancels ? [.noiseCancellation] : []) + (passes ? [.transparency] : [])
                + (hasAdaptive ? [.adaptive] : []) + [.off]
        }
        guard vendorID == appleVendorID else { return [] }
        if adaptiveProducts.contains(productID) { return [.noiseCancellation, .transparency, .adaptive, .off] }
        return basicProducts.contains(productID) ? [.noiseCancellation, .transparency, .off] : []
    }

    static func target(
        for request: NoiseControlRequest, state: NoiseControlHeadsetState
    ) -> Result<NoiseControlMode, NoiseControlError> {
        let target: NoiseControlMode
        switch request {
        case .set(let mode):
            guard state.supportedModes.contains(mode) else { return .failure(.modeUnsupported(mode)) }
            target = mode
        case .cycle:
            let modes = ring.filter(state.supportedModes.contains)
            guard modes.count >= 2 else { return .failure(.noCapableHeadset) }
            let index = state.currentMode.flatMap(modes.firstIndex(of:)).map { ($0 + 1) % modes.count }
            target = modes[index ?? 0]
        }
        if target == .noiseCancellation || target == .adaptive, state.blockedByInEarForANC {
            return .failure(.requiresBothEars(target))
        }
        return .success(target)
    }

    /// The headset the Mac plays through, else the only capable one connected.
    static func preferredHeadset(
        from connected: [NoiseControlHeadsetState], defaultOutputID: UInt32, defaultOutputUID: String?
    ) -> NoiseControlHeadsetState? {
        let capable = connected.filter { !$0.supportedModes.isEmpty }
        if defaultOutputID != 0, let playing = capable.first(where: { $0.audioDeviceID == defaultOutputID }) {
            return playing
        }
        if let uid = defaultOutputUID?.lowercased(),
            let playing = capable.first(where: { !$0.address.isEmpty && uid.hasPrefix($0.address.lowercased()) })
        {
            return playing
        }
        return capable.count == 1 ? capable[0] : nil
    }
}

/// The headset's own control protocol, spoken over a direct L2CAP channel.
enum AACPPacket {
    static let psm: UInt16 = 0x1001
    static let handshakePause = Duration.milliseconds(50)
    static let handshake = Data([
        0x00, 0x00, 0x04, 0x00, 0x01, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    ])

    /// Control command `0x0009` for setting `0x0D`, the listening mode.
    static func setListeningMode(_ mode: NoiseControlMode) -> Data {
        Data([0x04, 0x00, 0x04, 0x00, 0x09, 0x00, 0x0D, mode.rawValue, 0x00, 0x00, 0x00])
    }
}
