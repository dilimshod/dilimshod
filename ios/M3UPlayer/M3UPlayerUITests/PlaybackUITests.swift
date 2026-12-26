import XCTest

final class PlaybackUITests: XCTestCase {
    /// Нужен интернет: воспроизводятся тестовые потоки Apple.
    @MainActor
    func testDemoPlaylistPlays() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        capture("1-start")

        app.buttons["Попробовать демо"].tap()
        app.staticTexts["Демо"].tap()
        XCTAssertTrue(app.staticTexts["Все каналы"].waitForExistence(timeout: 10))
        capture("2-groups")

        app.staticTexts["Все каналы"].tap()
        let channel = app.staticTexts["BipBop 16x9"]
        XCTAssertTrue(channel.waitForExistence(timeout: 10))
        capture("3-channels")

        channel.tap()
        waitForPlayback(app)
        capture("4-player")

        app.buttons["Следующий канал"].tap()
        XCTAssertTrue(app.navigationBars["BipBop fMP4"].waitForExistence(timeout: 5))
        waitForPlayback(app)
        capture("5-next")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.navigationBars["BipBop fMP4"].waitForNonExistence(timeout: 10))
        capture("6-landscape")
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    private func waitForPlayback(_ app: XCUIApplication) {
        let playing = NSPredicate(format: "label == %@", "Воспроизведение")
        let status = app.staticTexts["playerStatus"]
        let result = XCTWaiter().wait(for: [expectation(for: playing, evaluatedWith: status)], timeout: 60)
        if result != .completed { capture("failure") }
        XCTAssertEqual(result, .completed, "Состояние плеера: \(status.exists ? status.label : "нет")")
    }

    @MainActor
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
