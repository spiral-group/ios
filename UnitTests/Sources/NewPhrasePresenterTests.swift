//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: Brief 0075 — how the identity page's return is read.
//

import AuthenticationServices
import Combine
import os
@testable import Spiral
import SwiftUI
import Testing

struct NewPhrasePresenterTests {
    // AGENT-PLATFORM (1.0.4, lane AR): the page's return counts only with the open flow's `return_nonce`, once.
    private static let nonce = "2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80"
    
    @Test
    func aChangedPhraseWithTheFlowsNonceIsReportedAsChangedOnce() {
        let gate = Self.makeGate()
        let changed = URL(string: "spiral://phrase-changed?result=changed&nonce=\(Self.nonce)")
        
        #expect(NewPhrasePresenter.outcome(for: changed, returnGate: gate) == .changed)
        #expect(NewPhrasePresenter.outcome(for: changed, returnGate: gate) == .cancelled, "The nonce is single use.")
    }
    
    @Test(arguments: ["spiral://phrase-changed?result=changed",
                      "spiral://phrase-changed?result=changed&nonce=",
                      "spiral://phrase-changed?result=changed&nonce=cP97daPCnq0HZEi2ySRolxdZD8zCgAYbphzHcjmPiE0",
                      "spiral://phrase-changed?result=changed&nonce=2XTKIMUVMG2MXO6288FS38BAFC7OAKLKKHZTCCV2G80",
                      "spiral://apple-linked?result=changed&nonce=2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80",
                      "https://phrase-changed?result=changed&nonce=2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80"])
    func aReturnWithoutTheFlowsNonceChangesNothingAndLeavesTheFlowOpen(url: String) {
        let gate = Self.makeGate()
        
        #expect(NewPhrasePresenter.outcome(for: URL(string: url), returnGate: gate) == .cancelled)
        #expect(gate.isOpen, "Another link doesn't use up the flow's nonce.")
        #expect(NewPhrasePresenter.outcome(for: URL(string: "spiral://phrase-changed?result=changed&nonce=\(Self.nonce)"), returnGate: gate) == .changed)
    }
    
    @Test
    func aCancelWithTheFlowsNonceEndsTheFlowQuietly() {
        let gate = Self.makeGate()
        
        #expect(NewPhrasePresenter.outcome(for: URL(string: "spiral://phrase-changed?result=cancelled&nonce=\(Self.nonce)"), returnGate: gate) == .cancelled)
        #expect(!gate.isOpen)
        #expect(NewPhrasePresenter.outcome(for: URL(string: "spiral://phrase-changed?result=changed&nonce=\(Self.nonce)"), returnGate: gate) == .cancelled)
    }
    
    /// A sealed ticket that no longer opens returns `cancelled` without a nonce: ignored, so the flow ends as a plain cancel.
    @Test
    func everythingElseIsACancel() {
        #expect(NewPhrasePresenter.outcome(for: URL(string: "spiral://phrase-changed?result=cancelled"), returnGate: Self.makeGate()) == .cancelled)
        #expect(NewPhrasePresenter.outcome(for: URL(string: "spiral://phrase-changed?nonce=\(Self.nonce)"), returnGate: Self.makeGate()) == .cancelled)
        #expect(NewPhrasePresenter.outcome(for: URL(string: "spiral://join/abc?result=changed&nonce=\(Self.nonce)"), returnGate: Self.makeGate()) == .cancelled)
        #expect(NewPhrasePresenter.outcome(for: nil, returnGate: Self.makeGate()) == .cancelled)
    }
    
    /// Only the in-app web session's callback reaches a flow: the same link opened by another app parses into no
    /// route, and the app drops its own scheme rather than bounce it to the browser.
    @Test(arguments: ["spiral://phrase-changed?result=changed&nonce=2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80",
                      "spiral://phrase-changed?result=changed",
                      "spiral://apple-linked?result=linked&nonce=2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80",
                      "spiral://apple-linked?result=taken"])
    func aReturnLinkFromOutsideTheWebSessionIsIgnored(url: String) throws {
        let url = try #require(URL(string: url))
        #expect(AppRouteURLParser(appSettings: .volatile()).route(from: url) == nil)
        #expect(Application.isOwnScheme(url))
    }
    
    /// 1.0.4 hardening (lane AR): the same link through the app's deep-link entry while the flow is open changes nothing;
    /// the web session's callback with the flow's nonce then acts, once.
    @Test
    func aReturnLinkByOpenURLWhileTheFlowIsOpenChangesNothing() throws {
        let link = try AgentPlatformService.identityPageLink("https://id.spiral.md/phrase/reset?ticket=t", returnNonce: Self.nonce, identityHost: "id.spiral.md").get()
        let returnGate = NewPhrasePresenter.returnGate(for: link)
        let returnLink = try #require(URL(string: "spiral://phrase-changed?result=changed&nonce=\(Self.nonce)"))
        
        #expect(AppRouteURLParser(appSettings: .volatile()).route(from: returnLink) == nil)
        #expect(Application.isOwnScheme(returnLink))
        #expect(returnGate.isOpen)
        
        #expect(NewPhrasePresenter.outcome(after: .returned(returnLink), returnGate: returnGate) == .changed)
        #expect(NewPhrasePresenter.outcome(after: .returned(returnLink), returnGate: returnGate) == .cancelled, "Once.")
    }
    
    // MARK: - The wait for the scene after Face ID (review, 1.0.3 new phrase)
    
    @Test
    func theWaitEndsOnceTheSceneIsActive() async {
        let states = SceneStates([.foregroundInactive, .foregroundInactive, .foregroundActive])
        let wait = await IdentityPageSession.waitForActiveScene(activationState: states.next, hasEnteredBackground: { false }, interval: .zero)
        #expect(wait == .active)
    }
    
