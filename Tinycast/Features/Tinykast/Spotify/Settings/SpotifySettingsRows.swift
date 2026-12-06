import SwiftUI

/// Under the Spotify switch: what the player is doing, the API key, and the login for search.
struct SpotifySettingsRows: View {
    static let keyPage = URL(string: "https://developer.spotify.com/dashboard/soloist")

    let context: TinykastContext
    @Environment(\.openURL) private var openURL
    @State private var status: SpotifyStatus?
    @State private var hasKey = false
    @State private var draft = ""
    @State private var isRefused = false
    @State private var observer: UUID?

    var body: some View {
        if let text = statusText {
            SettingsRow(title: String(localized: "Status", table: "Tinykast"), subtitle: text, subtitleLineLimit: 2) {
                EmptyView()
            }
            .accessibilityElement(children: .combine)
        }
        SettingsRow(
            title: String(localized: "Soloist API key", table: "Tinykast"), subtitle: keyText, subtitleLineLimit: 2
        ) {
            if hasKey {
                Button(String(localized: "Remove", table: "Tinykast"), role: .destructive, action: removeKey)
            } else {
                SecureField(String(localized: "Soloist API key", table: "Tinykast"), text: $draft)
                    .labelsHidden()
                    .frame(width: 180)
                    .onSubmit(saveKey)
                Button(String(localized: "Save", table: "Tinykast"), action: saveKey)
                    .disabled(SpotifyKeyStore.normalized(draft) == nil)
            }
        }
        .onAppear(perform: watch)
        .onDisappear(perform: unwatch)
        SettingsRow(
            title: String(localized: "Spotify search", table: "Tinykast"),
            subtitle: String(localized: "Search uses its own login, confirmed once in your browser.", table: "Tinykast"),
            subtitleLineLimit: 2
        ) {
            if !hasKey, let page = Self.keyPage {
                Button(String(localized: "Get a Key", table: "Tinykast")) { openURL(page) }
            }
            Button(String(localized: "Log In", table: "Tinykast")) {
                guard let link = URL(string: "\(AppURLScheme.current)://\(TinykastLink.host)/spotify/set-up") else { return }
                openURL(link)
            }
            .disabled(!hasKey)
        }
    }

    private var keyText: String {
        if isRefused { return String(localized: "That does not look like a Soloist API key.", table: "Tinykast") }
        return hasKey
            ? String(localized: "Stored in your Keychain and given to Soloist only.", table: "Tinykast")
            : String(localized: "Create a key on Spotify for Developers; it stays in your Keychain.", table: "Tinykast")
    }

    private var statusText: String? {
        guard let status else { return nil }
        switch status.phase {
        case .needsKey: return SpotifyText.needsKey
        case .helperMissing: return SpotifyText.helperMissing
        case .starting: return SpotifyText.starting
        case .needsPairing: return SpotifyText.needsPairing
        case .expired: return SpotifyText.expired
        case .failed: return SpotifyText.failed
        case .ready:
            guard let version = status.version, let days = status.daysLeft else { return SpotifyText.ready }
            return String(
                localized: "Soloist \(version) is running. Days left on this build: \(days).", table: "Tinykast")
        }
    }

    private func watch() {
        hasKey = SpotifyKeyStore.live.hasKey
        read()
        guard observer == nil else { return }
        observer = context.values.observe { read() }
    }

    private func unwatch() {
        if let observer { context.values.removeObserver(observer) }
        observer = nil
    }

    private func read() {
        status = context.values.string(SpotifyAddon.statusKey).flatMap(SpotifyStatus.init(stored:))
    }

    private func saveKey() {
        isRefused = !SpotifyKeyStore.live.save(draft)
        guard !isRefused else { return }
        draft = ""
        keyChanged()
    }

    private func removeKey() {
        SpotifyKeyStore.live.remove()
        keyChanged()
    }

    private func keyChanged() {
        hasKey = SpotifyKeyStore.live.hasKey
        context.values.set(UUID().uuidString, for: SpotifyAddon.keyRevisionKey)
    }
}
