import Foundation
import Testing

@testable import Tinycast

/// The pure rules: state machine, policy, argv and env, password, decoder, matcher, redactor, queue.
@Suite(.timeLimit(.minutes(1)))
struct BitwardenModelTests {
    typealias State = BitwardenState
    private static let t0 = ContinuousClock.now
    private static let session = "c2Vzc2lvbktleUZpeHR1cmVBQkNERUZHSElKS0xNTk9QUVJTVFVWV1hZWjAxMjM0NTY3"

    private static func unlocked(policy: BitwardenLockPolicy = BitwardenLockPolicy()) -> State {
        var state = State(policy: policy)
        _ = state.handle(.start, now: t0)
        _ = state.handle(.lockFinished(generation: state.generation, ok: true), now: t0)
        _ = state.handle(.probed(generation: state.generation, nil), now: t0)
        _ = state.handle(.unlockRequested, now: t0)
        _ = state.handle(.unlocked(generation: state.generation), now: t0)
        _ = state.handle(.synced(generation: state.generation, ok: true), now: t0)
        _ = state.handle(.listed(generation: state.generation), now: t0)
        return state
    }

    // MARK: State machine

    @Test func startRunsTheCrashRecoveryLockBeforeTheProbe() {
        var state = State()
        let effects = state.handle(.start, now: Self.t0)
        #expect(effects == [.wipe, .lockCLI(generation: 1), .publish, .probe(generation: 1)])
        #expect(state.phase == .starting)
        _ = state.handle(.probed(generation: 1, .notLoggedIn), now: Self.t0)
        #expect(state.phase == .unconfigured(.notLoggedIn))
        #expect(state.status == .unconfigured)
    }

    @Test func unlockRunsUnlockThenSyncThenListAndAFailedSyncIsAnOfflineCopy() {
        var state = State()
        _ = state.handle(.start, now: Self.t0)
        _ = state.handle(.lockFinished(generation: 1, ok: true), now: Self.t0)
        _ = state.handle(.probed(generation: 1, nil), now: Self.t0)
        #expect(state.handle(.unlockRequested, now: Self.t0) == [.unlockCLI(generation: 1)])
        #expect(state.status == .locked)
        let unlocked = state.handle(.unlocked(generation: 1), now: Self.t0)
        #expect(unlocked.contains(.syncCLI(generation: 1)))
        #expect(state.handle(.synced(generation: 1, ok: false), now: Self.t0) == [.listCLI(generation: 1)])
        _ = state.handle(.listed(generation: 1), now: Self.t0)
        #expect(state.phase == .unlocked && state.offline && state.status == .unlocked)
    }

    @Test func aFailedLockMakesTheNextUnlockLockFirst() {
        var state = State()
        _ = state.handle(.start, now: Self.t0)
        _ = state.handle(.lockFinished(generation: 1, ok: false), now: Self.t0)
        _ = state.handle(.probed(generation: 1, nil), now: Self.t0)
        #expect(state.handle(.unlockRequested, now: Self.t0) == [.lockCLI(generation: 1), .unlockCLI(generation: 1)])
    }

    @Test(arguments: BitwardenLockReason.allCases)
    func everyLockFromEveryPhaseWipesFirstAndLeavesNoSession(_ reason: BitwardenLockReason) {
        var states: [State] = [State()]
        var walk = State()
        _ = walk.handle(.start, now: Self.t0)
        states.append(walk)
        _ = walk.handle(.probed(generation: walk.generation, nil), now: Self.t0)
        states.append(walk)
        _ = walk.handle(.unlockRequested, now: Self.t0)
        states.append(walk)
        _ = walk.handle(.unlocked(generation: walk.generation), now: Self.t0)
        states.append(walk)
        states.append(Self.unlocked())
        var failed = State()
        _ = failed.handle(.setupFailed(.binaryMissing), now: Self.t0)
        states.append(failed)
        for var state in states {
            let before = state.generation
            let effects = state.handle(.lock(reason), now: Self.t0)
            #expect(effects.first == .wipe)
            #expect(effects.contains(.lockCLI(generation: before + 1)))
            #expect(state.generation == before + 1)
            #expect(!state.hasSession && state.status != .unlocked && state.lockPending)
        }
    }

