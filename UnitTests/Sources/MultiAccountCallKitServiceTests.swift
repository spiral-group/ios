//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM (1.0.4, multi-account iOS-3, row 7 of DESIGNS/multi-account-ios.md): CallKit rings for every signed-in
// account. The service keeps a client per live account (from `UserSessionManager.sessionsPublisher`), so a ring is
// watched, declined and reported missed as the account its push named (`receiverID`), whichever account is shown;
// answering names that account, so the root can switch to it. Answering another account's call while a call is live
// ends the live one rather than holding it: a switch would stop the flow that holds it (row 8). A Recents redial
// resolves within the account its call was for, and an account signed out opens nothing.

import CallKit
import Clocks
import Combine
import Intents
import MatrixRustSDKMocks
import PushKit
@testable import Spiral
import SwiftUI
import Testing

// The TestClock advances by yielding to background tasks which can be starved on a busy CI runner.
@Suite(.timeLimit(.minutes(2)))
@MainActor
final class MultiAccountCallKitServiceTests {
    private static let alice = "@alice:spiral.md"
    private static let bob = "@bob:spiral.md"
    private static let caller = "@caller:spiral.md"
    /// A room both accounts are in, so a lookup in the wrong account finds a room too.
    private static let sharedRoomID = "!shared:spiral.md"

    private let callProvider = CXProviderMock(.init())
    private let callController = RecordingCallController()
    private let testClock = TestClock<Duration>()
    private let pushRegistry = PKPushRegistry(queue: nil)
    private let notificationCenter = UserNotificationCenterMock()
    private let recents = IsolatedRecents()
    private var roomRouting: CallKitRoomRouting {
        recents.routing
    }

    private let aliceClientProxy: ClientProxyMock
    private let bobClientProxy: ClientProxyMock
    private let aliceRoom: JoinedRoomProxyMock
    private let bobRoom: JoinedRoomProxyMock
    private let sessions: CurrentValueSubject<[UserSessionProtocol], Never>

    private let service: CallKitService

    init() {
        let aliceRoom = Self.joinedRoom(Self.sharedRoomID, ownUserID: Self.alice)
        let bobRoom = Self.joinedRoom(Self.sharedRoomID, ownUserID: Self.bob)
        let aliceClientProxy = ClientProxyMock(.init(userID: Self.alice))
        let bobClientProxy = ClientProxyMock(.init(userID: Self.bob))
        aliceClientProxy.roomForIdentifierClosure = { _ in .joined(aliceRoom) }
        bobClientProxy.roomForIdentifierClosure = { _ in .joined(bobRoom) }
        self.aliceRoom = aliceRoom
        self.bobRoom = bobRoom
        self.aliceClientProxy = aliceClientProxy
        self.bobClientProxy = bobClientProxy

        // Alice is shown, Bob is signed in and live behind her: the manager lists the shown account first.
        sessions = .init([UserSessionMock(.init(clientProxy: aliceClientProxy)),
                          UserSessionMock(.init(clientProxy: bobClientProxy))])

        service = CallKitService(callProvider: callProvider,
                                 callController: callController,
                                 timeProvider: TimeProvider(clock: testClock),
                                 notificationCenter: notificationCenter,
                                 roomRouting: recents.routing)
        service.observeSessions(sessions.asCurrentValuePublisher())
    }

    // MARK: - The receiver in the VoIP payload (contract 1)

