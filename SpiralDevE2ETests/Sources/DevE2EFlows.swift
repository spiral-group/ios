//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (decision 146): the flows several scenarios share — signing
// in on the dev MAS, the onboarding prompts, signing out, the seed-phrase
// registration on identity-login. The web pages run in SafariViewService,
// the sheet that asks to sign in in SpringBoard.
//
// Secrets: a password goes from its 0600 file to the field through the
// pasteboard, and the phrase words are read from the page and tapped by
// point, so neither appears in a query, an activity title or a log.
//

import UIKit
import XCTest

extension DevE2ETestCase {
    var homeAvatar: XCUIElement {
        element(A11yIdentifiers.homeScreen.userAvatar)
    }

    var startSignIn: XCUIElement {
        element(A11yIdentifiers.authenticationStartScreen.signIn)
    }

    /// The screens that can stand between a sign-in and the Chats list.
    var onboardingPrompts: [XCUIElement] {
        [element(A11yIdentifiers.identityConfirmationScreen.skip),
         element(A11yIdentifiers.notificationPermissionsScreen.notNow),
         element(A11yIdentifiers.aiConsentPromptScreen.allow)]
    }
    
    // MARK: - Accounts

    /// Launches the app and leaves `person` signed in on the Chats list,
    /// signing out whoever else is and walking the onboarding prompts.
    func ensureSignedIn(_ person: DevE2EFixture.Person, allowAI: Bool = true) async throws {
        if try await launchToKnownState(allowAI: allowAI) {
            if try currentAccount() == person.mxid { return }
            try signOut()
        }
        try await signInWithPassword(person)
        try completeOnboarding(allowAI: allowAI)
    }
    
    /// Launches the app and leaves it on the start screen.
    func ensureSignedOut() async throws {
        if try await launchToKnownState(allowAI: true) {
            try signOut()
        }
    }
    
    /// Launches the app; true when someone is signed in (and past the
    /// prompts a launch can show: the identity check, notifications, AI).
    func launchToKnownState(allowAI: Bool) async throws -> Bool {
        try await launchApp()
        guard let state = firstAppearing([startSignIn, homeAvatar] + onboardingPrompts, timeout: 60) else {
            throw DevE2EError.flow("the app showed neither the Chats list nor the start screen")
        }
        if state == 0 { return false }
        try completeOnboarding(allowAI: allowAI)
        return true
    }
    
    /// A button of the start screen, once a tap can land. 1.0.5 covers the
    /// screen with «signed out» for an account the server ended (a run before
    /// this one deleted it), and only once the server has answered.
    func tapOnStartScreen(_ button: XCUIElement, _ what: String) throws {
        try require(button, timeout: 30, what)
        let noticeRead = element(A11yIdentifiers.remoteLogoutScreen.done)
        let reachable = waitUntil(30) {
            if canTap(noticeRead) { noticeRead.tap() }
            return !noticeRead.exists && canTap(button)
        }
        guard reachable else {
            attachHierarchy("\(what) can't be tapped")
            throw DevE2EError.flow("\(what) can't be tapped")
        }
        settle(1)
        try tap(button, what)
    }

    /// The MXID Settings shows; Settings is closed again.
    func currentAccount() throws -> String {
        try openSettings()
        let mxid = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '@' AND label ENDSWITH ':localhost'")).firstMatch
        try require(mxid, "the account's MXID in Settings")
        let value = mxid.label
        try closeSettings()
        return value
    }

    func openSettings() throws {
        try require(homeAvatar, timeout: 30, "the Chats list")
        homeAvatar.tap()
        try require(element(A11yIdentifiers.settingsScreen.account), "Settings")
    }

    /// Settings is a tab: leaving it is going back to Chats.
    func closeSettings() throws {
        try tap(element(A11yIdentifiers.homeTabs.chats), "the Chats tab")
        try require(element(A11yIdentifiers.homeScreen.startChat), "the Chats list")
    }

