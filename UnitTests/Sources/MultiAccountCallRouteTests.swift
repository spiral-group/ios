//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM (1.0.4, multi-account iOS-3, rows 7 and 8 of DESIGNS/multi-account-ios.md): the operator, 2026-11-26,
// «ring for any account and switch to it on answer; no account switch during a call». An answered call of the account
// not shown is the one route that switches while a call is live, because that call is the one it opens: the root
// selects its account, then the account's flow joins it once. Nothing else switches while a call is live: not the
// switcher, not another account's route. A Recents redial opens in its account; one for an account no longer signed
// in is dropped, never placed in the account shown. With one account nothing changes.

import CallKit
import Combine
import Intents
import MatrixRustSDK
import PushKit
@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct MultiAccountCallRouteTests {
    private static let alice = "@alice:spiral.md"
    private static let bob = "@bob:spiral.md"
    private static let carol = "@carol:spiral.md"
    private static let dave = "@dave:spiral.md"
    private static let endTheCallToast = "End the call to switch accounts."
    /// Not joined in any mock account, so placing a call there ends in a teardown of its CallKit session by room:
    /// proof the call was placed, and in which account's client.
    private static let bobsCallRoomID = "!bob-call:spiral.md"
    private static let alicesCallRoomID = "!alice-call:spiral.md"

    private let navigationRootCoordinator = NavigationRootCoordinator()
    private let userSessionManager: UserSessionManagerMock
    private let userSessionManagerCallbacks = PassthroughSubject<UserSessionManagerCallback, Never>()
    private let callKitService = CallKitServiceMock(.init())
    private let aliceClientProxy: ClientProxyMock
    private let bobClientProxy: ClientProxyMock
    private let liveSessions = LiveSessions()
    private let userIndicatorController = UserIndicatorControllerMock()
    private let tearDowns = TearDowns()
    private let toasts = PassthroughSubject<String, Never>()
    private let notificationCenter = NotificationCenter()
    private let appMediator: AppMediatorMock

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

        let tearDowns = tearDowns
        callKitService.tearDownCallSessionForRoomIDClosure = { tearDowns.send($0) }
        userIndicatorController.submitIndicatorDelayClosure = { [toasts] indicator, _ in toasts.send(indicator.title) }

        let appMediator = AppMediatorMock(.init())
        (appMediator.windowManager as? WindowManagerMock)?.mainWindow = UIWindow()
        self.appMediator = appMediator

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
                                                  targetContext: .mock,
                                                  notificationCenter: notificationCenter)
        // A route waits for an account still restoring until that account restores; its wait is cancelled then.
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) }
    }

    // MARK: - Answering a call of the account not shown (contract 3)

    @Test("Answering a call of the account not shown switches to that account, then joins the call there once")
    func answeringAnotherAccountsCallSwitchesThenJoinsOnce() async throws {
        showAlice()
        answeredInCallKit(Self.bobsCallRoomID)
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.bobsCallRoomID }

        rootFlowCoordinator.handleAppRoute(.call(roomID: Self.bobsCallRoomID, isVoiceCall: true), userID: Self.bob, awaitsRoom: false, animated: false)

        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        try await placed.fulfill()
        #expect(bobClientProxy.roomForIdentifierReceivedInvocations.count { $0 == Self.bobsCallRoomID } == 1, "joined once, in Bob's account")
        #expect(!aliceClientProxy.roomForIdentifierReceivedInvocations.contains(Self.bobsCallRoomID), "never in the account that was shown")
        #expect(!toastTitles.contains(Self.endTheCallToast), "the live call is the one being opened")
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
        #expect(!tearDowns.values.contains(nil), "stopping Alice's flow doesn't end whatever call is live: that is Bob's answered call")
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }

    @Test("A call of the account not shown answered at a cold launch joins in that account once the first flow is up")
    func aColdLaunchAnswerOfAnotherAccountJoinsThere() async throws {
        answeredInCallKit(Self.bobsCallRoomID)
        rootFlowCoordinator.handleAppRoute(.call(roomID: Self.bobsCallRoomID, isVoiceCall: true), userID: Self.bob, awaitsRoom: false, animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute != nil, "kept for the first flow")
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.bobsCallRoomID }

        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.alice))

        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        try await placed.fulfill()
        #expect(bobClientProxy.roomForIdentifierReceivedInvocations.count { $0 == Self.bobsCallRoomID } == 1)
        #expect(!aliceClientProxy.roomForIdentifierReceivedInvocations.contains(Self.bobsCallRoomID))
        #expect(!toastTitles.contains(Self.endTheCallToast))
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
    }

    @Test("A call answered for an account still restoring joins in that account once it restores")
    func anAnswerForARestoringAccountJoinsThereOnceRestored() async throws {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        answeredInCallKit("!dave-call:spiral.md")

        rootFlowCoordinator.handleAppRoute(.call(roomID: "!dave-call:spiral.md", isVoiceCall: true), userID: Self.dave, awaitsRoom: false, animated: false)
        let daveClientProxy = Self.makeClientProxy(userID: Self.dave)
        liveSessions.byUserID[Self.dave] = UserSessionMock(.init(clientProxy: daveClientProxy))
        let placed = deferFulfillment(tearDowns.subject) { $0 == "!dave-call:spiral.md" }
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.dave))

        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.dave])
        try await placed.fulfill()
        #expect(daveClientProxy.roomForIdentifierReceivedInvocations.count { $0 == "!dave-call:spiral.md" } == 1)
        #expect(!aliceClientProxy.roomForIdentifierReceivedInvocations.contains("!dave-call:spiral.md"))
        #expect(!toastTitles.contains(Self.endTheCallToast))
    }

    // MARK: - No switch during a call (contract 4)

    @Test("The account switcher refuses while a call is live, and says to end the call first")
    func theSwitcherRefusesDuringACall() {
        showAlice()
        callKitService.ongoingCallRoomIDPublisher = .init(.init(Self.alicesCallRoomID))
        let shownRoot = navigationRootCoordinator.rootCoordinator

        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))

        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "a switch would end the call")
        #expect(navigationRootCoordinator.rootCoordinator === shownRoot)
        #expect(toastTitles.contains(Self.endTheCallToast))
    }

    @Test("A call of another account while a different call is still live is not switched to, and ends rather than stays answered")
    func anotherAccountsCallDuringADifferentLiveCallIsRefused() {
        showAlice()
        callKitService.ongoingCallRoomIDPublisher = .init(.init(Self.alicesCallRoomID))
        let shownRoot = navigationRootCoordinator.rootCoordinator

        rootFlowCoordinator.handleAppRoute(.call(roomID: Self.bobsCallRoomID, isVoiceCall: true), userID: Self.bob, awaitsRoom: false, animated: false)

        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(navigationRootCoordinator.rootCoordinator === shownRoot)
        #expect(toastTitles.contains(Self.endTheCallToast))
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == [Self.bobsCallRoomID],
                "whatever CallKit holds for it ends, so nothing is left answered without a screen")
        #expect(!aliceClientProxy.roomForIdentifierReceivedInvocations.contains(Self.bobsCallRoomID))
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }

    @Test("Add account refuses while a call is live, and says to end the call first: the sign-in would stop the flow")
    func addAccountRefusesDuringACall() {
        showAlice()
        callKitService.ongoingCallRoomIDPublisher = .init(.init(Self.alicesCallRoomID))
        let shownRoot = navigationRootCoordinator.rootCoordinator

        rootFlowCoordinator.handleUserSessionFlowAction(.addAccount)

        #expect(navigationRootCoordinator.rootCoordinator === shownRoot, "no sign-in over the call")
        #expect(rootFlowCoordinator.shownUserID == Self.alice)
        #expect(toastTitles.contains(Self.endTheCallToast))
        #expect(!callKitService.tearDownCallSessionForRoomIDCalled)
    }

    @Test("Another account's route for the room of the shown account's own live call is refused, not taken for its answer")
    func anotherAccountsRouteForTheShownAccountsCallIsRefused() {
        showAlice()
        callKitService.ongoingCallRoomIDPublisher = .init(.init(Self.alicesCallRoomID))
        callKitService.ongoingCallUserID = Self.alice

        rootFlowCoordinator.handleAppRoute(.call(roomID: Self.alicesCallRoomID, isVoiceCall: true), userID: Self.bob, awaitsRoom: false, animated: false)

        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(toastTitles.contains(Self.endTheCallToast))
        #expect(!callKitService.declineCallSessionForRoomIDCalled, "Alice's call in the room goes on")
    }

    @Test("A dropped route leaves a call another account holds in that room")
    func aDroppedRouteLeavesAnotherAccountsHeldCall() {
        showAlice()
        callKitService.heldCallPublisher = .init(.init(CallKitHeldCall(roomID: Self.alicesCallRoomID, displayName: "Held")))
        callKitService.heldCallUserID = Self.alice

        rootFlowCoordinator.handleAppRoute(.call(roomID: Self.alicesCallRoomID, isVoiceCall: true), userID: Self.bob, awaitsRoom: false, animated: false)

        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(!callKitService.declineCallSessionForRoomIDCalled, "Alice's held call goes on")
    }

    @Test("The switcher refuses while only a held call is left")
    func theSwitcherRefusesWithAHeldCall() {
        showAlice()
        callKitService.heldCallPublisher = .init(.init(CallKitHeldCall(roomID: Self.alicesCallRoomID, displayName: "Held")))

        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))

        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(toastTitles.contains(Self.endTheCallToast))
    }

    @Test("The switcher refuses while a call screen is opening, before CallKit has its call")
    func theSwitcherRefusesWhileACallScreenOpens() async {
        showAlice()
        let lookup = Lookup()
        aliceClientProxy.roomForIdentifierClosure = { _ in
            await lookup.started()
            return nil
        }
        rootFlowCoordinator.handleAppRoute(.call(roomID: Self.alicesCallRoomID, isVoiceCall: true), userID: Self.alice, awaitsRoom: false, animated: false)
        await lookup.waitUntilStarted()

        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))

        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(toastTitles.contains(Self.endTheCallToast))
        lookup.finish()
    }

    @Test("A call back from Recents for an account not signed in says to sign in to it")
    func aRedialOfASignedOutAccountSaysToSignIn() {
        showAlice()

        rootFlowCoordinator.handleAppRoute(.call(roomID: "!carol-call:spiral.md", isVoiceCall: true), userID: Self.carol, awaitsRoom: false, animated: false)

        #expect(toastTitles.contains("Sign in to that account to call back."))
    }

    @Test("A call answered for an account that signed out meanwhile ends rather than stays answered")
    func aCallOfASignedOutAccountEnds() {
        showAlice()
        answeredInCallKit("!carol-call:spiral.md")

        rootFlowCoordinator.handleAppRoute(.call(roomID: "!carol-call:spiral.md", isVoiceCall: true), userID: Self.carol, awaitsRoom: false, animated: false)

        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == ["!carol-call:spiral.md"])
        #expect(!toastTitles.contains("Sign in to that account to call back."), "an answered call isn't a call back")
    }

    @Test("A call answered for an account that doesn't restore in time ends with the route")
    func aCallForAnAccountThatDoesntRestoreEnds() async throws {
        rootFlowCoordinator.waitForAccountRestore = { }
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        answeredInCallKit("!dave-call:spiral.md")

        rootFlowCoordinator.handleAppRoute(.call(roomID: "!dave-call:spiral.md", isVoiceCall: true), userID: Self.dave, awaitsRoom: false, animated: false)

        for _ in 0..<100 where !callKitService.declineCallSessionForRoomIDCalled {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == ["!dave-call:spiral.md"])
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
    }

    // MARK: - Recents redial (contract 5)

    @Test("A Recents redial of the account not shown, with no call live, places the call in that account")
    func aRedialOfAnotherAccountPlacesItThere() async throws {
        showAlice()
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.bobsCallRoomID }

        rootFlowCoordinator.handleAppRoute(.call(roomID: Self.bobsCallRoomID, isVoiceCall: true), userID: Self.bob, awaitsRoom: false, animated: false)

        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        try await placed.fulfill()
        #expect(!aliceClientProxy.roomForIdentifierReceivedInvocations.contains(Self.bobsCallRoomID))
    }

    @Test("A Recents redial of an account no longer signed in is dropped, not placed in the account shown")
    func aRedialOfASignedOutAccountIsDropped() async throws {
        showAlice()
        let shownRoot = navigationRootCoordinator.rootCoordinator
        let placed = deferFailure(tearDowns.subject, timeout: .milliseconds(300)) { $0 == "!carol-call:spiral.md" }

        rootFlowCoordinator.handleAppRoute(.call(roomID: "!carol-call:spiral.md", isVoiceCall: true), userID: Self.carol, awaitsRoom: false, animated: false)

        try await placed.fulfill()
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(navigationRootCoordinator.rootCoordinator === shownRoot)
        #expect(!aliceClientProxy.roomForIdentifierReceivedInvocations.contains("!carol-call:spiral.md"), "no wrong-room join")
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
    }

    // MARK: - A call back to a bare room (one account at the call, or 1.0.3)

    private static let bareRoomID = "!bare:spiral.md"
    private static let openTheChatToast = "Open the chat to call back."

    @Test("With one account signed in, a call back to a bare room opens in it, as before, with no lookup")
    func withOneAccountABareRoomCallBackOpensInIt() async throws {
        userSessionManager.userIDs = [Self.alice]
        liveSessions.byUserID[Self.bob] = nil
        showAlice()
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.bareRoomID }

        callBack(Self.bareRoomID)

        try await placed.fulfill()
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(!bobClientProxy.roomSummaryForIdentifierCalled)
        #expect(!showedTheCallBackIndicator)
    }

    @Test("A Recents call back to a bare room goes from the intent to the root's lookup in the account that has it")
    func aRecentsIntentToABareRoomCallsBackInItsAccount() async throws {
        showAlice()
        notJoined(Self.bareRoomID, by: aliceClientProxy)
        joined(Self.bareRoomID, by: bobClientProxy)
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.bareRoomID }
        let person = INPerson(personHandle: INPersonHandle(value: Self.bareRoomID, type: .unknown),
                              nameComponents: nil, displayName: nil, image: nil, contactIdentifier: nil, customIdentifier: nil)
        let intent = INStartCallIntent(callRecordFilter: nil, callRecordToCallBack: nil, audioRoute: .unknown,
                                       destinationType: .normal, contacts: [person], callCapability: .audioCall)
        let callBack = try #require(AppCoordinator.callBack(for: intent, signedInUserIDs: userSessionManager.userIDs))

        rootFlowCoordinator.handleCallBack(callBack, animated: false)

        try await placed.fulfill()
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        let indicatorID = try #require(callBackIndicatorIDs.first)
        #expect(userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains(indicatorID))
    }

    @Test("At a cold launch a call back to a bare room waits for both accounts, then calls in the one that has it joined")
    func aColdLaunchBareRoomCallBackWaitsForTheRestores() async throws {
        let sessions = liveSessions.byUserID
        liveSessions.byUserID = [:]
        joined(Self.bareRoomID, by: bobClientProxy)
        notJoined(Self.bareRoomID, by: aliceClientProxy)
        let restoreWait = Lookup()
        rootFlowCoordinator.waitForAccountRestore = { await restoreWait.started() }
        callBack(Self.bareRoomID)
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.bareRoomID }
        #expect(await restoreWait.waitUntilStarted(within: .seconds(2)), "the call back is running, waiting for the restores")

        liveSessions.byUserID[Self.alice] = sessions[Self.alice]
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.alice))
        await settle()
        #expect(!bobClientProxy.roomSummaryForIdentifierCalled, "nothing decided while Bob restores")
        #expect(!aliceClientProxy.roomSummaryForIdentifierCalled)
        liveSessions.byUserID[Self.bob] = sessions[Self.bob]
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.bob))

        try await placed.fulfill()
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        #expect(!aliceClientProxy.roomForIdentifierReceivedInvocations.contains(Self.bareRoomID), "never placed as Alice")
        restoreWait.finish()
    }

    @Test("A call back to a bare room both accounts have, one still restoring, isn't guessed: it says to open the chat")
    func aBareRoomBothAccountsHaveIsNotGuessed() async throws {
        let bob = liveSessions.byUserID[Self.bob]
        liveSessions.byUserID[Self.bob] = nil
        showAlice()
        joined(Self.bareRoomID, by: aliceClientProxy)
        joined(Self.bareRoomID, by: bobClientProxy)
        let toast = deferFulfillment(toasts) { $0 == Self.openTheChatToast }
        let restoreWait = Lookup()
        rootFlowCoordinator.waitForAccountRestore = { await restoreWait.started() }

        callBack(Self.bareRoomID)
        #expect(await restoreWait.waitUntilStarted(within: .seconds(2)), "it waits for Bob's restore")
        #expect(!aliceClientProxy.roomSummaryForIdentifierCalled, "nothing decided as Alice while Bob restores")
        liveSessions.byUserID[Self.bob] = bob
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.bob))

        try await toast.fulfill()
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(tearDowns.values.isEmpty, "nothing placed")
        restoreWait.finish()
    }

    @Test("A call back to a bare room whose other account doesn't restore in time says to open the chat")
    func aBareRoomCallBackWhoseRestoreTimesOutSaysToOpenTheChat() async throws {
        rootFlowCoordinator.waitForAccountRestore = { }
        liveSessions.byUserID[Self.bob] = nil
        showAlice()
        joined(Self.bareRoomID, by: aliceClientProxy)
        let toast = deferFulfillment(toasts) { $0 == Self.openTheChatToast }

        callBack(Self.bareRoomID)

        try await toast.fulfill()
        #expect(tearDowns.values.isEmpty, "never placed as Alice, the one live")
        #expect(!aliceClientProxy.roomSummaryForIdentifierCalled)
    }

    @Test("A restore failing during the wait takes its account out, and the call back goes on with the rest")
    func aFailedRestoreDuringTheWaitIsLookedAtAgain() async throws {
        liveSessions.byUserID[Self.bob] = nil
        showAlice()
        joined(Self.bareRoomID, by: aliceClientProxy)
        let restoreWait = Lookup()
        rootFlowCoordinator.waitForAccountRestore = { await restoreWait.started() }
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.bareRoomID }
        callBack(Self.bareRoomID)
        #expect(await restoreWait.waitUntilStarted(within: .seconds(2)))

        userSessionManager.userIDs = [Self.alice]
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: Self.bob, error: .failedRestoringSession))

        try await placed.fulfill()
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "Alice, the one account left, has the room")
        restoreWait.finish()
    }

    @Test("A call back with an account whose check doesn't answer in time isn't guessed, though the other has the room")
    func aCheckThatDoesNotAnswerBlocksTheCallBack() async throws {
        rootFlowCoordinator.callBackRoomCheckTimeout = .milliseconds(20)
        showAlice()
        let lookup = Lookup()
        aliceClientProxy.roomForIdentifierClosure = { _ in
            await lookup.started()
            return nil
        }
        joined(Self.bareRoomID, by: bobClientProxy)
        let toast = deferFulfillment(toasts) { $0 == Self.openTheChatToast }

        callBack(Self.bareRoomID)

        try await toast.fulfill()
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "Alice's unknown answer blocks Bob's")
        #expect(tearDowns.values.isEmpty)
        lookup.finish()
    }

    @Test("A call back whose every room check times out says to open the chat")
    func aBareRoomCallBackWhoseChecksTimeOutSaysToOpenTheChat() async throws {
        rootFlowCoordinator.callBackRoomCheckTimeout = .milliseconds(20)
        showAlice()
        let lookup = Lookup()
        aliceClientProxy.roomForIdentifierClosure = { _ in
            await lookup.started()
            return nil
        }
        bobClientProxy.roomForIdentifierClosure = { _ in
            await lookup.started()
            return nil
        }
        let toast = deferFulfillment(toasts) { $0 == Self.openTheChatToast }

        callBack(Self.bareRoomID)

        try await toast.fulfill()
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(tearDowns.values.isEmpty)
        lookup.finish()
    }

    @Test("A call back finds its account through a room lookup that answers in time, when the room list doesn't have it")
    func aRoomLookupInTimeFindsTheAccount() async throws {
        showAlice()
        notJoined(Self.bareRoomID, by: aliceClientProxy)
        let bobsRoom = JoinedRoomProxyMock(.init(id: Self.bareRoomID, ownUserID: Self.bob))
        let bobsLookups = bobClientProxy
        bobClientProxy.roomForIdentifierClosure = { _ in
            // The check finds the room; the flow placing the call finds it gone, and ends it.
            bobsLookups.roomForIdentifierCallsCount == 1 ? .joined(bobsRoom) : nil
        }
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.bareRoomID }

        callBack(Self.bareRoomID)

        try await placed.fulfill()
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
    }

    @Test("A call back to a bare room is dropped by whatever the person does during its lookup",
          arguments: CallBackInterruption.allCases)
    func aBareRoomCallBackIsDroppedByWhatTheyDo(interruption: CallBackInterruption) async throws {
        let ongoingCall = CurrentValueSubject<String?, Never>(nil)
        callKitService.ongoingCallRoomIDPublisher = ongoingCall.asCurrentValuePublisher()
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        showAlice()
        let lookup = Lookup()
        let bobsRoom = JoinedRoomProxyMock(.init(id: Self.bareRoomID, ownUserID: Self.bob))
        aliceClientProxy.roomForIdentifierClosure = { _ in nil }
        let bobsLookups = bobClientProxy
        bobClientProxy.roomForIdentifierClosure = { _ in
            guard bobsLookups.roomForIdentifierCallsCount == 1 else { return nil }
            await lookup.started()
            return .joined(bobsRoom)
        }
        callBack(Self.bareRoomID)
        await lookup.waitUntilStarted()
        let indicatorID = try #require(rootFlowCoordinator.callBackIndicatorID)

        switch interruption {
        case .anotherRoute:
            rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        case .anotherTap:
            callBack("!other:spiral.md")
        case .accountSelected:
            userSessionManagerCallbacks.send(.didSelectAccount(userID: Self.alice, animated: false))
        case .accountAction:
            rootFlowCoordinator.handleUserSessionFlowAction(.clearCache)
        case .accountRemoved:
            userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.bob))
        case .appWentToTheBackground:
            goHome()
        case .callStarted:
            ongoingCall.send(Self.alicesCallRoomID)
        case .ringArrived:
            ringActions.send(.receivedIncomingCallRequest)
        }
        let placed = deferFailure(tearDowns.subject, timeout: .milliseconds(300)) { $0 == Self.bareRoomID }
        lookup.finish()

        try await placed.fulfill()
        #expect(userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains(indicatorID), "the loading indicator goes with it")
        #expect(!userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID).contains(Self.bob), "the stale tap is dropped")
        if interruption != .anotherTap { // The second tap has no owner and says so; the first says nothing.
            #expect(!toastTitles.contains(Self.openTheChatToast))
        }
    }

    @Test("Face ID's app lock, Control Centre or a prompt, which resign active without leaving, keep the call back")
    func resigningActiveWithoutLeavingKeepsTheCallBack() async throws {
        showAlice()
        notJoined(Self.bareRoomID, by: aliceClientProxy)
        let lookup = Lookup()
        let bobsRoom = JoinedRoomProxyMock(.init(id: Self.bareRoomID, ownUserID: Self.bob))
        let bobsLookups = bobClientProxy
        bobClientProxy.roomForIdentifierClosure = { _ in
            guard bobsLookups.roomForIdentifierCallsCount == 1 else { return nil }
            await lookup.started()
            return .joined(bobsRoom)
        }
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.bareRoomID }
        callBack(Self.bareRoomID)
        await lookup.waitUntilStarted()

        notificationCenter.post(name: UIApplication.willResignActiveNotification, object: nil)
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        lookup.finish()

        try await placed.fulfill()
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
    }

    @Test("The call back's loading indicator waits a moment, so a fast call back shows none")
    func theCallBackIndicatorIsDelayed() throws {
        showAlice()

        callBack(Self.bareRoomID)

        let submitted = try #require(userIndicatorController.submitIndicatorDelayReceivedInvocations.last { $0.indicator.id.hasPrefix("RootFlowCoordinator-CallBack") })
        #expect(submitted.delay == .milliseconds(500))
        rootFlowCoordinator.cancelCallBackResolution()
    }

    @Test("A second call back has its own loading indicator, which the first one's end doesn't take away")
    func aSecondCallBackKeepsItsIndicator() {
        showAlice()
        rootFlowCoordinator.waitForAccountRestore = { try? await Task.sleep(for: .seconds(60)) }
        liveSessions.byUserID[Self.bob] = nil

        callBack(Self.bareRoomID)
        callBack("!other:spiral.md")

        let ids = callBackIndicatorIDs
        #expect(ids.count == 2)
        #expect(Set(ids).count == 2, "each its own")
        let retracted = userIndicatorController.retractIndicatorWithIdReceivedInvocations
        #expect(retracted.contains(ids[0]))
        #expect(!retracted.contains(ids[1]), "the second one's still shows")
        rootFlowCoordinator.cancelCallBackResolution()
    }

    @Test("Going to the background drops a call back still waiting for its account, not an answered call waiting for it")
    func goingToTheBackgroundDropsAWaitingCallBack() {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        rootFlowCoordinator.handleCallBack(.details(.init(roomID: "!dave-call:spiral.md", isVoiceCall: true, userID: Self.dave)), animated: false)

        goHome()
        let daveClientProxy = Self.makeClientProxy(userID: Self.dave)
        liveSessions.byUserID[Self.dave] = UserSessionMock(.init(clientProxy: daveClientProxy))
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.dave))

        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "not placed once Dave is back")
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == ["!dave-call:spiral.md"])
    }

    @Test("Going to the background keeps an answered call waiting for its account")
    func goingToTheBackgroundKeepsAnAnsweredCallWaiting() {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        answeredInCallKit("!dave-call:spiral.md")
        rootFlowCoordinator.handleAppRoute(.call(roomID: "!dave-call:spiral.md", isVoiceCall: true), userID: Self.dave, awaitsRoom: false, animated: false)

        goHome()
        let daveClientProxy = Self.makeClientProxy(userID: Self.dave)
        liveSessions.byUserID[Self.dave] = UserSessionMock(.init(clientProxy: daveClientProxy))
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.dave))

        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.dave])
    }

    @Test("A call back delivered cold into the background, never in the foreground since, is placed: Siri or CarPlay on a locked phone")
    func aColdBackgroundDeliveryIsPlaced() async throws {
        showAlice()
        appMediator.appState = .background
        let pausing = PausingSpy()
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.alicesCallRoomID }
        let notificationCenter = notificationCenter
        // UIKit may post this as the scene connects; the person was never in the app.
        userSessionManager.resumeServicesClosure = { notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil) }

        await AppCoordinator.deliverCallBack(.details(.init(roomID: Self.alicesCallRoomID, isVoiceCall: true, userID: Self.alice)),
                                             animated: false, to: rootFlowCoordinator, userSessionManager: userSessionManager, pausing: pausing)

        try await placed.fulfill()
        #expect(userSessionManager.resumeServicesCalled, "the services resume for it")
        #expect(pausing.pauses == 0)
    }

    @Test("A call back delivered in the foreground is dropped when the person goes Home before it is placed, and the services pause")
    func aCallBackLeftDuringItsDeliveryIsDropped() async throws {
        showAlice()
        let pausing = PausingSpy()
        let placed = deferFailure(tearDowns.subject, timeout: .milliseconds(300)) { $0 == Self.alicesCallRoomID }
        userSessionManager.resumeServicesClosure = { goHome() }

        await AppCoordinator.deliverCallBack(.details(.init(roomID: Self.alicesCallRoomID, isVoiceCall: true, userID: Self.alice)),
                                             animated: false, to: rootFlowCoordinator, userSessionManager: userSessionManager, pausing: pausing)

        try await placed.fulfill()
        #expect(userSessionManager.resumeServicesCalled)
        #expect(pausing.pauses == 1, "paused again, as the background path does")
    }

    @Test("A call back is dropped on going Home once the app was in the foreground after it came, as its observers see",
          arguments: ArrivalThenHome.allCases)
    func aCallBackIsDroppedOnceTheAppWasInTheForeground(arrival: ArrivalThenHome) async throws {
        showAlice()
        appMediator.appState = arrival == .inactive ? .inactive : .background
        let pausing = PausingSpy()
        let placed = deferFailure(tearDowns.subject, timeout: .milliseconds(300)) { $0 == Self.alicesCallRoomID }
        let notificationCenter = notificationCenter
        userSessionManager.resumeServicesClosure = {
            switch arrival {
            case .backgroundThenWillEnterForeground:
                notificationCenter.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            case .backgroundThenDidBecomeActive:
                notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
            case .inactive:
                break
            }
            goHome()
        }

        await AppCoordinator.deliverCallBack(.details(.init(roomID: Self.alicesCallRoomID, isVoiceCall: true, userID: Self.alice)),
                                             animated: false, to: rootFlowCoordinator, userSessionManager: userSessionManager, pausing: pausing)

        try await placed.fulfill()
        #expect(pausing.pauses == 1)
    }

    @Test("A call back through a bounce, out of the app and back during its delivery, is placed: the person is looking")
    func aBouncedCallBackIsPlaced() async throws {
        showAlice()
        let pausing = PausingSpy()
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.alicesCallRoomID }
        userSessionManager.resumeServicesClosure = {
            goHome()
            comeBack()
        }

        await AppCoordinator.deliverCallBack(.details(.init(roomID: Self.alicesCallRoomID, isVoiceCall: true, userID: Self.alice)),
                                             animated: false, to: rootFlowCoordinator, userSessionManager: userSessionManager, pausing: pausing)

        try await placed.fulfill()
        #expect(pausing.pauses == 0)
    }

    @Test("A call back waiting for account B, re-stored while the shown account clears its cache, is still dropped on going Home")
    func aReStoredCallBackIsStillACallBack() {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        rootFlowCoordinator.handleCallBack(.details(.init(roomID: "!dave-call:spiral.md", isVoiceCall: true, userID: Self.dave)), animated: false)
        rootFlowCoordinator.handleUserSessionFlowAction(.clearCache)
        let daveClientProxy = Self.makeClientProxy(userID: Self.dave)
        liveSessions.byUserID[Self.dave] = UserSessionMock(.init(clientProxy: daveClientProxy))
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.dave))
        #expect(rootFlowCoordinator.pendingAppRoute?.callBack != nil, "re-stored for the next flow, still a call back")

        goHome()
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.alice))

        #expect(!userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID).contains(Self.dave), "not placed")
        #expect(callKitService.declineCallSessionForRoomIDReceivedInvocations == ["!dave-call:spiral.md"])
    }

    @Test("A ring CallKit refused for another account, which nobody sees, doesn't stop a switch or that account's route")
    func anUnseenRingDoesNotBlockSwitches() async {
        let callProvider = CXProviderMock(.init())
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in
            completion(CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        let recents = IsolatedRecents()
        let service = CallKitService(callProvider: callProvider, callController: AcceptingCallController(), roomRouting: recents.routing)
        let sessions = CurrentValueSubject<[UserSessionProtocol], Never>(userSessionManager.sessionsPublisher.value)
        service.observeSessions(sessions.asCurrentValuePublisher())
        let root = RootFlowCoordinator(navigationRootCoordinator: NavigationRootCoordinator(),
                                       userSessionManager: userSessionManager,
                                       callKitService: service,
                                       appLockService: AppLockServiceMock(),
                                       bugReportService: BugReportServiceMock(.init()),
                                       appMediator: appMediator,
                                       appSettings: .volatile(),
                                       appHooks: AppHooks(),
                                       analyticsService: AnalyticsServiceMock(.init()),
                                       userIndicatorController: userIndicatorController,
                                       targetContext: .mock,
                                       notificationCenter: notificationCenter)
        root.handleAppRoute(.roomList, animated: false)
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30)
        push.dict[CallKitNotificationKey.roomID.rawValue] = Self.bobsCallRoomID
        push.dict[CallKitNotificationKey.receiverID.rawValue] = Self.bob
        await waitForConfirmation { confirmation in
            service.pushRegistry(PKPushRegistry(queue: nil), didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        #expect(!service.hasCallInProgress, "precondition: Bob's ring is seen nowhere")

        root.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))
        sessions.send(sessions.value.reversed()) // Bob first, as the manager orders a switch.
        #expect(!service.hasCallInProgress, "Bob's flow wasn't shown the ring either")
        root.handleUserSessionFlowAction(.switchAccount(userID: Self.alice))

        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob, Self.alice], "and back")
        #expect(!toastTitles.contains(Self.endTheCallToast))
    }

    @Test("A flow stopping while it shows an in-app ring leaves no call in progress, so a switch goes through")
    func aStoppedFlowsRingDoesNotBlockASwitch() async throws {
        let callProvider = CXProviderMock(.init())
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in
            completion(CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        let recents = IsolatedRecents()
        let service = CallKitService(callProvider: callProvider, callController: AcceptingCallController(), roomRouting: recents.routing)
        service.observeSessions(userSessionManager.sessionsPublisher)
        let root = RootFlowCoordinator(navigationRootCoordinator: NavigationRootCoordinator(),
                                       userSessionManager: userSessionManager,
                                       callKitService: service,
                                       appLockService: AppLockServiceMock(),
                                       bugReportService: BugReportServiceMock(.init()),
                                       appMediator: appMediator,
                                       appSettings: .volatile(),
                                       appHooks: AppHooks(),
                                       analyticsService: AnalyticsServiceMock(.init()),
                                       userIndicatorController: userIndicatorController,
                                       targetContext: .mock,
                                       notificationCenter: notificationCenter)
        root.handleAppRoute(.roomList, animated: false)
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30)
        push.dict[CallKitNotificationKey.roomID.rawValue] = Self.alicesCallRoomID
        push.dict[CallKitNotificationKey.receiverID.rawValue] = Self.alice
        await waitForConfirmation { confirmation in
            service.pushRegistry(PKPushRegistry(queue: nil), didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        for _ in 0..<100 where !service.hasCallInProgress {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(service.hasCallInProgress, "precondition: Alice's flow shows the in-app ring")

        root.handleUserSessionFlowAction(.clearCache) // A stop no call refuses.
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.alice))
        #expect(!service.hasCallInProgress, "the flow that showed it stopped, and the next one wasn't shown it")
        root.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))

        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
    }

    @Test("While a call of ours is only ringing, the switcher and another account's route are refused")
    func aRingingCallRefusesSwitches() {
        showAlice()
        callKitService.hasCallInProgress = true

        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-bob"), userID: Self.bob, awaitsRoom: false, animated: false)

        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(toastTitles.filter { $0 == Self.endTheCallToast }.count == 2)
    }

    @Test("A cold-launch redial stored for the first flow is dropped when the person goes Home before it starts")
    func aStoredColdRedialIsDroppedOnGoingHome() async throws {
        rootFlowCoordinator.handleCallBack(.details(.init(roomID: Self.alicesCallRoomID, isVoiceCall: true, userID: Self.alice)), animated: false)
        #expect(rootFlowCoordinator.pendingAppRoute?.callBack != nil, "precondition: kept for the first flow")
        let placed = deferFailure(tearDowns.subject, timeout: .milliseconds(300)) { $0 == Self.alicesCallRoomID }

        goHome()
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.alice))

        try await placed.fulfill()
        #expect(rootFlowCoordinator.pendingAppRoute == nil)
        #expect(!aliceClientProxy.roomForIdentifierReceivedInvocations.contains(Self.alicesCallRoomID))
    }

    @Test("A call answered at a cold launch and stored for the first flow survives going to the background")
    func aStoredAnsweredCallSurvivesTheBackground() async throws {
        answeredInCallKit(Self.alicesCallRoomID)
        rootFlowCoordinator.handleAppRoute(.call(roomID: Self.alicesCallRoomID, isVoiceCall: true), userID: Self.alice, awaitsRoom: false, animated: false)
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.alicesCallRoomID }

        goHome()
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.alice))

        try await placed.fulfill()
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
    }

    @Test("A call back during the wait for an account's restore is dropped by a newer route, and nothing comes of the restore")
    func aCallBackIsDroppedDuringTheRestoreWait() async throws {
        let bob = liveSessions.byUserID[Self.bob]
        liveSessions.byUserID[Self.bob] = nil
        showAlice()
        joined(Self.bareRoomID, by: bobClientProxy)
        notJoined(Self.bareRoomID, by: aliceClientProxy)
        let restoreWait = Lookup()
        rootFlowCoordinator.waitForAccountRestore = { await restoreWait.started() }
        callBack(Self.bareRoomID)
        #expect(await restoreWait.waitUntilStarted(within: .seconds(2)))

        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        let placed = deferFailure(tearDowns.subject, timeout: .milliseconds(300)) { $0 == Self.bareRoomID }
        liveSessions.byUserID[Self.bob] = bob
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.bob))

        try await placed.fulfill()
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(!toastTitles.contains(Self.openTheChatToast))
        restoreWait.finish()
    }

    @Test("A call back to a bare room replaces a tapped push still waiting for its account: the newest tap wins")
    func aCallBackReplacesARouteWaitingForItsAccount() {
        showAlice()
        userSessionManager.userIDs.append(Self.dave)
        rootFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "appr-dave"), userID: Self.dave, awaitsRoom: false, animated: false)
        rootFlowCoordinator.waitForAccountRestore = { }

        callBack(Self.bareRoomID)
        let daveClientProxy = Self.makeClientProxy(userID: Self.dave)
        liveSessions.byUserID[Self.dave] = UserSessionMock(.init(clientProxy: daveClientProxy))
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.dave))

        #expect(!userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID).contains(Self.dave), "the waiting push isn't opened")
    }

    // MARK: - A call back by a number of the phone book (1.0.5)

    private static let olena = "@olena:spiral.md"
    private static let olenasChatID = "!olena:spiral.md"

    @Test("A call back to a person calls in the direct chat both have joined, in the account that found them")
    func aCallBackToAPersonCallsInTheirChat() async throws {
        showAlice()
        chat(with: .join, in: bobClientProxy)
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.olenasChatID }

        callBackOlena(from: Self.bob)

        try await placed.fulfill()
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        #expect(!aliceClientProxy.directRoomOrPendingInviteForUserIDCalled, "the other account isn't asked")
    }

    @Test("Somebody who left the chat, hasn't joined it or can't be asked about isn't rung: the chat opens",
          arguments: [MembershipState.leave, .invite, .ban, nil])
    func whoIsNotInTheChatIsNotRung(membership: MembershipState?) async throws {
        showAlice()
        chat(with: membership, in: bobClientProxy)
        let opened = openedRoutes()

        callBackOlena(from: Self.bob)

        try await eventually { !opened.routes.isEmpty }
        #expect(opened.routes == [.room(roomID: Self.olenasChatID, via: [])])
        await settle()
        #expect(!tearDowns.values.contains(Self.olenasChatID), "nothing placed")
    }

    @Test("Without a chat with the person yet, their profile opens and no chat is made")
    func withoutAChatTheProfileOpens() async throws {
        showAlice()
        bobClientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success(nil) }
        let opened = openedRoutes()

        callBackOlena(from: Self.bob)

        try await eventually { !opened.routes.isEmpty }
        #expect(opened.routes == [.userProfile(userID: Self.olena)])
        #expect(!bobClientProxy.createRoomCalled)
        #expect(tearDowns.values.allSatisfy { $0 == nil }, "nothing placed")
    }

    @Test("At a cold launch a call back to a person waits for their account alone")
    func aCallBackToAPersonWaitsForItsAccount() async throws {
        let bob = liveSessions.byUserID[Self.bob]
        liveSessions.byUserID[Self.bob] = nil
        showAlice()
        chat(with: .join, in: bobClientProxy)
        let restoreWait = Lookup()
        rootFlowCoordinator.waitForAccountRestore = { await restoreWait.started() }
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.olenasChatID }

        callBackOlena(from: Self.bob)
        #expect(await restoreWait.waitUntilStarted(within: .seconds(2)))
        #expect(!bobClientProxy.directRoomOrPendingInviteForUserIDCalled)
        liveSessions.byUserID[Self.bob] = bob
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.bob))

        try await placed.fulfill()
        restoreWait.finish()
    }

    @Test("A call back to a person never dials over a ring that came meanwhile")
    func aRingDropsACallBackToAPerson() async {
        let actions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = actions.eraseToAnyPublisher()
        showAlice()
        let lookup = Lookup()
        bobClientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success(Self.olenasChatID) }
        bobClientProxy.roomForIdentifierClosure = { _ in
            await lookup.started()
            return nil
        }

        callBackOlena(from: Self.bob)
        #expect(await lookup.waitUntilStarted(within: .seconds(2)))
        actions.send(.receivedIncomingCallRequest)
        lookup.finish()
        await settle()

        #expect(tearDowns.values.isEmpty)
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "neither called nor opened")
    }

    @Test("A call back to a person from an account signing out says to sign in, and calls from no other")
    func anAccountSigningOutCallsNobodyBack() async {
        showAlice()
        chat(with: .join, in: bobClientProxy)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.bob))
        callBackOlena(from: Self.bob)
        await settle()
        #expect(toastTitles.contains("Sign in to that account to call back."))
        #expect(tearDowns.values.isEmpty)
    }

    @Test("A tap on the contact card of somebody the phone book didn't find says so and calls nobody")
    func aCardOfSomebodyNotFoundSaysSo() async {
        showAlice()
        rootFlowCoordinator.handleCallBack(.nobodyFound, animated: false)
        await settle()
        #expect(toastTitles == ["Spiral can't find this person by their number."])
        #expect(tearDowns.values.isEmpty)
    }

    private func callBackOlena(from accountID: String) {
        rootFlowCoordinator.handleCallBack(.person(personID: Self.olena, accountID: accountID, isVoiceCall: true), animated: false)
    }

    /// The account's chat with Olena, whose membership of it is this; `nil`: the server doesn't say. Once it was asked about, the chat
    /// isn't found, so that a call placed there ends in its teardown.
    private func chat(with membership: MembershipState?, in clientProxy: ClientProxyMock) {
        let room = JoinedRoomProxyMock(.init(id: Self.olenasChatID))
        var isAsked = false
        room.getUpdatedMemberUserIDClosure = { userID in
            isAsked = true
            guard let membership else { return .failure(.sdkError(ClientProxyMockError.generic)) }
            return .success(RoomMemberProxyMock(with: .init(userID: userID, membership: membership)))
        }
        clientProxy.directRoomOrPendingInviteForUserIDClosure = { $0 == Self.olena ? .success(Self.olenasChatID) : .success(nil) }
        clientProxy.roomForIdentifierClosure = { _ in isAsked ? nil : .joined(room) }
    }

    private final class OpenedRoutes {
        var routes: [AppRoute] = []
    }

    /// The routes kept for an account as it is switched to.
    private func openedRoutes() -> OpenedRoutes {
        let opened = OpenedRoutes()
        let select = userSessionManager.selectAccountUserIDAnimatedClosure
        userSessionManager.selectAccountUserIDAnimatedClosure = { [rootFlowCoordinator] userID, isAnimated in
            rootFlowCoordinator.pendingAppRoute.map { opened.routes.append($0.appRoute) }
            select?(userID, isAnimated)
        }
        return opened
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    enum CallBackInterruption: CaseIterable {
        case anotherRoute, anotherTap, accountSelected, accountAction, accountRemoved, appWentToTheBackground, callStarted, ringArrived
    }

    /// The presence observers: a call back arriving in the background, or inactive, then the app coming to the
    /// foreground (or not), then Home.
    enum ArrivalThenHome: CaseIterable {
        case backgroundThenWillEnterForeground, backgroundThenDidBecomeActive, inactive
    }

    /// The person goes Home: the app is in the background.
    private func goHome() {
        appMediator.appState = .background
        notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    /// The person comes back to the app.
    private func comeBack() {
        notificationCenter.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        appMediator.appState = .active
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    /// CallKit accepting every transaction.
    private final class AcceptingCallController: CXCallControllerProtocol {
        func request(_ transaction: CXTransaction) async throws { }

        func request(_ transaction: CXTransaction, completion: @escaping @Sendable (Error?) -> Void) {
            completion(nil)
        }
    }

    /// The app's pause of its client services, counted.
    private final class PausingSpy: ClientServicesPausing {
        private(set) var pauses = 0

        func scheduleDelayedPauseServices() {
            pauses += 1
        }
    }

    /// A Recents call back to `roomID`, a bare room.
    private func callBack(_ roomID: String) {
        rootFlowCoordinator.handleCallBack(.room(roomID: roomID, isVoiceCall: true), animated: false)
    }

    private var showedTheCallBackIndicator: Bool {
        !callBackIndicatorIDs.isEmpty
    }

    /// The call backs' loading indicators submitted, in order.
    private var callBackIndicatorIDs: [String] {
        userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.id).filter { $0.hasPrefix("RootFlowCoordinator-CallBack") }
    }

    /// Lets the call back run whatever it would after a restore.
    private func settle() async {
        for _ in 0..<20 {
            await Task.yield()
        }
    }

    /// `roomID` is joined in `clientProxy`'s room list.
    private func joined(_ roomID: String, by clientProxy: ClientProxyMock) {
        clientProxy.roomSummaryForIdentifierClosure = { $0 == roomID ? .mock(id: roomID, name: "Bare", isJoined: true) : nil }
    }

    /// `roomID` is in `clientProxy`'s room list, not joined.
    private func notJoined(_ roomID: String, by clientProxy: ClientProxyMock) {
        clientProxy.roomSummaryForIdentifierClosure = { $0 == roomID ? .mock(id: roomID, name: "Bare", isJoined: false) : nil }
    }

    // MARK: - One account (nothing changes)

    @Test("With one account, an answered call joins in it without a switch or a toast", arguments: ["@alice:spiral.md", nil] as [String?])
    func withOneAccountAnAnsweredCallJoinsWithoutASwitch(userID: String?) async throws {
        userSessionManager.userIDs = [Self.alice]
        liveSessions.byUserID[Self.bob] = nil
        showAlice()
        answeredInCallKit(Self.alicesCallRoomID)
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.alicesCallRoomID }

        rootFlowCoordinator.handleAppRoute(.call(roomID: Self.alicesCallRoomID, isVoiceCall: true), userID: userID, awaitsRoom: false, animated: false)

        try await placed.fulfill()
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(aliceClientProxy.roomForIdentifierReceivedInvocations.count { $0 == Self.alicesCallRoomID } == 1)
        #expect(!toastTitles.contains(Self.endTheCallToast))
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
    }

    // MARK: - Helpers

    /// Alice's flow is shown.
    private func showAlice() {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
    }

    /// CallKit's answer has made the room's call the live one before its route arrives, as `CallKitService` does.
    private func answeredInCallKit(_ roomID: String) {
        callKitService.ongoingCallRoomIDPublisher = .init(.init(roomID))
    }

    private var toastTitles: [String] {
        userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
    }

    /// Room lookups that say when the first has started and return only once finished.
    private final class Lookup: @unchecked Sendable {
        private let lock = NSLock()
        private var hasStarted = false
        private var isFinished = false
        private var startWaiters: [CheckedContinuation<Void, Never>] = []
        private var finishWaiters: [CheckedContinuation<Void, Never>] = []

        func started() async {
            let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
                hasStarted = true
                defer { startWaiters = [] }
                return startWaiters
            }
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock {
                    guard !isFinished else { return true }
                    finishWaiters.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }

        /// Whether the first lookup started within `timeout`.
        func waitUntilStarted(within timeout: Duration) async -> Bool {
            let timer = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.resumeStartWaiters()
            }
            await waitUntilStarted()
            timer.cancel()
            return lock.withLock { hasStarted }
        }

        private func resumeStartWaiters() {
            let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
                defer { startWaiters = [] }
                return startWaiters
            }
            waiters.forEach { $0.resume() }
        }

        func waitUntilStarted() async {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock {
                    guard !hasStarted else { return true }
                    startWaiters.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }

        func finish() {
            let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
                isFinished = true
                defer { finishWaiters = [] }
                return finishWaiters
            }
            waiters.forEach { $0.resume() }
        }
    }

    private final class LiveSessions {
        var byUserID: [String: UserSessionMock] = [:]
    }

    /// Every `tearDownCallSession(forRoomID:)`: `nil` ends whatever call is live.
    private final class TearDowns {
        let subject = PassthroughSubject<String?, Never>()
        private(set) var values: [String?] = []

        func send(_ roomID: String?) {
            values.append(roomID)
            subject.send(roomID)
        }
    }

    private static func makeClientProxy(userID: String) -> ClientProxyMock {
        let clientProxy = ClientProxyMock(.init(userID: userID,
                                                deviceID: "\(userID)-device",
                                                roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded([RoomSummary].mockRooms)))))
        clientProxy.roomPreviewForIdentifierViaReturnValue = .success(RoomPreviewProxyMock.invited())
        return clientProxy
    }
}