    @Test("The VoIP payload the NSE builds names the account its push matched, and the ring is declined as that account")
    func theVoIPPayloadCarriesItsAccount() async throws {
        let payload = CallKitVoIPPayload.make(roomID: Self.sharedRoomID,
                                              roomDisplayName: "Shared",
                                              isDM: true,
                                              callerID: Self.caller,
                                              callerDisplayName: nil,
                                              callerAvatarData: nil,
                                              remainingRingSeconds: 30,
                                              rtcNotifyEventID: "$bob",
                                              rtcNotifyTimestamp: 1_765_000_000_000,
                                              isVoiceCall: true,
                                              receiverID: Self.bob)
        #expect(payload[CallKitNotificationKey.receiverID.rawValue] as? String == Self.bob)
        #expect(payload[CallKitNotificationKey.rtcNotifyTimestamp.rawValue] as? Int == 1_765_000_000_000, "when it rang")
        #expect(payload[CallKitNotificationKey.callerDisplayName.rawValue] as? String == "Shared", "the room's name for a caller without one")

        let push = PKPushPayloadMock()
        push.dict = Dictionary(uniqueKeysWithValues: payload.map { (AnyHashable($0.key), $0.value) })
        await waitForConfirmation { confirmation in
            service.pushRegistry(pushRegistry, didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        let ring = try #require(callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last).uuid
        service.endCall(matching: ring)

        try await eventually { bobRoom.declineCallNotificationIDCalled }
        #expect(!aliceRoom.declineCallNotificationIDCalled)
    }

    // MARK: - Declining as the ring's account (contract 2)

    @Test("Declining a ring of the account not shown sends the decline as that account, at once")
    func declineOfTheAccountNotShownGoesOutAsIt() async throws {
        let ring = try await ring(for: Self.bob, notification: "$bob")

        service.endCall(matching: ring)

        try await eventually { bobRoom.declineCallNotificationIDCalled }
        #expect(bobRoom.declineCallNotificationIDReceivedNotificationID == "$bob", "Bob's caller hears Bob decline")
        #expect(!aliceRoom.declineCallNotificationIDCalled, "never declined as the account shown, though it is in the room too")
    }

    @Test("Declining a ring of the account shown sends the decline as it, not as another account in the room")
    func declineOfTheShownAccountGoesOutAsIt() async throws {
        let ring = try await ring(for: Self.alice, notification: "$alice")

        service.endCall(matching: ring)

        try await eventually { aliceRoom.declineCallNotificationIDCalled }
        #expect(aliceRoom.declineCallNotificationIDReceivedNotificationID == "$alice")
        #expect(!bobRoom.declineCallNotificationIDCalled)
    }

    @Test("With one account signed in, a declined ring goes out as that account, as before")
    func withOneAccountADeclineGoesOutAsIt() async throws {
        sessions.send([UserSessionMock(.init(clientProxy: aliceClientProxy))])
        let ring = try await ring(for: Self.alice, notification: "$alice")

        service.endCall(matching: ring)

        try await eventually { aliceRoom.declineCallNotificationIDCalled }
        #expect(aliceRoom.declineCallNotificationIDReceivedNotificationID == "$alice")
    }

    // MARK: - Watching and answering in the ring's account (contracts 2, 3)

    @Test("A ring of the account not shown is watched in that account's room: its caller hanging up ends it, also before the watch starts")
    func aRingOfTheAccountNotShownIsWatchedInItsRoom() async throws {
        let bobRoomInfo = CurrentValueSubject<RoomInfoProxyProtocol, Never>(bobRoom.infoPublisher.value)
        bobRoom.infoPublisher = bobRoomInfo.asCurrentValuePublisher()
        let lookups = CurrentValueSubject<Int, Never>(0)
        let (gate, open) = AsyncStream<Void>.makeStream()
        let bobRoom = bobRoom
        bobClientProxy.roomForIdentifierClosure = { _ in
            lookups.value += 1
            for await _ in gate {
                break
            }
            return .joined(bobRoom)
        }
        let ring = try await ring(for: Self.bob, notification: "$bob")
        try await deferFulfillment(lookups) { $0 == 1 }.fulfill()

        // AGENT-PLATFORM (1.0.5, ring end): the caller hangs up while Bob's room is looked up, so the watch starts on
        // a room with no call, whose state has the caller's leave from after the ring.
        bobRoomInfo.send(RoomInfoProxyMock(.init(id: Self.sharedRoomID, hasOngoingCall: false)))
        bobRoom.ringCallStateCallerIDRingTimestampRingEventIDReturnValue = .ended
        let ended = deferFulfillment(service.actions) { action in
            guard case let .stopInAppRinging(roomID) = action else { return false }
            return roomID == Self.sharedRoomID
        }
        open.finish()

        try await ended.fulfill()
        #expect(callProvider.reportCallWithEndedAtReasonReceivedInvocations.filter { $0.uuid == ring }.map(\.reason) == [.remoteEnded])
        #expect(bobRoom.ringCallStateCallerIDRingTimestampRingEventIDReceivedArguments?.callerID == Self.caller, "the ring's state is read in Bob's room")
        #expect(bobClientProxy.roomForIdentifierReceivedInvocations.contains(Self.sharedRoomID), "looked up in Bob's client")
        #expect(!aliceClientProxy.roomForIdentifierReceivedInvocations.contains(Self.sharedRoomID), "not in the account shown")
        #expect(!aliceRoom.ringCallStateCallerIDRingTimestampRingEventIDCalled)
    }

    @Test("Answering a ring of the account not shown starts the call for that account, so the app can switch to it")
    func answeringARingOfTheAccountNotShownNamesThatAccount() async throws {
        let actions = ActionRecorder(service.actions)
        let ring = try await ring(for: Self.bob, notification: "$bob")

        answer(ring)

        let start = try #require(actions.all.first { if case .startCall = $0 { true } else { false } })
        #expect(start.receiverID == Self.bob)
    }

    @Test("An unanswered ring of the account not shown says «Missed call» for that account, so its tap opens there")
    func aMissedRingOfTheAccountNotShownTapsIntoThatAccount() async throws {
        _ = try await ring(for: Self.bob, notification: "$bob")
        await waitForScheduledSleep()
        await testClock.advance(by: .seconds(40))

        let request = try await missedCallRequest()
        #expect(request.content.userInfo[NotificationConstants.UserInfoKey.receiverIdentifier] as? String == Self.bob)
    }

    // MARK: - A second call for another account (contract 4)

    @Test("A ring of another account while a call is live rings as a second call, as CallKit does")
    func aRingOfAnotherAccountDuringACallRings() async throws {
        _ = try await liveCall(of: Self.alice, roomID: "!alice-call:spiral.md")
        let ringsBefore = callProvider.reportNewIncomingCallWithUpdateCompletionCallsCount

        _ = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")

        #expect(callProvider.reportNewIncomingCallWithUpdateCompletionCallsCount == ringsBefore + 1)
        #expect(!callProvider.reportCallWithEndedAtReasonReceivedInvocations.contains { $0.reason == .answeredElsewhere },
                "not swallowed as a duplicate of the live call")
    }

    @Test("Answering another account's call while a call is live ends the live one instead of holding it")
    func answeringAnotherAccountsCallEndsTheLiveOne() async throws {
        let live = try await liveCall(of: Self.alice, roomID: "!alice-call:spiral.md")
        let ring = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")
        let actions = ActionRecorder(service.actions)

        answer(ring)

        #expect(service.heldCallPublisher.value == nil, "a switch would stop the flow that holds it")
        #expect(!holdActions().contains { $0.callUUID == live && $0.isOnHold })
        let endedInCallKit = endActions(for: live) > 0
            || callProvider.reportCallWithEndedAtReasonReceivedInvocations.contains { $0.uuid == live }
        #expect(endedInCallKit, "CallKit is told the live call is over")
        #expect(actions.all.contains { if case .endCall(let roomID) = $0 { roomID == "!alice-call:spiral.md" } else { false } },
                "its screen is told to end it")
        #expect(service.ongoingCallRoomIDPublisher.value == "!bob-call:spiral.md")
    }

