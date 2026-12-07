import Foundation

/// A command-line tool the user installs; an add-on names it, and nothing ever installs it for them.
struct ExternalTool: Sendable, Hashable {
    let name: String
    let installCommand: String
    var versionArguments: [String] = ["--version"]

    var missingDetail: String {
        String(localized: "\(name) is not installed. Install it with: \(installCommand)", table: "Tinykast")
    }
}

/// The one error a run throws when a tool it needs is not installed.
struct ExternalToolMissing: LocalizedError {
    let tool: ExternalTool
    var errorDescription: String? { tool.missingDetail }
}