    func signOut() throws {
        try openSettings()
        let logout = element(A11yIdentifiers.settingsScreen.logout)
        for _ in 0..<4 where !logout.isHittable {
            app.swipeUp()
        }
        try tap(logout, "Settings › Sign out")
        let confirmations = [startSignIn,
                             app.alerts.buttons[A11yIdentifiers.alertInfo.primaryButton].firstMatch,
                             app.buttons.matching(NSPredicate(format: "label == 'Sign out'")).firstMatch]
        let end = Date().addingTimeInterval(60)
        while Date() < end {
            switch firstAppearing(confirmations, timeout: 5) {
            case 0: return
            case 1: confirmations[1].tap()
            case 2: if confirmations[2].isHittable { confirmations[2].tap() }
            default: break
            }
            settle(1)
        }
        throw DevE2EError.flow("signing out did not reach the start screen")
    }

    // MARK: - Sign in (dev MAS, password)

    func signInWithPassword(_ person: DevE2EFixture.Person) async throws {
        guard let passwordFile = person.passwordFile else { throw DevE2EError.flow("\(person.mxid) has no password file") }
        try tapOnStartScreen(startSignIn, "Sign in")
        try confirmWebAuthenticationSheet()

        let username = webView.textFields.matching(NSPredicate(format: "label CONTAINS[c] 'Username'")).firstMatch
        try passRememberedMASSession(until: username)
        try require(username, timeout: 30, "the MAS sign-in page")
        username.tap()
        settle(1)
        dismissKeyboardTip()
        username.typeText(person.localpart)

        let password = webView.secureTextFields.firstMatch
        try require(password, "the MAS password field")
        try await pasteSecret(fromFile: passwordFile, into: password)
        try tap(webView.buttons["Continue"].firstMatch, "MAS › Continue")
        try finishWebSignIn()
    }

    /// MAS remembers the last web session: a signed-in one offers «Sign out» /
    /// «Another account», a deleted one «Account deleted» with «Sign in».
    func passRememberedMASSession(until page: XCUIElement) throws {
        let leave = webView.buttons.matching(NSPredicate(format: "label == 'Sign out' OR label == 'Another account' OR label == 'Use another account' OR label == 'Sign in'")).firstMatch
        for _ in 0..<3 {
            guard firstAppearing([page, leave], timeout: 30) == 1 else { return }
            leave.tap()
            settle(1)
        }
    }
    
    /// «"Spiral" Wants to Use "localhost" to Sign In» → Continue.
    func confirmWebAuthenticationSheet() throws {
        try tap(springboard.buttons["Continue"].firstMatch, timeout: 30, "the system sign-in sheet")
        try require(webView, timeout: 20, "the sign-in web sheet")
    }

    /// Save Password → Not Now; «Continue to Spiral?» → Continue; until the
    /// web sheet is gone.
    func finishWebSignIn() throws {
        let end = Date().addingTimeInterval(120)
        let appScreens = onboardingPrompts + [element(A11yIdentifiers.aiConsentPromptScreen.notNow), homeAvatar]
        while Date() < end {
            // The app's own next screen is up: the sheet is gone, though its last
            // controls can linger in the tree half gone, and asking one whether it
            // takes a tap fails the test (ID1b, 2026-11-29: «Activation point invalid»).
            if appScreens.contains(where: \.exists) {
                // A «Save Password?» can still come up over the app: keep
                // dismissing it a moment longer (`canTap` reads the frame from a
                // snapshot, so a lingering control can't fail the test).
                let grace = Date().addingTimeInterval(3)
                while Date() < grace {
                    for notNow in [app.buttons["Not Now"], springboard.buttons["Not Now"], webView.buttons["Not Now"]] where canTap(notNow) {
                        notNow.tap()
                    }
                    settle(0.5)
                }
                return
            }
            for notNow in [app.buttons["Not Now"], springboard.buttons["Not Now"], webView.buttons["Not Now"]] where notNow.exists && notNow.isHittable {
                settle(1) // the sheet animates up; a tap while it moves misses
                // It may have gone meanwhile: a tap on a gone element fails the test.
                if notNow.exists, notNow.isHittable { notNow.tap() }
            }
            if webView.state != .runningForeground || !webView.webViews.firstMatch.exists {
                if app.wait(for: .runningForeground, timeout: 5) { return }
            }
            let consent = webView.buttons["Continue"].firstMatch
            if consent.exists, consent.isHittable {
                consent.tap()
            }
            settle(1)
        }
        throw DevE2EError.flow("the web sign-in did not hand back to the app")
    }