    @Test("Declining another account's ring while a call is live sends its decline as that account and leaves the call")
    func decliningAnotherAccountsRingDuringACallLeavesTheCall() async throws {
        let live = try await liveCall(of: Self.alice, roomID: "!alice-call:spiral.md")
        let bobsCallRoom = Self.joinedRoom("!bob-call:spiral.md", ownUserID: Self.bob)
        bobClientProxy.roomForIdentifierClosure = { _ in .joined(bobsCallRoom) }
        let ring = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")
        let actions = ActionRecorder(service.actions)

        service.endCall(matching: ring)

        try await eventually { bobsCallRoom.declineCallNotificationIDCalled }
        #expect(bobsCallRoom.declineCallNotificationIDReceivedNotificationID == "$bob")
        #expect(service.ongoingCallRoomIDPublisher.value == "!alice-call:spiral.md", "the live call goes on")
        #expect(endActions(for: live) == 0)
        #expect(!actions.all.contains { if case .startCall = $0 { true } else { false } }, "a decline switches nothing")
    }

    @Test("While another account's ring is up, neither it nor the live call says it can be held; after it, the call can")
    func anotherAccountsRingTurnsHoldOffUntilItEnds() async throws {
        let live = try await liveCall(of: Self.alice, roomID: "!alice-call:spiral.md")
        let bobsCallRoom = Self.joinedRoom("!bob-call:spiral.md", ownUserID: Self.bob)
        bobClientProxy.roomForIdentifierClosure = { _ in .joined(bobsCallRoom) }

        let ring = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")

        let ringUpdate = try #require(callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last).update
        #expect(!ringUpdate.supportsHolding)
        #expect(holdingReports(for: live) == [false], "iOS offers End & Accept, not Hold & Accept")

        service.endCall(matching: ring)

        #expect(holdingReports(for: live) == [false, true], "declined, the live call can be held again")
    }

    @Test("A second ring of the same account during a call leaves the live call holdable, and answering it holds that call")
    func aSecondRingOfTheSameAccountHoldsTheLiveCall() async throws {
        let live = try await liveCall(of: Self.alice, roomID: "!alice-call:spiral.md")
        let ring = try await ring(for: Self.alice, roomID: "!alice-2:spiral.md", notification: "$alice-2")

        #expect(holdingReports(for: live).isEmpty)

        answer(ring)

        #expect(service.heldCallPublisher.value?.roomID == "!alice-call:spiral.md")
        #expect(holdActions().contains { $0.callUUID == live && $0.isOnHold })
        #expect(endActions(for: live) == 0)
    }

    @Test("The call a ring of another account becomes once answered can be held")
    func anAnsweredRingOfAnotherAccountIsHoldable() async throws {
        _ = try await liveCall(of: Self.alice, roomID: "!alice-call:spiral.md")
        let ring = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")

        answer(ring)

        #expect(holdingReports(for: ring) == [true])
    }

    @Test("A live call's video change while another account's ring is up keeps it unholdable")
    func aVideoChangeDuringAnotherAccountsRingKeepsHoldOff() async throws {
        let live = try await liveCall(of: Self.alice, roomID: "!alice-call:spiral.md")
        _ = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")

        service.updateCallVideoState(hasVideo: true, callKitID: live)

        let update = try #require(callProvider.reportCallWithUpdatedReceivedInvocations.last { $0.uuid == live }?.update)
        #expect(update.hasVideo)
        #expect(!update.supportsHolding)
    }

    @Test("End & Accept, its end first: the live call ends once, and the answered call is the live one")
    func endThenAnswer() async throws {
        let live = try await liveCall(of: Self.alice, roomID: "!alice-call:spiral.md")
        let ring = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")
        let actions = ActionRecorder(service.actions)

        service.endCall(matching: live)
        answer(ring)

        #expect(service.ongoingCallRoomIDPublisher.value == "!bob-call:spiral.md")
        #expect(service.heldCallPublisher.value == nil)
        #expect(!holdActions().contains { $0.callUUID == live && $0.isOnHold })
        #expect(actions.all.count { if case .endCall(let roomID) = $0 { roomID == "!alice-call:spiral.md" } else { false } } == 1)
        #expect(actions.all.contains { if case .startCall(_, _, let receiverID) = $0 { receiverID == Self.bob } else { false } })
        #expect(holdingReports(for: ring) == [true], "the answered call can be held")
    }

    @Test("Answering another account's ring ends both the live and the held call of the account shown")
    func answeringAnotherAccountsRingEndsTheLiveAndTheHeldCall() async throws {
        let first = try await liveCall(of: Self.alice, roomID: "!alice-1:spiral.md")
        let second = try await liveCall(of: Self.alice, roomID: "!alice-2:spiral.md")
        #expect(service.heldCallPublisher.value?.roomID == "!alice-1:spiral.md", "precondition: the first is held")
        let ring = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")
        let actions = ActionRecorder(service.actions)

        answer(ring)

        #expect(endActions(for: first) > 0)
        #expect(endActions(for: second) > 0)
        #expect(service.heldCallPublisher.value == nil)
        #expect(service.ongoingCallRoomIDPublisher.value == "!bob-call:spiral.md")
        let ended = Set(actions.all.compactMap { if case .endCall(let roomID) = $0 { roomID } else { nil } })
        #expect(ended == ["!alice-1:spiral.md", "!alice-2:spiral.md"])
    }

