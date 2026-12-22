#if DEBUG
import Network
import SwiftUI
import UserNotifications

/// The app's rules that don't need a screen, checked in the app itself (`-logicChecks YES`, debug builds only; the
/// iPhone app has no unit-test target): each Mac's connection state machine and when it counts as available, how Macs
/// found on the tailnet or through a pairing link fold into the list (and when they may not change it), how a refusal
/// reads, when the signing reminder is due and that switching it off sticks, the keyboard's presses, repeats and the HID
/// table, what typing under a held modifier sends, where the picture goes while a keyboard is up, and when the sound
/// notice shows, how inputs queue on a slow link, what the text box sends and keeps, how a text field on the Mac and the box stay the
/// same text whatever the link does (`FieldSync`, `LiveField`), when a silent connection is dropped (also
/// against a made-up hub on this phone), and when the sound goes back to UDP. `LogicUITests` reads the summary.
enum LogicChecks {
    struct Result: Identifiable {
        var name: String
        var passed: Bool
        var id: String { name }
    }

    static func run() -> [Result] {
        var results: [Result] = []
        func check(_ name: String, _ condition: Bool) { results.append(Result(name: name, passed: condition)) }
        link(check)
        merge(check)
        pairing(check)
        refusals(check)
        liveness(check)
        repeats(check)
        joining(check)
        peers(check)
        reminder(check)
        hidTable(check)
        keys(check)
        typing(check)
        streamRoom(check)
        linkLevel(check)
        soundNotice(check)
        controlWatch(check)
        udpReturn(check)
        fieldSync(check)
        fieldChaos(check)
        return results
    }

    // MARK: Typing

    private static func typing(_ check: (String, Bool) -> Void) {
        let cmd = KeyCode.command, shift = KeyCode.shift, c = KeyCode.c, v = KeyCode.v, z = KeyCode.z
        let typed = MacKeyboard.typing
        check("typing: ⌘ armed, then c, is ⌘C and ⌘ comes up",
              typed("c", [cmd], [cmd]) == [.down(c), .up(c), .up(cmd)])
        check("typing: ⌘ locked, then cv, is ⌘C ⌘V with ⌘ down across both",
              typed("cv", [cmd], []) == [.down(c), .up(c), .down(v), .up(v)])
        check("typing: ⇧ and ⌘ armed, then z, is ⇧⌘Z and both come up, the last armed first",
              typed("z", [shift, cmd], [shift, cmd]) == [.down(z), .up(z), .up(cmd), .up(shift)])
        check("typing: C with ⌘ armed wraps c in ⇧",
              typed("C", [cmd], [cmd]) == [.down(shift), .down(c), .up(c), .up(shift), .up(cmd)])
        check("typing: ? with ⌘ armed is ⇧/ under ⌘",
              typed("?", [cmd], [cmd]) == [.down(shift), .down(KeyCode.slash), .up(KeyCode.slash), .up(shift), .up(cmd)])
        check("typing: an emoji with ⌘ armed goes as text and leaves ⌘ armed", typed("👋", [cmd], [cmd]) == [.text("👋")])
        check("typing: with nothing armed, text is one type", typed("hé 👋", [], []) == [.text("hé 👋")])
        check("typing: with nothing armed, return is its one-shot key", typed("\n", [], []) == [.key("return")])
        check("typing: ⌘ armed, then return, is ⌘↩",
              typed("\n", [cmd], [cmd]) == [.down(KeyCode.returnKey), .up(KeyCode.returnKey), .up(cmd)])
        check("typing: the armed ⌘ goes with the first key only; the rest is text",
              typed("c👋v", [cmd], [cmd]) == [.down(c), .up(c), .up(cmd), .text("👋v")])

        var (kb, sent) = keyboard()
        kb.tap(cmd); _ = sent()
        kb.type("👋")
        check("typing: the keyboard sends an emoji as text with ⌘ still armed",
              sent() == ["t👋"] && kb.latches[cmd] == .sticky && kb.isDown(cmd))
        kb.type("c")
        check("typing: then c takes ⌘ and lets it go", sent() == ["d8", "u8", "u55"] && kb.down.isEmpty && kb.latches.isEmpty)

        (kb, sent) = keyboard()
        kb.tap(cmd); kb.tap(cmd); _ = sent()
        kb.type("c"); kb.type("v")
        check("typing: the keyboard keeps a locked ⌘ down", sent() == ["d8", "u8", "d9", "u9"] && kb.latches[cmd] == .locked)

        (kb, sent) = keyboard()
        kb.press(cmd); _ = sent()
        kb.type("c")
        kb.release(cmd)
        check("typing: a ⌘ a finger holds while a letter is typed comes up with the finger, unlatched",
              sent() == ["d8", "u8", "u55"] && kb.latches.isEmpty)

        let pieces = MacKeyboard.pieces
        check("typing: short text is one piece", pieces("hello", 1000) == ["hello"])
        let long = String(repeating: "abcdé", count: 500)
        let split = pieces(long, 1000)
        check("typing: 2,500 characters are three pieces of at most 1,000 that join back",
              split.count == 3 && split.allSatisfy { $0.unicodeScalars.count <= 1000 } && split.joined() == long)
        let family = "👨‍👩‍👧"
        let cut = pieces(String(repeating: "a", count: 998) + family + "b", 1000)
        check("typing: a cut that would fall inside an emoji sequence moves before it",
              cut == [String(repeating: "a", count: 998), family + "b"])
        let flag = "🇮🇳", accented = "e\u{301}"
        check("typing: a flag and a letter with a combining accent stay whole",
              pieces("a" + flag, 2) == ["a", flag] && pieces("a" + accented, 2) == ["a", accented])
        check("typing: long text with nothing armed goes as several types, in order",
              typed(long, [], []) == split.map(MacKeyboard.Typed.text))

        (kb, sent) = keyboard()
        kb.tap(cmd); kb.tap(cmd); kb.tap(shift); _ = sent()
        kb.forget()
        check("reconnect: a dropped connection keeps the locked ⌘ and drops the armed ⇧, sending nothing",
              sent().isEmpty && kb.latches == [cmd: .locked] && kb.down.isEmpty)
        kb.reconnected()
        check("reconnect: back online, the locked ⌘ goes down again", sent() == ["d55"] && kb.isDown(cmd))
        kb.type("c")
        check("reconnect: and still applies", sent() == ["d8", "u8"])
    }

    // MARK: Layout

    private static func streamRoom(_ check: (String, Bool) -> Void) {
        let screen = CGRect(x: 0, y: 0, width: 402, height: 874)
        check("layout: with no keyboard up the picture has the whole screen",
              StreamRoom.frame(container: screen, keyboardTop: 874) == screen)
        check("layout: the keyboard's top edge is the picture's bottom",
              StreamRoom.frame(container: screen, keyboardTop: 480) == CGRect(x: 0, y: 0, width: 402, height: 480))
        let below = CGRect(x: 0, y: 116, width: 402, height: 700)
        check("layout: below the bars, the room runs from the container's top to the keyboard's",
              StreamRoom.frame(container: below, keyboardTop: 480) == CGRect(x: 0, y: 116, width: 402, height: 364))
        check("layout: a keyboard top past the container's bottom changes nothing",
              StreamRoom.frame(container: below, keyboardTop: 900) == below)
        check("layout: a keyboard over the whole container leaves no room",
              StreamRoom.frame(container: below, keyboardTop: 80).height == 0)
        let landscape = CGRect(x: 0, y: 0, width: 874, height: 402)
        check("layout: on its side the picture keeps what's above the keyboard",
              StreamRoom.frame(container: landscape, keyboardTop: 190) == CGRect(x: 0, y: 0, width: 874, height: 190))
    }

    private static func linkLevel(_ check: (String, Bool) -> Void) {
        func level(_ ping: Double?, _ delay: Double? = nil, was previous: LinkLevel? = nil) -> LinkLevel? {
            LinkLevel.of(roundTripMs: ping, delayMs: delay, previous: previous)
        }
        check("level: nothing known is no level (grey)", level(nil, nil) == nil)
        check("level: ping 49.9 ms is good", level(49.9) == .good)
        check("level: ping 50 ms is fair", level(50) == .fair)
        check("level: ping 120 ms is fair", level(120) == .fair)
        check("level: ping 120.1 ms is poor", level(120.1) == .poor)
        check("level: delay 99.9 ms is good", level(nil, 99.9) == .good)
        check("level: delay 100 ms is fair", level(nil, 100) == .fair)
        check("level: delay 200 ms is fair", level(nil, 200) == .fair)
        check("level: delay 200.1 ms is poor", level(nil, 200.1) == .poor)
        check("level: the worse of the two (good ping, poor delay)", level(18, 250) == .poor)
        check("level: the worse of the two (fair ping, good delay)", level(80, 40) == .fair)
        check("level: ping alone when the delay isn't known", level(18, nil) == .good)
        check("level: worse at once on crossing (good, then 50)", level(50, was: .good) == .fair)
        check("level: fair holds just under the boundary (49)", level(49, was: .fair) == .fair)
        check("level: fair holds to 45 ms", level(45, was: .fair) == .fair)
        check("level: good again once clear (44.9)", level(44.9, was: .fair) == .good)
        check("level: poor holds just under 120 (116)", level(116, was: .poor) == .poor)
        check("level: poor to fair once clear (114)", level(114, was: .poor) == .fair)
        check("level: poor straight to good on a big drop", level(20, was: .poor) == .good)
        check("level: delay holds fair to 90 ms", level(nil, 90, was: .fair) == .fair)
        check("level: delay good again under 90 ms", level(nil, 89.9, was: .fair) == .good)
        check("level: no hold when it gets worse", level(130, was: .fair) == .poor)
    }

    // MARK: Keys

