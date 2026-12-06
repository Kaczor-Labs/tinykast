import Foundation
import Testing

@testable import Tinycast

@MainActor
struct KeyboardBacklightTests {
    @MainActor
    private final class Desk {
        var level: Int? = 60
        var reads = 0
        var writes: [Int] = []
        var messages: [String] = []
        var answer: String?
        var asked = 0
    }

    private static let off = String(localized: "Keyboard Backlight: Off", table: "Tinykast")
    private static let invalid = String(localized: "Enter a whole number from 0 to 100.", table: "Tinykast")
    private static let noBacklight = String(localized: "This Mac has no keyboard backlight.", table: "Tinykast")

    private let desk = Desk()
    private let scratch: ScratchDefaults
    private let context: TinykastContext
    private let module: KeyboardBacklightModule

    private var remembered: String? { context.values.string(KeyboardBacklightModule.levelKey) }

    init() throws {
        scratch = try ScratchDefaults("tinykast-keyboard-backlight")
        let desk = desk
        var feedback = TinykastFeedback()
        feedback.message = { text, _ in desk.messages.append(text) }
        feedback.ask = { _, _ in
            desk.asked += 1
            return desk.answer
        }
        context = TinykastContext(
            switchStore: TinykastSwitchStore(defaults: scratch.defaults, switches: KeyboardBacklightAddon.switches),
            values: TinykastValueStore(defaults: scratch.defaults), feedback: feedback, hub: .unavailable,
            now: { Date(timeIntervalSince1970: 0) }, onTapsChanged: {}, onCommandsChanged: {})
        module = KeyboardBacklightModule(
            context: context,
            system: KeyboardBacklightSystem(
                read: {
                    desk.reads += 1
                    return desk.level
                },
                write: { percent in
                    guard desk.level != nil else { return false }
                    desk.level = percent
                    desk.writes.append(percent)
                    return true
                }))
        module.start()
    }

    private func set(_ text: String?) async {
        desk.answer = text
        module.askLevel()
        await module.askTask?.value
    }

    @Test func theSwitchShipsOffAndNothingReadsTheKeyboardUntilACommandRuns() {
        #expect(KeyboardBacklightAddon.switches.map(\.id) == [KeyboardBacklightAddon.switchID])
        #expect(!KeyboardBacklightAddon.switches[0].defaultEnabled)
        #expect(!context.isEnabled(KeyboardBacklightAddon.switchID))
        #expect(KeyboardBacklightAddon.commands.allSatisfy { $0.switchID == KeyboardBacklightAddon.switchID })
        #expect(desk.reads == 0)
        module.stop()
        module.toggle()
        module.askLevel()
        #expect(desk.reads == 0 && desk.asked == 0 && desk.messages.isEmpty)
    }

    @Test func toggleTurnsTheLightOffThenBackToWhereItWas() {
        module.toggle()
        #expect(desk.writes == [0] && remembered == "60")
        module.toggle()
        #expect(desk.writes == [0, 60] && remembered == "60")
        #expect(desk.messages == [Self.off, String(localized: "Keyboard Backlight: \(60)%", table: "Tinykast")])
        #expect(desk.messages.last == "Keyboard Backlight: 60%")
    }

    @Test(arguments: [nil, "0", "101", "-5", "abc", ""])
    func toggleFromOffFallsBackToHalfWithoutAUsableRememberedLevel(saved: String?) {
        desk.level = 0
        context.values.set(saved, for: KeyboardBacklightModule.levelKey)
        module.toggle()
        #expect(desk.writes == [50] && remembered == "50")
        #expect(desk.messages == ["Keyboard Backlight: 50%"])
    }

    @Test(arguments: [("0", 0), ("1", 1), ("100", 100), ("60%", 60), ("  35 %\n", 35), ("007", 7)])
    func setTakesAWholePercent(text: String, percent: Int) async {
        desk.level = 20
        await set(text)
        #expect(desk.writes == [percent])
        #expect(desk.messages == [percent == 0 ? Self.off : "Keyboard Backlight: \(percent)%"])
        #expect(remembered == (percent == 0 ? nil : String(percent)))
    }

    @Test func setUpdatesTheLevelToggleRestoresAndZeroKeepsIt() async {
        await set("40")
        await set("0")
        #expect(desk.writes == [40, 0] && remembered == "40")
        module.toggle()
        #expect(desk.writes == [40, 0, 40])
    }

    @Test(arguments: ["-1", "101", "abc", "", "  ", "%", "5.5", "+5", "6 0", "60%%", "１２"])
    func setRejectsAnythingButAWholePercent(text: String) async {
        await set(text)
        #expect(KeyboardBacklightEngine.percent(text) == nil)
        #expect(desk.writes.isEmpty && remembered == nil)
        #expect(desk.messages == [Self.invalid])
    }

    @Test func aDismissedQuestionChangesNothing() async {
        await set(nil)
        #expect(desk.asked == 1 && desk.writes.isEmpty && desk.messages.isEmpty)
    }

    @Test func aMacWithoutABacklightIsToldSoAndNeverAsked() async {
        desk.level = nil
        module.toggle()
        await set("60")
        #expect(desk.messages == [Self.noBacklight, Self.noBacklight])
        #expect(desk.asked == 0 && desk.writes.isEmpty && remembered == nil)
    }

    @Test(arguments: [0, 60])
    func aToggleThatDoesNotTakeIsReportedAndLeavesTheRememberedLevel(level: Int) {
        context.values.set("40", for: KeyboardBacklightModule.levelKey)
        let module = KeyboardBacklightModule(
            context: context, system: KeyboardBacklightSystem(read: { level }, write: { _ in false }))
        module.start()
        module.toggle()
        #expect(desk.messages == [String(localized: "Unavailable", table: "Tinykast")] && remembered == "40")
    }
}
