//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): a sign-out the server couldn't be told of was only logged and the phone's data went, so the
// device stayed signed in on the server and nobody heard it. Now the person is asked first, and may stay.

import Combine
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct SignOutWithoutServerTests {
    private static let alice = "@alice:matrix.org"
    private static let bob = "@bob:matrix.org"
    
    private let userSessionStore = UserSessionStoreMock()
    private let notificationManager = NotificationManagerMock()
    private let recents = IsolatedRecents()
    private let aliceClientProxy = ClientProxyMock(.init(userID: alice, roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(.mockRooms)))))
    private let bobClientProxy = ClientProxyMock(.init(userID: bob, roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(.mockRooms)))))
    private let aliceNotifications = NotificationServiceMock(.init())
    private let bobNotifications = NotificationServiceMock(.init())
    private let aliceLiveLocations = LiveLocationServiceMock(.init())
    private let aliceSession: UserSessionMock
    private let bobSession: UserSessionMock
    private let question = SignOutQuestionStub()
    private let indicators = IndicatorRecorder()
    
    init() {
        aliceSession = UserSessionMock(.init(clientProxy: aliceClientProxy, liveLocationService: aliceLiveLocations, notificationService: aliceNotifications))
        userSessionStore.userIDs = []
        bobSession = UserSessionMock(.init(clientProxy: bobClientProxy, notificationService: bobNotifications))
    }
    
    // MARK: - The server can't be reached
    
    @Test("With no server the person is asked before anything stops, and staying leaves the account as it was")
    func stayingLeavesTheAccountAsItWas() async throws {
        aliceClientProxy.canReachServerReturnValue = false
        let manager = makeManager()
        let callbacks = CallbackRecorder(manager)
        
        await manager.signOut(userID: Self.alice) { await question.ask() }
        
        #expect(question.askedCount == 1)
        #expect(callbacks.values.isEmpty, "the flow showing the account was told to stop")
        #expect(!aliceClientProxy.logoutCalled)
        #expect(!aliceClientProxy.pauseServicesCalled, "the sync stopped")
        #expect(!aliceNotifications.tearDownCalled, "the pushes were turned off")
        #expect(!aliceLiveLocations.stopAllLiveLocationsCalled)
        #expect(!userSessionStore.logoutUserIDCalled, "the phone's data went")
        #expect(manager.session(for: Self.alice) as? UserSessionMock === aliceSession)
        #expect(manager.userIDs == [Self.alice, Self.bob])
        // Its next auth error is the server's own sign-out again, not the one the person called off.
        let removed = deferFulfillment(manager.callbacksPublisher) {
            if case .didRemoveAccount(Self.alice, let error) = $0 { error?.isRemoteLogout == true } else { false }
        }
        aliceSession.callbacks.send(.didReceiveAuthError)
        try await removed.fulfill()
    }
    
    @Test("Signing out anyway does what a sign-out does, once, and only to that account")
    func leavingAnywaySignsOutThatAccount() async {
        aliceClientProxy.canReachServerReturnValue = false
        let manager = makeManager()
        let callbacks = CallbackRecorder(manager)
        question.answer = true
        
        await manager.signOut(userID: Self.alice) { await question.ask() }
        
        #expect(question.askedCount == 1, "asked again for the same server")
        #expect(callbacks.values == [.willRemoveAccount(userID: Self.alice), .didRemoveAccount(userID: Self.alice, error: nil)])
        #expect(aliceClientProxy.logoutCallsCount == 1)
        #expect(aliceNotifications.tearDownCallsCount == 1)
        #expect(userSessionStore.logoutUserIDReceivedInvocations == [Self.alice])
        #expect(manager.userIDs == [Self.bob])
        #expect(!bobClientProxy.pauseServicesCalled && !bobClientProxy.logoutCalled && !bobNotifications.tearDownCalled)
    }
    
    @Test("A server that is told asks nothing")
    func aServerThatIsToldAsksNothing() async {
        let manager = makeManager()
        
        await manager.signOut(userID: Self.alice) { await question.ask() }
        
        #expect(question.askedCount == 0)
        #expect(manager.userIDs == [Self.bob])
    }
    
    @Test("A server that doesn't answer is waited for only so long", .timeLimit(.minutes(1)))
    func aSilentServerIsWaitedForOnlySoLong() async {
        aliceClientProxy.canReachServerClosure = {
            try? await Task.sleep(for: .seconds(600))
            return true
        }
        let manager = makeManager(signOutAnswerTimeout: .milliseconds(100))
        
        await manager.signOut(userID: Self.alice) { await question.ask() }
        
        #expect(question.askedCount == 1)
        #expect(manager.userIDs == [Self.alice, Self.bob])
    }
    
    // MARK: - Something else removes the account meanwhile
    
    @Test("The server ends the session while it is being asked: the account goes as the person wanted, unasked and untold")
    func theServerEndsTheSessionDuringTheRequest() async throws {
        let (answered, answer) = AsyncStream<Void>.makeStream()
        aliceClientProxy.canReachServerClosure = {
            for await _ in answered {
                break
            }
            return false
        }
        let manager = makeManager()
        let callbacks = CallbackRecorder(manager)
        let signOut = Task { await manager.signOut(userID: Self.alice) { await question.ask() } }
        try await eventually { aliceClientProxy.canReachServerCalled }
        
        aliceSession.callbacks.send(.didReceiveAuthError)
        try await eventually { manager.userIDs == [Self.bob] }
        answer.yield()
        await signOut.value
        
        #expect(question.askedCount == 0, "asked about an account already gone")
        #expect(callbacks.values == [.willRemoveAccount(userID: Self.alice), .didRemoveAccount(userID: Self.alice, error: nil)])
        #expect(aliceClientProxy.logoutCallsCount == 1)
        #expect(manager.userIDs == [Self.bob])
    }
    
    @Test("A forgotten PIN signs out every account, the one whose question is up too")
    func aForgottenPINNeedsNoAnswer() async throws {
        aliceClientProxy.canReachServerReturnValue = false
        let manager = makeManager()
        question.waits = true
        let signOut = Task { await manager.signOut(userID: Self.alice) { await question.ask() } }
        try await eventually { question.askedCount == 1 }
        // The root withdraws its question, which answers that the person stays.
        let withdrawal = manager.callbacksPublisher.sink { if $0 == .willRemoveAccount(userID: Self.alice) { question.give(false) } }
        
        await manager.logoutAll()
        await signOut.value
        withdrawal.cancel()
        
        #expect(manager.userIDs.isEmpty)
        #expect(userSessionStore.logoutUserIDReceivedInvocations.sorted() == [Self.alice, Self.bob])
    }
    
    @Test("A sign-out nobody is asked about never asks")
    func otherSignOutsNeverAsk() async {
        aliceClientProxy.canReachServerReturnValue = false
        let manager = makeManager()
        
        await manager.logout(userID: Self.alice) // An account deleted.
        
        #expect(!aliceClientProxy.canReachServerCalled)
        #expect(manager.userIDs == [Self.bob])
    }
    
    // MARK: - The root
    
    @Test("From Settings with no server: the account's flow stays through the question and after staying")
    func theRootKeepsTheFlow() async throws {
        aliceClientProxy.canReachServerReturnValue = false
        let manager = makeManager()
        let navigationRootCoordinator = NavigationRootCoordinator()
        let callKitService = CallKitServiceMock(.init())
        let root = makeRoot(manager, navigationRootCoordinator, callKitService: callKitService)
        root.handleAppRoute(.roomList, animated: false)
        let flow = try #require(root.userSessionFlowCoordinator)
        question.waits = true
        
        root.handleUserSessionFlowAction(.logout)
        try await eventually { question.askedCount == 1 }
        #expect(question.askedUserIDs == [Self.alice])
        #expect(question.namedAccounts == [true], "two accounts on the phone, and the question doesn't say which")
        #expect(root.userSessionFlowCoordinator === flow)
        question.give(false)
        try await Task.sleep(for: .milliseconds(200))
        
        #expect(root.userSessionFlowCoordinator === flow, "the account's flow was stopped")
        #expect(!callKitService.tearDownCallSessionForRoomIDCalled, "a call would have ended")
        #expect(!(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator))
        #expect(manager.userIDs == [Self.alice, Self.bob])
        #expect(!indicators.isLoading)
        
        // Asked again later, it asks again.
        root.handleUserSessionFlowAction(.logout)
        try await eventually { question.askedCount == 2 }
        question.give(true)
        try await eventually { root.shownUserID == Self.bob }
        #expect(manager.userIDs == [Self.bob])
        #expect(root.shownUserID == Self.bob)
        try await eventually { !indicators.isLoading }
        #expect(!indicators.isLoading)
    }
    
    @Test("The last account signs out anyway: the sign-in shows with no «Loading…» over it")
    func theLoadingGoesWithTheLastAccount() async throws {
        aliceClientProxy.canReachServerReturnValue = false
        let manager = makeManager(sessions: [aliceSession])
        let root = makeRoot(manager, NavigationRootCoordinator())
        root.handleAppRoute(.roomList, animated: false)
        question.answer = true
        
        root.handleUserSessionFlowAction(.logout)
        #expect(indicators.isLoading)
        try await eventually { root.authenticationFlowCoordinator != nil && !indicators.isLoading }
        
        #expect(root.authenticationFlowCoordinator != nil)
        #expect(!indicators.isLoading)
    }
    
    @Test("While the other accounts restore, the placeholder keeps «Loading…», and the first one restored takes it away")
    func theLoadingStaysWithThePlaceholder() async throws {
        aliceClientProxy.canReachServerReturnValue = false
        userSessionStore.userIDs = [Self.bob] // Signed in, not restored yet.
        let manager = makeManager(sessions: [aliceSession])
        let navigationRootCoordinator = NavigationRootCoordinator()
        let root = makeRoot(manager, navigationRootCoordinator)
        root.handleAppRoute(.roomList, animated: false)
        question.answer = true
        
        root.handleUserSessionFlowAction(.logout)
        try await eventually { manager.userIDs == [Self.bob] }
        try await Task.sleep(for: .milliseconds(200))
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
        #expect(indicators.isLoading)
        
        userSessionStore.restoreUserSessionUserIDReturnValue = .success(bobSession)
        await manager.restoreSessions()
        #expect(root.shownUserID == Self.bob)
        #expect(!indicators.isLoading)
    }
    
    @Test("A second «Sign out» while the server is asked changes nothing: one question, and «Loading…» stays until it")
    func aSecondSignOutChangesNothing() async throws {
        let (answered, answer) = AsyncStream<Void>.makeStream()
        aliceClientProxy.canReachServerClosure = {
            for await _ in answered {
                break
            }
            return false
        }
        let manager = makeManager()
        let root = makeRoot(manager, NavigationRootCoordinator())
        root.handleAppRoute(.roomList, animated: false)
        root.handleUserSessionFlowAction(.logout)
        try await eventually { aliceClientProxy.canReachServerCalled }
        
        root.handleUserSessionFlowAction(.logout)
        try await Task.sleep(for: .milliseconds(200))
        
        #expect(indicators.isLoading, "the second one took away the first one's «Loading…»")
        answer.yield()
        try await eventually { question.askedCount == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(question.askedCount == 1)
        #expect(aliceClientProxy.canReachServerCallsCount == 1)
        #expect(!indicators.isLoading)
    }
    
    @Test("The server ends the session while the question is up: the question goes, and the account with its usual notice")
    func theRootWithdrawsTheQuestion() async throws {
        aliceClientProxy.canReachServerReturnValue = false
        let manager = makeManager()
        RootFlowCoordinatorTests.settleOnboarding(of: bobSession) // Its onboarding's cover would hold the notice.
        let callbacks = CallbackRecorder(manager)
        let root = makeRoot(manager, NavigationRootCoordinator())
        root.handleAppRoute(.roomList, animated: false)
        question.waits = true
        root.handleUserSessionFlowAction(.logout)
        try await eventually { question.askedCount == 1 }
        
        aliceSession.callbacks.send(.didReceiveAuthError)
        try await eventually { root.remoteLogoutFlowCoordinator != nil }
        
        #expect(question.withdrawnCount == 1)
        #expect(root.shownUserID == Self.bob)
        #expect(root.remoteLogoutFlowCoordinator != nil, "the person hadn't chosen to leave, and isn't told why the account went")
        #expect(callbacks.values.count == 2)
        #expect(userSessionStore.logoutUserIDReceivedInvocations == [Self.alice])
        #expect(!indicators.isLoading)
    }
    
    @Test("From the onboarding's identity screen: staying leaves the onboarding up, leaving signs out", arguments: [false, true])
    func theOnboardingAsksToo(leavesAnyway: Bool) async throws {
        aliceClientProxy.canReachServerReturnValue = false
        aliceSession.sessionSecurityStatePublisher = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .unverified, recoveryState: .enabled))
            .asCurrentValuePublisher()
        let manager = makeManager()
        let navigationRootCoordinator = NavigationRootCoordinator()
        let root = makeRoot(manager, navigationRootCoordinator)
        root.handleAppRoute(.roomList, animated: false)
        let tabs = try #require(navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
        let identityScreen = {
            (tabs.fullScreenCoverCoordinator as? NavigationStackCoordinator)?.rootCoordinator as? IdentityConfirmationScreenCoordinator
        }
        try await eventually { identityScreen() != nil }
        let screen = try #require(identityScreen())
        question.answer = leavesAnyway
        
        screen.contextForTesting.send(viewAction: .logout)
        try #require(screen.contextForTesting.alertInfo).primaryButton.action?()
        try await eventually { question.askedCount == 1 }
        try await eventually { !indicators.isLoading && (root.shownUserID == Self.bob) == leavesAnyway }
        
        #expect(question.askedUserIDs == [Self.alice])
        #expect(!indicators.isLoading)
        if leavesAnyway {
            #expect(root.shownUserID == Self.bob)
            #expect(manager.userIDs == [Self.bob])
        } else {
            #expect(root.shownUserID == Self.alice)
            #expect(identityScreen() === screen, "the onboarding closed")
            #expect(manager.userIDs == [Self.alice, Self.bob])
        }
    }
    
    // MARK: - Opened with no server, so nobody knows of other devices
    
    @Test("Opened offline, «Sign out» asks once, with the recovery key's sentence: staying changes nothing")
    func openedOfflineAsksAndStays() async throws {
        openOffline()
        let manager = makeManager()
        let callbacks = CallbackRecorder(manager)
        let navigationRootCoordinator = NavigationRootCoordinator()
        let root = makeRoot(manager, navigationRootCoordinator)
        root.handleAppRoute(.roomList, animated: false)
        let flow = try #require(root.userSessionFlowCoordinator)
        question.waits = true
        
        await flow.runLogoutFlow()
        try await eventually { question.askedCount == 1 }
        #expect(question.askedCount == 1)
        #expect(question.saidOnlyDeviceUnknown == [true])
        #expect(question.askedUserIDs == [Self.alice])
        #expect(question.namedAccounts == [true])
        #expect(navigationRootCoordinator.alertInfo == nil, "«an error occurred», with nothing leading on")
        #expect(!indicators.isLoading, "«Loading…» over the question")
        question.give(false)
        try await Task.sleep(for: .milliseconds(200))
        
        #expect(callbacks.values.isEmpty)
        #expect(root.userSessionFlowCoordinator === flow)
        #expect(tabs(of: navigationRootCoordinator)?.sheetCoordinator == nil)
        #expect(!aliceClientProxy.logoutCalled && !aliceClientProxy.pauseServicesCalled && !userSessionStore.logoutUserIDCalled)
        #expect(!indicators.isLoading)
        
        // And can be asked again.
        await flow.runLogoutFlow()
        try await eventually { question.askedCount == 2 }
        #expect(question.askedCount == 2)
        question.give(false)
    }
    
    @Test("Opened offline and leaving anyway, still offline: that account goes, and nothing is asked again")
    func openedOfflineLeavesAnyway() async throws {
        openOffline()
        let manager = makeManager()
        let root = makeRoot(manager, NavigationRootCoordinator())
        root.handleAppRoute(.roomList, animated: false)
        question.answer = true
        
        await root.userSessionFlowCoordinator?.runLogoutFlow()
        try await eventually { root.shownUserID == Self.bob && !indicators.isLoading }
        
        #expect(question.askedCount == 1, "asked twice in a row")
        #expect(root.shownUserID == Self.bob)
        #expect(manager.userIDs == [Self.bob])
        #expect(userSessionStore.logoutUserIDReceivedInvocations == [Self.alice])
        #expect(!indicators.isLoading)
        #expect(root.remoteLogoutFlowCoordinator == nil)
    }
    
    @Test("The server is back by the answer, and another device can confirm this one: signed out, with nothing more to ask")
    func theServerIsBackWithAnotherDevice() async throws {
        openOffline()
        let manager = makeManager()
        let root = makeRoot(manager, NavigationRootCoordinator())
        root.handleAppRoute(.roomList, animated: false)
        question.waits = true
        await root.userSessionFlowCoordinator?.runLogoutFlow()
        try await eventually { question.askedCount == 1 }
        
        comeBackOnline(hasOtherVerifiedDevice: true)
        question.give(true)
        try await eventually { root.shownUserID == Self.bob && !indicators.isLoading }
        
        #expect(question.askedCount == 1)
        #expect(aliceClientProxy.logoutCallsCount == 1)
        #expect(manager.userIDs == [Self.bob])
        #expect(!indicators.isLoading)
    }
    
    @Test("The server is back by the answer, and this is the only device: its own warning, once the recovery key's state is known")
    func theServerIsBackAndThisIsTheOnlyDevice() async throws {
        let asked = try await askOffline(recoveryStateWait: .seconds(60))
        let (manager, navigationRootCoordinator) = (asked.manager, asked.navigationRootCoordinator)
        let recoveryState = asked.recoveryState
        
        comeBackOnline(hasOtherVerifiedDevice: false)
        question.give(true)
        try await eventually { indicators.isLoading }
        try await Task.sleep(for: .milliseconds(300))
        #expect(tabs(of: navigationRootCoordinator)?.sheetCoordinator == nil, "it would say there is no recovery key")
        recoveryState.send(.enabled)
        try await eventually { signOutSheet(on: navigationRootCoordinator) != nil }
        
        let sheet = try #require(signOutSheet(on: navigationRootCoordinator), "signed out without the warning")
        #expect(sheet.context.viewState.mode == .saveRecoveryKey)
        #expect(!aliceClientProxy.logoutCalled)
        #expect(manager.userIDs == [Self.alice, Self.bob])
        #expect(!indicators.isLoading)
        #expect(question.askedCount == 1)
    }
    
    @Test("A switch to another account while the question is up: the one it was about goes, the other stays shown")
    func aSwitchWhileAskedOffline() async throws {
        openOffline()
        let manager = makeManager()
        let root = makeRoot(manager, NavigationRootCoordinator())
        root.handleAppRoute(.roomList, animated: false)
        question.waits = true
        await root.userSessionFlowCoordinator?.runLogoutFlow()
        try await eventually { question.askedCount == 1 }
        manager.selectAccount(userID: Self.bob, animated: false)
        let bobsFlow = try #require(root.userSessionFlowCoordinator)
        #expect(root.shownUserID == Self.bob)
        
        question.give(true)
        try await eventually { manager.userIDs == [Self.bob] && !indicators.isLoading }
        
        #expect(manager.userIDs == [Self.bob])
        #expect(root.userSessionFlowCoordinator === bobsFlow)
        #expect(!bobClientProxy.logoutCalled && !bobClientProxy.pauseServicesCalled)
        #expect(!indicators.isLoading)
    }
    
    @Test("The only device, and the recovery key's state still unknown after the wait: the warning, never a sign-out")
    func theRecoveryStateStaysUnknown() async throws {
        let asked = try await askOffline(recoveryStateWait: .zero)
        let (manager, root) = (asked.manager, asked.root)
        let navigationRootCoordinator = asked.navigationRootCoordinator
        
        comeBackOnline(hasOtherVerifiedDevice: false)
        question.give(true)
        try await eventually { signOutSheet(on: navigationRootCoordinator) != nil }
        
        #expect(try #require(signOutSheet(on: navigationRootCoordinator), "signed out without a word of the chats").context.viewState.mode == .noRecovery)
        #expect(!aliceClientProxy.logoutCalled && !userSessionStore.logoutUserIDCalled)
        #expect(manager.userIDs == [Self.alice, Self.bob])
        #expect(root.shownUserID == Self.alice)
        #expect(!indicators.isLoading)
    }
    
    @Test("The server answers that this is the only device and goes again: the warning, not the question a second time")
    func theServerFlaps() async throws {
        let asked = try await askOffline(recoveryStateWait: .zero)
        let (manager, navigationRootCoordinator) = (asked.manager, asked.navigationRootCoordinator)
        asked.recoveryState.send(.enabled)
        let checks = aliceClientProxy.hasDevicesToVerifyAgainstCallsCount
        aliceClientProxy.hasDevicesToVerifyAgainstClosure = { [aliceClientProxy] in
            aliceClientProxy.hasDevicesToVerifyAgainstCallsCount == checks + 1 ? .success(false) : .failure(.sdkError(ClientProxySignOutAnswerTests.offline))
        }
        
        question.give(true)
        try await eventually { signOutSheet(on: navigationRootCoordinator) != nil || question.askedCount > 1 }
        
        #expect(question.askedCount == 1, "asked twice")
        #expect(signOutSheet(on: navigationRootCoordinator) != nil)
        #expect(manager.userIDs == [Self.alice, Self.bob])
        #expect(!indicators.isLoading)
    }
    
    @Test("The only device, and another account shown by the answer: nothing is signed out, nothing shows over that account")
    func theOnlyDeviceAfterASwitch() async throws {
        let asked = try await askOffline(recoveryStateWait: .zero)
        let (manager, root) = (asked.manager, asked.root)
        let navigationRootCoordinator = asked.navigationRootCoordinator
        manager.selectAccount(userID: Self.bob, animated: false)
        
        comeBackOnline(hasOtherVerifiedDevice: false)
        question.give(true)
        try await eventually { indicators.isLoading }
        try await eventually { !indicators.isLoading }
        
        #expect(!indicators.isLoading)
        #expect(manager.userIDs == [Self.bob, Self.alice])
        #expect(root.shownUserID == Self.bob)
        #expect(signOutSheet(on: navigationRootCoordinator) == nil)
        #expect(!aliceClientProxy.logoutCalled && !bobClientProxy.logoutCalled)
    }
    
    @Test("A forgotten PIN while the only device waits for the recovery key's state: every account goes, and no warning comes")
    func aForgottenPINDuringTheWait() async throws {
        let asked = try await askOffline(recoveryStateWait: .seconds(60))
        let (manager, root) = (asked.manager, asked.root)
        let (navigationRootCoordinator, recoveryState) = (asked.navigationRootCoordinator, asked.recoveryState)
        comeBackOnline(hasOtherVerifiedDevice: false)
        question.give(true)
        try await eventually { indicators.isLoading }
        
        await manager.logoutAll()
        recoveryState.send(.enabled) // Ends the wait.
        try await Task.sleep(for: .milliseconds(300))
        
        #expect(manager.userIDs.isEmpty)
        #expect(userSessionStore.logoutUserIDReceivedInvocations.sorted() == [Self.alice, Self.bob])
        #expect(root.authenticationFlowCoordinator != nil)
        #expect(navigationRootCoordinator.alertInfo == nil)
        #expect(!indicators.isLoading)
    }
    
    @Test("The server ends the session during that wait: the account goes as the person chose, and no warning shows over the next")
    func anAuthErrorDuringTheWait() async throws {
        RootFlowCoordinatorTests.settleOnboarding(of: bobSession) // Its cover would hold a notice, and hide the defect.
        let asked = try await askOffline(recoveryStateWait: .seconds(60))
        let (manager, root) = (asked.manager, asked.root)
        let (navigationRootCoordinator, recoveryState) = (asked.navigationRootCoordinator, asked.recoveryState)
        comeBackOnline(hasOtherVerifiedDevice: false)
        question.give(true)
        try await eventually { indicators.isLoading }
        
        aliceSession.callbacks.send(.didReceiveAuthError)
        try await eventually { root.shownUserID == Self.bob }
        recoveryState.send(.enabled) // Ends the wait.
        try await Task.sleep(for: .milliseconds(300))
        
        #expect(manager.userIDs == [Self.bob])
        #expect(userSessionStore.logoutUserIDReceivedInvocations == [Self.alice])
        #expect(signOutSheet(on: navigationRootCoordinator) == nil)
        #expect(root.remoteLogoutFlowCoordinator == nil, "told as if another device had done it")
        #expect(!indicators.isLoading)
    }
    
    @Test("A check that fails while the server answers stays the alert it was", arguments: [true, false])
    func anotherFailureStaysAnAlert(isRefused: Bool) async throws {
        aliceClientProxy.hasDevicesToVerifyAgainstReturnValue = .failure(.sdkError(isRefused ? ClientProxySignOutAnswerTests.refused : ClientProxySignOutAnswerTests.offline))
        aliceClientProxy.canReachServerReturnValue = true
        let manager = makeManager()
        let navigationRootCoordinator = NavigationRootCoordinator()
        let root = makeRoot(manager, navigationRootCoordinator)
        root.handleAppRoute(.roomList, animated: false)
        
        await root.userSessionFlowCoordinator?.runLogoutFlow()
        try await Task.sleep(for: .milliseconds(100))
        
        #expect(navigationRootCoordinator.alertInfo != nil)
        #expect(question.askedCount == 0)
        #expect(manager.userIDs == [Self.alice, Self.bob])
    }
    
    @Test("A check that doesn't answer is no server after its time", .timeLimit(.minutes(1)))
    func aSilentCheckIsNoServer() async {
        aliceClientProxy.hasDevicesToVerifyAgainstClosure = {
            try? await Task.sleep(for: .seconds(600))
            return .success(true)
        }
        #expect(await aliceClientProxy.checkForOtherDevices(atMost: .milliseconds(100)) == .noServer)
    }
    
    /// Alice's flow, opened offline, with the question up and her recovery key's state unknown.
    private func askOffline(recoveryStateWait: Duration) async throws -> AskedOffline {
        openOffline()
        let recoveryState = CurrentValueSubject<SecureBackupRecoveryState, Never>(.unknown)
        let secureBackupController = SecureBackupControllerMock(.init(recoveryState: .unknown, keyBackupState: .enabled))
        secureBackupController.recoveryState = recoveryState.asCurrentValuePublisher()
        aliceClientProxy.secureBackupController = secureBackupController
        let manager = makeManager()
        let navigationRootCoordinator = NavigationRootCoordinator()
        let root = makeRoot(manager, navigationRootCoordinator)
        root.recoveryStateWait = recoveryStateWait
        root.handleAppRoute(.roomList, animated: false)
        question.waits = true
        await root.userSessionFlowCoordinator?.runLogoutFlow()
        try await eventually { question.askedCount == 1 }
        try #require(question.askedCount == 1)
        return AskedOffline(manager: manager, root: root, navigationRootCoordinator: navigationRootCoordinator, recoveryState: recoveryState)
    }
    
    private struct AskedOffline {
        let manager: UserSessionManager
        let root: RootFlowCoordinator
        let navigationRootCoordinator: NavigationRootCoordinator
        let recoveryState: CurrentValueSubject<SecureBackupRecoveryState, Never>
    }
    
    private func openOffline() {
        aliceClientProxy.hasDevicesToVerifyAgainstReturnValue = .failure(.sdkError(ClientProxySignOutAnswerTests.offline))
        aliceClientProxy.canReachServerReturnValue = false
    }
    
    private func comeBackOnline(hasOtherVerifiedDevice: Bool) {
        aliceClientProxy.hasDevicesToVerifyAgainstReturnValue = .success(hasOtherVerifiedDevice)
        aliceClientProxy.canReachServerReturnValue = true
    }
    
    private func tabs(of navigationRootCoordinator: NavigationRootCoordinator) -> NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>? {
        navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator
    }
    
    private func signOutSheet(on navigationRootCoordinator: NavigationRootCoordinator) -> SecureBackupLogoutConfirmationScreenViewModel? {
        let sheet = tabs(of: navigationRootCoordinator)?.sheetCoordinator as? NavigationStackCoordinator
        let screen = sheet?.rootCoordinator as? SecureBackupLogoutConfirmationScreenCoordinator
        return screen.flatMap { Mirror(reflecting: $0).descendant("viewModel") as? SecureBackupLogoutConfirmationScreenViewModel }
    }
    
    // MARK: - The alert
    
    @Test("Opened offline, the alert ends with the recovery key's sentence")
    func theAlertSaysWhatTheRecoveryKeyIsFor() async throws {
        let window = try UIWindow(windowScene: #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        let question = SignOutQuestion { window }
        let answer = Task { await question.leavesAnyway(nil, namesAccount: false, isOnlyDeviceUnknown: true) }
        try await eventually { controller.presentedViewController is UIAlertController }
        
        #expect((controller.presentedViewController as? UIAlertController)?.message ==
            UntranslatedL10n.screenSignoutServerUnreachableContentSpiral + "\n\n" + UntranslatedL10n.screenSignoutServerUnreachableOnlyDeviceSpiral)
        question.withdraw()
        #expect(await !answer.value)
    }
    
    @Test("The question is an alert over what is on screen: its buttons answer, and closed without one the person stays", arguments: AlertEnd.allCases)
    func theAlertAnswers(end: AlertEnd) async throws {
        let window = try UIWindow(windowScene: #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        let question = SignOutQuestion { window }
        
        let answer = Task { await question.leavesAnyway(.init(userID: Self.alice, displayName: "Alice"), namesAccount: true, isOnlyDeviceUnknown: false) }
        try await eventually { controller.presentedViewController is UIAlertController }
        do {
            let alert = try #require(controller.presentedViewController as? UIAlertController)
            #expect(alert.title == UntranslatedL10n.screenSignoutServerUnreachableTitleSpiral)
            #expect(alert.message?.hasPrefix("\u{2068}Alice\u{2069} (@alice:matrix.org)\n\n") == true, "two accounts, and it doesn't say which")
            #expect(alert.message?.hasSuffix(UntranslatedL10n.screenSignoutServerUnreachableContentSpiral) == true)
            #expect(alert.actions.map(\.title) == [UntranslatedL10n.screenSignoutServerUnreachableSubmitSpiral, L10n.actionCancel])
        }
        switch end {
        case .signOutAnyway:
            try press(0, on: controller)
        case .cancel:
            try press(1, on: controller)
        case .closedWithWhatItIsOver:
            controller.dismiss(animated: false)
        case .withdrawn:
            question.withdraw()
        }
        
        #expect(await answer.value == (end == .signOutAnyway))
        controller.dismiss(animated: false) // A button's handler, called here, doesn't close the alert.
        try await eventually { controller.presentedViewController == nil }
        #expect(controller.presentedViewController == nil)
    }
    
    @Test("Asked twice, the first question stands; once answered, a new one can be asked, whenever UIKit lets the old alert go")
    func asksOneQuestionAtATime() async throws {
        let window = try UIWindow(windowScene: #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        let question = SignOutQuestion { window }
        let first = Task { await question.leavesAnyway(nil, namesAccount: false, isOnlyDeviceUnknown: false) }
        try await eventually { controller.presentedViewController is UIAlertController }
        let firstAlert = try #require(controller.presentedViewController)
        
        #expect(await !question.leavesAnyway(nil, namesAccount: false, isOnlyDeviceUnknown: false))
        #expect(controller.presentedViewController === firstAlert)
        #expect(firstAlert.presentedViewController == nil, "a second question over the first")
        
        try press(0, on: controller)
        #expect(await first.value)
        controller.dismiss(animated: false)
        
        // The first alert is still held here, as UIKit may hold it, and its buttons their answer.
        let second = Task { await question.leavesAnyway(nil, namesAccount: false, isOnlyDeviceUnknown: false) }
        try await eventually { controller.presentedViewController.map { $0 !== firstAlert } ?? false }
        try #require(controller.presentedViewController as? UIAlertController !== firstAlert && controller.presentedViewController != nil, "not asked again")
        try press(0, on: controller)
        #expect(await second.value)
        controller.dismiss(animated: false)
        withExtendedLifetime(firstAlert) { }
    }
    
    enum AlertEnd: CaseIterable {
        case signOutAnyway, cancel, closedWithWhatItIsOver, withdrawn
    }
    
    /// UIKit has no way to press an alert's button from a test, so its handler is called as UIKit would.
    private func press(_ button: Int, on controller: UIViewController) throws {
        let action = try #require((controller.presentedViewController as? UIAlertController)?.actions[button])
        let handler = try #require(action.value(forKey: "handler"))
        unsafeBitCast(handler as AnyObject, to: (@convention(block) (UIAlertAction) -> Void).self)(action)
    }
    
    // MARK: - Helpers
    
    /// Alice in front of Bob, unless told otherwise.
    private func makeManager(sessions: [UserSessionMock]? = nil, signOutAnswerTimeout: Duration = .seconds(10)) -> UserSessionManager {
        let manager = UserSessionManager(userSessionStore: userSessionStore,
                                         appSettings: .volatile(),
                                         notificationManager: notificationManager,
                                         liveLocationManager: LiveLocationManagerMock(),
                                         userSessionMigrator: UserSessionMigratorMock(.init()),
                                         signposter: Signposter(),
                                         spiralAppPrivateStore: SpiralAppPrivateStore(directory: .temporaryDirectory.appending(path: "spiral-private-\(UUID().uuidString)")),
                                         callKitRoomRouting: recents.routing,
                                         signOutAnswerTimeout: signOutAnswerTimeout)
        for session in sessions ?? [bobSession, aliceSession] { // The newest is in front.
            manager.addNewSession(session)
        }
        return manager
    }
    
    private func makeRoot(_ manager: UserSessionManager,
                          _ navigationRootCoordinator: NavigationRootCoordinator,
                          callKitService: CallKitServiceMock = CallKitServiceMock(.init())) -> RootFlowCoordinator {
        let appMediator = AppMediatorMock(.init())
        (appMediator.windowManager as? WindowManagerMock)?.mainWindow = UIWindow()
        return RootFlowCoordinator(navigationRootCoordinator: navigationRootCoordinator,
                                   userSessionManager: manager,
                                   callKitService: callKitService,
                                   appLockService: AppLockServiceMock(),
                                   bugReportService: BugReportServiceMock(.init()),
                                   appMediator: appMediator,
                                   appSettings: .volatile(),
                                   appHooks: AppHooks(),
                                   analyticsService: AnalyticsServiceMock(.init()),
                                   userIndicatorController: indicators.controller,
                                   targetContext: .mock,
                                   signOutQuestion: question)
    }
    
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// What the SDK's client says of a server that didn't answer, or refused.
@MainActor
struct ClientProxySignOutAnswerTests {
    private let client = ClientSDKMock(.init(userID: "@alice:matrix.org"))
    static let offline = ClientError.Generic(msg: "error sending request", details: nil)
    static let refused = ClientError.MatrixApi(kind: .forbidden, code: "M_FORBIDDEN", msg: "", details: nil)
    private static let unknownToken = ClientError.MatrixApi(kind: .unknownToken(softLogout: false), code: "M_UNKNOWN_TOKEN", msg: "", details: nil)
    
    @Test("No answer is no server")
    func noAnswer() async throws {
        client.getUserPresenceUserIdThrowableError = Self.offline
        let clientProxy = try await makeClientProxy()
        
        #expect(await !clientProxy.canReachServer())
        #expect(!clientProxy.isSigningOut, "asking begins no sign-out")
    }
    
    @Test("A refusal is an answer, a refused token too")
    func aRefusalIsAnAnswer() async throws {
        let clientProxy = try await makeClientProxy()
        client.getUserPresenceUserIdThrowableError = Self.refused
        #expect(await clientProxy.canReachServer())
        client.getUserPresenceUserIdThrowableError = Self.unknownToken
        #expect(await clientProxy.canReachServer())
    }
    
    // The SDK's refused refresh fails the request with the error a missing network gives, and tells its delegate.
    @Test("A refused refresh is the server ending the session, not a missing network")
    func aRefusedRefreshIsAnAnswer() async throws {
        client.getUserPresenceUserIdClosure = { [client] _ in
            Task.detached {
                try? await Task.sleep(for: .milliseconds(50))
                client.setDelegateDelegateReceivedDelegate?.didReceiveAuthError(isSoftLogout: false)
            }
            throw ClientError.Generic(msg: "the refresh token was refused", details: nil)
        }
        let clientProxy = try await makeClientProxy()
        
        #expect(await clientProxy.canReachServer())
    }
    
    @Test("The SDK's own client, with nobody at the address, gives the errors read here as no answer")
    func theSDKsErrorsWithNoServer() async throws {
        let address = "http://127.0.0.1:9"
        let client = try await ClientBuilder()
            .homeserverUrl(url: address)
            .inMemoryStore()
            .slidingSyncVersionBuilder(versionBuilder: .none)
            .requestConfig(config: .init(retryLimit: 3, timeout: 30000, maxConcurrentRequests: nil, maxRetryTime: nil)) // As `ClientFactory`.
            .build()
        try await client.restoreSession(session: Session(accessToken: "token",
                                                         refreshToken: nil,
                                                         userId: "@alice:matrix.org",
                                                         deviceId: "DEVICE",
                                                         homeserverUrl: address,
                                                         oauthData: nil,
                                                         slidingSyncVersion: .none))
        
        let start = ContinuousClock.now
        await #expect { _ = try await client.getUserPresence(userId: "@alice:matrix.org") } throws: { error in
            if case ClientError.Generic = error { true } else { false }
        }
        #expect(ContinuousClock.now - start < .seconds(5), "a missing network is known before the wait's end")
        // Its first look at one's own devices needs the server.
        await #expect { _ = try await client.encryption().hasDevicesToVerifyAgainst() } throws: { error in
            if case ClientError.Generic = error { true } else { false }
        }
    }
    
    private func makeClientProxy() async throws -> ClientProxy {
        try await ClientProxy(client: client,
                              networkMonitor: NetworkMonitorMock(.init()),
                              userSettings: AppSettings.volatile().userSettings(for: "@alice:matrix.org"),
                              analyticsService: AnalyticsServiceMock(.init()))
    }
}

