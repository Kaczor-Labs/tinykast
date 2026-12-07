import Foundation

/// Tells macOS to use or to ignore the bundled Finder preview; macOS keeps the choice itself.
@MainActor
struct QuickLookElection {
    static let valueKey = "quicklook.election"
    static let tool = "/usr/bin/pluginkit"

    let extensionID: String
    let values: TinykastValueStore
    let runTool: TinykastToolRunner

    static func extensionID(bundleID: String) -> String { bundleID + ".quicklook" }

    /// Asks only when macOS was last told otherwise, so a launch with nothing to change runs nothing.
    @discardableResult
    func apply(isOn: Bool, after previous: Task<Void, Never>? = nil) -> Task<Void, Never> {
        let wanted = isOn ? "use" : "ignore"
        return Task { [values, runTool, extensionID] in
            await previous?.value
            guard values.string(Self.valueKey) != wanted else { return }
            guard await runTool(Self.tool, ["-e", wanted, "-i", extensionID]) else { return }
            values.set(wanted, for: Self.valueKey)
        }
    }
}
