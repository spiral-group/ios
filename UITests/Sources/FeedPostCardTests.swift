//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: feed (Brief 0082). A tap on a card's text opens the post and
// a tap on its link opens the link. The card's text used to be the chat's
// selectable `UITextView`, whose recognisers took the tap: nothing opened.
//

import XCTest

@MainActor
class FeedPostCardTests: XCTestCase {
    func testATapOnTheTextOpensThePostAndATapOnTheLinkOpensTheLink() {
        let app = Application.launch(.feedPostCard)

        let card = app.descendants(matching: .any).matching(identifier: A11yIdentifiers.feedScreen.postCard).element(boundBy: 0)
        XCTAssertTrue(card.waitForExistence(timeout: 10.0))
        let text = card.descendants(matching: .any)[A11yIdentifiers.feedScreen.postText]
        XCTAssertTrue(text.waitForExistence(timeout: 5.0), "the card's text is not in the tree")
        let actions = app.staticTexts["feed_card_harness-actions"]

        // The text's last lines are plain words: the link is on the first.
        text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
        XCTAssertTrue(waitForLabel(of: actions, "openPost"), "a tap on the text did '\(actions.label)', not openPost alone")

        // The link is the text's first line, from its leading edge.
        text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 40, dy: 10)).tap()
        // Only the link: a second openPost would push the post over the browser.
        XCTAssertTrue(waitForLabel(of: actions, "openPost, link https://example.org/garden"),
                      "after a tap on the link the card did '\(actions.label)', not the link alone")
    }

    /// 1.0.5: the name's reach, which iOS makes a finger tall, ends where the words begin, and the menu's doesn't.
    func testTheWordsUnderTheNameOpenThePostAndTheMenuKeepsItsReach() {
        let app = Application.launch(.feedPostCard)

        let card = app.descendants(matching: .any).matching(identifier: A11yIdentifiers.feedScreen.postCard).element(boundBy: 1)
        XCTAssertTrue(card.waitForExistence(timeout: 10.0))
        let text = card.descendants(matching: .any)[A11yIdentifiers.feedScreen.postText]
        XCTAssertTrue(text.waitForExistence(timeout: 5.0), "the card's text is not in the tree")
        let actions = app.staticTexts["feed_card_harness-actions"]

        let lineUnderTheName = text.coordinate(withNormalizedOffset: .zero)
        lineUnderTheName.withOffset(CGVector(dx: 15, dy: 1)).tap()
        XCTAssertTrue(waitForLabel(of: actions, "plain openPost"), "a tap at the top of the words did '\(actions.label)'")
        lineUnderTheName.withOffset(CGVector(dx: 15, dy: -12)).tap()
        XCTAssertTrue(waitForLabel(of: actions, "plain openPost, plain openAuthor"), "a tap on the name did '\(actions.label)'")

        // The dots end where the words do, a line above them; the menu's 44 points reach just into the words.
        let endOfTheLine = text.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0))
        for offset in [-12.0, 2.0] {
            endOfTheLine.withOffset(CGVector(dx: -10, dy: offset)).tap()
            let report = app.buttons[A11yIdentifiers.feedScreen.report]
            XCTAssertTrue(report.waitForExistence(timeout: 5.0), "a tap \(offset) points from the words didn't open the menu: '\(actions.label)'")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
            XCTAssertTrue(report.waitForNonExistence(timeout: 5.0))
        }
        XCTAssertEqual(actions.label, "plain openPost, plain openAuthor")
    }

    private func waitForLabel(of element: XCUIElement, _ label: String) -> Bool {
        let predicate = NSPredicate(format: "label == %@", label)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 5.0) == .completed
    }
}
