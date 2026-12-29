//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, docs/DESIGNS/age-signal-check.md §§ 5, 12, 13): the closed app: what the root shows and drops while
// it is closed, what comes back when it opens, and what a person can still do with their accounts.
//

import Combine
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct SpiralNoticeScreenTests {
    private let store = FakeAgeStore()
    private let navigationRootCoordinator = NavigationRootCoordinator()
    private let callbacks = PassthroughSubject<UserSessionManagerCallback, Never>()
    private let sessions: CurrentValueSubject<[UserSessionProtocol], Never>
    private let userSessionManager: UserSessionManagerMock
    private let clientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org", deviceID: "ALICE"))
    private let userSession: UserSessionMock
    private let callKitService = CallKitServiceMock(.init())
    private let indicators = IndicatorRecorder()
    private var userIndicatorController: UserIndicatorControllerMock {
        indicators.controller
    }

    private let signOutQuestion = SignOutQuestionStub()
    private let targetContext = Target.Context.mock
    
    init() {
        clientProxy.userPresenceForReturnValue = .failure(.forbiddenAccess)
        let userSession = UserSessionMock(.init(clientProxy: clientProxy))
        self.userSession = userSession
        sessions = .init([userSession])
        userSessionManager = UserSessionManagerMock(.init(sessions: [userSession], callbacksPublisher: callbacks.eraseToAnyPublisher()))
        userSessionManager.sessionsPublisher = sessions.asCurrentValuePublisher()
        userSessionManager.userIDs = ["@alice:matrix.org"]
        userSessionManager.sessionForClosure = { [sessions] userID in sessions.value.first { $0.clientProxy.userID == userID } }
    }
    
    // MARK: - The root
    
    @Test("A launch that finds the app closed shows the notice before anything else, and a restored account doesn't replace it")
    func closedAtLaunch() {
        let root = makeRoot(makeService(.refused))
        #expect(isNoticeShown)
        
        callbacks.send(.didRestoreSession(userID: "@alice:matrix.org"))
        root.handleAppRoute(.authentication, animated: false)
        #expect(isNoticeShown)
        #expect(root.userSessionFlowCoordinator == nil)
        #expect(root.authenticationFlowCoordinator == nil)
    }
    
    @Test("With no reason to close, the notice never shows")
    func openAtLaunch() {
        let root = makeRoot(makeService(nil))
        #expect(navigationRootCoordinator.rootCoordinator == nil)
        callbacks.send(.didRestoreSession(userID: "@alice:matrix.org"))
        #expect(root.userSessionFlowCoordinator != nil)
        #expect(root.noticeFlowCoordinator == nil)
    }
    
    @Test("Links, notification taps and shares are dropped by a closed app, and aren't replayed once it opens")
    func routesAreDropped() async throws {
        let service = makeService(.refused)
        let root = makeRoot(service)
        callbacks.send(.didRestoreSession(userID: "@alice:matrix.org"))
        
        root.handleAppRoute(.room(roomID: "1", via: []), userID: "@alice:matrix.org", awaitsRoom: true, animated: false) // A notification.
        root.handleAppRoute(.userProfile(userID: "@bob:matrix.org"), animated: false) // A link.
        root.handleAppRoute(.share(.text(roomID: nil, text: "Hello")), animated: false)
        try root.handleAppRoute(.inviteLink(#require(SpiralInviteLink(token: "Qz8Hf72Kd91"))), animated: false)
        root.handleAppRoute(.roomList, animated: false)
        root.handleCallBack(.room(roomID: "1", isVoiceCall: true), animated: false)
        
        #expect(isNoticeShown)
        #expect(root.pendingAppRoute == nil)
        #expect(clientProxy.roomsToAwait.isEmpty)
        
        _ = await service.checkAgain()
        #expect(root.shownUserID == "@alice:matrix.org")
        #expect(clientProxy.roomsToAwait.isEmpty)
    }
    
    @Test("A call answered in a closed app ends")
    func callIsDropped() {
        let root = makeRoot(makeService(.refused))
        root.handleAppRoute(.call(roomID: "1", isVoiceCall: true), userID: "@alice:matrix.org", awaitsRoom: false, animated: false)
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == ["1"])
    }
    
    @Test("Closing while the chats are shown stops the account's flow; opening shows it again")
    func closesAndOpens() async {
        let service = makeService(nil)
        let root = makeRoot(service)
        callbacks.send(.didRestoreSession(userID: "@alice:matrix.org"))
        #expect(root.shownUserID == "@alice:matrix.org")
        
        store.ageAnswer = FakeAgeStore.minor
        await service.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
        #expect(isNoticeShown)
        #expect(root.userSessionFlowCoordinator == nil)
        
        store.ageAnswer = FakeAgeStore.adult
        _ = await service.checkAgain()
        #expect(root.shownUserID == "@alice:matrix.org")
        #expect(root.noticeFlowCoordinator == nil)
    }
    
    @Test("Opened before its accounts are restored, the root waits for the first of them")
    func opensBeforeTheRestore() async {
        signOutAll()
        userSessionManager.userIDs = ["@alice:matrix.org"] // Still restoring.
        let service = makeService(.refused)
        let root = makeRoot(service)
        _ = await service.checkAgain()
        #expect(isNoticeShown)
        
        userSessionManager.activeSession = userSession
        sessions.send([userSession])
        callbacks.send(.didRestoreSession(userID: "@alice:matrix.org"))
        #expect(root.shownUserID == "@alice:matrix.org")
    }
    
    @Test("Nobody signed in: refused before creating an account, the notice shows; an adult's answer brings the sign-in back")
    func refusedWithoutAnAccount() async {
        signOutAll()
        let service = makeService(nil)
        let root = makeRoot(service)
        root.handleAppRoute(.authentication, animated: false)
        #expect(root.authenticationFlowCoordinator != nil)
        
        store.ageAnswer = FakeAgeStore.minor
        _ = await service.check(.createAccount)
        #expect(isNoticeShown)
        #expect(root.authenticationFlowCoordinator == nil)
        #expect(targetContext.statePublisher.value.authenticationHomeserver == nil)
        
        store.ageAnswer = FakeAgeStore.adult
        _ = await service.checkAgain()
        #expect(root.authenticationFlowCoordinator != nil)
        #expect(!isNoticeShown)
    }
    
    @Test("Signing in to export or delete ends on the notice with the card, never in the chats; so does going back")
    func signInToExportOrDelete() throws {
        signOutAll()
        let root = makeRoot(makeService(.refused))
        let viewModel = try #require(root.noticeFlowCoordinator?.viewModel)
        #expect(viewModel.state.accounts.isEmpty)
        
        viewModel.context.send(viewAction: .signIn)
        #expect(root.authenticationFlowCoordinator != nil)
        root.handleAuthenticationFlowAction(.cancelAddingAccount)
        #expect(isNoticeShown)
        
        root.noticeFlowCoordinator?.viewModel.context.send(viewAction: .signIn)
        userSessionManager.addNewSessionClosure = { [sessions, userSessionManager] session in
            userSessionManager.userIDs = [session.clientProxy.userID]
            userSessionManager.activeSession = session
            sessions.send([session])
        }
        root.handleAuthenticationFlowAction(.signInComplete(userSession: userSession))
        #expect(isNoticeShown)
        #expect(root.userSessionFlowCoordinator == nil)
        #expect(root.noticeFlowCoordinator?.viewModel.state.accounts.map(\.userID) == ["@alice:matrix.org"])
    }
    
    // MARK: - The accounts
    
    @Test("A session the server ended is found without a sync: the account goes, and the notice offers the sign-in")
    func endedSession() async throws {
        let root = makeRoot(makeService(.refused))
        for _ in 0..<200 where !clientProxy.userPresenceForCalled {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(clientProxy.userPresenceForReceivedUserID == "@alice:matrix.org")
        
        // What the session manager does with the SDK's word that the token is revoked.
        signOutAll()
        callbacks.send(.willRemoveAccount(userID: "@alice:matrix.org"))
        callbacks.send(.didRemoveAccount(userID: "@alice:matrix.org",
                                         error: .remoteLogout(.init(userProfile: .init(userID: "@alice:matrix.org"), unreadCount: 0, mediaProvider: MediaProviderMock(.init())))))
        #expect(isNoticeShown)
        #expect(root.noticeFlowCoordinator?.viewModel.state.accounts.isEmpty == true)
        #expect(root.remoteLogoutFlowCoordinator != nil, "the notice isn't told the account was signed out") // AGENT-PLATFORM (1.0.5, Q9)
    }
    
    @Test("Export, delete and sign-out are reached from the notice with no sync running")
    func exportDeleteSignOut() async throws {
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(true)
        let platform = AgentPlatformServiceMock()
        platform.listVoiceSessionsCursorReturnValue = .success(.init(sessions: [], nextCursor: nil))
        userSession.agentPlatformService = platform
        let root = makeRoot(makeService(.refused))
        let context = try #require(root.noticeFlowCoordinator?.viewModel.context)
        let stack = try #require(navigationRootCoordinator.rootCoordinator as? NavigationStackCoordinator)
        
        context.send(viewAction: .exportData(userID: "@alice:matrix.org"))
        #expect(stack.stackCoordinators.last is YourDataScreenCoordinator)
        stack.pop()
        
        context.send(viewAction: .deleteAccount(userID: "@alice:matrix.org"))
        #expect(stack.stackCoordinators.last is DeactivateAccountScreenCoordinator)
        stack.pop()
        
        // AGENT-PLATFORM (1.0.5, Q9): with another verified device, upstream's confirmation sheet, as from Settings.
        context.send(viewAction: .signOut(userID: "@alice:matrix.org"))
        for _ in 0..<200 where signOutSheetViewModel(on: stack) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let sheet = try #require(signOutSheetViewModel(on: stack))
        #expect(sheet.context.viewState.mode == .confirmationOnly)
        #expect(sheet.context.viewState.title == UntranslatedL10n.screenSignoutConfirmationDialogTitleSpiral)
        #expect(sheet.context.viewState.account == nil)
        #expect(navigationRootCoordinator.alertInfo == nil)
        #expect(!userSessionManager.signOutUserIDLeavesAnywayCalled)
        sheet.context.send(viewAction: .logout)
        #expect(stack.sheetCoordinator == nil)
        for _ in 0..<200 where !userSessionManager.signOutUserIDLeavesAnywayCalled {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(userSessionManager.signOutUserIDLeavesAnywayReceivedArguments?.userID == "@alice:matrix.org")
        #expect(!clientProxy.resumeServicesCalled)
    }
    
    // AGENT-PLATFORM (1.0.5): the manager mock asks as the manager does when the server can't be told.
    @Test("With no server the notice asks too: staying leaves it as it was, leaving signs out", arguments: [false, true])
    func signOutWithNoServerAsks(leavesAnyway: Bool) async throws {
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(true)
        let (isSignedOut, finishSignOut) = AsyncStream<Void>.makeStream()
        let answers = PassthroughSubject<Bool, Never>()
        userSessionManager.signOutUserIDLeavesAnywayClosure = { _, asks in
            let leaves = await asks()
            answers.send(leaves)
            guard leaves else { return }
            for await _ in isSignedOut {
                break
            }
        }
        signOutQuestion.waits = true
        let root = makeRoot(makeService(.refused))
        let stack = try #require(navigationRootCoordinator.rootCoordinator as? NavigationStackCoordinator)
        root.noticeFlowCoordinator?.viewModel.context.send(viewAction: .signOut(userID: "@alice:matrix.org"))
        try await eventually { signOutSheetViewModel(on: stack) != nil }
        try #require(signOutSheetViewModel(on: stack)).context.send(viewAction: .logout)
        #expect(indicators.isLoading)
        try await eventually { signOutQuestion.askedCount == 1 }
        #expect(signOutQuestion.askedUserIDs == ["@alice:matrix.org"])
        #expect(!indicators.isLoading, "«Loading…» over the question")
        
        let answered = deferFulfillment(answers) { $0 == leavesAnyway }
        signOutQuestion.give(leavesAnyway)
        try await answered.fulfill()
        #expect(indicators.isLoading == leavesAnyway)
        finishSignOut.yield()
        try await eventually { !indicators.isLoading }
        #expect(!indicators.isLoading)
        #expect(isNoticeShown)
        #expect(!userSessionManager.logoutUserIDCalled)
    }
    
    // AGENT-PLATFORM (1.0.5): with nothing syncing behind the notice, the SDK has asked for no devices yet.
    @Test("A closed app opened offline can be signed out of too", arguments: [false, true])
    func signOutOfAClosedAppOpenedOffline(leavesAnyway: Bool) async throws {
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .failure(.sdkError(ClientProxySignOutAnswerTests.offline))
        clientProxy.canReachServerReturnValue = false
        userSessionManager.logoutUserIDClosure = { _ in }
        signOutQuestion.answer = leavesAnyway
        let root = makeRoot(makeService(.refused))
        
        root.noticeFlowCoordinator?.viewModel.context.send(viewAction: .signOut(userID: "@alice:matrix.org"))
        try await eventually { signOutQuestion.askedCount == 1 && userSessionManager.logoutUserIDCalled == leavesAnyway }
        try await eventually { !indicators.isLoading }
        
        #expect(signOutQuestion.askedCount == 1)
        #expect(signOutQuestion.saidOnlyDeviceUnknown == [true])
        #expect(userSessionManager.logoutUserIDReceivedInvocations == (leavesAnyway ? ["@alice:matrix.org"] : []))
        #expect(!userSessionManager.signOutUserIDLeavesAnywayCalled, "it would ask again")
        #expect(navigationRootCoordinator.alertInfo == nil)
        #expect(!indicators.isLoading)
        #expect(isNoticeShown)
    }
    
    @Test("From the closed app too, a server back by the answer that says this is the only device brings its warning")
    func theClosedAppWarnsOfTheOnlyDevice() async throws {
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .failure(.sdkError(ClientProxySignOutAnswerTests.offline))
        clientProxy.canReachServerReturnValue = false
        clientProxy.secureBackupController = SecureBackupControllerMock(.init(recoveryState: .enabled, keyBackupState: .enabled))
        signOutQuestion.waits = true
        let root = makeRoot(makeService(.refused))
        let stack = try #require(navigationRootCoordinator.rootCoordinator as? NavigationStackCoordinator)
        root.noticeFlowCoordinator?.viewModel.context.send(viewAction: .signOut(userID: "@alice:matrix.org"))
        try await eventually { signOutQuestion.askedCount == 1 }
        
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(false)
        signOutQuestion.give(true)
        try await eventually { signOutSheetViewModel(on: stack) != nil }
        
        #expect(try #require(signOutSheetViewModel(on: stack)).context.viewState.mode == .saveRecoveryKey)
        #expect(!userSessionManager.logoutUserIDCalled && !userSessionManager.signOutUserIDLeavesAnywayCalled)
        #expect(signOutQuestion.askedCount == 1)
        #expect(!indicators.isLoading)
    }
    
    @Test("The app closes while the sign-out's question is up: the notice isn't left under «Loading…»")
    func theAppClosesDuringTheSignOutQuestion() async throws {
        let isAsked = PassthroughSubject<Void, Never>()
        userSessionManager.signOutUserIDLeavesAnywayClosure = { _, asks in
            _ = await asks()
            isAsked.send(())
        }
        signOutQuestion.waits = true
        let service = makeService(nil)
        let root = makeRoot(service)
        callbacks.send(.didRestoreSession(userID: "@alice:matrix.org"))
        root.handleUserSessionFlowAction(.logout)
        try await eventually { signOutQuestion.askedCount == 1 }
        
        store.ageAnswer = FakeAgeStore.minor
        await service.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
        #expect(isNoticeShown)
        let finished = deferFulfillment(isAsked) { true }
        signOutQuestion.give(true)
        try await finished.fulfill()
        try await eventually { !indicators.isLoading }
        
        #expect(!indicators.isLoading, "the notice can't be used until a relaunch")
        #expect(isNoticeShown)
    }
    
    @Test("With two accounts, the sign-out names the one whose card was tapped", arguments: [true, false])
    func signOutAlertNamesTheAccount(hasOtherVerifiedDevice: Bool) async throws {
        let bobClientProxy = ClientProxyMock(.init(userID: "@bob:matrix.org", displayName: "Bob"))
        bobClientProxy.userPresenceForReturnValue = .failure(.forbiddenAccess)
        bobClientProxy.hasDevicesToVerifyAgainstReturnValue = .success(hasOtherVerifiedDevice)
        bobClientProxy.secureBackupController = SecureBackupControllerMock(.init(recoveryState: .enabled, keyBackupState: .unknown))
        userSessionManager.userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        sessions.send([userSession, UserSessionMock(.init(clientProxy: bobClientProxy))])
        let root = makeRoot(makeService(.refused))
        
        let stack = try #require(navigationRootCoordinator.rootCoordinator as? NavigationStackCoordinator)
        
        root.noticeFlowCoordinator?.viewModel.context.send(viewAction: .signOut(userID: "@bob:matrix.org"))
        if hasOtherVerifiedDevice { // AGENT-PLATFORM (1.0.5, Q9): the confirmation sheet's account row.
            for _ in 0..<200 where signOutSheetViewModel(on: stack) == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            let viewState = try #require(signOutSheetViewModel(on: stack)).context.viewState
            #expect(viewState.mode == .confirmationOnly)
            #expect(viewState.account?.id == "@bob:matrix.org")
            return
        }
        for _ in 0..<200 where navigationRootCoordinator.alertInfo == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(navigationRootCoordinator.alertInfo?.message == "\u{2068}Bob\u{2069} (@bob:matrix.org)\n\n" + L10n.screenSignoutKeyBackupDisabledSubtitle)
    }
    
    /// AGENT-PLATFORM (1.0.5, Q9): the view model of the sign-out sheet over the notice, if it shows.
    private func signOutSheetViewModel(on stack: NavigationStackCoordinator) -> SecureBackupLogoutConfirmationScreenViewModel? {
        let sheet = stack.sheetCoordinator as? NavigationStackCoordinator
        let screen = sheet?.rootCoordinator as? SecureBackupLogoutConfirmationScreenCoordinator
        return screen.flatMap { Mirror(reflecting: $0).descendant("viewModel") as? SecureBackupLogoutConfirmationScreenViewModel }
    }
    
    @Test("A deleted account's page goes, and so does the «Please wait…» that its deletion left up")
    func deletedAccountLeavesNothingUp() throws {
        let root = makeRoot(makeService(.refused))
        let stack = try #require(navigationRootCoordinator.rootCoordinator as? NavigationStackCoordinator)
        root.noticeFlowCoordinator?.viewModel.context.send(viewAction: .deleteAccount(userID: "@alice:matrix.org"))
        #expect(stack.stackCoordinators.last is DeactivateAccountScreenCoordinator)
        let retractions = userIndicatorController.retractAllIndicatorsCallsCount
        
        signOutAll()
        callbacks.send(.didRemoveAccount(userID: "@alice:matrix.org", error: nil))
        #expect(stack.stackCoordinators.isEmpty)
        #expect(userIndicatorController.retractAllIndicatorsCallsCount == retractions + 1)
    }
    
    // MARK: - «Check again»
    
    @Test("«Check again» with no answer says so and offers another try; an answer says nothing more")
    func checkAgainAlert() async throws {
        var isAnswered = false
        let viewModel = SpiralNoticeScreenViewModel(closedReasonPublisher: .init(.refused), accountsPublisher: .init([]), supportURL: nil) { isAnswered }
        
        let failed = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.send(viewAction: .checkAgain)
        #expect(viewModel.state.isChecking)
        try await failed.fulfill()
        #expect(viewModel.state.bindings.alertInfo?.title == UntranslatedL10n.screenAgeCheckFailed)
        #expect(!viewModel.state.isChecking)
        
        // Still no answer: said again, but not before the first alert has closed (SwiftUI would drop it).
        var tryAgain = viewModel.state.bindings.alertInfo?.primaryButton.action
        viewModel.state.bindings.alertInfo = nil
        let failedAgain = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        let start = ContinuousClock.now
        tryAgain?()
        try await failedAgain.fulfill()
        #expect(ContinuousClock.now - start >= SpiralNoticeScreenViewModel.alertClosingTime)
        
        isAnswered = true
        tryAgain = viewModel.state.bindings.alertInfo?.primaryButton.action
        viewModel.state.bindings.alertInfo = nil
        tryAgain?()
        #expect(viewModel.state.isChecking)
        let answered = deferFulfillment(viewModel.context.observe(\.viewState.isChecking)) { !$0 }
        try await answered.fulfill()
        #expect(viewModel.state.bindings.alertInfo == nil)
    }
    
    // MARK: - The start screen
    
    @Test("Create account asks before the web page opens, and a minor never reaches it")
    func createAccountIsChecked() async throws {
        let service = makeService(nil)
        let viewModel = makeStartScreen(service)
        var actions = [AuthenticationStartScreenViewModelAction]()
        let cancellable = viewModel.actions.sink { actions.append($0) }
        defer { cancellable.cancel() }
        
        store.ageAnswer = .error
        let failed = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0?.id == .notChecked }
        viewModel.context.send(viewAction: .register)
        try await failed.fulfill()
        #expect(viewModel.state.bindings.alertInfo?.title == UntranslatedL10n.screenAgeCheckFailed)
        #expect(!service.isClosed)
        
        store.ageAnswer = FakeAgeStore.minor
        let closed = deferFulfillment(service.closedReasonPublisher) { $0 == .refused }
        viewModel.context.send(viewAction: .register)
        try await closed.fulfill()
        try await Task.sleep(for: .milliseconds(100))
        #expect(actions.isEmpty)
    }
    
    @Test("Create account, Sign in and QR go on for an adult, asked once", arguments: [AuthenticationStartScreenViewAction.register, .login, .loginWithQR])
    func adultGoesOn(viewAction: AuthenticationStartScreenViewAction) async throws {
        let viewModel = makeStartScreen(makeService(nil))
        let deferred = deferFulfillment(viewModel.actions) { _ in true }
        viewModel.context.send(viewAction: viewAction)
        try await deferred.fulfill()
        #expect(store.ageQuestions == 1)
    }
    
    @Test("In a closed app the sign-in isn't checked, and offers no new account")
    func signInToAClosedApp() async throws {
        let viewModel = makeStartScreen(makeService(.refused))
        #expect(!viewModel.state.showCreateAccountButton)
        let deferred = deferFulfillment(viewModel.actions) { _ in true }
        viewModel.context.send(viewAction: .login)
        try await deferred.fulfill()
        #expect(store.lawQuestions == 0)
    }
    
    // MARK: - The log
    
    @Test("What closes the app isn't in the log")
    func logsNoReason() async throws {
        let log = try await LogCapture.text {
            let service = makeService(nil)
            let root = makeRoot(service)
            callbacks.send(.didRestoreSession(userID: "@alice:matrix.org"))
            store.ageAnswer = FakeAgeStore.minor
            await service.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
            root.noticeFlowCoordinator?.viewModel.context.send(viewAction: .checkAgain)
            store.ageAnswer = FakeAgeStore.adult
            _ = await service.checkAgain()
        }
        for word in ["agecheck", "agestore", "agerecord", "adult", "minor", "under 18", "refused", "notshared", "declared", "law"] {
            #expect(!log.localizedCaseInsensitiveContains(word), "«\(word)» in: \(log)")
        }
    }
    
    // MARK: - Helpers
    
    private var isNoticeShown: Bool {
        (navigationRootCoordinator.rootCoordinator as? NavigationStackCoordinator)?.rootCoordinator is SpiralNoticeScreenCoordinator
    }
    
    private func makeService(_ reason: SpiralAgeClosedReason?) -> AgeCheckService {
        AgeCheckService(store: store, recordStore: .temporary(reason.map { .closed(reason: $0) }))
    }
    
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    
    private func signOutAll() {
        userSessionManager.userIDs = []
        userSessionManager.activeSession = nil
        sessions.send([])
    }
    
    private func makeRoot(_ service: AgeCheckService) -> RootFlowCoordinator {
        let appMediator = AppMediatorMock(.init())
        (appMediator.windowManager as? WindowManagerMock)?.mainWindow = UIWindow()
        return RootFlowCoordinator(navigationRootCoordinator: navigationRootCoordinator,
                                   userSessionManager: userSessionManager,
                                   callKitService: callKitService,
                                   appLockService: AppLockServiceMock(),
                                   bugReportService: BugReportServiceMock(.init()),
                                   appMediator: appMediator,
                                   appSettings: .volatile(),
                                   appHooks: AppHooks(),
                                   analyticsService: AnalyticsServiceMock(.init()),
                                   userIndicatorController: userIndicatorController,
                                   targetContext: targetContext,
                                   ageCheckService: service,
                                   signOutQuestion: signOutQuestion)
    }
    
    /// With no provider of its own, so that each button's action comes out as it is.
    private func makeStartScreen(_ service: AgeCheckService) -> AuthenticationStartScreenViewModel {
        let appSettings = AppSettings.volatile()
        appSettings.override(accountProviders: appSettings.accountProviders,
                             allowOtherAccountProviders: true,
                             hideBrandChrome: false,
                             pushGatewayBaseURL: appSettings.pushGatewayBaseURL,
                             oAuthRedirectURL: appSettings.oAuthRedirectURL,
                             oAuthClientURIPath: appSettings.oAuthClientURIPath,
                             websiteURL: appSettings.websiteURL,
                             logoURL: appSettings.logoURL,
                             copyrightURL: appSettings.copyrightURL,
                             acceptableUseURL: appSettings.acceptableUseURL,
                             privacyURL: appSettings.privacyURL,
                             encryptionURL: appSettings.encryptionURL,
                             deviceVerificationURL: appSettings.deviceVerificationURL,
                             chatBackupDetailsURL: appSettings.chatBackupDetailsURL,
                             identityPinningViolationDetailsURL: appSettings.identityPinningViolationDetailsURL,
                             historySharingDetailsURL: appSettings.historySharingDetailsURL,
                             bugReportApplicationID: appSettings.bugReportApplicationID,
                             analyticsTermsURL: appSettings.analyticsTermsURL,
                             bundledMapTilerConfiguration: appSettings.bundledMapTilerConfiguration)
        let authenticationService = AuthenticationService(userSessionManager: UserSessionManagerMock(.init()),
                                                          encryptionKeyProvider: EncryptionKeyProvider(),
                                                          clientFactory: ClientFactoryMock(.init()),
                                                          appSettings: appSettings,
                                                          appHooks: AppHooks(),
                                                          targetContext: .mock)
        return AuthenticationStartScreenViewModel(authenticationService: authenticationService,
                                                  isAddingAccount: service.isClosed,
                                                  appSettings: appSettings,
                                                  userIndicatorController: UserIndicatorControllerMock(),
                                                  ageCheckService: service)
    }
}
