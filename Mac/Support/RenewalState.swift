import Foundation

/// The iPhone app's signing state, written by scripts/renew.sh.
enum RenewalState {
    static func read() -> RenewalInfo? {
        guard let data = FileManager.default.contents(atPath: HubPaths.renewState),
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