    /// Notifications → Not now, AI consent → Allow (or Not now), in either
    /// order; done when the Chats list shows with neither prompt on it.
    func completeOnboarding(allowAI: Bool) throws {
        let prompts = [element(A11yIdentifiers.identityConfirmationScreen.skip),
                       element(A11yIdentifiers.notificationPermissionsScreen.notNow),
                       element(allowAI ? A11yIdentifiers.aiConsentPromptScreen.allow : A11yIdentifiers.aiConsentPromptScreen.notNow)]
        let end = Date().addingTimeInterval(120)
        var quietSince: Date?
        while Date() < end {
            if let prompt = prompts.first(where: canTap) {
                prompt.tap()
                quietSince = nil
            } else if canTap(homeAvatar) {
                // Consent is fetched asynchronously: give it a moment to show.
                if let quietSince, Date().timeIntervalSince(quietSince) > 5 { return }
                quietSince = quietSince ?? Date()
            } else {
                quietSince = nil
            }
            settle(0.5)
        }
        throw DevE2EError.flow("the onboarding prompts did not end on the Chats list")
    }
    
    // MARK: - Secrets

    /// Puts the file's content into a field without typing it: the
    /// pasteboard, the field's Paste, the pasteboard emptied again.
    func pasteSecret(fromFile path: String, into field: XCUIElement) async throws {
        let secret = try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else { throw DevE2EError.flow("the secret file is empty") }
        // The keyboard's bar covers the next field: put the keyboard away first.
        dismissWebKeyboard()
        field.tap()
        settle(2)
        // Password AutoFill may ask for Face ID first; there is nothing saved to fill.
        if springboard.staticTexts["Face ID"].exists || webView.staticTexts["Face ID"].exists {
            try await helper.sim("faceid-nomatch")
            settle(2)
        }
        UIPasteboard.general.string = secret
        defer { UIPasteboard.general.items = [] }
        let pasteItems = [webView.menuItems["Paste"].firstMatch, webView.buttons["Paste"].firstMatch,
                          app.menuItems["Paste"].firstMatch, springboard.menuItems["Paste"].firstMatch]
        field.tap()
        if firstAppearing(pasteItems, timeout: 2) == nil {
            field.press(forDuration: 1.2)
        }
        guard let index = firstAppearing(pasteItems, timeout: 5) else {
            attachHierarchy("no Paste offered")
            throw DevE2EError.flow("the field offered no Paste")
        }
        pasteItems[index].tap()
        settle(1)
        guard (field.value as? String)?.count == secret.count else {
            throw DevE2EError.flow("the pasted secret did not land whole")
        }
    }
    
