# Wire protocol

How the iPhone app and the Mac app talk. The source of truth is the code: `Shared/Protocol/*.swift` (compiled into both apps), `Mac/App/HubRouter.swift` (what the Mac does with each request) and `Mac/App/HubControl.swift` (who is let in). This page is a reader's guide to them. When this page and the code disagree, the code wins.

Protocol version: `WireProtocol.version` is 1. Default port: 7870 (`WireProtocol.defaultPort`).

## Rules for changing it

- Phone and Mac must stay compatible across one version of the protocol. A new field on an existing type is optional, with a default, so an older peer still decodes it.
- A new method or event an older peer does not know is answered with `bad_request` ("Unknown request …"). Do not make either side depend on a new one without a fallback.
- `hello` carries the version. A different version is refused (see Errors).

## Connections

The phone opens WebSocket connections to the Mac, each starting with `hello`. `HelloParams.channel` says what the connection is for:

| `channel` | Used for |
|---|---|
| `control` | Requests, the `hub` event, toasts, the live field (`field.*`). The "main" connection. |
| `screen` | The live picture (binary messages), `screen.start`, `screen.feedback`, `screen.viewport`, `screen.transport`. |
| `audio` | The Mac's sound: `screen.audio` and the sound messages. |

Any other value is treated as `control`. Every channel passes the same check at `hello`.

The Mac listens on `127.0.0.1` and on its own Tailscale IPv4 address, and on its private LAN addresses only when `listenOnLAN` is true in `~/.blackhole/config.json` (off by default). It drops a connection from any other address before it speaks. A connection's address counts only on the listener it belongs to: a tailnet address only on the Tailscale address, a LAN address only on a LAN address, loopback only on `127.0.0.1`.

## Frames

Text WebSocket messages carry JSON. A request from the phone is a `ClientFrame`: `id` (optional integer), `method`, `params` (optional JSON). The Mac answers a `ServerFrame` with the same `id` and either `result` or `error`. A frame without an `id` is fire-and-forget: the Mac does its work and sends nothing back, not even an error. The Mac also sends events: a `ServerFrame` with `event` and `data` and no `id`.

Dates travel as integer milliseconds since 1970 (`WireCoding`). (`~/.blackhole/config.json` uses ISO 8601 instead; it is a file, not part of the wire.)

An error is `{code, message}`. Codes used by the Mac:

| `code` | Meaning |
|---|---|
| `unauthorized` | `hello` refused: the Mac does not accept this device. |
| `version` | `hello` carried a different `protocolVersion`. |
| `bad_request` | Missing or invalid parameters, an unknown method, or a request on the wrong channel. |
| `not_found`, `failed` | Declared in `WireError`; `failed` is also what other thrown errors become. |
| `accessibility` | The Mac has not allowed Accessibility. |
| `screen_recording` | The Mac has not allowed Screen Recording. |
| `screen_off` | The live screen is switched off in Blackhole. |
| `stopped` | Someone stopped the capture at the Mac: `screen.start` without `resume` and `screen.audio` start nothing (see "When the capture stops"). The message says how to start it again. |
| `changed` | `field.edit`: the field's text is no longer the one the edit was made on (see "The live field"). |
| `unsupported` | `field.edit`: the field can't be followed or written any more. |
| `no_udp` | The Mac speaks another version of the UDP transport. |

Before its `hello` succeeds, a connection can send exactly one `hello` and nothing else, and at most 16 KiB (`ClientConnection.helloLimit`): the Mac reads it piece by piece and closes the connection as soon as it passes that. Any other request gets `unauthorized` and the Mac closes the connection. At most 32 connections may wait for their `hello` at once, 8 from one address. A newcomer is never turned away for it: to make room the Mac closes the oldest waiting connection of the newcomer's own address when that holds 8, otherwise of the address that holds the most (`ClientConnection.toClose`). After it, a message may be up to 1 MiB (`HubServer.maximumMessageSize`).

## Who may connect