    @Test func aResultFromBeforeALockIsDroppedUnread() {
        var state = State()
        _ = state.handle(.start, now: Self.t0)
        _ = state.handle(.probed(generation: 1, nil), now: Self.t0)
        _ = state.handle(.unlockRequested, now: Self.t0)
        _ = state.handle(.lock(.explicit), now: Self.t0)
        #expect(state.handle(.unlocked(generation: 1), now: Self.t0).isEmpty)
        #expect(state.handle(.listed(generation: 1), now: Self.t0).isEmpty)
        #expect(state.phase == .locked)
    }

    @Test func aLockWhileStartingProbesAgainSoStartupCanFinish() {
        var state = State()
        _ = state.handle(.start, now: Self.t0)
        let effects = state.handle(.lock(.explicit), now: Self.t0)
        #expect(effects == [.wipe, .lockCLI(generation: 2), .publish, .probe(generation: 2)])
        #expect(state.handle(.probed(generation: 1, nil), now: Self.t0).isEmpty)
        _ = state.handle(.probed(generation: 2, nil), now: Self.t0)
        #expect(state.phase == .locked)

        for reason in [BitwardenLockReason.quit, .switchOff] {
            var stopping = State()
            _ = stopping.handle(.start, now: Self.t0)
            #expect(!stopping.handle(.lock(reason), now: Self.t0).contains { if case .probe = $0 { true } else { false } })
        }
    }

    @Test func anIndexThatArrivesPastTheMaxAgeLocksInsteadOfOpening() {
        var state = State(policy: BitwardenLockPolicy(idle: .seconds(600), maxAge: .seconds(60)))
        _ = state.handle(.start, now: Self.t0)
        _ = state.handle(.probed(generation: 1, nil), now: Self.t0)
        _ = state.handle(.unlockRequested, now: Self.t0)
        _ = state.handle(.unlocked(generation: 1), now: Self.t0)
        _ = state.handle(.synced(generation: 1, ok: true), now: Self.t0)
        let effects = state.handle(.listed(generation: 1), now: Self.t0 + .seconds(60))
        #expect(effects.first == .wipe && state.phase == .locked)
    }

    @Test func wipeZeroesAndEmptiesTheBytes() {
        var bytes = Array("secret\n".utf8)
        BitwardenPassword.wipe(&bytes)
        #expect(bytes.isEmpty)
    }

    @Test func aRejectedPasswordSpawnsNothing() {
        var state = State()
        _ = state.handle(.start, now: Self.t0)
        _ = state.handle(.probed(generation: 1, nil), now: Self.t0)
        #expect(state.handle(.passwordRejected, now: Self.t0) == [.publish])
        #expect(state.lastError == .invalidPassword && state.phase == .locked)
    }

