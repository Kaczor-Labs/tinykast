import SwiftUI

/// An extra Settings row shown under its switch while that switch is enabled.
struct TinykastSettingsRow: Sendable {
    let switchID: String
    let view: @MainActor @Sendable (TinykastContext) -> AnyView
}
