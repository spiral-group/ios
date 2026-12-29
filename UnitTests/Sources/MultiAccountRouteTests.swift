//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM (1.0.4, multi-account iOS-2, row 5 of DESIGNS/multi-account-ios.md): a tapped push names its account
// (`receiverID`), and the root opens it in that account. Another live account is selected first and the route
// replayed once its flow is up (the `pendingAppRoute` mechanism), where upstream drops it
// (element-hq/element-meta#3328). A route for an account no longer signed in is dropped, never opened in the shown one.

import Combine
@testable import Spiral
import SwiftUI
import Synchronization
import Testing

@MainActor
struct MultiAccountRouteTests {
    private static let alice = "@alice:spiral.md"
    private static let bob = "@bob:spiral.md"
    private static let carol = "@carol:spiral.md"
    private static let dave = "@dave:spiral.md"
    private static let notOpenedToast = "Switch to that account to see it."
    private static let stillLoadingToast = "That account is still loading. Try again in a moment."

    private let navigationRootCoordinator = NavigationRootCoordinator()
    private let userSessionManager: UserSessionManagerMock
    private let userSessionManagerCallbacks = PassthroughSubject<UserSessionManagerCallback, Never>()
    private let callKitService = CallKitServiceMock(.init())
    private let aliceClientProxy: ClientProxyMock
    private let bobClientProxy: ClientProxyMock
    private let roomID = "1"
    /// The accounts with a live session; one restoring joins it when restored.
    private let liveSessions = LiveSessions()
    private let userIndicatorController = UserIndicatorControllerMock()
    /// Stands in for the 10 s a route waits for its account's restore.
    private let restoreWaits = RestoreWaitGate()

    private let rootFlowCoordinator: RootFlowCoordinator

    init() {
        aliceClientProxy = Self.makeClientProxy(userID: Self.alice)
        bobClientProxy = Self.makeClientProxy(userID: Self.bob)
        let alice = UserSessionMock(.init(clientProxy: aliceClientProxy))
        let bob = UserSessionMock(.init(clientProxy: bobClientProxy))
        liveSessions.byUserID = [Self.alice: alice, Self.bob: bob]
        let sessions = liveSessions

        // Alice is shown, Bob is signed in and live behind her; Carol isn't signed in on this phone.
        let userSessionManager = UserSessionManagerMock(.init(sessions: [alice, bob],
                                                              callbacksPublisher: userSessionManagerCallbacks.eraseToAnyPublisher()))
        userSessionManager.userIDs = [Self.alice, Self.bob]
        userSessionManager.sessionForClosure = { sessions.byUserID[$0] }
        // As the manager does: the selected account becomes the active one, then the selection is announced.
        userSessionManager.selectAccountUserIDAnimatedClosure = { [userSessionManagerCallbacks] userID, _ in
            guard let selected = sessions.byUserID[userID] else { return }
            userSessionManager.activeSession = selected
            userSessionManager.userIDs = [userID] + userSessionManager.userIDs.filter { $0 != userID }
            userSessionManagerCallbacks.send(.didSelectAccount(userID: userID, animated: false))
        }
        self.userSessionManager = userSessionManager

        let appMediator = AppMediatorMock(.init())
        (appMediator.windowManager as? WindowManagerMock)?.mainWindow = UIWindow()

        rootFlowCoordinator = RootFlowCoordinator(navigationRootCoordinator: navigationRootCoordinator,
                                                  userSessionManager: userSessionManager,
                                                  callKitService: callKitService,
                                                  appLockService: AppLockServiceMock(),
                                                  bugReportService: BugReportServiceMock(.init()),
                                                  appMediator: appMediator,
                                                  appSettings: .volatile(),
                                                  appHooks: AppHooks(),
                                                  analyticsService: AnalyticsServiceMock(.init()),
                                                  userIndicatorController: userIndicatorController,
                                                  targetContext: .mock)
        rootFlowCoordinator.waitForAccountRestore = { [restoreWaits] in await restoreWaits.wait() }
    }

    // MARK: - Another live account

    @Test("A tapped message of the account not shown switches to that account and opens the room there")
    func routeForAnotherAccountSwitchesToItAndOpensThere() async throws {
        showAlice()
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: Self.bob, awaitsRoom: false, animated: false)

        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        // Bob's flow is the one shown now.
        #expect(rootFlowCoordinator.shownUserID == Self.bob)