final class SignOutQuestionStub: SignOutQuestionProtocol {
    var answer = false
    /// Waits for `give(_:)` instead of answering `answer` at once.
    var waits = false
    private(set) var askedCount = 0
    private(set) var askedUserIDs: [String?] = []
    private(set) var namedAccounts: [Bool] = []
    private(set) var saidOnlyDeviceUnknown: [Bool] = []
    private(set) var withdrawnCount = 0
    private var continuation: CheckedContinuation<Bool, Never>?
    
    func ask() async -> Bool {
        askedCount += 1
        guard waits else { return answer }
        return await withCheckedContinuation { continuation = $0 }
    }
    
    func give(_ answer: Bool) {
        continuation.take()?.resume(returning: answer)
    }
    
    func leavesAnyway(_ account: Spiral.UserProfile?, namesAccount: Bool, isOnlyDeviceUnknown: Bool) async -> Bool {
        saidOnlyDeviceUnknown.append(isOnlyDeviceUnknown)
        askedUserIDs.append(account?.id)
        namedAccounts.append(namesAccount)
        return await ask()
    }
    
    func withdraw() {
        withdrawnCount += 1
        give(false)
    }
}

@MainActor
private final class CallbackRecorder {
    private(set) var values: [UserSessionManagerCallback] = []
    private var cancellable: AnyCancellable?
    
    init(_ manager: UserSessionManager) {
        cancellable = manager.callbacksPublisher.sink { [weak self] in self?.values.append($0) }
    }
}

/// Whether a modal «Loading…» is up, whoever showed it.
@MainActor
final class IndicatorRecorder {
    let controller = UserIndicatorControllerMock()
    private var loadingIDs: Set<String> = []
    
    var isLoading: Bool {
        !loadingIDs.isEmpty
    }
    
    init() {
        controller.submitIndicatorDelayClosure = { [weak self] indicator, _ in
            guard case .modal = indicator.type else { return }
            self?.loadingIDs.insert(indicator.id)
        }
        controller.retractIndicatorWithIdClosure = { [weak self] in self?.loadingIDs.remove($0) }
        controller.retractAllIndicatorsClosure = { [weak self] in self?.loadingIDs.removeAll() }
    }
}
