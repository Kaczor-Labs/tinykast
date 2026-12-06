import Foundation
import ObjectiveC

/// Calls into a system class the app does not link, each checked against its type encoding first.
enum ObjCDispatch {
    /// The method's type encoding without its frame offsets, such as `C@:`.
    static func signature(of selector: String, in type: AnyClass) -> String? {
        guard let method = class_getInstanceMethod(type, NSSelectorFromString(selector)),
            let encoding = method_getTypeEncoding(method)
        else { return nil }
        return String(cString: encoding).filter { !$0.isNumber }
    }

    /// Nil unless the receiver, an instance or a class, has the method with exactly this signature.
    static func method(_ name: String, _ signature: String, on receiver: AnyObject) -> (Selector, IMP)? {
        let selector = NSSelectorFromString(name)
        guard let type = object_getClass(receiver), self.signature(of: name, in: type) == signature,
            let method = class_getInstanceMethod(type, selector)
        else { return nil }
        return (selector, method_getImplementation(method))
    }

    static func object(_ name: String, on receiver: AnyObject) -> AnyObject? {
        guard let (selector, method) = method(name, "@@:", on: receiver) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> AnyObject?
        return unsafeBitCast(method, to: Getter.self)(receiver, selector)
    }

    static func flag(_ name: String, on receiver: AnyObject) -> Bool {
        guard let (selector, method) = method(name, "B@:", on: receiver) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> ObjCBool
        return unsafeBitCast(method, to: Getter.self)(receiver, selector).boolValue
    }

    static func byte(_ name: String, on receiver: AnyObject) -> UInt8? {
        guard let (selector, method) = method(name, "C@:", on: receiver) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt8
        return unsafeBitCast(method, to: Getter.self)(receiver, selector)
    }

    static func short(_ name: String, on receiver: AnyObject) -> UInt16 {
        guard let (selector, method) = method(name, "S@:", on: receiver) else { return 0 }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt16
        return unsafeBitCast(method, to: Getter.self)(receiver, selector)
    }

    static func word(_ name: String, on receiver: AnyObject) -> UInt32 {
        guard let (selector, method) = method(name, "I@:", on: receiver) else { return 0 }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt32
        return unsafeBitCast(method, to: Getter.self)(receiver, selector)
    }
}
