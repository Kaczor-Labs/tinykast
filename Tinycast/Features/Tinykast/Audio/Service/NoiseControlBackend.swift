import Foundation

/// Everything a mode switch asks of Bluetooth, so a suite runs the switch without a headset.
struct NoiseControlBackend: Sendable {
    /// The system's own session first; the direct channel only when that one changes nothing.
    enum Route: CaseIterable, Sendable {
        case classicPeer, aacp
    }

    var bluetoothDenied: @Sendable () -> Bool
    var headset: @Sendable () async -> NoiseControlHeadsetState?
    var apply: @Sendable (_ address: String, _ mode: NoiseControlMode, _ route: Route) async throws -> Void
    var currentMode: @Sendable (_ address: String) async -> NoiseControlMode?
    var sleep: @Sendable (Duration) async throws -> Void
}

/// One L2CAP channel to a headset, as the direct route needs it.
protocol AACPLink {
    func open(psm: UInt16) throws
    func write(_ data: Data) throws
    func close()
}
