import Foundation

/// A headset listening mode; the raw value is the one the headset protocol carries.
enum NoiseControlMode: UInt8, CaseIterable, Hashable, Sendable {
    case off = 1
    case noiseCancellation = 2
    case transparency = 3
    case adaptive = 4
}

enum NoiseControlRequest: Hashable, Sendable {
    case set(NoiseControlMode)
    case cycle
}

/// Where one earbud or ear cup is, as the headset reports it.
enum InEarStatus: UInt8, Equatable, Sendable {
    case inEar = 0
    case outOfEar = 1
    case inCase = 2
    case unknown = 3
    case onEar = 10
    case offEar = 11
    case onNeck = 12

    /// False for `unknown`: a sensor that says nothing blocks nothing.
    var isExplicitlyNotWorn: Bool {
        switch self {
        case .outOfEar, .inCase, .offEar, .onNeck: true
        case .inEar, .onEar, .unknown: false
        }
    }
}

struct NoiseControlHeadsetState: Equatable, Sendable {
    let address: String
    let name: String
    var audioDeviceID: UInt32 = 0
    var currentMode: NoiseControlMode?
    var supportedModes: [NoiseControlMode] = []
    var inEarDetectionEnabled = false
    var oneBudANCEnabled = false
    var primaryInEar = InEarStatus.unknown
    var secondaryInEar = InEarStatus.unknown

    /// True when the headset would refuse Noise Cancellation or Adaptive as it is worn now.
    var blockedByInEarForANC: Bool {
        guard inEarDetectionEnabled, !oneBudANCEnabled, primaryInEar != .onEar else { return false }
        return primaryInEar.isExplicitlyNotWorn || secondaryInEar.isExplicitlyNotWorn
    }
}

enum NoiseControlError: Error, Equatable, Sendable {
    case bluetoothPermissionDenied
    case noCapableHeadset
    case modeUnsupported(NoiseControlMode)
    case requiresBothEars(NoiseControlMode)
    case channelUnavailable
    case verificationTimedOut(expected: NoiseControlMode, actual: NoiseControlMode?)
}
