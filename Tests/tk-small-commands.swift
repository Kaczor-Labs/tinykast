import AppKit
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct SmallCommandsTests {
    @MainActor
    private final class Desk {
        var copied: [String] = []
        var log: [String] = []
        var messages: [String] = []
        var selection: Result<[URL], any Error> = .success([])
    }

    private let desk = Desk()
    private let scratch: ScratchDefaults
    private let module: SmallCommandsModule

    init() throws {
        scratch = try ScratchDefaults("tinykast-small-commands")
        let desk = desk
        var feedback = TinykastFeedback()
        feedback.message = { text, _ in desk.messages.append(text) }
        var services = TinykastServices()
        services.prepareClipboardWrite = { desk.log.append("prepare") }
        services.didWriteClipboard = { desk.log.append("did:\($0)") }
        let context = TinykastContext(
            switchStore: TinykastSwitchStore(defaults: scratch.defaults, switches: SmallCommandsAddon.switches),
            values: TinykastValueStore(defaults: scratch.defaults), feedback: feedback, services: services,
            hub: .unavailable, now: { Date(timeIntervalSince1970: 0) }, onTapsChanged: {}, onCommandsChanged: {})
        module = SmallCommandsModule(
            context: context,
            system: SmallCommandsSystem(
                copySecret: { text in
                    desk.log.append("copy")
                    desk.copied.append(text)
                    return 7
                },
                randomBytes: SmallCommandsSystem.live.randomBytes,
                makeAirDrop: {
                    AirDropService(
                        selection: { try desk.selection.get() }, makeService: { _ in nil }, perform: { _, _ in },
                        activate: {})
                }))
        module.start()
    }

    @Test func aPasswordIsCopiedAndNeverShown() throws {
        module.run(.password)
        let password = try #require(desk.copied.first)
        #expect(password.count == RandomPasswordEngine.length)
        #expect(password.allSatisfy(RandomPasswordEngine.alphabet.contains))
        #expect(password.contains(where: RandomPasswordEngine.digits.contains))
        #expect(password.contains(where: RandomPasswordEngine.signs.contains))
        #expect(desk.log == ["prepare", "copy", "did:7"])
        #expect(desk.messages == [String(localized: "Password Copied", table: "Tinykast")])
        #expect(!desk.messages.contains { $0.contains(password) })
    }

    @Test func aSecretCopyIsMarkedForEveryClipboardManager() throws {
        let board = NSPasteboard(name: .init("tinykast-secret-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        #expect(SecretPasteboard.write("s3cret!", to: board))
        let types = Set(board.types ?? [])
        #expect(types.isSuperset(of: [SecretPasteboard.concealedType, SecretPasteboard.transientType]))
        #expect(board.string(forType: .string) == "s3cret!")
        #expect(!types.isDisjoint(with: ClipboardManager.sensitiveTypes))
    }

    @Test func aDrawWithoutADigitAndASignIsRedrawnWhole() throws {
        var calls = 0
        let password = try RandomPasswordEngine.make { count in
            calls += 1
            guard calls > 1 else { return Array(repeating: 0, count: count) }
            return [48, 56] + Array(repeating: 0, count: count - 2)
        }
        #expect(calls == 2)
        #expect(password == "2!" + String(repeating: "a", count: RandomPasswordEngine.length - 2))
    }

    @Test func airDropWithNothingSelectedSaysSo() async {
        module.run(.airDrop)
        await module.commandTask?.value
        #expect(desk.messages == [String(localized: "Select files in Finder first.", table: "Tinykast")])
    }

    @Test func airDropWithFinderRefusedAsksForAutomation() async {
        desk.selection = .failure(SmallCommandsFailure.finder(TinykastFinderStatus.Failure.refused))
        module.run(.airDrop)
        await module.commandTask?.value
        #expect(desk.messages == [String(localized: "Allow Automation access for Finder.", table: "Tinykast")])
    }
}
