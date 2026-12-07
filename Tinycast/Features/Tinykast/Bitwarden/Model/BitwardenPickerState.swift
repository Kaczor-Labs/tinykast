import Foundation
import Observation

/// The picker's search, selection, shown code and master password prompt; never holds a session key.
@MainActor
@Observable
final class BitwardenPickerState {
    var query = ""
    private(set) var results: [BitwardenItemSummary] = []
    /// A change drops the shown code and any pending master password prompt.
    var selection: String? {
        didSet {
            guard selection != oldValue else { return }
            dropCode()
            endReprompt()
        }
    }
    /// The item whose code the picker shows; its seed stays in `codeSource`, never in a view.
    private(set) var codeItemID: String?
    /// A secret of a `reprompt` item waits for the master password again.
    private(set) var reprompt: BitwardenRequest?
    var repromptError: BitwardenErrorCode?
    var verifying = false
    var showsSetup = false
    @ObservationIgnored private(set) var codeSource: BitwardenCodeSource?
    /// Bumped whenever a prompt starts or ends, so a late check can never answer a newer prompt.
    @ObservationIgnored private(set) var repromptToken = 0

    /// New search results; the selection stays while its item is still listed.
    func show(_ results: [BitwardenItemSummary]) {
        self.results = results
        if let selection, results.contains(where: { $0.id == selection }) { return }
        selection = results.first?.id
    }

    func showCode(_ source: BitwardenCodeSource, itemID: String) {
        dropCode()
        codeSource = source
        codeItemID = itemID
    }

    func dropCode() {
        codeSource?.wipe()
        codeSource = nil
        codeItemID = nil
    }

    func startReprompt(_ request: BitwardenRequest) {
        repromptToken += 1
        reprompt = request
        repromptError = nil
        verifying = false
    }

    /// The master password was accepted; the token stays, so the fetch it started is not stale.
    func repromptConfirmed() { reprompt = nil }

    func endReprompt() {
        repromptToken += 1
        reprompt = nil
        repromptError = nil
        verifying = false
    }

    /// The picker's window closed: the code it showed and any prompt go with it.
    func closed() {
        showsSetup = false
        selection = nil
        dropCode()
        endReprompt()
    }

    /// A lock: nothing the vault showed outlives it.
    func reset() {
        results = []
        query = ""
        closed()
    }
}