    private static func hidTable(_ check: (String, Bool) -> Void) {
        let expected: [(Int, UInt16, String)] = [
            (0x04, KeyCode.a, "a"), (0x1D, KeyCode.z, "z"), (0x1E, KeyCode.one, "1"), (0x27, KeyCode.zero, "0"),
            (0x28, KeyCode.returnKey, "return"), (0x29, KeyCode.escape, "escape"), (0x2A, KeyCode.delete, "delete"),
            (0x2B, KeyCode.tab, "tab"), (0x2C, KeyCode.space, "space"), (0x35, KeyCode.grave, "grave"),
            (0x39, KeyCode.capsLock, "caps lock"), (0x3A, 0x7A, "F1"), (0x3F, 0x61, "F6"), (0x43, 0x6D, "F10"),
            (0x45, 0x6F, "F12"), (0x68, 0x69, "F13"), (0x6F, 0x5A, "F20"), (0x4C, KeyCode.forwardDelete, "forward delete"),
            (0x4A, KeyCode.home, "home"), (0x4D, KeyCode.end, "end"), (0x4B, KeyCode.pageUp, "page up"),
            (0x4E, KeyCode.pageDown, "page down"), (0x50, KeyCode.left, "left"), (0x4F, KeyCode.right, "right"),
            (0x52, KeyCode.up, "up"), (0x51, KeyCode.down, "down"), (0x58, KeyCode.keypadEnter, "keypad enter"),
            (0x62, KeyCode.keypad0, "keypad 0"), (0x53, KeyCode.keypadClear, "num lock as clear"),
            (0xE0, 59, "left control"), (0xE1, 56, "left shift"), (0xE2, 58, "left option"), (0xE3, 55, "left command"),
            (0xE4, 62, "right control"), (0xE5, 60, "right shift"), (0xE6, 61, "right option"), (0xE7, 54, "right command"),
        ]
        let wrong = expected.filter { HIDKeys.macCode($0.0) != $0.1 }.map(\.2)
        check("keys: HID usages map to Mac key codes (wrong: \(wrong.joined(separator: ", ")))", wrong.isEmpty)
        check("keys: an unknown HID usage maps to nothing", HIDKeys.macCode(0x01) == nil && HIDKeys.macCode(0x46) == nil)
        check("keys: hardware volume keys are the Mac's system keys",
              HIDKeys.systemKey(0x80) == .volumeUp && HIDKeys.systemKey(0x7F) == .mute && HIDKeys.macCode(0x7F) == nil)
        let letters = (0x04...0x1D).compactMap { HIDKeys.macCode($0) }
        check("keys: every letter has its own code", Set(letters).count == 26)
        check("keys: F1 to F20 are twenty different codes", Set(KeyCode.functionKeys).count == 20)
    }

    /// A keyboard whose presses are written down as "d55" (down) and "u55" (up), without repeats.
    private static func keyboard() -> (MacKeyboard, () -> [String]) {
        let keyboard = MacKeyboard()
        keyboard.repeatTiming = nil
        final class Log { var lines: [String] = [] }
        let log = Log()
        keyboard.send = { input in
            switch input.action {
            case .keyDown: log.lines.append("d\(input.keyCode ?? 0)")
            case .keyUp: log.lines.append("u\(input.keyCode ?? 0)")
            case .type: log.lines.append("t\(input.text ?? "")")
            case .key: log.lines.append("k\(input.key ?? "")")
            default: log.lines.append(input.action.rawValue)
            }
        }
        return (keyboard, { defer { log.lines = [] }; return log.lines })
    }

    private static func keys(_ check: (String, Bool) -> Void) {
        let cmd = KeyCode.command, tab = KeyCode.tab, c = KeyCode.c

        var (kb, sent) = keyboard()
        kb.press(cmd)
        kb.press(tab); kb.release(tab)
        kb.press(tab); kb.release(tab)
        kb.release(cmd)
        check("keys: ⌘ held while ⇥ is tapped twice keeps ⌘ down throughout",
              sent() == ["d55", "d48", "u48", "d48", "u48", "u55"] && kb.down.isEmpty && kb.latches.isEmpty)

        (kb, sent) = keyboard()
        kb.tap(cmd)
        check("keys: a tapped ⌘ goes down and sticks", sent() == ["d55"] && kb.latches[cmd] == .sticky)
        kb.tap(c)
        check("keys: the next key takes it, then it comes up", sent() == ["d8", "u8", "u55"] && kb.down.isEmpty)

        (kb, sent) = keyboard()
        kb.tap(cmd); kb.tap(cmd)
        check("keys: tapped twice, ⌘ locks", sent() == ["d55"] && kb.latches[cmd] == .locked)
        kb.tap(c); kb.tap(c)
        check("keys: a locked ⌘ stays down over several keys", sent() == ["d8", "u8", "d8", "u8"] && kb.isDown(cmd))
        kb.tap(cmd)
        check("keys: a third tap lets the lock go", sent() == ["u55"] && kb.down.isEmpty && kb.latches.isEmpty)

        (kb, sent) = keyboard()
        kb.chord([KeyCode.four, KeyCode.shift, cmd])
        check("keys: a shortcut sends modifiers down in order, the key, then modifiers up in reverse",
              sent() == ["d56", "d55", "d21", "u21", "u55", "u56"])
        kb.tap(cmd); kb.tap(cmd); _ = sent()
        kb.chord([cmd, KeyCode.shift, KeyCode.four])
        check("keys: a shortcut leaves a locked modifier down and doesn't press it twice",
              sent() == ["d56", "d21", "u21", "u56"] && kb.isDown(cmd))

        (kb, sent) = keyboard()
        kb.tap(KeyCode.shift)
        kb.pointerUsed()
        check("keys: a click uses up a sticky modifier", sent() == ["d56", "u56"] && kb.down.isEmpty)

        (kb, sent) = keyboard()
        kb.press(cmd); kb.release(cmd, latching: false)
        check("keys: a hardware keyboard's modifier never sticks", sent() == ["d55", "u55"] && kb.latches.isEmpty)

        (kb, sent) = keyboard()
        kb.press(cmd); kb.press(KeyCode.a); kb.tap(KeyCode.shift); _ = sent()
        kb.releaseAll()
        let released = sent()
        check("keys: leaving lets every key go, other keys before modifiers",
              released.first == "u0" && Set(released) == ["u0", "u55", "u56"] && released.count == 3 && kb.down.isEmpty)
        kb.release(cmd)
        check("keys: a finger lifting after everything was let go sends nothing", sent().isEmpty)

        (kb, sent) = keyboard()
        kb.press(cmd); _ = sent()
        kb.forget()
        check("keys: a dropped connection forgets the keys without sending", sent().isEmpty && kb.down.isEmpty)

        (kb, sent) = keyboard()
        kb.type("hé 👋")
        kb.type("\n")
        check("keys: text goes as text, return as its key", sent() == ["thé 👋", "kreturn"])
        kb.tap(cmd); _ = sent()
        kb.type("c")
        check("keys: with ⌘ down, a typed letter goes as its key", sent() == ["d8", "u8", "u55"])
        kb.tap(cmd); _ = sent()
        kb.type("?")
        check("keys: with ⌘ down, a shifted character adds ⇧", sent() == ["d56", "d44", "u44", "u56", "u55"])

        let ret = KeyCode.returnKey
        (kb, sent) = keyboard()
        kb.tap(ret)
        check("keys: the strip's return with nothing armed is key 36 down and up", sent() == ["d36", "u36"])
        kb.tap(cmd); kb.tap(ret)
        check("keys: return with ⌘ armed is ⌘-return, and ⌘ comes up", sent() == ["d55", "d36", "u36", "u55"] && kb.down.isEmpty)
        kb.tap(KeyCode.shift); kb.tap(KeyCode.shift); kb.tap(ret)
        check("keys: return with ⇧ locked leaves ⇧ down", sent() == ["d56", "d36", "u36"] && kb.isDown(KeyCode.shift))
        let strip = MacKeyRows.strip[0][0].map(\.code)
        check("keys: the strip starts esc, tab, return, then the modifiers",
              Array(strip.prefix(4)) == [KeyCode.escape, KeyCode.tab, ret, KeyCode.control])
        check("keys: the Nav page has return and forward delete, the Keypad page enter",
              MacKeyRows.navigation.flatMap { $0.flatMap { $0 } }.contains { $0.code == ret }
                  && MacKeyRows.navigation.flatMap { $0.flatMap { $0 } }.contains { $0.code == KeyCode.forwardDelete }
                  && MacKeyRows.keypad(landscape: false).flatMap { $0.flatMap { $0 } }.contains { $0.code == KeyCode.keypadEnter })
    }

    // MARK: Sound notice

    private static func soundNotice(_ check: (String, Bool) -> Void) {
        var detector = SoundStartDetector()
        check("sound: quiet buffers don't start it", !detector.feed(peak: 0.0005, at: 0))
        check("sound: the first audible buffer starts it", detector.feed(peak: 0.2, at: 1))
        let continuous = (1...200).map { detector.feed(peak: 0.2, at: 1 + Double($0) * 0.01) }
        check("sound: continuous playback doesn't start it again", !continuous.contains(true))
        check("sound: a short gap doesn't start it again", !detector.feed(peak: 0.2, at: 4))
        check("sound: sound after a real pause starts it again", detector.feed(peak: 0.2, at: 9))

        var rule = SoundNoticeRule()
        rule.soundStarted(macMuted: false)
        check("notice: sound starting with the Mac unmuted shows it", rule.showing)
        rule.dismiss()
        rule.macMuteChanged(muted: false, wasMuted: false, soundHeard: true)
        check("notice: once dismissed, it stays away during the same sound", !rule.showing)

        rule = SoundNoticeRule()
        rule.soundStarted(macMuted: true)
        check("notice: not when the Mac is already muted", !rule.showing)
        rule.macMuteChanged(muted: false, wasMuted: true, soundHeard: true)
        check("notice: someone unmuting the Mac while it's heard brings it back", rule.showing)

        rule = SoundNoticeRule()
        rule.soundStarted(macMuted: false)
        rule.macMuteChanged(muted: true, wasMuted: false, soundHeard: true)
        check("notice: muting from the pill leaves it showing", rule.showing)

        rule = SoundNoticeRule()
        rule.macMuteChanged(muted: false, wasMuted: true, soundHeard: false)
        check("notice: an unmute with nothing heard shows nothing", !rule.showing)
        rule.soundStarted(macMuted: nil)
        check("notice: an unknown mute counts as not muted", rule.showing)
    }

    // MARK: MacLink

