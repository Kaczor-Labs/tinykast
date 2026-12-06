// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint faada18d's music launch blocker: asking the replacement player to play.

import AppKit
import CoreServices

/// A launch as the module judges it; `quit` answers whether the app took the request.
struct MusicBlockLaunch {
    let bundleID: String
    let processID: pid_t
    let quit: @MainActor () -> Bool
}

/// The system side of the block, injected so a suite can fake it.
struct MusicBlockSystem {
    var uptime: @MainActor () -> TimeInterval
    var gestureAge: @MainActor () -> TimeInterval
    var isMusicRunning: @MainActor () -> Bool
    var processID: @MainActor (String) -> pid_t?
    var play: @MainActor (LastPlayer, pid_t) async -> LastPlayer.Outcome
    /// Starts watching launches and player announcements; releasing the token stops it.
    var watch:
        @MainActor (
            _ launched: @escaping @MainActor (MusicBlockLaunch) -> Void,
            _ heard: @escaping @MainActor (_ announcement: String, _ state: String?) -> Void
        ) -> AnyObject
}

extension MusicBlockSystem {
    static let live = MusicBlockSystem(
        uptime: { ProcessInfo.processInfo.systemUptime },
        gestureAge: {
            // Modifier keys are left out because holding fn may be how the media key was sent.
            let gestures: [CGEventType] = [
                .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .keyDown,
            ]
            return gestures.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min()
                ?? .infinity
        },
        isMusicRunning: {
            MusicLaunchPolicy.blockedBundleIDs.contains {
                !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
            }
        },
        processID: { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.processIdentifier },
        play: { await sendPlay($0, to: $1) },
        watch: { launched, heard in Watch(launched: launched, heard: heard) })

    @MainActor
    private final class Watch {
        private var tokens: [NotificationToken] = []

        init(
            launched: @escaping @MainActor (MusicBlockLaunch) -> Void,
            heard: @escaping @MainActor (String, String?) -> Void
        ) {
            let workspace = NSWorkspace.shared.notificationCenter
            // Will-launch usually wins before a window shows; did-launch catches one that slipped past.
            let launches = [NSWorkspace.willLaunchApplicationNotification, NSWorkspace.didLaunchApplicationNotification]
            tokens = launches.map { name in
                NotificationToken(workspace.addObserver(forName: name, object: nil, queue: .main) { note in
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                        let bundleID = app.bundleIdentifier
                    else { return }
                    let processID = app.processIdentifier
                    MainActor.assumeIsolated {
                        launched(MusicBlockLaunch(bundleID: bundleID, processID: processID) {
                            let running = NSRunningApplication(processIdentifier: processID)
                            return running.map { $0.forceTerminate() || $0.terminate() } ?? false
                        })
                    }
                }, center: workspace)
            }
            let distributed = DistributedNotificationCenter.default()
            tokens += LastPlayer.known.map { player in
                NotificationToken(distributed.addObserver(
                    forName: Notification.Name(player.announcement), object: nil, queue: .main
                ) { note in
                    let state = note.userInfo?["Player State"] as? String
                    MainActor.assumeIsolated { heard(player.announcement, state) }
                }, center: distributed)
            }
        }
    }

    /// Waits on consent as long as the user takes, then sends to that pid, so a quit player stays quit.
    @concurrent nonisolated private static func sendPlay(
        _ player: LastPlayer, to processID: pid_t
    ) async -> LastPlayer.Outcome {
        guard let playEvent = player.playEvent else { return .failed }
        let code = { (text: Substring) in text.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        let target = NSAppleEventDescriptor(processIdentifier: processID)
        let consent = Int(AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true))
        guard consent == Int(noErr) else { return LastPlayer.outcome(status: consent) }
        let event = NSAppleEventDescriptor(
            eventClass: code(playEvent.prefix(4)), eventID: code(playEvent.suffix(4)), targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        do {
            let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 2)
            return LastPlayer.outcome(status: Int(reply.paramDescriptor(forKeyword: code("errn"))?.int32Value ?? 0))
        } catch {
            return LastPlayer.outcome(status: (error as NSError).code)
        }
    }
}