        let splitCoordinator = try #require(chatsSplitCoordinator)
        let opened = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil }
        try await opened.fulfill()
        #expect((splitCoordinator.detailCoordinator as? NavigationStackCoordinator)?.rootCoordinator is RoomScreenCoordinator)
        #expect(bobClientProxy.roomForIdentifierReceivedInvocations.contains(roomID))
        #expect(!aliceClientProxy.roomForIdentifierReceivedInvocations.contains(roomID), "never opened in the account that was shown")
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }

    @Test("A route replayed after switching to its account is opened only once")
    func routeReplayedAfterTheSwitchIsOpenedOnce() async throws {
        showAlice()
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: Self.bob, awaitsRoom: false, animated: false)
        let bobSplit = try #require(chatsSplitCoordinator)
        let opened = deferFulfillment(bobSplit.observe(\.detailRootCoordinatorID)) { $0 != nil }
        try await opened.fulfill()

        // Back to Alice, then to Bob again: Bob's new flow starts on its room list, the tapped room isn't replayed.
        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.alice))
        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob, Self.alice, Self.bob])

        let secondBobSplit = try #require(chatsSplitCoordinator)
        #expect(secondBobSplit !== bobSplit)
        let replayed = deferFailure(secondBobSplit.observe(\.detailRootCoordinatorID), timeout: .milliseconds(500)) { $0 != nil }
        try await replayed.fulfill()
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }

    @Test("A tapped approval of the account not shown opens on that account's Agents tab")
    func approvalForAnotherAccountOpensInThatAccount() throws {
        showAlice()
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-bob"), userID: Self.bob, awaitsRoom: false, animated: false)

        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        #expect(rootFlowCoordinator.shownUserID == Self.bob)
        let tabCoordinator = try #require(navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
        #expect(tabCoordinator.selectedTab == .agents)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }

    // MARK: - An account no longer signed in

    // Today's behaviour (the route is ignored), pinned so the switch never selects an account without a live session
    // (`selectAccount` traps on one) nor opens its card in the shown account.
    @Test("A tapped approval of an account no longer signed in is dropped, not opened in the shown account")
    func routeForASignedOutAccountIsDropped() throws {
        showAlice()
        let shownRoot = navigationRootCoordinator.rootCoordinator

        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-carol"), userID: Self.carol, awaitsRoom: false, animated: false)

        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(navigationRootCoordinator.rootCoordinator === shownRoot, "Alice's flow stays as it was")
        let tabCoordinator = try #require(navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
        #expect(tabCoordinator.selectedTab != .agents)
        #expect(rootFlowCoordinator.pendingAppRoute == nil, "not kept for a later flow either")
    }

    // MARK: - An account signed in, still restoring
    
    @Test("A tapped approval of an account still restoring waits for it, then opens in that account")
    func routeForARestoringAccountOpensThereOnceRestored() throws {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "no account without a live session is selected")
        let aliceTabs = try #require(navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
        #expect(aliceTabs.selectedTab != .agents, "never opened in the account shown")
        
        let daveClientProxy = Self.makeClientProxy(userID: Self.dave)
        liveSessions.byUserID[Self.dave] = UserSessionMock(.init(clientProxy: daveClientProxy))
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.dave))
        
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.dave])
        #expect(rootFlowCoordinator.shownUserID == Self.dave)
        let daveTabs = try #require(navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)
        #expect(daveTabs !== aliceTabs)
        #expect(daveTabs.selectedTab == .agents)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }
    
    @Test("A tapped approval of an account that isn't restored in time is dropped, said as still loading, also when it restores later")
    func routeForAnAccountNotRestoredInTimeIsDropped() async throws {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        let shownRoot = navigationRootCoordinator.rootCoordinator
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        try await settle { restoreWaits.waitingCount == 1 }
        restoreWaits.releaseOldest()
        try await settle { toastTitles.contains(Self.stillLoadingToast) }
        restore(Self.dave)
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(navigationRootCoordinator.rootCoordinator === shownRoot, "Alice's flow stays as it was")
        #expect(selectedTab != .agents)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
        #expect(toastTitles.filter { $0 == Self.stillLoadingToast }.count == 1)
        #expect(!toastTitles.contains(Self.notOpenedToast), "the switcher doesn't offer an account still restoring")
    }
    
    @Test("A route whose account is live by the end of its wait, before its restore is announced, says to switch to it")
    func routeForAnAccountLiveAtTheEndOfItsWaitSaysToSwitch() async throws {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        try await settle { restoreWaits.waitingCount == 1 }
        liveSessions.byUserID[Self.dave] = UserSessionMock(.init(clientProxy: Self.makeClientProxy(userID: Self.dave)))
        restoreWaits.releaseOldest()
        try await settle { toastTitles.contains(Self.notOpenedToast) }
        
        #expect(!toastTitles.contains(Self.stillLoadingToast))
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
    }
    
    @Test("A route whose account's restore failed during its wait is dropped then, and its wait ending says nothing")
    func routeForAnAccountWhoseRestoreFailedSaysNothingWhenItsWaitEnds() async throws {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        try await settle { restoreWaits.waitingCount == 1 }
        userSessionManager.userIDs.removeAll { $0 == Self.dave }
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: Self.dave, error: .failedRestoringSession))
        // The route's drop cancels its wait, so its end can't say anything.
        try await settle { restoreWaits.cancelledCount == 1 }
        restoreWaits.releaseOldest()
        
        #expect(!toastTitles.contains(Self.notOpenedToast))
        #expect(!toastTitles.contains(Self.stillLoadingToast))
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }
    
    @Test("A second route for the account still restoring replaces the first, whose wait ending drops nothing")
    func aSecondRouteForTheRestoringAccountWins() async throws {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        
        rootFlowCoordinator.handleAppRoute(.room(roomID: roomID, via: []), userID: Self.dave, awaitsRoom: false, animated: false)
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        try await settle { restoreWaits.waitingCount == 2 }
        restoreWaits.releaseOldest() // The first route's wait.
        try await settle { restoreWaits.waitingCount == 1 }
        restore(Self.dave)
        
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.dave])
        #expect(selectedTab == .agents, "the second route opened")
        #expect(!toastTitles.contains(Self.stillLoadingToast))
        restoreWaits.releaseAll()
    }
    
    @Test("A route for the account shown replaces one still waiting for another account")
    func aRouteForTheShownAccountWinsOverAWaitingOne() {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-alice"), userID: Self.alice, awaitsRoom: false, animated: false)
        let aliceTabs = navigationRootCoordinator.rootCoordinator
        restore(Self.dave)
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(navigationRootCoordinator.rootCoordinator === aliceTabs)
        restoreWaits.releaseAll()
    }
    
    @Test("Switching account by hand, or going to the chats, drops a route waiting for another account",
          arguments: [WaitingRouteReplacement.switchAccount, .roomList])
    func aManualSwitchOrTheChatsDropAWaitingRoute(_ replacement: WaitingRouteReplacement) {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        
        switch replacement {
        case .switchAccount:
            rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))
        case .roomList:
            rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        }
        restore(Self.dave)
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID).contains(Self.dave))
        #expect(selectedTab != .agents)
        restoreWaits.releaseAll()
    }
    
    @Test("A route waiting for an account that signs out meanwhile is dropped", arguments: [true, false])
    func aWaitingRouteOfAnAccountSigningOutIsDropped(isLoggedOut: Bool) {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        
        // A logout announces itself first; a failed restore only reports the removal.
        if isLoggedOut {
            userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.dave))
        } else {
            userSessionManager.userIDs.removeAll { $0 == Self.dave }
            userSessionManagerCallbacks.send(.didRemoveAccount(userID: Self.dave, error: .failedRestoringSession))
        }
        restore(Self.dave)
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(selectedTab != .agents)
        restoreWaits.releaseAll()
    }
    
    @Test("A route waiting for its account opens there when that account restores while none is shown")
    func aRouteWhoseAccountRestoresOutsideAFlowIsReplayedByTheNextFlow() {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        
        // Alice's caches are being cleared: no flow is shown when Dave restores.
        rootFlowCoordinator.handleUserSessionFlowAction(.clearCache)
        restore(Self.dave)
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "not while no flow is up")
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.alice))
        
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.dave])
        #expect(selectedTab == .agents)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
        restoreWaits.releaseAll()
    }
    
    @Test("A waiting route doesn't replace an answered call stored since, which then isn't declined")
    func aWaitingRouteNeverReplacesACallStoredSince() {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        rootFlowCoordinator.handleUserSessionFlowAction(.clearCache)
        
        // A call answered from CallKit while Alice's caches are cleared waits for her flow.
        rootFlowCoordinator.handleAppRoute(.call(roomID: "!call:spiral.md", isVoiceCall: true), animated: false)
        restore(Self.dave)
        
        #expect(!callKitService.declineCallSessionForRoomIDCalled, "the answered call is kept")
        #expect(rootFlowCoordinator.pendingAppRoute?.appRoute == .call(roomID: "!call:spiral.md", isVoiceCall: true),
                "Dave's older route went, the call stays for Alice's flow")
        restoreWaits.releaseAll()
    }
    
    @Test("Cancelling adding an account also drops a route waiting for its account")
    func cancellingAddingAnAccountDropsAWaitingRoute() {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        
        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        restore(Self.dave)
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(selectedTab != .agents)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
        restoreWaits.releaseAll()
    }
    
    // MARK: - Cold launch
    
    @Test("A tapped approval of another account that cold-launched the app opens there once the first flow is up")
    func aColdLaunchRouteOfAnotherAccountOpensThere() {
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-bob"), userID: Self.bob, awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute != nil, "kept for the first flow")
        
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.alice))
        
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        #expect(rootFlowCoordinator.shownUserID == Self.bob)
        #expect(selectedTab == .agents)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }
    
    // MARK: - Not switched
    
    @Test("A tapped push of another account during a call stays unopened, and says to end the call first")
    func aRouteForAnotherAccountDuringACallIsDroppedAndSaid() {
        showAlice()
        callKitService.hasCallInProgress = true // AGENT-PLATFORM (1.0.4, iOS-5): ringing, connecting or live
        let shownRoot = navigationRootCoordinator.rootCoordinator
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-bob"), userID: Self.bob, awaitsRoom: false, animated: false)
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "a switch would end the call")
        #expect(navigationRootCoordinator.rootCoordinator === shownRoot)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
        #expect(toastTitles.contains("End the call to switch accounts."))
        #expect(!toastTitles.contains(Self.notOpenedToast) && !toastTitles.contains(Self.stillLoadingToast))
    }
    
    @Test("A repeated toast for a route not opened replaces the one shown instead of queueing")
    func repeatedRouteToastsShareOneID() {
        showAlice()
        callKitService.hasCallInProgress = true // AGENT-PLATFORM (1.0.4, iOS-5): ringing, connecting or live
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-bob-1"), userID: Self.bob, awaitsRoom: false, animated: false)
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-bob-2"), userID: Self.bob, awaitsRoom: false, animated: false)
        
        let ids = userIndicatorController.submitIndicatorDelayReceivedInvocations
            .filter { $0.indicator.title == "End the call to switch accounts." }
            .map(\.indicator.id)
        #expect(ids.count == 2)
        #expect(Set(ids).count == 1, "the second replaces the first in place")
    }
    
    @Test("During a call, a tapped push of an account not signed in, or signing out, is dropped without the call toast",
          arguments: [true, false])
    func aRouteDuringACallForAnAccountNotLiveSaysNothingOfTheCall(isSigningOut: Bool) {
        showAlice()
        callKitService.hasCallInProgress = true // AGENT-PLATFORM (1.0.4, iOS-5): ringing, connecting or live
        if isSigningOut {
            userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.bob))
        }
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr"), userID: isSigningOut ? Self.bob : Self.carol, awaitsRoom: false, animated: false)
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(!toastTitles.contains("End the call to switch accounts."), "a call stops no switch that wouldn't happen")
    }
    
    @Test("During a call, a tapped push of an account still restoring waits, then says to end the call once it restores")
    func aRouteForARestoringAccountDuringACallWaitsThenSaysToEndTheCall() throws {
        showAlice()
        callKitService.hasCallInProgress = true // AGENT-PLATFORM (1.0.4, iOS-5): ringing, connecting or live
        userSessionManager.userIDs.append(Self.dave)
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        #expect(!toastTitles.contains("End the call to switch accounts."), "not yet: Dave isn't live, so nothing would switch")
        restore(Self.dave)
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "a switch would end the call")
        #expect(toastTitles.filter { $0 == "End the call to switch accounts." }.count == 1)
        #expect(selectedTab != .agents)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
        restoreWaits.releaseAll()
    }
    
    @Test("An account signed out and signed in again is switched to for its route")
    func anAccountSignedInAgainIsSwitchedTo() {
        showAlice()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.bob))
        userSessionManager.userIDs.removeAll { $0 == Self.bob }
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: Self.bob, error: nil))
        // Signed in again (its live session is still in `liveSessions`).
        userSessionManager.userIDs.append(Self.bob)
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-bob"), userID: Self.bob, awaitsRoom: false, animated: false)
        
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        #expect(selectedTab == .agents)
    }
    
    @Test("A tapped push of an account that is signing out is dropped, not switched to")
    func aRouteForAnAccountSigningOutIsDropped() {
        showAlice()
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.bob))
        
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-bob"), userID: Self.bob, awaitsRoom: false, animated: false)
        
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(selectedTab != .agents)
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }
    
    // AGENT-PLATFORM (1.0.4, lane U): only a route of an account not on this phone is stored during Add account; one
    // of an account signed in here leaves Add account for it (`RootFlowCoordinatorTests`, "Routes during Add account").
    @Test("A route stored while adding an account goes when adding it is cancelled")
    func cancellingAddingAnAccountDropsTheRouteStoredMeanwhile() {
        showAlice()
        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-carol"), userID: Self.carol, awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute != nil)
        
        rootFlowCoordinator.handleAuthenticationFlowAction(.cancelAddingAccount)
        
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
        #expect(selectedTab != .agents, "back on Alice's settings, not the card")
    }
    
    // MARK: - Helpers
    
    enum WaitingRouteReplacement {
        case switchAccount, roomList
    }
    
    /// Alice's flow is shown.
    private func showAlice() {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
    }
    
    /// The account's session comes up.
    private func restore(_ userID: String) {
        liveSessions.byUserID[userID] = UserSessionMock(.init(clientProxy: Self.makeClientProxy(userID: userID)))
        userSessionManagerCallbacks.send(.didRestoreSession(userID: userID))
    }
    
    private var selectedTab: UserSessionFlowCoordinator.HomeTab? {
        (navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>)?.selectedTab
    }
    
    private var toastTitles: [String] {
        userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
    }
    
    /// Lets the main actor's queued work run until `condition` holds, without a clock.
    private func settle(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() {
            await Task.yield()
        }
        try #require(condition())
    }
    
    private final class LiveSessions {
        var byUserID: [String: UserSessionMock] = [:]
    }
    
    /// Each wait ends when the test releases it, oldest first; after `releaseAll` a late one ends at once.
    private final class RestoreWaitGate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false
        private let cancellations = Count()
        
        var waitingCount: Int {
            waiters.count
        }
        
        /// The waits cancelled while held: a route dropped before its wait ended.
        var cancelledCount: Int {
            cancellations.value
        }
        
        func wait() async {
            guard !isOpen else { return }
            let cancellations = cancellations
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiters.append($0) }
            } onCancel: {
                cancellations.increment()
            }
        }
        
        func releaseOldest() {
            guard !waiters.isEmpty else {
                Issue.record("No wait to release")
                return
            }
            waiters.removeFirst().resume()
        }
        
        /// Ends every wait still held, and any that comes later, at the test's end.
        func releaseAll() {
            isOpen = true
            let held = waiters
            waiters.removeAll()
            held.forEach { $0.resume() }
        }
    }

    private final nonisolated class Count: Sendable {
        private let count = Mutex(0)
        
        var value: Int {
            count.withLock { $0 }
        }
        
        func increment() {
            count.withLock { $0 += 1 }
        }
    }

    private static func makeClientProxy(userID: String) -> ClientProxyMock {
        let clientProxy = ClientProxyMock(.init(userID: userID,
                                                deviceID: "\(userID)-device",
                                                roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded([RoomSummary].mockRooms)))))
        clientProxy.roomPreviewForIdentifierViaReturnValue = .success(RoomPreviewProxyMock.invited())
        return clientProxy
    }

    private var chatsSplitCoordinator: NavigationSplitCoordinator? {
        let tabCoordinator = navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>
        return tabCoordinator?.tabCoordinators.first as? NavigationSplitCoordinator
    }
}