    @Test("Holding comes back for the live call when another account's ring ends unanswered", arguments: [true, false])
    func holdingComesBackWhenTheRingEndsUnanswered(byTimeout: Bool) async throws {
        let live = try await liveCall(of: Self.alice, roomID: "!alice-call:spiral.md")
        let bobsCallRoom = Self.joinedRoom("!bob-call:spiral.md", ownUserID: Self.bob)
        let bobsRoomInfo = CurrentValueSubject<RoomInfoProxyProtocol, Never>(bobsCallRoom.infoPublisher.value)
        bobsCallRoom.infoPublisher = bobsRoomInfo.asCurrentValuePublisher()
        bobClientProxy.roomForIdentifierClosure = { _ in .joined(bobsCallRoom) }
        _ = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")
        #expect(holdingReports(for: live) == [false])

        if byTimeout {
            await waitForScheduledSleep()
            await testClock.advance(by: .seconds(40))
        } else {
            try await eventually { bobClientProxy.roomForIdentifierReceivedInvocations.contains("!bob-call:spiral.md") }
            bobsCallRoom.ringCallStateCallerIDRingTimestampRingEventIDReturnValue = .ended
            bobsRoomInfo.send(RoomInfoProxyMock(.init(id: "!bob-call:spiral.md", hasOngoingCall: false)))
        }

        try await eventually { holdingReports(for: live) == [false, true] }
        #expect(holdingReports(for: live) == [false, true])
    }

