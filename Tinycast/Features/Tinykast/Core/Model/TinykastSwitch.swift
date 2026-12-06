import Foundation

/// One user-facing add-on feature. `id` is its persisted key, so it is frozen once shipped.
struct TinykastSwitch: Sendable, Identifiable, Equatable {
    let id: String
    let title: String
    var subtitle: String?
    var defaultEnabled = false
    /// Switch ids, possibly another add-on's; an id no add-on declares counts as off.
    var dependencies: [String] = []
}
