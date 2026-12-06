import Foundation
@preconcurrency import ApplicationServices

/// The Accessibility reads behind a snapshot, run on a worker queue: a hung app stalls only that.
enum GreenMaximizeRefresh {
    // Handles are created on the serial worker and used only on main after publication.
    struct Result: @unchecked Sendable {
        let window: AXUIElement
        let observer: AXObserver?
        let rect: CGRect
        let frame: CGRect
    }

    static let timeout: Float = 0.1

    static func read(
        pid: pid_t, observed: AXUIElement?, callback: AXObserverCallback, context: UInt, target: AXUIElement? = nil
    ) -> Result? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, timeout)
        guard let window = target ?? element(application, kAXFocusedWindowAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(window, timeout)
        guard value(window, kAXRoleAttribute) as? String == kAXWindowRole,
            value(window, kAXMinimizedAttribute) as? Bool != true, let windowFrame = frame(window),
            value(window, "AXFullScreen") as? Bool != true
        else { return nil }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &settable) == .success,
            settable.boolValue
        else { return nil }
        let rect = buttonRect { attribute in
            guard let button = element(window, attribute) else { return nil }
            AXUIElementSetMessagingTimeout(button, timeout)
            guard value(button, kAXEnabledAttribute) as? Bool != false else { return nil }
            return frame(button)
        }
        guard let rect else { return nil }
        let observer = newObserver(for: window, observed: target ?? observed) { () -> AXObserver? in
            var observer: AXObserver?
            guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return nil }
            let pointer = UnsafeMutableRawPointer(bitPattern: context)
            AXObserverAddNotification(observer, application, kAXFocusedWindowChangedNotification as CFString, pointer)
            for name in [kAXMovedNotification, kAXResizedNotification, kAXUIElementDestroyedNotification] {
                AXObserverAddNotification(observer, window, name as CFString, pointer)
            }
            return observer
        }
        return Result(window: window, observer: observer, rect: rect, frame: windowFrame)
    }

    static func underPointer(_ point: CGPoint) -> (pid_t, Result)? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let hit
        else { return nil }
        let window = GreenMaximizeWalk.window(
            from: hit, isApplication: isApplication,
            isWindow: {
                AXUIElementSetMessagingTimeout($0, timeout)
                return value($0, kAXRoleAttribute) as? String == kAXWindowRole
            },
            window: { element($0, kAXWindowAttribute) }, parent: { element($0, kAXParentAttribute) })
        var pid: pid_t = 0
        guard let window, AXUIElementGetPid(window, &pid) == .success,
            let result = read(pid: pid, observed: nil, callback: { _, _, _, _ in }, context: 0, target: window)
        else { return nil }
        return (pid, result)
    }

    static func windows() -> [GreenMaximizeClick.Window] {
        let list =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32,
                let layer = info[kCGWindowLayer as String] as? Int,
                let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            return GreenMaximizeClick.Window(
                pid: pid, layer: layer, bounds: rect, alpha: info[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    /// Accessibility compares by value, so the element built from an element's own pid names it.
    static func isApplication(_ element: AXUIElement) -> Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid != 0 else { return false }
        return CFEqual(element, AXUIElementCreateApplication(pid))
    }

    // Only a newly focused window needs AX registrations; a re-read of the same one keeps them.
    static func newObserver(
        for window: AXUIElement, observed: AXUIElement?, make: () -> AXObserver?
    ) -> AXObserver? {
        if let observed, CFEqual(observed, window) { return nil }
        return make()
    }

    static func buttonRect(read: (String) -> CGRect?) -> CGRect? {
        for attribute in [kAXZoomButtonAttribute, "AXFullScreenButton"] {
            if let rect = read(attribute), !rect.isEmpty, !rect.isInfinite, rect.origin.x.isFinite,
                rect.origin.y.isFinite
            {
                return rect
            }
        }
        return nil
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    private static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let result = value(parent, attribute), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(result, to: AXUIElement.self)
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
            let size = value(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &point),
            AXValueGetValue(unsafeDowncast(size, to: AXValue.self), .cgSize, &extent)
        else { return nil }
        return CGRect(origin: point, size: extent)
    }
}
