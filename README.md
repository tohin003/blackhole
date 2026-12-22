<p align="center">
  <img src="docs/logo/icon-1024.png" width="96" alt="The Blackhole mark: a black disc with a ring of light">
</p>

<h1 align="center">Blackhole</h1>

<p align="center">Your Mac's screen, sound and keyboard on your iPhone, over Tailscale.</p>

<p align="center">macOS 26 or later · iOS 26 or later · Apache-2.0 · built with Xcode and a free Apple ID</p>

Blackhole is a small menu bar app that runs on each of your Macs, and one iPhone app that controls all of them. The phone shows a Mac's screen live, plays its sound, and sends your touch, mouse and keyboard input back. It can lock the Mac, put it to sleep or keep it awake with the lid closed. The phone and the Macs talk over [Tailscale](https://tailscale.com), so nothing is open to the internet. You build both apps yourself, signed with your own free Apple ID.

## Screenshots

<p align="center">
  <img src="docs/images/macs.png" width="30%" alt="The iPhone app's list of Macs, each with its name and whether it is online">
  <img src="docs/images/screen.png" width="30%" alt="A Mac's screen on the iPhone, with the controls in the bar at the bottom">
  <img src="docs/images/keys.png" width="30%" alt="The row of Mac keys above the iPhone keyboard, with the Mac's screen still visible above it">
</p>
<p align="center">
  <img src="docs/images/landscape.png" width="62%" alt="The Mac's screen with the iPhone turned on its side, the controls in a column beside it">
</p>

The pictures are from the app's demo mode, which shows made-up Macs.

## Contents

