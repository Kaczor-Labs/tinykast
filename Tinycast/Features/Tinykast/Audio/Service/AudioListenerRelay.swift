import CoreAudio
import Foundation
import Synchronization

/// The handlers behind one C listener proc, and the selectors that proc is attached to.
final class AudioListenerRelay: Sendable {
    typealias Register = @Sendable (AudioObjectPropertySelector) -> OSStatus

    private let selectors: [AudioObjectPropertySelector]
    private let add: Register
    private let remove: Register
    private let handlers = Mutex<[UUID: @Sendable () -> Void]>([:])
    /// Held across calls that may wait on a listener in flight, so `notify` never takes it.
    private let attached = Mutex<[AudioObjectPropertySelector]>([])

    init(selectors: [AudioObjectPropertySelector], add: @escaping Register, remove: @escaping Register) {
        self.selectors = selectors
        self.add = add
        self.remove = remove
    }

    var isAttached: Bool { attached.withLock { !$0.isEmpty } }

    func notify() {
        for handler in handlers.withLock({ Array($0.values) }) { handler() }
    }

    /// All or nothing: a failed selector takes the handler and this call's selectors back out.
    func listen(_ id: UUID, onChange: @escaping @Sendable () -> Void) throws {
        try attached.withLock { attached in
            let before = attached
            handlers.withLock { $0[id] = onChange }
            for selector in selectors where !attached.contains(selector) {
                let status = add(selector)
                guard status == noErr else {
                    handlers.withLock { $0[id] = nil }
                    attached.removeAll { !before.contains($0) && remove($0) == noErr }
                    throw AudioHardwareError(status)
                }
                attached.append(selector)
            }
        }
    }

    func unlisten(_ id: UUID) throws {
        try attached.withLock { attached in
            let isLast = handlers.withLock {
                $0[id] = nil
                return $0.isEmpty
            }
            guard isLast else { return }
            var failure: OSStatus?
            attached.removeAll { selector in
                let status = remove(selector)
                if status != noErr { failure = status }
                return status == noErr
            }
            if let failure { throw AudioHardwareError(failure) }
        }
    }
}
