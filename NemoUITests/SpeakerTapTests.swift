import XCTest

/// Speaker button: tap mutes while talking, tap again reads from the start.
final class SpeakerTapTests: XCTestCase {
    func testMuteAndReadAgain() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uitestSpeak", "Rainbows appear when sunlight enters raindrops and bends, which is called refraction. Inside each drop the light reflects off the back surface and bends again as it leaves. Because each colour bends by a slightly different amount, white light spreads into red, orange, yellow, green, blue and violet. You see a rainbow when the sun is behind you and the rain is in front of you, at an angle of about forty-two degrees."]
        app.launch()

        let speaker = app.descendants(matching: .any)["speakerButton"]
        XCTAssertTrue(speaker.waitForExistence(timeout: 40), "Speaker button missing")
        let muted = app.staticTexts["Muted · tap to read from the start"]

        // The answer reads itself aloud: tap mutes it.
        XCTAssertTrue(wait(for: speaker, label: "Mute", timeout: 10), "Answer wasn't being read aloud")
        speaker.tap()
        XCTAssertTrue(muted.waitForExistence(timeout: 3), "Tap didn't mute")
        XCTAssertEqual(speaker.label, "Read Aloud")

        // A second tap reads from the start, and keeps talking.
        speaker.tap()
        XCTAssertTrue(wait(for: speaker, label: "Mute", timeout: 3), "Tap didn't restart reading")
        sleep(2)
        XCTAssertEqual(speaker.label, "Mute", "Restarted speech stopped immediately")
    }

    private func wait(for element: XCUIElement, label: String, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "label == %@", label)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }
}
