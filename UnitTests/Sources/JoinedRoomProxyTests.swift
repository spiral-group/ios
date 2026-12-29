//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

struct JoinedRoomProxyTests {
    private let room = RoomSDKMock()
    private let membersIterator = RoomMembersIteratorSDKMock()
    
    @Test("A member's new name reaches the typing indicator and member lookups after they rename")
    func memberRename() async throws {
        let subscribedRoom = try await makeSubscribedRoom(members: [.mock(userID: "@alice:matrix.org", displayName: "Alice")])
        let roomProxy = subscribedRoom.proxy
        
        let typingBeforeRename = deferFulfillment(roomProxy.typingMembersPublisher) { $0 == ["Alice"] }
        subscribedRoom.typingListener.call(typingUserIds: ["@alice:matrix.org"])
        try await typingBeforeRename.fulfill()
        
        setMembers([.mock(userID: "@alice:matrix.org", displayName: "Alicia")])
        let renamedMembers = deferFulfillment(roomProxy.membersPublisher.map { $0.map(\.displayName) }) { $0 == ["Alicia"] }
        subscribedRoom.membersUpdatesListener.onUpdate()
        try await renamedMembers.fulfill()
        
        let typingAfterRename = deferFulfillment(roomProxy.typingMembersPublisher) { $0 == ["Alicia"] }
        subscribedRoom.typingListener.call(typingUserIds: ["@alice:matrix.org"])
        try await typingAfterRename.fulfill()
        
        let member = try await roomProxy.getMember(userID: "@alice:matrix.org").get()
        #expect(member.displayName == "Alicia")
    }
    
    @Test("A member update that changes nothing isn't published again, and only reads the members from the store")
    func unchangedMembersNotRepublished() async throws {
        // Only the store read publishes, so nothing else can emit during the check below.
        room.membersFetchingGlobalProfilesClosure = { throw TestError.offline }
        let subscribedRoom = try await makeSubscribedRoom(members: [.mock(userID: "@alice:matrix.org", displayName: "Alice")])
        let storeReadsBefore = room.membersNoSyncCallsCount
        let syncedReadsBefore = room.membersFetchingGlobalProfilesCallsCount
        
        let republished = deferFailure(subscribedRoom.proxy.membersPublisher.dropFirst().map { $0.map(\.userID) }, timeout: .seconds(1)) { _ in true }
        subscribedRoom.membersUpdatesListener.onUpdate()
        try await republished.fulfill()
        
        #expect(room.membersNoSyncCallsCount == storeReadsBefore + 1)
        #expect(room.membersFetchingGlobalProfilesCallsCount == syncedReadsBefore)
    }
    
    @Test("A typing user without a display name, or who isn't a member, is shown by their user ID")
    func typingUserIDFallback() async throws {
        let subscribedRoom = try await makeSubscribedRoom(members: [.mock(userID: "@bob:matrix.org", displayName: nil)])
        
        let typingMembers = deferFulfillment(subscribedRoom.proxy.typingMembersPublisher) { !$0.isEmpty }
        subscribedRoom.typingListener.call(typingUserIds: ["@bob:matrix.org", "@carol:matrix.org"])
        
        #expect(try await typingMembers.fulfill() == ["@bob:matrix.org", "@carol:matrix.org"])
    }
    
    @Test("Room permalinks are generated as the configured permalink type",
          arguments: [(PermalinkType.matrixTo, "https://matrix.to/#/!room:matrix.org"),
                      (.uri, "matrix:roomid/room:matrix.org")])
    func roomPermalink(type: PermalinkType, expectedURL: String) async throws {
        room.matrixToPermalinkReturnValue = "https://matrix.to/#/!room:matrix.org"
        room.matrixPermalinkJoinReturnValue = "matrix:roomid/room:matrix.org"
        let roomProxy = try await makeSubscribedRoom(members: [], permalinkType: type).proxy
        
        let permalink = try await roomProxy.permalink().get()
        
        #expect(permalink.absoluteString == expectedURL)
        #expect(!room.matrixPermalinkJoinReceivedInvocations.contains(true))
    }
    