    /// The web sheet's and SpringBoard's element trees, for a step that
    /// could not find its control. Called before any secret is in a field.
    func attachHierarchy(_ name: String) {
        for (label, root) in [("web sheet", webView), ("springboard", springboard)] {
            let attachment = XCTAttachment(string: root.debugDescription)
            attachment.name = "\(name): \(label)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
    
    // MARK: - Registration (identity-login, seed phrase)

    /// From the start screen, the invitation `spiral://join/<inviteCode>`:
    /// Create account → the dev MAS → identity-login, one question a step
    /// since 2026-11-21: the name, the username, the Terms, the phrase. With
    /// `checkTermsRefusal` the Terms step must not go on before the tick. With
    /// `inviter` the banner must name them before Create account.
    func registerWithSeedPhrase(_ person: DevE2EFixture.Person, inviteCode: String, inviter: String? = nil,
                                checkTermsRefusal: Bool) async throws {
        try await openLink("spiral://join/\(inviteCode)")
        let banner = element(A11yIdentifiers.authenticationStartScreen.invitedBanner)
        try require(banner, timeout: 30, "the invitation banner")
        if let inviter {
            // The banner says «You were invited» at once and the name once the link is resolved.
            let named = waitUntil(30) { banner.label.contains(inviter) }
            guard named else { throw DevE2EError.flow("the banner does not name \(inviter): '\(banner.label)'") }
        }
        // The invitation swaps the two buttons, so a tap at once can hit the one on its way out.
        try tapOnStartScreen(element(A11yIdentifiers.authenticationStartScreen.createAccount), "Create account")
        try confirmWebAuthenticationSheet()

        let seedPhrase = webControl(NSPredicate(format: "label CONTAINS[c] 'Seed Phrase'"))
        try passRememberedMASSession(until: seedPhrase)
        try tap(seedPhrase, timeout: 30, "MAS › Continue with Seed Phrase")
        try openNameStep()

        // Cyrillic on purpose: typeText, not HID.
        try answer("Display name", person.displayName, "identity-login › the name")
        // «Next» waits for the page to find the username free.
        try answer("Username", person.localpart, "identity-login › the username")

        try require(termsRow(), timeout: 20, "identity-login › the Terms step")
        if checkTermsRefusal {
            guard nextButton.exists, !nextButton.isEnabled else {
                throw DevE2EError.flow("identity-login offers Next without the Terms ticked")
            }
            tapFrame(nextButton)
            settle(1)
            guard !phraseCover.exists else {
                throw DevE2EError.flow("the phrase step opened without the Terms ticked")
            }
        }
        try tickTerms()
        try tap(nextButton, "identity-login › the Terms › Next")

        try tap(phraseCover, timeout: 30, "identity-login › Show the words")
        settle(1)
        _ = try readPhraseWords()
        // No word quiz since 2026-11-19: showing the words unlocked the tick, the tick
        // unlocks «Create account».
        let saved = webPage.switches.matching(NSPredicate(format: "label CONTAINS 'written the phrase down'")).firstMatch
        try require(saved, "identity-login › I've written the phrase down")
        try revealInWeb(saved, "identity-login › I've written the phrase down")
        tapFrame(saved)
        settle(0.5)
        let create = webPage.buttons["Create account"].firstMatch
        try require(create, "identity-login › Create account")
        guard waitUntil(5, { create.isEnabled }) else { throw DevE2EError.flow("Create account stays off: the phrase was not acknowledged") }
        create.tap()
        try tap(webPage.buttons["Later"].firstMatch, timeout: 60, "identity-login › the passkey, Later")
        try finishWebSignIn()
    }

    /// The page itself, without Safari's own controls: the keyboard's bar and
    /// its return key are called «Next» too.
    private var webPage: XCUIElement {
        webView.webViews.firstMatch
    }

    /// Lies over the words until tapped; it is the only «Show» while it is up.
    private var phraseCover: XCUIElement {
        webPage.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show the words'")).firstMatch
    }

    private var nextButton: XCUIElement {
        webPage.buttons["Next"].firstMatch
    }

    /// Up to «What's your name?». An invitation opens «Sign up» by itself, and
    /// the question how to sign in shows only where there is a choice.
    private func openNameStep() throws {
        let name = webPage.textFields["Display name"].firstMatch
        let withPhrase = webPage.radioButtons.matching(NSPredicate(format: "label CONTAINS[c] 'phrase'")).firstMatch
        let signUp = webControl(NSPredicate(format: "label == 'Sign up'"))
        for _ in 0..<3 {
            // The tab is there before the page's script opens a step: wait for the step first.
            switch firstAppearing([name, withPhrase], timeout: 20) {
            case 0:
                return
            case 1:
                tapFrame(withPhrase)
                try tap(webPage.buttons["Create with a phrase"].firstMatch, "identity-login › Create with a phrase")
            default:
                if signUp.exists { signUp.tap() }
            }
            settle(1)
        }
        // No phrase is on the page yet: its texts say which step it stopped at.
        let page = try staticTexts(in: webView.snapshot()).map(\.label).joined(separator: " | ")
        throw DevE2EError.flow("identity-login › «What's your name?» did not appear; the page says: \(page.prefix(400))")
    }

    /// Types one step's answer and goes on.
    private func answer(_ field: String, _ text: String, _ what: String) throws {
        let input = webPage.textFields[field].firstMatch
        try require(input, timeout: 20, what)
        // The page suggests a username from the name: go to its end and delete it. An empty field reads as its placeholder.
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        settle(1)
        dismissKeyboardTip()
        if let suggested = input.value as? String, !suggested.isEmpty, suggested != input.placeholderValue {
            input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: suggested.count))
        }
        input.typeText(text)
        guard input.value as? String == text else {
            throw DevE2EError.flow("\(what): the field holds '\(input.value as? String ?? "")', not '\(text)'")
        }
        dismissWebKeyboard()
        guard waitUntil(20, { nextButton.exists && nextButton.isEnabled }) else {
            attachHierarchy("Next stays off")
            throw DevE2EError.flow("\(what): Next stays off")
        }
        try tap(nextButton, "\(what) › Next")
    }