Decided at `hello`, for every channel, by `ConnectPolicy.decide` in `Mac/Server/TailnetGuard.swift`. The inputs are where the connection came from, whether `HelloParams.token` matches this Mac's pairing token (a constant-time comparison), the Mac's "Link Automatically" setting, and what Tailscale says about the device (`tailscale whois --json`).

1. A connection from an address that is not this Mac, the tailnet (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`) or, when `listenOnLAN` is on, a private LAN address, is refused, and so is one whose address doesn't belong to the listener it came in on (`ConnectPolicy.origin`).
2. A matching token is accepted from loopback, the tailnet or the LAN.
3. Without a matching token, only a tailnet connection can be accepted, and only when Tailscale answers with a node that:
   - belongs to the same Tailscale user as this Mac,
   - is not tagged,
   - reports its OS as `iOS` (compared case-insensitively; this covers iPhone and iPad),

   and either the "Link Automatically" setting is on (the default), or the node's stable id is among the devices this Mac linked before.
4. If Tailscale cannot answer, the connection is refused. A loopback or LAN connection without a token is always refused. What Tailscale said about a device is kept for a while, but forgotten as soon as Tailscale stops answering about this Mac or this Mac's account or tailnet address changes.

`HelloParams.platform` ("iOS") is informational. The Mac decides by what Tailscale says the OS is, not by this field.

A refusal is logged as `hub: refused <device> (<channel>) from <address>: <reason>`. The pairing token is never logged. The phone is told only `unauthorized`.

The `Authorization` header from older phones is no longer read.

## `hello`

`HelloParams`: `protocolVersion`, `channel`, `device` (a name for the log and the menu), `token?`, `appExpires?` (when the iPhone app's signing ends; control channel only), `platform?`.

Result, `HelloResult`: `{hub: HubInfo}`.

On the control channel, `appExpires` fills in the date the Mac has recorded only when it has none, and only when it lies in the future and at most 366 days ahead. A recorded date is never changed by a phone: any phone that gets in may report one, and a later one would put off renewing the phone this Mac installs on, an earlier one (another device, a wrong clock) would renew it at every check.

## `HubInfo`

The answer to `hello` and `mac.status`, and the data of the `hub` event. Fields that may be missing from an older Mac are optional.

| Field | Meaning |
|---|---|
| `macName`, `user`, `version`, `port` | The Mac's name, its account, the app version, its port. |
| `tailscaleName?`, `tailscaleIP?` | Its MagicDNS name and tailnet IPv4. |
| `screenRecording`, `accessibility` | Whether those permissions are allowed. |
| `renewal?` | `RenewalInfo`: when the iPhone app was installed and expires, the last try and its result, whether one is running, whether automatic renewal is on, who started the last try (`auto`, `menu`, `phone`, `manual`). |
| `clients` | How many phones are connected. |
| `screenSharing?` | The live screen is switched on (missing: on). |
| `privacyScreen?` | The lock is on. `privacyScreen` is the name on the wire; the apps call it Lock. |
| `id?` | This Mac's stable id (a UUID made once, kept in `~/.blackhole/config.json`). The phone keys a Mac by it. |
| `kind?` | `laptop`, or `desktop` when the Mac has no lid. |
| `model?`, `osVersion?` | For example "MacBook Air", "27.0". |
| `power?` | `PowerInfo`: `batteryPercent?` (missing on a desktop), `charging?`, `onAC`. |
| `lidClosed?` | Missing on a Mac without a lid. |
| `stayAwake?` | `StayAwakeInfo`: `enabled` (the setting, default on), `armed` (the one-time admin step is done), `active` (lid-close sleep is off right now), `note?` (why it is on but not active). |
| `load?` | `LoadInfo`: 1-minute load average, CPU count, memory pressure (`normal`, `warning`, `critical`). |
| `autoLink?` | Whether this Mac links devices on the same Tailscale account by itself. |
| `volume?`, `muted?` | The Mac's own output, as in `mac.levels`. Changing them does not change the sound the phone plays. |

The Mac pushes the `hub` event to every control connection when something a phone shows changes: the lock, the lid, the power source, staying awake, the output volume or mute, renewal, and the linking setting. Battery level and load are not pushed; ask `mac.status`.

## Methods

"Control", "screen" and "audio" are channels. Where no channel is named, the Mac does not check.

| Method | Params | Result | Notes |
|---|---|---|---|
| `hello` | `HelloParams` | `HelloResult` | See above. |
| `ping` | none | `OKResult` | |
| `mac.clock` | none | `{hostTime}` | Microseconds on the Mac's host clock, the clock capture times use. |
| `mac.status` | none | `HubInfo` | |
| `mac.levels` | `MacLevelsParams?` | `MacLevels` | `displayId?`, `volume?`, `muted?`, `brightness?` (0 to 1). With no parameters or nothing to set, it only reads. A phone setting `muted` on the output the lid muted takes over from the lid-closed mute. That mute, when the lid closes, mutes the output playing then (not one that becomes the default later), and when the lid opens unmutes only that output. |
| `mac.stayAwake` | `{enabled}` | `HubInfo` | The "stay awake with the lid closed" setting. |
| `mac.power` | `{action}` | `OKResult` | `displaySleep`, `displayWake`, `sleep`, `restart`, `shutDown`. For `sleep` the answer goes before the Mac sleeps. `restart` and `shutDown` ask the login window and need the Mac's Automation prompt allowed. |
| `mac.clipboard.get` | none | `{text?}` | The Mac's clipboard as plain text; `text` is missing when it holds none. |
| `mac.clipboard.set` | `{text}` | `OKResult` | `bad_request` if `text` is missing. |
| `mac.renew` | none | `OKResult` | Starts the renewal script on the Mac. |
| `mac.renewAuto` | `{enabled}` | `HubInfo` | Automatic renewal on or off. |
| `mac.permission` | `{kind}` | `OKResult` | `kind` is `screen` or `accessibility`: shows macOS's request or opens the right pane on the Mac. |
| `tailnet.peers` | none | `[TailnetPeer]` | The other Macs on the tailnet that are signed in as the same person: `name`, `dnsName?`, `ip` (IPv4), `online`. Tagged devices and devices that are not macOS are left out. Sorted by name. |
| `screen.sharing` | `{enabled}` | `HubInfo` | Live screen on or off. Off: nothing is captured and watching is refused. Turning it off also ends a stop made at the Mac. |
| `screen.privacy` | `{enabled}` | `HubInfo` | The lock. Works whether or not anyone is watching. It stays on through a restart of the app; if it can't go up when the app starts (Accessibility not yet allowed), it stays on in the config and goes up as soon as it can. Only the Mac's own mouse, trackpad and keyboard are held: events any program on the Mac posts pass, and screen captures show what is under the lock. |
| `screen.displays` | none | `[DisplayInfo]` | Each display and its Spaces. |
| `screen.space` | `ScreenSpaceParams` | `[DisplayInfo]` | `targetIndex`, or `step` (-1, +1), or `missionControl`. Needs Accessibility. The answer goes once the Mac has arrived. |
| `screen.start` | `ScreenStartParams` | `OKResult` | Screen channel. Starts the picture. Needs Screen Recording. `codec` is `hevc`, `h264` or `jpeg`; the Mac falls back in that order. While a stop made at the Mac holds it fails with `stopped`, unless `resume` is `true`, which ends that stop: send `resume` only when the person asks to start again. |
| `screen.stop` | none | `OKResult` | |
| `screen.feedback` | `ScreenFeedback` | none | Fire-and-forget, many a second, from the phone: what it decoded, tokens to acknowledge, a request for a refresh. |
| `screen.viewport` | `{displayId, visible?}` | `OKResult` | Sent after a zoom or pan settles; `visible` is a `ScreenRegion` (fractions of the display), missing for the whole display. The Mac answers only if the frame has an `id`. |
| `screen.transport` | `ScreenTransportParams` | `ScreenTransportResult` | Screen or audio channel only. Asks for the picture or the sound over UDP. An empty `versions` ends it. Types are in `Shared/Transport/TransportNegotiation.swift`. |
| `screen.audio` | `ScreenAudioParams?` | `MacAudioFormat` | Audio channel only. Starts the sound. No parameters means AAC-LC, untimed. Needs Screen Recording. Fails with `stopped` while a stop made at the Mac holds. |
| `screen.input` | `ScreenInputParams` | `OKResult` | See below. Needs Accessibility. |
| `field.follow` | `{enabled, field?}` | `OKResult` | Control channel only, like the next two. See "The live field". |
| `field.edit` | `{id, base, edit}` | `{revision}` | One change to the field's text, made on revision `base`. |
| `field.close` | `{id}` | `OKResult` | The phone's box for this field closed. |

## Input

`ScreenInputParams.action` is one of: `click`, `doubleClick`, `rightClick`, `move`, `drag`, `scroll`, `type`, `key`, `dragStart`, `dragMove`, `dragEnd`, `keyDown`, `keyUp`, `systemKey`.

- Positions (`x`, `y`, `toX`, `toY`) are fractions of the display, 0 to 1 from its top-left corner. `displayId` says which display. Scroll amounts `dx`, `dy` are in points.
- `click` with `clickCount` 2 or 3 is the second or third click of a run.
- `dragStart`, `dragMove`, `dragEnd` are a live drag. Any other input while one is under way ends it first.
- `type` types `text`, at most 1000 characters (Unicode scalars, `MacInput.longestText`); longer text is answered `bad_request`. `key` presses one named key (`return`, `escape`, `tab`, `delete`, `space`, the arrows, letters and digits) with `modifiers` (`cmd`, `shift`, `option`, `control`, `fn`).
- `keyDown`, `keyUp` (with `keyCode`, a macOS virtual key code, and `isRepeat?`) and `systemKey` (with `systemKey`: `brightnessUp`, `brightnessDown`, `keyboardBrightnessUp`, `keyboardBrightnessDown`, `missionControl`, `launchpad`, `playPause`, `next`, `previous`, `mute`, `volumeUp`, `volumeDown`, `eject`) are one key going down, coming up, or one press of a media or system key. `next` and `previous` are the fast-forward and rewind keys; `missionControl` and `launchpad` open Mission Control and the Apps view.
- The Mac answers `OKResult` once the input is queued, not once it is posted. Input from one connection is posted in exactly the order it arrived, whatever its kind. A missing Accessibility permission, an unknown key name, an unknown `systemKey` and a missing `keyCode` are still answered as errors at once.

Modifier keys are keys too (command 55 and 54, shift 56 and 60, option 58 and 61, control 59 and 62, fn 63, caps lock 57). The Mac keeps, per connection, the keys it holds (`HeldKeys`):

- A connection's held modifiers go on its other keys, clicks, drags and scrolls. `type` text is always typed plain, whatever is held: for a shortcut send `keyDown`/`keyUp`, or `key` with `modifiers`.
- A second `keyDown` for a key the connection already holds is a repeat. `isRepeat` for a key it does not hold does nothing, and so does a `keyUp` for one.
- A key is down on the Mac while any connection holds it: it goes down once and comes up once.
- When the connection closes, its input not yet posted is dropped, and every key it holds and every button it has down come up. After reconnecting, the phone sends `keyDown` again for anything still held.
- While a connection holds keys, the Mac sends it a WebSocket ping every 2 seconds, and closes it once nothing at all (a message, a ping or a pong) came from it for 8 seconds: a phone that went quiet holding a key lets go of it within seconds. A client must answer pings (`URLSessionWebSocketTask` does by itself).
- When the Mac app quits, every key and button a phone holds comes up first.
- Keys do not end a live drag (option pressed during a drag belongs to it). Caps lock is held, not latched.

## The live field

When a phone's own click lands in a text field on the Mac, the Mac sends that phone the field's text, tells it what changes, and types the phone's edits into the field. The types are in `Shared/Protocol/FieldText.swift`, the decisions in `Mac/Screen/FieldFollower.swift`. An older Mac answers `field.follow` with `bad_request`; the phone then leaves the feature out.

- `field.follow` with `enabled: true` asks for it, `false` ends it, and so does the connection closing. While no phone follows, the Mac observes nothing and has nothing switched on in any app.
- The `field` event opens a field on the phone whose click it was: `id`, `revision`, `text`, `selection?`, `app`, `multiline`. A second click in the same field opens it again. A connection has one field open: a click in another one opens that and ends the one before, so match every event by `id`.
- Positions and lengths are UTF-16 units. A `TextEdit` is `{start, length, text}`: `length` units from `start` replaced by `text`.
- `revision` goes up by one with each change, whoever made it. A change on the Mac or by another phone comes as an event with `edit`, made on the revision before. An edit the Mac applied is not sent back to its phone: the answer's `revision` stands for it. If the app made something else of it (a phone number put in form), the difference follows as the next revision.
- `field.edit` goes in only if `base` is the current revision and the field's text, read again just before, is still that text. Otherwise the change that happened goes out first, and then the request fails with `changed`: the phone moves its edit over that change (`TextEdit.rebased(over:)`) and sends it again.
- `unsupported`: the edit did not go in, or only its beginning did (the keyboard moved elsewhere on the Mac while it was typed), and the field is `gone`. The phone keeps its whole text. `bad_request`: the range is not in the text or cuts a character's surrogate pair, or the edit is too large; the field stays open.
- `gone: true` in an event: the field can't be followed any more (it closed, or the keyboard moved elsewhere).
- After a reconnect, send `field.follow` with `field`, the `id` the box still has open. The Mac sends the opening event for it with the text of now, or `gone`.
- An edit takes its turn with all phones' input (`screen.input`) and holds the input behind it until it has landed, for a limited time: about a second, and up to about five for the largest edit. Input sent after `field.edit` comes after it, so a `return` sends the finished text. Held modifiers do not go on it.
- Not offered: a password (its text is never read), a field that can't be changed, a terminal, a code editor on a page (Monaco, CodeMirror), a text over 100 KB (UTF-8), and a Chromium text of about 10,000 characters, where Chromium may have cut it. Nor a field whose app does not answer what kind it is. An edit's `text` is at most 16 KB; send a larger paste in parts.
- While the unlock window is up on a locked Mac, nothing is offered or written.
- In a field for one line on a web page, a new line becomes a space. In a Chromium app (Chrome, Electron) a new line is typed as Shift-Return, which does not send a chat message.

## Binary messages

Binary WebSocket messages carry the picture, the pointer and the sound. All numbers are big-endian. The first byte is the kind.

| Kind | Channel | What | Where it is defined |
|---|---|---|---|
| 0 | screen | One byte, "still here". Sent when nothing else went out for 20 ms. | `StreamKeepalive` |
| 1 | screen | A JPEG frame: 13-byte header (kind, display id, width, height, sequence), then JPEG. | `ScreenFrameHeader` |
| 2 | audio | AAC packets: 7-byte header (kind, sequence, packet count), then each packet with a 2-byte length. | `AudioPacketMessage` |
| 3 | screen | One HEVC or H.264 frame: 27-byte header, an optional region (16 bytes), optional parameter sets, then NAL units with 4-byte lengths. | `VideoFrameMessage` |
| 4 | screen | The Mac's pointer: display, x, y as Float32 fractions, visible, shape id (18 bytes). | `CursorPositionMessage` |
| 5 | screen | A pointer shape, sent once before positions refer to it: size, hot spot, PNG. | `CursorShapeMessage` |
| 6 | audio | Sound with its capture time, for phones that asked for timed sound. | `TimedAudioMessage` in `Shared/Audio/MacSoundTiming.swift` |

A frame carries a region only for a phone that asked for one with `screen.viewport`; an older phone would read those bytes as part of the frame. Read `Wire.swift` for the exact byte layout.

Over UDP, `screen.transport` moves the picture and the sound onto an encrypted UDP session. The session key is in `ScreenTransportResult.key`: never log it. The packet format is in `Shared/Transport/TransportWire.swift`.

## Events

| Event | Data | When |
|---|---|---|
| `hub` | `HubInfo` | To every control connection when something it shows changes. |
| `toast` | `{message, level}` | For example "Someone unlocked the Mac at its keyboard." (level `warning`). |
| `screen.stream` | `{framesPerSecond, maxFramesPerSecond, paused?}` | To a phone watching video, when the capture's frame rate changes, and to every phone watching, video or JPEG, when the capture stops or comes back. `paused` is absent while frames flow; otherwise it says why the picture is paused, with `framesPerSecond` 0 on video (see below). A phone should show that the picture is paused rather than a frozen frame, and treat a value it does not know as paused. |
| `field` | `FieldEvent` | To a phone that follows: its click opened a field, the field's text changed, or the field is gone. See "The live field". |
| `screen.spaces` | `[DisplayInfo]` | To the phones watching, when a display's current Space changes, whoever changed it. |

### When the capture stops

The capture can stop without a phone asking. What follows depends on why (`CaptureStop` and `StopAtTheMac` in `Mac/Screen/CaptureRecovery.swift`). Phones on video and phones on JPEG both get `screen.stream` with `paused`, and again without it when the capture is back. A phone on JPEG gets `framesPerSecond` equal to `maxFramesPerSecond`, as JPEG has no frame-rate limit to tell.

- **No display to capture** (the lid closed, the display slept or went away): `paused` is `"noDisplay"`. The phones keep their connections while it is down. The Mac starts the picture and the sound again by itself once a display may be back (the Mac woke, the displays changed, the lid opened), and the picture also when a phone watching it sets up UDP again; it sends `screen.stream` again without `paused`, and the picture comes back from a keyframe. When the sound starts again, phones getting Opus over UDP carry on, but phones getting AAC over the WebSocket have their sound connection closed, so they ask again (`screen.audio`) and get the new encoder's format.
- **Stopped by someone at the Mac** (macOS's own screen-recording control): `paused` is `"stopped"`. Whichever stream reported it, picture or sound, every capture the Mac runs stops at once with it, every display's picture (video and JPEG) and the sound, and each is held as stopped: the phones watching get `paused: "stopped"`, and every phone keeps its connection. The Mac remembers this stop for as long as it runs, for the picture and the sound together. Phones leaving and reconnecting, UDP set up again, the Mac waking, the lid and display changes all leave it. While it holds, no capture starts by itself, and `screen.start` without `resume` and every `screen.audio` fail with `stopped` and start nothing. A start, restart or change of settings under way when the stop comes is stopped as soon as ScreenCaptureKit answers, and its phones are held as stopped with the rest; a `screen.start` whose video encoder didn't start then fails with `stopped` rather than fall back to JPEG, and a `screen.audio` waiting on a sound capture that was starting fails with `stopped`. It ends only with `screen.start` with `resume: true`, or when the live screen is turned off and on (`screen.sharing`). A `resume` ends it for every phone but starts only the resuming phone's stream, which every phone watching the same display the same way (video or JPEG) shares. Every other stream stays held as stopped and its phones keep `paused: "stopped"`; the Mac starts it again when one of them sends `screen.start`, which no longer needs `resume`. Once the resuming phone's picture has started, sound held for phones still listening starts again by itself, as after a "no display" pause: phones getting Opus over UDP carry on, and phones getting AAC over the WebSocket have their sound connection closed and ask again. A phone whose `screen.audio` was refused asks again itself. A phone sends `resume` only when its person asks to start again, never when it reconnects by itself. A phone that does not know `resume` shows the error's message and can only be helped by turning the live screen off and on, in this Mac's menu in the app.
- **Any other reason**: the Mac does not start that capture again by itself. It closes the screen connections of the phones watching that stream, or the sound connections of the phones listening, and starts the capture again when a phone asks again on a new connection (`screen.start`, `screen.audio`). A phone that still wants the picture or the sound is expected to connect again and ask, waiting longer after each try that fails. The iPhone app does so for the sound a few seconds after its connection closes, and for the picture once nothing has come for 3 seconds while the app is in front and wants the picture.

## Finding Macs

This is how the phone is expected to use the protocol; it is phone-side behaviour and this page does not check it against the iPhone code. The phone asks one connected Mac for `tailnet.peers`, then tries `hello` without a token on each peer it does not know, on the default port. A peer that answers is a Mac running Blackhole and joins the list by its `HubInfo.id`.
