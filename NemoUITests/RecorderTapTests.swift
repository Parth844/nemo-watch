import XCTest

/// Drives the meeting recorder with real taps (the Stop bug only showed up with touches).
final class RecorderTapTests: XCTestCase {
    func testStartPauseWakeStop() throws {
        let app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "Microphone") { alert in
            for label in ["Allow", "OK"] where alert.buttons[label].exists { alert.buttons[label].tap(); return true }
            return false
        }
        app.launch()

        let record = app.buttons["recordMeeting"]
        for _ in 0..<6 where !record.isHittable { app.swipeUp() }
        XCTAssertTrue(record.waitForExistence(timeout: 5), "Record Meeting card missing")
        record.tap()

        let start = app.buttons["meetingStart"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        app.tap() // lets the interruption monitor handle the mic prompt if it appears

        let pause = app.buttons["meetingPause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10), "Recorder didn't start")
        XCTAssertEqual(pause.label, "Pause")
        pause.tap()
        XCTAssertTrue(NSPredicate(format: "label == 'Resume'").evaluate(with: pause) || pause.label == "Resume" || app.buttons["Resume"].waitForExistence(timeout: 3),
                      "Pause tap didn't register")
        pause.tap()
        sleep(1)
        XCTAssertEqual(pause.label, "Pause", "Resume tap didn't register")

        // Let the screen go black, then tap to wake: Stop must be tappable again.
        sleep(33)
        app.tap()
        let stop = app.buttons["meetingStop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 3))
        XCTAssertTrue(stop.isHittable, "Stop isn't hittable after waking")
        stop.tap()

        XCTAssertTrue(app.staticTexts["Meeting"].waitForExistence(timeout: 30) || app.navigationBars["Meeting"].waitForExistence(timeout: 1),
                      "Stop didn't finish and open the meeting")
    }
}
