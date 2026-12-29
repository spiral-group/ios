//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0078): deleting a Spiral account from Element X's
// Delete account screen — Face ID / the passcode (or, with no passcode, the
// typed handle), then `DELETE /me`.
//

import Combine
import Foundation
@testable import Spiral
import Testing

@MainActor
struct SpiralAccountDeletionTests {
    let service = AgentPlatformServiceMock()
    let authenticator = DeviceOwnerAuthenticatorMock()
    private let signOuts = SignOuts()
    let viewModel: DeactivateAccountScreenViewModel

    var context: DeactivateAccountScreenViewModelType.Context {
        viewModel.context
    }

    init() {
        authenticator.authenticateReasonReturnValue = .authenticated
        service.deleteAccountReturnValue = .success(())
        viewModel = DeactivateAccountScreenViewModel(clientProxy: ClientProxyMock(.init(userID: "@alice:spiral.md")),
                                                     userIndicatorController: UserIndicatorControllerMock(),
                                                     spiralDeletion: .init(agentPlatformService: service,
                                                                           accountDeleted: { [signOuts] in signOuts.record() },
                                                                           authenticator: authenticator))
    }

    /// Taps «Delete account» and returns the confirmation's «Delete» action.
    private func confirmationAction() async throws -> () -> Void {
        let deferred = deferFulfillment(context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        context.send(viewAction: .deactivate)
        try await deferred.fulfill()
        return try #require(context.alertInfo?.primaryButton.action)
    }

    /// 1.0.4 (dev walk 2026-12-07): with two accounts on the phone, the confirmation names the one it deletes, as the
    /// account switcher names it.
    @Test
    func theConfirmationNamesTheAccount() async throws {
        let viewModel = DeactivateAccountScreenViewModel(clientProxy: ClientProxyMock(.init(userID: "@alice:spiral.md", displayName: "Alice")),
                                                         userIndicatorController: UserIndicatorControllerMock(),
                                                         spiralDeletion: .init(agentPlatformService: service, accountDeleted: { }, authenticator: authenticator))
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.send(viewAction: .deactivate)
        try await deferred.fulfill()

        #expect(viewModel.context.alertInfo?.message == UntranslatedL10n.screenDeactivateAccountSpiralConfirmation("\u{2068}Alice\u{2069} (@alice:spiral.md)"))
    }

    /// 1.0.4 (dev walk 2026-12-07, operator: «Ім'я і адреса»): the screen draws the account it deletes, the session's
    /// own, with its name and its address.
    @Test
    func theScreenDrawsTheAccountItDeletes() {
        let viewModel = DeactivateAccountScreenViewModel(clientProxy: ClientProxyMock(.init(userID: "@andrii:spiral.md", displayName: "Andrii")),
                                                         userIndicatorController: UserIndicatorControllerMock(),
                                                         spiralDeletion: .init(agentPlatformService: service, accountDeleted: { }, authenticator: authenticator))

        #expect(viewModel.context.viewState.account.id == "@andrii:spiral.md")
        #expect(viewModel.context.viewState.account.displayName == "Andrii")
    }

    /// A name that changes or loads late reaches the screen and the confirmation alike: they never name two accounts.
    @Test
    func theScreenAndTheConfirmationFollowTheAccountsProfile() async throws {
        let clientProxy = ClientProxyMock(.init(userID: "@andrii:spiral.md", displayName: nil))
        let profile = CurrentValueSubject<UserProfile, Never>(UserProfile(userID: "@andrii:spiral.md"))
        clientProxy.userProfilePublisher = profile.asCurrentValuePublisher()
        let viewModel = DeactivateAccountScreenViewModel(clientProxy: clientProxy,
                                                         userIndicatorController: UserIndicatorControllerMock(),
                                                         spiralDeletion: .init(agentPlatformService: service, accountDeleted: { }, authenticator: authenticator))
        #expect(viewModel.context.viewState.account.displayName == nil)

        let named = deferFulfillment(viewModel.context.observe(\.viewState.account)) { $0.displayName == "Andrii" }
        profile.send(UserProfile(userID: "@andrii:spiral.md", displayName: "Andrii"))
        try await named.fulfill()

        let asked = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.send(viewAction: .deactivate)
        try await asked.fulfill()
        #expect(viewModel.context.alertInfo?.message == UntranslatedL10n.screenDeactivateAccountSpiralConfirmation("\u{2068}Andrii\u{2069} (@andrii:spiral.md)"))
    }

    /// The row and the confirmation name the account alike: a name of only spaces is no name, and the ID stands alone.
    @Test
    func aBlankNameIsNoNameOnTheRowAndInTheConfirmation() async throws {
        let viewModel = DeactivateAccountScreenViewModel(clientProxy: ClientProxyMock(.init(userID: "@andrii:spiral.md", displayName: "  ")),
                                                         userIndicatorController: UserIndicatorControllerMock(),
                                                         spiralDeletion: .init(agentPlatformService: service, accountDeleted: { }, authenticator: authenticator))
        #expect(SpiralAccountRow(account: viewModel.context.viewState.account, mediaProvider: nil).name == nil)

        let asked = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.send(viewAction: .deactivate)
        try await asked.fulfill()
        #expect(viewModel.context.alertInfo?.message == UntranslatedL10n.screenDeactivateAccountSpiralConfirmation("@andrii:spiral.md"))
    }

    /// The account the screen draws is the client's that the deletion signs out.
    @Test
    func theDrawnAccountIsTheDeletingClients() {
        let clientProxy = ClientProxyMock(.init(userID: "@andrii:spiral.md", displayName: "Andrii"))
        let viewModel = DeactivateAccountScreenViewModel(clientProxy: clientProxy,
                                                         userIndicatorController: UserIndicatorControllerMock(),
                                                         spiralDeletion: .init(agentPlatformService: service, accountDeleted: { }, authenticator: authenticator))

        #expect(viewModel.context.viewState.account.id == clientProxy.userID)
        #expect(SpiralAccountRow(account: viewModel.context.viewState.account, mediaProvider: nil).name == "Andrii")
    }

    /// Bidi controls in a name can't reach past it: «(@id)» after it reads as written, even when the name tries to close
    /// the isolate itself.
    @Test
    func aNameIsIsolatedFromTheIDInTheConfirmation() {
        let overridden = DeactivateAccountScreenViewModel.accountName(displayName: "\u{202E}Mallory", userID: "@mallory:spiral.md")
        #expect(overridden == "\u{2068}Mallory\u{2069} (@mallory:spiral.md)")
        
        let closingEarly = DeactivateAccountScreenViewModel.accountName(displayName: "x\u{2069}\u{202E}", userID: "@mallory:spiral.md")
        #expect(closingEarly == "\u{2068}x\u{2069} (@mallory:spiral.md)")
        
        let everyControl = "\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}"
        #expect(DeactivateAccountScreenViewModel.accountName(displayName: "M\(everyControl)allory", userID: "@mallory:spiral.md")
            == "\u{2068}Mallory\u{2069} (@mallory:spiral.md)")
        #expect(DeactivateAccountScreenViewModel.accountName(displayName: " \(everyControl) ", userID: "@mallory:spiral.md")
            == "@mallory:spiral.md")
        #expect(DeactivateAccountScreenViewState.normalisedName("\u{2069}\u{202E}") == nil)
    }

    @Test
    func anAccountWithoutADisplayNameIsNamedByItsID() {
        #expect(DeactivateAccountScreenViewModel.accountName(displayName: nil, userID: "@alice:spiral.md") == "@alice:spiral.md")
        #expect(DeactivateAccountScreenViewModel.accountName(displayName: "  ", userID: "@alice:spiral.md") == "@alice:spiral.md")
        #expect(DeactivateAccountScreenViewModel.accountName(displayName: "Alice", userID: "@alice:spiral.md") == "\u{2068}Alice\u{2069} (@alice:spiral.md)")
    }

    @Test
    func screenAsksForNoPasswordAndListsTheAssistant() {
        #expect(context.viewState.isSpiralAccount)
        #expect(context.viewState.infoPointAssistant != nil)
    }

    @Test
    func confirmedDeletionDeletesTheAccountAndLogsOut() async throws {
        let confirm = try await confirmationAction()
        let deferred = deferFulfillment(signOuts.subject) { _ in true }
        confirm()
        try await deferred.fulfill()

        #expect(authenticator.authenticateReasonCallsCount == 1)
        #expect(service.deleteAccountCallsCount == 1)
    }

    /// 1.0.4 R1 (review round 5): the session manager is the deletion's one logout. `.accountDeactivated` made the root
    /// sign out a second time, and sign out whichever account it showed, another one if this flow had been replaced.
    @Test
    func aDeletionSignsOutOnceAndSendsTheFlowNothing() async throws {
        let confirm = try await confirmationAction()
        let deleted = deferFulfillment(signOuts.subject) { _ in true }
        let noAction = deferFailure(viewModel.actionsPublisher, timeout: .milliseconds(500)) { _ in true }
        confirm()
        try await deleted.fulfill()
        try await noAction.fulfill()

        #expect(signOuts.count == 1)
    }

    /// AGENT-PLATFORM (1.0.4): `DELETE /me` answers 200 with nothing left to erase, so a 404 is a proxy or routing
    /// failure. Taking it as «already gone» signed the person out and told them it was deleted with nothing erased.
    @Test
    func aNotFoundIsAFailureNotADeletion() async throws {
        service.deleteAccountReturnValue = .failure(.notFound)
        let confirm = try await confirmationAction()
        let deferred = deferFulfillment(context.observe(\.viewState.bindings.alertInfo)) { $0?.id == .deactivationFailed }
        let noLogout = deferFailure(signOuts.subject, timeout: .milliseconds(300)) { _ in true }
        confirm()
        try await deferred.fulfill()
        try await noLogout.fulfill()

        #expect(context.alertInfo?.message == UntranslatedL10n.screenDeactivateAccountSpiralFailed)
    }

    @Test
    func failedDeletionShowsAlertAndStaysSignedIn() async throws {
        service.deleteAccountReturnValue = .failure(.serverError(status: 503))
        let confirm = try await confirmationAction()
        let deferred = deferFulfillment(context.observe(\.viewState.bindings.alertInfo)) { $0?.id == .deactivationFailed }
        let noLogout = deferFailure(signOuts.subject, timeout: .milliseconds(300)) { _ in true }
        confirm()
        try await deferred.fulfill()
        try await noLogout.fulfill()

        #expect(context.alertInfo?.message == UntranslatedL10n.screenDeactivateAccountSpiralFailed)
    }

    @Test
    func cancelledFaceIDDeletesNothing() async throws {
        authenticator.authenticateReasonReturnValue = .cancelled
        let confirm = try await confirmationAction()
        let noLogout = deferFailure(signOuts.subject, timeout: .milliseconds(300)) { _ in true }
        confirm()
        try await noLogout.fulfill()

        #expect(service.deleteAccountCallsCount == 0)
    }

    /// Decision 112: a phone with no passcode has no owner check, so the
    /// account's handle, typed out, confirms the deletion instead.
    @Test(arguments: ["alice", "@alice", " @Alice:spiral.md "])
    func noPasscodeDeletesOnceTheHandleIsTyped(typed: String) async throws {
        authenticator.authenticateReasonReturnValue = .passcodeRequired
        let alert = try await handleConfirmation()
        #expect(alert.message == UntranslatedL10n.screenDeactivateAccountSpiralHandlePrompt("@alice"))

        let field = try #require(alert.textFields?.first)
        field.text.wrappedValue = typed
        let delete = try #require(alert.secondaryButton?.action)
        let deferred = deferFulfillment(signOuts.subject) { _ in true }
        delete()
        try await deferred.fulfill()

        #expect(service.deleteAccountCallsCount == 1)
    }

    @Test(arguments: ["bob", "", "@alice:other.org"])
    func noPasscodeAndAWrongHandleDeletesNothing(typed: String) async throws {
        authenticator.authenticateReasonReturnValue = .passcodeRequired
        let alert = try await handleConfirmation()

        let field = try #require(alert.textFields?.first)
        field.text.wrappedValue = typed
        let delete = try #require(alert.secondaryButton?.action)
        delete()

        #expect(context.alertInfo?.id == .deactivationFailed)
        #expect(context.alertInfo?.message == UntranslatedL10n.screenDeactivateAccountSpiralHandleMismatch)
        #expect(service.deleteAccountCallsCount == 0)
    }

    /// Confirms the deletion on a phone without a passcode and returns the
    /// alert that asks for the handle.
    private func handleConfirmation() async throws -> AlertInfo<DeactivateAccountScreenAlert> {
        let confirm = try await confirmationAction()
        let deferred = deferFulfillment(context.observe(\.viewState.bindings.alertInfo)) { $0?.id == .handleConfirmation }
        confirm()
        return try #require(try await deferred.fulfill())
    }
    // MARK: - The platform sync (1.0.4 R1, review A1)

    /// The SDK keeps the tokens after `DELETE /me`: the stream closes before the request, and a deletion that went
    /// through leaves it closed.
    @Test
    func theStreamClosesBeforeTheRequestAndStaysClosedAfterADeletion() async throws {
        let stub = try await PlatformSyncStreamStub()
        let sync = try await stub.platformSync(agentsService: service)
        var openWhenAsked: Int?
        service.deleteAccountClosure = {
            try? await syncEventually("the stream closes", seconds: 2) { stub.openStreams == 0 }
            openWhenAsked = stub.openStreams
            return .success(())
        }
        let viewModel = makeViewModel(platformSync: sync)

        try await delete(with: viewModel, succeeding: true)
        try await Task.sleep(for: .milliseconds(3500))

        #expect(openWhenAsked == 0)
        #expect(stub.requests.count == 1, "Nothing opens it again")
    }

    @Test
    func aFailedDeletionOpensTheStreamAgain() async throws {
        let stub = try await PlatformSyncStreamStub()
        let sync = try await stub.platformSync(agentsService: service)
        service.deleteAccountClosure = {
            try? await syncEventually("the stream closes", seconds: 2) { stub.openStreams == 0 }
            return .failure(.serverError(status: 503))
        }
        let viewModel = makeViewModel(platformSync: sync)

        try await delete(with: viewModel, succeeding: false)

        try await syncEventually("the stream opens again", seconds: 5) { stub.openStreams == 1 }
        #expect(stub.requests.count == 2)
    }

    /// The session ended while `DELETE /me` was out (a sign-out elsewhere, the account erased and the answer lost):
    /// the failure doesn't open a stream for a removed account.
    @Test
    func aFailureAfterTheSessionEndedDoesNotOpenTheStream() async throws {
        let stub = try await PlatformSyncStreamStub()
        let session = SessionFlag()
        let sync = try await stub.platformSync(agentsService: service, isSessionLive: { session.isLive })
        service.deleteAccountClosure = {
            session.isLive = false
            return .failure(.transport(underlying: URLError(.networkConnectionLost)))
        }
        let viewModel = makeViewModel(platformSync: sync)

        try await delete(with: viewModel, succeeding: false)
        try await Task.sleep(for: .milliseconds(3500))

        #expect(stub.openStreams == 0)
        #expect(stub.requests.count == 1)
    }

    private func makeViewModel(platformSync: PlatformSync) -> DeactivateAccountScreenViewModel {
        DeactivateAccountScreenViewModel(clientProxy: ClientProxyMock(.init(userID: "@alice:spiral.md")),
                                         userIndicatorController: UserIndicatorControllerMock(),
                                         spiralDeletion: .init(agentPlatformService: service,
                                                               platformSync: platformSync,
                                                               accountDeleted: { [signOuts] in signOuts.record() },
                                                               authenticator: authenticator))
    }

    /// Confirms the deletion and waits for its end: the logout, or the failure's alert.
    private func delete(with viewModel: DeactivateAccountScreenViewModel, succeeding: Bool) async throws {
        let shown = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.send(viewAction: .deactivate)
        try await shown.fulfill()
        let confirm = try #require(viewModel.context.alertInfo?.primaryButton.action)
        if succeeding {
            let ended = deferFulfillment(signOuts.subject) { _ in true }
            confirm()
            try await ended.fulfill()
        } else {
            let failed = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0?.id == .deactivationFailed }
            confirm()
            try await failed.fulfill()
        }
    }
}

/// The deletion's sign-outs (`SpiralAccountDeletion.accountDeleted`).
@MainActor
private final class SignOuts {
    private(set) var count = 0
    let subject = PassthroughSubject<Void, Never>()

    func record() {
        count += 1
        subject.send(())
    }
}

/// Whether the session still stands, as the test says.
@MainActor
private final class SessionFlag {
    var isLive = true
}