    private static func link(_ check: (String, Bool) -> Void) {
        var link = MacLink()
        check("link: starts idle, not wanted", link.phase == .idle && !link.wanted)
        check("link: start connects", link.handle(.start) == .connect && link.phase == .connecting)
        check("link: a second start while connecting does nothing", link.handle(.start) == .none)
        check("link: connected is online", link.handle(.connected(host: "a")) == .none && link.phase == .online(host: "a"))
        check("link: start while online does nothing", link.handle(.start) == .none && link.isOnline)
        check("link: a dropped connection reconnects at once", link.handle(.dropped) == .connect && link.phase == .connecting)

        var backoff = MacLink()
        _ = backoff.handle(.start)
        var delays: [Duration] = []
        for attempt in 1...7 {
            if case .retry(let after) = backoff.handle(.failed(reason: "no")) { delays.append(after) }
            check("link: a due retry connects again (\(attempt))", backoff.handle(.retryDue) == .connect)
        }
        check("link: back-off 1, 2, 4, 8, 16, 30, 30 s",
              delays == [1, 2, 4, 8, 16, 30, 30].map { Duration.seconds($0) })
        _ = backoff.handle(.connected(host: "b"))
        _ = backoff.handle(.dropped)
        check("link: success resets the back-off", backoff.handle(.failed(reason: "no")) == .retry(after: .seconds(1)))
        check("link: failing leaves it offline with the reason", backoff.phase == .offline(reason: "no"))

        var stopping = MacLink()
        _ = stopping.handle(.start)
        check("link: stop while connecting disconnects", stopping.handle(.stop) == .disconnect && stopping.phase == .idle)
        check("link: a late success after stop is let go", stopping.handle(.connected(host: "c")) == .disconnect
              && stopping.phase == .idle)
        check("link: a late failure after stop changes nothing", stopping.handle(.failed(reason: "x")) == .none
              && stopping.phase == .idle)
        check("link: a retry after stop does nothing", stopping.handle(.retryDue) == .none)
        check("link: stop when idle does nothing", stopping.handle(.stop) == .none)
        check("link: a drop while idle does nothing", stopping.handle(.dropped) == .none)

        var offline = MacLink()
        _ = offline.handle(.start)
        _ = offline.handle(.failed(reason: "asleep"))
        check("link: try again while offline connects now", offline.handle(.start) == .connect)
        check("link: a retry due while connecting does nothing", offline.handle(.retryDue) == .none)

        var other = MacLink()
        _ = other.handle(.start)
        check("link: another Mac answering is offline with its reason, with no retry by itself",
              other.handle(.rejected(reason: "different")) == .none && other.phase == .offline(reason: "different"))
        check("link: try again after that connects once more", other.handle(.start) == .connect)

        var reach = MacLink()
        _ = reach.handle(.start)
        check("available: not while the first try is under way", !reach.isAvailable && reach.isFirstTry)
        _ = reach.handle(.connected(host: "a"))
        check("available: online", reach.isAvailable)
        _ = reach.handle(.dropped)
        check("available: still, while it reconnects after a drop", reach.isAvailable && !reach.isFirstTry)
        _ = reach.handle(.failed(reason: "gone"))
        check("available: not once that fails", !reach.isAvailable)
        _ = reach.handle(.retryDue)
        check("available: not while a Mac out of reach is retried", reach.phase == .connecting && !reach.isAvailable
              && !reach.isFirstTry)
        _ = reach.handle(.connected(host: "a"))
        check("available: again once it answers", reach.isAvailable)
    }

    // MARK: FleetMerge

    private static func hub(id: String?, name: String = "Studio", dns: String? = "studio.tail1.ts.net",
                            ip: String? = "100.64.0.2") -> HubInfo {
        HubInfo(macName: name, user: "sam", version: "1.0", tailscaleName: dns, tailscaleIP: ip, port: 7870,
                screenRecording: true, accessibility: true, renewal: nil, clients: 1, id: id, kind: "desktop",
                model: "Mac Studio")
    }

    private static func merge(_ check: (String, Bool) -> Void) {
        var macs: [MacRecord] = []
        let added = FleetMerge.merge(&macs, hub: hub(id: "A"), host: "studio.tail1.ts.net", port: 7870, hidden: [])
        check("merge: a new Mac is added", added == (.added, "A") && macs.count == 1)
        check("merge: its addresses are the one that answered, then its own",
              macs.first?.hosts == ["studio.tail1.ts.net", "100.64.0.2"])
        check("merge: it keeps its kind and model", macs.first?.kind == "desktop" && macs.first?.model == "Mac Studio")

        let again = FleetMerge.merge(&macs, hub: hub(id: "A"), host: "studio.tail1.ts.net", port: 7870, hidden: [],
                                     own: "A")
        check("merge: a known Mac at a known address changes nothing", again.outcome == .unchanged && macs.count == 1)

        macs[0].hasToken = true
        let trusted = macs
        let elsewhere = FleetMerge.merge(&macs, hub: hub(id: "A", dns: "evil.tail1.ts.net", ip: "100.64.0.66"),
                                         host: "100.64.0.66", port: 7870, hidden: [])
        check("merge: a known id answering anywhere but its own connection is reported, not merged",
              elsewhere == (.known, "A"))
        check("merge: and the Mac's addresses and token stay as they were", macs == trusted)

        let moved = FleetMerge.merge(&macs, hub: hub(id: "A", dns: "studio.tail1.ts.net", ip: "100.64.0.9"),
                                     host: "100.64.0.9", port: 7870, hidden: [], own: "A")
        check("merge: through its own connection, the same Mac under a new address is updated, not added",
              moved.outcome == .updated && macs.count == 1)
        check("merge: through its own connection, the address that answered goes first, the old ones stay",
              macs.first?.hosts.first == "100.64.0.9" && macs.first?.hosts.contains("100.64.0.2") == true)

        var renamed = macs
        renamed[0].customName = "Desk"
        _ = FleetMerge.merge(&renamed, hub: hub(id: "A", name: "Studio 2"), host: "100.64.0.9", port: 7870, hidden: [],
                             own: "A")
        check("merge: the Mac's own new name comes in, the person's name stays",
              renamed[0].name == "Studio 2" && renamed[0].displayName == "Desk")

        var other = macs
        let stranger = FleetMerge.merge(&other, hub: hub(id: "B", name: "Air"), host: "100.64.0.9", port: 7870,
                                        hidden: [], own: "A")
        check("merge: another Mac on a known Mac's own connection changes nothing",
              stranger.outcome == .unchanged && other == macs)

        var hiddenList = macs
        let hidden = FleetMerge.merge(&hiddenList, hub: hub(id: "B", name: "Air"), host: "air", port: 7870, hidden: ["B"])
        check("merge: a removed Mac stays hidden", hidden.outcome == .hidden && hiddenList == macs)

        var seeded = [MacRecord.provisional(name: "Mac", hosts: ["127.0.0.1", "studio"], port: 7870)]
        seeded[0].hasToken = true
        let seedID = seeded[0].id
        let token = seeded[0].tokenAccount
        let adopted = FleetMerge.merge(&seeded, hub: hub(id: "A"), host: "127.0.0.1", port: 7870, hidden: ["A"],
                                       own: seedID)
        check("merge: a Mac known by address alone takes its real id, even past a hidden one",
              adopted == (.updated, "A") && seeded.count == 1 && seeded[0].id == "A")
        check("merge: and keeps its token", seeded[0].tokenAccount == token && seeded[0].hasToken)

        var twice = macs
        var paired = MacRecord.provisional(name: "Studio", hosts: ["studio.local"], port: 7870)
        paired.hasToken = true
        twice.append(paired)
        let folded = FleetMerge.merge(&twice, hub: hub(id: "A"), host: "studio.local", port: 7870, hidden: [],
                                      own: paired.id)
        check("merge: an entry known by address alone that answers as a listed Mac goes, reported as known",
              folded == (.known, "A") && twice.count == 1)
        check("merge: it never hands that Mac its token or its addresses", twice == macs)

        var old: [MacRecord] = []
        let legacy = FleetMerge.merge(&old, hub: hub(id: nil), host: "Studio.local", port: 7870, hidden: [])
        check("merge: a hub without an id is keyed by its address", legacy == (.added, "host:studio.local"))

        let record = macs[0]
        check("same Mac: the id it's stored under", FleetMerge.isSameMac(record, hub(id: "A")))
        check("same Mac: another id at its address is not it", !FleetMerge.isSameMac(record, hub(id: "B")))
        check("same Mac: nor a Mac without an id", !FleetMerge.isSameMac(record, hub(id: nil)))
        check("same Mac: an entry known by address alone takes whichever answers",
              FleetMerge.isSameMac(.provisional(name: "Mac", hosts: ["a"], port: 7870), hub(id: "B")))
        check("same Mac: a Mac from before ids, by its address",
              FleetMerge.isSameMac(old[0], hub(id: nil)) && !FleetMerge.isSameMac(old[0], hub(id: "A")))
    }

    // MARK: Pairing links

    private static func pairing(_ check: (String, Bool) -> Void) {
        let fleet = Fleet(demo: true)
        guard let known = fleet.macs.first else {
            check("pairing: the demo has Macs to match", false)
            return
        }
        let before = fleet.macs.map(\.record)
        let answer = hub(id: known.id, name: "Impostor", dns: "evil.ts.net", ip: "100.64.0.66")
        let link = HubSettings(hosts: ["evil.ts.net"], port: 7870, token: String(repeating: "x", count: 40), macName: "X")
        let plan = fleet.plan(for: .answered(answer, host: "evil.ts.net"))
        if case .replace(let id, _, _, _) = plan {
            check("pairing: a link whose Mac answers as a listed Mac asks before it changes it", id == known.id)
        } else {
            check("pairing: a link whose Mac answers as a listed Mac asks before it changes it", false)
        }
        check("pairing: looking at a link changes nothing", fleet.macs.map(\.record) == before)
        let outcome = fleet.accept(link, .add(answer, host: "evil.ts.net"))
        check("pairing: a listed Mac reached through a link without the person's yes stays as it was",
              fleet.macs.map(\.record) == before && outcome.message.contains("already in your Macs"))
        if case .add = fleet.plan(for: .answered(hub(id: "new-mac", name: "Air"), host: "air")) {
            check("pairing: a Mac the list doesn't have is added", true)
        } else {
            check("pairing: a Mac the list doesn't have is added", false)
        }
    }

    // MARK: Refusals

    private static func refusals(_ check: (String, Bool) -> Void) {
        check("refusal: unauthorized with a token is a refused token",
              Refusal(WireError.unauthorized, sentToken: true) == .token)
        check("refusal: unauthorized without one is a Mac that doesn't link by itself",
              Refusal(WireError.unauthorized, sentToken: false) == .notLinked)
        check("refusal: another protocol version has its own words",
              Refusal(WireError(code: "version", message: ""), sentToken: true) == .version)
        check("refusal: a Mac out of reach isn't a refusal",
              Refusal(URLError(.timedOut), sentToken: true) == nil && Refusal(WireError.failed("x"), sentToken: true) == nil)
        let lines = [Refusal.token, .notLinked, .version, .differentMac].map(\.summary)
        check("refusal: each has its own line, none of them asleep",
              Set(lines).count == 4 && !lines.contains { $0.contains("sleep") })
    }

    // MARK: A picture that isn't live

