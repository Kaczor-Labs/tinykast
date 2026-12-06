import AppKit
import Darwin

extension BitwardenSystem {
    static func live(applicationSupport: URL = AppPaths.applicationSupport()) -> BitwardenSystem {
        BitwardenSystem(
            prepare: {
                do throws(BitwardenErrorCode) {
                    let folder = try BitwardenDataDirectory.prepare(in: applicationSupport, owner: getuid())
                    let binary = try BitwardenBinary.resolve(owner: getuid())
                    let owner = try BitwardenOwnerLock.acquire(in: folder.root)
                    let cli = BitwardenCLI(
                        binary: binary, appData: folder.appData.path(percentEncoded: false),
                        home: FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false))
                    return .success(BitwardenSetup(backend: cli, appData: folder.appData, release: owner.release))
                } catch {
                    return .failure(error)
                }
            },
            now: { ContinuousClock.now },
            sleep: { try await Task.sleep(until: $0, clock: .continuous) },
            pasteboard: { NSPasteboard.general },
            notificationCenters: {
                BitwardenLockMonitor.Centers(
                    workspace: NSWorkspace.shared.notificationCenter, distributed: DistributedNotificationCenter.default())
            })
    }
}