    /// Swiping home during Face ID cancels: on return the page must not open unprompted.
    @Test
    func aTripToTheBackgroundCancelsTheWait() async {
        let states = SceneStates([.foregroundInactive, .background, .foregroundInactive, .foregroundActive])
        let wait = await IdentityPageSession.waitForActiveScene(activationState: states.next, hasEnteredBackground: { false }, interval: .zero)
        #expect(wait == .wentToBackground)
    }
    
    /// The app suspended mid-wait wakes up to an active scene; the notification it missed in the loop still counts.
    @Test
    func aBackgroundTripTheLoopDidNotSeeStillCancels() async {
        let wait = await IdentityPageSession.waitForActiveScene(activationState: { .foregroundActive }, hasEnteredBackground: { true }, interval: .zero)
        #expect(wait == .wentToBackground)
    }
    
    /// review L1: a swipe home while the ticket is requested (before the page's wait begins) still cancels on return.
    @MainActor
    @Test
    func aTripToTheBackgroundDuringTheTicketRequestCancels() async throws {
        let service = AgentPlatformServiceMock()
        let ticketURL = try #require(URL(string: "https://id.spiral.md/phrase/reset?ticket=t"))
        service.createPhraseResetClosure = {
            await MainActor.run {
                NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: nil)
            }
            return .success(IdentityPageLink(url: ticketURL, returnNonce: Self.nonce))
        }
        let authenticator = DeviceOwnerAuthenticatorMock()
        authenticator.authenticateReasonReturnValue = .authenticated
        // A window with no scene: its state never reads active, so only the noted trip can end the wait quickly.
        let presenter = NewPhrasePresenter(agentPlatformService: service, presentationAnchor: UIWindow(), authenticator: authenticator)
        
