import XCTest

final class TransferCardUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemoMode", "transfer", "-uiLanguage", "en"]
        app.launch()
        return app
    }

    private func fingerTap(_ e: XCUIElement) {
        e.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.25)).tap()
    }

    func testCloseButtonDismissesDoneDownload() {
        let app = launch()
        let title = app.staticTexts["Report.zip"]
        XCTAssertTrue(title.waitForExistence(timeout: 15), "карточка скачанного файла не появилась")
        let close = app.buttons["transferClose-d1"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        fingerTap(close)
        XCTAssertTrue(title.waitForNonExistence(timeout: 3), "крестик не закрыл карточку скачанного файла")
    }

    func testCloseButtonDismissesDoneUpload() {
        let app = launch()
        let title = app.staticTexts["IMG_0412.HEIC"]
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        fingerTap(app.buttons["transferClose-u2"])
        XCTAssertTrue(title.waitForNonExistence(timeout: 3), "крестик не закрыл карточку выгрузки")
    }
}
