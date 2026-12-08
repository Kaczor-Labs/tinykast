<h1 align="center">
  <img src="docs/images/icon.png" alt="Tinykast app icon" width="128" height="128"><br>
  Tinykast
</h1>

<p align="center">
  A native macOS launcher with compiled-in add-ons, each behind its own switch.
</p>

<p align="center">
  <a href="#add-ons"><strong>Add-ons</strong></a> ·
  <a href="#install-and-run"><strong>Install</strong></a> ·
  <a href="tinykast/README.md"><strong>Manual</strong></a> ·
  <a href="https://github.com/Kaczor-Labs/tinykast/issues"><strong>Issues</strong></a>
</p>

<p align="center">
  <a href="https://github.com/Kaczor-Labs/tinykast/actions/workflows/tinykast-ci.yml"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/github/ci/Kaczor-Labs/tinykast.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;workflow=tinykast-ci.yml&amp;branch=custom&amp;label=CI&amp;logo=lu:Hammer&amp;valueColor=4ADE80" /><img alt="Tinykast CI status" src="https://shieldcn.dev/github/ci/Kaczor-Labs/tinykast.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;workflow=tinykast-ci.yml&amp;branch=custom&amp;label=CI&amp;logo=lu:Hammer&amp;valueColor=16A34A" /></picture></a>
  <picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/MACOS-26%2B.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;logo=apple" /><img alt="macOS 26 or later" src="https://shieldcn.dev/badge/MACOS-26%2B.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;logo=apple" /></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/SWIFT-6.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;logo=swift&amp;valueColor=FB923C" /><img alt="Swift 6" src="https://shieldcn.dev/badge/SWIFT-6.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;logo=swift&amp;valueColor=EA580C" /></picture>
  <a href="LICENSE"><picture><source media="(prefers-color-scheme: dark)" srcset="https://shieldcn.dev/badge/LICENSE-AGPL--3.0.svg?variant=ghost&amp;font=geist-mono&amp;mode=dark&amp;logo=lu:Scale" /><img alt="License: AGPL-3.0" src="https://shieldcn.dev/badge/LICENSE-AGPL--3.0.svg?variant=ghost&amp;font=geist-mono&amp;mode=light&amp;logo=lu:Scale" /></picture></a>
</p>

