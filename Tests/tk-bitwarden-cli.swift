import Darwin
import Foundation
import Testing

@testable import Tinycast

/// The real `ChildProcess` against a stand-in `bw` script, plus the data folder and binary checks.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct BitwardenCLITests {
    nonisolated private static let session = "U0VTU0lPTktFWWZpeHR1cmUwMTIzNDU2Nzg5YWJjZGVmZ2hpams"
    /// Variables `/bin/sh` adds by itself; everything else in a recorded environment came from us.
    private static let shellOwn: Set = ["PWD", "SHLVL", "_", "OLDPWD"]

    /// A fake `bw` in its own folder: it records argv, environment and stdin, and answers by `mode`.
    private struct FakeCLI {
        let scratch: ScratchDirectory
        let cli: BitwardenCLI

        init(_ label: String, mode: String = "") throws {
            scratch = try ScratchDirectory("bitwarden-\(label)")
            let dir = scratch.url
            let script = dir.appending(path: "bw")
            try """
                #!/bin/sh
                d='\(dir.path(percentEncoded: false))'
                mode=$(/bin/cat "$d/mode")
                printf '%s\\n' "$*" >> "$d/argv.log"
                /usr/bin/env > "$d/env-$1.log"
                case "$1" in
                unlock)
                    [ "$mode" = early ] && { echo "early exit" >&2; exit 2; }
                    [ "$mode" = logged-out ] && { echo "You are not logged in." >&2; exit 1; }
                    /bin/cat > "$d/stdin.bin"
                    [ "$(/bin/cat "$d/stdin.bin")" = "right-password" ] && { printf '\(BitwardenCLITests.session)'; exit 0; }
                    echo "Invalid master password." >&2; exit 1 ;;
                sync)
                    [ "$mode" = leak ] && { echo "failed for $BW_SESSION" >&2; exit 1; }
                    echo $$ > "$d/sync.pid"
                    echo go > "$d/started"
                    exec /bin/sleep 30 ;;
                lock) echo "Your vault is locked." ;;
                get) printf '{"login":{"username":"fixture.user","password":"fixture-password-one"}}' ;;
                esac
                """.write(to: script, atomically: true, encoding: .utf8)
            try mode.write(to: dir.appending(path: "mode"), atomically: true, encoding: .utf8)
            chmod(script.path, 0o755)
            cli = BitwardenCLI(
                binary: BitwardenBinary(executable: script, leadingArguments: []),
                appData: dir.appending(path: "appdata").path(percentEncoded: false), home: dir.path(percentEncoded: false),
                grace: .milliseconds(200))
        }

        func text(_ name: String) -> String {
            (try? String(contentsOf: scratch.url.appending(path: name), encoding: .utf8)) ?? ""
        }

        func environment(_ command: String) -> [String: String] {
            var result: [String: String] = [:]
            for line in text("env-\(command).log").split(separator: "\n") {
                let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 2 { result[parts[0]] = parts[1] }
            }
            return result
        }
    }

    /// Returns once the script has written to the FIFO at `path`.
    private static func reach(_ path: String) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let fd = open(path, O_RDONLY)
                var byte: UInt8 = 0
                _ = read(fd, &byte, 1)
                close(fd)
                continuation.resume()
            }
        }
    }

    @Test func unlockWritesExactlyThePasswordLineToStandardInputAndNothingElseAnywhere() async throws {
        let fake = try FakeCLI("unlock")
        let line = BitwardenPasswordLine(try BitwardenPassword.line("right-password"))

        let data = try await fake.cli.run(.unlock, session: nil, input: line)

        #expect(String(decoding: data, as: UTF8.self) == Self.session)
        #expect(try Data(contentsOf: fake.scratch.url.appending(path: "stdin.bin")) == Data("right-password\n".utf8))
        #expect(fake.text("argv.log") == "unlock --raw --nointeraction --passwordfile /dev/fd/0\n")
        let environment = fake.environment("unlock")
        #expect(Set(environment.keys).subtracting(Self.shellOwn).isSubset(of: BitwardenCommand.environmentKeys))
        #expect(environment["BW_SESSION"] == nil)
        #expect(!environment.values.contains { $0.contains("right-password") })
    }

    @Test func aWrongPasswordALoggedOutVaultAndAnEarlyExitAreOrdinaryErrors() async throws {
        let wrong = try FakeCLI("wrong")
        await #expect(throws: BitwardenFailure(code: .wrongPassword, detail: "Invalid master password.\n")) {
            try await wrong.cli.run(.unlock, session: nil, input: BitwardenPasswordLine(Array("nope\n".utf8)))
        }
        let loggedOut = try FakeCLI("logged-out", mode: "logged-out")
        await #expect(throws: BitwardenFailure(code: .notLoggedIn, detail: "You are not logged in.\n")) {
            try await loggedOut.cli.run(.unlock, session: nil, input: BitwardenPasswordLine(Array("x\n".utf8)))
        }
        let early = try FakeCLI("early", mode: "early")
        await #expect(throws: BitwardenFailure(code: .cliFailed, detail: "early exit\n")) {
            try await early.cli.run(.unlock, session: nil, input: BitwardenPasswordLine(Array("x\n".utf8)))
        }
        await #expect(throws: BitwardenFailure(code: .invalidPassword)) {
            try await early.cli.run(.unlock, session: nil, input: nil)
        }
    }

    @Test func theSessionKeyIsRedactedFromStandardError() async throws {
        let fake = try FakeCLI("leak", mode: "leak")
        do {
            _ = try await fake.cli.run(.sync, session: "fixture-short-key", input: nil)
            Issue.record("sync should fail")
        } catch let failure as BitwardenFailure {
            #expect(failure.detail == "failed for [redacted]\n")
        }
        #expect(fake.environment("sync")["BW_SESSION"] == "fixture-short-key")
    }

    @Test func aLockKillsAHangingSyncAndRunsWithoutASessionOnlyAfterTheReap() async throws {
        let fake = try FakeCLI("hang")
        let started = fake.scratch.url.appending(path: "started").path(percentEncoded: false)
        try #require(mkfifo(started, 0o600) == 0)
        let runner = BitwardenCallRunner()
        let cli = fake.cli
        let sync = runner.enqueue { _ = try await cli.run(.sync, session: Self.session, input: nil) }
        let queued = runner.enqueue { _ = try await cli.run(.status, session: nil, input: nil) }
        await Self.reach(started)
        let pid = try #require(pid_t(fake.text("sync.pid").trimmingCharacters(in: .whitespacesAndNewlines)))

        try await runner.lock { _ = try await cli.run(.lock, session: nil, input: nil) }.value

        await #expect(throws: CancellationError.self) { try await sync.value }
        await #expect(throws: CancellationError.self) { try await queued.value }
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(fake.text("argv.log") == "sync\nlock\n")
        #expect(fake.environment("lock")["BW_SESSION"] == nil)
        #expect(runner.isIdle)
    }

    // MARK: Data folder

    @Test func theDataFolderIsPrivateExcludedFromBackupAndPerChannel() throws {
        let scratch = try ScratchDirectory("bitwarden-data")
        let release = try BitwardenDataDirectory.prepare(in: scratch.url.appending(path: "app.tinykast"), owner: getuid())
        let debug = try BitwardenDataDirectory.prepare(in: scratch.url.appending(path: "app.tinykast.dev"), owner: getuid())
        #expect(release.appData != debug.appData)
        for url in [release.root, release.appData] {
            var info = stat()
            try #require(lstat(url.path(percentEncoded: false), &info) == 0)
            #expect(info.st_mode & 0o777 == 0o700)
        }
        let excluded = try release.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
        #expect(try BitwardenDataDirectory.prepare(in: scratch.url.appending(path: "app.tinykast"), owner: getuid())
            == release)
    }

    @Test func aSymlinkedAnOpenOrAForeignDataFolderIsRefused() throws {
        let scratch = try ScratchDirectory("bitwarden-refuse")
        let linked = scratch.url.appending(path: "linked")
        let elsewhere = scratch.url.appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try #require(mkdir(elsewhere.path(percentEncoded: false), 0o700) == 0)
        try FileManager.default.createSymbolicLink(at: linked.appending(path: "Bitwarden"), withDestinationURL: elsewhere)
        #expect(throws: BitwardenErrorCode.dataDirectoryUnsafe) {
            try BitwardenDataDirectory.prepare(in: linked, owner: getuid())
        }

        let open = scratch.url.appending(path: "open")
        try FileManager.default.createDirectory(at: open.appending(path: "Bitwarden"), withIntermediateDirectories: true)
        chmod(open.appending(path: "Bitwarden").path(percentEncoded: false), 0o755)
        #expect(throws: BitwardenErrorCode.dataDirectoryUnsafe) {
            try BitwardenDataDirectory.prepare(in: open, owner: getuid())
        }

        #expect(throws: BitwardenErrorCode.dataDirectoryUnsafe) {
            try BitwardenDataDirectory.prepare(in: scratch.url.appending(path: "foreign"), owner: getuid() + 1)
        }
    }

    @Test func aSecondOwnerCannotTakeTheDataFolder() throws {
        let scratch = try ScratchDirectory("bitwarden-owner")
        let first = try BitwardenOwnerLock.acquire(in: scratch.url)
        #expect(throws: BitwardenErrorCode.alreadyRunning) { try BitwardenOwnerLock.acquire(in: scratch.url) }
        first.release()
        try BitwardenOwnerLock.acquire(in: scratch.url).release()
    }

    // MARK: Binary

    private static func executable(_ url: URL, _ text: String, mode: mode_t = 0o755) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path(percentEncoded: false), mode)
    }

    private static func real(_ url: URL) -> String {
        guard let resolved = realpath(url.path(percentEncoded: false), nil) else { return "" }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    @Test func aScriptIsPinnedToItsRealPathAndItsInterpreter() throws {
        let scratch = try ScratchDirectory("bitwarden-binary")
        let bin = scratch.url.appending(path: "bin")
        let tools = scratch.url.appending(path: "tools")
        for dir in [bin, tools] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let script = bin.appending(path: "bw.js")
        try Self.executable(script, "#!/usr/bin/env -S fakenode --no-warnings -\n")
        try Self.executable(tools.appending(path: "fakenode"), "#!/bin/sh\n")
        try FileManager.default.createSymbolicLink(at: bin.appending(path: "bw"), withDestinationURL: script)

        let binary = try BitwardenBinary.resolve(
            candidates: ["/nonexistent/bw", bin.appending(path: "bw").path(percentEncoded: false)],
            owner: getuid(), searchPath: [tools.path(percentEncoded: false)])

        #expect(binary.executable.path(percentEncoded: false) == Self.real(tools.appending(path: "fakenode")))
        #expect(binary.leadingArguments == ["--no-warnings", "-", Self.real(script)])

        try Self.executable(script, "#!/bin/sh\n")
        let direct = try BitwardenBinary.resolve(candidates: [script.path(percentEncoded: false)], owner: getuid())
        #expect(direct.executable.path(percentEncoded: false) == "/bin/sh" && direct.leadingArguments == [Self.real(script)])
    }

    @Test func aWritableBinaryOrFolderIsRefusedAndAMissingOneSaysSo() throws {
        let scratch = try ScratchDirectory("bitwarden-unsafe")
        let bin = scratch.url.appending(path: "bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appending(path: "bw")
        let path = script.path(percentEncoded: false)
        try Self.executable(script, "#!/bin/sh\n", mode: 0o775)
        #expect(throws: BitwardenErrorCode.binaryUnsafe) { try BitwardenBinary.resolve(candidates: [path], owner: getuid()) }

        chmod(path, 0o755)
        chmod(bin.path(percentEncoded: false), 0o777)
        #expect(throws: BitwardenErrorCode.binaryUnsafe) { try BitwardenBinary.resolve(candidates: [path], owner: getuid()) }

        chmod(bin.path(percentEncoded: false), 0o755)
        #expect(throws: BitwardenErrorCode.binaryUnsafe) { try BitwardenBinary.resolve(candidates: [path], owner: getuid() + 1) }
        #expect(throws: BitwardenErrorCode.binaryMissing) {
            try BitwardenBinary.resolve(candidates: [bin.appending(path: "absent").path(percentEncoded: false)], owner: getuid())
        }
    }

    @Test func aGroupWritableFolderPassesOnlyForATrustedGroupAndNeverWhenWorldWritable() throws {
        let scratch = try ScratchDirectory("bitwarden-group")
        let bin = scratch.url.appending(path: "bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appending(path: "bw")
        let path = script.path(percentEncoded: false)
        try Self.executable(script, "#!/bin/sh\n")
        var info = stat()
        try #require(lstat(bin.path(percentEncoded: false), &info) == 0)
        let group = info.st_gid

        chmod(bin.path(percentEncoded: false), 0o775)
        #expect(throws: BitwardenErrorCode.binaryUnsafe) {
            try BitwardenBinary.resolve(candidates: [path], owner: getuid(), folderGroups: [])
        }
        #expect(try BitwardenBinary.resolve(candidates: [path], owner: getuid(), folderGroups: [group])
            .leadingArguments == [Self.real(script)])

        chmod(path, 0o775)
        #expect(throws: BitwardenErrorCode.binaryUnsafe) {
            try BitwardenBinary.resolve(candidates: [path], owner: getuid(), folderGroups: [group])
        }
        chmod(path, 0o755)
        chmod(bin.path(percentEncoded: false), 0o777)
        #expect(throws: BitwardenErrorCode.binaryUnsafe) {
            try BitwardenBinary.resolve(candidates: [path], owner: getuid(), folderGroups: [group])
        }
        #expect(BitwardenBinary.trustedFolderGroups().contains(0))
    }

    @Test func envAssignmentsAndOptionsOtherThanSplitAreRefused() throws {
        let scratch = try ScratchDirectory("bitwarden-env")
        let tools = scratch.url.appending(path: "tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        try Self.executable(tools.appending(path: "fakenode"), "#!/bin/sh\n")
        try Self.executable(tools.appending(path: "FOO=bar"), "#!/bin/sh\n")
        try Self.executable(tools.appending(path: "-i"), "#!/bin/sh\n")
        let script = scratch.url.appending(path: "bw")
        for line in ["#!/usr/bin/env FOO=bar fakenode", "#!/usr/bin/env -i fakenode", "#!/usr/bin/env -u X fakenode",
                     "#!/usr/bin/env", "#!/usr/bin/env -S", "#!/usr/bin/env -- -S fakenode",
                     "#!/usr/bin/env -S -S fakenode"] {
            try Self.executable(script, line + "\n")
            #expect(throws: BitwardenErrorCode.binaryUnsafe, "\(line)") {
                try BitwardenBinary.resolve(candidates: [script.path(percentEncoded: false)], owner: getuid(),
                                            searchPath: [tools.path(percentEncoded: false)])
            }
        }
    }

    @Test func aLinkInAWritableFolderIsRefusedEvenWhenItsTargetIsTrusted() throws {
        let scratch = try ScratchDirectory("bitwarden-link")
        let open = scratch.url.appending(path: "open")
        try FileManager.default.createDirectory(at: open, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: open.appending(path: "bw"), withDestinationURL: URL(filePath: "/bin/sh"))
        chmod(open.path(percentEncoded: false), 0o777)
        #expect(throws: BitwardenErrorCode.binaryUnsafe) {
            try BitwardenBinary.resolve(candidates: [open.appending(path: "bw").path(percentEncoded: false)], owner: getuid())
        }
    }

    @Test func thePasswordIsWipedOnceItIsInThePipeAndAnEmptyLineNeverSpawns() async throws {
        let fake = try FakeCLI("wipe")
        let line = BitwardenPasswordLine(try BitwardenPassword.line("right-password"))
        _ = try await fake.cli.run(.unlock, session: nil, input: line)
        #expect(try line.withBytes { $0 }.isEmpty)

        let wiped = BitwardenPasswordLine([])
        await #expect(throws: BitwardenFailure(code: .invalidPassword)) {
            try await fake.cli.run(.unlock, session: nil, input: wiped)
        }
        #expect(fake.text("argv.log") == "unlock --raw --nointeraction --passwordfile /dev/fd/0\n")
    }

    @Test func fetchesPutOnlyTheUUIDInArgvAndTheSessionInTheEnvironment() async throws {
        let fake = try FakeCLI("get")
        let id = "0E9C5A3C-0D41-4F3E-9E8A-111111111111"
        let item = try #require(BitwardenCommand.getItem(id))
        let data = try await fake.cli.run(item, session: Self.session, input: nil)
        #expect(BitwardenSecretReader.read(.password, from: data, repromptConfirmed: false)
            == .value("fixture-password-one"))
        _ = try await fake.cli.run(try #require(BitwardenCommand.getTotp(id)), session: Self.session, input: nil)

        let lower = id.lowercased()
        #expect(fake.text("argv.log") == "get item \(lower)\nget totp \(lower)\n")
        #expect(fake.environment("get")["BW_SESSION"] == Self.session)
        let appData = fake.scratch.url.appending(path: "appdata")
        let files = FileManager.default.enumerator(at: appData, includingPropertiesForKeys: nil)?.allObjects ?? []
        #expect(files.isEmpty)
        #expect(!fake.text("argv.log").contains("fixture") && !fake.text("argv.log").contains(Self.session))
    }
}
