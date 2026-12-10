# AGENTS.md: working on Blackhole

Blackhole is a Mac menu bar app (the hub) plus an iPhone app (SwiftUI, iOS 26+) that controls one or more Macs over
Tailscale: live screen and sound, touch, mouse and keyboard, lock, power. `README.md` is for people using it;
`docs/protocol.md` describes the wire protocol; `docs/adding-a-mac.md` is the owner's procedure for a new Mac.

## Layout

| Path | What |
|---|---|
| `Mac/` | The hub, Swift 5 mode. `App/` (menu bar, `Hub`, `HubRouter`, `HubControl`), `Screen/` (capture, input, lock, sound), `Server/` (WebSocket server, `TailnetGuard.swift`, UDP media), `Support/` (config, log, power, renewal state). |
| `iOS/` | The iPhone app, Swift 6, MainActor by default. |
| `Shared/` | Compiled into both apps: `Protocol/` (wire types), `Audio/`, `Video/`, `Transport/` (UDP). Foundation-only, `nonisolated` types. |
| `Tests/HubCoreTests/` | Swift Testing tests for the Mac side and the shared code. They run on the Mac. |
| `UITests/` | The iPhone screen gestures, played on a simulator against a debug-only harness. |
| `scripts/` | `install.sh`, `install-mac.sh`, `configure.sh`, `renew.sh`, `renew-check.sh`, `enable-lid-awake.sh`, `uninstall.sh`, `make-icons.sh`, `build-libopus.sh`; `dev/xcb.sh` for builds. |
| `Tools/` | Small developer tools: `IconGen` (draws the icons), `VideoTestFrame`. |
| `Vendor/` | `Opus/Opus.xcframework`, built by `scripts/build-libopus.sh`. Do not edit by hand. |
| `Config/` | `Base.xcconfig` (tracked) and `Local.xcconfig` (git-ignored, holds your team and the pairing token). |

`project.yml` is the source of the Xcode project (XcodeGen). `Blackhole.xcodeproj` is generated and git-ignored: never
edit it, change `project.yml`. A new Swift file in a listed folder is picked up by the next generate. `BlackholeTests`
lists its Mac sources one by one in `project.yml`: add a Mac file there if a test needs it.

## Build and test

Every build and test goes through `scripts/dev/xcb.sh`. It takes a lock so only one `xcodebuild` runs at a time (an 8 GB
Mac), regenerates the project, and runs `xcodebuild` at low priority with two jobs. Never call `xcodebuild` directly,
and never start a second build while one runs. The two checks are in `.agents/checks`:

```sh
scripts/dev/xcb.sh -scheme BlackholeMac -derivedDataPath build/dd test
scripts/dev/xcb.sh -scheme Blackhole -destination 'generic/platform=iOS Simulator' -derivedDataPath build/ios-sim CODE_SIGNING_ALLOWED=NO build
```

Run `~/.agents/modules/verify/verify` to run both. Do not run `scripts/install*.sh`, `renew*.sh`,
`enable-lid-awake.sh` or `uninstall.sh` from an agent session: they install apps, start login items, sign and install on
a real phone, or need an admin password. Read them instead. `build/` is git-ignored; `build/notes/` is working notes.

## Rules for this project

- **Never print, log, commit or paste the pairing token or `Config/Local.xcconfig`.** The token is in
  `~/.blackhole/token`, `Local.xcconfig` and the pairing link. Do not read those files to answer a question. Do not log
  a transport session key either. `Log` must stay free of both.
- **Tests post no real input events and install no event taps.** Test the decision, not the injection: `MouseDrag` posts through a
  `MouseEventPoster` a test can fake, and `InputInjector` is tested on its pure parts. A test that moves the real pointer or taps the keyboard
  breaks the machine it runs on.
- **Phone and Mac stay compatible across one version of the protocol.** A new field on a `Shared/Protocol` type is
  optional with a default. A new method must have a fallback for a peer that does not know it. Change the Mac side and the
  phone side together, and update `docs/protocol.md` in the same change.
- **Nothing periodic runs on the Mac while no phone is connected.** No timer, poll or watcher that wakes the Mac for
  nobody. Work starts when a phone connects and stops when the last one leaves. The renewal check and the lock's own
  watchdog are the existing exceptions; do not add more.
- **Who may connect is decided in one place: `ConnectPolicy` in `Mac/Server/TailnetGuard.swift`.** It fails closed: if
  Tailscale cannot say who a device is, the device stays out. Do not add a second check, a bypass, a debug flag or a
  new listening address elsewhere. Any change to it needs a case in `ConnectPolicyTests.swift` for each branch.
- Every connection must say `hello` first; nothing else is read until it succeeds. Keep it so.
- Scripts use absolute paths for system tools and `-h` prints their header comment. Keep that header true.

## Style

Match the file you are in. Comments say why, not what. Docs and messages use plain words and short sentences. No emoji.
Commit only when asked; follow the commit style in `git log`.
