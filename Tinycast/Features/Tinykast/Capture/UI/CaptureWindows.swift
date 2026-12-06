import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Adopted by every capture surface's window, so no capture ever shows the capture UI.
@MainActor
protocol CaptureExcludedWindow: NSWindow {}

extension HUDPanel: CaptureExcludedWindow {}

@MainActor
enum CaptureWindows {
    /// Every window of the app as the window server knows it, sorted into what a capture may show.
    static func own() -> [CaptureWindowExclusion.Window] {
        NSApp.windows.compactMap { window in
            guard window.windowNumber > 0 else { return nil }
            let kind: CaptureWindowExclusion.Kind =
                if window is HUDPanel {
                    .hud
                } else if window is any CaptureExcludedWindow {
                    .captureUI
                } else if window is CapturePinPanel {
                    .pin
                } else {
                    .other
                }
            return CaptureWindowExclusion.Window(id: UInt32(window.windowNumber), kind: kind)
        }
    }

    static func excludedIDs() -> Set<UInt32> { CaptureWindowExclusion.excludedIDs(own()) }

    /// A Quartz global rect (top-left origin) as the Cocoa frame AppKit places windows with.
    static func cocoa(_ rect: CGRect) -> CGRect {
        ScreenshotGeometry.cocoaRect(fromQuartz: rect, primaryHeight: NSScreen.primary?.frame.height ?? 0)
    }
}

/// Capture's own sizes, stated once and built beside the app's base tokens.
enum CaptureMetrics {
    static let previewThumbnail = CGSize(width: 220, height: 140)
    static let loupe: CGFloat = 132
    static let countdownFont = Font.system(size: 44, weight: .semibold, design: .rounded)
    static let windowHighlightOpacity = 0.14
    static let statusDot = Theme.Spacing.md
    static let pinCascade = Theme.Spacing.xxxl
    /// Wide enough for `0:00:00`, so the pill never resizes as the clock grows.
    static let clockWidth: CGFloat = 72
    static let badgeHeight: CGFloat = 22
    static let disabledOpacity = 0.35
    static let crosshairOpacity = 0.4
}

/// A click on a panel that is not key must still reach its buttons and start its drags.
final class CaptureHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The floating-panel recipe every capture surface shares: borderless, clear, never activating.
class CaptureFloatingPanel: NSPanel, CaptureExcludedWindow {
    /// Returns true for a key the surface took; everything else goes on as usual.
    var onKeyDown: ((NSEvent) -> Bool)?
    private let takesKey: Bool

    init(content: NSView, takesKey: Bool = false, level: NSWindow.Level = .floating) {
        self.takesKey = takesKey
        super.init(
            contentRect: NSRect(origin: .zero, size: content.frame.size),
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        isRestorable = false
        contentView = content
    }

    override var canBecomeKey: Bool { takesKey }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }

    /// Hosts a view at its fitting size.
    static func hosting(_ view: some View) -> NSView {
        let hosting = CaptureHostingView(rootView: view.motionScope())
        hosting.setFrameSize(hosting.fittingSize)
        return hosting
    }
}

extension NSEvent {
    var hasCommand: Bool { modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) }
    var hasShift: Bool { modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.shift) }

    var isEscape: Bool { Int(keyCode) == kVK_Escape }
    var isReturn: Bool { [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(keyCode)) }
    var isDelete: Bool { [kVK_Delete, kVK_ForwardDelete].contains(Int(keyCode)) }
}
