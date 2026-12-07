import CoreAudio
import Foundation
import Synchronization

/// Every HAL property an add-on watches, behind one C listener proc. Process-wide and never freed:
/// a C listener may still be mid-call when its last handler leaves.
final class CoreAudioListenerRelay: Sendable {
    struct Property: Hashable, Sendable {
        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
        let scope: AudioObjectPropertyScope
        let element: AudioObjectPropertyElement

        init(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) {
            self.object = object
            selector = address.mSelector
            scope = address.mScope
            element = address.mElement
        }

        init(_ object: AudioObjectID, selector: AudioObjectPropertySelector) {
            self.init(
                object,
                AudioObjectPropertyAddress(
                    mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain))
        }

        var address: AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        }
    }

    typealias Register = @Sendable (Property) -> OSStatus

    static let shared = CoreAudioListenerRelay(
        add: {
            var address = $0.address
            return AudioObjectAddPropertyListener($0.object, &address, proc, nil)
        },
        remove: {
            var address = $0.address
            return AudioObjectRemovePropertyListener($0.object, &address, proc, nil)
        })

    /// A function pointer, because a block listener is copied per call and can never be removed again.
    private static let proc: AudioObjectPropertyListenerProc = { object, count, addresses, _ in
        shared.notify(object, Array(UnsafeBufferPointer(start: addresses, count: Int(count))))
        return noErr
    }

    private struct Handler {
        let properties: Set<Property>
        let onChange: @Sendable () -> Void
    }

    private let add: Register
    private let remove: Register
    private let handlers = Mutex<[UUID: Handler]>([:])
    /// Held across calls that may wait on a listener in flight, so `notify` never takes it.
    private let attached = Mutex<Set<Property>>([])

    init(add: @escaping Register, remove: @escaping Register) {
        self.add = add
        self.remove = remove
    }

    /// A device that left, or a restarted audio server, took its listeners with it.
    private static func isDetached(_ status: OSStatus) -> Bool {
        [noErr, kAudioHardwareBadObjectError, kAudioHardwareUnknownPropertyError].contains(status)
    }

    func isAttached(_ properties: [Property]) -> Bool {
        attached.withLock { !$0.isDisjoint(with: properties) }
    }

    func notify(_ object: AudioObjectID, _ addresses: [AudioObjectPropertyAddress]) {
        let changed = Set(addresses.map { Property(object, $0) })
        let heard = handlers.withLock { $0.values.filter { !$0.properties.isDisjoint(with: changed) } }
        for handler in heard { handler.onChange() }
    }

    /// All or nothing: a failed property takes the handler and this call's properties back out.
    func listen(_ id: UUID, to properties: [Property], onChange: @escaping @Sendable () -> Void) throws {
        try attached.withLock { attached in
            let before = attached
            handlers.withLock { $0[id] = Handler(properties: Set(properties), onChange: onChange) }
            for property in properties where !attached.contains(property) {
                let status = add(property)
                guard status == noErr else {
                    handlers.withLock { $0[id] = nil }
                    attached = attached.filter { before.contains($0) || !Self.isDetached(remove($0)) }
                    throw AudioHardwareError(status)
                }
                attached.insert(property)
            }
        }
    }

    /// A property stays attached while any other handler still listens to it.
    func unlisten(_ id: UUID) throws {
        try attached.withLock { attached in
            let wanted = handlers.withLock { handlers in
                handlers[id] = nil
                return handlers.values.reduce(into: Set<Property>()) { $0.formUnion($1.properties) }
            }
            var failure: OSStatus?
            for property in attached where !wanted.contains(property) {
                let status = remove(property)
                if Self.isDetached(status) { attached.remove(property) } else { failure = status }
            }
            if let failure { throw AudioHardwareError(failure) }
        }
    }
}
