import AppKit
import Foundation

/// The Soloist API key in the Keychain, the only place the app keeps it.
struct SpotifyKeyStore: Sendable {
    static let live = SpotifyKeyStore(store: KeychainSecretStore(scope: "tinykast-spotify"))
    static let maximumLength = 512
    private static let account = UUID(
        uuid: (0x5B, 0x0C, 0x1E, 0x8A, 0x3D, 0x4F, 0x4A, 0x77, 0x9C, 0x21, 0x7E, 0x6B, 0x5D, 0x2F, 0x9A, 0x10))

    let store: KeychainSecretStore

    var key: String? { try? store.secret(for: Self.account) }

    var hasKey: Bool { (try? store.hasSecret(for: Self.account)) ?? false }

    /// False when the text cannot be a key, or the Keychain refused it.
    func save(_ text: String) -> Bool {
        guard let key = Self.normalized(text) else { return false }
        return (try? store.setSecret(key, for: Self.account)) != nil
    }

    func remove() { try? store.removeSecret(for: Self.account) }

    /// One line of printable text: the key travels on standard input, where a line break would end it early.
    static func normalized(_ text: String) -> String? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPrintable = key.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 0x20 && $0.value < 0x7F }
        return !key.isEmpty && key.count <= maximumLength && isPrintable ? key : nil
    }
}

/// Where the helper binary is: inside the app, or in a development build wherever a default names it.
enum SpotifyEngineLocator {
    static let overrideKey = "spotify.enginePath"

    static func bundled(in bundle: Bundle = .main) -> URL {
        bundle.bundleURL.appending(path: "Contents/Helpers/spotify-engine")
    }

    static func resolve(
        override: String?, bundled: URL, isExecutable: (String) -> Bool = FileManager.default.isExecutableFile
    ) -> URL? {
        #if DEBUG
            // Debug only: a child runs with the app's privacy grants, so a release runs just what it ships.
            if let override, override.hasPrefix("/"), isExecutable(override) { return URL(filePath: override) }
        #endif
        return isExecutable(bundled.path) ? bundled : nil
    }
}

/// Everything the add-on takes from the machine, so a suite can hand it stubs instead.
struct SpotifyEnvironment {
    /// Holds the Soloist builds, Soloist's own state and the helper's login.
    var directory: URL
    var engine: @MainActor () -> URL?
    var apiKey: @MainActor () -> String?
    var verify: @Sendable (URL) async throws -> Void
    var sleep: @MainActor (Duration) async throws -> Void
    var surface: any SpotifyNowPlayingSurface
    var open: @MainActor (URL) -> Void
    var now: @MainActor () -> Date = { Date() }

    static let deviceName = "Tinykast"

    var soloistDirectory: URL { directory.appending(path: "soloist", directoryHint: .isDirectory) }

    var supervisor: SoloistSupervisor.Environment {
        SoloistSupervisor.Environment(
            engine: engine, apiKey: apiKey, verify: verify, sleep: sleep, now: now,
            storeDirectory: directory.appending(path: "store", directoryHint: .isDirectory),
            dataDirectory: soloistDirectory,
            cacheDirectory: directory.appending(path: "cache", directoryHint: .isDirectory),
            deviceName: Self.deviceName)
    }

    var sessionArguments: [String] {
        SpotifyEngineSession.arguments(
            stateDirectory: directory.appending(path: "session", directoryHint: .isDirectory),
            deviceName: Self.deviceName)
    }

    @MainActor
    static func live(values: TinykastValueStore) -> SpotifyEnvironment {
        SpotifyEnvironment(
            directory: AppPaths.applicationSupport().appending(path: "Spotify", directoryHint: .isDirectory),
            engine: {
                SpotifyEngineLocator.resolve(
                    override: values.string(SpotifyEngineLocator.overrideKey), bundled: SpotifyEngineLocator.bundled())
            },
            apiKey: { SpotifyKeyStore.live.key }, verify: { try await SoloistCodeSignature.verify($0) },
            sleep: { try await Task.sleep(for: $0) }, surface: SystemNowPlayingSurface(),
            open: { _ = NSWorkspace.shared.open($0) })
    }
}