    @Test func idleAndMaxAgeLockOnTheMonotonicClock() {
        let policy = BitwardenLockPolicy(idle: .seconds(300), maxAge: .seconds(3600))
        var state = Self.unlocked(policy: policy)
        #expect(state.handle(.tick, now: Self.t0 + .seconds(299)) == [.schedule(Self.t0 + .seconds(300))])
        _ = state.handle(.activity, now: Self.t0 + .seconds(200))
        #expect(state.handle(.tick, now: Self.t0 + .seconds(450)) == [.schedule(Self.t0 + .seconds(500))])
        #expect(state.handle(.tick, now: Self.t0 + .seconds(500)).first == .wipe)
        #expect(state.phase == .locked)

        #expect(policy.reason(unlockedAt: Self.t0, lastActivity: Self.t0 + .seconds(3500), now: Self.t0 + .seconds(3600))
            == .maxAge)
        #expect(policy.reason(unlockedAt: Self.t0, lastActivity: Self.t0, now: Self.t0 + .seconds(299)) == nil)
    }

    @Test func aSyncAfterTheIdleLimitLocksInsteadOfFetching() {
        var state = Self.unlocked(policy: BitwardenLockPolicy(idle: .seconds(60), maxAge: .seconds(600)))
        let effects = state.handle(.syncRequested, now: Self.t0 + .seconds(61))
        #expect(effects.first == .wipe && !effects.contains(.syncCLI(generation: 1)))
    }

    // MARK: argv, env, password

    @Test func unlockReadsThePasswordFromStandardInputAndNeverFromTheEnvironment() {
        #expect(BitwardenCommand.unlock.arguments == ["unlock", "--raw", "--nointeraction", "--passwordfile", "/dev/fd/0"])
        let every: [BitwardenCommand] = [.version, .status, .unlock, .lock, .sync, .listItems, .getItem(id: "x")]
        for command in every {
            #expect(!command.arguments.contains { $0.contains("passwordenv") })
            #expect(!command.arguments.contains(Self.session))
        }
    }

    @Test func onlyFetchesGetTheSessionAndTheEnvironmentIsAnAllowlist() {
        let every: [BitwardenCommand] = [.version, .status, .unlock, .lock, .sync, .listItems, .getItem(id: "x")]
        for command in every {
            let environment = command.environment(appData: "/data", home: "/home", session: Self.session)
            #expect(Set(environment.keys).isSubset(of: BitwardenCommand.environmentKeys))
            #expect((environment["BW_SESSION"] != nil) == [.sync, .listItems, .getItem(id: "x")].contains(command))
            #expect(environment["BW_NOINTERACTION"] == "true" && environment["BITWARDENCLI_APPDATA_DIR"] == "/data")
        }
    }

    @Test func getItemTakesAUUIDOnlySoAQueryNeverReachesArgv() throws {
        let id = UUID()
        let command = try #require(BitwardenCommand.getItem(id.uuidString))
        #expect(command.arguments == ["get", "item", id.uuidString.lowercased()])
        #expect(BitwardenCommand.getItem("Example Mail") == nil)
        #expect(BitwardenCommand.getItem("--session") == nil)
        #expect(BitwardenCommand.getItem("") == nil)
    }

    @Test func thePasswordIsOneLineOfAtMostAKilobyte() throws {
        #expect(try BitwardenPassword.line("correct horse") == Array("correct horse\n".utf8))
        #expect(try BitwardenPassword.line(String(repeating: "a", count: 1024)).count == 1025)
        #expect(throws: BitwardenPassword.Rejected.empty) { try BitwardenPassword.line("") }
        for bad in ["a\nb", "a\rb", "a\u{0}b", "trailing\n"] {
            #expect(throws: BitwardenPassword.Rejected.lineBreak) { try BitwardenPassword.line(bad) }
        }
        #expect(throws: BitwardenPassword.Rejected.tooLong) {
            try BitwardenPassword.line(String(repeating: "a", count: 1025))
        }
    }

    // MARK: Decoder and matcher

    static let vault = Data("""
        [
          {"id":"0E9C5A3C-0D41-4F3E-9E8A-111111111111","type":1,"name":"Example Mail","favorite":true,"reprompt":0,
           "notes":"fixture-note-secret","fields":[{"name":"pin","value":"fixture-field-secret","type":1}],
           "login":{"username":"fixture.user","password":"fixture-password-one",
                    "totp":"otpauth://totp/x?secret=FIXTURESEEDAAAAA",
                    "uris":[{"uri":"https://www.mail.example.com/login"},{"uri":"mail.example.com"}],
                    "fido2Credentials":[{"keyValue":"fixture-passkey-secret"}]}},
          {"id":"0e9c5a3c-0d41-4f3e-9e8a-222222222222","type":1,"name":"Bank Of Fixture","favorite":false,
           "reprompt":1,"login":{"username":null,"password":"fixture-password-two","totp":null,"uris":null}},
          {"id":"0e9c5a3c-0d41-4f3e-9e8a-333333333333","type":1,"name":"Zeta Shop","favorite":false,
           "login":{"username":"buyer","password":"fixture-password-three","uris":[{"uri":"https://shop.example.org"}]}},
          {"id":"0e9c5a3c-0d41-4f3e-9e8a-444444444444","type":3,"name":"Fixture Card",
           "card":{"number":"4111111111111111","code":"123"}},
          {"id":"not-a-uuid","type":1,"name":"Broken","login":{"password":"fixture-password-four"}},
          {"id":"0e9c5a3c-0d41-4f3e-9e8a-555555555555","type":1,"name":"Deleted",
           "deletedDate":"2026-01-01T00:00:00.000Z","login":{"password":"fixture-password-five"}}
        ]
        """.utf8)
    static let secrets = [
        "fixture-note-secret", "fixture-field-secret", "fixture-password", "FIXTURESEED", "fixture-passkey",
        "4111111111111111"
    ]

    @Test func theDecoderKeepsMetadataOnlyAndDropsCardsBrokenAndDeletedItems() throws {
        let items = try BitwardenItemDecoder.summaries(from: Self.vault)
        #expect(items.map(\.name) == ["Example Mail", "Bank Of Fixture", "Zeta Shop"])
        #expect(items[0] == BitwardenItemSummary(
            id: "0e9c5a3c-0d41-4f3e-9e8a-111111111111", type: .login, name: "Example Mail", username: "fixture.user",
            uriHosts: ["mail.example.com"], favorite: true, hasTotp: true, reprompt: false))
        #expect(items[1].username == nil && items[1].uriHosts.isEmpty && !items[1].hasTotp && items[1].reprompt)
        let dump = String(describing: items)
        for secret in Self.secrets { #expect(!dump.contains(secret)) }
        #expect(throws: BitwardenItemDecoder.Failed.self) { try BitwardenItemDecoder.summaries(from: Data("{".utf8)) }
    }

    @Test func theMatcherFindsAllNoneOrSomeAndRanksNamePrefixesAndFavoritesFirst() throws {
        let matcher = BitwardenMatcher(items: try BitwardenItemDecoder.summaries(from: Self.vault))
        #expect(matcher.search("").map(\.name) == ["Example Mail", "Bank Of Fixture", "Zeta Shop"])
        #expect(matcher.search("nothing-like-this").isEmpty)
        #expect(matcher.search("example").map(\.name) == ["Example Mail", "Zeta Shop"])
        #expect(matcher.search("shop").map(\.name) == ["Zeta Shop"])
        #expect(matcher.search("BUY").map(\.name) == ["Zeta Shop"])
        #expect(matcher.search("zéta sh").map(\.name) == ["Zeta Shop"])
        #expect(matcher.search("mail fixture").map(\.name) == ["Example Mail"])
        #expect(matcher.search("", limit: 1).count == 1)
    }

    // MARK: Redactor, replies, status

    @Test func theRedactorRemovesTheSessionKeyItsEncodingsAndLongBase64Runs() {
        let base64 = Data(Self.session.utf8).base64EncodedString()
        let text = "failed with \(Self.session) and \(base64) and short abc and \(String(repeating: "Q", count: 40))"
        let redacted = BitwardenRedactor.redact(text, secrets: ["k3y-short"])
        #expect(!redacted.contains(Self.session) && !redacted.contains(base64) && !redacted.contains("QQQQ"))
        #expect(redacted.contains("short abc"))
        #expect(BitwardenRedactor.redact("x k3y-short y", secrets: ["k3y-short"]) == "x [redacted] y")
        #expect(BitwardenRedactor.redact(String(repeating: "ab ", count: 5000)).utf8.count == BitwardenRedactor.limit)
    }

    @Test func repliesAreParsedNarrowly() {
        #expect(BitwardenReply.session(from: Data((Self.session + "\n").utf8)) == Self.session)
        #expect(BitwardenReply.session(from: Data("Invalid master password.".utf8)) == nil)
        #expect(BitwardenReply.session(from: Data()) == nil)
        #expect(BitwardenReply.loginError(fromStatus: Data(#"{"userEmail":"x","status":"locked"}"#.utf8)) == nil)
        #expect(BitwardenReply.loginError(fromStatus: Data(#"{"status":"unauthenticated"}"#.utf8)) == .notLoggedIn)
        #expect(BitwardenReply.loginError(fromStatus: Data("garbage".utf8)) == .decodeFailed)
        #expect(BitwardenStatus.version(from: "2025.1.3\n") == "2025.1.3")
        #expect(BitwardenStatus.version(from: "error: \(Self.session)") == nil)
    }

    @Test func thePublishedStatusHasFourKeysAndNoAccountFacts() {
        let status = BitwardenStatus(state: .unlocked, bwVersion: "2025.1.3", lastError: .wrongPassword,
                                     updatedAt: Date(timeIntervalSince1970: 100))
        #expect(status.published.map(\.key) == [
            "bitwarden.status.state", "bitwarden.status.bwVersion", "bitwarden.status.lastError",
            "bitwarden.status.updatedAt"
        ])
        #expect(status.published.map(\.value) == ["unlocked", "2025.1.3", "wrongPassword", "100"])
    }

    // MARK: Call queue

    @Test func callsRunOneAtATimeInArrivalOrder() {
        var queue = BitwardenCallQueue()
        let first = queue.submit()
        let second = queue.submit()
        let third = queue.submit()
        #expect(first.startsNow && !second.startsNow && !third.startsNow)
        #expect(queue.finish(second.ticket) == nil)
        #expect(queue.finish(first.ticket) == second.ticket)
        #expect(queue.finish(second.ticket) == third.ticket)
        #expect(queue.finish(third.ticket) == nil && queue.active == nil)
    }

    @Test func aLockDropsTheLineKillsTheRunningCallAndRunsOnlyAfterItEnds() {
        var queue = BitwardenCallQueue()
        let running = queue.submit().ticket
        let waiting = queue.submit().ticket
        let plan = queue.lock()
        #expect(plan.kill == running && plan.dropped == [waiting] && !plan.startsNow)
        #expect(!queue.isCurrent(running) && queue.isCurrent(plan.lockTicket))
        let late = queue.submit().ticket
        #expect(queue.finish(running) == plan.lockTicket)
        #expect(queue.finish(plan.lockTicket) == late)

        var idle = BitwardenCallQueue()
        let now = idle.lock()
        #expect(now.startsNow && now.kill == nil && idle.active == now.lockTicket)
    }

    @Test func aWithdrawnCallLeavesTheLine() {
        var queue = BitwardenCallQueue()
        let running = queue.submit().ticket
        let gone = queue.submit().ticket
        let kept = queue.submit().ticket
        queue.withdraw(gone)
        #expect(queue.finish(running) == kept)
    }

    // MARK: PR 2: wake, fetches, one field

    @Test func wakeRelocksOnlyAnUnconfirmedLockAndChecksTheLimitsFirst() {
        var state = State()
        _ = state.handle(.start, now: Self.t0)
        _ = state.handle(.lockFinished(generation: 1, ok: false), now: Self.t0)
        _ = state.handle(.probed(generation: 1, nil), now: Self.t0)
        #expect(state.handle(.woke, now: Self.t0) == [.lockCLI(generation: 1)])
        _ = state.handle(.lockFinished(generation: 1, ok: true), now: Self.t0)
        #expect(state.handle(.woke, now: Self.t0).isEmpty)

        var open = Self.unlocked(policy: BitwardenLockPolicy(idle: .seconds(60), maxAge: .seconds(600)))
        #expect(open.handle(.woke, now: Self.t0 + .seconds(30)).isEmpty)
        let effects = open.handle(.woke, now: Self.t0 + .seconds(61))
        #expect(effects.first == .wipe && open.phase == .locked)
    }

    @Test func getTotpTakesAUUIDAndTheSessionAndLoginIsQuotedForTheShell() throws {
        let command = try #require(BitwardenCommand.getTotp("0E9C5A3C-0D41-4F3E-9E8A-111111111111"))
        #expect(command.arguments == ["get", "totp", "0e9c5a3c-0d41-4f3e-9e8a-111111111111"])
        #expect(command.environment(appData: "/d", home: "/h", session: Self.session)["BW_SESSION"] == Self.session)
        #expect(BitwardenCommand.getTotp("Example Mail") == nil)
        #expect(BitwardenCommand.loginLine(appData: "/a b/it's") == "BITWARDENCLI_APPDATA_DIR='/a b/it'\\''s' bw login")
    }

    @Test func theSecretReaderReturnsOnlyTheFieldAskedFor() {
        let item = Data("""
            {"id":"x","notes":"fixture-note-secret","login":{"username":"fixture.user",
             "password":"fixture-password-one","totp":"otpauth://totp/x?secret=FIXTURESEEDAAAAA"}}
            """.utf8)
        func read(_ field: BitwardenField, _ data: Data) -> BitwardenSecretReader.Reading {
            BitwardenSecretReader.read(field, from: data, repromptConfirmed: false)
        }
        #expect(read(.password, item) == .value("fixture-password-one"))
        #expect(read(.username, item) == .value("fixture.user"))
        #expect(read(.totp, item) == .value("otpauth://totp/x?secret=FIXTURESEEDAAAAA"))
        #expect(read(.password, Data(#"{"login":{"password":""}}"#.utf8)) == .missing)
        #expect(read(.password, Data(#"{"login":null}"#.utf8)) == .missing)
        #expect(read(.password, Data("{".utf8)) == .missing)

        var data = item
        BitwardenSecretReader.wipe(&data)
        #expect(data.isEmpty)
        #expect(BitwardenSecretReader.code(from: Data("123456\n".utf8)) == "123456")
        #expect(BitwardenSecretReader.code(from: Data("YRGQJ".utf8)) == "YRGQJ")
        #expect(BitwardenSecretReader.code(from: Data("not a code".utf8)) == nil)
    }

    // MARK: Round 1 review

    @Test func anUnlockThatMayHaveOpenedTheVaultLocksAgainButAWrongPasswordDoesNot() {
        for code in BitwardenErrorCode.allCases {
            var state = State()
            _ = state.handle(.start, now: Self.t0)
            _ = state.handle(.lockFinished(generation: 1, ok: true), now: Self.t0)
            _ = state.handle(.probed(generation: 1, nil), now: Self.t0)
            _ = state.handle(.unlockRequested, now: Self.t0)
            let effects = state.handle(.unlockFailed(generation: 1, code), now: Self.t0)
            let safe = code == .wrongPassword || code == .notLoggedIn || code == .invalidPassword
            #expect(effects.contains(.lockCLI(generation: 1)) == !safe, "\(code)")
            #expect(state.lockPending == !safe, "\(code)")
        }
    }

    @Test func repromptIsReadFailClosedFromEveryJSONShape() throws {
        func reprompt(_ raw: String) throws -> Bool? {
            let json = #"[{"id":"0e9c5a3c-0d41-4f3e-9e8a-111111111111","type":1,"name":"n","login":{},"reprompt":"#
                + raw + "}]"
            return try BitwardenItemDecoder.summaries(from: Data(json.utf8)).first?.reprompt
        }
        #expect(try reprompt("0") == false && reprompt("null") == false)
        for raw in ["1", "2", "true", #""no""#, "0.5", "{}", "[]"] { #expect(try reprompt(raw) == true, "\(raw)") }
        #expect(try reprompt("false") == false)
        let absent = #"[{"id":"0e9c5a3c-0d41-4f3e-9e8a-111111111111","type":1,"name":"n","login":{}}]"#
        #expect(try BitwardenItemDecoder.summaries(from: Data(absent.utf8)).first?.reprompt == false)
    }

    @Test(arguments: ["1", "2", "true", #""yes""#])
    func aLiveRepromptFlagHoldsTheFieldBackUntilConfirmed(_ flag: String) {
        let item = Data(#"{"reprompt":\#(flag),"login":{"password":"fixture-password-two"}}"#.utf8)
        #expect(BitwardenSecretReader.read(.password, from: item, repromptConfirmed: false) == .repromptRequired)
        #expect(BitwardenSecretReader.read(.password, from: item, repromptConfirmed: true)
            == .value("fixture-password-two"))
        let off = Data(#"{"reprompt":0,"login":{"password":"fixture-password-two"}}"#.utf8)
        #expect(BitwardenSecretReader.read(.password, from: off, repromptConfirmed: false) == .value("fixture-password-two"))
    }
}
