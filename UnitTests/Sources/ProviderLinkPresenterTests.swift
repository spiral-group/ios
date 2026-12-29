//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.3): how the identity page's return from adding Sign in with Apple is read; 1.0.4 (G7): and Google.
//

import AuthenticationServices
import Combine
import os
@testable import Spiral
import SwiftUI
import Testing

struct ProviderLinkPresenterTests {
    // AGENT-PLATFORM (1.0.4, lane AR): the page's return counts only with the open flow's `return_nonce`, once.
    private static let nonce = "cP97daPCnq0HZEi2ySRolxdZD8zCgAYbphzHcjmPiE0"
    
    @Test
    func aLinkedAppleIDIsReportedAsLinkedOnce() {
        let gate = Self.makeGate()
        let linked = URL(string: "spiral://apple-linked?result=linked&nonce=\(Self.nonce)")
        
        #expect(ProviderLinkPresenter.outcome(for: linked, returnGate: gate) == .linked)
        #expect(ProviderLinkPresenter.outcome(for: linked, returnGate: gate) == .cancelled, "The nonce is single use.")
    }
    
    @Test
    func anAppleIDOnAnotherAccountIsTaken() {
        #expect(ProviderLinkPresenter.outcome(for: URL(string: "spiral://apple-linked?result=taken&nonce=\(Self.nonce)"), returnGate: Self.makeGate()) == .taken)
    }
    
    @Test(arguments: ["spiral://apple-linked?result=linked",
                      "spiral://apple-linked?result=taken",
                      "spiral://apple-linked?result=linked&nonce=",
                      "spiral://apple-linked?result=linked&nonce=2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80",
                      "spiral://phrase-changed?result=linked&nonce=cP97daPCnq0HZEi2ySRolxdZD8zCgAYbphzHcjmPiE0",
                      "https://apple-linked?result=linked&nonce=cP97daPCnq0HZEi2ySRolxdZD8zCgAYbphzHcjmPiE0"])
    func aReturnWithoutTheFlowsNonceChangesNothingAndLeavesTheFlowOpen(url: String) {
        let gate = Self.makeGate()
        
        #expect(ProviderLinkPresenter.outcome(for: URL(string: url), returnGate: gate) == .cancelled)
        #expect(gate.isOpen, "Another link doesn't use up the flow's nonce.")
        #expect(ProviderLinkPresenter.outcome(for: URL(string: "spiral://apple-linked?result=linked&nonce=\(Self.nonce)"), returnGate: gate) == .linked)
    }
    
    @Test
    func aCancelWithTheFlowsNonceEndsTheFlowQuietly() {
        let gate = Self.makeGate()
        
        #expect(ProviderLinkPresenter.outcome(for: URL(string: "spiral://apple-linked?result=cancelled&nonce=\(Self.nonce)"), returnGate: gate) == .cancelled)
        #expect(!gate.isOpen)
        #expect(ProviderLinkPresenter.Outcome.cancelled.indicator(for: .apple) == nil)
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account iOS-5, row 16): the identity page returns `taken` when the Apple ID signs in
    // to another Spiral account (identity-login `finishLink`); Settings says so in those words, not as a failure.
    @Test("An Apple ID of another Spiral account is said as such, not as a failure")
    @MainActor
    func aTakenAppleIDIsSaid() throws {
        let indicator = try #require(ProviderLinkPresenter.Outcome.taken.indicator(for: .apple))
        #expect(indicator.title == "This Apple ID is already linked to another Spiral account.")
        #expect(indicator.title != ProviderLinkPresenter.Outcome.failed.indicator(for: .apple)?.title)
    }
    
    @Test("A cancelled link says nothing; the other outcomes say what happened")
    @MainActor
    func eachOutcomeSaysWhatHappened() {
        #expect(ProviderLinkPresenter.Outcome.cancelled.indicator(for: .apple) == nil)
        #expect(ProviderLinkPresenter.Outcome.unconfirmed.indicator(for: .apple) == nil)
        #expect(ProviderLinkPresenter.Outcome.linked.indicator(for: .apple)?.title == "Sign in with Apple added")
        #expect(ProviderLinkPresenter.Outcome.passcodeRequired.indicator(for: .apple) != nil)
        #expect(ProviderLinkPresenter.Outcome.failed.indicator(for: .apple)?.title == "Couldn't start adding Sign in with Apple. Try again.")
    }
    
    // MARK: - A failure once the page was up (1.0.4 hardening, G7)
    
    /// «Couldn't start…» is true only before the page opened; a session that fails after says something went wrong.
    @Test(arguments: [SignInProvider.apple, .google])
    @MainActor
    func aFailureAfterThePageOpenedIsNotSaidAsCouldntStart(provider: SignInProvider) throws {
        let interrupted = ProviderLinkPresenter.outcome(after: .interrupted, returnGate: Self.makeGate(provider))
        let failed = ProviderLinkPresenter.outcome(after: .failed, returnGate: Self.makeGate(provider))
        
        #expect(interrupted == .interrupted)
        #expect(failed == .failed)
        let title = try #require(interrupted.confirmed(by: Self.methods(linking: nil), for: provider).indicator(for: provider)?.title)
        #expect(title == "Something went wrong")
        #expect(title != failed.indicator(for: provider)?.title)
        #expect(interrupted.confirmed(by: nil, for: provider) == .interrupted)
    }
    
