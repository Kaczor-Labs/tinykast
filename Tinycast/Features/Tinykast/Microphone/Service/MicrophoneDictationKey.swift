import Foundation

/// Lends the 🎤 key to the mute as F20, at the HID level, so Dictation never sees it.
@MainActor
final class MicrophoneDictationKey {
    static let mapping = HIDKeyMapping(
        source: MicrophoneKeyPolicy.dictationKeyUsage, destination: MicrophoneKeyPolicy.f20Usage)

    /// One copy drives the remap: it is system-wide, so a second copy's F20 already arrives.
    private let instanceLock = RemapInstanceLock(
        url: .temporaryDirectory.appending(path: "app.tinykast.dictation-key.lock"))
    private let remapper: KeyboardRemapper<HIDEventSystem>

    init(defaults: UserDefaults) {
        remapper = KeyboardRemapper(defaults: defaults, instanceLock: instanceLock)
    }

    func apply(_ wanted: Bool) {
        guard wanted else {
            remapper.apply(nil)
            instanceLock.release()
            return
        }
        guard instanceLock.acquire() else { return }
        remapper.apply(Self.mapping)
    }
}