    @Test("Event permalinks are generated as the configured permalink type",
          arguments: [(PermalinkType.matrixTo, "https://matrix.to/#/!room:matrix.org/$event"),
                      (.uri, "matrix:roomid/room:matrix.org/e/event")])
    func eventPermalink(type: PermalinkType, expectedURL: String) async throws {
        room.matrixToEventPermalinkEventIdReturnValue = "https://matrix.to/#/!room:matrix.org/$event"
        room.matrixEventPermalinkEventIdReturnValue = "matrix:roomid/room:matrix.org/e/event"
        let roomProxy = try await makeSubscribedRoom(members: [], permalinkType: type).proxy
        
        let permalink = try await roomProxy.eventPermalink("$event").get()
        
        #expect(permalink.absoluteString == expectedURL)
    }
    
    // MARK: - Helpers
    
    private enum TestError: Error {
        case offline
    }
    
    private struct SubscribedRoom {
        let proxy: JoinedRoomProxy
        let membersUpdatesListener: RoomMembersUpdatesListener
        let typingListener: TypingNotificationsListener
    }
    
    private func makeSubscribedRoom(members: [RoomMember], permalinkType: PermalinkType? = nil) async throws -> SubscribedRoom {
        let userSettings = UserSettings.mock()
        userSettings.app.permalinkType = permalinkType
        
        setMembers(members)
        room.idReturnValue = "!room:matrix.org"
        room.roomInfoReturnValue = .mock(id: "!room:matrix.org")
        room.timelineWithConfigurationConfigurationReturnValue = makeTimeline()
        room.membersNoSyncReturnValue = membersIterator
        room.membersFetchingGlobalProfilesReturnValue = membersIterator
        room.encryptionStateReturnValue = .notEncrypted
        room.subscribeToRoomInfoUpdatesListenerReturnValue = TaskHandleSDKMock()
        room.subscribeToKnockRequestsListenerReturnValue = TaskHandleSDKMock()
        room.subscribeToEffectiveRetentionListenerReturnValue = TaskHandleSDKMock()
        
        let roomProxy = try await JoinedRoomProxy(roomListService: RoomListServiceSDKMock(),
                                                  room: room,
                                                  userSettings: userSettings,
                                                  analyticsService: AnalyticsServiceMock(.init()),
                                                  eventStringBuilder: makeEventStringBuilder())
        
        let loadedMembers = deferFulfillment(roomProxy.membersPublisher.map { $0.map(\.userID) }) { $0 == members.map(\.userId) }
        try await loadedMembers.fulfill()
        
        await waitForConfirmation("Subscribed to member changes and typing notifications", expectedCount: 2, timeout: .seconds(10)) { confirmation in
            room.subscribeToMembersUpdatesListenerClosure = { _ in
                confirmation()
                return TaskHandleSDKMock()
            }
            room.subscribeToTypingNotificationsListenerClosure = { _ in
                confirmation()
                return TaskHandleSDKMock()
            }
            Task { await roomProxy.subscribeForUpdates() }
        }
        
        return try SubscribedRoom(proxy: roomProxy,
                                  membersUpdatesListener: #require(room.subscribeToMembersUpdatesListenerReceivedListener),
                                  typingListener: #require(room.subscribeToTypingNotificationsListenerReceivedListener))
    }
    
    private func setMembers(_ members: [RoomMember]) {
        membersIterator.lenReturnValue = UInt32(members.count)
        membersIterator.nextChunkChunkSizeReturnValue = members
    }
    
    private func makeTimeline() -> TimelineSDKMock {
        let timeline = TimelineSDKMock()
        timeline.subscribeToBackPaginationStatusListenerReturnValue = TaskHandleSDKMock()
        timeline.addListenerListenerReturnValue = TaskHandleSDKMock()
        timeline.subscribeToFullyReadEventIdListenerReturnValue = TaskHandleSDKMock()
        return timeline
    }
    
    private func makeEventStringBuilder() -> RoomEventStringBuilder {
        let attributedStringBuilder = AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock)
        return RoomEventStringBuilder(stateEventStringBuilder: RoomStateEventStringBuilder(userID: "@me:matrix.org"),
                                      messageEventStringBuilder: RoomMessageEventStringBuilder(attributedStringBuilder: attributedStringBuilder,
                                                                                               style: .senderPrefixed,
                                                                                               ownUserID: "@me:matrix.org"),
                                      shouldPrefixSenderName: true)
    }
}

