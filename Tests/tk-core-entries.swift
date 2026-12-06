import Foundation
import Testing

@testable import Tinycast

@MainActor
struct TinykastCommandEntryTests {
    private static let command = TinykastCommand(
        slug: "probe-run", name: "Run Probe", symbol: "bolt", switchID: "probe.main", keywords: ["probe"]
    ) { _ in }

    @Test func aCommandIsACommandRowItsOwnPaneOwns() {
        let entry = AppEntry(Self.command)

        #expect(entry.id == "command:tk-probe-run")
        #expect(entry.kind == .command)
        #expect(entry.settingsOwner == .tinykast)
        #expect(entry.keywords == ["probe"])
        #expect(entry.iconSource == .tile(symbol: "bolt", tint: SettingsTab.tinykast.tint))
    }

    @Test func aCommandRowBindsItsShortcutByEntryID() {
        let action = HotKeyAction.tinykastCommand(entryID: "command:tk-probe-run")

        #expect(AppEntry(Self.command).hotKeyAction == action)
        #expect(action.entryID == "command:tk-probe-run")
        #expect(action.defaultsKey == "hotkey.command:tk-probe-run")
    }

    @Test func aBuiltInCommandNeverReadsAsAnAddonCommand() {
        for command in CommandID.allCases {
            #expect(!TinykastCommand.owns(entryID: command.rawValue))
        }
    }

    @Test func aCommandLinkRunsItsCommandAndAsksFirst() throws {
        let url = try #require(DeepLink.url(forEntryID: "command:tk-probe-run", scheme: "tinykast"))
        let action = HotKeyAction.tinykastCommand(entryID: "command:tk-probe-run")

        #expect(url.absoluteString == "tinykast://command/tk-probe-run")
        #expect(DeepLink(url: url, scheme: "tinykast") == .entry(action, .none))
        #expect(DeepLinkConsentPolicy.requiresConsent(action))
    }

    @Test func theAddonCornerIsNoBuiltInLink() throws {
        let url = try #require(URL(string: "tinykast://addons/probe/open"))

        #expect(TinykastLink.claims(url, scheme: "tinykast"))
        #expect(DeepLink(url: url, scheme: "tinykast") == nil)
    }
}
