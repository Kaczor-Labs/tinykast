import Foundation

/// The running build's own name for everything it keeps, so the Release and Dev channels never share.
nonisolated enum TinykastIdentity {
    static let bundleID = Bundle.main.bundleIdentifier ?? "app.tinykast"
}