    @Test("Giving up an accepted in-app ring brings back the call parked for it")
    func givingUpAnAcceptedInAppRingUnparksItsCall() async throws {
        let live = try await liveCall(of: Self.alice, roomID: "!alice-call:spiral.md")
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in
            completion(CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        _ = try await ring(for: Self.alice, roomID: "!alice-2:spiral.md", notification: "$alice-2")
        service.handleInAppRingDecision(roomID: "!alice-2:spiral.md", accepted: true)
        #expect(service.heldCallPublisher.value?.roomID == "!alice-call:spiral.md", "precondition: parked at the tap")

        service.declineAcceptedInAppRing(ofAccount: Self.alice)

        #expect(service.heldCallPublisher.value == nil)
        #expect(service.ongoingCallRoomIDPublisher.value == "!alice-call:spiral.md")
        #expect(holdActions().contains { $0.callUUID == live && !$0.isOnHold })
    }

    @Test("An accepted in-app ring's call starts unholdable while another account rings")
    func anAcceptedRingsCallStartsUnholdableDuringAnotherAccountsRing() async throws {
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, update, completion in
            // CallKit refuses Alice's ring (a Focus), so it rings in the app; Bob's rings in CallKit.
            completion(update.remoteHandle?.value.hasSuffix(Self.bob) == true ? nil : CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        _ = try await ring(for: Self.alice, roomID: "!alice-call:spiral.md", notification: "$alice")
        service.handleInAppRingDecision(roomID: "!alice-call:spiral.md", accepted: true)
        let accepted = try #require(service.callKitID(forRoomID: "!alice-call:spiral.md"))
        _ = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")

        await service.setupCallSession(roomID: "!alice-call:spiral.md", roomDisplayName: "Alice", isVoiceCall: true, callKitID: accepted, userID: Self.alice)

        let started = try #require(callProvider.reportCallWithUpdatedReceivedInvocations.last { $0.uuid == accepted }?.update)
        #expect(started.localizedCallerName == "Alice")
        #expect(!started.supportsHolding, "startInCallKit, under Bob's ring")
    }

    @Test("A ring accepted in the app that CallKit showed is renamed unholdable while another account rings")
    func anAcceptedRingIsRenamedUnholdableDuringAnotherAccountsRing() async throws {
        _ = try await ring(for: Self.alice, roomID: "!alice-call:spiral.md", notification: "$alice")
        service.handleInAppRingDecision(roomID: "!alice-call:spiral.md", accepted: true)
        let accepted = try #require(service.callKitID(forRoomID: "!alice-call:spiral.md"))
        _ = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")

        await service.setupCallSession(roomID: "!alice-call:spiral.md", roomDisplayName: "Alice", isVoiceCall: true, callKitID: accepted, userID: Self.alice)

        let renamed = try #require(callProvider.reportCallWithUpdatedReceivedInvocations.last { $0.uuid == accepted }?.update)
        #expect(renamed.localizedCallerName == "Alice")
        #expect(!renamed.supportsHolding, "renameAnsweredCall, under Bob's ring")
    }

    @Test("An accepted in-app ring is given up for its own account only")
    func anAcceptedInAppRingIsGivenUpForItsAccount() async throws {
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in
            completion(CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        _ = try await ring(for: Self.alice, notification: "$alice")
        service.handleInAppRingDecision(roomID: Self.sharedRoomID, accepted: true)

        service.declineAcceptedInAppRing(ofAccount: Self.bob)
        #expect(service.isAcceptedRingLive(forRoomID: Self.sharedRoomID), "not Bob's")

        service.declineAcceptedInAppRing(ofAccount: Self.alice)
        try await eventually { aliceRoom.declineCallNotificationIDCalled }
        #expect(!service.isAcceptedRingLive(forRoomID: Self.sharedRoomID))
        #expect(aliceRoom.declineCallNotificationIDReceivedNotificationID == "$alice")
        #expect(!bobRoom.declineCallNotificationIDCalled)
    }

    @Test("Answering another account's ring gives up the account shown's accepted in-app ring")
    func answeringAnotherAccountsRingGivesUpTheAcceptedInAppRing() async throws {
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, update, completion in
            // CallKit refuses Alice's ring (a Focus), so it rings in the app; Bob's rings in CallKit.
            completion(update.remoteHandle?.value.hasSuffix(Self.bob) == true ? nil : CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        _ = try await ring(for: Self.alice, roomID: "!alice-call:spiral.md", notification: "$alice")
        let aliceCallRoom = Self.joinedRoom("!alice-call:spiral.md", ownUserID: Self.alice)
        aliceClientProxy.roomForIdentifierClosure = { _ in .joined(aliceCallRoom) }
        service.handleInAppRingDecision(roomID: "!alice-call:spiral.md", accepted: true)
        let ring = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")

        answer(ring)

        try await eventually { aliceCallRoom.declineCallNotificationIDCalled }
        #expect(aliceCallRoom.declineCallNotificationIDReceivedNotificationID == "$alice")
        #expect(service.callKitID(forRoomID: "!alice-call:spiral.md") == nil, "its screen, should it come, finds it gone")
        #expect(service.ongoingCallRoomIDPublisher.value == "!bob-call:spiral.md")
    }

    @Test("A call is in progress while it rings, once answered, and while an accepted in-app ring awaits its screen; not after")
    func aCallInProgressCoversEveryCallOfOurs() async throws {
        #expect(!service.hasCallInProgress)
        let ring = try await ring(for: Self.alice, roomID: "!alice-call:spiral.md", notification: "$alice")
        #expect(service.hasCallInProgress, "ringing")
        answer(ring)
        #expect(service.hasCallInProgress, "answered, connecting")
        service.endCall(matching: ring)
        #expect(!service.hasCallInProgress, "ended")

        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in
            completion(CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        _ = try await self.ring(for: Self.alice, roomID: "!alice-2:spiral.md", notification: "$alice-2")
        service.handleInAppRingDecision(roomID: "!alice-2:spiral.md", accepted: true)
        service.handleInAppRingDecision(roomID: "!alice-2:spiral.md", accepted: false) // The ring slot goes; the accept stays.
        #expect(service.hasCallInProgress, "an accepted in-app ring before its screen registers")
        service.declineAcceptedInAppRing(ofAccount: Self.alice)
        #expect(!service.hasCallInProgress)
    }

    @Test("A ring CallKit refused that no flow showed isn't a call in progress, even once its account is shown")
    func anUnseenRingIsNoCallInProgress() async throws {
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in
            completion(CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }

        _ = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")
        #expect(!service.hasCallInProgress, "Bob's in-app ring shows in no flow while Alice is shown")

        sessions.send([UserSessionMock(.init(clientProxy: bobClientProxy)), UserSessionMock(.init(clientProxy: aliceClientProxy))])
        #expect(!service.hasCallInProgress, "Bob, shown now, wasn't shown the ring either")
    }

    @Test("A refused ring counts only while a flow shows its in-app ring")
    func aRefusedRingCountsWhileShown() async throws {
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in
            completion(CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        _ = try await ring(for: Self.alice, roomID: "!alice-call:spiral.md", notification: "$alice")
        #expect(!service.hasCallInProgress, "no flow shows it: a sign-in is up, or Alice still restores")

        service.inAppRingShown(roomID: "!alice-call:spiral.md")
        #expect(service.hasCallInProgress)

        service.inAppRingHidden(roomID: "!alice-call:spiral.md")
        #expect(!service.hasCallInProgress, "its flow stopped: it rings on, seen nowhere")
    }

    @Test("A shown in-app ring counts until its ring ends, however it ends", arguments: RingEnd.allCases)
    func aShownRingCountsUntilItEnds(end: RingEnd) async throws {
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in
            completion(CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        let ring = try await ring(for: Self.alice, roomID: "!alice-call:spiral.md", notification: "$alice")
        service.inAppRingShown(roomID: "!alice-call:spiral.md")
        #expect(service.hasCallInProgress)

        switch end {
        case .declined:
            service.endCall(matching: ring)
        case .timedOut:
            await waitForScheduledSleep()
            await testClock.advance(by: .seconds(40))
            try await eventually { !service.hasCallInProgress }
        case .replacedInTheSameRoom:
            _ = try await self.ring(for: Self.alice, roomID: "!alice-call:spiral.md", notification: "$alice-again")
        }

        #expect(!service.hasCallInProgress, "a ring that replaced it counts only once it is shown itself")
        if end == .replacedInTheSameRoom {
            service.inAppRingShown(roomID: "!alice-call:spiral.md")
            #expect(service.hasCallInProgress)
        }
    }

    enum RingEnd: CaseIterable {
        case declined, timedOut, replacedInTheSameRoom
    }

    @Test("A call is no longer in progress once its screen is stopping, before its teardown")
    func aCallMarkedEndingIsNoCallInProgress() async throws {
        let live = try await liveCall(of: Self.alice, roomID: "!alice-call:spiral.md")
        #expect(service.hasCallInProgress)

        service.markCallEnding(callKitID: live)

        #expect(!service.hasCallInProgress)
    }

    @Test("A held call is a call in progress")
    func aHeldCallIsInProgress() async throws {
        _ = try await liveCall(of: Self.alice, roomID: "!alice-1:spiral.md")
        let second = try await liveCall(of: Self.alice, roomID: "!alice-2:spiral.md")
        service.markCallEnding(callKitID: second)
        #expect(service.heldCallPublisher.value?.roomID == "!alice-1:spiral.md", "precondition: the first is held")

        #expect(service.hasCallInProgress, "the held call")
    }

    @Test("A ring is no longer a call in progress once it timed out or its caller hung up", arguments: [true, false])
    func anEndedRingIsNoCallInProgress(byTimeout: Bool) async throws {
        let bobsCallRoom = Self.joinedRoom("!bob-call:spiral.md", ownUserID: Self.bob)
        let bobsRoomInfo = CurrentValueSubject<RoomInfoProxyProtocol, Never>(bobsCallRoom.infoPublisher.value)
        bobsCallRoom.infoPublisher = bobsRoomInfo.asCurrentValuePublisher()
        bobClientProxy.roomForIdentifierClosure = { _ in .joined(bobsCallRoom) }
        _ = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")
        #expect(service.hasCallInProgress)

        if byTimeout {
            await waitForScheduledSleep()
            await testClock.advance(by: .seconds(40))
        } else {
            try await eventually { bobClientProxy.roomForIdentifierReceivedInvocations.contains("!bob-call:spiral.md") }
            bobsCallRoom.ringCallStateCallerIDRingTimestampRingEventIDReturnValue = .ended
            bobsRoomInfo.send(RoomInfoProxyMock(.init(id: "!bob-call:spiral.md", hasOngoingCall: false)))
        }

        try await eventually { !service.hasCallInProgress }
        #expect(!service.hasCallInProgress)
    }

    // MARK: - A call placed here (outgoing calls name their account)

    @Test("A call placed here is the placing account's: another account's ring during it can't hold it, and its redial opens there")
    func aCallPlacedHereIsItsAccounts() async throws {
        let outgoing = try #require(await service.setupCallSession(roomID: "!alice-out:spiral.md",
                                                                   roomDisplayName: "Out",
                                                                   isVoiceCall: true,
                                                                   userID: Self.alice))
        #expect(service.ongoingCallUserID == Self.alice)
        let start = try #require(callController.requestedTransactions.flatMap(\.actions).compactMap { $0 as? CXStartCallAction }.first)

        _ = try await ring(for: Self.bob, roomID: "!bob-call:spiral.md", notification: "$bob")

        #expect(holdingReports(for: outgoing) == [false])
        let details = try #require(redial(start.handle.value))
        #expect(details.roomID == "!alice-out:spiral.md")
        #expect(details.userID == Self.alice)
    }

    // MARK: - Recents (contract 5)

    @Test("The Recents table resolves a handle within the account it is asked for")
    func recentsResolveWithinTheirAccount() {
        roomRouting.store(roomID: "!alice-dm:spiral.md", for: Self.caller, userID: Self.alice)
        roomRouting.store(roomID: "!bob-dm:spiral.md", for: Self.caller, userID: Self.bob)

        #expect(roomRouting.roomID(for: Self.caller, userID: Self.alice) == "!alice-dm:spiral.md")
        #expect(roomRouting.roomID(for: Self.caller, userID: Self.bob) == "!bob-dm:spiral.md")
    }

    @Test("The Recents table finds nothing for a signed-out account, though another account has the handle")
    func recentsOfASignedOutAccountFindNothing() {
        roomRouting.store(roomID: "!alice-dm:spiral.md", for: Self.caller, userID: Self.alice)
        roomRouting.store(roomID: "!bob-dm:spiral.md", for: Self.caller, userID: Self.bob)

        roomRouting.clear(userID: Self.alice)

        #expect(roomRouting.roomID(for: Self.caller, userID: Self.alice) == nil, "never Bob's room")
    }

    @Test("A Recents redial opens the room of the account whose call it was, when both had a call from that person")
    func aRedialOpensInTheAccountWhoseCallItWas() async throws {
        let aliceHandle = try await ringHandle(for: Self.alice, roomID: "!alice-dm:spiral.md", notification: "$alice")
        try declineTheRingShowing()
        let bobHandle = try await ringHandle(for: Self.bob, roomID: "!bob-dm:spiral.md", notification: "$bob")

        let aliceRedial = redial(aliceHandle)
        let bobRedial = redial(bobHandle)

        #expect(aliceRedial?.roomID == "!alice-dm:spiral.md")
        #expect(aliceRedial?.userID == Self.alice)
        #expect(bobRedial?.roomID == "!bob-dm:spiral.md")
        #expect(bobRedial?.userID == Self.bob)
    }

    @Test("A Recents redial of an account signed out is refused, not opened in another account's room")
    func aRedialOfASignedOutAccountIsRefused() async throws {
        let aliceHandle = try await ringHandle(for: Self.alice, roomID: "!alice-dm:spiral.md", notification: "$alice")
        try declineTheRingShowing()
        _ = try await ringHandle(for: Self.bob, roomID: "!bob-dm:spiral.md", notification: "$bob")

        roomRouting.clear(userID: Self.alice) // What signing out of Alice does.

        #expect(redial(aliceHandle) == nil)
    }

    @Test("A Recents entry from before 1.0.4 opens in the one account that has its caller, and in none when two do")
    func aRecentsEntryWithoutItsAccountOpensOnlyWhereItIsUnambiguous() {
        roomRouting.store(roomID: "!alice-dm:spiral.md", for: Self.caller, userID: Self.alice)
        roomRouting.store(roomID: "!alice-other:spiral.md", for: "@other:spiral.md", userID: Self.alice)
        roomRouting.store(roomID: "!bob-dm:spiral.md", for: Self.caller, userID: Self.bob)

        let unambiguous = redial("@other:spiral.md")
        #expect(unambiguous?.roomID == "!alice-other:spiral.md")
        #expect(unambiguous?.userID == Self.alice)
        #expect(redial(Self.caller) == nil, "never a guess between two accounts")
    }

    @Test("A call's handle names its account only while more than one account is signed in")
    func theHandleNamesTheAccountOnlyWithSeveral() async throws {
        let shared = try await ringHandle(for: Self.bob, roomID: "!bob-dm:spiral.md", notification: "$bob")
        #expect(shared == "@caller:spiral.md|@bob:spiral.md")

        try declineTheRingShowing()
        sessions.send([UserSessionMock(.init(clientProxy: aliceClientProxy))])
        let alone = try await ringHandle(for: Self.alice, roomID: "!alice-dm:spiral.md", notification: "$alice")
        #expect(alone == Self.caller, "bare with one account, as before 1.0.4")
    }

    @Test("An account still restoring counts: with it signed in, a ring's handle names its account")
    func aRestoringAccountMakesTheHandleNameItsAccount() async throws {
        let service = CallKitService(callProvider: callProvider,
                                     callController: callController,
                                     timeProvider: TimeProvider(clock: testClock),
                                     notificationCenter: notificationCenter,
                                     roomRouting: recents.routing)
        let aliceAlone = CurrentValueSubject<[UserSessionProtocol], Never>([UserSessionMock(.init(clientProxy: aliceClientProxy))])
        service.observeSessions(aliceAlone.asCurrentValuePublisher()) { [Self.alice, Self.bob] }
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30).updateIsVoice(true)
        push.dict[CallKitNotificationKey.callerID.rawValue] = Self.caller
        push.dict[CallKitNotificationKey.receiverID.rawValue] = Self.alice

        await waitForConfirmation { confirmation in
            service.pushRegistry(pushRegistry, didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }

        let update = try #require(callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last).update
        #expect(update.remoteHandle?.value == "@caller:spiral.md|@alice:spiral.md", "Bob is signed in, though not live yet")
    }

    @Test("A bare room handle names no account, so it is left to the root to find its account, never placed as is")
    func aBareRoomIsLeftToTheRoot() {
        guard case .room("!out:spiral.md", true) = callBack("!out:spiral.md") else {
            Issue.record("a bare room isn't a call to place")
            return
        }
    }

    @Test("A bare Recents entry, from 1.0.3 or one account, resolves in the account that has it, as before")
    func aBareEntryResolvesAsBefore() {
        roomRouting.store(roomID: "!alice-dm:spiral.md", for: Self.caller, userID: Self.alice)

        let details = redial(Self.caller)

        #expect(details?.roomID == "!alice-dm:spiral.md")
        #expect(details?.userID == Self.alice)
    }

    @Test("A call back that can't open says why: its account is signed out, or it can't tell which account's chat it is")
    func aRefusedCallBackSaysWhy() {
        roomRouting.store(roomID: "!alice-dm:spiral.md", for: Self.caller, userID: Self.alice)
        roomRouting.store(roomID: "!bob-dm:spiral.md", for: Self.caller, userID: Self.bob)

        guard case .openTheChat = callBack(Self.caller) else {
            Issue.record("a bare entry two accounts have is shared")
            return
        }
        guard case .accountSignedOut = callBack(CallKitRecentsHandle(value: Self.caller, userID: "@carol:spiral.md").handle) else {
            Issue.record("an entry of an account not signed in is signed out")
            return
        }
        roomRouting.clear(userID: Self.alice)
        guard case .openTheChat = callBack(CallKitRecentsHandle(value: Self.caller, userID: Self.alice).handle) else {
            Issue.record("a signed-in account without the entry isn't told to sign in")
            return
        }
    }

    @Test("A handle reads back with a `|` in its value, and a suffix that isn't a user ID is part of the value")
    func oddHandlesReadBack() {
        let piped = CallKitRecentsHandle("!a|b:spiral.md|@alice:spiral.md")
        #expect(piped.value == "!a|b:spiral.md")
        #expect(piped.userID == Self.alice)

        let notAUser = CallKitRecentsHandle("@caller:spiral.md|not-a-user")
        #expect(notAUser.value == "@caller:spiral.md|not-a-user")
        #expect(notAUser.userID == nil)

        #expect(CallKitRecentsHandle(CallKitRecentsHandle(value: "a|b", userID: Self.bob).handle) == .init(value: "a|b", userID: Self.bob))
        #expect(CallKitRecentsHandle(value: Self.caller, userID: nil).handle == Self.caller)
    }

    @Test("With one account, a Recents redial of a ring opens its room, as before")
    func withOneAccountARedialOpensItsRoom() async throws {
        sessions.send([UserSessionMock(.init(clientProxy: aliceClientProxy))])
        let handle = try await ringHandle(for: Self.alice, roomID: "!alice-dm:spiral.md", notification: "$alice")

        let details = redial(handle)

        #expect(details?.roomID == "!alice-dm:spiral.md")
        #expect(details?.isVoiceCall == true)
    }

    // MARK: - Helpers

    /// A ring of `userID`'s account, reported to CallKit; its CallKit UUID.
    private func ring(for userID: String,
                      roomID: String = MultiAccountCallKitServiceTests.sharedRoomID,
                      notification: String) async throws -> UUID {
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30).updateIsVoice(true)
        push.dict[CallKitNotificationKey.roomID.rawValue] = roomID
        push.dict[CallKitNotificationKey.rtcNotifyEventID.rawValue] = notification
        push.dict[CallKitNotificationKey.callerID.rawValue] = Self.caller
        push.dict[CallKitNotificationKey.receiverID.rawValue] = userID
        await waitForConfirmation { confirmation in
            service.pushRegistry(pushRegistry, didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        return try #require(callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last).uuid
    }

    /// The handle CallKit got for a ring of `userID`'s account: what its Recents entry hands back on a redial.
    private func ringHandle(for userID: String, roomID: String, notification: String) async throws -> String {
        _ = try await ring(for: userID, roomID: roomID, notification: notification)
        let update = try #require(callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last).update
        return try #require(update.remoteHandle?.value)
    }

    /// Declines the ring showing, so the next one of another room rings rather than being a missed call while it
    /// shows (1.0.5, ring limit A5).
    private func declineTheRingShowing() throws {
        let showing = try #require(callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last).uuid
        service.endCall(matching: showing)
    }

    /// A call of `userID`'s account answered from CallKit whose screen registered.
    private func liveCall(of userID: String, roomID: String) async throws -> UUID {
        let call = try await ring(for: userID, roomID: roomID, notification: "$live-\(roomID)")
        answer(call)
        await service.setupCallSession(roomID: roomID, roomDisplayName: "Live", isVoiceCall: true)
        return call
    }

    private func answer(_ callKitID: UUID) {
        service.provider(CXProvider(configuration: CXProviderConfiguration()), perform: CXAnswerCallAction(call: callKitID))
    }

    /// What the app does with a tapped Recents entry: the Phone app hands back the call's handle as the contact.
    private func redial(_ handle: String) -> AppCoordinator.CallDetails? {
        let person = INPerson(personHandle: INPersonHandle(value: handle, type: .unknown),
                              nameComponents: nil,
                              displayName: nil,
                              image: nil,
                              contactIdentifier: nil,
                              customIdentifier: nil)
        let intent = INStartCallIntent(callRecordFilter: nil,
                                       callRecordToCallBack: nil,
                                       audioRoute: .unknown,
                                       destinationType: .normal,
                                       contacts: [person],
                                       callCapability: .audioCall)
        guard case .details(let details) = AppCoordinator.callBack(for: intent, roomRouting: roomRouting, signedInUserIDs: [Self.alice, Self.bob]) else {
            return nil
        }
        return details
    }

    private func callBack(_ handle: String, signedInUserIDs: [String] = [MultiAccountCallKitServiceTests.alice, MultiAccountCallKitServiceTests.bob]) -> AppCoordinator.CallBack? {
        let person = INPerson(personHandle: INPersonHandle(value: handle, type: .unknown),
                              nameComponents: nil,
                              displayName: nil,
                              image: nil,
                              contactIdentifier: nil,
                              customIdentifier: nil)
        let intent = INStartCallIntent(callRecordFilter: nil,
                                       callRecordToCallBack: nil,
                                       audioRoute: .unknown,
                                       destinationType: .normal,
                                       contacts: [person],
                                       callCapability: .audioCall)
        return AppCoordinator.callBack(for: intent, roomRouting: roomRouting, signedInUserIDs: signedInUserIDs)
    }

    /// Every `supportsHolding` reported for `callKitID` after it was set up, as a hold-only update.
    private func holdingReports(for callKitID: UUID) -> [Bool] {
        callProvider.reportCallWithUpdatedReceivedInvocations
            .filter { $0.uuid == callKitID && $0.update.localizedCallerName == nil }
            .map(\.update.supportsHolding)
    }

    private func holdActions() -> [CXSetHeldCallAction] {
        callController.requestedTransactions.flatMap(\.actions).compactMap { $0 as? CXSetHeldCallAction }
    }

    private func endActions(for callKitID: UUID) -> Int {
        callController.requestedTransactions.flatMap(\.actions).compactMap { $0 as? CXEndCallAction }.count { $0.callUUID == callKitID }
    }

    /// Waits until the unanswered-call timer sleeps on the test clock, so advancing it wakes the timer.
    private func waitForScheduledSleep() async {
        while await (try? testClock.checkSuspension()) != nil {
            await Task.yield()
        }
    }

    /// The missed-call notification, posted from an unstructured task.
    private func missedCallRequest() async throws -> UNNotificationRequest {
        for _ in 0..<500 {
            if let request = notificationCenter.addReceivedRequest {
                return request
            }
            await Task.yield()
        }
        Issue.record("No missed-call notification was posted")
        throw CancellationError()
    }

    /// Polls `condition` for up to a second.
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func joinedRoom(_ roomID: String, ownUserID: String) -> JoinedRoomProxyMock {
        let room = JoinedRoomProxyMock(.init(id: roomID, hasOngoingCall: true, ownUserID: ownUserID))
        room.subscribeToCallDeclineEventsRtcNotificationEventIDListenerReturnValue = .success(TaskHandleSDKMock())
        room.declineCallNotificationIDReturnValue = .success(())
        return room
    }
}

/// The service's actions, as they are sent.
private final class ActionRecorder {
    private(set) var all: [CallKitServiceAction] = []
    private var cancellable: AnyCancellable?

    init(_ actions: AnyPublisher<CallKitServiceAction, Never>) {
        cancellable = actions.sink { [weak self] in self?.all.append($0) }
    }
}

/// CallKit accepting every transaction, recorded.
private final class RecordingCallController: CXCallControllerProtocol {
    private(set) var requestedTransactions = [CXTransaction]()

    func request(_ transaction: CXTransaction) async throws {
        requestedTransactions.append(transaction)
    }

    func request(_ transaction: CXTransaction, completion: @escaping @Sendable (Error?) -> Void) {
        requestedTransactions.append(transaction)
        completion(nil)
    }
}