    /// A button, link or tab on a web page: WebKit exposes `<a>` and
    /// `role=tab` as their own types.
    func webControl(_ predicate: NSPredicate) -> XCUIElement {
        let types = [XCUIElement.ElementType.button, .link, .tab].map(\.rawValue)
        let typed = NSPredicate(format: "elementType IN %@", types)
        return webView.descendants(matching: .any).matching(NSCompoundPredicate(andPredicateWithSubpredicates: [typed, predicate])).firstMatch
    }
    
    /// After a simulator reset (`spiral-dev-sim.sh reset`) the keyboard's
    /// first appearance covers its lower half with the slide-to-type tip
    /// («Speed up your typing…», Continue). Taps meant for the next field land
    /// on it, and its Continue is a second "Continue" on the web sheet: S02
    /// failed with "the field offered no Paste" that way (2026-10-14).
    func dismissKeyboardTip() {
        for root in [webView, app].compactMap(\.self) {
            let tip = root.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Speed up your typing'")).firstMatch
            guard tip.exists else { continue }
            let below = tip.frame.maxY
            let close = root.buttons.matching(NSPredicate(format: "label == 'Continue'")).allElementsBoundByIndex
                .first { $0.frame.minY > below && $0.isHittable }
            close?.tap()
            settle(1)
        }
    }
    
    func dismissWebKeyboard() {
        dismissKeyboardTip()
        for done in [webView.buttons["Done"].firstMatch, app.buttons["Done"].firstMatch, webView.toolbars.buttons.element(boundBy: 0)] where done.exists && done.isHittable {
            done.tap()
            break
        }
        settle(0.5)
    }

    /// The Terms checkbox, or its text: its label holds the two links.
    private func termsRow() -> XCUIElement {
        let predicate = NSPredicate(format: "label BEGINSWITH 'I am 16 or older and I agree to the'")
        let candidates = [webPage.switches, webPage.checkBoxes, webPage.staticTexts].map { $0.matching(predicate).firstMatch }
        return firstAppearing(candidates, timeout: 20).map { candidates[$0] } ?? candidates[0]
    }

