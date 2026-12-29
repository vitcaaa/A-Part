import XCTest

final class NavigationUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(_ mode: String, _ language: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemoMode", mode, "-uiLanguage", language]
        app.launch()
        return app
    }

    func testTabBarSwitchesBetweenComputerAndSettings() {
        let app = launch("home", "en")
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 15), "нижней панели нет")
        XCTAssertTrue(app.buttons["computer-1"].exists, "нет карточки ПК")

        tabs.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "вкладка настроек не открылась")

        let guide = app.buttons["setup-guide"]
        for _ in 0..<8 where !guide.isHittable { app.swipeUp() }
        guide.tap()
        XCTAssertTrue(app.navigationBars["Setup guide"].waitForExistence(timeout: 5), "руководство не открылось из настроек")

        tabs.buttons["Computers"].tap()
        XCTAssertTrue(app.buttons["computer-1"].waitForExistence(timeout: 5), "не вернулись на вкладку ПК")
    }

    func testFirstLaunchLanguageChoice() {
        let app = launch("language", "en")
        XCTAssertTrue(app.staticTexts["Choose your language"].waitForExistence(timeout: 15), "нет экрана выбора языка")
        app.buttons["language-es"].tap()
        XCTAssertTrue(app.staticTexts["Seleccione el idioma"].waitForExistence(timeout: 5), "язык не сменился сразу")
        app.buttons["language-continue"].tap()
        XCTAssertTrue(app.tabBars.buttons["Ajustes"].waitForExistence(timeout: 5), "после выбора не открылся главный экран на испанском")
    }

    func testLanguageChangesInSettings() {
        let app = launch("settings", "en")
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
        let picker = app.buttons["language-picker"]
        for _ in 0..<8 where !picker.isHittable { app.swipeUp() }
        picker.tap()
        app.buttons["Português"].tap()
        XCTAssertTrue(app.navigationBars["Ajustes"].waitForExistence(timeout: 5), "настройки не перевелись")
        XCTAssertTrue(app.tabBars.buttons["Computadores"].exists, "вкладки не перевелись")
    }
}
