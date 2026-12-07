import Foundation

/// What the Tailnet pill's buttons do beyond the receiver's own Reveal and Open.
@MainActor
final class TailnetPillButtons {
    static let resultDwell: TimeInterval = 5

    var cancel: @MainActor () -> Void = {}
    var dismiss: @MainActor () -> Void = {}
}
