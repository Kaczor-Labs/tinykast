import AppKit
import Security

/// The system side of the commands, injected so a suite can fake it.
struct SmallCommandsSystem: Sendable {
    /// Main actor only; the copy carries the markers that keep clipboard managers from storing it.
    let copySecret: @MainActor @Sendable (String) -> Bool
    let randomBytes: @Sendable (Int) throws -> [UInt8]
    let makeAirDrop: @MainActor @Sendable () -> AirDropService
}

/// Pasteboard markers for a secret: never stored, and gone from history as soon as it is replaced.
enum SecretPasteboard {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    @MainActor
    static func write(_ text: String, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, concealedType, transientType], owner: nil)
        return pasteboard.setString(text, forType: .string) && pasteboard.setData(Data(), forType: concealedType)
            && pasteboard.setData(Data(), forType: transientType)
    }
}

extension SmallCommandsSystem {
    static let live = SmallCommandsSystem(
        copySecret: { SecretPasteboard.write($0, to: .general) },
        randomBytes: { count in
            var bytes = [UInt8](repeating: 0, count: count)
            guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
                throw RandomPasswordEngine.Failure.entropyUnavailable
            }
            return bytes
        },
        makeAirDrop: {
            AirDropService(
                selection: {
                    do {
                        return try await TinykastFinder.selection()
                    } catch {
                        throw SmallCommandsFailure.finder(error)
                    }
                },
                makeService: { files in
                    NSSharingService(named: .sendViaAirDrop).flatMap { $0.canPerform(withItems: files) ? $0 : nil }
                },
                perform: { $0.perform(withItems: $1) },
                activate: { NSApp.activate() })
        })
}
