import XCTest

final class Immich_ViewerUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it's important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testPasswordSubmissionFocusesSignIn() {
        let app = launchSignIn()
        XCUIRemote.shared.press(.select)
        submitKeyboard(app, action: "next")
        enterEmail(app, useSuggestion: false)
        submitKeyboard(app, text: "test-password", action: "done")
        XCTAssertTrue(app.buttons["Sign In"].wait(for: \.hasFocus, toEqual: true, timeout: 3))
    }

    @MainActor
    func testAPIKeySubmissionFromEmailFocusesSignIn() {
        let app = launchSignIn()
        let remote = XCUIRemote.shared
        for _ in 0..<4 { remote.press(.down) }
        XCTAssertTrue(app.buttons["Use API key instead"].hasFocus)
        remote.press(.select)
        for _ in 0..<3 { remote.press(.up) }
        XCTAssertTrue(app.textFields.element(boundBy: 1).hasFocus)
        remote.press(.select)
        enterEmail(app, useSuggestion: true)
        submitKeyboard(app, text: "test-key", action: "done")
        XCTAssertTrue(app.buttons["Sign In"].wait(for: \.hasFocus, toEqual: true, timeout: 3))
    }

    @MainActor
    private func launchSignIn() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()

        let server = app.textFields.element(boundBy: 0)
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        XCTAssertTrue(server.hasFocus)
        return app
    }

    @MainActor
    private func enterEmail(_ app: XCUIApplication, useSuggestion: Bool) {
        // tvOS offers recently entered email addresses before showing the keyboard.
        let email = "test@example.com"
        if app.cells.firstMatch.waitForExistence(timeout: 2) {
            if useSuggestion && app.cells[email].exists && app.cells[email].hasFocus {
                XCUIRemote.shared.press(.select)
                return
            }
            // The last row opens the keyboard for a new address.
            for _ in 1..<app.cells.count { XCUIRemote.shared.press(.down) }
            XCUIRemote.shared.press(.select)
        }
        submitKeyboard(app, text: email, action: "next")
    }

    @MainActor
    private func submitKeyboard(_ app: XCUIApplication, text: String = "", action: String) {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        if !text.isEmpty { app.typeText(text) }
        let button = app.buttons[action]
        XCTAssertTrue(button.waitForExistence(timeout: 3))
        for _ in 0..<5 {
            if button.hasFocus { break }
            XCUIRemote.shared.press(.down)
        }
        XCTAssertTrue(button.hasFocus)
        XCUIRemote.shared.press(.select)
    }

    @MainActor
    func testLaunchPerformance() throws {
        if #available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 7.0, *) {
            // This measures how long it takes to launch your application.
            measure(metrics: [XCTApplicationLaunchMetric()]) {
                XCUIApplication().launch()
            }
        }
    }
}
