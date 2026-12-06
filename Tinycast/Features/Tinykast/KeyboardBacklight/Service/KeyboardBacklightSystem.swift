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
    private typealias Getter = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias Setter = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool

    private static let path = "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
    private static let keyboards = NSSelectorFromString("copyKeyboardBacklightIDs")
    private static let getter = NSSelectorFromString("brightnessForKeyboard:")
    private static let setter = NSSelectorFromString("setBrightness:forKeyboard:")

    private let client: NSObject
    private let keyboard: UInt64

    init?() {
        dlopen(Self.path, RTLD_LAZY)
        guard let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type,
            Self.has(type, Self.keyboards, ["@@:"]), Self.has(type, Self.getter, ["f@:Q"]),
            Self.has(type, Self.setter, ["B@:fQ", "c@:fQ"])
        else { return nil }
        let client = type.init()
        guard let keyboard = (client.perform(Self.keyboards)?.takeRetainedValue() as? [NSNumber])?.first else {
            return nil
        }
        self.client = client
        self.keyboard = keyboard.uint64Value
    }

    var percent: Int? {
        let level = unsafeBitCast(client.method(for: Self.getter), to: Getter.self)(client, Self.getter, keyboard)
        return level >= 0 ? Int((min(level, 1) * 100).rounded()) : nil
    }

    func set(percent: Int) -> Bool {
        unsafeBitCast(client.method(for: Self.setter), to: Setter.self)(
            client, Self.setter, Float(percent) / 100, keyboard)
    }

    /// A method whose types changed is treated as missing: calling it through the old ones would crash.
    private static func has(_ type: AnyClass, _ selector: Selector, _ signatures: Set<String>) -> Bool {
        guard let method = class_getInstanceMethod(type, selector), let encoding = method_getTypeEncoding(method)
        else { return false }
        return signatures.contains(String(cString: encoding).filter { !$0.isNumber })
    }
}
