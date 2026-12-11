import Foundation
import Testing

/// The hub sees the one-time setup's sudo rule come and go from a file-system event on its folder, runs pmset again
/// though its last try was refused, and decides from the answer: no restart, no menu opened, nothing periodic.
@Suite("The setup rule, watched")
@MainActor
struct SetupRuleWatchTests {
    @Test func theRuleComingAndGoingChangesTheSleepDecision() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "blackhole-sudoers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rule = folder.appending(path: "blackhole")
        // What `sudo -n pmset` answers, which is how the hub learns it is armed: yes while the rule is there.
        let sudoWorks = { FileManager.default.fileExists(atPath: rule.path) }
        // The hub as it starts without the rule: its pmset was refused, so it doesn't run pmset again by itself.
        var armed: Bool? = false
        var asked: Bool? = true
        #expect(!StayAwakePolicy.runsPmset(lidClosed: false, retry: false, wanted: true, asked: asked, armed: armed))
        let (decisions, sink) = AsyncStream<StayAwakePolicy>.makeStream()
        // What the hub does when the folder changes (`Hub.begin`'s watch: `updateStayAwake(retry: true)`): it runs
        // pmset again, and decides from the answer.
        let watch = FolderWatch(folder.path) {
            let wanted = true
            if StayAwakePolicy.runsPmset(lidClosed: false, retry: true, wanted: wanted, asked: asked, armed: armed) {
                asked = wanted
                armed = sudoWorks()
            }
            sink.yield(StayAwakePolicy.decide(.init(enabled: true, armed: armed ?? false, lidClosed: false,
                                                    power: StayAwakeTests.ac),
                                              wasPaused: false))
        }
        #expect(watch != nil)
        // A watch that never fires fails the test instead of hanging it.
        let timeout = Task {
            try? await Task.sleep(for: .seconds(10))
            sink.finish()
        }
        defer { timeout.cancel() }
        var next = decisions.makeAsyncIterator()
        func first(_ wanted: (StayAwakePolicy) -> Bool) async -> StayAwakePolicy? {
            while let decision = await next.next() {
                if wanted(decision) { return decision }
            }
            return nil
        }

        FileManager.default.createFile(atPath: rule.path, contents: Data("rule".utf8))
        let installed = await first { $0.active }
        #expect(installed?.disableSleep == true && installed?.note == nil, "the rule in place: sleep goes off")

        try FileManager.default.removeItem(at: rule)
        let removed = await first { !$0.active }
        #expect(removed?.note == "Needs one-time setup on the Mac", "the rule gone: the hub says so again")
        withExtendedLifetime(watch) {}
    }

    @Test func aFolderThatIsNotThereGivesNoWatch() {
        #expect(FolderWatch("/nonexistent-\(UUID().uuidString)") {} == nil)
    }
}
