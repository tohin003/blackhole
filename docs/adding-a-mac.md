# Adding another Mac

Follow these steps on the new Mac. You do not rebuild the iPhone app and you do not touch your other Macs. After each step there is what you should see, and what to do if you do not.

What you need first: your iPhone and your other Macs already work with Blackhole, and you know which Tailscale account and which Apple ID you used for them. The full list of requirements is in the [README](../README.md#what-you-need).

## 1. Sign in to Tailscale

Install [Tailscale](https://tailscale.com/download) on the new Mac and sign in with the same account as your iPhone and your other Macs.

You should see: the Tailscale icon in the menu bar, connected, and the Mac listed next to your other devices in Tailscale's own device list.

If not: you signed in with a different account. Sign out and sign in again with the right one. A Mac on another account is never linked automatically.

## 2. Sign in to Xcode

Install Xcode from the App Store. Open it, then Xcode › Settings › Accounts, and add the same Apple ID you used for the first Mac. Xcode must be in `/Applications/Xcode.app`.

You should see: your Apple ID in the list, with a Personal Team.

If not: later, the installer stops with `no team found. Sign in to Xcode (Settings › Accounts › +, your Apple ID)…`. Do this step, then run the installer again.

## 3. Install Homebrew

If the Mac has no [Homebrew](https://brew.sh), install it by following the instructions on that page. The installer uses it to install `xcodegen`, the tool that makes the Xcode project from `project.yml`.

You should see: `brew --version` prints a version.

If not: close the Terminal window and open a new one, then try again.

## 4. Get the code

```sh
git clone https://github.com/tohin003/blackhole.git
cd blackhole
```

Keep this folder where it is. The app and the login items point at it.

You should see: a `blackhole` folder, and your prompt inside it.

## 5. Install the Mac app

```sh
scripts/install.sh --mac-only
```

This takes several minutes. It does, in order: installs `xcodegen` if it is missing; writes `Config/Local.xcconfig` with your team, a bundle ID prefix, this Mac's Tailscale name and a new pairing token for this Mac; draws the icons; builds the Mac app; copies it to `~/Applications/Blackhole.app`; and starts it at every login. It builds nothing for the iPhone, and it sets up no renewal check, because the first Mac does that.

To see the plan first, run `scripts/install.sh --mac-only --dry-run`. It changes nothing.

Near the end, on a laptop, it may ask "Let this Mac stay awake with the lid closed? It asks for this Mac's password once. [y/N]". Answer `y` to do step 8 now, or `n` to do it later. It only asks in a terminal.

You should see these last lines:

```
This Mac is set up: Blackhole is in the menu bar and starts at login. No iPhone app was built here.
Next: allow Blackhole under Screen & System Audio Recording and Accessibility in System Settings,
then open Blackhole on your iPhone; this Mac appears by itself.
```

If not:

- `no team found.` The Mac cannot see your Apple ID. Do step 2. If Xcode shows your team but the script still does not find it, run `scripts/configure.sh --team <TEAMID>` with your team's ID, then `scripts/install.sh --mac-only` again.
- `warning: Tailscale isn't running, so the phone can't find this Mac yet.` Start Tailscale (step 1) and run `scripts/install.sh --mac-only` again. It keeps the same pairing token.
- `the build failed; see build/mac-build.log`. Open that file and read the first `error:` line. The most common cause is Xcode not signed in (step 2).
- You can pass your own values: `scripts/install.sh --mac-only --team ABCDE12345 --prefix io.github.you`.

## 6. Allow the two permissions

Click the Blackhole icon in the menu bar. Under Permissions you see two rows, each with an Allow… button:

- Screen Recording ("for the live screen and sound"). Click Allow…, then switch Blackhole on in System Settings › Privacy & Security › Screen & System Audio Recording.
- Accessibility ("for taps, keys and the lock"). Click Allow…, then switch Blackhole on in System Settings › Privacy & Security › Accessibility.

You should see: when you open the menu again, the Permissions section is gone. Its top line says "No phone connected".

If not: open the two panes in System Settings yourself and switch Blackhole on.

If the top line says "Tailscale is off: only this Mac can connect", Tailscale is not running or not signed in on this Mac. Fix step 1.

## 7. Connect the iPhone

Open Blackhole on your iPhone.

You should see: the new Mac appears on its own, a few seconds later. Nothing needs typing: the Mac lets the iPhone in because Tailscale confirms it is an iPhone signed in as the same person as the Mac.

If not:

1. Check Tailscale is connected on the iPhone too.
2. In the new Mac's menu, "Link Automatically" must be on. If it is off, a new device needs the pairing link.
3. Read why the Mac refused: `grep refused ~/Library/Logs/Blackhole/hub.log`. Each line ends with the reason.
4. Use the pairing link: in the new Mac's menu choose Copy Pairing Link, then paste the link into Blackhole on the iPhone. This works for any device, even one on another Tailscale account. The link contains this Mac's pairing token: do not post it anywhere.

## 8. Optional: keep it awake with the lid closed

Only for a laptop. If you answered `y` in step 5, it is done. Otherwise:

```sh
scripts/enable-lid-awake.sh
```

It asks for the Mac's password once. It writes `/etc/sudoers.d/blackhole`, a rule that lets your user run only `pmset -a disablesleep 0` and `pmset -a disablesleep 1` as root, without a password.

You should see: `done: the menu bar app can now keep this Mac awake with the lid closed.` To check it any time, run `scripts/enable-lid-awake.sh --check`; it prints nothing and exits 0 when the rule works. In the Blackhole menu, the line under "Stay Awake with Lid Closed" now reads "On: keeps running and reachable when the lid closes".

If not: the line under the switch says why, for example "Needs one-time setup on the Mac". Open the menu again after running the script.

To undo it: `scripts/enable-lid-awake.sh --remove`.

## Done

The new Mac now starts Blackhole at every login. Repeat these steps for each Mac. The iPhone app's 7-day signing is still renewed by the first Mac only: keep that one set up (see [The 7-day signing window](../README.md#the-7-day-signing-window)).

To remove Blackhole from this Mac later, run `scripts/uninstall.sh` in the repo ([Uninstalling](../README.md#uninstalling)).
