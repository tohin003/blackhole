import Foundation
import Testing

/// What the hub keeps on disk: the iPhone app's signing date, filled in from the phone when nothing is recorded, and
/// the lock, which comes back after the hub restarts or crashes.
@Suite("Hub state on disk")
struct HubStateTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "blackhole-state-\(UUID().uuidString)")

    func path(_ name: String) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name).path
    }

    func read(_ path: String) throws -> [String: Any] {
        let data = try #require(FileManager.default.contents(atPath: path))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func date(_ text: String) -> Date { Stamp.parse(text)! }

    static let now = date("2026-12-10T12:00:00Z")

    func record(_ date: String, _ state: String) -> Bool {
        RenewalState.recordAppExpiry(Self.date(date), path: state, now: Self.now)
    }

    @Test func fillsInTheAppsDateWhenNothingIsRecorded() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = try path("state.json")
        #expect(record("2026-12-17T10:20:30.750Z", state))
        // Whole seconds, as renew.sh writes it and renew-check.sh reads it.
        #expect(try read(state)["profileExpires"] as? String == "2026-12-17T10:20:30Z")
        #expect(RenewalState.read(from: state)?.expiresAt == Self.date("2026-12-17T10:20:30Z"))

        // A state file without a date gets one, and every other field stays as it was.
        let original = """
        {
          "device" : "00008110-000000000000001E",
          "expiryMoved" : false,
          "installedAt" : "2026-12-10T09:00:00Z",
          "lastReason" : "auto",
          "lastResult" : "Installed.",
          "lastSucceeded" : true,
          "version" : 1
        }
        """
        try Data(original.utf8).write(to: URL(fileURLWithPath: state))
        #expect(record("2026-12-18T09:00:00Z", state))
        let after = try read(state)
        #expect(after["profileExpires"] as? String == "2026-12-18T09:00:00Z")
        #expect(after["device"] as? String == "00008110-000000000000001E")
        #expect(after["expiryMoved"] as? Bool == false)
        #expect(after["lastSucceeded"] as? Bool == true)
        #expect(after["installedAt"] as? String == "2026-12-10T09:00:00Z")
        #expect(after["lastResult"] as? String == "Installed.")
        #expect(after["lastReason"] as? String == "auto")
        #expect(after["version"] as? Int == 1)
        #expect(after.count == 8)
        // Still JSON booleans, not numbers.
        let text = String(decoding: try #require(FileManager.default.contents(atPath: state)), as: UTF8.self)
        #expect(text.contains("\"expiryMoved\" : false"))
        // Private, like renew.sh's own.
        let mode = try FileManager.default.attributesOfItem(atPath: state)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func aRecordedDateIsNeverChangedByAPhone() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = try path("state.json")
        // Two phones say hello with different dates: the first fills the date in, the second changes nothing.
        #expect(record("2026-12-17T09:00:00Z", state))
        let first = FileManager.default.contents(atPath: state)
        #expect(!record("2026-12-11T09:00:00Z", state), "sooner (another device, a wrong clock): it would renew at every check")
        #expect(!record("2026-12-20T09:00:00Z", state), "later (another device signed since): it would put renewing off")
        #expect(FileManager.default.contents(atPath: state) == first)

        // renew.sh's own date, likewise.
        let renewed = #"{"profileExpires" : "2026-12-17T09:00:00Z", "version" : 1}"#
        try Data(renewed.utf8).write(to: URL(fileURLWithPath: state))
        #expect(!record("2026-12-11T09:00:00Z", state))
        #expect(!record("2026-12-20T09:00:00Z", state))
        #expect(String(decoding: try #require(FileManager.default.contents(atPath: state)), as: UTF8.self) == renewed)
    }

    @Test func refusesADateThatHasPassed() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = try path("state.json")
        #expect(!record("2026-12-09T12:00:00Z", state))
        #expect(!record("2026-12-10T12:00:00Z", state), "now is not in the future")
        #expect(FileManager.default.contents(atPath: state) == nil, "nothing written")
    }

    @Test func refusesAnEndDateMoreThanAYearAhead() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = try path("state.json")
        let now = Self.date("2026-12-10T12:00:00Z")
        #expect(!RenewalState.recordAppExpiry(now.addingTimeInterval(367 * 86_400), path: state, now: now))
        #expect(FileManager.default.contents(atPath: state) == nil, "nothing written")
        #expect(RenewalState.recordAppExpiry(now.addingTimeInterval(366 * 86_400), path: state, now: now))
        #expect(try read(state)["profileExpires"] as? String == "2027-12-11T12:00:00Z")
    }

    @Test func theMenuSaysRenewalStartsWhenTheScriptDoes() {
        // scripts/renew-check.sh renews at `hours_left <= 48`.
        #expect(RenewalState.renewWithin == 48 * 3600)
        #expect(RenewalState.renewsFrom(Self.date("2026-12-17T09:00:00Z")) == Self.date("2026-12-15T09:00:00Z"))
    }

    @Test func leavesAFileItCantReadAlone() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = try path("state.json")
        try Data("{ half".utf8).write(to: URL(fileURLWithPath: state))
        #expect(!record("2026-12-20T08:00:00Z", state))
        #expect(FileManager.default.contents(atPath: state) == Data("{ half".utf8))
    }

    @Test func theLockComesBackAfterARestart() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try path("config.json")
        // The hub as it starts the first time: unlocked, with the defaults.
        var config = HubConfig.load(from: file)
        #expect(!config.locked && config.autoLink && config.stayAwake)
        // Locked from the phone; then the hub restarts (or crashes and launchd starts it again).
        config.locked = true
        config.save(to: file)
        #expect(HubConfig.load(from: file).locked)
        // Unlocked at the Mac: it stays unlocked through the next restart.
        config.locked = false
        config.save(to: file)
        #expect(!HubConfig.load(from: file).locked)
    }

    /// The hub starting with the lock stored (`Retry.lock`): it puts the lock up; when it can't yet, the stored lock
    /// stays, and the lock goes up as soon as it can.
    @MainActor
    @Test func theStoredLockGoesUpAtStartOrAsSoonAsItCan() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try path("config.json")
        var config = HubConfig.load(from: file)
        config.locked = true
        config.save(to: file)
        let stored = { HubConfig.load(from: file).locked }
        let refused = WireError(code: "accessibility", message: "Allow Blackhole in Accessibility.")

        // It can: up at once.
        var tries = 0
        var waits: [Duration] = []
        var up = await Retry.lock(wanted: stored, show: { tries += 1 }, wait: { waits.append($0) }, log: { _ in })
        #expect(up && tries == 1 && waits.isEmpty)
        #expect(stored())

        // It can't yet (a new build not yet allowed in Accessibility): the stored lock stays, and it tries again,
        // soon and then less often, until the lock is up.
        tries = 0
        up = await Retry.lock(wanted: stored, show: {
            tries += 1
            #expect(stored(), "still stored while it can't go up")
            if tries < 4 { throw refused }
        }, wait: { waits.append($0) }, log: { _ in })
        #expect(up && tries == 4)
        #expect(waits == [.seconds(2), .seconds(4), .seconds(8)])
        #expect(stored())

        // A phone takes the lock down while it can't go up: it stops trying.
        tries = 0
        up = await Retry.lock(wanted: stored, show: {
            tries += 1
            throw refused
        }, wait: { _ in
            var unlocked = HubConfig.load(from: file)
            unlocked.locked = false
            unlocked.save(to: file)
        }, log: { _ in })
        #expect(!up && tries == 1)
    }

    @Test func anOlderConfigKeepsItsSettingsAndGetsAnID() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try path("config.json")
        try Data(#"{"port": 7999, "requireSameTailnetUser": true, "screenSharing": false}"#.utf8)
            .write(to: URL(fileURLWithPath: file))
        let config = HubConfig.load(from: file)
        #expect(config.port == 7999 && !config.screenSharing && !config.locked && config.autoLink)
        #expect(UUID(uuidString: config.id) != nil)
    }
}
