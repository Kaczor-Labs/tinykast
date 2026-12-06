import CoreGraphics

/// The keys that toggle the mute: F4, F5, and F20, which the Dictation key is remapped to.
enum MicrophoneKeyPolicy {
    enum Action: Equatable, Sendable {
        case pass
        case swallow
        case toggle
    }

    static let f4KeyCode: Int64 = 118
    static let f5KeyCode: Int64 = 96
    static let f20KeyCode: Int64 = 90
    static let keyCodes: Set<Int64> = [f4KeyCode, f5KeyCode, f20KeyCode]
    /// Consumer page, Voice Command: what the 🎤 key sends while F-keys are media keys.
    static let dictationKeyUsage: UInt64 = 0xC_0000_00CF
    static let f20Usage: UInt64 = 0x7_0000_006F
    private static let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]

    /// Press and release are both taken, so no app sees half a key.
    static func action(keyCode: Int64, flags: CGEventFlags, isDown: Bool, isRepeat: Bool) -> Action {
        guard keyCodes.contains(keyCode), flags.isDisjoint(with: modifiers) else { return .pass }
        return isDown && !isRepeat ? .toggle : .swallow
    }
}
