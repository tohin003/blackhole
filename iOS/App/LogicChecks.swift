#if DEBUG
import SwiftUI
import UserNotifications

/// The app's rules that don't need a screen, checked in the app itself (`-logicChecks YES`, debug builds only; the
/// iPhone app has no unit-test target): each Mac's connection state machine and when it counts as available, how Macs
/// found on the tailnet or through a pairing link fold into the list (and when they may not change it), how a refusal
/// reads, when the signing reminder is due and that switching it off sticks, the keyboard's presses, repeats and the HID
/// table, what typing under a held modifier sends, where the picture goes while a keyboard is up, and when the sound
/// notice shows. `LogicUITests` reads the summary.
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
        peers(check)
        reminder(check)
        hidTable(check)
        keys(check)
        typing(check)
        streamRoom(check)
        linkLevel(check)
        soundNotice(check)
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

    // MARK: Held keys

    private static func repeats(_ check: (String, Bool) -> Void) {
        let queue = InputQueue()
        queue.deliver = { _ in try? await Task.sleep(for: .seconds(60)) }
        let delete = KeyCode.delete
        queue.push(ScreenInputParams(displayId: 1, action: .keyDown, keyCode: delete))
        for _ in 0..<40 { queue.push(ScreenInputParams(displayId: 1, action: .keyDown, keyCode: delete, isRepeat: true)) }
        check("repeat: on a slow link at most one repeat waits",
              queue.pending.filter { $0.isRepeat == true }.count == 1)
        queue.push(ScreenInputParams(displayId: 1, action: .keyUp, keyCode: delete))
        check("repeat: the lift takes the waiting repeat with it",
              !queue.pending.contains { $0.isRepeat == true } && queue.pending.last?.action == .keyUp)
        queue.push(ScreenInputParams(displayId: 1, action: .keyDown, keyCode: KeyCode.c))
        queue.push(ScreenInputParams(displayId: 1, action: .keyUp, keyCode: KeyCode.c))
        check("repeat: presses and lifts are never dropped",
              queue.pending.filter { $0.isRepeat != true }.count == queue.pending.count && queue.pending.count >= 3)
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
