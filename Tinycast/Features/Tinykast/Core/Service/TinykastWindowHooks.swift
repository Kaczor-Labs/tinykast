import AppKit

/// How an add-on's window joins the Dock and the app switcher for as long as it is open.
@MainActor
struct TinykastWindowHooks {
    /// Before the window is built, so it never lands on a Space the app's menus cannot reach.
    var willOpen: @MainActor () -> Void = {}
    var didOpen: @MainActor (NSWindow) -> Void = { _ in }
    var didClose: @MainActor (NSWindow) -> Void = { _ in }
}
