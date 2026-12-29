//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100): Settings → Phone number.
//

import Combine
import Foundation
@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct PhoneNumberScreenViewModelTests {
    private static let shown = OwnPhoneNumber(display: "+380 ••••••• 67", isFindable: true, isConfirmedInTelegram: true)
    
    private let number = OwnPhoneNumberServiceMock()
    private let numberState: CurrentValueSubject<OwnPhoneNumberState, Never>
    private let links = PhoneLinkServiceMock()
    private let linkState = CurrentValueSubject<PhoneLinkState, Never>(.idle)
    private let viewModel: PhoneNumberScreenViewModel
    private let actions = Actions()
    
    private var state: PhoneNumberScreenViewState {
        viewModel.context.viewState
    }
    
    private var alert: AlertInfo<PhoneNumberScreenAlertType>? {
        state.bindings.alertInfo
    }
    
    init() {
        let numberState = CurrentValueSubject<OwnPhoneNumberState, Never>(.added(Self.shown, canLookUp: true))
        self.numberState = numberState
        number.statePublisher = numberState.asCurrentValuePublisher()
        number.refreshReturnValue = true
        links.statePublisher = linkState.asCurrentValuePublisher()
        links.hasPageToContinue = false
        viewModel = PhoneNumberScreenViewModel(number: number, links: links)
        actions.cancellable = viewModel.actionsPublisher.sink { [actions] in actions.all.append($0) }
    }
    
    // MARK: - The number
    
    @Test
    func theNumberIsReadEachTimeItComesIntoViewAndWhatIsKnownStaysThroughAFailure() async throws {
        #expect(state.content == .added(Self.shown))
        number.refreshReturnValue = false
        viewModel.context.send(viewAction: .appeared)
        viewModel.context.send(viewAction: .appeared)
        try await eventually { number.refreshCallsCount == 2 }
        #expect(state.content == .added(Self.shown))
        
        numberState.send(.missing(isReconfirmNeeded: false))
        #expect(state.content == .missing, "another account or another device took it")
    }
    
    /// Between two launches only that there is one is kept.
    @Test
    func aNumberOnlyRememberedSaysThatItCouldNotBeReadAndCanBeTriedAgain() async throws {
        numberState.send(.added(nil, canLookUp: true))
        #expect(state.content == .loading)
        number.refreshReturnValue = false
        viewModel.context.send(viewAction: .appeared)
        try await eventually { state.content == .failed }
        
        number.refreshClosure = { [numberState] in
            numberState.send(.added(Self.shown, canLookUp: true))
            return true
        }
        viewModel.context.send(viewAction: .retry)
        #expect(state.content == .loading)
        try await eventually { state.content == .added(Self.shown) }
    }
    
    @Test
    func aServerWithoutPhoneNumbersClosesThePage() {
        numberState.send(.unavailable)
        #expect(actions.all == [.close])
    }
    
    // MARK: - The switch
    
    @Test
    func theSwitchMovesAtOnceAndNothingElseStartsMeanwhile() async throws {
        let held = Held()
        number.setFindableClosure = { _ in
            await held.wait()
            return true
        }
        viewModel.context.send(viewAction: .setFindable(false))
        #expect(!state.isFindable)
        viewModel.context.send(viewAction: .setFindable(true))
        viewModel.context.send(viewAction: .remove)
        viewModel.context.send(viewAction: .confirmNumber)
        #expect(!state.isFindable)
        #expect(alert == nil)
        #expect(actions.all.isEmpty)
        
        try await eventually { held.isWaiting }
        numberState.send(.added(OwnPhoneNumber(display: Self.shown.display, isFindable: false, isConfirmedInTelegram: true), canLookUp: true))
        held.release()
        try await eventually { !state.isBusy }
        #expect(!state.isFindable)
        #expect(number.setFindableReceivedInvocations == [false])
    }
    
    @Test
    func aSwitchThatWasNotSavedGoesBackAndSaysSo() async throws {
        number.setFindableReturnValue = false
        viewModel.context.send(viewAction: .setFindable(false))
        try await eventually { alert != nil }
        #expect(state.isFindable)
        #expect(alert?.message == "Couldn't save this. Try again.")
    }
    
    // MARK: - The removal
    
    @Test
    func theNumberIsRemovedOnlyAfterTheQuestion() async throws {
        number.removeClosure = { [numberState] in
            numberState.send(.missing(isReconfirmNeeded: false))
            return true
        }
        viewModel.context.send(viewAction: .remove)
        #expect(alert?.title == "Remove your phone number?")
        #expect(alert?.primaryButton.role == .destructive)
        alert?.secondaryButton?.action?()
        #expect(alert == nil)
        #expect(!number.removeCalled)
        
        viewModel.context.send(viewAction: .remove)
        try await eventually { alert != nil }
        alert?.primaryButton.action?()
        #expect(state.isRemoving)
        try await eventually { !state.isRemoving }
        #expect(number.removeCallsCount == 1)
        #expect(state.content == .missing)
    }
    
    // MARK: - Adding and changing
    
    @Test
    func addingAndChangingAskForThePageOnce() {
        for content in [OwnPhoneNumberState.missing(isReconfirmNeeded: false), .added(Self.shown, canLookUp: true)] {
            numberState.send(content)
            actions.all = []
            viewModel.context.send(viewAction: .confirmNumber)
            viewModel.context.send(viewAction: .confirmNumber)
            #expect(actions.all == [.confirmNumber])
            #expect(state.isAddingNumber)
            viewModel.pageClosed(.cancelled)
            #expect(!state.isBusy)
            #expect(alert == nil, "leaving it is the person's own doing")
        }
    }
    
    @Test
    func aPageLeftBeforeItWasOverIsOfferedToContinue() {
        numberState.send(.missing(isReconfirmNeeded: false))
        viewModel.context.send(viewAction: .confirmNumber)
        #expect(!state.hasPageToContinue)
        links.hasPageToContinue = true
        viewModel.pageClosed(.cancelled)
        #expect(state.hasPageToContinue)
        links.hasPageToContinue = false
        linkState.send(.idle)
        #expect(!state.hasPageToContinue)
    }
    
    @Test(arguments: [PhoneLinkPresenter.Outcome.failed, .interrupted])
    func aPageThatDidNotOpenIsSaid(outcome: PhoneLinkPresenter.Outcome) {
        viewModel.context.send(viewAction: .confirmNumber)
        viewModel.pageClosed(outcome)
        #expect(alert?.message == L10n.errorUnknown)
    }
    
    /// The spinner doesn't blink between the page and the finish: the code is on its way before the page is said to be closed.
    @Test
    func aConfirmedNumberOnItsWayHoldsEverythingElse() {
        viewModel.context.send(viewAction: .confirmNumber)
        linkState.send(.finishing)
        viewModel.pageClosed(.returned(.nothing(nonce: nil)))
        #expect(state.isAddingNumber)
        viewModel.context.send(viewAction: .confirmNumber)
        viewModel.context.send(viewAction: .remove)
        #expect(alert == nil)
        #expect(actions.all == [.confirmNumber])
        linkState.send(.idle)
        #expect(!state.isBusy)
        #expect(alert == nil, "the number itself says that it is there")
    }
    
    @Test(arguments: [(PhoneLinkEnd.otherAccount, "This link was started on another account, so your number wasn't added. Start again in Settings → Phone number."),
                      (.expired, "The link has expired. Start again."),
                      (.taken, "This number was added to another Spiral account less than 7 days ago, so it can't move here yet. Try again later."),
                      (.tooManyTries, "Take a short break and try again later."), (.failed, "Sorry, an error occurred")])
    func eachEndHasItsWordsAndNoRetry(end: PhoneLinkEnd, message: String) {
        linkState.send(.ended(end))
        #expect(alert?.message == message)
        #expect(alert?.primaryButton.title == L10n.actionOk)
        #expect(alert?.secondaryButton == nil)
        alert?.primaryButton.action?()
        #expect(links.dismissCallsCount == 1)
        #expect(alert == nil)
    }
    
    @Test
    func aCodeThatCouldNotBeSentCanBeSentAgain() async throws {
        linkState.send(.ended(.notSent))
        #expect(alert?.primaryButton.title == "Try again")
        #expect(alert?.message == "This may be due to network or server issues.")
        alert?.primaryButton.action?()
        #expect(links.sendAgainCallsCount == 1)
        #expect(!links.dismissCalled)
        linkState.send(.finishing)
        linkState.send(.ended(.notSent))
        try await eventually { alert != nil }
        alert?.secondaryButton?.action?()
        #expect(links.dismissCallsCount == 1)
    }
    
    /// SwiftUI drops an alert set while the one before is still closing, and every one after it: without a network the answer to
    /// «Try again» comes at once.
    @Test
    func anAnswerThatComesWhileAnAlertIsClosingIsSaidAfterIt() async throws {
        links.sendAgainClosure = { [linkState] in
            linkState.send(.finishing)
            linkState.send(.ended(.notSent))
        }
        linkState.send(.ended(.notSent))
        alert?.primaryButton.action?()
        #expect(alert == nil)
        numberState.send(.unavailable)
        #expect(actions.all.isEmpty, "what went wrong is still to be read")
        try await eventually { alert?.id == .notConfirmed(.notSent) }
        
        number.removeReturnValue = false
        numberState.send(.added(Self.shown, canLookUp: true))
        linkState.send(.idle)
        alert?.secondaryButton?.action?()
        viewModel.context.send(viewAction: .remove)
        try await eventually { alert?.id == .removal }
        alert?.primaryButton.action?()
        try await eventually { number.removeCalled && !state.isBusy }
        #expect(alert == nil)
        try await eventually { alert?.id == .notSaved }
    }
    
    /// The question before the removal is up when the code has its answer, and the answer is up when the switch fails.
    @Test
    func anAlertSetWhileAnotherIsUpWaitsForItToo() async throws {
        viewModel.context.send(viewAction: .remove)
        linkState.send(.finishing)
        linkState.send(.ended(.expired))
        #expect(alert?.id == .removal)
        alert?.secondaryButton?.action?()
        #expect(alert == nil)
        try await eventually { alert?.id == .notConfirmed(.expired) }
        
        // Another way back while the words of the first are up.
        linkState.send(.finishing)
        linkState.send(.ended(.taken))
        #expect(alert?.id == .notConfirmed(.expired))
        alert?.primaryButton.action?()
        #expect(!links.dismissCalled, "the newer end is still to be said")
        try await eventually { alert?.id == .notConfirmed(.taken) }
        
        // It is on its way to being added meanwhile: its old end is said no more.
        linkState.send(.finishing)
        linkState.send(.ended(.notSent))
        linkState.send(.finishing)
        linkState.send(.idle)
        alert?.primaryButton.action?()
        #expect(links.dismissCallsCount == 1)
        try await Task.sleep(for: SpiralNoticeScreenViewModel.alertClosingTime * 2)
        #expect(alert == nil)
    }
    
    /// It ended while another screen was up: a link's way back opens the page after.
    @Test
    func anEndFromBeforeThePageIsSaidOnIt() {
        linkState.send(.ended(.expired))
        let later = PhoneNumberScreenViewModel(number: number, links: links)
        #expect(later.context.viewState.bindings.alertInfo?.message == "The link has expired. Start again.")
    }
    
    /// What went wrong is read before the page goes.
    @Test
    func theFeatureGoingOffClosesThePageOnlyOnceTheAlertIsRead() {
        linkState.send(.ended(.failed))
        numberState.send(.unavailable)
        #expect(actions.all.isEmpty)
        alert?.primaryButton.action?()
        #expect(actions.all == [.close])
    }
    
    // MARK: - The page
    
    /// The code comes in Telegram, and a page loaded again knows its step by a cookie.
    @Test
    func thePageSharesTheBrowsersCookies() throws {
        let presenter = PhoneLinkPresenter(links: links, presentationAnchor: UIWindow())
        #expect(try !#require(presenter.pageSession as? IdentityPageSession).prefersEphemeralSession)
    }
    
    /// A second tap opens no second page, and one that came back is taken to its account though its Settings flow has stopped:
    /// another account came on screen, or the Settings window was closed.
    @Test
    func thePageOpensOnceAndItsAnswerOutlivesTheSettingsFlow() async throws {
        let returned = Returned()
        let (flow, _) = NewPhrasePresenterTests.makeSettingsFlow { returned.all.append($0) }
        links.startReturnValue = "https://id.spiral.md/phone/link?ticket=t"
        let held = Held()
        let code = String(repeating: "a", count: 43)
        let page = HeldPageSession(held: held, url: URL(string: "https://\(SpiralEnvironment.current.serverName)/phone/linked#code=\(code)&nonce=Q2"))
        flow.makePhoneLinkPresenter = { PhoneLinkPresenter(links: $0, presentationAnchor: UIWindow(), pageSession: page) }
        
        flow.openPhonePage(links: links)
        flow.openPhonePage(links: links)
        try await eventually { held.isWaiting }
        flow.openPhonePage(links: links)
        #expect(flow.signInFlowTasks.count == 1)
        #expect(page.openedCount == 1)
        #expect(links.startCallsCount == 1)
        
        flow.stop()
        held.release()
        try await eventually { !returned.all.isEmpty }
        #expect(try returned.all == [.confirmed(#require(PhoneLinkCode(code)), nonce: "Q2")])
        
        try await eventually { flow.signInFlowTasks.isEmpty }
        flow.openPhonePage(links: links)
        try await eventually { held.isWaiting }
        #expect(page.openedCount == 2, "the one before is over")
        held.release()
    }
    
    /// Only our own domain opens this app and no other.
    @Test
    func thePageComesBackToTheStacksOwnAddress() throws {
        for (environment, host) in [(SpiralEnvironment.production, "spiral.md"), (.staging, "staging.spiral.md")] {
            let callback = PhoneLinkPresenter.callback(in: environment)
            #expect(try callback.matchesURL(#require(URL(string: "https://\(host)/phone/linked#code=x&nonce=y"))))
            #expect(try !callback.matchesURL(#require(URL(string: "https://\(host)/phone/link"))))
            #expect(try !callback.matchesURL(#require(URL(string: "spiral://phone/linked"))))
        }
    }
    
    @Test
    func thePageOpensAndWhatItSaysIsHandedOver() async throws {
        links.startReturnValue = "https://id.spiral.md/phone/link?ticket=t"
        let code = String(repeating: "a", count: 43)
        let page = IdentityPageSessionStub(outcome: .returned(URL(string: "https://\(SpiralEnvironment.current.serverName)/phone/linked#code=\(code)&nonce=Q2")))
        let outcome = await PhoneLinkPresenter(links: links, presentationAnchor: UIWindow(), pageSession: page).start()
        #expect(try outcome == .returned(.confirmed(#require(PhoneLinkCode(code)), nonce: "Q2")))
        #expect(page.openedURLs == ["https://id.spiral.md/phone/link?ticket=t"])
        #expect(links.pageClosedCanContinueReceivedInvocations == [true])
    }
    
    /// Leaving the page itself ends it; closing the browser over it doesn't.
    @Test
    func howThePageWasLeftSaysWhetherItIsOver() async {
        links.startReturnValue = "https://id.spiral.md/phone/link?ticket=t"
        let left = URL(string: "https://\(SpiralEnvironment.current.serverName)/phone/linked#result=cancelled&nonce=Q2")
        let ends: [(IdentityPageSession.Outcome, PhoneLinkPresenter.Outcome)] = [(.returned(left), .returned(.nothing(nonce: "Q2"))), (.cancelled, .cancelled),
                                                                                 (.failed, .failed), (.interrupted, .interrupted)]
        for (ended, expected) in ends {
            let page = IdentityPageSessionStub(outcome: ended)
            #expect(await PhoneLinkPresenter(links: links, presentationAnchor: UIWindow(), pageSession: page).start() == expected)
        }
        #expect(links.pageClosedCanContinueReceivedInvocations == [false, true, false, true])
    }
    
    @Test
    func withoutAPageNothingOpens() async {
        links.startClosure = { nil }
        let page = IdentityPageSessionStub()
        #expect(await PhoneLinkPresenter(links: links, presentationAnchor: UIWindow(), pageSession: page).start() == .failed)
        #expect(page.openedURLs.isEmpty)
    }
    
    /// Another account came on screen while the page was asked for.
    @Test
    func aFlowThatStoppedOpensNoPage() async {
        let held = Held()
        links.startClosure = {
            await held.wait()
            return "https://id.spiral.md/phone/link?ticket=t"
        }
        let page = IdentityPageSessionStub()
        let presenter = PhoneLinkPresenter(links: links, presentationAnchor: UIWindow(), pageSession: page)
        let flow = Task { await presenter.start() }
        try? await eventually { held.isWaiting }
        flow.cancel()
        held.release()
        #expect(await flow.value == .cancelled)
        #expect(page.openedURLs.isEmpty)
    }
    
    // MARK: - Helpers
    
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
    
    private final class Actions {
        var all: [PhoneNumberScreenViewModelAction] = []
        var cancellable: AnyCancellable?
    }
    
    private final class Returned {
        var all: [PhoneLinkReturn] = []
    }
    
    private final class HeldPageSession: IdentityPageOpening {
        private let held: Held
        private let url: URL?
        private(set) var openedCount = 0
        
        init(held: Held, url: URL?) {
            self.held = held
            self.url = url
        }
        
        func watchForBackground() { }
        
        func stopWatchingForBackground() { }
        
        func open(_ url: URL) async -> IdentityPageSession.Outcome {
            openedCount += 1
            await held.wait()
            return .returned(self.url)
        }
    }
    
    private final class Held {
        private var continuation: CheckedContinuation<Void, Never>?
        
        var isWaiting: Bool {
            continuation != nil
        }
        
        func wait() async {
            await withCheckedContinuation { continuation = $0 }
        }
        
        func release() {
            continuation?.resume()
            continuation = nil
        }
    }
}