// MARK: - AGENT-PLATFORM (1.0.5): a call's decline, sent directly

extension JoinedRoomProxyTests {
    /// Element's queued decline, refused by encryption, wedged at the head of the room's send queue.
    @Test("A call's decline goes out directly, never through the room's send queue")
    func declineIsSentDirectly() async throws {
        let roomProxy = try await makeProxy()
        
        let result = await roomProxy.declineCall(notificationID: "$ring")
        
        guard case .success = result else {
            Issue.record("Expected the decline to be sent, got \(result)")
            return
        }
        #expect(room.spiralDeclineCallRtcNotificationEventIdReceivedInvocations == ["$ring"])
        #expect(!room.declineCallRtcNotificationEventIdCalled)
    }
    
    @Test("A refused decline comes back typed, the users it names included")
    func refusedDeclineIsTyped() async throws {
        let roomProxy = try await makeProxy()
        room.spiralDeclineCallRtcNotificationEventIdThrowableError = SpiralDirectSendError.IdentityViolations(users: ["@bob:matrix.org"])
        
        let result = await roomProxy.declineCall(notificationID: "$ring")
        
        guard case .failure(let failure) = result else {
            Issue.record("Expected a refusal, got \(result)")
            return
        }
        #expect(failure == .verifiedUser(.changedIdentity(users: ["@bob:matrix.org"])))
    }

    @Test("A refused raw send is logged by its kind and count, naming no user or device")
    func refusedRawSendLogsNoOne() async throws {
        let roomProxy = try await makeProxy()
        let refusals: [RawSendError] = [.InsecureDevices(userDeviceMap: ["@bob:matrix.org": ["BOBDEVICE"]]),
                                        .IdentityViolations(users: ["@carol:matrix.org"])]

        for refusal in refusals {
            room.sendRawReturningEventIdEventTypeContentTransactionIdStartMayHaveSentClosure = { _, _, _, _, _ in throw refusal }
            let log = try await LogCapture.text {
                _ = await roomProxy.sendSpiralPostAction(content: "{}", transactionID: "txn", start: nil, mayHaveSent: false)
            }
            #expect(log.contains("of 1 verified user(s)"))
            #expect(!log.contains("@bob") && !log.contains("@carol"))
            #expect(!log.contains("BOBDEVICE"))
        }
        #expect(room.sendRawReturningEventIdEventTypeContentTransactionIdStartMayHaveSentCallsCount == 2, "through the raw send")
    }

    @Test("A refused decline is logged by its kind, naming no user or device")
    func refusedDeclineLogsNoOne() async throws {
        let roomProxy = try await makeProxy()
        room.spiralDeclineCallRtcNotificationEventIdThrowableError = SpiralDirectSendError.InsecureDevices(userDeviceMap: ["@bob:matrix.org": ["BOBDEVICE"]])

        let log = try await LogCapture.text { _ = await roomProxy.declineCall(notificationID: "$ring") }

        #expect(log.contains("unsigned devices of 1 verified user(s)"))
        #expect(!log.contains("@bob"))
        #expect(!log.contains("BOBDEVICE"))
    }
}

// MARK: - AGENT-PLATFORM (1.0.4, SDK spiral.23): a redacted membership's member state read

extension JoinedRoomProxyTests {
    /// The room's store couldn't be read twice in a row: the SDK's `StoreUnavailable` is a failure, never an answer
    /// the tools banner would keep.
    @Test("A store the room can't read is a failure, not an answer")
    func redactedMembershipStoreUnavailableIsAFailure() async throws {
        let roomProxy = try await makeProxy()
        room.spiralToolsRedactedMembershipEventIdUserIdOriginServerTsMsThrowableError = SpiralToolsRedactedMembershipError.StoreUnavailable(reason: "store gone")
        
        let answer = await roomProxy.spiralToolsRedactedMembership(eventID: "$l", userID: "@assistant-a:matrix.org", originServerTimestamp: 9)
        
        guard case .failure(.StoreUnavailable(let reason)) = answer else {
            Issue.record("Expected StoreUnavailable, got \(answer)")
            return
        }
        #expect(reason == "store gone")
    }
    