    /// The page may have linked the provider before the session failed: the re-read that ends the flow then says so.
    @Test(arguments: [SignInProvider.apple, .google])
    @MainActor
    func aFailureAfterThePageOpenedIsSaidAsAddedOnceTheReadShowsIt(provider: SignInProvider) async {
        let linked = AgentPlatformServiceMock()
        linked.fetchSignInMethodsReturnValue = .success(Self.methods(linking: provider))
        let notLinked = AgentPlatformServiceMock()
        notLinked.fetchSignInMethodsReturnValue = .success(Self.methods(linking: nil))
        
        let added = await SettingsFlowCoordinator.providerLinkIndicator(after: .interrupted, provider: provider, securityScreen: nil, account: Self.account(), agentPlatformService: linked)
        let notAdded = await SettingsFlowCoordinator.providerLinkIndicator(after: .interrupted, provider: provider, securityScreen: nil, account: Self.account(), agentPlatformService: notLinked)
        
        #expect(added?.title == Self.addedTitle(provider))
        #expect(notAdded?.title == "Something went wrong")
    }
    
    @Test
    func aSessionErrorIsACancelOrAFailureBeforeOrAfterThePageOpened() {
        let cancel = ASWebAuthenticationSessionError(.canceledLogin)
        let other = ASWebAuthenticationSessionError(.presentationContextInvalid)
        
        #expect(IdentityPageSession.outcome(forSessionError: cancel, pageOpened: false) == .cancelled)
        #expect(IdentityPageSession.outcome(forSessionError: cancel, pageOpened: true) == .cancelled)
        #expect(IdentityPageSession.outcome(forSessionError: other, pageOpened: false) == .failed)
        #expect(IdentityPageSession.outcome(forSessionError: other, pageOpened: true) == .interrupted)
        #expect(IdentityPageSession.outcome(forSessionError: URLError(.networkConnectionLost), pageOpened: true) == .interrupted)
        
        // iOS's own refusal has the cancel's code: said as a cancel, the button would seem to do nothing.
        let refusal = ASWebAuthenticationSessionError(.canceledLogin, userInfo: [NSLocalizedFailureReasonErrorKey: "Not associated with the domain"])
        #expect(IdentityPageSession.outcome(forSessionError: refusal, pageOpened: false) == .failed)
        #expect(IdentityPageSession.outcome(forSessionError: refusal, pageOpened: true) == .interrupted)
    }
    
    // MARK: - The deep-link entry (1.0.4 hardening, lane AR)
    
    /// The flow's return link opened from outside the web session — by another app, or a page in Safari — reaches the
    /// app's deep-link entry while the flow is open, nonce and all. `AppCoordinator.handleDeepLink` hands an unparsed
    /// link back (its parser takes no route for it) and `Application` drops its own scheme, so it never reaches the
    /// flow, which stays open; the web session's callback then acts, once.
    @Test(arguments: [SignInProvider.apple, .google])
    @MainActor
    func aReturnLinkByOpenURLWhileTheFlowIsOpenChangesNothing(provider: SignInProvider) throws {
        let link = try AgentPlatformService.identityPageLink("https://id.spiral.md/link?ticket=t", returnNonce: Self.nonce, identityHost: "id.spiral.md").get()
        let returnGate = ProviderLinkPresenter.returnGate(for: link, provider: provider)
        let returnLink = try #require(URL(string: "spiral://\(provider.returnHost)?result=linked&nonce=\(Self.nonce)"))
        
        #expect(AppRouteURLParser(appSettings: .volatile()).route(from: returnLink) == nil)
        #expect(Application.isOwnScheme(returnLink))
        #expect(returnGate.isOpen)
        
        #expect(ProviderLinkPresenter.outcome(after: .returned(returnLink), returnGate: returnGate) == .linked)
        #expect(ProviderLinkPresenter.outcome(after: .returned(returnLink), returnGate: returnGate) == .cancelled, "Once.")
    }
    
    /// The web session never sees anything but an `https` page: `ASWebAuthenticationSession`
    /// raises an exception on another scheme.
    @Test
    func onlyAnHttpsPageOpens() throws {
        #expect(try IdentityPageSession.canOpen(#require(URL(string: "https://id.spiral.md/link/apple?ticket=t"))))
        #expect(try !IdentityPageSession.canOpen(#require(URL(string: "http://id.spiral.md/link/apple"))))
        #expect(try !IdentityPageSession.canOpen(#require(URL(string: "spiral://apple-linked?result=linked"))))
        #expect(try !IdentityPageSession.canOpen(#require(URL(string: "https:///no-host"))))
    }
    