- [What it does](#what-it-does)
- [What you need](#what-you-need)
- [Set up the first Mac and the iPhone](#set-up-the-first-mac-and-the-iphone)
- [Add another Mac](#add-another-mac)
- [Permissions](#permissions)
- [Using it from the phone](#using-it-from-the-phone)
- [How it works](#how-it-works)
- [The 7-day signing window](#the-7-day-signing-window)
- [Keeping a Mac awake with the lid closed](#keeping-a-mac-awake-with-the-lid-closed)
- [Who can connect](#who-can-connect)
- [Troubleshooting](#troubleshooting)
- [Uninstalling](#uninstalling)
- [Coming from Agent Hub](#coming-from-agent-hub)
- [Developing](#developing)
- [Limits](#limits)
- [Credits and licence](#credits-and-licence)

## What it does

- Shows a Mac's screen on the iPhone, live, and plays the Mac's sound there.
- Lets you tap, drag, right-click and scroll on the Mac from the phone, and type with the iPhone's own keyboard. A strip above the keyboard and a full panel hold the Mac's extra keys: modifiers, arrows, function, navigation and media keys, and shortcuts. The Mac's screen stays visible above the keyboard.
- Lets the phone mute or turn down the Mac's own speakers without changing what the phone hears.
- Locks the Mac: a black screen covers it while the phone still sees everything under it.
- Puts the display or the whole Mac to sleep, restarts it or shuts it down.
- Keeps a laptop awake with the lid closed.
- Controls several Macs from one phone. A new Mac on your Tailscale account appears on the phone by itself.
- Renews the iPhone app's signing before it runs out (see [The 7-day signing window](#the-7-day-signing-window)).

## What you need

On every Mac:

- macOS 26 or later.
- [Tailscale](https://tailscale.com/download), signed in. The installer looks for the `tailscale` command or `/Applications/Tailscale.app`.
- Xcode, in `/Applications/Xcode.app`, with a recent enough SDK for macOS 26 and iOS 26. Open it once and add your Apple ID under Xcode › Settings › Accounts. A free Apple ID is enough.
- [Homebrew](https://brew.sh). The installer runs `brew install xcodegen` if `xcodegen` is missing, and the renewal and build scripts expect it at `/opt/homebrew/bin/xcodegen`.
- `git`.

For the iPhone:

- An iPhone on iOS 26 or later, signed in to Tailscale with the same account as the Macs.
- A USB cable, once. The first Mac must see the phone as a paired device, with Developer Mode on and "trust this Mac" accepted. After that, an unlocked phone on the same Wi-Fi as the Mac is enough.
- Room for one more app: a free Apple ID may have only three of its apps installed on one iPhone at a time.

libopus is already in the repo (`Vendor/Opus`). You do not need to build it.

## Set up the first Mac and the iPhone

Do this on the Mac that will also build and renew the iPhone app. Plug the iPhone in and unlock it.

1. Make sure Tailscale is running on the Mac and on the iPhone, signed in to the same account.

2. Open Xcode, then Xcode › Settings › Accounts, and add your Apple ID.

3. Clone the repo and go into it. Keep the folder where it is afterwards: the Mac app and the renewal check run scripts from it.

   ```sh
   git clone https://github.com/tohin003/blackhole.git
   cd blackhole
   ```

4. Run the installer. It takes several minutes: it builds both apps.

   ```sh
   scripts/install.sh
   ```

   It installs `xcodegen` if needed, writes `Config/Local.xcconfig` (your team, a bundle ID prefix, this Mac's Tailscale name, a pairing token), draws the icons, builds and installs the Mac app, and builds and installs the iPhone app on the phone.

   Useful options: `--team ABCDE12345` and `--prefix io.github.you` to set the team and bundle ID prefix yourself, `--skip-phone` to leave the iPhone for later, `--dry-run` to print the plan and change nothing.

   You should see the Mac app installed, then the iPhone app installed, then:

   ```
   Blackhole is set up on this Mac and, unless you skipped it, on your iPhone, and the renewal check keeps it signed.
   ```

   If it asks "Let this Mac stay awake with the lid closed?", see [Keeping a Mac awake with the lid closed](#keeping-a-mac-awake-with-the-lid-closed).

5. A Blackhole icon is now in the menu bar. Open it and grant the two permissions it lists (see [Permissions](#permissions)).

6. On the iPhone, if iOS says the developer is not trusted: Settings › General › VPN & Device Management › your Apple ID › Trust.

7. Open Blackhole on the iPhone. It finds the Mac by itself, because both are on the same Tailscale account. You should see the Mac on the phone. If it does not appear, see [Troubleshooting](#troubleshooting).

## Add another Mac

This section stands alone. The same steps with more detail, and what you should see after each one, are in [docs/adding-a-mac.md](docs/adding-a-mac.md). You do not rebuild the iPhone app for a new Mac.

On the new Mac:

1. Install Tailscale and sign in with the same account as your iPhone and your other Macs.

2. Install Xcode, open it, and add the same Apple ID under Xcode › Settings › Accounts.

3. Install [Homebrew](https://brew.sh) if the Mac does not have it.

4. Clone the repo and go into it. Keep the folder where it is.

   ```sh
   git clone https://github.com/tohin003/blackhole.git
   cd blackhole
   ```

5. Install the Mac app only.

   ```sh
   scripts/install.sh --mac-only
   ```

   You should see:

   ```
   This Mac is set up: Blackhole is in the menu bar and starts at login. No iPhone app was built here.
   ```

6. Open the Blackhole icon in the menu bar and grant Screen Recording and Accessibility with the Allow… buttons.

7. Open Blackhole on your iPhone. The new Mac appears by itself.

   If it does not, choose Copy Pairing Link in the new Mac's menu and paste the link into Blackhole on the iPhone.

8. Optional, laptops only: to keep it awake with the lid closed, run `scripts/enable-lid-awake.sh` once (see below).

Only the first Mac renews the iPhone app. A Mac added with `--mac-only` has no renewal check.

## Permissions

The Mac app asks for these. The menu bar panel lists any that are still missing, each with an Allow… button that shows macOS's own prompt or opens the right pane.

| Permission | Where to grant it | What it is for |
|---|---|---|
| Screen Recording | System Settings › Privacy & Security › Screen & System Audio Recording | The live screen and the Mac's sound. |
| Accessibility | System Settings › Privacy & Security › Accessibility | Taps, keys, scrolling, switching Spaces and the lock. |
| Automation (asked the first time you restart or shut down from the phone) | macOS shows the prompt | Blackhole asks the login window to restart or shut the Mac down. |
| Notifications (asked the first time a device is linked) | macOS shows the prompt | So the Mac can tell you "New device linked". |

## Using it from the phone

Open a Mac in the list to see its screen. The gestures are on the Mac's picture; the app's own list is More › How to Control.

| Gesture | What it does on the Mac |
|---|---|
| Tap | Click. Two quick taps double-click. |
| Touch and hold, or tap with two fingers | Right-click. |
| Double-tap and drag | Drag with the Mac's mouse: a window, a file, a selection. |
| Drag | Scroll, the page following your finger. Turn off Drag to Scroll in More to swipe between Spaces instead. |
| Pinch | Zoom in on something small. Two fingers move the zoomed picture. |
| Swipe sideways | The next or previous Space, with Drag to Scroll off. The Spaces bar always moves between them. |

The controls, in the bar at the bottom (in a column beside the picture when the phone is on its side):

| Control | What it does |
|---|---|
| Landscape (top right) | Turns the app on its side so the Mac's screen fills it. It becomes Portrait. |
| Keys | Opens the iPhone keyboard with a row of Mac keys above it: esc, tab, ⌘ ⌥ ⌃ ⇧ and the arrows. Tap a modifier for the next key, or twice to hold it until you tap it again. Mac Keys swaps the keyboard for pages of F1–F20, Nav, Keypad, Media and Shortcuts; iPhone Keyboard swaps it back. Hide Keyboard puts the keys away. |
| Lock | Blacks out the Mac's displays while you drive it from the phone. Programs on the Mac, such as an AI agent, still see the real screen and can click and type. On its power adapter the Mac keeps its displays awake while locked. At the Mac, Touch ID or the password lifts it. |
| Spaces | The arrows move between the Mac's Spaces, and the Space you are on is named under the Mac's name. With the phone on its side, dots show which one it is. With only one Space, the strip is a Mission Control button. |
| Sound | Opens the Sound sheet: Play Mac Sound on iPhone, Lip-Sync (holds the picture back to match the sound, which AirPods delay), and The Mac's Speakers (mute, volume and brightness). Muting the Mac's speakers does not silence the phone. |
| More | A menu: Drag to Scroll, How to Control, Display (with more than one display), Quality (Data saver, Balanced or Sharp), Smooth Motion, Mission Control, Refresh Spaces, Turn Off Live Screen or Turn On Live Screen, and Mac Controls. |

Tap a text field in the Mac's picture and its text opens in a text box on the phone. What you type there goes into the Mac's field, and what changes on the Mac shows in the box. It works in most Mac apps, in Safari and Chrome, and in apps built on Chromium. It does not open for passwords, terminals and code editors on a page, or for a text over 100 KB; use Keys there.

For a longer text of your own, open **More ▸ Text Box**, or the pencil beside the keys: write or paste, change it anywhere, then send it to where the Mac's cursor is.

Mac Controls opens the Mac's own sheet: Lock or Unlock, Display Off, a Clipboard menu (copy the Mac's clipboard to the phone, or send the phone's to the Mac), a Power menu (Wake Displays, Sleep, Restart, Shut Down), sound and brightness, Stay Awake with Lid Closed, Live Screen, and a Status list with battery, lid, load and versions. It also has Rename and Remove This Mac. The same sheet opens from More… on a Mac in the list of Macs.

## How it works

The Mac app listens on `127.0.0.1` and on the Mac's own Tailscale address, on port 7870 by default. It listens on the local network only if you turn that on. The phone opens WebSocket connections to it, and each starts with a `hello` that the Mac checks before anything else is read. Who gets in is decided in one place (see [Who can connect](#who-can-connect)).

A control connection carries requests and replies as JSON text, and events the Mac pushes, such as a change of lock, power or lid. Taps, keys and scrolling go back over it.

A second connection carries the picture, and a third the Mac's sound. The Mac captures the screen and sound with macOS's ScreenCaptureKit. The picture is HEVC video. If that cannot start, the Mac falls back to H.264, then to JPEG frames.

Once the connections are up, the phone asks to move the picture and sound onto an encrypted UDP session, still inside Tailscale. The sound is Opus over UDP. If the UDP session gets no answer within a second, the phone keeps using the WebSocket for both, and the sound is AAC there.

If the Mac's display goes away, for example when the lid closes, the Mac tells the phone the picture is paused and starts it again by itself when a display is back. The full wire protocol, with every request, event and error, is in [docs/protocol.md](docs/protocol.md).

## The 7-day signing window

A free Apple ID signs an app for 7 days. After that the iPhone app stops opening until it is signed and installed again.

- The first Mac has a LaunchAgent that runs `scripts/renew-check.sh` at login and every 30 minutes.
- When the signing has 48 hours or less left, it runs `scripts/renew.sh`, which builds the iPhone app again and installs it over the old one. Settings and pairing stay.
- If a try fails, it waits at least 45 minutes before the next one. A failure shows a notification on the Mac, at most every 12 hours.
- The iPhone app shows a notification one day before the window ends if renewal has not happened.
- The menu bar panel shows the days left, the last result, a Renew Now button and a Renew Automatically checkbox.

For renewal to work, the first Mac must be awake and logged in, signed in to Xcode, and able to reach the iPhone (unlocked on the same Wi-Fi, or plugged in).

To renew by hand: choose Renew Now in the menu, or run `scripts/renew.sh` in the repo. To see what the check would do without doing it, run `scripts/renew-check.sh --decide`.

## Keeping a Mac awake with the lid closed

This is on by default (the menu's "Stay Awake with Lid Closed" switch), but macOS only allows it with one admin step, once per Mac:

```sh
scripts/enable-lid-awake.sh
```

It asks for the Mac's password and writes `/etc/sudoers.d/blackhole`. The rule lets your user run exactly two commands as root without a password: `pmset -a disablesleep 0` and `pmset -a disablesleep 1`. Nothing else.

- Check it: `scripts/enable-lid-awake.sh --check` exits 0 if the rule is in place and works.
- See what it would write: `scripts/enable-lid-awake.sh --dry-run`.
- Undo it: `scripts/enable-lid-awake.sh --remove` deletes the rule and sets `disablesleep` back to 0.
- Without a person at the terminal: add `--password-stdin` and give the password as one line on standard input, for example `scripts/enable-lid-awake.sh --password-stdin < passwordfile`.

While it is working, the Mac does not sleep when the lid closes. The Mac's speakers are muted while the lid is closed, the Mac is kept awake and no external display is connected; the sound still reaches the phone. When the lid opens, the speakers go back as they were.

To protect a laptop in a bag, it lets the Mac sleep normally when it is on battery at 10% or less, until it charges or is back over 15%.

The switch only appears on a Mac with a lid.

## Who can connect

The Mac listens only on `127.0.0.1` and on its own Tailscale address. It also listens on the local network if you set `listenOnLAN` to true in `~/.blackhole/config.json`; it is off by default. A connection from any other address is dropped.

Every connection must say hello first, and a connection that has not said hello can do nothing. Who gets in is decided in one place, `ConnectPolicy.decide` in `Mac/Server/TailnetGuard.swift`:

1. A connection that shows this Mac's pairing token gets in, if it comes from this Mac, the Tailscale network or (when turned on) the local network.
2. Without the token, only a device on the Tailscale network can get in, and only if Tailscale itself says all of this:
   - it belongs to the same Tailscale user as this Mac;
   - it is not a tagged device;
   - it is an iPhone or iPad;

   and either "Link Automatically" is on in the menu, or this Mac linked that device before.
3. If Tailscale cannot answer, or any line above is not true, the device is refused. It never falls back to letting a device in.

What is trusted: Tailscale's word about who owns a tailnet address, and the pairing token. The token gives full control of the Mac, so treat it like a password. It lives in `~/.blackhole/token` (owner-only), in the iPhone build, and in the pairing link. Do not share the link.

What is refused: other people's devices, tagged devices, Macs and Android phones that have no token, anything outside the tailnet, and new devices when Link Automatically is off. The Mac shows a "New device linked" notification the first time a device gets in. To cut a device off, remove it from your Tailscale account.

## Troubleshooting

The Mac's log is `~/Library/Logs/Blackhole/hub.log`. The Logs button in the menu opens the folder. It never records the pairing token.

**The Mac does not appear on the phone.**
1. Open Tailscale on the Mac and on the iPhone. Both must be connected and signed in to the same account. If the Mac's menu says "Tailscale is off: only this Mac can connect", Tailscale is not running or not signed in there.
2. Check the Blackhole icon is in the menu bar. If not, open `~/Applications/Blackhole.app`.
3. Look for why it was refused: `grep refused ~/Library/Logs/Blackhole/hub.log`. The reason is on the line, for example "signed in as someone else" or "linking new devices automatically is off".
4. If "Link Automatically" is off in the menu, turn it on, or use Copy Pairing Link and paste the link into Blackhole on the iPhone.

**Black screen on the phone.** Screen Recording is not allowed. Choose Allow… under Permissions in the menu, or switch Blackhole on in System Settings › Privacy & Security › Screen & System Audio Recording. If the Mac answers "The live screen is turned off in Blackhole.", the live screen is switched off in Blackhole itself: switch it on from the phone.

**No sound.** The Mac's sound needs the same Screen Recording permission. Also check the phone is not muted. Muting the Mac's own speakers does not silence the phone.

**Clicks, typing or scrolling do nothing.** Accessibility is not allowed. Allow Blackhole in System Settings › Privacy & Security › Accessibility.

**The iPhone app stopped opening after 7 days.** The signing ran out. Plug the iPhone in, unlock it, and run `scripts/renew.sh` on the first Mac, or choose Renew Now in its menu. Read why renewal did not happen in `~/Library/Logs/Blackhole/renew.log`. The usual causes: Xcode is signed out of your Apple ID (Xcode › Settings › Accounts), the iPhone was not reachable, or the Mac was asleep or logged out.

**The renewal says "this iPhone already has three apps installed from your free Apple ID".** A free Apple ID may have only three of its apps on one iPhone, and the phone has three others already. Delete one of them on the iPhone (press and hold its icon, then Remove App), then choose Renew Now or run `scripts/renew.sh` again. Renewing Blackhole itself never counts as a new app. The script exits with status 73 and does not retry this on its own; the automatic check tries again at its next turn.

**The lid-closed Mac went to sleep.**
1. Run `scripts/enable-lid-awake.sh --check`. If it fails, run `scripts/enable-lid-awake.sh` once.
2. Open the menu: "Stay Awake with Lid Closed" must be on. Its line under the switch says why it is not active, for example "Paused: battery under 10%".
3. A sleep asked for from the phone also pauses it.

## Uninstalling

On each Mac, from the repo:

```sh
scripts/uninstall.sh
```

This stops the app and the renewal check, removes their LaunchAgents and `~/Applications/Blackhole.app`, and sets `disablesleep` back to 0. It keeps `~/.blackhole`, the logs and the sudoers rule. To remove those too:

```sh
scripts/uninstall.sh --all
```

Removing `/etc/sudoers.d/blackhole` needs the Mac's password and a terminal. If it was skipped, run `scripts/enable-lid-awake.sh --remove`.

Delete the iPhone app on the phone like any other app.

## Coming from Agent Hub

Blackhole and Agent Hub can run side by side: they use different ports. Once Blackhole works, remove the old one with its own `scripts/uninstall.sh`, run in Agent Hub's own checkout.

## Developing

| Folder | What it holds |
|---|---|
| `Mac/` | The menu bar app (the hub): the WebSocket server, screen capture, input, lock, sound, power and renewal state. |
| `iOS/` | The iPhone app, in SwiftUI. |
| `Shared/` | Code compiled into both apps: the protocol types, audio, video and the UDP transport. |
| `Tests/` | Unit tests for the Mac side and the shared code (`HubCoreTests`). |
| `UITests/` | The iPhone screen's gestures, played on a simulator. |
| `scripts/` | The installer, renewal, lid-awake and uninstall scripts, and `scripts/dev/xcb.sh` for builds. |
| `Tools/` | Small developer tools, such as the one that draws the icons. |
| `Vendor/` | The built libopus (`Opus/Opus.xcframework`). Do not edit it by hand. |
| `Config/` | `Base.xcconfig`, and `Local.xcconfig`, which the installer writes and git ignores. |
| `docs/` | The protocol, the long version of "Add another Mac", and the logo. |

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). `Blackhole.xcodeproj` is not in git: change `project.yml`, not the project.

Run the two checks from the repo. `scripts/dev/xcb.sh` runs one `xcodebuild` at a time, regenerates the project first, and passes the rest of its arguments on:

```sh
scripts/dev/xcb.sh -scheme BlackholeMac -derivedDataPath build/dd test
scripts/dev/xcb.sh -scheme Blackhole -destination 'generic/platform=iOS Simulator' -derivedDataPath build/ios-sim CODE_SIGNING_ALLOWED=NO build
```

The first runs the Mac tests. The second builds the iPhone app for a simulator without signing. The UI tests need a simulator of your own: see the comment at the top of `UITests/ScreenGestureUITests.swift` and use the name of a simulator you have. [AGENTS.md](AGENTS.md) has the project's working rules.

## Limits

- It is a personal project that you build yourself. It is not on the App Store.
- A free Apple ID signs the iPhone app for 7 days. The first Mac renews it for you, and it must be awake, signed in to Xcode and able to reach the phone to do so.
- A free Apple ID allows three of its apps on one iPhone at a time.
- It is for one person's own devices on one Tailscale account. A device of another account, a tagged device, a Mac or an Android phone without the pairing token is refused.
- The Macs run macOS 26 or later and the phone iOS 26 or later.
- Keeping a Mac awake with the lid closed needs one admin step on that Mac, and it pauses on battery at 10% or less.
- The lock holds what comes straight from the Mac's keyboard, mouse and trackpad. A utility on the Mac that takes those events and posts them again as its own (some key remappers and mouse tools) passes the lock, so someone at the Mac could type or click through it.
- A Mac field opens as text on the phone only where its app lets Blackhole read and change it safely. In Chrome and apps built on Chromium the edits are typed as keys, so the app has to stay in front on the Mac.
- The Mac app needs Screen Recording and Accessibility. Without them the picture is black and input does nothing.

## Credits and licence

Blackhole was made by cutting down Agent Hub, an earlier app by the same author, Tohin Majumder, also under Apache-2.0. It uses [libopus](https://opus-codec.org) (BSD licence) for sound, and Tailscale for the network.

Licensed under the Apache License 2.0: see [LICENSE](LICENSE) and [NOTICE](NOTICE).
