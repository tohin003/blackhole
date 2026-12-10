import XCTest

/// The iPhone app's rules that need no screen (`LogicChecks`: each Mac's connection state machine, folding Macs found
/// on the tailnet into the list, and when the signing reminder is due), run inside the debug app (`-logicChecks YES`),
/// since the app has no unit-test target of its own.
@MainActor
final class LogicUITests: XCTestCase {
    func testLogicChecksPass() {
        let app = XCUIApplication()
        app.launchArguments = ["-logicChecks", "YES"]
        app.launch()
        let summary = app.staticTexts["logicSummary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 30))
        let failures = app.staticTexts["logicFailures"].label
        print("logic checks: \(summary.label); failures: [\(failures)]")
        XCTAssertTrue(summary.label.hasSuffix(" 0 failed"), "\(summary.label): \(failures)")
        XCTAssertFalse(summary.label.hasPrefix("0 passed"), "the checks ran")
    }
}
