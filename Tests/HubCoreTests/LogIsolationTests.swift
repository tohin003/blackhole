import Foundation
import Testing

/// A test run must not touch the person's files: not the installed app's log, not ~/.blackhole.
struct LogIsolationTests {
    private static let realLog = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Logs/Blackhole/hub.log")

    @Test func logCallsUnderTestGoToATemporaryFile() throws {
        let marker = "isolation-check-\(UUID().uuidString)"
        Log.info(marker)
        Log.flush()

        #expect(Log.underTest)
        #expect(Log.url.standardizedFileURL != Self.realLog.standardizedFileURL)
        #expect(!Log.url.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library").path))
        #expect(try String(contentsOf: Log.url, encoding: .utf8).contains(marker))
        // The real app may add its own lines while this runs, so look for this test's marker, not for a size change.
        let real = (try? FileHandle(forReadingFrom: Self.realLog)).flatMap { handle -> String? in
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: size > 262_144 ? size - 262_144 : 0)
            return (try? handle.readToEnd()).map { String(decoding: $0, as: UTF8.self) }
        }
        #expect(real?.contains(marker) != true)
    }
}