    private func tickTerms() throws {
        // The checkbox's text holds the Terms and Privacy links, and since
        // decision 205's «16 or older» it runs to two lines. WebKit may expose
        // the box, or only the text, with the whole row's frame: a tap on its
        // centre lands on a link and the sheet leaves the form. So tap the
        // row's left edge, where the box is.
        let row = termsRow()
        try require(row, "identity-login › the Terms checkbox")
        // A coordinate tap skips XCUITest's own scrolling: bring the row into reach first.
        try revealInWeb(row, "identity-login › the Terms checkbox")
        let frame = row.frame
        let origin = webView.coordinate(withNormalizedOffset: .zero)
        // A box exposed on its own (a switch or checkbox narrower than its
        // row) is tapped in its centre. A row is wide and the box sits at its
        // left, first line; `app.css` gives it 1.2rem with a 0.6rem gap, so the
        // text starts ~29 pt right of the box's edge: 22 pt left of the text
        // is inside the box.
        let isBoxAlone = row.elementType != .staticText && frame.width < 60
        let point = isBoxAlone
            ? CGVector(dx: frame.midX - webView.frame.minX, dy: frame.midY - webView.frame.minY)
            : CGVector(dx: frame.minX - webView.frame.minX + (row.elementType == .staticText ? -22 : 12),
                       dy: frame.minY - webView.frame.minY + 12)
        origin.withOffset(point).tap()
        // Still on the step, and the tick took: a link that took the tap would leave it.
        guard waitUntil(5, { nextButton.exists && nextButton.isEnabled }) else {
            attachHierarchy("the Terms not ticked")
            throw DevE2EError.flow("identity-login › ticking the Terms did not turn Next on (a link may have taken the tap)")
        }
    }

    /// The 12 words of the phrase card, in order: 1-6 down the left, 7-12
    /// down the right. They sit between the step's lead text and the warning;
    /// the numbers are hidden from AX.
    private func readPhraseWords() throws -> [String] {
        let texts = try staticTexts(in: webView.snapshot())
        guard let top = texts.first(where: { $0.label.hasPrefix("In order") })?.frame,
              let bottom = texts.first(where: { $0.label.contains("keep this phrase") })?.frame else {
            throw DevE2EError.flow("the phrase card is not on the page")
        }
        let words = texts
            .filter { $0.frame.minY > top.maxY && $0.frame.maxY < bottom.minY && $0.label.range(of: "^[a-z]+$", options: .regularExpression) != nil }
        guard words.count == 12, let left = words.map(\.frame.minX).min(), let right = words.map(\.frame.minX).max() else {
            throw DevE2EError.flow("the phrase card showed \(words.count) words, not 12")
        }
        let middle = (left + right) / 2
        return words
            .sorted { ($0.frame.minX > middle ? 1 : 0, $0.frame.minY) < ($1.frame.minX > middle ? 1 : 0, $1.frame.minY) }
            .map(\.label)
    }

    /// Swipes the web page until the element's frame is on screen.
    func revealInWeb(_ element: XCUIElement, _ what: String) throws {
        let bottom = webView.frame.height - 100
        for _ in 0..<6 where element.frame.maxY > bottom {
            webView.swipeUp()
            settle(0.7)
        }
        guard element.frame.maxY <= bottom, element.frame.minY > 100 else {
            throw DevE2EError.flow("\(what) could not be scrolled into reach")
        }
    }
    
    /// A tap on the element's frame: a styled checkbox's input has no
    /// activation point of its own, its label row takes the tap.
    func tapFrame(_ element: XCUIElement) {
        let frame = element.frame
        webView.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.minX + min(24, frame.width / 2), dy: frame.midY))
            .tap()
    }
    
    private func staticTexts(in snapshot: XCUIElementSnapshot) throws -> [(label: String, frame: CGRect)] {
        elements(of: .staticText, in: snapshot)
    }

    private func elements(of type: XCUIElement.ElementType, in snapshot: XCUIElementSnapshot) -> [(label: String, frame: CGRect)] {
        var found: [(label: String, frame: CGRect)] = []
        var stack = [snapshot]
        while let node = stack.popLast() {
            if node.elementType == type, !node.label.isEmpty { found.append((node.label, node.frame)) }
            stack.append(contentsOf: node.children)
        }
        return found
    }
}
