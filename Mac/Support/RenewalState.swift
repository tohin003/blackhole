import Foundation

/// The iPhone app's signing state, written by scripts/renew.sh.
enum RenewalState {
    /// scripts/renew-check.sh renews once this little of the signing is left (its `hours_left <= 48`).
    static let renewWithin: TimeInterval = 48 * 3600

    /// When renew-check.sh starts renewing a signing that ends at `expires`.
    static func renewsFrom(_ expires: Date) -> Date {
        expires.addingTimeInterval(-renewWithin)
    }

    /// The latest end date a phone may report: a signing never runs a year, so a later one is a mistake.
    static let latestExpiry: TimeInterval = 366 * 86_400

    static func read(from path: String = HubPaths.renewState) -> RenewalInfo? {
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return RenewalInfo(installedAt: nil, expiresAt: nil, lastAttempt: nil, lastResult: nil, lastSucceeded: nil,
                               running: isRunning, autoRenew: automatic)
        }
        return RenewalInfo(installedAt: Stamp.parse(object["installedAt"]), expiresAt: Stamp.parse(object["profileExpires"]),
                           lastAttempt: Stamp.parse(object["lastAttempt"]), lastResult: object["lastResult"] as? String,
                           lastSucceeded: object["lastSucceeded"] as? Bool, running: isRunning, autoRenew: automatic,
                           lastReason: object["lastReason"] as? String)
    }

    /// Whether renew-check.sh renews by itself (on unless switched off).
    static var automatic: Bool { !FileManager.default.fileExists(atPath: HubPaths.renewAutoOff) }

    static func setAutomatic(_ on: Bool) {
        if on {
            try? FileManager.default.removeItem(atPath: HubPaths.renewAutoOff)
        } else {
            try? FileManager.default.createDirectory(atPath: (HubPaths.renewAutoOff as NSString).deletingLastPathComponent,
                                                     withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: HubPaths.renewAutoOff,
                                           contents: Data("Automatic renewal switched off in Blackhole.\n".utf8))
        }
        Log.info("renew: automatic renewal \(on ? "on" : "off")")
    }

    /// The iPhone app said when its signing ends (its `hello`). Fills in state.json's end date only when it has none,
    /// and only with a date in the future and at most `latestExpiry` ahead; a date renew.sh recorded is never changed
    /// here. Any phone that gets in may report a date: a later one (another device, signed more recently) would put
    /// off renewing the phone this Mac installs on, and an earlier one (another device, a wrong clock) would renew it
    /// at every check, since renew.sh writes the real date back. Keeps every other field; written as renew.sh writes it
    /// (whole seconds in UTC, a temporary file, then a rename). True when it filled the date in.
    @discardableResult
    static func recordAppExpiry(_ expires: Date, path: String = HubPaths.renewState, now: Date = .now) -> Bool {
        guard expires > now, expires.timeIntervalSince(now) <= latestExpiry else {
            Log.warn("renew: refused the iPhone app's end date \(Stamp.utc.string(from: expires)): past, or more than 366 days ahead")
            return false
        }
        var state: [String: Any] = [:]
        if let data = FileManager.default.contents(atPath: path) {
            // A file it can't read is left to renew.sh.
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            state = object
        }
        let whole = Date(timeIntervalSince1970: expires.timeIntervalSince1970.rounded(.down))
        guard state["profileExpires"] == nil else { return false }
        state["profileExpires"] = Stamp.utc.string(from: whole)
        guard var data = try? JSONSerialization.data(withJSONObject: state,
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return false }
        data.append(0x0A)
        let url = URL(fileURLWithPath: path)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        } catch {
            Log.warn("renew: couldn't record the iPhone app's end date: \(error.localizedDescription)")
            return false
        }
        Log.info("renew: the iPhone app says it's signed until \(Stamp.utc.string(from: whole)); nothing was recorded")
        return true
    }

    static var isRunning: Bool {
        guard let pidText = try? String(contentsOfFile: "\(HubPaths.renewLock)/pid", encoding: .utf8),
              let pid = Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return kill(pid, 0) == 0
    }

    /// Starts scripts/renew.sh in the background (it builds, installs on the iPhone and records the new date).
    static func start(repoPath: String?, reason: String = "phone") throws {
        guard !isRunning else { throw WireError.failed("A renewal is already running.") }
        guard let repoPath, FileManager.default.isExecutableFile(atPath: "\(repoPath)/scripts/renew.sh") else {
            throw WireError.failed("The Blackhole folder isn't known to the hub. Run scripts/install-mac.sh once.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "\(Shell.quote(repoPath + "/scripts/renew.sh")) --reason \(reason) >> \(Shell.quote(HubPaths.home + "/Library/Logs/Blackhole/renew.log")) 2>&1"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}

/// Time stamps in renew.sh's state: ISO 8601 with or without fractional seconds.
enum Stamp {
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// How renew.sh writes them (renew-check.sh reads exactly this).
    static let utc: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formatter
    }()

    static func parse(_ value: Any?) -> Date? {
        if let text = value as? String {
            return fractional.date(from: text) ?? plain.date(from: text)
        }
        if let number = value as? Double {
            return Date(timeIntervalSince1970: number > 1e12 ? number / 1000 : number)
        }
        if let number = value as? Int {
            return Date(timeIntervalSince1970: number > 1_000_000_000_000 ? Double(number) / 1000 : Double(number))
        }
        return nil
    }
}
