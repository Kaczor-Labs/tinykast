# Tinykast

A fork of [Tinycast](https://github.com/abue-ammar/tinycast), the native macOS launcher, for people
who want their own compiled-in add-ons on top of it. An add-on is a folder of Swift that declares
switches, launcher commands and settings rows; the host lists them in Settings, binds their
shortcuts and links, and runs their code only while a switch is on.

**Status:** experimental.

## Install and run

Needs macOS 26 or later, Xcode 27, and `brew install xcodegen swiftlint node`.

```sh
xcodegen generate
xcodebuild -project Tinycast.xcodeproj -scheme Tinycast -configuration Debug \
    -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- build
open "build/DerivedData/Build/Products/Debug/Tinykast Dev.app"
```

`CODE_SIGN_IDENTITY=-` signs ad hoc. To keep the Accessibility grant across rebuilds, create the
stable identity from [docs/signing.md](../docs/signing.md) and drop the override.

Tinykast installs beside Tinycast and shares nothing with it:

| Build   | App                | Bundle identifier  | Link scheme       |
| ------- | ------------------ | ------------------ | ----------------- |
| Release | `Tinykast.app`     | `app.tinykast`     | `tinykast://`     |
| Debug   | `Tinykast Dev.app` | `app.tinykast.dev` | `tinykast-dev://` |

Preferences, Application Support, caches and Keychain items are keyed by the bundle identifier. A
build with this identifier belongs to no upstream release channel, so it never updates itself from
upstream's releases.

## Add-ons

Every switch is off until you turn it on in Settings › Tinykast.

| Switch                 | What it does                                                                                                                                                |
| ---------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Output device priority | Keeps a ranked list of outputs and switches to the highest connected one when a device connects or disconnects. A device you pick by hand stays until then. |
| Microphone priority    | The same for microphones, on a list of its own.                                                                                                             |
| AirPods noise control  | Adds five commands for connected AirPods and Beats: Cycle Noise Control, and one each for Noise Cancellation, Transparency, Adaptive Audio and Off.         |

A device the list has never seen is left alone for two seconds, then ranked first if macOS switched
to it and below the other hardware if it did not. Device priority listens to the audio system only
while one of its switches is on. Noise control watches nothing: it talks to Bluetooth only while a
command runs, asks for Bluetooth access the first time one does, and reports each switch in the HUD.

## Write an add-on

1. Create `Tinycast/Features/Tinykast/<Name>/` and declare the add-on there:

   ```swift
   enum HelloAddon: TinykastAddon {
       static let title = "Hello"
       static let switches = [TinykastSwitch(id: "hello.enabled", title: "Hello")]
       static let commands = [
           TinykastCommand(slug: "say-hello", name: "Say Hello", symbol: "hand.wave", switchID: "hello.enabled") {
               $0.feedback.message("Hello", .success)
           }
       ]
   }
   ```

2. Add `HelloAddon.self` to `TinykastRegistry.addons`, then run `xcodegen generate`.

What the host does with each part:

| Part                  | Behaviour                                                                                                                                                   |
| --------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `TinykastSwitch`      | A toggle in Settings › Tinykast, stored under its `id` in the `<bundle id>.tinykast` preferences domain. Enabled means on, with every dependency enabled.     |
| `TinykastCommand`     | A launcher row, a recordable shortcut and the link `tinykast://command/tk-<slug>`, all live only while its switch is enabled.                                  |
| `TinykastSettingsRow` | A view shown under its switch while that switch is enabled.                                                                                                   |
| `makeModule`          | Built and started when the add-on's first switch turns on; stopped when the last turns off, and when the app quits.                                           |
| `TinykastContext`     | The add-on's only door to the app: `feedback` (HUD message, HUD progress, confirm, failure report), `preferences`, `setUnavailable`, `handleLinks`, `isEnabled`, `now`. |

`preferences` stores what an add-on keeps beyond its switches, in the same preferences domain, and
carries a Settings row's edit to the running module. A command marked with `setUnavailable` leaves the launcher and keeps its shortcut. A link under
`tinykast://addons/…` is offered to each running module's `handleLinks` handler. The Settings tab
is hidden while the registry is empty. A shortcut or link that runs a command whose switch is off
shows “… is off” in the HUD.

User-facing text an add-on owns goes in `Tinycast/Features/Tinykast/Tinykast.xcstrings`, as
`String(localized: "…", table: "Tinykast")`, translated into the eight languages upstream ships.

## Map

| Path                                      | Holds                                                                    |
| ----------------------------------------- | ------------------------------------------------------------------------ |
| `Tinycast/Features/Tinykast/Core/`        | the add-on host: `Model/`, `Service/`, `Settings/`                       |
| `Tinycast/Features/Tinykast/<Name>/`      | one add-on                                                               |
| `Tinycast/Features/Tinykast/TinykastRegistry.swift` | the list of compiled-in add-ons                                |
| `Tests/tk-*.swift`                        | the fork's Swift Testing suites, part of the `TinycastTests` target      |
| `tinykast/upstream-hooks.txt`             | the upstream files the fork is allowed to edit                           |
| `tinykast/check-hygiene.sh`               | the privacy and isolation check                                          |
| `tinykast/sync-upstream.sh`               | the daily upstream merge                                                 |
| `tinykast/sync-upstream-test.sh`          | that script's test, against throwaway repositories and a recording `gh`  |
| `tinykast/run-tests.sh`                   | the build and the whole suite                                            |
| `.github/workflows/tinykast-ci.yml`       | CI for `custom`                                                          |
| `.github/workflows/sync-upstream.yml`     | the schedule for the sync                                                |

## Develop and test

```sh
tinykast/run-tests.sh                                              # build, then every suite
tinykast/run-tests.sh -only-testing:TinycastTests/TinykastHostTests  # one suite
./Scripts/lint.sh
tinykast/check-hygiene.sh
tinykast/sync-upstream-test.sh
```

Upstream's rules for code, tests and docs apply unchanged: [AGENTS.md](../AGENTS.md) and
[docs/](../docs/README.md).

### Hygiene

`tinykast/check-hygiene.sh` compares the checkout with upstream's `main` and fails when:

- a changed file is outside the fork's folders and not listed in `tinykast/upstream-hooks.txt`;
- a `Model/` file of the fork imports AppKit, SwiftUI or Cocoa;
- an upstream workflow is not gated on `github.repository == 'abue-ammar/tinycast'`;
- `project.yml` no longer names the `app.tinykast` bundle identifier;
- a line the fork adds holds a home path, a tailnet name, a private network address, an access
  token, a private key or an email address.

It reports the file and line and never prints the match. Set `TINYKAST_UPSTREAM_REF=upstream/main`
to use an upstream you already fetched. The optional `TINYKAST_DENYLIST` variable, a repository
secret in CI, is an extended regular expression of names that must never appear.

### CI

`tinykast-ci.yml` runs the hygiene check and the sync script's test on every push and pull request
to `custom`. Its `mac` job
(project generation, lint, build and tests on `xcode-27`) runs when the repository is public or the
workflow is started by hand, so a private repository spends no macOS minutes on pushes. Upstream's
own workflows are gated to upstream's repository and never run here.

### Upstream sync

`sync-upstream.yml` runs `tinykast/sync-upstream.sh` every day and on demand:

1. `main` is fast-forwarded to upstream's `main`.
2. Upstream's `main` is merged into `sync/upstream-main`, cut from `custom`, and a pull request
   against `custom` is opened or updated, with auto-merge requested.
3. On a merge conflict, or a refused push, the open issue “Upstream sync needs a hand” gets the
   details instead, once per upstream commit.

`GITHUB_TOKEN` cannot push a change to `.github/workflows/`. For syncs that carry upstream's
workflow edits, set the `TINYKAST_SYNC_TOKEN` secret to a token with the `workflow` scope.
Auto-merge needs “Allow auto-merge” in the repository settings; without it the pull request waits.

## Links

- Upstream: <https://github.com/abue-ammar/tinycast>
- Issues: <https://github.com/Kaczor-Labs/tinykast/issues>

## License

[AGPL-3.0](../LICENSE), the same as Tinycast. [NOTICE.md](../NOTICE.md) credits upstream and the
GPL-3.0-or-later code the add-ons adapt.