    /// Any other error the call throws (UniFFI's own) is a failure too.
    @Test("Any other error from the read is a failure too")
    func redactedMembershipOtherErrorIsAFailure() async throws {
        let roomProxy = try await makeProxy()
        room.spiralToolsRedactedMembershipEventIdUserIdOriginServerTsMsThrowableError = TestError.offline
        
        let answer = await roomProxy.spiralToolsRedactedMembership(eventID: "$l", userID: "@assistant-a:matrix.org", originServerTimestamp: 9)
        
        guard case .failure(.StoreUnavailable) = answer else {
            Issue.record("Expected a failure, got \(answer)")
            return
        }
    }
    
    /// An answer, an unsettled one included, passes through as it is.
    @Test("The room's answer passes through")
    func redactedMembershipAnswerPassesThrough() async throws {
        let roomProxy = try await makeProxy()
        let event = spiralToolsRedactedMembershipEvent(eventId: "$l", userId: "@assistant-a:matrix.org", originServerTsMs: 9,
                                                       memberStateJson: nil, ownUserId: "@me:matrix.org")
        room.spiralToolsRedactedMembershipEventIdUserIdOriginServerTsMsReturnValue = event
        
        let answer = await roomProxy.spiralToolsRedactedMembership(eventID: "$l", userID: "@assistant-a:matrix.org", originServerTimestamp: 9)
        
        #expect(try answer.get() === event)
        #expect(room.spiralToolsRedactedMembershipEventIdUserIdOriginServerTsMsReceivedArguments?.eventId == "$l")
    }
    
    // MARK: AGENT-PLATFORM (1.0.4, SDK spiral.29): a post's edit built in Rust

    /// Rust's reason for building no edit reaches the screen as it is: each one says its own line.
    @Test("A refused post edit passes Rust's reason through", arguments: [SpiralPostEditRefusal.TooLarge, .Redacted, .NotAuthor])
    func postEditRefusalPassesThrough(refusal: SpiralPostEditRefusal) async throws {
        let roomProxy = try await makeProxy()
        room.spiralPostEditContentPostFileJsonEventIdThrowableError = refusal
        
        let answer = await roomProxy.spiralPostEditContent(post: Self.post, fileJSON: "{}", eventID: "$post")
        
        #expect(answer == .failure(refusal))
    }
    
    /// An error the SDK doesn't type (UniFFI's own) is a failed read, never an answer about the post.
    @Test("An untyped error building a post edit is a failed read")
    func postEditUntypedErrorIsAFailedRead() async throws {
        let roomProxy = try await makeProxy()
        room.spiralPostEditContentPostFileJsonEventIdThrowableError = TestError.offline
        
        let answer = await roomProxy.spiralPostEditContent(post: Self.post, fileJSON: "{}", eventID: "$post")
        
        #expect(answer == .failure(.ReadFailed))
    }
    