        let started = ContinuousClock.now
        #expect(await presenter.start() == .cancelled)
        #expect(ContinuousClock.now - started < .seconds(5), "Cancelled at once, not after the wait ran out.")
    }
    
    @Test
    func aSceneThatNeverBecomesActiveTimesOut() async {
        let wait = await IdentityPageSession.waitForActiveScene(activationState: { .foregroundInactive },
                                                                hasEnteredBackground: { false },
                                                                attempts: 3,
                                                                interval: .zero)
        #expect(wait == .timedOut)
    }
    
    // MARK: - A failure once the page was up (1.0.4, lane BU: as Apple and Google's, lane AX)
    
    private static let somethingWentWrong = "Something went wrong"
    private static let changeUnconfirmed = "Couldn't confirm the change. If you saved a new phrase, use it to sign in."
    
    /// «Couldn't start…» is true only before the page opened; a session that fails after says what is known.
    @Test(arguments: [false, true])
    @MainActor
    func aFailureAfterThePageOpenedIsNotSaidAsCouldntStart(addsFirstPhrase: Bool) async throws {
        let interrupted = NewPhrasePresenter.outcome(after: .interrupted, returnGate: Self.makeGate())
        let failed = NewPhrasePresenter.outcome(after: .failed, returnGate: Self.makeGate())
        #expect(interrupted == .interrupted)
        #expect(failed == .failed)
        
        let service = AgentPlatformServiceMock()
        service.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: !addsFirstPhrase))
        let title = try #require(await Self.indicator(after: interrupted, addsFirstPhrase: addsFirstPhrase, service: service)?.title)
        #expect(title == (addsFirstPhrase ? Self.somethingWentWrong : Self.changeUnconfirmed))
        #expect(title != failed.indicator(addsFirstPhrase: addsFirstPhrase)?.title)
    }
    
    /// Before the page opened (Face ID passed, the ticket or the session refused) the words stay «Couldn't start…».
    @Test
    @MainActor
    func aFailureBeforeThePageOpenedStillSaysCouldntStart() async {
        let service = AgentPlatformServiceMock()
        service.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: true))
        
        let change = await Self.indicator(after: .failed, addsFirstPhrase: false, service: service)
        let add = await Self.indicator(after: .failed, addsFirstPhrase: true, service: service)
        
        #expect(change?.title == "Couldn't start changing the phrase. Try again.")
        #expect(add?.title == "Couldn't start adding the phrase. Try again.")
        #expect(service.fetchSignInMethodsCallsCount == 0, "a failure before the page reads nothing")
    }
    
    /// The page may have saved the first phrase before the session failed: the re-read that ends the flow then says so.
    @Test
    @MainActor
    func anInterruptedAddIsSaidAsAddedOnceTheReadShowsIt() async {
        let added = AgentPlatformServiceMock()
        added.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: true))
        let notAdded = AgentPlatformServiceMock()
        notAdded.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: false))
        let noAnswer = AgentPlatformServiceMock()
        noAnswer.fetchSignInMethodsReturnValue = .failure(.serverError(status: 503))
        
        let saidAdded = await Self.indicator(after: .interrupted, addsFirstPhrase: true, service: added)
        let saidNotAdded = await Self.indicator(after: .interrupted, addsFirstPhrase: true, service: notAdded)
        let saidNoAnswer = await Self.indicator(after: .interrupted, addsFirstPhrase: true, service: noAnswer)
        
        #expect(saidAdded?.title == "Sign-in phrase added")
        #expect(saidNotAdded?.title == Self.somethingWentWrong)
        #expect(saidNoAnswer?.title == Self.somethingWentWrong)
        #expect(added.fetchSignInMethodsCallsCount == 1)
    }
    
    /// Rounds 2–3: the screen's «no phrase yet» may be the cache's or hours old — a phrase added on another device reads
    /// the same as one this flow added — so only the server's «no phrase» as the flow began lets an interrupted add say
    /// «added»; a «before» that showed a phrase, or no answer, says something went wrong.
    @Test(arguments: [true, nil] as [Bool?])
    @MainActor
    func anInterruptedAddWithoutAFreshNoPhraseBeforeIsNeverSaidAsAdded(phraseBefore: Bool?) async {
        let (screen, screenService) = makeSecurityScreen(read: .success(Self.methods(phrase: true)))
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: true))
        
        let withScreen = await Self.indicator(after: .interrupted, addsFirstPhrase: true, phraseBefore: phraseBefore, screen: screen, service: own)
        let withoutScreen = await Self.indicator(after: .interrupted, addsFirstPhrase: true, phraseBefore: phraseBefore, service: own)
        
        #expect(withScreen?.title == Self.somethingWentWrong)
        #expect(withoutScreen?.title == Self.somethingWentWrong)
        #expect(own.fetchSignInMethodsCallsCount == 0, "no read is added just to confirm an unknown «before»")
        await Self.waitUntil { screenService.fetchSignInMethodsCallsCount == 2 }
        #expect(screenService.fetchSignInMethodsCallsCount == 2, "the screen still reloads")
    }
    
    // MARK: - The «before», read beside the ticket (round 3)
    
    /// The add flow reads the sign-in methods beside the ticket, and both land before the page opens; a change reads
    /// nothing more. Driven up to the page, which the stub closes at once, as the person would.
    nonisolated enum BeforeRead: CaseIterable {
        case noPhrase, phrase, noAnswer
    }
    
    @Test(arguments: BeforeRead.allCases)
    @MainActor
    func theAddFlowReadsTheBeforeBesideTheTicket(read: BeforeRead) async throws {
        let answer: Result<SignInMethods, AgentPlatformError> = switch read {
        case .noPhrase: .success(Self.methods(phrase: false))
        case .phrase: .success(Self.methods(phrase: true))
        case .noAnswer: .failure(.serverError(status: 503))
        }
        let (presenter, service) = try Self.makePresenter(addsFirstPhrase: true, read: answer)
        
        #expect(await presenter.start() == .cancelled)
        
        #expect(service.fetchSignInMethodsCallsCount == 1)
        #expect(service.createPhraseResetCallsCount == 1)
        #expect(presenter.phraseBefore == (read == .noAnswer ? nil : read == .phrase))
    }
    
    @Test
    @MainActor
    func theChangeFlowReadsNoBefore() async throws {
        let (presenter, service) = try Self.makePresenter(addsFirstPhrase: false, read: .success(Self.methods(phrase: true)))
        
        #expect(await presenter.start() == .cancelled)
        
        #expect(service.fetchSignInMethodsCallsCount == 0)
        #expect(presenter.phraseBefore == nil)
    }
    
    /// review, round 3: Security left open for hours on «no phrase yet», a phrase added on another device, then an add
    /// here that fails after its page opened. The read beside the ticket shows the phrase already there, so the re-read
    /// showing a phrase proves nothing and the flow says something went wrong.
    @Test
    @MainActor
    func aStaleNoPhraseOnTheScreenIsNotTakenAsTheBefore() async throws {
        let userSettings = UserSettings.mock()
        userSettings.account.signInMethods = Self.methods(phrase: false) // what the screen drew, hours ago
        let (presenter, service) = try Self.makePresenter(addsFirstPhrase: userSettings.account.signInMethods?.addsFirstPhrase == true,
                                                          read: .success(Self.methods(phrase: true)))
        
        _ = await presenter.start()
        let indicator = await Self.indicator(after: .interrupted, addsFirstPhrase: true, phraseBefore: presenter.phraseBefore, service: service)
        
        #expect(presenter.phraseBefore == true)
        #expect(indicator?.title == Self.somethingWentWrong)
    }
    
    @Test("The Security screen's read decides an interrupted add; one read of its own follows only a read with no answer")
    @MainActor
    func theSecurityScreensReadDecidesAnInterruptedAdd() async {
        let (screen, _) = makeSecurityScreen(read: .success(Self.methods(phrase: true)))
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: false))
        
        let indicator = await Self.indicator(after: .interrupted, addsFirstPhrase: true, screen: screen, service: own)
        #expect(indicator?.title == "Sign-in phrase added")
        #expect(own.fetchSignInMethodsCallsCount == 0)
        
        let (failingScreen, _) = makeSecurityScreen(read: .failure(.serverError(status: 503)))
        own.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: true))
        let afterOwnRead = await Self.indicator(after: .interrupted, addsFirstPhrase: true, screen: failingScreen, service: own)
        #expect(afterOwnRead?.title == "Sign-in phrase added")
        #expect(own.fetchSignInMethodsCallsCount == 1)
    }
    
    /// Round 2: the screen's read cancelled by another flow's answers nil; one read of the flow's own then decides.
    @Test
    @MainActor
    func aSupersededSecurityReadIsFollowedByOneOfItsOwn() async throws {
        let added = Self.methods(phrase: true)
        let (screen, service) = makeSecurityScreen(read: .success(added))
        let isHeld = OSAllocatedUnfairLock(initialState: true)
        service.fetchSignInMethodsClosure = {
            while isHeld.withLock({ $0 }) {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return .success(added)
        }
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(added)
        
        let indicator = Task { await Self.indicator(after: .interrupted, addsFirstPhrase: true, screen: screen, service: own) }
        // The screen's first read, then the flow's.
        for _ in 0..<200 where service.fetchSignInMethodsCallsCount < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = screen.signInFlowFinished() // another flow on the Security screen ended meanwhile
        isHeld.withLock { $0 = false }
        
        #expect(await indicator.value?.title == "Sign-in phrase added")
        #expect(own.fetchSignInMethodsCallsCount == 1)
    }
    
    /// A changed phrase looks the same to the read, so an interrupted change says it couldn't be confirmed and reads
    /// nothing (operator, 2026-12-07, «Чесний текст»).
    @Test
    @MainActor
    func anInterruptedChangeSaysItCouldntBeConfirmed() async {
        let service = AgentPlatformServiceMock()
        service.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: true))
        
        let indicator = await Self.indicator(after: .interrupted, addsFirstPhrase: false, service: service)
        
        #expect(indicator?.title == Self.changeUnconfirmed)
        #expect(indicator?.title == UntranslatedL10n.screenSettingsNewPhraseUnconfirmed)
        #expect(service.fetchSignInMethodsCallsCount == 0)
        #expect(NewPhrasePresenter.Outcome.interrupted.confirmed(by: Self.methods(phrase: true), addsFirstPhrase: false) == .interrupted)
    }
    
    @Test("The other outcomes say what they said before and read nothing", arguments: [false, true])
    @MainActor
    func theOtherOutcomesSayWhatTheySaidBefore(addsFirstPhrase: Bool) async {
        let service = AgentPlatformServiceMock()
        service.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: true))
        
        let changed = await Self.indicator(after: .changed, addsFirstPhrase: addsFirstPhrase, service: service)
        let cancelled = await Self.indicator(after: .cancelled, addsFirstPhrase: addsFirstPhrase, service: service)
        let passcode = await Self.indicator(after: .passcodeRequired, addsFirstPhrase: addsFirstPhrase, service: service)
        
        #expect(changed?.title == (addsFirstPhrase ? "Sign-in phrase added" : "Sign-in phrase changed"))
        #expect(cancelled == nil)
        #expect(passcode?.title == (addsFirstPhrase ? UntranslatedL10n.screenSettingsSignInPasscodeRequired : UntranslatedL10n.screenSettingsNewPhrasePasscodeRequired))
        #expect(service.fetchSignInMethodsCallsCount == 0)
    }
    
    /// Round 2: the Security screen reloads after every outcome — a sheet closed after the page saved still changed the
    /// account — now that the reload is called from the static.
    @Test(arguments: [NewPhrasePresenter.Outcome.changed, .cancelled])
    @MainActor
    func aChangedOrCancelledFlowReloadsTheSecurityScreen(outcome: NewPhrasePresenter.Outcome) async {
        let (screen, screenService) = makeSecurityScreen(read: .success(Self.methods(phrase: true)))
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: true))
        
        _ = await Self.indicator(after: outcome, addsFirstPhrase: false, screen: screen, service: own)
        await Self.waitUntil { screenService.fetchSignInMethodsCallsCount == 2 }
        
        #expect(screenService.fetchSignInMethodsCallsCount == 2, "the screen's first read, then the reload")
        #expect(own.fetchSignInMethodsCallsCount == 0)
    }
    
    // MARK: - The «before» never holds the page or the failure message (round 4, rule B)
    
    /// The read never answers by itself while the test runs (it stalls 30 s), and the bound is an hour: only the flow's
    /// own cancel ends it, and a flow that waited for it would run into the time limit.
    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func aTicketFailureWithTheReadOutSaysCouldntStartAtOnce() async throws {
        let readCancelled = OSAllocatedUnfairLock(initialState: false)
        let page = IdentityPageSessionStub()
        let (presenter, service) = try Self.makePresenter(addsFirstPhrase: true, read: .success(Self.methods(phrase: false)),
                                                          readStalls: true, ticketFails: true, beforeReadBound: .seconds(3600),
                                                          page: page, readCancelled: readCancelled)
        
        let outcome = await presenter.start()
        let indicator = await Self.indicator(after: outcome, addsFirstPhrase: true, phraseBefore: presenter.phraseBefore, service: service)
        await Self.waitUntil { readCancelled.withLock { $0 } }
        
        #expect(outcome == .failed)
        #expect(indicator?.title == "Couldn't start adding the phrase. Try again.")
        #expect(readCancelled.withLock { $0 }, "the read is cancelled with the flow, not waited out")
        #expect(page.openedURLs.isEmpty)
    }
    
    /// A bound of zero against a read that never answers by itself: the bound, not the read, decides when the page opens.
    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func aStalledBeforeReadPastTheBoundOpensThePageAndAnInterruptedAddSaysSomethingWentWrong() async throws {
        let readCancelled = OSAllocatedUnfairLock(initialState: false)
        let page = IdentityPageSessionStub(outcome: .interrupted)
        let (presenter, _) = try Self.makePresenter(addsFirstPhrase: true, read: .success(Self.methods(phrase: false)),
                                                    readStalls: true, beforeReadBound: .zero, page: page, readCancelled: readCancelled)
        
        let outcome = await presenter.start()
        await Self.waitUntil { readCancelled.withLock { $0 } }
        
        #expect(page.openedURLs.count == 1, "the page opened past the bound")
        #expect(outcome == .interrupted)
        #expect(presenter.phraseBefore == nil)
        #expect(readCancelled.withLock { $0 }, "the read was cancelled at the bound, not answered")
        
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: true))
        let indicator = await Self.indicator(after: outcome, addsFirstPhrase: true, phraseBefore: presenter.phraseBefore, service: own)
        #expect(indicator?.title == Self.somethingWentWrong)
    }
    
    // MARK: - A stopped flow never opens its page (round 5)
    
    /// review, round 5: the person switches account while the ticket is slow; account A's page must not open over B.
    @Test(arguments: [false, true])
    @MainActor
    func aFlowStoppedDuringASlowTicketNeverOpensItsPage(addsFirstPhrase: Bool) async throws {
        let ticketHeld = OSAllocatedUnfairLock(initialState: true)
        let page = IdentityPageSessionStub()
        let (presenter, service) = try Self.makePresenter(addsFirstPhrase: addsFirstPhrase, read: .success(Self.methods(phrase: false)),
                                                          ticketHeld: ticketHeld, page: page)
        
        let flow = Task { await presenter.start() }
        await Self.waitUntil { service.createPhraseResetCallsCount == 1 }
        flow.cancel()
        ticketHeld.withLock { $0 = false }
        
        #expect(await flow.value == .cancelled)
        #expect(service.createPhraseResetCallsCount == 1)
        #expect(page.openedURLs.isEmpty)
    }
    
    /// review, round 6: stopped during Face ID, the flow asks for no ticket (and reads nothing) for the old account.
    @Test(arguments: [false, true])
    @MainActor
    func aFlowStoppedDuringFaceIDRequestsNothing(addsFirstPhrase: Bool) async throws {
        let authHeld = OSAllocatedUnfairLock(initialState: true)
        let authStarted = OSAllocatedUnfairLock(initialState: false)
        let page = IdentityPageSessionStub()
        let (presenter, service) = try Self.makePresenter(addsFirstPhrase: addsFirstPhrase, read: .success(Self.methods(phrase: false)),
                                                          authHeld: authHeld, authStarted: authStarted, page: page)
        
        let flow = Task { await presenter.start() }
        await Self.waitUntil { authStarted.withLock { $0 } }
        flow.cancel()
        authHeld.withLock { $0 = false }
        
        #expect(await flow.value == .cancelled)
        #expect(service.createPhraseResetCallsCount == 0)
        #expect(service.fetchSignInMethodsCallsCount == 0)
        #expect(page.openedURLs.isEmpty)
    }
    
    /// review, round 6: a cancel while the scene isn't active yet ends the wait at once, as a cancel, not a failure.
    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func aCancelDuringTheScenesWaitEndsItAsACancel() async {
        let wait = Task {
            await IdentityPageSession.waitForActiveScene(activationState: { .foregroundInactive }, hasEnteredBackground: { false },
                                                         attempts: 100, interval: .seconds(1))
        }
        wait.cancel()
        
        #expect(await wait.value == .cancelled)
    }
    
    /// review, round 6: the page answered, then the flow's cancel came: the answer stands and nothing is closed.
    @Test
    @MainActor
    func aCancelAfterThePageAnsweredKeepsTheAnswer() async throws {
        let web = IdentityWebSessionStub()
        let returnURL = URL(string: "spiral://phrase-changed?result=changed")
        let session = IdentityPageSession(presentationAnchor: UIWindow(), logName: "Test", prefersEphemeralSession: true) { _, completion in
            web.onStart = {
                completion(returnURL, nil)
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return web
        }
        let url = try #require(URL(string: "https://id.spiral.md/phrase/reset?ticket=t"))
        
        let flow = Task { await session.runWebSession(url: url) }
        let outcome = await flow.value
        try await Task.sleep(for: .milliseconds(100)) // the cancel's own step, queued on the main actor, has run
        
        #expect(flow.isCancelled)
        #expect(outcome == .returned(returnURL))
        #expect(web.cancelCallsCount == 0)
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account): only the Apple / Google link page says it was opened by the app; the rotate
    // page is ephemeral and needs no such claim.
    @Test
    @MainActor
    func theRotatePageLoadsWithoutTheLinkHeader() throws {
        let presenter = NewPhrasePresenter(agentPlatformService: AgentPlatformServiceMock(), presentationAnchor: UIWindow())
        let page = try #require(presenter.pageSession as? IdentityPageSession)
        let url = try #require(URL(string: "https://id.spiral.md/rotate?ticket=t"))
        let web = try #require(page.makeAuthenticationSession(url: url) { _, _ in } as? ASWebAuthenticationSession)
        
        #expect(web.additionalHeaderFields == nil)
        #expect(web.prefersEphemeralWebBrowserSession)
    }
    
    @Test
    @MainActor
    func aRunningFlowOpensItsPage() async throws {
        let page = IdentityPageSessionStub(outcome: .interrupted)
        let (presenter, _) = try Self.makePresenter(addsFirstPhrase: false, read: .success(Self.methods(phrase: true)), page: page)
        
        #expect(await presenter.start() == .interrupted)
        #expect(page.openedURLs.map(\.absoluteString) == ["https://id.spiral.md/phrase/reset?ticket=t"])
    }
    
    /// review, round 5: a switch that needs no tap (a call answered for another account, a forced sign-out) cancels the
    /// flow while its page is up; the page closes rather than staying over what follows.
    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func aFlowStoppedWhileItsPageIsUpClosesThePage() async throws {
        let web = IdentityWebSessionStub()
        let session = IdentityPageSession(presentationAnchor: UIWindow(), logName: "Test", prefersEphemeralSession: true) { _, _ in web }
        let url = try #require(URL(string: "https://id.spiral.md/phrase/reset?ticket=t"))
        
        let flow = Task { await session.runWebSession(url: url) }
        await Self.waitUntil { web.startCallsCount == 1 }
        flow.cancel()
        
        #expect(await flow.value == .cancelled)
        #expect(web.cancelCallsCount == 1)
    }
    
    @Test
    @MainActor
    func aPageThatReturnsIsNotClosed() async throws {
        let web = IdentityWebSessionStub()
        let session = IdentityPageSession(presentationAnchor: UIWindow(), logName: "Test", prefersEphemeralSession: true) { _, completion in
            web.onStart = { completion(URL(string: "spiral://phrase-changed?result=changed"), nil) }
            return web
        }
        let url = try #require(URL(string: "https://id.spiral.md/phrase/reset?ticket=t"))
        
        #expect(await session.runWebSession(url: url) == .returned(URL(string: "spiral://phrase-changed?result=changed")))
        #expect(web.cancelCallsCount == 0)
    }
    
    // MARK: - Said only while its Settings flow runs (round 4, rule A)
    
    @Test
    @MainActor
    func theSettingsFlowStoppingCancelsTheTaskAndItsWords() async {
        let (coordinator, indicators) = Self.makeSettingsFlow()
        let gate = OSAllocatedUnfairLock(initialState: true)
        let sawCancel = OSAllocatedUnfairLock(initialState: false)
        let task = coordinator.runSignInFlow(account: coordinator.signInFlowAccount) {
            await Self.held(by: gate)
            sawCancel.withLock { $0 = Task.isCancelled }
            return UserIndicator(title: "Sign-in phrase added")
        }
        
        coordinator.stop()
        gate.withLock { $0 = false }
        await task.value
        
        #expect(sawCancel.withLock { $0 })
        #expect(coordinator.signInFlowTasks.isEmpty)
        #expect(indicators.submitIndicatorDelayCallsCount == 0)
    }
    
    /// A Settings flow that goes away (the Mac's Settings window closed) takes its flows' words with it.
    @Test
    @MainActor
    func theSettingsFlowGoingAwayCancelsTheTaskAndItsWords() async {
        let indicators: UserIndicatorControllerMock
        let task: Task<Void, Never>
        weak var gone: SettingsFlowCoordinator?
        let gate = OSAllocatedUnfairLock(initialState: true)
        let sawCancel = OSAllocatedUnfairLock(initialState: false)
        do {
            let (coordinator, madeIndicators) = Self.makeSettingsFlow()
            indicators = madeIndicators
            gone = coordinator
            task = coordinator.runSignInFlow(account: coordinator.signInFlowAccount) {
                await Self.held(by: gate)
                sawCancel.withLock { $0 = Task.isCancelled }
                return UserIndicator(title: "Sign-in phrase added")
            }
        }
        
        gate.withLock { $0 = false }
        await task.value
        
        #expect(gone == nil, "the Settings flow went away")
        #expect(sawCancel.withLock { $0 })
        #expect(indicators.submitIndicatorDelayCallsCount == 0)
    }
    
    /// review, round 5: adding Apple, its re-read slow, then Add phrase: both flows' words are said; a stop silences both.
    @Test(arguments: [false, true])
    @MainActor
    func aSecondFlowLeavesTheFirstsWords(stops: Bool) async {
        let (coordinator, indicators) = Self.makeSettingsFlow()
        let firstHeld = OSAllocatedUnfairLock(initialState: true)
        let secondHeld = OSAllocatedUnfairLock(initialState: true)
        let account = coordinator.signInFlowAccount
        let first = coordinator.runSignInFlow(account: account) {
            await Self.held(by: firstHeld)
            return UserIndicator(title: "Sign in with Apple added")
        }
        let second = coordinator.runSignInFlow(account: account) {
            await Self.held(by: secondHeld)
            return UserIndicator(title: "Sign-in phrase added")
        }
        #expect(coordinator.signInFlowTasks.count == 2)
        
        if stops {
            coordinator.stop()
        }
        secondHeld.withLock { $0 = false }
        await second.value
        firstHeld.withLock { $0 = false }
        await first.value
        
        let said = indicators.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(said == (stops ? [] : ["Sign-in phrase added", "Sign in with Apple added"]))
        #expect(coordinator.signInFlowTasks.isEmpty)
    }
    
    /// review, round 4: an interrupted add, the flow's own read out, and the person taps Add account (its Settings flow
    /// stops) — «Sign-in phrase added» must not land over the sign-in screen.
    @Test
    @MainActor
    func addAccountDuringTheOwnReadSaysNothing() async {
        let (coordinator, indicators) = Self.makeSettingsFlow()
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsClosure = {
            await MainActor.run { coordinator.stop() } // Add account: the account's flow stops
            return .success(Self.methods(phrase: true))
        }
        let account = coordinator.signInFlowAccount
        let task = coordinator.runSignInFlow(account: account) {
            await SettingsFlowCoordinator.newPhraseIndicator(after: .interrupted, addsFirstPhrase: true, phraseBefore: false,
                                                             securityScreen: nil, account: account, agentPlatformService: own)
        }
        await task.value
        
        #expect(own.fetchSignInMethodsCallsCount == 1)
        #expect(indicators.submitIndicatorDelayCallsCount == 0)
    }
    
    @Test
    @MainActor
    func aRunningSettingsFlowSaysItsWords() async {
        let (coordinator, indicators) = Self.makeSettingsFlow()
        await coordinator.runSignInFlow(account: coordinator.signInFlowAccount) { UserIndicator(title: "Sign-in phrase added") }.value
        
        #expect(indicators.submitIndicatorDelayReceivedArguments?.indicator.title == "Sign-in phrase added")
        #expect(coordinator.signInFlowTasks.isEmpty)
    }
    
    // MARK: - After sign-out (round 2)
    
    /// The Security screen's read answers nil once the account was reset; the flow then reads nothing with the old
    /// account's service and says nothing, over the sign-in screen or another account.
    @Test
    @MainActor
    func anAccountSignedOutDuringTheScreensReadSaysNothingAndReadsNothingMore() async {
        let userSettings = UserSettings.mock()
        let (screen, screenService) = makeSecurityScreen(read: .success(Self.methods(phrase: false)), userSettings: userSettings)
        // Signed out while a read was out: the flow's read answers nil, as on a real sign-out.
        screenService.fetchSignInMethodsClosure = {
            await MainActor.run { userSettings.account.reset() }
            return .success(Self.methods(phrase: false))
        }
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: false))
        
        let indicator = await Self.indicator(after: .interrupted, addsFirstPhrase: true, screen: screen,
                                             account: Self.account(userSettings.account), service: own)
        
        #expect(userSettings.account.isReset)
        #expect(indicator == nil)
        #expect(own.fetchSignInMethodsCallsCount == 0)
    }
    
    @Test(arguments: [NewPhrasePresenter.Outcome.changed, .cancelled, .passcodeRequired, .failed, .interrupted])
    @MainActor
    func anAccountSignedOutBeforeTheFlowEndedSaysNothing(outcome: NewPhrasePresenter.Outcome) async {
        let userSettings = UserSettings.mock()
        userSettings.account.reset()
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: true))
        
        for addsFirstPhrase in [false, true] {
            let indicator = await Self.indicator(after: outcome, addsFirstPhrase: addsFirstPhrase, account: Self.account(userSettings.account), service: own)
            #expect(indicator == nil)
        }
        #expect(own.fetchSignInMethodsCallsCount == 0)
    }
    
    /// Round 3: the flow's own read is the last one; an account signed out or switched away from while it was out
    /// still hears nothing.
    @Test(arguments: [false, true])
    @MainActor
    func anAccountGoneDuringTheOwnReadSaysNothing(bySwitch: Bool) async {
        let userSettings = UserSettings.mock()
        let shown = OSAllocatedUnfairLock(initialState: true)
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsClosure = {
            if bySwitch {
                shown.withLock { $0 = false }
            } else {
                await MainActor.run { userSettings.account.reset() }
            }
            return .success(Self.methods(phrase: true))
        }
        
        let indicator = await Self.indicator(after: .interrupted, addsFirstPhrase: true,
                                             account: Self.account(userSettings.account) { shown.withLock { $0 } }, service: own)
        
        #expect(own.fetchSignInMethodsCallsCount == 1)
        #expect(indicator == nil, "not «Sign-in phrase added» over the sign-in screen or the other account")
    }
    
    /// Round 3: a switch to another account while the screen's read is out (`selectAccount`) resets nothing, but the
    /// app-wide indicator would land over that account; the flow says nothing and reads nothing more. Round 4: the
    /// screen's read brings no answer, so without the check the flow's own read would run and say «added».
    @Test
    @MainActor
    func anAccountSwitchDuringTheScreensReadSaysNothingAndReadsNothingMore() async {
        let shown = OSAllocatedUnfairLock(initialState: true)
        let (screen, screenService) = makeSecurityScreen(read: .failure(.serverError(status: 503)))
        screenService.fetchSignInMethodsClosure = {
            shown.withLock { $0 = false } // the person switched to account B
            return .failure(.serverError(status: 503))
        }
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(Self.methods(phrase: true))
        
        let account = Self.account { shown.withLock { $0 } }
        let indicator = await Self.indicator(after: .interrupted, addsFirstPhrase: true, screen: screen, account: account, service: own)
        
        #expect(!account.accountSettings.isReset)
        #expect(indicator == nil)
        #expect(own.fetchSignInMethodsCallsCount == 0)
    }
    
    // MARK: - Helpers
    
    /// The flow's account: signed in and on screen unless the test says otherwise.
    @MainActor
    private static func account(_ accountSettings: AccountSettings = UserSettings.mock().account,
                                isShown: @escaping () -> Bool = { true }) -> SettingsFlowCoordinator.SignInFlowAccount {
        .init(accountSettings: accountSettings, isShown: isShown)
    }
    
    /// The flow's words; by default the server said «no phrase» as the flow began, and the account stays on screen.
    @MainActor
    private static func indicator(after outcome: NewPhrasePresenter.Outcome,
                                  addsFirstPhrase: Bool,
                                  phraseBefore: Bool? = false,
                                  screen: SecuritySettingsScreenCoordinator? = nil,
                                  account: SettingsFlowCoordinator.SignInFlowAccount? = nil,
                                  service: AgentPlatformServiceMock) async -> UserIndicator? {
        await SettingsFlowCoordinator.newPhraseIndicator(after: outcome, addsFirstPhrase: addsFirstPhrase, phraseBefore: phraseBefore,
                                                         securityScreen: screen, account: account ?? Self.account(), agentPlatformService: service)
    }
    
    /// A presenter whose Face ID passes (once `authHeld` lets it; `authStarted` says it began), whose ticket request waits for the «before» read to start (and while
    /// `ticketHeld` says so), and whose page is `page` (by default a stub the person closes). A stalled read answers
    /// only once cancelled (`readCancelled` says so), or after 30 s.
    @MainActor
    private static func makePresenter(addsFirstPhrase: Bool,
                                      read: Result<SignInMethods, AgentPlatformError>,
                                      readStalls: Bool = false,
                                      ticketFails: Bool = false,
                                      ticketHeld: OSAllocatedUnfairLock<Bool>? = nil,
                                      authHeld: OSAllocatedUnfairLock<Bool>? = nil,
                                      authStarted: OSAllocatedUnfairLock<Bool>? = nil,
                                      beforeReadBound: Duration = .seconds(2),
                                      page: IdentityPageSessionStub = IdentityPageSessionStub(),
                                      readCancelled: OSAllocatedUnfairLock<Bool>? = nil) throws -> (NewPhrasePresenter, AgentPlatformServiceMock) {
        let service = AgentPlatformServiceMock()
        service.fetchSignInMethodsReturnValue = read
        if readStalls {
            service.fetchSignInMethodsClosure = {
                for _ in 0..<3000 where !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                readCancelled?.withLock { $0 = Task.isCancelled }
                return read
            }
        }
        let ticketURL = try #require(URL(string: "https://id.spiral.md/phrase/reset?ticket=t"))
        service.createPhraseResetClosure = {
            // Beside, not after: the read is already out while the ticket is requested.
            for _ in 0..<200 where addsFirstPhrase {
                guard await MainActor.run(body: { service.fetchSignInMethodsCallsCount == 0 }) else { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            if let ticketHeld {
                await held(by: ticketHeld)
            }
            if ticketFails {
                return .failure(.serverError(status: 503))
            }
            return .success(IdentityPageLink(url: ticketURL, returnNonce: nonce))
        }
        let authenticator = DeviceOwnerAuthenticatorMock()
        authenticator.authenticateReasonClosure = { _ in
            authStarted?.withLock { $0 = true }
            if let authHeld {
                await held(by: authHeld)
            }
            return .authenticated
        }
        let presenter = NewPhrasePresenter(agentPlatformService: service, presentationAnchor: UIWindow(),
                                           addsFirstPhrase: addsFirstPhrase, authenticator: authenticator,
                                           beforeReadBound: beforeReadBound, pageSession: page)
        return (presenter, service)
    }
    
    /// Returns once `gate` opens, whatever happens to the task meanwhile (a slow request isn't cut short by a cancel).
    private static func held(by gate: OSAllocatedUnfairLock<Bool>) async {
        while gate.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
    
    /// A Settings flow for `@me:spiral.md`, the account on screen.
    @MainActor
    static func makeSettingsFlow(phoneLinkReturned: @escaping @MainActor (PhoneLinkReturn) -> Void = { _ in }) -> (SettingsFlowCoordinator, UserIndicatorControllerMock) {
        let userSession = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: "@me:spiral.md"))))
        userSession.userSettings = .mock(userID: "@me:spiral.md")
        let indicators = UserIndicatorControllerMock()
        var flowParameters = CommonFlowParameters(userSession: userSession,
                                                  availableSessionsPublisher: .init([.init(userSession: userSession)]),
                                                  bugReportService: BugReportServiceMock(.init()),
                                                  callKitService: CallKitServiceMock(.init()),
                                                  timelineControllerFactory: TimelineControllerFactoryMock(.init()),
                                                  emojiProvider: EmojiProvider(userSettings: userSession.userSettings),
                                                  linkMetadataProvider: LinkMetadataProvider(userSession: userSession),
                                                  appMediator: AppMediatorMock(.init()),
                                                  analytics: AnalyticsServiceMock(.init()),
                                                  userIndicatorController: indicators,
                                                  stateMachineFactory: StateMachineFactory()) { _ in }
        flowParameters.phoneLinkReturned = phoneLinkReturned
        let coordinator = SettingsFlowCoordinator(appLockService: AppLockServiceMock(),
                                                  isInSecondaryWindow: false,
                                                  navigationStackCoordinator: NavigationStackCoordinator(),
                                                  flowParameters: flowParameters)
        return (coordinator, indicators)
    }
    
    /// Polls `condition` until it holds; the bound is only a generous upper one, for a loaded machine.
    private static func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
    
    private static func methods(phrase: Bool) -> SignInMethods {
        SignInMethods(phrase: phrase, apple: !phrase, appleAvailable: true, google: false, googleAvailable: true)
    }
    
    @MainActor
    private func makeSecurityScreen(read: Result<SignInMethods, AgentPlatformError>,
                                    userSettings: UserSettings = .mock()) -> (SecuritySettingsScreenCoordinator, AgentPlatformServiceMock) {
        let service = AgentPlatformServiceMock()
        service.fetchSignInMethodsReturnValue = read
        let userSession = UserSessionMock(.init())
        userSession.sessionSecurityStatePublisher = CurrentValueSubject(.init(verificationState: .verified, recoveryState: .enabled)).asCurrentValuePublisher()
        userSession.userSettings = userSettings
        userSession.agentPlatformService = service
        return (SecuritySettingsScreenCoordinator(parameters: .init(userSession: userSession, appSettings: .volatile())), service)
    }
    
    /// The flow's own gate, so a wrong host or nonce at the call site fails these tests.
    private static func makeGate() -> IdentityPageReturnGate {
        NewPhrasePresenter.returnGate(for: IdentityPageLink(url: URL(filePath: "/"), returnNonce: nonce))
    }
}