// MARK: - The signing-out placeholder (1.0.5)

// AGENT-PLATFORM (1.0.5): the signing-out placeholder hands over to the first account restored by selecting it, and that
// selection dropped a call back to a bare room still being resolved, silently; a second tap worked.
extension MultiAccountCallRouteTests {
    @Test("A call back to a bare room tapped while the signing-out placeholder is up outlives its handover and calls in the account that has it")
    func aCallBackOutlivesThePlaceholderHandover() async throws {
        let carolClientProxy = Self.makeClientProxy(userID: Self.carol)
        let carol = UserSessionMock(.init(clientProxy: carolClientProxy))
        let bob = liveSessions.byUserID[Self.bob]
        showAlice()
        showThePlaceholderWithAliceGone(restoring: [Self.bob, Self.carol])
        notJoined(Self.bareRoomID, by: bobClientProxy)
        joined(Self.bareRoomID, by: carolClientProxy)
        let restoreWait = Lookup()
        rootFlowCoordinator.waitForAccountRestore = { await restoreWait.started() }
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.bareRoomID }
        callBack(Self.bareRoomID)
        #expect(await restoreWait.waitUntilStarted(within: .seconds(2)), "the call back waits for Bob and Carol")

        liveSessions.byUserID[Self.bob] = bob
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.bob))
        #expect(rootFlowCoordinator.shownUserID == Self.bob)
        #expect(rootFlowCoordinator.callBackIndicatorID != nil, "Bob's handover dropped the call back")

        liveSessions.byUserID[Self.carol] = carol
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.carol))
        try await placed.fulfill()
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob, Self.carol])
        #expect(!bobClientProxy.roomForIdentifierReceivedInvocations.contains(Self.bareRoomID), "placed as Bob")
        restoreWait.finish()
    }

    @Test("A call back kept across the placeholder's handover says to open the chat when the last restore doesn't come in time")
    func aCallBackKeptAcrossTheHandoverEndsInTheToast() async throws {
        let bob = liveSessions.byUserID[Self.bob]
        showAlice()
        showThePlaceholderWithAliceGone(restoring: [Self.bob, Self.carol])
        joined(Self.bareRoomID, by: bobClientProxy)
        let restoreWait = Lookup()
        rootFlowCoordinator.waitForAccountRestore = { await restoreWait.started() }
        let toast = deferFulfillment(toasts) { $0 == Self.openTheChatToast }
        callBack(Self.bareRoomID)
        #expect(await restoreWait.waitUntilStarted(within: .seconds(2)), "the call back waits for Bob and Carol")
        liveSessions.byUserID[Self.bob] = bob
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.bob))
        #expect(rootFlowCoordinator.shownUserID == Self.bob)

        restoreWait.finish() // Carol's restore never comes: the call back's bound ends.

        try await toast.fulfill()
        #expect(!tearDowns.values.contains(Self.bareRoomID), "placed as Bob, a guess while Carol never restored")
    }

    /// Alice signs out from Settings while `restoring`, signed in behind her, still restore; her removal ends on the placeholder.
    private func showThePlaceholderWithAliceGone(restoring userIDs: [String]) {
        for userID in userIDs {
            liveSessions.byUserID[userID] = nil
        }
        userSessionManager.userIDs = [Self.alice] + userIDs
        rootFlowCoordinator.handleUserSessionFlowAction(.logout)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.alice))
        liveSessions.byUserID[Self.alice] = nil
        userSessionManager.activeSession = nil
        userSessionManager.userIDs = userIDs
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: Self.alice, error: nil))
        #expect(navigationRootCoordinator.rootCoordinator is PlaceholderScreenCoordinator)
    }
}

