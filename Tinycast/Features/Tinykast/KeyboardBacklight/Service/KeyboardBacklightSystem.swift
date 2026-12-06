import Foundation

/// The keyboard's light in whole percent, injected so a suite never touches the real one.
struct KeyboardBacklightSystem: Sendable {
    /// Nil on a Mac with no keyboard backlight.
    let read: @MainActor @Sendable () -> Int?
    let write: @MainActor @Sendable (Int) -> Bool
}

extension KeyboardBacklightSystem {
    static let live = KeyboardBacklightSystem(
        read: { CoreBrightnessKeyboard()?.percent }, write: { CoreBrightnessKeyboard()?.set(percent: $0) ?? false })
}

/// CoreBrightness's keyboard client, made for one call and found by name, so a Mac without it gets nil.
@MainActor
struct CoreBrightnessKeyboard {
    private typealias Call = (selector: Selector, method: IMP)
    private typealias Maker = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    private typealias Initializer = @convention(c) (Unmanaged<AnyObject>, Selector) -> Unmanaged<AnyObject>?
    private typealias Getter = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias Setter = @convention(c) (AnyObject, Selector, Float, UInt64) -> ObjCBool

    private static let isLoaded =
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil

    private let client: AnyObject
    private let keyboard: UInt64
    private let getter: Call
    private let setter: Call

    init?() {
        guard Self.isLoaded, let type = NSClassFromString("KeyboardBrightnessClient"),
            let alloc = object_getClass(type).flatMap({ Self.call("alloc", ["@@:"], in: $0) }),
            let initializer = Self.call("init", ["@@:"], in: type),
            let keyboards = Self.call("copyKeyboardBacklightIDs", ["@@:"], in: type),
            let getter = Self.call("brightnessForKeyboard:", ["f@:Q"], in: type),
            let setter = Self.call("setBrightness:forKeyboard:", ["B@:fQ", "c@:fQ"], in: type),
            let allocated = unsafeBitCast(alloc.method, to: Maker.self)(type, alloc.selector),
            let client = unsafeBitCast(initializer.method, to: Initializer.self)(allocated, initializer.selector)?
                .takeRetainedValue(),
            let list = unsafeBitCast(keyboards.method, to: Maker.self)(client, keyboards.selector)?
                .takeRetainedValue() as? [NSNumber],
            let keyboard = list.first
        else { return nil }
        self.client = client
        self.keyboard = keyboard.uint64Value
        self.getter = getter
        self.setter = setter
    }

    var percent: Int? {
        let level = unsafeBitCast(getter.method, to: Getter.self)(client, getter.selector, keyboard)
        return level >= 0 ? Int((min(level, 1) * 100).rounded()) : nil
    }

    func set(percent: Int) -> Bool {
        let level = Float(min(max(percent, 0), 100)) / 100
        return unsafeBitCast(setter.method, to: Setter.self)(client, setter.selector, level, keyboard).boolValue
    }

    /// A method whose types changed is treated as missing: calling it through the old ones would crash.
    private static func call(_ name: String, _ signatures: Set<String>, in type: AnyClass) -> Call? {
        let selector = NSSelectorFromString(name)
        guard let signature = ObjCDispatch.signature(of: name, in: type), signatures.contains(signature),
            let method = class_getInstanceMethod(type, selector)
        else { return nil }
        return (selector, method_getImplementation(method))
    }
}