/// Hands out the scene's states in order, then keeps the last.
private final class SceneStates {
    private var states: [UIScene.ActivationState]
    
    init(_ states: [UIScene.ActivationState]) {
        self.states = states
    }
    
    func next() -> UIScene.ActivationState? {
        states.count > 1 ? states.removeFirst() : states.first
    }
}

// AGENT-PLATFORM (1.0.4, lane BU round 5): the identity page, without a web session or a window.
/// A page that records what it was asked to open and ends as `outcome` at once.
@MainActor
final class IdentityPageSessionStub: IdentityPageOpening {
    private let outcome: IdentityPageSession.Outcome
    private(set) var openedURLs: [URL] = []
    
    init(outcome: IdentityPageSession.Outcome = .cancelled) {
        self.outcome = outcome
    }
    
    func watchForBackground() { }
    
    func stopWatchingForBackground() { }
    
    func open(_ url: URL) async -> IdentityPageSession.Outcome {
        openedURLs.append(url)
        return outcome
    }
}

/// A web session that starts, runs `onStart`, and counts its cancels; it never ends by itself.
@MainActor
final class IdentityWebSessionStub: IdentityWebSession {
    var canStart = true
    var onStart: (() -> Void)?
    private(set) var startCallsCount = 0
    private(set) var cancelCallsCount = 0
    
    func start() -> Bool {
        startCallsCount += 1
        onStart?()
        return true
    }
    
    func cancel() {
        cancelCallsCount += 1
    }
}
