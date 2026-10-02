import XCTest

@MainActor
class WARBLEUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
    }

    func testTakeScreenshots() throws {
        let app = XCUIApplication()
        setupSnapshot(app)
        app.launch()

        // Give the app a moment to load and animations to finish
        sleep(2)
        
        // Take the main menu/first screenshot
        snapshot("01_MainScreen")

        // We can try to interact if there's an obvious UI element
        // For now, let's just capture the launch state as the primary screenshot
        // If there are buttons, we could tap them, e.g., app.buttons["Play"].tap()
        // sleep(2)
        // snapshot("02_Gameplay")
    }
}
