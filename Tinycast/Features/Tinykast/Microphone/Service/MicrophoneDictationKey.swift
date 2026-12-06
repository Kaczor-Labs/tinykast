import Foundation

/// Lends the 🎤 key to the mute as F20, at the HID level, so Dictation never sees it.
@MainActor
final class MicrophoneDictationKey<System: KeyboardMappingSystem> {
    static var mapping: HIDKeyMapping {
        HIDKeyMapping(source: MicrophoneKeyPolicy.dictationKeyUsage, destination: MicrophoneKeyPolicy.f20Usage)
    }

    private let instanceLock: RemapInstanceLock
    private let remapper: KeyboardRemapper<System>

    init(defaults: UserDefaults, lock: URL, makeSystem: @escaping () -> System?) {
        instanceLock = RemapInstanceLock(url: lock)
        remapper = KeyboardRemapper(defaults: defaults, instanceLock: instanceLock, makeSystem: makeSystem)
    }

    /// A crash skips `apply(false)`, so the journal gives the 🎤 key back at the next launch.
    func clearLeftovers() {
        remapper.clearLeftovers()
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

extension MicrophoneDictationKey where System == HIDEventSystem {
    /// One copy drives the remap: it is system-wide, so a second copy's F20 already arrives.
    convenience init(defaults: UserDefaults) {
        self.init(
            defaults: defaults, lock: .temporaryDirectory.appending(path: "app.tinykast.dictation-key.lock"),
            makeSystem: HIDEventSystem.init)
    }
}