// MARK: - An account signing out (1.0.5)

// AGENT-PLATFORM (1.0.5): an account stays in `userIDs` from `willRemoveAccount` to `didRemoveAccount`. The call back's
// lookup took it as an owner: a room only it had was dropped with no word, one it shared said to open the chat.
extension MultiAccountCallRouteTests {
    @Test("A call back to a room only an account signing out has says to sign in to it, and places nothing")
    func aCallBackToARoomOnlyAnAccountSigningOutHas() async throws {
        showAlice()
        notJoined(Self.bareRoomID, by: aliceClientProxy)
        joined(Self.bareRoomID, by: bobClientProxy)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.bob)) // Bob signs out; his removal is under way.
        let toast = deferFulfillment(toasts) { $0 == Self.signInToast }

        callBack(Self.bareRoomID)

        try await toast.fulfill()
        #expect(!tearDowns.values.contains(Self.bareRoomID))
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
    }

    @Test("A call back to a room the account shown shares with an account signing out calls in the account shown")
    func aCallBackSharedWithAnAccountSigningOutCallsInTheOther() async throws {
        showAlice()
        joined(Self.bareRoomID, by: aliceClientProxy)
        joined(Self.bareRoomID, by: bobClientProxy)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.bob))
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.bareRoomID }

        callBack(Self.bareRoomID)

        try await placed.fulfill()
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(aliceClientProxy.roomForIdentifierReceivedInvocations.contains(Self.bareRoomID), "not placed as Alice")
    }

    @Test("A call back with the one account signed in signing out says to sign in to it, and places nothing")
    func aCallBackWithTheOnlyAccountSigningOutSaysToSignIn() async throws {
        liveSessions.byUserID[Self.bob] = nil
        userSessionManager.userIDs = [Self.alice]
        showAlice()
        joined(Self.bareRoomID, by: aliceClientProxy)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.alice))
        let toast = deferFulfillment(toasts) { $0 == Self.signInToast }

        callBack(Self.bareRoomID)

        try await toast.fulfill()
        #expect(!callKitService.declineCallSessionForRoomIDCalled)
        #expect(!aliceClientProxy.roomForIdentifierReceivedInvocations.contains(Self.bareRoomID))
    }

    @Test("A call back whose account signing out is removed during the other accounts' checks still says to sign in to it")
    func aRemovalDuringTheChecksStillSaysToSignIn() async throws {
        rootFlowCoordinator.callBackRoomCheckTimeout = .seconds(60) // Never reached: the lookup answers first.
        showAlice()
        let lookup = Lookup()
        aliceClientProxy.roomForIdentifierClosure = { _ in
            await lookup.started()
            return nil
        }
        joined(Self.bareRoomID, by: bobClientProxy)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.bob))
        let toast = deferFulfillment(toasts) { $0 == Self.signInToast }
        callBack(Self.bareRoomID)
        #expect(await lookup.waitUntilStarted(within: .seconds(2)), "Alice's check is under way")

        liveSessions.byUserID[Self.bob] = nil
        userSessionManager.userIDs = [Self.alice]
        userSessionManagerCallbacks.send(.didRemoveAccount(userID: Self.bob, error: nil))
        lookup.finish()

        try await toast.fulfill()
        #expect(!toastTitles.contains(Self.openTheChatToast))
        #expect(!tearDowns.values.contains(Self.bareRoomID))
    }

    @Test("A call back never looks a room up in an account signing out, whose session is being torn down")
    func aCallBackNeverLooksUpARoomInAnAccountSigningOut() async throws {
        showAlice()
        notJoined(Self.bareRoomID, by: aliceClientProxy) // Bob's room list doesn't have it: only a lookup would say.
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.bob))
        let toast = deferFulfillment(toasts) { $0 == Self.openTheChatToast }

        callBack(Self.bareRoomID)

        try await toast.fulfill()
        #expect(!bobClientProxy.roomForIdentifierReceivedInvocations.contains(Self.bareRoomID))
        #expect(!toastTitles.contains(Self.signInToast))
    }

    @Test("A call back to a room an account signing out shares with one still restoring calls in that one once it restores")
    func aRoomSharedWithARestoringAccountCallsThere() async throws {
        let carolClientProxy = Self.makeClientProxy(userID: Self.carol)
        liveSessions.byUserID[Self.carol] = UserSessionMock(.init(clientProxy: carolClientProxy))
        let bob = liveSessions.byUserID[Self.bob]
        liveSessions.byUserID[Self.bob] = nil
        userSessionManager.userIDs = [Self.alice, Self.bob, Self.carol]
        showAlice()
        notJoined(Self.bareRoomID, by: aliceClientProxy)
        joined(Self.bareRoomID, by: bobClientProxy)
        joined(Self.bareRoomID, by: carolClientProxy)
        userSessionManagerCallbacks.send(.willRemoveAccount(userID: Self.carol))
        let restoreWait = Lookup()
        rootFlowCoordinator.waitForAccountRestore = { await restoreWait.started() }
        let placed = deferFulfillment(tearDowns.subject) { $0 == Self.bareRoomID }
        callBack(Self.bareRoomID)
        #expect(await restoreWait.waitUntilStarted(within: .seconds(2)), "the call back waits for Bob")

        liveSessions.byUserID[Self.bob] = bob
        userSessionManagerCallbacks.send(.didRestoreSession(userID: Self.bob))

        try await placed.fulfill()
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        #expect(!carolClientProxy.roomForIdentifierReceivedInvocations.contains(Self.bareRoomID), "placed as Carol, signing out")
        restoreWait.finish()
    }

    private static let signInToast = "Sign in to that account to call back."
}

// MARK: - A contact card without access to the contacts (1.0.5)

extension MultiAccountCallRouteTests {
    @Test("Without access to the contacts a tapped contact card says so, and its button opens Settings", arguments: [true, false])
    func aCardWithoutAccessToContactsSaysSo(wantsSettings: Bool) async throws {
        showAlice()
        var questions = 0
        rootFlowCoordinator.handleCallBack(.noContactsAccess(isRefused: true), animated: false) {
            questions += 1
            return wantsSettings
        }
        try await eventually { questions == 1 }
        await settle()
        #expect(appMediator.openAppSettingsCalled == wantsSettings)
        #expect(toastTitles.isEmpty)
        #expect(tearDowns.values.isEmpty)
    }
    
    /// The system hasn't asked yet, so Settings has no switch for it.
    @Test("Contacts the system hasn't asked for are said too, with no way to Settings")
    func aCardWithContactsNotAskedForSaysSo() async {
        showAlice()
        rootFlowCoordinator.handleCallBack(.noContactsAccess(isRefused: false), animated: false) {
            Issue.record("Settings has nothing to switch on")
            return true
        }
        await settle()
        #expect(toastTitles == ["No access to your contacts"])
        #expect(!appMediator.openAppSettingsCalled)
    }
}
