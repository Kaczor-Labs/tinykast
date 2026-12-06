import SwiftUI

/// The status line: the counts on the left, what the file is and how it is shown on the right.
struct EditorFooter: View {
    let session: EditorSession

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            Text(Self.counts(session.stats))
            Spacer(minLength: Theme.Spacing.md)
            Text(Self.status(of: session).joined(separator: " · "))
        }
        .font(.caption)
        .monospacedDigit()
        .lineLimit(1)
        .foregroundStyle(Theme.Colors.textSecondary)
        .padding(.horizontal, Theme.Spacing.lg)
        .padding(.vertical, Theme.Spacing.xs)
        .frame(maxWidth: .infinity)
    }

    /// `5 words · 33 characters`, counted on the raw source in either view.
    nonisolated static func counts(_ stats: EditorTextStats) -> String {
        let words = String(localized: "\(stats.words) words", table: "Tinykast")
        let characters = String(localized: "\(stats.characters) characters", table: "Tinykast")
        return "\(words) · \(characters)"
    }

    @MainActor
    static func status(of session: EditorSession) -> [String] {
        var parts: [String] = []
        if session.justReloaded { parts.append(String(localized: "Reloaded", table: "Tinykast")) }
        if session.isUTF8 {
            parts.append(session.hasBOM ? "UTF-8 BOM" : "UTF-8")
            parts.append(session.lineEnding.label)
        }
        if session.isReadOnly { parts.append(String(localized: "Read-only", table: "Tinykast")) }
        if session.tier == .plainOnly {
            parts.append(String(localized: "Large file — Plain", table: "Tinykast"))
        } else {
            parts.append(
                session.mode == .rendered
                    ? String(localized: "Rendered", table: "Tinykast") : String(localized: "Plain", table: "Tinykast"))
        }
        return parts
    }
}