    /// A sealed ticket that no longer opens returns `cancelled` without a nonce: ignored, so the flow ends as a plain cancel.
    @Test
    func everythingElseIsACancel() {
        #expect(ProviderLinkPresenter.outcome(for: URL(string: "spiral://apple-linked?result=cancelled"), returnGate: Self.makeGate()) == .cancelled)
        #expect(ProviderLinkPresenter.outcome(for: URL(string: "spiral://apple-linked?result=unlinked&nonce=\(Self.nonce)"), returnGate: Self.makeGate()) == .cancelled)
        #expect(ProviderLinkPresenter.outcome(for: URL(string: "spiral://apple-linked?nonce=\(Self.nonce)"), returnGate: Self.makeGate()) == .cancelled)
        #expect(ProviderLinkPresenter.outcome(for: nil, returnGate: Self.makeGate()) == .cancelled)
    }
    
    // AGENT-PLATFORM (1.0.4, lane AN): the return URL is only a claim; «added» and «taken» wait for the re-read of the
    // sign-in methods that ends the flow (`RELEASE-1.0.3.md`, «Two sign-in texts say something untrue», the check).
    @Test("A return that says linked while the re-read shows no Apple says nothing")
    @MainActor
    func aLinkedReturnWithoutALinkedMethodSaysNothing() {
        let claimed = ProviderLinkPresenter.outcome(for: URL(string: "spiral://apple-linked?result=linked&nonce=\(Self.nonce)"), returnGate: Self.makeGate())
        
        let outcome = claimed.confirmed(by: SignInMethods(phrase: true, apple: false, appleAvailable: true), for: .apple)
        
        #expect(outcome == .unconfirmed)
        #expect(outcome.indicator(for: .apple) == nil)
    }
    
    @Test("A return that says linked is said once the re-read shows Apple linked")
    @MainActor
    func aLinkedReturnIsSaidOnceTheReadShowsIt() {
        let outcome = ProviderLinkPresenter.Outcome.linked.confirmed(by: SignInMethods(phrase: true, apple: true, appleAvailable: true), for: .apple)
        
        #expect(outcome == .linked)
        #expect(outcome.indicator(for: .apple)?.title == "Sign in with Apple added")
    }
    
    @Test("A failed or unknown re-read is not a confirmation: nothing is said")
    func aFailedOrUnknownReadSaysNothing() {
        #expect(ProviderLinkPresenter.Outcome.linked.confirmed(by: nil, for: .apple) == .unconfirmed)
        #expect(ProviderLinkPresenter.Outcome.linked.confirmed(by: .unknown, for: .apple) == .unconfirmed)
        #expect(ProviderLinkPresenter.Outcome.taken.confirmed(by: nil, for: .apple) == .unconfirmed)
        #expect(ProviderLinkPresenter.Outcome.taken.confirmed(by: .unknown, for: .apple) == .unconfirmed)
    }
    
    @Test("A return that says taken is said only while the re-read shows Apple not linked")
    func aTakenReturnWaitsForTheRead() {
        #expect(ProviderLinkPresenter.Outcome.taken.confirmed(by: SignInMethods(phrase: true, apple: false, appleAvailable: true), for: .apple) == .taken)
        #expect(ProviderLinkPresenter.Outcome.taken.confirmed(by: SignInMethods(phrase: true, apple: true, appleAvailable: true), for: .apple) == .unconfirmed)
    }
    
    @Test("The read never turns another outcome into linked")
    func otherOutcomesStayAsTheyAre() {
        let linked = SignInMethods(phrase: true, apple: true, appleAvailable: true)
        for outcome: ProviderLinkPresenter.Outcome in [.cancelled, .passcodeRequired, .failed] {
            #expect(outcome.confirmed(by: linked, for: .apple) == outcome)
        }
    }
    
    // MARK: - Settings' words after the flow
    
    @Test("A linked return whose re-read on the Security screen lacks Apple shows no «added»")
    @MainActor
    func theSecurityScreensReadWithoutAppleShowsNoAdded() async {
        let (screen, service) = makeSecurityScreen(read: .success(SignInMethods(phrase: true, apple: false, appleAvailable: true)))
        
        let indicator = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: .apple, securityScreen: screen, account: Self.account(), agentPlatformService: service)
        
