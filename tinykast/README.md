# Tinykast

A fork of [Tinycast](https://github.com/abue-ammar/tinycast), the native macOS launcher, for people
who want their own compiled-in add-ons on top of it. An add-on is a folder of Swift that declares
switches, launcher commands and settings rows; the host lists them in Settings, binds their
shortcuts and links, and runs their code only while a switch is on.

**Status:** experimental. Every add-on's switch ships off.

## Add-ons

Each is a switch in Settings › Tinykast. Those that read keys or clicks need the Accessibility
permission, because they go through one shared event tap. The tap, its observers and every listener
are installed when the first such switch turns on and removed when the last turns off, so an app with
every switch off runs no timer, no tap and no audio listener. The [Capture](#capture) switches need
Screen Recording instead. Every switch starts off.

| Switch                                 | What it does                                                                                          |
| -------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| Hide with ⌘M                           | ⌘M hides the front app instead of minimizing its window.                                               |
| Show Desktop with F3                   | F3 shows the desktop; a second press brings the windows back.                                          |
| Quit Protection                        | ⌘Q quits only when held or pressed twice. Finder and ⌘W are left alone.                                |
| Keyboard backlight                     | Toggle Keyboard Backlight turns it off and back to where it was; Set Keyboard Backlight takes 0 to 100. |
| Mute microphones with F4 and F5        | F4, F5 and the Dictation key mute every input: its mute switch and its volume. Also two commands.      |
| Stop Apple Music opening on media keys | Quits Apple Music when a media key, not you, opened it; optionally plays Spotify instead.              |
| Trackpad middle click                  | A three-finger tap or press is a middle click, paused while Three Finger Drag is on.                   |
| Green button maximizes                 | The green window button fills the screen and restores; Option keeps macOS's behavior.                  |
| Output device priority                 | Keeps a ranked list of outputs and switches to the highest connected one when a device comes or goes. |
| Microphone priority                    | The same for microphones, on a list of its own.                                                       |
| AirPods noise control                  | Five commands for connected AirPods and Beats: cycle, Noise Cancellation, Transparency, Adaptive, Off. |
| Spotify player                         | Plays Spotify with Spotify's own Soloist player and searches it from the launcher. See [Spotify](#spotify). |
| Cut and paste in Finder                | ⌘X then ⌘V in Finder moves the files: Finder's own Move Item Here does it, so Undo works.               |
| Paste images as files in Finder        | ⌘V in a Finder folder saves a copied image there as a PNG file; anything else pastes as usual.         |
| Copy Path                              | Three commands copy Finder's selection as paths, shell-quoted paths or `file://` links.               |
| Paste Plain Text                       | A command pastes the clipboard's text unformatted, then puts the clipboard back.                       |
| Password generator                     | Generate Password copies a random password, marked so clipboard managers do not keep it.              |
| AirDrop Selected Files                 | A command sends the files selected in Finder with AirDrop.                                            |
| Screenshots                            | Capture an area, window or screen, then copy, save or annotate it.                                     |
| Scrolling Capture                      | Stitch a long page into one picture while it scrolls.                                                  |
| Capture Text                           | Copy the text in an area of the screen.                                                                |
| Scan QR Code                           | Copy what a QR code or barcode on the screen says.                                                     |
| Pinned Screenshots                     | Keep a screenshot floating above other windows. Needs Screenshots.                                     |
| Screen Recording                       | Record an area, window or screen as a video or a GIF, with pause, a countdown and click rings.         |
| Color Picker                           | Copy a pixel's color as hex, `rgb()`, `hsl()` or a SwiftUI `Color`.                                    |

An app that shows another computer (a virtual machine or a remote desktop) keeps ⌘M, and gets a
confirmed ⌘Q as the key itself rather than as a quit request.

The keyboard backlight commands watch nothing: they ask macOS for the level only while one runs, and
a Mac with no backlit keyboard gets a message in the HUD. The level a toggle restores is the last one
that was not zero, or 50% when there is none.

Device priority leaves a device you pick by hand alone until the next one connects or disconnects.
A device the list has never seen is left alone for two seconds, then ranked first if macOS switched
to it and below the other hardware if it did not. Noise control watches nothing: it talks to
Bluetooth only while a command runs, asks for Bluetooth access the first time one does, and reports
each switch in the HUD.

Copy Path, AirDrop Selected Files and the image paste ask Finder for its selection or folder over
Apple events, so macOS asks once for Automation access to Finder. A Paste Plain Text shortcut may be
⌘V itself: the command lets go of its shortcut while it posts its own ⌘V.

### Spotify

Needs Spotify Premium, your own Soloist API key from
[Spotify for Developers](https://developer.spotify.com/dashboard/soloist), and a build that carries
the helper (see [Bundle the Spotify helper](#bundle-the-spotify-helper)). Two programs do the work,
and neither runs while the switch is off:

| Program          | Runs                                                 | Does                                                                |
| ---------------- | ---------------------------------------------------- | ------------------------------------------------------------------- |
| Soloist          | while the switch is on                               | Plays. Tinykast talks to its WebSocket on `127.0.0.1` only.          |
| `spotify-engine` | from a search, a save or a login until 300 s of quiet | Installs and renews Soloist, searches, and starts a result playing. |

With the switch on, Tinykast asks the helper for a Soloist build, checks that Spotify signed it,
hands it the key on standard input, and starts it as the Spotify Connect device “Tinykast”. A crash
is restarted with a growing delay, five times at most. Turning the switch off, or quitting, ends
both programs and every process they started, closes the socket and leaves Now Playing.

| Command                                 | Does                                                                         |
| --------------------------------------- | ---------------------------------------------------------------------------- |
| Search Spotify                          | Asks for text, lists tracks, albums and playlists, plays the pick.           |
| Play or Pause, Next, Previous           | Control the player. The media keys and Control Center do the same.           |
| Save Current Spotify Track              | Adds the playing track to Your Library.                                      |
| Turn Spotify Volume Up, Down            | Change the player's own volume by 10.                                        |
| Show Spotify Status                     | Shows the device, the volume and the track in the HUD.                       |
| Set Up Spotify                          | Says what is missing, then logs search in with a code you confirm in a browser. |

Two links take text, so a quicklink can pass what you typed in the launcher:
`tinykast://addons/spotify/search?q=<text>` and `tinykast://addons/spotify/play?uri=<spotify URI>`.

The key is kept in the Keychain and reaches Soloist on standard input, never as an argument. Search
uses a login of its own, which the helper keeps. Tinykast changes no Spotify preference: the audio
quality is the one your account sets for the device. A Soloist build stops working 90 days after
Spotify made it; the helper installs a newer one in its last 30 days, and Tinykast warns once a day
while none is available.

### Downloads

Downloads needs no permission. It runs the tools you installed yourself (`brew install yt-dlp ffmpeg
aria2`) and ships none; a missing tool is named with its install command.

| Switch                                     | What it does                                                                                             |
| ------------------------------------------ | -------------------------------------------------------------------------------------------------------- |
| Downloads                                  | Download Video, Audio and Transcript, and Save Webpage as Markdown, each from the links on the clipboard. |
| Fast Downloads with aria2c                 | Media downloads go through aria2c, 16 connections at a time.                                              |
| Distill                                    | Add Links to Distill, then Run Distill: each link becomes a Markdown note or a transcript.                |
| Distill Timestamps                         | Transcripts made by speech-to-text carry one approximate time per chunk.                                  |
| Torrents                                   | Magnet links and `.torrent` files, from the clipboard, a file picker or opened with the app.              |
| Keep sharing until ratio 1.0               | A finished torrent keeps uploading until it gave back what it took.                                       |
| Use Wi-Fi and a plugged-in iPhone together | aria2c splits its connections across Wi-Fi and an iPhone sharing Personal Hotspot over USB.               |

- **Idle is idle.** A module exists only while a switch is on, and it starts no process until a job
  does. Each tool runs in its own process group; Cancel, a switch turned off and Quit end the whole
  group. aria2c runs only while a torrent is active and exits with the app.
- **One pill, one list.** Progress is one pill above the message HUD, with Cancel and Reveal in
  Finder. Show Downloads lists every job, with Try Again, Copy Link and Remove; Cancel Downloads ends
  everything that runs.
- **Webpages are fetched from public addresses only.** A link is refused when it names, or resolves
  to, a loopback, private or link-local address, and WebKit loads through a proxy pinned to the
  addresses that passed. The page's own scripts never run, and reading the article stops at the
  60-second limit or Cancel. A PDF link is read with PDFKit. A link to a `.torrent` file is fetched
  the same way.
- **Distill** saves transcripts in `Distill` inside the download folder, and everything as a note in
  the Markdown folder when one is chosen. YouTube captions are tried before speech-to-text, which
  uses the Dictation model and always yields to your own dictation. “Turn files in the Markdown
  folder into notes” converts a PDF, web page, audio or video file added there and moves the
  original to the Trash, never a file that was already there.
- **Torrents** takes the default-app role for magnet links and `.torrent` files while its switch is
  on and gives it back when it goes off. A torrent opened from outside asks before it starts. Web
  seeds and web sources a torrent or magnet link names are dropped: aria2c would fetch them itself,
  outside the address guard. Each torrent downloads into its own `Torrent <info hash start>` folder,
  because aria2c would otherwise write into a file of the same name that is already there.
- **A tracker is announced to at a public address only.** Before aria2c sees a torrent or a magnet
  link, every tracker that is not a plain `http`, `https` or `udp` address at a public host is
  dropped, on any port: loopback, private, carrier-grade NAT and link-local addresses, local names,
  and addresses with credentials. The torrent keeps its info hash. aria2c then makes every HTTP
  connection through a loopback proxy that resolves the name itself and connects only to a public
  address, so a tracker that redirects to a private address, or whose name starts resolving to
  one, is refused as well. A UDP tracker is checked by its written address only; its announce is a
  fixed handshake that carries nothing the torrent wrote.
- **The iPhone option changes no route and no system setting.** It only adds
  `--multiple-interface` to an aria2c the app starts anyway. Whether BitTorrent peers are split
  across both interfaces is not measured; HTTP connections are.
- **Third parties.** A single X post is read through `api.fxtwitter.com`. aria2c joins the
  BitTorrent DHT through `dht.transmissionbt.com`.

### Capture

Every capture command opens one selection surface over a frozen picture of the screen. Drag for an
area, click a window, or press Return for the whole screen. Each tool has its own switch, and the
surface, the preview and the launcher offer only the tools that are switched on.

| Key            | Does                                                                     |
| -------------- | ------------------------------------------------------------------------ |
| 1 to 6         | Switch tool: screenshot, recording, text, color, scrolling area, QR code |
| Space, held    | Move the area being dragged instead of resizing it                       |
| Shift, Option  | Keep the area square; grow it from its center                            |
| Z, scroll      | Show or hide the pixel loupe; change its zoom                            |
| Arrows         | With the loupe up, move the pointer by one pixel (Shift: ten)            |
| C              | With the loupe up, copy the color under the pointer and stay             |
| R              | Capture the last area again                                              |
| Esc            | Cancel                                                                   |

A screenshot goes to the clipboard, a file or both, and then shows a floating preview with Copy, Save,
Edit, Pin, Copy Text and Discard. Copy stays available after a copy; only a second Save is refused.
Capture Text copies recognized text and never a code; Scan QR Code copies a code's payload and runs no
text recognition. The editor draws arrows, lines, rectangles, ellipses, highlights, text, numbered
steps, and blur or pixelate areas, and crops. A pin is a floating copy of a capture: it stays in later
captures, and Close All Pins removes every pin, including one set to let clicks through. A scrolling
capture follows your own scrolling; scrolling for you needs the Accessibility permission.

A recording shows a pill at the bottom center with its clock, Pause and Stop. The pill, the countdown,
the area outline and every other capture surface are excluded from the recorded frames; a surface that
appears mid-recording joins the exclusion as soon as it is up. Click rings are drawn on screen
so that they are recorded; a recording of a single window does not show them. A microphone that is
refused or will not start costs only the narration: the recording goes on and says so.

Without Screen Recording access a capture command raises macOS's prompt once, and after that offers
System Settings in the app's own dialog; nothing is frozen and no surface opens. Pick Color still
works, through the system color sampler.

While nothing is being captured the add-on holds no timer, no stream, no event monitor and no window:
each surface is built when it is shown and released when it is dismissed. Text recognition loads on
first use, and macOS keeps its models in the app's memory afterwards.

Not included: a video editor beyond the trimmer, audio-only recording, per-app audio, pointer
smoothing, and upward or sticky-header-aware scrolling capture.

`TEST_RUNNER_TINYKAST_CAPTURE_SELFTEST=1 tinykast/run-tests.sh` also runs the pipelines on generated
pictures (text and QR reading, annotation export, GIF export, color copy on a private pasteboard,
every HUD opened and closed on this screen); every other run skips that suite.

### Editor

The editor opens `.md`, `.markdown` and `.txt` files in their own windows. It needs no permission
and is registered as an alternate handler, so installing the app never changes what Finder opens a
file with; “Make Default” in Settings is the one place that asks macOS to.

| Switch                   | What it does                                                                                |
| ------------------------ | ------------------------------------------------------------------------------------------- |
| Markdown and text editor | Open File… and Recent Files, and files opened with the app, each in a window saved with ⌘S. |
| Notes folder             | New Note and Open Notes Folder: notes in one folder (`~/Notes`), saved as you type.         |
| Preview in Finder        | Space on a Markdown (`.md`) file in Finder shows it the way the editor does.                |

- **Idle is idle.** A closed editor holds no file descriptor, watcher or timer. An open window
  watches its file and that file's folder with kqueue and polls nothing.
- **A save replaces the file in one step** and keeps its permissions, extended attributes and
  owner. A symbolic link is followed, never replaced. A hard-linked file is written in place.
- **Nothing is overwritten behind your back.** Every save, the typed-ahead save of a note included,
  first checks the file is the one that was read. A file changed elsewhere reloads when the window
  has no edits and otherwise asks: Reload, Keep Mine or Save As. A deleted note is never recreated.
- **Quit never asks and never loses text.** Unsaved text is kept as a draft in Application Support
  and comes back in its window at the next start; a draft is never saved over its file by itself.
- **Rendered or Plain** per window, with ⇧⌘P, in the same text view so Undo survives. A file over
  2 MB opens Plain, and one over 20 MB is refused. Only UTF-8 is editable; anything else opens
  read-only, and a binary file is refused.
- **The Finder preview** is a sandboxed Quick Look extension inside the app, drawn with TextKit and
  no web view. It renders Markdown up to 2 MB, shows the first 2 MB of a file up to 20 MB as plain
  text, and only a notice above that. macOS keeps the switch's choice, so the preview works with
  the app closed. macOS shows its own preview for a `.txt` file, so only Markdown reaches the
  extension.

The Markdown parser, styler and layout fragments were copied from upstream's `Features/Notes/` at
`b3205466` and renamed, so the daily merge never reaches into them. A fix upstream makes there is
ported by hand.

### Tailnet

Tailnet sends files to your other Tailscale devices with Taildrop and collects what they send to
this Mac. It needs no permission of its own, runs the `tailscale` command you installed
(`brew install tailscale`, or the one inside Tailscale's app) and ships none. The two switches are
independent, both ship off, and with both off nothing runs.

| Switch                     | What it does                                                                                          |
| -------------------------- | ----------------------------------------------------------------------------------------------------- |
| Send files to your devices | Send Selected Files, Send Copied Files and Send File…, each to a device you pick or to your default device; Cancel Tailnet Transfer ends it. |
| Receive files automatically | Files your devices send with Taildrop are saved to the receive folder without asking each time; Reveal Last Received File shows the newest. |

- **Idle is idle.** A module exists only while a switch is on, and sending starts no process and
  no timer until a command runs. While an item is sent, one timer reads its progress four times a
  second. Cancel, the switch going off and Quit end every child's whole process group.
- **Your own devices only.** The picker lists a device when Tailscale says it can receive a file
  now, it belongs to the same user, it has no tag and it was not shared in from another tailnet.
  That is stricter than Tailscale's own rule on purpose.
- **Files and folders.** A symbolic link and anything that is neither a regular file nor a folder
  is skipped and counted. Each item is opened at its turn without following a link, and is sent
  only if it is still the one that was selected, so a selection of thousands holds one descriptor
  at a time.
- **A folder travels as one zip.** `/usr/bin/bsdtar` streams it as a stored, uncompressed zip
  straight into `tailscale file cp`, with no temporary file, and it arrives as `<folder>.zip`.
  Links inside it are stored as links and never followed; sockets and pipes are left out. The copy
  between the two tools holds 64 KB at most, so a slow device slows the archiver instead of filling
  memory. When the archive cannot be finished, for example because a subfolder is unreadable, the
  transfer is ended before Tailscale can take the part it has for a whole file.
- **Default device.** The Default device row under the switch is “Ask every time” or one of your
  devices. While that device can receive, a send goes straight to it; when it cannot, the picker
  opens.
- **The picker is keyboard-first.** ↑ and ↓ move, Return sends, Esc cancels, 1 to 9 pick a row
  and typing filters the list.
- **Progress is local.** The pill counts the bytes handed to Tailscale on this Mac, not the bytes
  the other device has. It stops at 99 % and says “Finishing…” until Tailscale confirms the file.
  A transfer is ended only when no byte has moved for five minutes.
- **Names are cleaned before they are sent.** Path separators, control and invisible characters
  and a leading dot are replaced, so `.zshrc` arrives as `_zshrc`.
- **Finder's selection is read over Apple events**, so macOS asks once for Automation access to
  Finder, as it does for Copy Path.

Receiving, with **Receive files automatically** on:

- **What turning it on means.** Files sent with Taildrop are saved without asking each time.
  Tailscale decides who may send: your own untagged devices, and on a tailnet with an administrator
  whoever its policy allows. Tailscale does not say who sent a file, so the pill names no sender.
- **Which Tailscale it works with.** It is checked at every start, before every retry, after the
  Mac wakes, when either switch changes, on Try Again and when a send command runs. The open source
  `tailscaled` keeps an inbox, and that is what this collects. Beside Tailscale's own app (App Store
  or Standalone) the receiver stays off, because that app already saves received files to
  Downloads. A daemon that is stopped reads “Tailscale is not running”, and receiving resumes when
  its socket is back.
- **Waiting costs one sleeping `curl`.** It holds one request on the daemon's local socket open for
  up to an hour and uses no CPU and no timer. When files wait, one `tailscale file get` moves the
  batch. A daemon that does not know that request (HTTP 400, 404 or 405) is waited on with
  `tailscale file get --wait` instead, shown as “compatibility mode”.
- **No access is not retried.** HTTP 401 or 403 pauses at once with the fix:
  `sudo tailscale set --operator=$USER`, or an administrator account. Any other failure is retried
  after 1, 2, 4, 8 and 16 seconds and then pauses. A paused receiver runs no process and no timer.
- **Nothing is ever overwritten.** Each batch lands in a new private folder under the app's own
  state folder, never inside the receive folder, so a sync client sees no partial file. A file is
  checked through one open descriptor (a regular file of yours with one name, executable bits
  cleared, the quarantine mark ensured), has its name cleaned and takes that name by an exclusive
  rename, as `name (2).ext` when it is taken. A receive folder on another volume gets an exclusive,
  synced copy first. A volume that keeps no quarantine mark still gets the file, and Settings says so.
- **Nothing is lost when a transfer is cut short.** A file leaves Tailscale's inbox only once it is
  written. After a crash or a failed move, a staged file is published when the inbox no longer
  lists it and its size is the announced one, deleted when the inbox still lists it (it is fetched
  again), and otherwise kept under “Unconfirmed files”, which nothing removes for you. A file can
  arrive twice, never zero times.
- **A move is ended only when it stalls.** While a batch moves, its bytes are summed every two
  seconds, and the move is ended when they have not grown for two minutes. In compatibility mode
  there is no such check.
- **Space is checked first.** A batch is moved only when the staging volume, and the receive
  folder's volume when it is another, has room for it plus 256 MB; a volume that cannot say how
  much room it has counts as full. A receive folder that is missing pauses instead of being
  created. The files stay in the inbox, and choosing another receive folder tries again.
- **One inbox, one reader.** If another `tailscale file get` runs on this Mac, files can arrive
  twice or in its folder. Settings shows a warning and receiving goes on.
- **Nothing is opened for you.** The pill offers Reveal in Finder, and Open for a single file,
  which goes through macOS so Gatekeeper sees the mark. An archive is never unpacked.

### Bitwarden

Bitwarden unlocks your vault in its own window, searches it as you type, and copies a login's
username, password or one-time code. It runs the official Bitwarden CLI you installed
(`brew install bitwarden-cli`) as one short-lived child at a time and ships none. There is no
`bw serve`, no port and no vault file of its own. The switch ships off.

| Command           | What it does                                                                                       |
| ----------------- | -------------------------------------------------------------------------------------------------- |
| Search Bitwarden  | Unlock with the master password, search, then Copy Username, Copy Password, Copy Code or Show Code. |
| Lock Bitwarden    | Locks at once.                                                                                     |
| Set Up Bitwarden  | Shows the `bw login` line to run once in Terminal, pointed at the add-on's own data folder.         |

- **Its own login.** `bw` keeps its data in `Bitwarden/bw` under the app's Application Support
  folder, so the release and Dev builds never share a session and neither touches your Terminal
  `bw`. The folder is private to you, kept out of Time Machine and held by one copy of the app.
- **Only metadata in memory.** The search index holds names, usernames, hosts and flags. A copy
  fetches the one item with `bw get item`, keeps only the field it asked for, and zeroes the rest.
  The idle and age limits are checked again right before each fetch spawns.
  A password is never drawn, and a code is made from the seed in memory, which goes when you pick
  another item, close the window or lock.
- **Copies stay on this Mac.** A copy is concealed, transient and current-host-only, so Universal
  Clipboard, Clipboard History and Paste Plain Text leave it alone. It is cleared after 20 seconds
  by default, 10 to 120 or never in Settings, and on every lock, but only while it is still the
  newest copy.
- **It locks on its own.** After five idle minutes, eight hours after unlocking, and at once on
  sleep, screen sleep, screen lock, the screen saver, a user switch, Quit and the switch going
  off. The session and the index go inside the system's callback, then `bw lock` runs. If that
  lock did not finish before sleep, it runs again on wake before anything else.
- **Protected items ask again.** An item set to ask for the master password again does so before
  its password or code is copied. The flag is read again from the fetched item, so one set after
  the list still holds.
- **Settings sees status only.** The Settings rows show locked, unlocked or not set up, the `bw`
  version and an error code. They never run `bw`, and nothing Bitwarden goes into a settings
  backup or sync.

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

### Bundle the Spotify helper

The Spotify add-on's helper is the `spotify-engine` program, built from its own repository at
commit `ff52401f8801e684a31fb16d10485be1484afb74`. Its binary is never committed here. Needs Rust
1.87 or later.

```sh
git -C <spotify-engine checkout> checkout ff52401f8801e684a31fb16d10485be1484afb74
tinykast/bundle-spotify-engine.sh <spotify-engine checkout>              # into the Debug app
tinykast/bundle-spotify-engine.sh <spotify-engine checkout> <app bundle>  # into another build
```

The script refuses another commit or a changed checkout, runs `cargo build --release --locked`,
copies the result to `Contents/Helpers/spotify-engine`, and signs the helper and the app again. Run
it again after a clean build. A build without the helper says so in Settings and starts nothing.
`Contents/Helpers/spotify-engine --licenses` prints the notices for the code the helper carries.

A Debug build also takes the helper from a path, so the app needs no signing again:

```sh
defaults write app.tinykast.dev.tinykast spotify.enginePath <spotify-engine checkout>/backend/target/release/omarchy-spotify-backend
```

A Release build ignores that path, because a helper runs with the app's privacy grants.

## Write an add-on

1. Create `Tinycast/Features/Tinykast/<Name>/` and declare the add-on there:

   ```swift
   enum HelloAddon: TinykastAddon {
       static let section = TinykastSection.commands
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
| `section`             | The `TinykastSection` the add-on's switches are listed under in Settings.                                                                                     |
| `searchKeywords`      | Words a Settings search matches to the add-ons pane for this add-on.                                                                                          |
| `makeModule`          | Builds the add-on's `TinykastModule`, started when its first switch turns on and stopped with `stop(reason:)` (`.disabled` or `.terminating`) when the last turns off or the app quits. |
| `TinykastModule`      | `start` and `stop(reason:)`, plus optional `switchesChanged`, `open(_:)`, `focusExisting` and `prepareForTermination`, which the host calls instead of handlers. |
| `TinykastContext`     | The add-on's only door to the app: `feedback` (HUD message, HUD progress, confirm, ask for text, choose from a list, failure report), `services` (clipboard history, shortcut release, transcription, a pill in the shared HUD stack through `services.hud`, and a window), `setUnavailable`, `isEnabled`, `now`, `windowGap`. |
| `claim(_:)`           | Names the switch that owns a link or file opened with the app; the running module takes it in `open(_:)`, and an off switch is said in the HUD.               |
| `TinykastTap`         | A subscription to the shared event tap, made with `context.subscribe` and owned by a switch. `context.isTapLive` says whether macOS let the tap run.          |
| `context.values`      | Strings, flags and data the add-on keeps beside its switches, in the same preferences domain, so Settings and the app read one copy. `update` writes several at once, and `signal` runs every `onSignal` handler for that name, in the app and in Settings. |

A command marked with `setUnavailable` leaves the launcher and keeps its shortcut. A link under
`tinykast://addons/…` is offered to each running module's `open(_:)`, and one no module takes is
said in the HUD. The Settings tab
is hidden while the registry is empty. A shortcut or link that runs a command whose switch is off
shows “… is off” in the HUD.

A tap's handler is `.synchronous`, which runs on the tap's own thread and may swallow the event, or
`.observe`, which hears about it on the main actor afterwards. A tap exists only while its switch is
enabled and its module runs. A switch that needs the tap sets `needsAccessibility`, and Settings
then offers the permission when it is missing. There is one tap for every add-on: never create a
second `CGEventTap`.

User-facing text an add-on owns goes in `Tinycast/Features/Tinykast/Tinykast.xcstrings`, as
`String(localized: "…", table: "Tinykast")`, translated into the eight languages upstream ships.

## Map

| Path                                      | Holds                                                                    |
| ----------------------------------------- | ------------------------------------------------------------------------ |
| `Tinycast/Features/Tinykast/Core/`        | the add-on host: `Model/`, `Service/`, `Settings/`                       |
| `Tinycast/Features/Tinykast/Core/Service/TinykastTap*.swift` | the shared event tap: hub, router, thread and policy   |
| `Tinycast/Features/Tinykast/Core/Service/ChildProcess.swift` | one user-installed tool in its own process group, found by `ToolLocator` |
| `Tinycast/Features/Tinykast/Core/Support/` | primitives any add-on may use: locks, backoff, file and process watches, file publishing, private storage |
| `Tinycast/Features/Tinykast/Editor/QuickLook/` | the Quick Look preview extension's sources, styled by the editor's `EditorTypography` |
| `Tinycast/Features/Tinykast/<Name>/`      | one add-on                                                               |
| `Tinycast/Features/Tinykast/Bitwarden/`   | vault unlock, search, copy and TOTP through `bw`; locks on idle, sleep and screen lock |
| `Tinycast/Features/Tinykast/TinykastRegistry.swift` | the list of compiled-in add-ons                                |
| `Tests/tk-*.swift`                        | the fork's Swift Testing suites, part of the `TinycastTests` target      |
| `tinykast/upstream-hooks.txt`             | the upstream files the fork is allowed to edit                           |
| `tinykast/upstream-dropped.txt`           | the upstream files the fork deletes                                      |
| `tinykast/constants.sh`                   | the upstream repository and build paths the scripts share                |
| `tinykast/check-hygiene.sh`               | the privacy and isolation check                                          |
| `tinykast/sync-upstream.sh`               | the daily upstream merge                                                 |
| `tinykast/sync-upstream-test.sh`          | that script's test, against throwaway repositories and a recording `gh`  |
| `tinykast/run-tests.sh`                   | the build and the whole suite                                            |
| `tinykast/bundle-spotify-engine.sh`       | builds the Spotify helper at its pinned commit and puts it in a built app |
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
[docs/](../docs/README.md). One exception: the scheme caps Swift Testing at four tests at a time
(`SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH` in `project.yml`), where
[docs/testing.md](../docs/testing.md) leaves the width open. A wider run queues more main-actor work
than the timed suites allow.

### Hygiene

`tinykast/check-hygiene.sh` compares the checkout with upstream's `main` and fails when:

- a changed file is outside the fork's folders and not listed in `tinykast/upstream-hooks.txt`;
- a deleted upstream file is not listed in `tinykast/upstream-dropped.txt`, or a listed one is back;
- a `Model/` file of the fork imports AppKit, SwiftUI or Cocoa;
- an upstream workflow is not gated on `github.repository == 'abue-ammar/tinycast'`, or runs on
  `pull_request_target`, which GitHub refuses on this public repository before any gate is read;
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
workflow is started by hand, so a private repository spends no macOS minutes on pushes. It skips
`ClipboardTextTests` and `FormInputTests`, which need a display or Vision OCR. Upstream's
own workflows are gated to upstream's repository and never run here. Its pull-request bots,
`triage.yml` and `coauthors.yml`, run on `pull_request_target`, so the fork drops them instead:
GitHub would end each run in a startup failure before the gate is read.

### Upstream sync

`sync-upstream.yml` runs `tinykast/sync-upstream.sh` every day and on demand:

1. Upstream's `main` is merged into `sync/upstream-main`, cut from `custom`. When the only
   conflicts are upstream edits to files in `tinykast/upstream-dropped.txt`, they stay deleted.
2. The hygiene check runs on the merged tree before anything is pushed, so a new ungated upstream
   workflow never reaches a branch here.
3. `main` is fast-forwarded to upstream's `main`, and a pull request against `custom` is opened or
   updated, with auto-merge requested.
4. On a merge conflict, a failed hygiene check or a refused push, the open issue “Upstream sync needs
   a hand” gets the details instead, once per upstream commit. After a conflict or a failed check,
   `main` stays where it was.

`GITHUB_TOKEN` cannot push a change to `.github/workflows/`. For syncs that carry upstream's
workflow edits, set the `TINYKAST_SYNC_TOKEN` secret to a token with the `workflow` scope.
Auto-merge needs “Allow auto-merge” in the repository settings; without it the pull request waits.

## Links

- Upstream: <https://github.com/abue-ammar/tinycast>
- Issues: <https://github.com/Kaczor-Labs/tinykast/issues>

## License

[AGPL-3.0](../LICENSE), the same as Tinycast. [NOTICE.md](../NOTICE.md) credits upstream and
Vorssaint, whose GPL-3.0-or-later code several add-ons adapt.