    @Test("A post edit Rust built is the content sent")
    func postEditContentPassesThrough() async throws {
        let roomProxy = try await makeProxy()
        room.spiralPostEditContentPostFileJsonEventIdReturnValue = #"{"m.new_content":{}}"#
        
        let answer = await roomProxy.spiralPostEditContent(post: Self.post, fileJSON: #"{"url":"mxc://x"}"#, eventID: "$post")
        
        #expect(answer == .success(#"{"m.new_content":{}}"#))
        let asked = try #require(room.spiralPostEditContentPostFileJsonEventIdReceivedArguments)
        #expect(asked.eventId == "$post")
        #expect(asked.fileJson == #"{"url":"mxc://x"}"#)
    }
    
    /// Asked before the upload, with the same refusals as the edit itself.
    @Test("The check before a post's edit passes Rust's reason through")
    func postEditCheckPassesThrough() async throws {
        let roomProxy = try await makeProxy()
        #expect(await (try? roomProxy.spiralPostEditCheck(post: Self.post, eventID: "$post").get()) != nil)
        #expect(room.spiralPostEditCheckPostEventIdReceivedArguments?.eventId == "$post")
        
        room.spiralPostEditCheckPostEventIdThrowableError = SpiralPostEditRefusal.Redacted
        guard case .failure(.Redacted) = await roomProxy.spiralPostEditCheck(post: Self.post, eventID: "$post") else {
            Issue.record("the refusal is Rust's")
            return
        }
    }
    
    private static let post = InteractivePostContent(body: "Табло", appId: "gen-abc", runtime: "1", title: "Табло", aspect: "1:1",
                                                     stateChannel: "matrix", sha256: "ab12", url: nil, fileJson: nil)
    
    private func makeProxy() async throws -> JoinedRoomProxy {
        setMembers([])
        room.idReturnValue = "!room:matrix.org"
        room.ownUserIdReturnValue = "@me:matrix.org"
        room.roomInfoReturnValue = .mock(id: "!room:matrix.org")
        room.timelineWithConfigurationConfigurationReturnValue = makeTimeline()
        room.membersNoSyncReturnValue = membersIterator
        room.membersFetchingGlobalProfilesReturnValue = membersIterator
        room.encryptionStateReturnValue = .notEncrypted
        room.subscribeToRoomInfoUpdatesListenerReturnValue = TaskHandleSDKMock()
        room.subscribeToKnockRequestsListenerReturnValue = TaskHandleSDKMock()
        return try await JoinedRoomProxy(roomListService: RoomListServiceSDKMock(),
                                         room: room,
                                         userSettings: UserSettings.mock(),
                                         analyticsService: AnalyticsServiceMock(.init()),
                                         eventStringBuilder: makeEventStringBuilder())
    }
}

private extension RoomMember {
    static func mock(userID: String, displayName: String?) -> RoomMember {
        RoomMember(userId: userID,
                   displayName: displayName,
                   avatarUrl: nil,
                   status: nil,
                   call: nil,
                   membership: .join,
                   isNameAmbiguous: false,
                   powerLevel: .value(value: 0),
                   isIgnored: false,
                   suggestedRoleForPowerLevel: .user,
                   membershipChangeReason: nil,
                   isServiceMember: false)
    }
}

extension RoomInfo {
    static func mock(id: String) -> RoomInfo {
        RoomInfo(id: id,
                 encryptionState: .notEncrypted,
                 creators: nil,
                 displayName: "Room",
                 rawName: nil,
                 topic: nil,
                 avatarUrl: nil,
                 isDirect: false,
                 isDm: false,
                 isPublic: nil,
                 isSpace: false,
                 successorRoom: nil,
                 isFavourite: false,
                 isLowPriority: false,
                 canonicalAlias: nil,
                 alternativeAliases: [],
                 membership: .joined,
                 inviter: nil,
                 heroes: [],
                 activeMembersCount: 0,
                 invitedMembersCount: 0,
                 joinedMembersCount: 0,
                 activeServiceMembersCount: 0,
                 serviceMembers: [],
                 highlightCount: 0,
                 notificationCount: 0,
                 cachedUserDefinedNotificationMode: nil,
                 hasRoomCall: false,
                 activeRoomCallParticipants: [],
                 activeRoomCallConsensusIntent: .none,
                 isMarkedUnread: false,
                 numUnreadMessages: 0,
                 numUnreadNotifications: 0,
                 numUnreadMentions: 0,
                 pinnedEventIds: [],
                 joinRule: nil,
                 historyVisibility: .shared,
                 powerLevels: nil,
                 roomVersion: nil,
                 privilegedCreatorsRole: false)
    }
}

// MARK: - A ring's call (1.0.5, RELEASE-1.0.5 «ring end»)

extension JoinedRoomProxyTests {
    @Test("A ring's call state is Rust's answer, asked by the ring's caller, time and event",
          arguments: [(SpiralRingState.live, RingCallState.live), (.ended, .ended), (.notSyncedYet, .notSyncedYet)])
    func aRingsCallStateIsRustsAnswer(rust: SpiralRingState, expected: RingCallState) async throws {
        let proxy = try await makeProxy()
        room.spiralRingStateCallerUserIdRingTsRingEventIdReturnValue = rust

        let state = await proxy.ringCallState(callerID: "@caller:matrix.org", ringTimestamp: 1_765_000_000_000, ringEventID: "$ring")

        #expect(state == expected)
        let asked = try #require(room.spiralRingStateCallerUserIdRingTsRingEventIdReceivedArguments)
        #expect(asked.callerUserId == "@caller:matrix.org" && asked.ringTs == 1_765_000_000_000 && asked.ringEventId == "$ring")
    }
}
