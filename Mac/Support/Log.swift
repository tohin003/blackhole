import Foundation

/// A small append-only log in ~/Library/Logs/Blackhole/hub.log. It never records the pairing token.
enum Log {
    private static let queue = DispatchQueue(label: "blackhole.log")
    /// A test run writes to a temporary folder, never to the installed app's log.
    static let underTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
    static let url: URL = {
        let dir = underTest
            ? FileManager.default.temporaryDirectory.appending(path: "blackhole-test-log-\(ProcessInfo.processInfo.processIdentifier)")
            : FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Blackhole")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "hub.log")
    }()

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    static func info(_ message: String) { write("INFO", message) }
    static func warn(_ message: String) { write("WARN", message) }
    static func error(_ message: String) { write("ERROR", message) }

    /// Waits until every line logged so far is written.
    static func flush() { queue.sync {} }

    private static func write(_ level: String, _ message: String) {
        let line = "\(stamp.string(from: .now)) \(level) \(message)\n"
        queue.async {
            #if DEBUG
            FileHandle.standardError.write(Data(line.utf8))
            #endif
            rotateIfNeeded()
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }

    private static func rotateIfNeeded() {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
              size > 4_000_000 else { return }
        let old = url.deletingPathExtension().appendingPathExtension("1.log")
        try? FileManager.default.removeItem(at: old)
        try? FileManager.default.moveItem(at: url, to: old)
    }
}