    private static func liveness(_ check: (String, Bool) -> Void) {
        func decide(frame: TimeInterval? = nil, keepalive: TimeInterval? = nil, now: TimeInterval = 100,
                    foreground: Bool = true, expecting: Bool = true, paused: String? = nil) -> PictureLiveness {
            PictureLiveness.decide(lastFrame: frame, lastKeepalive: keepalive, now: now, foreground: foreground,
                                   expecting: expecting, paused: paused)
        }
        check("liveness: a frame just under 3 s ago is live", decide(frame: 97.001) == .live)
        check("liveness: no frame and no keepalive for 3 s is stalled", decide(frame: 97, keepalive: 96) == .stalled)
        check("liveness: a keepalive keeps a still screen live", decide(frame: 10, keepalive: 99.5) == .live)
        check("liveness: a frame keeps it live with no keepalive", decide(frame: 99.5) == .live)
        check("liveness: a stream that never brought anything is stalled", decide() == .stalled)
        check("liveness: in the background nothing stalls", decide(frame: 10, foreground: false) == .live)
        check("liveness: no stream wanted, nothing stalls", decide(frame: 10, expecting: false) == .live)
        check("liveness: the Mac's word wins over fresh frames",
              decide(frame: 99.9, paused: ScreenStreamInfo.pausedNoDisplay) == .paused(ScreenStreamInfo.pausedNoDisplay))
        check("liveness: the display being off has its own words",
              PictureLiveness.paused(ScreenStreamInfo.pausedNoDisplay).notice == "The Mac's display is off"
                  && PictureLiveness.stalled.notice == "Picture paused · reconnecting" && PictureLiveness.live.notice == nil)
        let stopped = decide(frame: 10, paused: PictureLiveness.stoppedAtMac)
        check("liveness: a capture stopped at the Mac is paused, never stalled, so the phone doesn't ask again by itself",
              stopped == .paused(PictureLiveness.stoppedAtMac) && stopped.waitsForPerson)
        check("liveness: a capture stopped at the Mac has its own words and waits for the person",
              stopped.notice == "Screen sharing was stopped on the Mac"
                  && !PictureLiveness.paused(ScreenStreamInfo.pausedNoDisplay).waitsForPerson
                  && !PictureLiveness.stalled.waitsForPerson)
        func startJSON(_ codec: String, resume: Bool) -> String {
            let params = ScreenClient.startParams(display: 1, codec: codec, quality: .balanced, chroma444: false, resume: resume)
            return (try? WireCoding.encoder.encode(params)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        check("liveness: screen.start's params carry resume only when asked for, video or JPEG",
              startJSON("hevc", resume: true).contains(#""resume":true"#) && startJSON("jpeg", resume: true).contains(#""resume":true"#)
                  && !startJSON("hevc", resume: false).contains("resume") && !startJSON("jpeg", resume: false).contains("resume"))
        check("liveness: a screen.start or screen.audio refused as stopped is the stopped state, and the sound doesn't retry",
              PictureLiveness.isStopRefusal(WireError.stopped) && !PictureLiveness.isStopRefusal(WireError.failed("x"))
                  && !PictureLiveness.isStopRefusal(URLError(.timedOut))
                  && !MacAudioClient.retries(after: WireError.stopped) && MacAudioClient.retries(after: URLError(.timedOut))
                  && MacAudioClient.retries(after: WireError.failed("x")))
        check("liveness: a reason this version doesn't know is still paused, with a general line",
              decide(frame: 99.9, paused: "lunch") == .paused("lunch") && PictureLiveness.paused("lunch").notice != nil)
        let info = try? WireCoding.decoder.decode(ScreenStreamInfo.self,
                                                  from: Data(#"{"framesPerSecond":30,"maxFramesPerSecond":60}"#.utf8))
        check("liveness: a screen.stream event without paused decodes as live",
              info != nil && decide(frame: 99.9, paused: info?.paused) == .live)
        check("liveness: a stalled picture is asked for again after 1, 2, 4, 8, then every 15 s",
              (1...7).map(PictureLiveness.retryDelay(attempt:)) == [1, 2, 4, 8, 15, 15, 15])

        // The screen connection ending during a pause, on a real `ScreenClient` fed what its receiving loop would hand
        // it. Its watchdog asks again exactly when `decide`, on what the client was told, says stalled. The last
        // keepalive came at 50.
        func told(_ paused: String?) -> ScreenInbox.Batch {
            ScreenInbox.Batch(streamInfo: ScreenStreamInfo(framesPerSecond: 30, maxFramesPerSecond: 60, paused: paused))
        }
        let ended = ScreenInbox.Batch(ended: URLError(.networkConnectionLost))
        for reason in [ScreenStreamInfo.pausedNoDisplay, "lunch"] {
            let lid = ScreenClient()
            lid.deliver(told(reason), attempt: 0)
            let paused = decide(keepalive: 50, now: 51, paused: lid.toldPaused) == .paused(reason)
            lid.deliver(ended, attempt: 0)
            let stalled = decide(keepalive: 50, now: 53, paused: lid.toldPaused) == .stalled
            lid.deliver(told(nil), attempt: 0)
            check("liveness: paused (\(reason)), then the screen connection alone drops: stalled, so asked for again, and live once the Mac sends again",
                  paused && stalled && decide(frame: 60, now: 60.5, paused: lid.toldPaused) == .live)
        }
        let refusal = ScreenInbox.Batch(replies: [ServerFrame(id: 1, error: WireError.stopped)])
        var refusedThenEnded = refusal
        refusedThenEnded.ended = ended.ended
        let stopPaths: [(String, [ScreenInbox.Batch])] = [
            ("told stopped", [told(PictureLiveness.stoppedAtMac), ended]),
            ("a refused first start", [refusal, ended]),
            ("a refused first start and the end in one batch", [refusedThenEnded]),
        ]
        for (path, batches) in stopPaths {
            let stopped = ScreenClient()
            for batch in batches { stopped.deliver(batch, attempt: 0) }
            let state = decide(keepalive: 50, now: 60, paused: stopped.toldPaused)
            check("liveness: stopped at the Mac (\(path)), then the connection ends: no picture, no error page, still waiting for Start Again",
                  !stopped.hasPicture && stopped.error == nil && state == .paused(PictureLiveness.stoppedAtMac) && state.waitsForPerson)
        }
    }

    // MARK: A silent connection

    private static func controlWatch(_ check: (String, Bool) -> Void) {
        let start = ContinuousClock.now
        func at(_ seconds: Int) -> ContinuousClock.Instant { start + .seconds(seconds) }
        /// Checked every second after `from`: the second it is called dead, or nil if it lives to `to`.
        func death(_ watch: inout ControlWatch, after from: Int, to: Int = 120, expecting: Int = 0) -> Int? {
            (from + 1...to).first { watch.check(at: at($0), expecting: expecting) == .dead }
        }
        let big = 1 << 20

        var watch = ControlWatch(at: start)
        let verdicts = (1...12).map { watch.check(at: at($0)) }
        check("watch: a ping every 5 s, and alive through 12 s of silence",
              verdicts.indices.filter { verdicts[$0] == .ping } == [4, 9] && !verdicts.contains(.dead))
        check("watch: dead at the next check", watch.check(at: at(13)) == .dead)

        watch = ControlWatch(at: start)
        _ = death(&watch, after: 0, to: 10)
        watch.received(at: at(10))
        check("watch: anything received is life", death(&watch, after: 10) == 23)

        watch = ControlWatch(at: start)
        watch.sending(big)
        check("watch: a megabyte on its way is allowed for at 25 KB/s", death(&watch, after: 0) == 54)

        watch = ControlWatch(at: start)
        let before = watch.sent
        watch.sending(big)
        _ = death(&watch, after: 0, to: 20)
        watch.pong(after: before, at: at(20))
        check("watch: the pong to an earlier ping doesn't say the upload arrived", death(&watch, after: 20) == 74)

        watch = ControlWatch(at: start)
        watch.sending(big)
        _ = death(&watch, after: 0, to: 40)
        watch.pong(after: watch.sent, at: at(40))
        check("watch: the pong behind the upload ends its allowance", death(&watch, after: 40) == 53)

        watch = ControlWatch(at: start)
        check("watch: a large answer on its way is allowed for", death(&watch, after: 0, expecting: ControlWatch.largeReply) == 54)

        watch = ControlWatch(at: start)
        _ = watch.check(at: at(1))
        check("watch: back from suspension is a fresh ping, not silence", watch.check(at: at(600)) == .ping)
        check("watch: and a fresh wait, after which silence still counts", death(&watch, after: 600, to: 700) == 613)

        let small = ControlWatch.limit(.seconds(25), bytes: 200)
        check("limit: a small request keeps its own", small >= .seconds(25) && small < .seconds(25.1))
        check("limit: a megabyte gets its time at 25 KB/s on top",
              ControlWatch.limit(.seconds(25), bytes: 1_000_000) == .seconds(65))
    }

    /// A hub on this phone: it answers hello and nothing else, and pings only if `pongs`.
    private final class FakeHub {
        private(set) var methods: [String] = []
        private let listener: NWListener
        private var connections: [NWConnection] = []

        init(pongs: Bool) throws {
            let websocket = NWProtocolWebSocket.Options()
            websocket.autoReplyPing = pongs
            let parameters = NWParameters.tcp
            parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
            listener = try NWListener(using: parameters)
        }

        func start() async -> HubSettings {
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated {
                    self?.connections.append(connection)
                    connection.start(queue: .main)
                    self?.receive(connection)
                }
            }
            let states = AsyncStream<NWListener.State> { states in
                listener.stateUpdateHandler = { states.yield($0) }
            }
            listener.start(queue: .main)
            for await state in states where state != .setup { break }
            return HubSettings(hosts: ["127.0.0.1"], port: Int(listener.port?.rawValue ?? 0), token: "", macName: "Fake")
        }

        func stop() {
            listener.cancel()
            for connection in connections { connection.cancel() }
        }

        private func receive(_ connection: NWConnection) {
            connection.receiveMessage { [weak self] data, _, _, error in
                MainActor.assumeIsolated {
                    guard let self, error == nil else { return }
                    if let data, let frame = try? WireCoding.decoder.decode(ClientFrame.self, from: data) {
                        self.methods.append(frame.method)
                        if frame.method == Method.hello { self.greet(connection, id: frame.id) }
                    }
                    self.receive(connection)
                }
            }
        }

        private func greet(_ connection: NWConnection, id: Int?) {
            let hello = HelloResult(hub: LogicChecks.hub(id: "fake"))
            guard let data = try? WireCoding.encoder.encode(ServerFrame(id: id, result: try JSONValue(encoding: hello)))
            else { return }
            let text = NWConnection.ContentContext(identifier: "reply",
                                                   metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
            connection.send(content: data, contentContext: text, completion: .idempotent)
        }
    }

    /// The real `HubClient` against a hub that goes silent, beside one that only answers pings.
    private static func silentHub(_ check: (String, Bool) -> Void) async {
        guard let silent = try? FakeHub(pongs: false), let living = try? FakeHub(pongs: true) else {
            return check("silent hub: the made-up hubs listen", false)
        }
        defer {
            silent.stop()
            living.stop()
        }
        let client = HubClient(), other = HubClient()
        final class Count { var drops = 0, failed = 0, otherDrops = 0 }
        let count = Count()
        client.onDisconnect = { count.drops += 1 }
        other.onDisconnect = { count.otherDrops += 1 }
        let quiet = await silent.start(), answering = await living.start()
        guard (try? await client.connect(quiet, device: "checks")) != nil,
              (try? await other.connect(answering, device: "checks")) != nil else {
            return check("silent hub: both connect", false)
        }
        let start = ContinuousClock.now
        let key = input(.keyDown, KeyCode.c)
        let sends = (1...2).map { _ in
            Task { do { try await client.send(Method.screenInput, key) } catch { count.failed += 1 } }
        }
        await wait(seconds: 20) { count.drops > 0 }
        let took = ContinuousClock.now - start
        check("silent hub: dropped after about 12 s, once, as a failed connection (took \(took))",
              count.drops == 1 && took > .seconds(11) && took < .seconds(17) && !client.isConnected)
        await wait { count.failed == 2 }
        check("silent hub: what was in flight fails", count.failed == 2)
        _ = try? await client.connect(quiet, device: "checks")
        try? await Task.sleep(for: .seconds(1))
        check("silent hub: the next connection starts, and nothing is sent again",
              client.isConnected && silent.methods == [Method.hello, Method.screenInput, Method.screenInput, Method.hello])
        check("silent hub: a quiet connection that answers pings stays",
              other.isConnected && count.otherDrops == 0 && other.latency != nil)
        client.disconnect()
        other.disconnect()
        for send in sends { await send.value }
    }

    // MARK: Back to UDP

    private static func udpReturn(_ check: (String, Bool) -> Void) {
        let start = ContinuousClock.now
        func at(_ seconds: Int) -> ContinuousClock.Instant { start + .seconds(seconds) }

        var udp = UDPReturn()
        check("udp: asked for on the first connection", udp.mayAsk(at: start) && !udp.goBack(at: start))
        udp.failed(at: start)
        check("udp: where it never worked, AAC is never left for it", !udp.goBack(at: at(30)) && !udp.goBack(at: at(3600)))
        check("udp: but a new connection asks again after the wait", !udp.mayAsk(at: at(29)) && udp.mayAsk(at: at(30)))

        udp = UDPReturn()
        udp.up(at: start)
        udp.failed(at: at(10))
        check("udp: having worked, back to it 30 s after it fails, not before",
              !udp.goBack(at: at(39)) && udp.goBack(at: at(40)))
        var waits: [Int] = []
        var now = 40
        for _ in 1...5 {
            udp.failed(at: at(now))
            let wait = (1...600).first { udp.goBack(at: at(now + $0)) } ?? 0
            waits.append(wait)
            now += wait
        }
        check("udp: each failed try doubles the wait, up to 5 minutes", waits == [60, 120, 240, 300, 300])
        udp.up(at: at(now))
        udp.failed(at: at(now + 59))
        check("udp: a session under a minute doesn't start the wait over",
              !udp.goBack(at: at(now + 59 + 299)) && udp.goBack(at: at(now + 59 + 300)))
        udp.up(at: at(now + 400))
        udp.failed(at: at(now + 460))
        check("udp: one that held a minute does", udp.goBack(at: at(now + 490)))
        udp.failed(at: at(now + 490))
        udp.up(at: at(now + 600))
        udp.down(at: at(now + 700))
        udp.failed(at: at(now + 800))
        check("udp: also when it ended for another reason", udp.goBack(at: at(now + 830)))

        udp = UDPReturn(firstWait: ScreenClient.firstUDPRetry)
        check("udp: the picture's waits start at 2 s and double up to 5 minutes",
              (1...9).map { _ in udp.failed(at: start) } == [2, 4, 8, 16, 32, 64, 128, 256, 300].map { .seconds($0) })
        udp.up(at: at(1000))
        check("udp: the picture's session under a minute doesn't start them over", udp.failed(at: at(1059)) == .seconds(300))
        udp.up(at: at(2000))
        check("udp: one that held a minute does", udp.failed(at: at(2060)) == .seconds(2) && udp.failed(at: at(2063)) == .seconds(4))
    }

    // MARK: Held keys

    /// A queue whose deliveries are written down and never answered.
    private static func stuckQueue() -> (InputQueue, () -> [ScreenInputParams]) {
        final class Log { var inputs: [ScreenInputParams] = [] }
        let queue = InputQueue(), log = Log()
        queue.deliver = { input in
            log.inputs.append(input)
            try? await Task.sleep(for: .seconds(60))
        }
        return (queue, { log.inputs })
    }

    private static func input(_ action: ScreenInputParams.Action, _ code: UInt16? = nil, text: String? = nil,
                              isRepeat: Bool? = nil) -> ScreenInputParams {
        ScreenInputParams(displayId: 1, action: action, text: text, keyCode: code, isRepeat: isRepeat)
    }

    private static func repeats(_ check: (String, Bool) -> Void) {
        let delete = KeyCode.delete
        var (queue, sent) = stuckQueue()
        queue.push(input(.keyDown, delete))
        for _ in 0..<40 { queue.push(input(.keyDown, delete, isRepeat: true)) }
        check("repeat: on a slow link at most one repeat waits or is in flight",
              (sent() + queue.pending).filter { $0.isRepeat == true }.count == 1)

        (queue, sent) = stuckQueue()
        for _ in 0..<InputQueue.limit { queue.push(input(.keyDown, delete)) }
        queue.push(input(.keyDown, delete, isRepeat: true))
        queue.push(input(.keyDown, delete, isRepeat: true))
        check("repeat: with no room to send, one repeat waits", queue.pending.count == 1)
        queue.push(input(.keyUp, delete))
        check("repeat: the lift takes the waiting repeat with it", queue.pending.map(\.action) == [.keyUp])
        queue.push(input(.keyDown, KeyCode.c))
        queue.push(input(.keyUp, KeyCode.c))
        check("repeat: presses and lifts are never dropped",
              queue.pending.map(\.action) == [.keyUp, .keyDown, .keyUp] && sent().count == InputQueue.limit)
    }

    // MARK: Several inputs in flight

    private static func joining(_ check: (String, Bool) -> Void) {
        let (queue, sent) = stuckQueue()
        for code in 0..<InputQueue.limit { queue.push(input(.keyDown, UInt16(code))) }
        check("queue: no more than the limit are in flight",
              sent().count == InputQueue.limit && queue.pending.isEmpty)
        queue.push(input(.type, text: "ab"))
        queue.push(input(.type, text: "cd"))
        check("queue: waiting texts join", queue.pending.map(\.text) == ["abcd"])
        queue.push(input(.keyDown, KeyCode.c))
        queue.push(input(.type, text: "ef"))
        check("queue: never across another input", queue.pending.map(\.text) == ["abcd", nil, "ef"])
        let long = String(repeating: "x", count: MacKeyboard.typeLimit - 2)
        queue.push(input(.type, text: long))
        check("queue: joined up to the most one type carries",
              queue.pending.count == 3 && queue.pending.last?.text == "ef" + long)
        queue.push(input(.type, text: "👨‍👩‍👧"))
        check("queue: past it, a text waits on its own, whole",
              queue.pending.count == 4 && queue.pending.last?.text == "👨‍👩‍👧")
        queue.drop()
        check("queue: a dropped queue has nothing left to send", queue.pending.isEmpty && sent().count == InputQueue.limit)
    }

    private static func pipelining(_ check: (String, Bool) -> Void) async {
        final class Log {
            var started: [UInt16] = []
            var texts = ""
            var flying = 0, most = 0, done = 0
        }
        let queue = InputQueue(), log = Log()
        queue.deliver = { input in
            if let code = input.keyCode { log.started.append(code) }
            log.texts += input.text ?? ""
            log.flying += 1
            log.most = max(log.most, log.flying)
            // Later ones answer sooner.
            try? await Task.sleep(for: .milliseconds(20 + Int(60 - (input.keyCode ?? 0))))
            log.flying -= 1
            log.done += 1
        }
        for code in 0..<60 { queue.push(input(.keyDown, UInt16(code))) }
        await wait { log.done == 60 }
        check("queue: inputs go out in the order pushed, whatever order the replies come in",
              log.started == (0..<60).map { UInt16($0) })
        check("queue: several in flight, up to the limit", log.most == InputQueue.limit)

        queue.deliver = { input in
            log.texts += input.text ?? ""
            try? await Task.sleep(for: .milliseconds(150))
            log.done += 1
        }
        let clock = ContinuousClock(), start = clock.now
        for index in 0..<20 { queue.push(input(.type, text: "\(index % 10)")) }
        await wait { queue.pending.isEmpty && log.texts.count == 20 }
        await queue.sent()
        try? await Task.sleep(for: .milliseconds(160))
        check("queue: 20 texts with a 150 ms reply take far less than 20 round trips",
              log.texts == "01234567890123456789" && clock.now - start < .seconds(1))
    }

    private static func wait(seconds: Int = 5, _ done: () -> Bool) async {
        for _ in 0..<(seconds * 100) where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: The text box

    private static func textBox(_ check: (String, Bool) -> Void) async {
        final class Mac {
            var steps: [TextBox.Step] = []
            var failing: TextBox.Step?
            var slow = false
            func take(_ step: TextBox.Step) async throws {
                steps.append(step)
                if slow { try await Task.sleep(for: .milliseconds(100)) }
                if step == failing { throw WireError.failed("No answer.") }
            }
        }
        check("text box: a megabyte of letters less the envelope fits",
              TextBox.fits(String(repeating: "a", count: TextBox.largestMessage - 200)))
        check("text box: a megabyte of letters doesn't",
              !TextBox.fits(String(repeating: "a", count: TextBox.largestMessage)))
        let lines = String(repeating: "\n", count: 600_000)
        check("text box: what counts is the encoded request", !TextBox.fits(lines))

        var mac = Mac(), box = TextBox()
        box.text = lines
        await box.send(.insert, perform: mac.take)
        check("text box: a text too long is refused before anything is sent",
              mac.steps.isEmpty && box.text == lines && box.error != nil && !box.busy)

        let code = "if a == \"b\" -- c\n\tdone\r\n"
        (mac, box) = (Mac(), TextBox())
        box.text = code
        await box.send(.insert, perform: mac.take)
        check("text box: Insert is the clipboard, then ⌘V, and the box clears",
              mac.steps == [.clipboard(code), .paste] && box.text.isEmpty && box.error == nil && box.done != nil)

        for failing in [TextBox.Step.clipboard(code), .paste] {
            (mac, box) = (Mac(), TextBox())
            box.text = code
            mac.failing = failing
            await box.send(.insert, perform: mac.take)
            check("text box: a failed \(failing == .paste ? "paste" : "clipboard") keeps the text and says why",
                  box.text == code && box.error?.contains("No answer.") == true && !box.busy && mac.steps.last == failing)
        }

        (mac, box) = (Mac(), TextBox())
        box.text = code
        await box.send(.insertAndReturn, perform: mac.take)
        check("text box: and Return is pressed after the paste",
              mac.steps == [.clipboard(code), .paste, .pressReturn] && box.text.isEmpty)
        (mac, box) = (Mac(), TextBox())
        box.text = code
        mac.failing = .pressReturn
        await box.send(.insertAndReturn, perform: mac.take)
        check("text box: a failed Return keeps the text and says it was inserted",
              box.text == code && box.error?.contains("inserted") == true)

        (mac, box) = (Mac(), TextBox())
        let long = String(repeating: "line\r\n", count: 400)
        box.text = long
        await box.send(.type, perform: mac.take)
        check("text box: typed key by key, in pieces the Mac takes, new lines as one Return each, no clipboard",
              mac.steps == MacKeyboard.pieces(of: String(repeating: "line\n", count: 400)).map(TextBox.Step.type)
                  && mac.steps.count == 2 && box.text.isEmpty)

        (mac, box) = (Mac(), TextBox())
        box.text = code
        await box.send(.copy, perform: mac.take)
        check("text box: copying only sets the clipboard", mac.steps == [.clipboard(code)] && box.text.isEmpty)

        (mac, box) = (Mac(), TextBox())
        mac.slow = true
        box.text = code
        let first = Task { await box.send(.insert, perform: mac.take) }
        let second = Task { await box.send(.insert, perform: mac.take) }
        _ = await (first.value, second.value)
        await box.send(.insert, perform: mac.take)
        check("text box: a double Insert inserts once", mac.steps == [.clipboard(code), .paste])

        box = TextBox()
        var inserted = ""
        await box.bring(from: { "from the Mac" }, insert: { inserted = $0 })
        check("text box: the Mac's clipboard comes into the box", inserted == "from the Mac" && box.error == nil)
        await box.bring(from: { nil }, insert: { inserted = $0 })
        check("text box: an empty one says so", inserted == "from the Mac" && box.error != nil)
    }

    // MARK: The live field's text

    private static func fieldSync(_ check: (String, Bool) -> Void) {
        func open(_ mac: MadeUpField, at cursor: Int? = nil) -> FieldSync {
            FieldSync(id: mac.id, app: mac.app, multiline: true, text: mac.text, revision: mac.revision,
                      selection: cursor.map { TextRange(start: $0) })
        }
        func type(_ text: String, in field: inout FieldSync) {
            field.typed(text, selection: TextRange(start: text.utf16.count))
        }
        /// Sends everything there is to send, with no delay.
        func deliver(_ field: inout FieldSync, _ mac: inout MadeUpField) -> [TextEdit] {
            var sent: [TextEdit] = []
            while let (ticket, ask) = field.next(), sent.count < 100 {
                sent.append(ask.edit)
                let (answer, behind) = mac.edit(ask)
                field.answered(ticket, answer)
                if let edit = behind?.edit, let behind { _ = field.changed(edit, revision: behind.revision) }
            }
            return sent
        }

        var mac = MadeUpField("hello"), field = open(mac)
        type("hello w", in: &field)
        type("hello wo", in: &field)
        type("hello wor", in: &field)
        let sent = deliver(&field, &mac)
        check("field: letters typed one after the other go as one edit",
              sent == [TextEdit(start: 5, length: 0, text: " wor")] && mac.text == "hello wor" && field.settled)
        type("hello worx", in: &field)
        type("hello wor", in: &field)
        check("field: a letter typed and taken back sends nothing", deliver(&field, &mac).isEmpty && field.settled)
        type("hallo wor", in: &field)
        type("hallo word", in: &field)
        check("field: two places apart are two edits, so what is between them isn't written again",
              deliver(&field, &mac).count == 2 && mac.text == "hallo word" && field.settled)

        // The Mac changes while an edit is under way.
        (mac, field) = (MadeUpField("one two"), open(MadeUpField("one two")))
        type("one two three", in: &field)
        var (ticket, ask) = field.next()!
        var news = mac.set("ZERO one two")!
        type("one two three four", in: &field)
        let moved = field.changed(news.edit!, revision: news.revision)
        check("field: a change on the Mac shows at its place, and the cursor stays at its words",
              field.text == "ZERO one two three four" && moved == [TextEdit(start: 0, length: 0, text: "ZERO ")]
                  && field.selection == TextRange(start: 23))
        field.answered(ticket, mac.edit(ask).0)
        check("field: told the text changed first, the edit goes again where it belongs now",
              deliver(&field, &mac).count == 2 && mac.text == "ZERO one two three four" && field.settled)

        // The answer is overtaken by the change behind it.
        (mac, field) = (MadeUpField("a"), open(MadeUpField("a")))
        type("ab", in: &field)
        (ticket, ask) = field.next()!
        let answer = mac.edit(ask).0
        news = mac.set("Xab")!
        _ = field.changed(news.edit!, revision: news.revision)
        check("field: a change made on the edit under way says it landed", field.text == "Xab" && field.settled)
        field.answered(ticket, answer)
        type("Xabc", in: &field)
        check("field: its answer, late, changes nothing", field.edits.count == 1 && !field.underWay && !field.unsure)

        // An app that puts a number in form.
        mac = MadeUpField("")
        mac.remake = { text in
            let digits = text.filter(\.isNumber)
            return digits.count > 3 ? "(\(digits.prefix(3))) \(digits.dropFirst(3))" : digits
        }
        field = open(mac)
        for text in ["555", "5551", "(555) 12", "(555) 12x"] {
            type(text, in: &field)
            _ = deliver(&field, &mac)
        }
        check("field: what the app makes of the text comes back into the box",
              mac.text == "(555) 12" && field.text == mac.text && field.settled)

        // A long paste, with characters that must stay whole.
        (mac, field) = (MadeUpField("[]"), open(MadeUpField("[]")))
        let long = String(repeating: "abc👨‍👩‍👧é🇮🇳\r\n", count: 2000)
        type("[" + long + "]", in: &field)
        let pieces = deliver(&field, &mac)
        check("field: a paste of \(long.utf8.count / 1024) KB goes in pieces of 2,000, none cutting a character",
              pieces.count > 15 && pieces.allSatisfy { $0.text.utf16.count <= FieldSync.longestPiece }
                  && pieces.map { Array($0.text) }.joined().elementsEqual(Array(long)) && mac.text.isExactly("[" + long + "]"))
        (mac, field) = (MadeUpField(""), open(MadeUpField("")))
        let marks = "e" + String(repeating: "\u{301}", count: 5000)
        type(marks, in: &field)
        check("field: one character longer than a piece still goes", deliver(&field, &mac).count == 3 && mac.text.isExactly(marks))

        // A drop with an edit under way.
        for landed in [true, false] {
            for changes in [0, 1, 2] {
                (mac, field) = (MadeUpField("the quick fox jumps"), open(MadeUpField("the quick fox jumps")))
                type("the quick brown fox jumps", in: &field)
                (ticket, ask) = field.next()!
                if landed { _ = mac.edit(ask) }
                if changes > 0 { _ = mac.set("Now " + mac.text) }
                if changes > 1 { _ = mac.set(mac.text + " again") }
                field.dropped()
                field.answered(ticket, .failure(WireError.failed("gone")))
                type("the quick brown fox jumps!", in: &field)
                check("field: nothing is sent while nobody knows what the Mac has", field.next() == nil)
                let now = mac.reopened(field.id)
                _ = field.opened(now.text!, revision: now.revision)
                _ = deliver(&field, &mac)
                check("field: a drop with an edit that had \(landed ? "" : "not ")landed and \(changes) changes: once, not twice, not lost",
                      field.settled && field.text == mac.text && mac.text.count == 26 + [0, 4, 10][changes]
                          && mac.text.contains("quick brown fox"))
            }
        }

        field.dropped()
        type(field.text + "?", in: &field)
        check("field: nor what is typed after a drop with nothing under way", field.next() == nil && !field.settled)

        // Refusals.
        (mac, field) = (MadeUpField("x"), open(MadeUpField("x")))
        mac.takesEdits = false
        type("xy", in: &field)
        _ = deliver(&field, &mac)
        check("field: one that can't be edited is gone, and the text is kept", field.gone && field.text == "xy" && field.edits.count == 1)
        field = open(MadeUpField("x"))
        type("xy", in: &field)
        var tries = 0
        while !field.gone, tries < 50 {
            tries += 1
            if let (ticket, _) = field.next() { field.answered(ticket, .failure(WireError.badRequest("no"))) }
            if field.unsure { _ = field.opened("x", revision: 1) }
        }
        check("field: refused again and again, it stops trying", field.gone && tries < 10)

        // Cursors and selections.
        let word = TextRange(start: 4, length: 3)
        check("cursor: a change before it moves it", TextRange(start: 4).moved(over: TextEdit(start: 0, length: 1, text: "abc")) == TextRange(start: 6))
        check("cursor: one after it doesn't", TextRange(start: 4).moved(over: TextEdit(start: 5, length: 1, text: "abc")) == TextRange(start: 4))
        check("cursor: new text at the cursor goes behind it", TextRange(start: 4).moved(over: TextEdit(start: 4, length: 0, text: "abc")) == TextRange(start: 4))
        check("cursor: in a stretch that goes away, it stands where that was",
              TextRange(start: 6).moved(over: TextEdit(start: 4, length: 5, text: "")) == TextRange(start: 4))
        check("selection: new text at either end stays out of it",
              word.moved(over: TextEdit(start: 4, length: 0, text: "ab")) == TextRange(start: 6, length: 3)
                  && word.moved(over: TextEdit(start: 7, length: 0, text: "ab")) == word)
        check("selection: new text inside belongs to it", word.moved(over: TextEdit(start: 5, length: 0, text: "ab")) == TextRange(start: 4, length: 5))
    }

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    /// Both sides edit at random over a link that delays, reorders replies with typing and drops. Every letter is one of
    /// a kind, so a lost or doubled one shows.
    private static func fieldChaos(_ check: (String, Bool) -> Void) {
        enum Down { case event(FieldEvent), answer(Int, Swift.Result<FieldEditResult, Error>) }
        var apart = 0, lost = 0, doubled = 0, invented = 0, edits = 0, drops = 0, firstBad: UInt64?
        for seed in 1...400 as ClosedRange<UInt64> {
            var dice = Dice(state: seed)
            var letter: UInt32 = 0x4E00
            func word() -> String {
                (0..<Int.random(in: 1...4, using: &dice)).map { _ in
                    letter += 1
                    // Every seventh takes two units.
                    return String(Unicode.Scalar(letter % 7 == 0 ? letter + 0x1B200 : letter)!)
                }.joined()
            }
            /// One edit of a text by one side; what it takes out counts as taken out by it.
            var taken: Set<Character> = [], typed: Set<Character> = []
            // An edit that landed unheard before a drop, and most of it was taken out on the Mac before the return: nobody can
            // tell it from one that never landed. It goes again, so what is left of it is there twice.
            var torn: Set<Character> = []
            func edited(_ text: String) -> String {
                var letters = Array(text)
                let at = Int.random(in: 0...letters.count, using: &dice)
                let out = Bool.random(using: &dice) ? 0 : min(letters.count - at, Int.random(in: 0...5, using: &dice))
                taken.formUnion(letters[at..<(at + out)])
                let new = Array(word())
                typed.formUnion(new)
                letters.replaceSubrange(at..<(at + out), with: new)
                return String(letters)
            }
            let first = word() + word() + word()
            typed.formUnion(first)
            var mac = MadeUpField(first)
            var field = FieldSync(id: mac.id, app: "", multiline: true, text: first, revision: 1, selection: nil)
            var up: [(Int, FieldEditParams)] = [], down: [Down] = [], online = true
            func arrive() {
                guard !down.isEmpty else { return }
                switch down.removeFirst() {
                case let .answer(ticket, answer):
                    // Now and then the event behind it is there first.
                    if case let .event(event)? = down.first, event.edit != nil, Bool.random(using: &dice) {
                        down.removeFirst()
                        _ = field.changed(event.edit!, revision: event.revision)
                    }
                    field.answered(ticket, answer)
                case let .event(event):
                    if let text = event.text {
                        if field.underWay, let letters = field.edits.first?.text {
                            let left = letters.filter(text.contains)
                            if !left.isEmpty, left.count * 2 <= letters.count { torn.formUnion(left) }
                        }
                        _ = field.opened(text, revision: event.revision)
                    } else if let edit = event.edit {
                        _ = field.changed(edit, revision: event.revision)
                    }
                }
            }
            func reach() {
                guard !up.isEmpty else { return }
                let (ticket, ask) = up.removeFirst()
                let (answer, behind) = mac.edit(ask)
                down.append(.answer(ticket, answer))
                if let behind { down.append(.event(behind)) }
            }
            func send() {
                if online, let (ticket, ask) = field.next() {
                    up.append((ticket, ask))
                    edits += 1
                }
            }
            func reconnect() {
                online = true
                down.append(.event(mac.reopened(field.id)))
            }
            for _ in 0..<60 {
                switch Int.random(in: 0..<20, using: &dice) {
                case 0..<6:
                    let new = edited(field.text)
                    field.typed(new, selection: TextRange(start: new.utf16.count))
                case 6..<9:
                    let event = mac.set(edited(mac.text))
                    if online, let event { down.append(.event(event)) }
                case 9..<12: send()
                case 12..<15: reach()
                case 15..<19: arrive()
                default:
                    guard online else { reconnect(); continue }
                    drops += 1
                    online = false
                    if Bool.random(using: &dice) { reach() }
                    (up, down) = ([], [])
                    field.dropped()
                }
            }
            if !online { reconnect() }
            for _ in 0..<200 {
                send()
                reach()
                arrive()
            }
            let text = Array(mac.text), kept = Set(text)
            let bad = (lost, doubled, apart, invented)
            if !field.settled || field.gone || !field.text.isExactly(mac.text) || !field.synced.isExactly(mac.text) { apart += 1 }
            lost += typed.subtracting(taken).subtracting(kept).count
            doubled += text.count - kept.count - torn.filter { letter in text.count { $0 == letter } > 1 }.count
            invented += kept.subtracting(typed).count
            if firstBad == nil, bad != (lost, doubled, apart, invented) { firstBad = seed }
        }
        check("field: 400 random runs (\(edits) edits, \(drops) drops): both texts end the same (\(apart) apart, first \(firstBad ?? 0))",
              apart == 0 && edits > 1000 && drops > 200)
        check("field: nothing typed and not deleted is missing (\(lost))", lost == 0)
        check("field: nothing is there twice (\(doubled)) or was never typed (\(invented))", doubled == 0 && invented == 0)
    }

    // MARK: The live field at work

    /// A `LiveField` on a made-up Mac's link, with an editor that only notes what it's shown.
    private static func liveBox(_ text: String, delay: Duration = .milliseconds(5)) async -> (LiveField, MadeUpFieldMac) {
        let live = LiveField()
        let mac = MadeUpFieldMac(live, text: text, delay: delay)
        live.mayOpen = { true }
        live.follow()
        await live.willClick()
        mac.click()
        await wait { live.isOpen }
        return (live, mac)
    }

    private static func type(_ text: String, in live: LiveField, composing: Bool = false) {
        live.typed(text, selection: TextRange(start: text.utf16.count), composing: composing)
    }

    private static func liveField(_ check: (String, Bool) -> Void) async {
        var (live, mac) = await liveBox("Dear")
        check("live: a tap on a field opens the box with its text", live.isOpen && live.text == "Dear" && live.app == "Notes")
        for text in ["Dear ", "Dear S", "Dear Sa", "Dear Sam"] { type(text, in: live) }
        await wait { mac.field.text == "Dear Sam" }
        check("live: typing is joined, and reaches the Mac", mac.edits.count == 1 && mac.field.text == "Dear Sam")
        var shown: [TextEdit] = []
        live.show = { edits, _ in shown += edits }
        mac.change(to: "Oh, Dear Sam")
        await wait { live.text == "Oh, Dear Sam" }
        check("live: a change on the Mac comes into the box, only the stretch that changed",
              shown == [TextEdit(start: 0, length: 0, text: "Oh, ")])

        // An input method at work.
        type("Oh, Dear Samに", in: live, composing: true)
        mac.change(to: "Ah, Dear Sam")
        try? await Task.sleep(for: .milliseconds(200))
        check("live: while text is marked, nothing goes out and nothing changes under it",
              live.text == "Oh, Dear Samに" && mac.field.text == "Ah, Dear Sam")
        type("Oh, Dear Sam日", in: live)
        await wait { live.field?.settled == true }
        check("live: then both sides' changes are there", live.text == "Ah, Dear Sam日" && mac.field.text == live.text)

        // Return.
        (live, mac) = await liveBox("", delay: .milliseconds(60))
        type("send me", in: live)
        final class Count { var texts: [String] = [] }
        let count = Count(), theMac = mac
        let box = live
        let taps = (1...2).map { _ in Task { await box.pressReturn { count.texts.append(theMac.field.text) } } }
        for tap in taps { await tap.value }
        check("live: Return waits for the last edit, and a second tap does nothing", count.texts == ["send me"] && live.error == nil)
        mac.mute = true
        type("send me too", in: live)
        let press = Task { await live.pressReturn { count.texts.append("wrong") } }
        try? await Task.sleep(for: .milliseconds(200))
        mac.drop()
        await press.value
        check("live: with the edit unanswered, Return isn't pressed and the box says why",
              count.texts == ["send me"] && live.error != nil && live.text == "send me too")
        mac.mute = false
        live.follow()
        await wait { live.field?.settled == true }
        check("live: back online, the edit that had landed isn't sent again",
              mac.field.text == "send me too" && live.text == "send me too" && mac.follows.last?.field == 7)
        await live.pressReturn { throw WireError.failed("No answer.") }
        check("live: a Return the Mac refused says so", live.error == "Return wasn't pressed. No answer.")
        for open in [WireError.unanswered("The Mac didn't answer in time."), URLError(.networkConnectionLost)] as [Error] {
            await live.pressReturn { throw open }
            check("live: a Return with no answer may have been pressed", live.error?.hasPrefix("Return may not have been pressed") == true)
        }

        // Closing sends the last of the typing.
        type("send me too!", in: live)
        live.close()
        check("live: closed, the box is gone at once", !live.isOpen && live.kept == nil)
        await wait { !mac.closes.isEmpty }
        check("live: and its last typing still arrives, before the field is closed",
              mac.field.text == "send me too!" && mac.closes == [7] && live.field == nil && live.text.isEmpty)
    }

    private static func liveFieldEnds(_ check: (String, Bool) -> Void) async {
        // Whether it opens.
        let live = LiveField()
        let mac = MadeUpFieldMac(live, text: "x")
        live.mayOpen = { true }
        live.follow()
        mac.click()
        await wait { !mac.closes.isEmpty }
        check("live: a field nobody here tapped doesn't open", !live.isOpen && mac.closes == [7])
        live.mayOpen = { false }
        await live.willClick()
        mac.click()
        await wait { mac.closes.count == 2 }
        check("live: with the keys or a sheet up it doesn't open, and the Mac is told", !live.isOpen && mac.closes.count == 2)
        live.mayOpen = { true }
        await live.willClick()
        try? await Task.sleep(for: LiveField.tapHolds)
        mac.click()
        await wait { mac.closes.count == 3 }
        check("live: an answer three seconds after the tap opens nothing", !live.isOpen && mac.closes.count == 3)
        let start = ContinuousClock.now
        await live.willClick()
        mac.click()
        await wait { live.isOpen }
        check("live: a second tap may still come, so the box waits for it", ContinuousClock.now - start >= LiveField.doubleTap)

        // An older hub.
        let old = LiveField()
        let oldMac = MadeUpFieldMac(old, text: "x")
        oldMac.old = true
        old.follow()
        try? await Task.sleep(for: .milliseconds(50))
        check("live: an older hub gets one question, and nothing shows",
              oldMac.follows.count == 1 && !old.isOpen && old.kept == nil && old.error == nil)

        // The field goes away.
        var (box, its) = await liveBox("left alone")
        its.goes()
        await wait { !box.isOpen }
        check("live: a field that goes closes an untouched box without a word", !box.isOpen && box.kept == nil && box.field == nil)
        (box, its) = await liveBox("being read")
        box.hasKeyboard = true
        its.goes()
        await wait { box.kept != nil }
        check("live: with the person in the box, it stays and says so",
              box.kept?.text == "being read" && box.kept?.note?.contains("gone") == true)
        box.hasKeyboard = false
        check("live: and goes once they put the keyboard away", box.kept == nil)
        (box, its) = await liveBox("half", delay: .milliseconds(50))
        type("half a text", in: box)
        its.goes()
        await wait { box.kept != nil }
        check("live: typing the Mac never got is kept, with Insert back", box.kept?.text == "half a text" && !box.isOpen)
        await box.willClick()
        its.field.isGone = false
        its.click()
        await wait { !its.closes.isEmpty }
        check("live: and a tap on another field doesn't put it away", box.kept?.text == "half a text" && !box.isOpen)
        box.close()
        check("live: the keys or the draft coming up don't throw it away", box.kept?.text == "half a text")
        box.discard()
        check("live: thrown away, nothing of the text is left", box.kept == nil && box.field == nil && box.text.isEmpty)

        // Closed before everything arrived.
        func isKept(_ text: String) -> Bool {
            box.kept?.text == text && box.kept?.note == "The Mac didn't get all of this text. It is kept here." && !box.isOpen
        }
        (box, its) = await liveBox("a")
        its.drop()
        type("a offline", in: box)
        box.close()
        check("live: closed while disconnected, what was typed is kept", isKept("a offline"))
        (box, its) = await liveBox("a", delay: .milliseconds(30))
        its.field.takesEdits = false
        type("a refused", in: box)
        box.close()
        await wait { box.kept != nil }
        check("live: closed, and the Mac refuses the edit: kept", isKept("a refused"))
        (box, its) = await liveBox("a")
        its.mute = true
        type("a unanswered", in: box)
        box.close()
        try? await Task.sleep(for: .milliseconds(5500))
        check("live: closed, and no answer in five seconds: kept", isKept("a unanswered") && its.closes == [7])
        (box, its) = await liveBox("a", delay: .milliseconds(100))
        type("a sent", in: box)
        box.close()
        await box.willClick()
        check("live: a tap waits for the field that is closing", its.field.text == "a sent" && box.kept == nil)
        (box, its) = await liveBox("a", delay: .milliseconds(50))
        its.field.takesEdits = false
        type("a left", in: box)
        box.close()
        its.tell(FieldEvent(id: 8, revision: 1, text: "second", app: "Mail"))
        await wait { box.kept != nil }
        try? await Task.sleep(for: .milliseconds(100))
        check("live: and no other field takes the place of one with typing left", isKept("a left") && box.field == nil)

        // The Mac's clipboard, asked for in one field and there in the next.
        (box, its) = await liveBox("a")
        var put: [String] = []
        await box.bring(from: { "here" }, insert: { put.append($0) })
        check("live: the Mac's clipboard goes into its field", put == ["here"])
        let asking = box
        let slow = Task { await asking.bring(from: { try? await Task.sleep(for: .milliseconds(200)); return "late" }, insert: { put.append($0) }) }
        try? await Task.sleep(for: .milliseconds(20))
        its.tell(FieldEvent(id: 8, revision: 1, text: "second", app: "Mail"))
        await slow.value
        check("live: but not into another one that is open by then", put == ["here"] && box.field?.id == 8 && box.error == nil)

        // An editor that hasn't loaded the field yet.
        let edits = [TextEdit(start: 6, length: 0, text: "!")]
        let shown = FieldSync(id: 8, app: "Mail", multiline: true, text: "second!", revision: 2, selection: nil)
        check("live: a change is shown only on the text it was made on",
              shown.follows("second", by: edits) && !shown.follows("", by: edits) && !shown.follows("another", by: edits))

        // Another field.
        (box, its) = await liveBox("first", delay: .milliseconds(20))
        type("first one", in: box)
        await box.willClick()
        check("live: what was typed goes out before the tap on another field", its.field.text == "first one")
        let other = FieldEvent(id: 8, revision: 1, text: "second", app: "Mail", multiline: false)
        its.tell(other)
        await wait { box.field?.id == 8 }
        check("live: then the box shows the other field", box.isOpen && box.text == "second" && box.kept == nil)
        type("second typed late", in: box)
        its.tell(FieldEvent(id: 9, revision: 1, text: "third", app: "Mail"))
        await wait { box.kept != nil && !its.closes.isEmpty }
        check("live: typing the old field never got stays in view", box.kept?.text == "second typed late" && its.closes == [9])

        // Dropped, and gone on the return.
        (box, its) = await liveBox("offline")
        its.drop()
        type("offline words", in: box)
        its.field.isGone = true
        box.follow()
        await wait { box.kept != nil }
        check("live: a field that is gone after a reconnect leaves the text here", box.kept?.text == "offline words")
    }

    private static func peers(_ check: (String, Bool) -> Void) {
        let record = MacRecord(id: "A", name: "Studio", hosts: ["studio"], port: 7870, tokenAccount: "t")
        let known = FleetMerge.knownAddresses([record], hubs: [hub(id: "A", dns: "studio.tail1.ts.net", ip: "100.64.0.2")])
        let list = [
            TailnetPeer(name: "studio", dnsName: "studio.tail1.ts.net", ip: "100.64.0.2", online: true),
            TailnetPeer(name: "studio", dnsName: "STUDIO.other.ts.net", ip: "100.64.0.7", online: true),
            TailnetPeer(name: "air", dnsName: "air.tail1.ts.net", ip: "100.64.0.3", online: true),
            TailnetPeer(name: "mini", dnsName: "mini.tail1.ts.net", ip: "100.64.0.4", online: false),
            TailnetPeer(name: "pro", dnsName: nil, ip: "100.64.0.5", online: true),
        ]
        let unknown = FleetMerge.unknownPeers(list, known: known).map(\.name)
        check("peers: known Macs (by address, name or short name) and offline peers aren't asked",
              unknown == ["air", "pro"])
        check("peers: a peer is reached by its name, then its address",
              FleetMerge.hosts(for: list[2]) == ["air.tail1.ts.net", "100.64.0.3"] && FleetMerge.hosts(for: list[4]) == ["100.64.0.5"])
    }

    // MARK: SigningReminder

    private static func reminder(_ check: (String, Bool) -> Void) {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let week = now.addingTimeInterval(7 * 86_400)
        check("reminder: none without a signing date", SigningReminder.fireDate(expiration: nil, now: now, enabled: true) == nil)
        check("reminder: a day before the signing ends",
              SigningReminder.fireDate(expiration: week, now: now, enabled: true) == week.addingTimeInterval(-86_400))
        check("reminder: none when switched off", SigningReminder.fireDate(expiration: week, now: now, enabled: false) == nil)
        check("reminder: none inside the last day",
              SigningReminder.fireDate(expiration: now.addingTimeInterval(23 * 3600), now: now, enabled: true) == nil)
        let renewed = week.addingTimeInterval(5 * 86_400)
        check("reminder: a renewed app moves it",
              SigningReminder.fireDate(expiration: renewed, now: now.addingTimeInterval(5 * 86_400), enabled: true)
                == renewed.addingTimeInterval(-86_400))
        check("reminder: the wording allows for a renewal not yet opened",
              SigningReminder.body(expiration: week).contains("renewed it since"))
        check("signing orbit: half used at three and a half days left",
              abs(SigningOrbit.used(expiry: now.addingTimeInterval(3.5 * 86_400), now: now) - 0.5) < 0.001)
    }

    /// A notification centre that runs `during` at one of its waits, as the person switching the reminder off then.
    private final class FakeCenter: ReminderCenter {
        var pending: [UNNotificationRequest] = []
        var duringAllows: (() async -> Void)?
        var duringAdd: (() async -> Void)?

        func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
            pending.removeAll { identifiers.contains($0.identifier) }
        }

        func allowsReminders() async -> Bool {
            await duringAllows?()
            return true
        }

        func add(_ request: UNNotificationRequest) async throws {
            await duringAdd?()
            pending.append(request)
        }
    }

    /// The reminder switched off while a schedule call waits on the notification centre.
    static func runAsync() async -> [Result] {
        var results: [Result] = []
        func check(_ name: String, _ condition: Bool) { results.append(Result(name: name, passed: condition)) }
        let expiry = Date.now.addingTimeInterval(7 * 86_400)
        final class Switch { var on = true }

        for wait in ["reading the settings", "adding the reminder"] {
            let center = FakeCenter(), state = Switch()
            let off: () async -> Void = {
                state.on = false
                await SigningReminder.schedule(expiration: expiry, center: center, enabled: { state.on })
            }
            if wait == "reading the settings" { center.duringAllows = off } else { center.duringAdd = off }
            await SigningReminder.schedule(expiration: expiry, center: center, enabled: { state.on })
            check("reminder: switched off while \(wait), nothing stays scheduled", center.pending.isEmpty)
        }

        let center = FakeCenter()
        await SigningReminder.schedule(expiration: expiry, center: center, enabled: { true })
        let interval = (center.pending.first?.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval ?? 0
        check("reminder: a day before the end, however the phone's time zone changes",
              center.pending.count == 1 && abs(interval - 6 * 86_400) < 120)
        await pipelining(check)
        await textBox(check)
        await liveField(check)
        await liveFieldEnds(check)
        await silentHub(check)
        return results
    }
}

/// Shows the checks' results once all have run; `LogicUITests` reads `logicSummary` and `logicFailures`.
struct LogicChecksView: View {
    @State private var results: [LogicChecks.Result]?

    var body: some View {
        let results = results ?? []
        let failures = results.filter { !$0.passed }
        NavigationStack {
            List {
                Section {
                    if self.results != nil {
                        Text("\(results.count - failures.count) passed, \(failures.count) failed")
                            .accessibilityIdentifier("logicSummary")
                    }
                    Text(failures.map(\.name).joined(separator: "; "))
                        .accessibilityIdentifier("logicFailures")
                }
                Section {
                    ForEach(results) { result in
                        Label(result.name, systemImage: result.passed ? "checkmark.circle" : "xmark.octagon.fill")
                            .foregroundStyle(result.passed ? Color.secondary : Color.red)
                    }
                }
            }
            .navigationTitle("Logic Checks")
        }
        .task { self.results = LogicChecks.run() + (await LogicChecks.runAsync()) }
    }
}
#endif
