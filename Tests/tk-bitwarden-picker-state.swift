import Foundation
import Testing

@testable import Tinycast

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct BitwardenPickerStateTests {
    private static func item(_ id: String) -> BitwardenItemSummary {
        BitwardenItemSummary(
            id: id, type: .login, name: id, username: nil, uriHosts: [], favorite: false, hasTotp: true, reprompt: true)
    }

    private static let code = BitwardenCodeSource.fetched(code: "123456", until: .distantFuture)

    @Test func newResultsKeepAListedSelectionAndOtherwisePickTheFirst() {
        let picker = BitwardenPickerState()
        picker.show([Self.item("a"), Self.item("b")])
        picker.selection = "b"
        picker.show([Self.item("c"), Self.item("b")])
        #expect(picker.selection == "b")
        picker.show([Self.item("c")])
        #expect(picker.selection == "c")
        picker.show([])
        #expect(picker.selection == nil)
    }

    @Test func aNewSelectionDropsTheShownCodeAndThePrompt() {
        let picker = BitwardenPickerState()
        picker.show([Self.item("a"), Self.item("b")])
        picker.showCode(Self.code, itemID: "a")
        picker.startReprompt(BitwardenRequest(itemID: "a", action: .copy(.password)))
        picker.repromptError = .invalidPassword
        let token = picker.repromptToken
        picker.selection = "b"
        #expect(picker.codeItemID == nil && picker.codeSource == nil)
        #expect(picker.reprompt == nil && picker.repromptError == nil)
        #expect(picker.repromptToken > token)
    }

    @Test func aConfirmedPromptKeepsItsToken() {
        let picker = BitwardenPickerState()
        picker.startReprompt(BitwardenRequest(itemID: "a", action: .copy(.password)))
        let token = picker.repromptToken
        picker.repromptConfirmed()
        #expect(picker.reprompt == nil && picker.repromptToken == token)
    }

    @Test func aResetLeavesNothingTheVaultShowed() {
        let picker = BitwardenPickerState()
        picker.show([Self.item("a")])
        picker.query = "a"
        picker.showsSetup = true
        picker.showCode(Self.code, itemID: "a")
        picker.startReprompt(BitwardenRequest(itemID: "a", action: .showCode))
        picker.reset()
        #expect(picker.results.isEmpty && picker.query.isEmpty && picker.selection == nil)
        #expect(picker.codeSource == nil && picker.codeItemID == nil && picker.reprompt == nil)
        #expect(!picker.showsSetup && !picker.verifying)
    }
}
