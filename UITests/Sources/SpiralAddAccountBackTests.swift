//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, lane T): Add account's start screen had no control on screen to go back (the operator,
// 2026-12-01). Its back button is found by its identifier and tapped, and the screen is left.
//

import XCTest

@MainActor
class SpiralAddAccountBackTests: XCTestCase {
    func testTheBackButtonLeavesAddAccount() {
        let app = Application.launch(.addAccountAlreadySignedIn)
        
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10.0))
        alert.buttons.firstMatch.tap()
        
        let back = app.buttons[A11yIdentifiers.authenticationStartScreen.back]
        XCTAssertTrue(back.waitForExistence(timeout: 10.0), "Add account's start screen shows no back button")
        XCTAssertEqual(back.label, "Back")
        back.tap()
        
        XCTAssertTrue(app.staticTexts["Nothing to see here."].waitForExistence(timeout: 10.0), "the back button didn't cancel adding an account")
        XCTAssertFalse(app.buttons[A11yIdentifiers.authenticationStartScreen.signIn].exists)
    }
}