        #expect(indicator == nil)
    }
    
    @Test("A linked return whose re-read on the Security screen shows Apple linked shows «added»")
    @MainActor
    func theSecurityScreensReadWithAppleShowsAdded() async {
        let (screen, service) = makeSecurityScreen(read: .success(SignInMethods(phrase: true, apple: true, appleAvailable: true)))
        
        let indicator = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: .apple, securityScreen: screen, account: Self.account(), agentPlatformService: service)
        
        #expect(indicator?.title == "Sign in with Apple added")
    }
    
    @Test("With the Security screen gone, the coordinator's own read decides")
    @MainActor
    func withoutTheSecurityScreenTheCoordinatorsReadDecides() async {
        let linked = AgentPlatformServiceMock()
        linked.fetchSignInMethodsReturnValue = .success(SignInMethods(phrase: true, apple: true, appleAvailable: true))
        let notLinked = AgentPlatformServiceMock()
        notLinked.fetchSignInMethodsReturnValue = .success(SignInMethods(phrase: true, apple: false, appleAvailable: true))
        
        let added = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: .apple, securityScreen: nil, account: Self.account(), agentPlatformService: linked)
        let notAdded = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: .apple, securityScreen: nil, account: Self.account(), agentPlatformService: notLinked)
        let cancelled = await SettingsFlowCoordinator.providerLinkIndicator(after: .cancelled, provider: .apple, securityScreen: nil, account: Self.account(), agentPlatformService: linked)
        
        #expect(added?.title == "Sign in with Apple added")
        #expect(notAdded == nil)
        #expect(cancelled == nil)
        #expect(linked.fetchSignInMethodsCallsCount == 1) // a cancel reads nothing
    }
    
    // AGENT-PLATFORM (1.0.4 hardening, lane AQ): a slow network used to swallow a true «added». The screen's reads and
    // the coordinator's own are told apart by two services; with G7 the same holds for Google.
    @Test("A Security read that fails is followed by one read of the coordinator's own", arguments: [SignInProvider.apple, .google])
    @MainActor
    func aFailedSecurityReadIsFollowedByOneOfItsOwn(provider: SignInProvider) async {
        let (screen, _) = makeSecurityScreen(read: .failure(.serverError(status: 503)))
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(Self.methods(linking: provider))
        
        let indicator = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: provider, securityScreen: screen, account: Self.account(), agentPlatformService: own)
        
        #expect(indicator?.title == Self.addedTitle(provider))
        #expect(own.fetchSignInMethodsCallsCount == 1)
    }
    
    @Test("A Security read superseded by another flow's read is followed by one read of the coordinator's own",
          arguments: [SignInProvider.apple, .google])
    @MainActor
    func aSupersededSecurityReadIsFollowedByOneOfItsOwn(provider: SignInProvider) async throws {
        let linked = Self.methods(linking: provider)
        let (screen, service) = makeSecurityScreen(read: .success(linked))
        let isHeld = OSAllocatedUnfairLock(initialState: true)
        service.fetchSignInMethodsClosure = {
            while isHeld.withLock({ $0 }) {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return .success(linked)
        }
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(linked)
        
        let indicator = Task { await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: provider, securityScreen: screen, account: Self.account(), agentPlatformService: own) }
        // The screen's first read, then the flow's.
        for _ in 0..<200 where service.fetchSignInMethodsCallsCount < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = screen.signInFlowFinished() // another flow on the Security screen ended meanwhile
        isHeld.withLock { $0 = false }
        
        #expect(await indicator.value?.title == Self.addedTitle(provider))
        #expect(own.fetchSignInMethodsCallsCount == 1)
    }
    
    @Test("A taken claim the Security screen couldn't confirm is confirmed by the coordinator's read; no other outcome reads",
          arguments: [SignInProvider.apple, .google])
    @MainActor
    func aTakenClaimIsConfirmedByTheOwnReadAndNoOtherOutcomeReads(provider: SignInProvider) async {
        let (screen, _) = makeSecurityScreen(read: .failure(.serverError(status: 503)))
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(Self.methods(linking: nil))
        
        let taken = await SettingsFlowCoordinator.providerLinkIndicator(after: .taken, provider: provider, securityScreen: screen, account: Self.account(), agentPlatformService: own)
        #expect(taken?.title == Self.takenTitle(provider))
        #expect(own.fetchSignInMethodsCallsCount == 1)
        
        for outcome: ProviderLinkPresenter.Outcome in [.cancelled, .failed, .passcodeRequired] {
            _ = await SettingsFlowCoordinator.providerLinkIndicator(after: outcome, provider: provider, securityScreen: screen, account: Self.account(), agentPlatformService: own)
        }
        #expect(own.fetchSignInMethodsCallsCount == 1, "only a claimed linked or taken reads again")
    }
    
    @Test("No read that answers leaves «added» unsaid", arguments: [SignInProvider.apple, .google])
    @MainActor
    func noAnsweringReadLeavesAddedUnsaid(provider: SignInProvider) async {
        let (screen, _) = makeSecurityScreen(read: .failure(.serverError(status: 503)))
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .failure(.serverError(status: 503))
        
        let indicator = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: provider, securityScreen: screen, account: Self.account(), agentPlatformService: own)
        
        #expect(indicator == nil)
        #expect(own.fetchSignInMethodsCallsCount == 1)
    }
    
    @Test("The coordinator's own read confirms only the provider whose flow ran")
    @MainActor
    func theOwnReadConfirmsOnlyTheFlowsProvider() async {
        let (screen, _) = makeSecurityScreen(read: .failure(.serverError(status: 503)))
        let appleOnly = AgentPlatformServiceMock()
        appleOnly.fetchSignInMethodsReturnValue = .success(Self.methods(linking: .apple))
        
        let indicator = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: .google, securityScreen: screen, account: Self.account(), agentPlatformService: appleOnly)
        
        #expect(indicator == nil)
    }
    
    // MARK: - After sign-out (1.0.4, lane BU round 2)
    
    /// The Security screen's read answers nil once the account was reset; the flow then reads nothing with the old
    /// account's service and says nothing, over the sign-in screen or another account.
    @Test(arguments: [SignInProvider.apple, .google])
    @MainActor
    func anAccountSignedOutDuringTheScreensReadSaysNothingAndReadsNothingMore(provider: SignInProvider) async {
        let userSettings = UserSettings.mock()
        let (screen, screenService) = makeSecurityScreen(read: .success(Self.methods(linking: nil)), userSettings: userSettings)
        // Signed out while a read was out: the flow's read answers nil, as on a real sign-out.
        screenService.fetchSignInMethodsClosure = {
            await MainActor.run { userSettings.account.reset() }
            return .success(Self.methods(linking: nil))
        }
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(Self.methods(linking: nil))
        
        let indicator = await SettingsFlowCoordinator.providerLinkIndicator(after: .interrupted, provider: provider, securityScreen: screen,
                                                                            account: Self.account(userSettings.account), agentPlatformService: own)
        
        #expect(userSettings.account.isReset)
        #expect(indicator == nil)
        #expect(own.fetchSignInMethodsCallsCount == 0)
    }
    
    @Test(arguments: [ProviderLinkPresenter.Outcome.linked, .taken, .interrupted, .failed, .passcodeRequired])
    @MainActor
    func anAccountSignedOutBeforeTheFlowEndedSaysNothing(outcome: ProviderLinkPresenter.Outcome) async {
        let userSettings = UserSettings.mock()
        userSettings.account.reset()
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(Self.methods(linking: .apple))
        
        let indicator = await SettingsFlowCoordinator.providerLinkIndicator(after: outcome, provider: .apple, securityScreen: nil,
                                                                            account: Self.account(userSettings.account), agentPlatformService: own)
        
        #expect(indicator == nil)
        #expect(own.fetchSignInMethodsCallsCount == 0)
    }
    
    /// Round 3: a switch to another account while the screen's read is out (`selectAccount`) resets nothing, but the
    /// app-wide indicator would land over that account; the flow says nothing and reads nothing more. Round 4: the
    /// screen's read brings no answer, so without the check the flow's own read would run and say «added».
    @Test(arguments: [SignInProvider.apple, .google])
    @MainActor
    func anAccountSwitchDuringTheScreensReadSaysNothingAndReadsNothingMore(provider: SignInProvider) async {
        let shown = OSAllocatedUnfairLock(initialState: true)
        let (screen, screenService) = makeSecurityScreen(read: .failure(.serverError(status: 503)))
        screenService.fetchSignInMethodsClosure = {
            shown.withLock { $0 = false } // the person switched to account B
            return .failure(.serverError(status: 503))
        }
        let own = AgentPlatformServiceMock()
        own.fetchSignInMethodsReturnValue = .success(Self.methods(linking: provider))
        let account = Self.account { shown.withLock { $0 } }
        
        let indicator = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: provider, securityScreen: screen,
                                                                            account: account, agentPlatformService: own)
        
        #expect(!account.accountSettings.isReset)
        #expect(indicator == nil, "not «… added» over account B")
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
            return .success(Self.methods(linking: .apple))
        }
        
        let indicator = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: .apple, securityScreen: nil,
                                                                            account: Self.account(userSettings.account) { shown.withLock { $0 } },
                                                                            agentPlatformService: own)
        
        #expect(own.fetchSignInMethodsCallsCount == 1)
        #expect(indicator == nil, "not «Sign in with Apple added» over the sign-in screen or the other account")
    }
    
    // MARK: - Sign in with Google (1.0.4, G7)
    
    @Test("Google's return counts only on its own host, with its flow's nonce, once")
    func aLinkedGoogleAccountIsReportedAsLinkedOnce() {
        let gate = Self.makeGate(.google)
        let linked = URL(string: "spiral://google-linked?result=linked&nonce=\(Self.nonce)")
        
        #expect(ProviderLinkPresenter.outcome(for: linked, returnGate: gate) == .linked)
        #expect(ProviderLinkPresenter.outcome(for: linked, returnGate: gate) == .cancelled, "The nonce is single use.")
    }
    
    @Test("A return that isn't the Google flow's changes nothing and leaves the flow open",
          arguments: ["spiral://google-linked?result=linked",
                      "spiral://google-linked?result=linked&nonce=",
                      "spiral://google-linked?result=linked&nonce=2xtKImuvMg2MXo6288fS38BAfc7oakLkkhzTCCv2g80",
                      "spiral://apple-linked?result=linked&nonce=cP97daPCnq0HZEi2ySRolxdZD8zCgAYbphzHcjmPiE0",
                      "spiral://phrase-changed?result=changed&nonce=cP97daPCnq0HZEi2ySRolxdZD8zCgAYbphzHcjmPiE0",
                      "https://google-linked?result=linked&nonce=cP97daPCnq0HZEi2ySRolxdZD8zCgAYbphzHcjmPiE0"])
    func aReturnOutsideTheGoogleFlowIsIgnored(url: String) {
        let gate = Self.makeGate(.google)
        
        #expect(ProviderLinkPresenter.outcome(for: URL(string: url), returnGate: gate) == .cancelled)
        #expect(gate.isOpen, "Another link doesn't use up the flow's nonce.")
        #expect(ProviderLinkPresenter.outcome(for: URL(string: "spiral://google-linked?result=linked&nonce=\(Self.nonce)"), returnGate: gate) == .linked)
    }
    
    @Test("Google's taken and cancelled returns read as such")
    func googleTakenAndCancelled() {
        #expect(ProviderLinkPresenter.outcome(for: URL(string: "spiral://google-linked?result=taken&nonce=\(Self.nonce)"), returnGate: Self.makeGate(.google)) == .taken)
        let gate = Self.makeGate(.google)
        #expect(ProviderLinkPresenter.outcome(for: URL(string: "spiral://google-linked?result=cancelled&nonce=\(Self.nonce)"), returnGate: gate) == .cancelled)
        #expect(!gate.isOpen)
    }
    
    @Test("A Google account of another Spiral account is said as such; a cancel says nothing")
    @MainActor
    func eachGoogleOutcomeSaysWhatHappened() {
        #expect(ProviderLinkPresenter.Outcome.taken.indicator(for: .google)?.title == "This Google account is already linked to another Spiral account.")
        #expect(ProviderLinkPresenter.Outcome.linked.indicator(for: .google)?.title == "Sign in with Google added")
        #expect(ProviderLinkPresenter.Outcome.failed.indicator(for: .google)?.title == "Couldn't start adding Sign in with Google. Try again.")
        #expect(ProviderLinkPresenter.Outcome.cancelled.indicator(for: .google) == nil)
        #expect(ProviderLinkPresenter.Outcome.unconfirmed.indicator(for: .google) == nil)
    }
    
    @Test("Google's «added» waits for a re-read that shows Google linked; Apple linked doesn't count")
    func googleLinkedWaitsForTheRead() {
        let appleOnly = SignInMethods(phrase: true, apple: true, appleAvailable: true, google: false, googleAvailable: true)
        let googleLinked = SignInMethods(phrase: true, apple: false, appleAvailable: true, google: true, googleAvailable: true)
        
        #expect(ProviderLinkPresenter.Outcome.linked.confirmed(by: appleOnly, for: .google) == .unconfirmed)
        #expect(ProviderLinkPresenter.Outcome.linked.confirmed(by: googleLinked, for: .google) == .linked)
        #expect(ProviderLinkPresenter.Outcome.linked.confirmed(by: nil, for: .google) == .unconfirmed)
        #expect(ProviderLinkPresenter.Outcome.taken.confirmed(by: appleOnly, for: .google) == .taken)
        #expect(ProviderLinkPresenter.Outcome.taken.confirmed(by: googleLinked, for: .google) == .unconfirmed)
        #expect(ProviderLinkPresenter.Outcome.linked.confirmed(by: googleLinked, for: .apple) == .unconfirmed)
    }
    
    @Test("A linked Google return says «added» only after the Security screen's re-read shows Google linked")
    @MainActor
    func theSecurityScreensReadDecidesGooglesAdded() async {
        let (notLinkedScreen, notLinkedService) = makeSecurityScreen(read: .success(SignInMethods(phrase: true, apple: true, appleAvailable: true, google: false, googleAvailable: true)))
        let (linkedScreen, linkedService) = makeSecurityScreen(read: .success(SignInMethods(phrase: true, apple: false, appleAvailable: true, google: true, googleAvailable: true)))
        
        let notAdded = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: .google, securityScreen: notLinkedScreen, account: Self.account(), agentPlatformService: notLinkedService)
        let added = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: .google, securityScreen: linkedScreen, account: Self.account(), agentPlatformService: linkedService)
        
        #expect(notAdded == nil)
        #expect(added?.title == "Sign in with Google added")
    }
    
    @Test("The Google flow asks for Face ID with Google's reason, then asks the platform for a Google link")
    @MainActor
    func theGoogleFlowAsksForAGoogleLink() async {
        let service = AgentPlatformServiceMock()
        service.createGoogleLinkReturnValue = .failure(.serverError(status: 500))
        let authenticator = DeviceOwnerAuthenticatorMock()
        authenticator.authenticateReasonReturnValue = .authenticated
        let presenter = ProviderLinkPresenter(provider: .google, agentPlatformService: service, presentationAnchor: UIWindow(), authenticator: authenticator)
        
        #expect(await presenter.start() == .failed)
        #expect(authenticator.authenticateReasonReceivedReason == "Confirm it's you to add Sign in with Google")
        #expect(service.createGoogleLinkCallsCount == 1)
        #expect(service.createAppleLinkCallsCount == 0)
    }
    
    @Test("The Apple flow asks for Face ID with Apple's reason, then asks the platform for an Apple link, never Google's")
    @MainActor
    func theAppleFlowAsksForAnAppleLink() async {
        let service = AgentPlatformServiceMock()
        service.createAppleLinkReturnValue = .failure(.serverError(status: 500))
        let authenticator = DeviceOwnerAuthenticatorMock()
        authenticator.authenticateReasonReturnValue = .authenticated
        let presenter = ProviderLinkPresenter(provider: .apple, agentPlatformService: service, presentationAnchor: UIWindow(), authenticator: authenticator)
        
        #expect(await presenter.start() == .failed)
        #expect(authenticator.authenticateReasonReceivedReason == "Confirm it's you to add Sign in with Apple")
        #expect(service.createAppleLinkCallsCount == 1)
        #expect(service.createGoogleLinkCallsCount == 0)
    }
    
    @Test("With the Security screen gone, the coordinator's own read decides Google's added and taken")
    @MainActor
    func withoutTheSecurityScreenTheCoordinatorsReadDecidesGoogle() async {
        let linked = AgentPlatformServiceMock()
        linked.fetchSignInMethodsReturnValue = .success(SignInMethods(phrase: true, apple: true, appleAvailable: true, google: true, googleAvailable: true))
        let notLinked = AgentPlatformServiceMock()
        notLinked.fetchSignInMethodsReturnValue = .success(SignInMethods(phrase: true, apple: true, appleAvailable: true, google: false, googleAvailable: true))
        
        let added = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: .google, securityScreen: nil, account: Self.account(), agentPlatformService: linked)
        let notAdded = await SettingsFlowCoordinator.providerLinkIndicator(after: .linked, provider: .google, securityScreen: nil, account: Self.account(), agentPlatformService: notLinked)
        let taken = await SettingsFlowCoordinator.providerLinkIndicator(after: .taken, provider: .google, securityScreen: nil, account: Self.account(), agentPlatformService: notLinked)
        let takenButLinked = await SettingsFlowCoordinator.providerLinkIndicator(after: .taken, provider: .google, securityScreen: nil, account: Self.account(), agentPlatformService: linked)
        
        #expect(added?.title == "Sign in with Google added")
        #expect(notAdded == nil)
        #expect(taken?.title == "This Google account is already linked to another Spiral account.")
        #expect(takenButLinked == nil)
    }
    
    /// review, round 5: the person switches account while the link is slow; account A's Apple or Google page must not open
    /// over B.
    @Test(arguments: [SignInProvider.apple, .google])
    @MainActor
    func aFlowStoppedDuringASlowLinkNeverOpensItsPage(provider: SignInProvider) async throws {
        let linkHeld = OSAllocatedUnfairLock(initialState: true)
        let made = try Self.makePresenter(provider: provider, linkHeld: linkHeld)
        
        let flow = Task { await made.presenter.start() }
        await Self.waitUntil { made.service.createAppleLinkCallsCount + made.service.createGoogleLinkCallsCount == 1 }
        flow.cancel()
        linkHeld.withLock { $0 = false }
        
        #expect(await flow.value == .cancelled)
        #expect(made.page.openedURLs.isEmpty)
    }
    
    /// review, round 6: stopped during Face ID, the flow asks for no Apple or Google link for the old account.
    @Test(arguments: [SignInProvider.apple, .google])
    @MainActor
    func aFlowStoppedDuringFaceIDRequestsNoLink(provider: SignInProvider) async throws {
        let authHeld = OSAllocatedUnfairLock(initialState: true)
        let authStarted = OSAllocatedUnfairLock(initialState: false)
        let made = try Self.makePresenter(provider: provider, authHeld: authHeld, authStarted: authStarted)
        
        let flow = Task { await made.presenter.start() }
        await Self.waitUntil { authStarted.withLock { $0 } }
        flow.cancel()
        authHeld.withLock { $0 = false }
        
        #expect(await flow.value == .cancelled)
        #expect(made.service.createAppleLinkCallsCount + made.service.createGoogleLinkCallsCount == 0)
        #expect(made.page.openedURLs.isEmpty)
    }
    
    @Test(arguments: [SignInProvider.apple, .google])
    @MainActor
    func aRunningFlowOpensItsPage(provider: SignInProvider) async throws {
        let made = try Self.makePresenter(provider: provider, pageOutcome: .interrupted)
        
        #expect(await made.presenter.start() == .interrupted)
        #expect(made.page.openedURLs.count == 1)
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account): identity-login honours the link for the ticket's account only on a load that
    // carries this header, which a hyperlink in the shared browser can't send.
    @Test("The Apple and Google link pages load with the app's header", arguments: [SignInProvider.apple, .google])
    @MainActor
    func theLinkPageLoadsWithTheAppsHeader(provider: SignInProvider) throws {
        let presenter = ProviderLinkPresenter(provider: provider, agentPlatformService: AgentPlatformServiceMock(), presentationAnchor: UIWindow())
        let page = try #require(presenter.pageSession as? IdentityPageSession)
        let url = try #require(URL(string: "https://id.spiral.md/\(provider)/link?ticket=t"))
        let web = try #require(page.makeAuthenticationSession(url: url) { _, _ in } as? ASWebAuthenticationSession)
        
        #expect(web.additionalHeaderFields == ["X-Spiral-Link-Client": "app"])
        #expect(!web.prefersEphemeralWebBrowserSession)
    }
    
    @Test("Without a device passcode the Google flow asks for no link")
    @MainActor
    func noPasscodeNoGoogleLink() async {
        let service = AgentPlatformServiceMock()
        let authenticator = DeviceOwnerAuthenticatorMock()
        authenticator.authenticateReasonReturnValue = .passcodeRequired
        let presenter = ProviderLinkPresenter(provider: .google, agentPlatformService: service, presentationAnchor: UIWindow(), authenticator: authenticator)
        
        #expect(await presenter.start() == .passcodeRequired)
        #expect(service.createGoogleLinkCallsCount == 0)
    }
    
    // MARK: - Helpers
    
    /// A presenter whose Face ID passes once `authHeld` lets it (`authStarted` says it began), and whose link comes once
    /// `linkHeld` lets it; its page is a stub that
    /// ends as `pageOutcome` at once.
    @MainActor
    private static func makePresenter(provider: SignInProvider,
                                      linkHeld: OSAllocatedUnfairLock<Bool>? = nil,
                                      authHeld: OSAllocatedUnfairLock<Bool>? = nil,
                                      authStarted: OSAllocatedUnfairLock<Bool>? = nil,
                                      pageOutcome: IdentityPageSession.Outcome = .cancelled) throws -> Presenter {
        let service = AgentPlatformServiceMock()
        let url = try #require(URL(string: "https://id.spiral.md/link/\(provider)?ticket=t"))
        let link: () async -> Result<IdentityPageLink, AgentPlatformError> = {
            while linkHeld?.withLock({ $0 }) == true {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return .success(IdentityPageLink(url: url, returnNonce: nonce))
        }
        service.createAppleLinkClosure = link
        service.createGoogleLinkClosure = link
        let authenticator = DeviceOwnerAuthenticatorMock()
        authenticator.authenticateReasonClosure = { _ in
            authStarted?.withLock { $0 = true }
            while authHeld?.withLock({ $0 }) == true {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return .authenticated
        }
        let page = IdentityPageSessionStub(outcome: pageOutcome)
        let presenter = ProviderLinkPresenter(provider: provider, agentPlatformService: service, presentationAnchor: UIWindow(),
                                              authenticator: authenticator, pageSession: page)
        return Presenter(presenter: presenter, service: service, page: page)
    }
    
    private struct Presenter {
        let presenter: ProviderLinkPresenter
        let service: AgentPlatformServiceMock
        let page: IdentityPageSessionStub
    }
    
    /// Polls `condition` until it holds; the bound is only a generous upper one, for a loaded machine.
    private static func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
    
    /// The flow's account: signed in and on screen unless the test says otherwise.
    @MainActor
    private static func account(_ accountSettings: AccountSettings = UserSettings.mock().account,
                                isShown: @escaping () -> Bool = { true }) -> SettingsFlowCoordinator.SignInFlowAccount {
        .init(accountSettings: accountSettings, isShown: isShown)
    }
    
    /// Both providers offered; only `provider` linked (none when nil).
    private static func methods(linking provider: SignInProvider?) -> SignInMethods {
        SignInMethods(phrase: true, apple: provider == .apple, appleAvailable: true, google: provider == .google, googleAvailable: true)
    }
    
    private static func addedTitle(_ provider: SignInProvider) -> String {
        provider == .apple ? "Sign in with Apple added" : "Sign in with Google added"
    }
    
    private static func takenTitle(_ provider: SignInProvider) -> String {
        provider == .apple ? "This Apple ID is already linked to another Spiral account." : "This Google account is already linked to another Spiral account."
    }
    
    /// The flow's own gate, so a wrong host or nonce at the call site fails these tests.
    private static func makeGate(_ provider: SignInProvider = .apple) -> IdentityPageReturnGate {
        ProviderLinkPresenter.returnGate(for: IdentityPageLink(url: URL(filePath: "/"), returnNonce: nonce), provider: provider)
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
}