Tinykast is a fork of [Tinycast](https://github.com/abue-ammar/tinycast), the fast native macOS
launcher, for people who want their own add-ons compiled into it. Every add-on sits behind its own
switch, every switch starts off, and an add-on that is off runs no background work. It installs
beside Tinycast as `Tinykast.app` (`app.tinykast`) and shares nothing with it.

**Status:** active personal fork, built from source.

## Add-ons

Each row is a family of switches in Settings › Tinykast. The switches, commands, shortcuts and
permissions of each are in the [manual](tinykast/README.md#add-ons).

| Family               | What it does                                                                                                  |
| -------------------- | ------------------------------------------------------------------------------------------------------------- |
| Keyboard and windows | ⌘M hides the app, F3 shows the desktop, ⌘Q asks twice, F4 and F5 mute microphones, the green button maximizes, a three-finger tap is a middle click, media keys stop opening Apple Music, and commands toggle or set the keyboard backlight. |
| Audio                | Switches to the highest-ranked connected output and microphone, and sets AirPods and Beats noise control from the launcher. |
| Finder and clipboard | ⌘X then ⌘V moves files, ⌘V saves a copied image as a file, and commands copy paths, paste plain text, generate a password and AirDrop the selection. |
| [Downloads](tinykast/README.md#downloads) | Downloads video, audio and transcripts, saves webpages as Markdown, distills links into notes, runs torrents, and can split aria2c across Wi-Fi and a plugged-in iPhone. |
| [Capture](tinykast/README.md#capture) | Screenshots with an annotation editor, scrolling capture, pinned screenshots, screen recording to video or GIF, text and QR reading, and a color picker. |
| [Spotify](tinykast/README.md#spotify) | Plays Spotify with Spotify's own Soloist player and searches it from the launcher, through the [spotify-engine](https://github.com/Kaczor-Labs/spotify-engine) helper. |
| [Editor](tinykast/README.md#editor) | Opens Markdown and text files in their own windows, keeps a notes folder, and previews Markdown in Finder with Quick Look. |
| [Tailnet](tinykast/README.md#tailnet) | Sends files to your other Tailscale devices with Taildrop, from a keyboard-first device picker. |

## Install and run

Needs macOS 26 or later, Xcode 27, and [Homebrew](https://brew.sh) for the build tools.

```sh
brew install xcodegen swiftlint node
git clone https://github.com/Kaczor-Labs/tinykast.git
cd tinykast
xcodegen generate
xcodebuild -project Tinycast.xcodeproj -scheme Tinycast -configuration Release \
    -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- build
ditto build/DerivedData/Build/Products/Release/Tinykast.app /Applications/Tinykast.app
open /Applications/Tinykast.app
```

`CODE_SIGN_IDENTITY=-` signs ad hoc, so macOS asks for the Accessibility grant again after each
rebuild. To keep the grant, create the stable identity from [docs/signing.md](docs/signing.md) and
drop the override. The Spotify add-on also needs its helper put into the built app:
[Bundle the Spotify helper](tinykast/README.md#bundle-the-spotify-helper).

## Use

1. Open Settings › Tinykast and turn on the switches you want. A switch that needs Accessibility
   offers the permission there.
2. Run an add-on's command from the launcher by name, for example `Generate Password`.
3. Give a command a shortcut in Settings, or run it from a link:

   ```sh
   open "tinykast://command/tk-<slug>"
   ```

The [manual](tinykast/README.md) lists every switch, command, key and link, and says how to
[write an add-on](tinykast/README.md#write-an-add-on). The launcher's own features are Tinycast's,
described in [docs/features/](docs/features/).

## Map of the repo

| Path                                 | Holds                                                           |
| ------------------------------------ | --------------------------------------------------------------- |
| `Tinycast/`                          | the app: upstream's code, with the fork's add-ons in one folder |
| `Tinycast/Features/Tinykast/`        | the add-on host in `Core/`, each add-on in a sibling folder     |
| `Tinycast/Features/Tinykast/TinykastRegistry.swift` | the list of compiled-in add-ons                  |
| `tinykast/`                          | the fork's manual and its scripts: tests, hygiene, upstream sync |
| `tinykast/upstream-hooks.txt`        | the upstream files the fork is allowed to edit                  |
| `tinykast/upstream-dropped.txt`      | the upstream files the fork deletes                             |
| `Tests/tk-*.swift`                   | the fork's Swift Testing suites                                 |
| `Tests/TinycastTests/`               | upstream's suites                                               |
| `Scripts/`                           | upstream's scripts: lint, formatting, packaging, data generators |
| `docs/`                              | upstream's architecture, standards and feature docs             |
| `project.yml`                        | the XcodeGen source of `Tinycast.xcodeproj`                     |
| `.github/workflows/tinykast-ci.yml`  | CI for `custom`                                                 |

## Develop and test

Work goes on a branch cut from `custom`. `main` mirrors upstream and takes no commits.

```sh
xcodegen generate              # after editing project.yml or adding a file
./Scripts/lint.sh              # SwiftLint, the Model/ purity check, the string checks
tinykast/check-hygiene.sh      # nothing private, nothing outside the fork's folders
tinykast/run-tests.sh          # builds the Debug app, then runs every suite
```

[.github/workflows/tinykast-ci.yml](.github/workflows/tinykast-ci.yml) runs the same checks on every
push and pull request to `custom`, except `ClipboardTextTests` and `FormInputTests`, which need a
display or Vision OCR. The rules for code are in [AGENTS.md](AGENTS.md), and the fork's checks and
the daily upstream merge are in the [manual](tinykast/README.md#develop-and-test).

## Links

- Manual: [tinykast/README.md](tinykast/README.md)
- Issues: <https://github.com/Kaczor-Labs/tinykast/issues>
- Upstream: [abue-ammar/tinycast](https://github.com/abue-ammar/tinycast)
- Spotify helper: [Kaczor-Labs/spotify-engine](https://github.com/Kaczor-Labs/spotify-engine)
- Related: [Kaczor-Labs/omakast](https://github.com/Kaczor-Labs/omakast), a launcher for Omarchy

## License

[AGPL-3.0](LICENSE), the same as Tinycast. [NOTICE.md](NOTICE.md) records that Tinykast is a
modified Tinycast and credits the third-party work it carries, including Vorssaint, whose
GPL-3.0-or-later code several add-ons adapt.
