//
// Copyright 2025 Element Creations Ltd.
// Copyright 2024-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
struct TimelineItemFactoryTests {
    @Test
    func callInvite() throws {
        let ownUserID = "@alice:matrix.org"
        let senderUserID = "@bob:matrix.org"
        
        let factory = RoomTimelineItemFactory(userID: ownUserID,
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(),
                                                                                               permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: ownUserID))
        
        let eventTimelineItem = EventTimelineItem.mockCallInvite(sender: senderUserID)
        
        let eventTimelineItemProxy = EventTimelineItemProxy(item: eventTimelineItem, uniqueID: .init("0"))
        
        let item = try #require(factory.buildTimelineItem(for: eventTimelineItemProxy, isDM: false) as? CallInviteRoomTimelineItem,
                                "Incorrect item type")
        
        #expect(item.isReactable == false)
        #expect(item.canBeRepliedTo == false)
        #expect(item.isEditable == false)
        #expect(item.sender == TimelineItemSender(id: senderUserID))
        #expect(item.properties.isEdited == false)
        #expect(item.properties.reactions == [])
        #expect(item.properties.deliveryStatus == nil)
    }
    
    // AGENT-PLATFORM (calls-in-app walk F7; decisions 171/172): call tiles
    // built from SDK fixtures, one test per row of the call-tiles matrix's
    // expected tiles (`docs/walkthroughs/call-tiles-matrix-2026-10-15.md`).
    // `me` rang: the caller's side; `peer` rang: the callee's side.

    // MARK: DM — answered

    /// D1: answered at +16 s, ended at +156 s; the length is the talk time.
    @Test
    func aDMCallerSeesAnOutgoingCallWithTheTalkTime() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                          answeredBy: [Self.peer], answeredTsMillis: Self.at(16),
                                                          joinedBy: [Self.me, Self.peer], firstJoinedTsMillis: Self.at(16),
                                                          ownUserJoined: true, endedTsMillis: Self.at(156)),
                                     isDM: true)

        Self.expect(tile, .answered(duration: 140),
                    title: UntranslatedL10n.screenNativeCallTileOutgoing, subtitle: "2m 20s")
    }

    @Test
    func aDMCalleeSeesAnIncomingCallWithTheTalkTime() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          answeredBy: [Self.me], answeredTsMillis: Self.at(16),
                                                          joinedBy: [Self.peer, Self.me], firstJoinedTsMillis: Self.at(16),
                                                          ownUserJoined: true, endedTsMillis: Self.at(156)),
                                     isDM: true)

        Self.expect(tile, .answered(duration: 140),
                    title: UntranslatedL10n.screenNativeCallTileIncoming, subtitle: "2m 20s")
    }

    /// Without an answer time or an end there is no length to show, and none is made up.
    @Test
    func anAnsweredDMCallWithoutItsTimesShowsNoLength() throws {
        let noStart = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                             answeredBy: [Self.peer], joinedBy: [Self.me, Self.peer],
                                                             ownUserJoined: true, endedTsMillis: Self.at(156)),
                                        isDM: true)
        let noEnd = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                           answeredBy: [Self.peer], answeredTsMillis: Self.at(16),
                                                           joinedBy: [Self.me, Self.peer], firstJoinedTsMillis: Self.at(16),
                                                           ownUserJoined: true),
                                      isDM: true)

        Self.expect(noStart, .answered(duration: nil), title: UntranslatedL10n.screenNativeCallTileOutgoing, subtitle: nil)
        Self.expect(noEnd, .answered(duration: nil), title: UntranslatedL10n.screenNativeCallTileOutgoing, subtitle: nil)
    }

    // MARK: DM — late answer

    /// A CallKit answer tapped at the end of the 30 s ring lands after the
    /// SDK's answer window: `answeredBy` is empty, but the call happened.
    @Test
    func aDMCallerSeesALateAnswerAsAnOutgoingCall() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                          joinedBy: [Self.me, Self.peer], firstJoinedTsMillis: Self.at(31),
                                                          ownUserJoined: true, endedTsMillis: Self.at(91)),
                                     isDM: true)

        Self.expect(tile, .answered(duration: 60),
                    title: UntranslatedL10n.screenNativeCallTileOutgoing, subtitle: "1m")
    }

    @Test
    func aDMCalleeSeesALateAnswerAsAnIncomingCall() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          joinedBy: [Self.peer, Self.me], firstJoinedTsMillis: Self.at(31),
                                                          ownUserJoined: true, endedTsMillis: Self.at(91)),
                                     isDM: true)

        Self.expect(tile, .answered(duration: 60),
                    title: UntranslatedL10n.screenNativeCallTileIncoming, subtitle: "1m")
    }

    /// A late join with no recorded end yet is still an answer, with no length.
    @Test
    func aDMLateJoinWithNoEndIsAnAnswerWithoutLength() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          joinedBy: [Self.peer, Self.me], firstJoinedTsMillis: Self.at(31),
                                                          ownUserJoined: true),
                                     isDM: true)

        Self.expect(tile, .answered(duration: nil), title: UntranslatedL10n.screenNativeCallTileIncoming, subtitle: nil)
    }

    /// The caller's own second device joining is no answer.
    @Test
    func aDMCallerJoiningFromAnotherDeviceIsNoAnswer() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                          joinedBy: [Self.me], ownUserJoined: true, endedTsMillis: Self.at(32)),
                                     isDM: true)

        Self.expect(tile, .cancelled, title: UntranslatedL10n.screenNativeCallTileCancelled, subtitle: nil)
    }

    /// A join after the call had already ended answered nothing.
    @Test
    func aDMJoinAfterTheEndIsNoAnswer() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                          joinedBy: [Self.me, Self.peer], firstJoinedTsMillis: Self.at(40),
                                                          ownUserJoined: true, endedTsMillis: Self.at(32)),
                                     isDM: true)

        Self.expect(tile, .cancelled, title: UntranslatedL10n.screenNativeCallTileCancelled, subtitle: nil)
    }

    // MARK: DM — declined

    @Test
    func aDMCallerSeesTheirCallDeclined() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring", declinedBy: [Self.peer],
                                                          joinedBy: [Self.me], ownUserJoined: true, endedTsMillis: Self.at(6)),
                                     isDM: true)

        Self.expect(tile, .declined(byMe: false), title: L10n.commonCallDeclined, subtitle: nil)
    }

    @Test
    func aDMCalleeSeesTheyDeclined() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring", declinedBy: [Self.me],
                                                          joinedBy: [Self.peer], endedTsMillis: Self.at(6)),
                                     isDM: true)

        Self.expect(tile, .declined(byMe: true), title: L10n.commonCallYouDeclined, subtitle: nil)
    }

    // MARK: DM — unanswered and cancelled

    /// D3: my ring timed out. I missed nothing: a grey cancelled call, no call back.
    @Test
    func aDMCallerSeesTheirUnansweredRingAsCancelled() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                          joinedBy: [Self.me], ownUserJoined: true, endedTsMillis: Self.at(32)),
                                     isDM: true)

        Self.expect(tile, .cancelled, title: UntranslatedL10n.screenNativeCallTileCancelled, subtitle: nil)
    }

    /// D4: I hung up at +8 s.
    @Test
    func aDMCallerSeesTheirCancelledRingAsCancelled() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                          joinedBy: [Self.me], ownUserJoined: true, endedTsMillis: Self.at(8)),
                                     isDM: true)

        Self.expect(tile, .cancelled, title: UntranslatedL10n.screenNativeCallTileCancelled, subtitle: nil)
    }

    @Test
    func aDMCalleeSeesAnUnansweredRingAsMissed() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          joinedBy: [Self.peer], endedTsMillis: Self.at(32)),
                                     isDM: true)

        Self.expect(tile, .missed, title: UntranslatedL10n.screenNativeCallTileMissed,
                    subtitle: UntranslatedL10n.screenNativeCallTileCallBack)
        #expect(tile.isMissed)
        #expect(tile.callsBackOnTap)
    }

    /// AGENT-PLATFORM (1.0.5, SDK spiral.10): an assistant that joins to take notes answers nobody's ring; the SDK counts it
    /// among who joined, not as the answer.
    @Test
    func aDMCalleeWhoseAssistantJoinedStillMissedTheCall() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          joinedBy: [Self.peer, "@assistant-me:matrix.org"], endedTsMillis: Self.at(32)),
                                     isDM: true)

        Self.expect(tile, .missed, title: UntranslatedL10n.screenNativeCallTileMissed,
                    subtitle: UntranslatedL10n.screenNativeCallTileCallBack)
        #expect(tile.isMissed)
    }

    /// Cancel and missed read the same for the callee, by design.
    @Test
    func aDMCalleeSeesACancelledRingAsMissed() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          joinedBy: [Self.peer], endedTsMillis: Self.at(8)),
                                     isDM: true)

        Self.expect(tile, .missed, title: UntranslatedL10n.screenNativeCallTileMissed,
                    subtitle: UntranslatedL10n.screenNativeCallTileCallBack)
    }

    // MARK: DM — ongoing

    /// D1b: the active tile's timer counts from the answer, as the call bar
    /// does, not from the ring.
    @Test
    func aDMCallerInTheirOngoingCallHasNoJoinAndCountsFromTheAnswer() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                          activeMembers: [Self.me, Self.peer], callStartTsMillis: Self.at(0),
                                                          isJoined: true,
                                                          answeredBy: [Self.peer], answeredTsMillis: Self.at(16),
                                                          joinedBy: [Self.me, Self.peer], firstJoinedTsMillis: Self.at(17),
                                                          ownUserJoined: true),
                                     isDM: true)

        #expect(tile.callState == .active(activeMembers: [Self.me, Self.peer], callStartTimestamp: Self.date(Self.at(16)), isGroup: false, isCallerAlone: false, canJoin: true))
    }

    /// A late answer outside the SDK's answer window counts from the callee's join.
    @Test
    func anOngoingDMCallAnsweredLateCountsFromTheJoin() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          activeMembers: [Self.peer, Self.me], callStartTsMillis: Self.at(0),
                                                          isJoined: true,
                                                          joinedBy: [Self.peer, Self.me], firstJoinedTsMillis: Self.at(31),
                                                          ownUserJoined: true),
                                     isDM: true)

        #expect(tile.callState == .active(activeMembers: [Self.peer, Self.me], callStartTimestamp: Self.date(Self.at(31)), isGroup: false, isCallerAlone: false, canJoin: true))
    }

    /// Still ringing: Join, and no running timer.
    @Test
    func aDMCalleeNotInTheRingingCallGetsJoinAndNoTimer() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          activeMembers: [Self.peer], callStartTsMillis: Self.at(0),
                                                          joinedBy: [Self.peer]),
                                     isDM: true)

        #expect(tile.callState == .active(activeMembers: [Self.peer], callStartTimestamp: nil, isGroup: false, isCallerAlone: true, canJoin: true))
    }

    // MARK: Group

    /// G2d: B joined at +73 s, past any ring window. Everyone sees the call
    /// with its length from that first join, and no direction.
    @Test
    func aGroupMemberWhoJoinedSeesTheGroupCallWithItsLength() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          joinedBy: [Self.peer, Self.me], firstJoinedTsMillis: Self.at(73),
                                                          ownUserJoined: true, endedTsMillis: Self.at(150)),
                                     isDM: false)

        Self.expect(tile, .groupCall(duration: 77, ownUserJoined: true),
                    title: UntranslatedL10n.screenNativeCallTileGroup, subtitle: "1m 17s")
    }

    /// G1: the starter of a call someone answered in time reads the same
    /// group call, not "Outgoing call".
    @Test
    func aGroupCallStarterSeesTheGroupCallNotAnOutgoingCall() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                          answeredBy: [Self.peer], answeredTsMillis: Self.at(17),
                                                          joinedBy: [Self.me, Self.peer], firstJoinedTsMillis: Self.at(17),
                                                          ownUserJoined: true, endedTsMillis: Self.at(46)),
                                     isDM: false)

        Self.expect(tile, .groupCall(duration: 29, ownUserJoined: true),
                    title: UntranslatedL10n.screenNativeCallTileGroup, subtitle: "29s")
    }

    /// The starter's own membership (sent just before the ring) may not be
    /// loaded, so the SDK can't see them join; the starter was in their call.
    @Test
    func aGroupCallStarterIsNeverToldTheyDidNotJoin() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                          joinedBy: [Self.peer], firstJoinedTsMillis: Self.at(17),
                                                          ownUserJoined: false, endedTsMillis: Self.at(46)),
                                     isDM: false)

        Self.expect(tile, .groupCall(duration: 29, ownUserJoined: true),
                    title: UntranslatedL10n.screenNativeCallTileGroup, subtitle: "29s")
    }

    /// G-third: a member who never joined missed the group's call, and its title says so (operator 2026-12-22), not "Incoming call · 46s".
    @Test
    func aGroupMemberWhoNeverJoinedMissedTheCallAndIsToldSo() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          answeredBy: [Self.third], answeredTsMillis: Self.at(17),
                                                          joinedBy: [Self.peer, Self.third], firstJoinedTsMillis: Self.at(17),
                                                          ownUserJoined: false, endedTsMillis: Self.at(63)),
                                     isDM: false)

        Self.expect(tile, .groupCall(duration: 46, ownUserJoined: false),
                    title: UntranslatedL10n.screenNativeCallTileMissedGroup,
                    subtitle: "46s · \(UntranslatedL10n.screenNativeCallTileNotJoined)")
        #expect(tile.isMissed)
        #expect(!tile.callsBackOnTap, "a tap would ring everyone")
    }

    /// Beside Persian digits a «·» reads as a zero: the tile joins the length with «، » in Persian.
    @Test
    func aGroupCallsLengthIsJoinedByTheLanguagesSeparator() throws {
        defer { Bundle.overrideLocalizations = nil }
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          joinedBy: [Self.peer, Self.third], firstJoinedTsMillis: Self.at(17),
                                                          ownUserJoined: false, endedTsMillis: Self.at(63)),
                                     isDM: false)

        Bundle.overrideLocalizations = ["fa"]
        #expect(tile.tombstoneSubtitle(for: .groupCall(duration: 46, ownUserJoined: false)) == "46s\u{060C} شما نپیوستید")
    }

    /// A decline doesn't hide a group call the others had.
    @Test
    func aGroupCallIDeclinedThatOthersHadIsTheGroupCall() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring", declinedBy: [Self.me],
                                                          joinedBy: [Self.peer, Self.third], firstJoinedTsMillis: Self.at(20),
                                                          endedTsMillis: Self.at(80)),
                                     isDM: false)

        Self.expect(tile, .groupCall(duration: 60, ownUserJoined: false),
                    title: UntranslatedL10n.screenNativeCallTileGroup,
                    subtitle: "1m · \(UntranslatedL10n.screenNativeCallTileNotJoined)")
    }

    /// G3b / walk call 0: a group call its starter sat in alone and left.
    @Test
    func aGroupCallNobodyElseJoinedReadsEnded() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, joinedBy: [Self.me], ownUserJoined: true,
                                                          endedTsMillis: Self.at(295)),
                                     isDM: false)

        Self.expect(tile, .unclassified, title: UntranslatedL10n.screenNativeCallTileEnded, subtitle: nil)
    }

    @Test
    func aDeclinedGroupCallNobodyJoinedReadsEnded() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring", declinedBy: [Self.me],
                                                          joinedBy: [Self.peer], endedTsMillis: Self.at(10)),
                                     isDM: false)

        Self.expect(tile, .groupDeclined(byMe: true), title: UntranslatedL10n.screenNativeCallTileEnded, subtitle: nil)
    }

    /// G2a: a running group call keeps its Join, however long nobody joined,
    /// and its timer counts from the first join by someone other than the
    /// starter, never from the ring or an answer.
    @Test
    func aRunningGroupCallKeepsItsJoinAndCountsFromTheFirstJoin() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          activeMembers: [Self.peer, Self.third], callStartTsMillis: Self.at(0),
                                                          answeredBy: [Self.third], answeredTsMillis: Self.at(70),
                                                          joinedBy: [Self.peer, Self.third], firstJoinedTsMillis: Self.at(73)),
                                     isDM: false)

        #expect(tile.callState == .active(activeMembers: [Self.peer, Self.third], callStartTimestamp: Self.date(Self.at(73)), isGroup: true, isCallerAlone: false, canJoin: true))
    }

    /// A group call its starter still sits in alone: no running timer.
    @Test
    func aGroupCallNobodyElseJoinedYetHasNoTimer() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                          activeMembers: [Self.me], callStartTsMillis: Self.at(0),
                                                          isJoined: true,
                                                          joinedBy: [Self.me], ownUserJoined: true),
                                     isDM: false)

        #expect(tile.callState == .active(activeMembers: [Self.me], callStartTimestamp: nil, isGroup: true, isCallerAlone: true, canJoin: false))
    }

    // MARK: 1.0.5 — Rust decides, the tile draws

    /// The caller on two devices and the callee in: two people, a 1:1 call, counted as people.
    @Test
    func aCallerOnTwoDevicesWithTheCalleeInIsAOneToOneCall() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.peer, notificationType: "ring",
                                                          activeMembers: [Self.peer, Self.peer, Self.me], callStartTsMillis: Self.at(0),
                                                          isJoined: true,
                                                          answeredBy: [Self.me], answeredTsMillis: Self.at(5),
                                                          joinedBy: [Self.peer, Self.me], firstJoinedTsMillis: Self.at(5),
                                                          ownUserJoined: true),
                                     isDM: true)

        #expect(tile.callState == .active(activeMembers: [Self.peer, Self.me], callStartTimestamp: Self.date(Self.at(5)), isGroup: false, isCallerAlone: false, canJoin: true))
        #expect(CallNotificationRoomTimelineItem.activeTitle(isGroup: false, isCallerAlone: false, isOutgoing: false, senderName: "Bob")
            == L10n.commonCallInProgress)
    }

    /// My own ring nobody answered yet reads as an outgoing call, not as my own name.
    @Test
    func myOwnRingingDMCallReadsAsOutgoing() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring",
                                                          activeMembers: [Self.me], callStartTsMillis: Self.at(0),
                                                          isJoined: true, joinedBy: [Self.me], ownUserJoined: true),
                                     isDM: true)

        guard case .active(_, _, let isGroup, let isCallerAlone, _) = tile.callState else {
            Issue.record("Expected a running call, got \(tile.callState)")
            return
        }
        #expect(CallNotificationRoomTimelineItem.activeTitle(isGroup: isGroup, isCallerAlone: isCallerAlone, isOutgoing: tile.isOutgoing,
                                                             senderName: "Alice") == UntranslatedL10n.screenNativeCallTileOutgoing)
    }

    /// My own ring before its call is seen (no running call yet, no end) rings while its window lasts, and the tile
    /// knows until when.
    @Test
    func myOwnRingBeforeItsCallIsSeen() throws {
        let rang = Date.now
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring", timestamp: rang), isDM: true)

        #expect(tile.callState == .active(activeMembers: [], callStartTimestamp: nil, isGroup: false, isCallerAlone: true, canJoin: false))
        let ringsUntil = try #require(tile.ringsUntil)
        #expect(abs(ringsUntil.timeIntervalSince(rang) - 30) < 0.01)
    }

    /// A ring of mine the send queue may still send keeps ringing; one it gave up on reads as cancelled.
    @Test
    func onlyARingThatCantBeSentStopsRinging() throws {
        let ring = EventTimelineItem.mockRtcNotification(sender: Self.me, notificationType: "ring", timestamp: .now)
        func failedSend(isRecoverable: Bool) -> EventTimelineItem {
            EventTimelineItem(configuration: .init(sender: Self.me,
                                                   timestamp: ring.timestamp,
                                                   localSendState: .sendingFailed(error: .crossVerificationRequired, isRecoverable: isRecoverable),
                                                   content: ring.content))
        }

        let mayStillBeSent = try Self.callTile(failedSend(isRecoverable: true), isDM: true)
        #expect(mayStillBeSent.ringsUntil != nil)
        guard case .active = mayStillBeSent.callState else {
            Issue.record("Expected a ringing call, got \(mayStillBeSent.callState)")
            return
        }
        let givenUp = try Self.callTile(failedSend(isRecoverable: false), isDM: true)
        #expect(givenUp.callState == .tombstoned(outcome: .cancelled))
        #expect(givenUp.ringsUntil == nil)
    }

    /// My own ring whose window has passed reads as cancelled, with no timer left to set.
    @Test
    func myOwnRingAfterItsWindowIsCancelled() throws {
        let tile = try Self.callTile(.mockRtcNotification(sender: Self.me, notificationType: "ring"), isDM: true)

        #expect(tile.callState == .tombstoned(outcome: .cancelled))
        #expect(tile.ringsUntil == nil)
    }

    private static let me = "@alice:matrix.org"
    private static let peer = "@bob:matrix.org"
    private static let third = "@carol:matrix.org"

    /// A server timestamp `seconds` after the ring (the fixture's own timestamp).
    private static func at(_ seconds: UInt64) -> UInt64 {
        UInt64(Date.mock.timeIntervalSince1970 * 1000) + seconds * 1000
    }

    private static func date(_ millis: UInt64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
    }

    private static func callTile(_ item: EventTimelineItem, isDM: Bool) throws -> CallNotificationRoomTimelineItem {
        let factory = RoomTimelineItemFactory(userID: me,
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: me))
        let proxy = EventTimelineItemProxy(item: item, uniqueID: .init("0"))
        return try #require(factory.buildTimelineItem(for: proxy, isDM: isDM) as? CallNotificationRoomTimelineItem,
                            "Incorrect item type")
    }

    private static func expect(_ tile: CallNotificationRoomTimelineItem,
                               _ outcome: CallNotificationRoomTimelineItem.TombstonedOutcome,
                               title: String,
                               subtitle: String?,
                               sourceLocation: SourceLocation = #_sourceLocation) {
        guard case .tombstoned(let actual) = tile.callState else {
            Issue.record("Expected an ended call, got \(tile.callState)", sourceLocation: sourceLocation)
            return
        }
        #expect(actual == outcome, sourceLocation: sourceLocation)
        #expect(tile.tombstoneTitle(for: actual) == title, sourceLocation: sourceLocation)
        #expect(tile.tombstoneSubtitle(for: actual) == subtitle, sourceLocation: sourceLocation)
    }
    
    // AGENT-PLATFORM (Brief 0066): the Interactive Post tests from here down.
    /// An Interactive Post carries what every other message carries.
    ///
    /// This is the only test standing between a post and the state it shipped
    /// in: `properties` was left at its default, so reactions, read receipts
    /// and the edited marker were all dead while the row looked finished. The
    /// reaction was reaching the server the whole time — only the row never
    /// asked for it back.
    @Test
    func interactivePostKeepsMessageProperties() throws {
        let ownUserID = "@alice:matrix.org"
        let senderUserID = "@bob:matrix.org"
        
        let factory = RoomTimelineItemFactory(userID: ownUserID,
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: ownUserID))
        
        let reaction = Reaction(key: "👍", senders: [.init(senderId: ownUserID, timestamp: 1_700_000_000_000, sendState: nil)])
        let receipt = Receipt(timestamp: 1_700_000_000_000)
        
        let eventTimelineItem = EventTimelineItem.mockInteractivePost(sender: senderUserID,
                                                                      reactions: [reaction],
                                                                      readReceipts: [senderUserID: receipt],
                                                                      isEdited: true)
        
        let proxy = EventTimelineItemProxy(item: eventTimelineItem, uniqueID: .init("0"))
        
        let item = try #require(factory.buildTimelineItem(for: proxy, isDM: false) as? InteractivePostRoomTimelineItem,
                                "Incorrect item type")
        
        #expect(item.properties.reactions.map(\.key) == ["👍"])
        #expect(item.properties.reactions.first?.senders.map(\.id) == [ownUserID])
        #expect(item.properties.orderedReadReceipts.isEmpty) // AGENT-PLATFORM (Brief 0083, question 359): a receipt moving changes no row.
        #expect(item.properties.isEdited)
        
        // Taken from the SDK rather than invented here. `canBeRepliedTo` was
        // once derived from whether the post was itself a reply, which said a
        // post you replied to could not be replied to again.
        #expect(item.canBeRepliedTo)
        #expect(item.isEditable == false)
        #expect(item.post.title == "a counter")
    }

    /// A quoted post says it is a post.
    ///
    /// Replies, thread summaries and search results all render whatever the
    /// factory hands them. A post used to arrive as `.message(.text(title))` —
    /// indistinguishable from somebody having typed its name, in the three
    /// places where a reader most needs to know what they are looking at.
    @Test
    func aQuotedPostIsNotMistakenForSomebodyTypingItsName() {
        let factory = RoomTimelineItemFactory(userID: "@alice:matrix.org",
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: "@alice:matrix.org"))

        let post = MessageType.interactivePost(content: .init(body: "a counter",
                                                              appId: "counter",
                                                              runtime: "1",
                                                              title: "a counter",
                                                              aspect: "4:3",
                                                              stateChannel: "matrix",
                                                              sha256: String(repeating: "a", count: 64),
                                                              url: "mxc://spiral.md/abc",
                                                              fileJson: nil))

        #expect(factory.buildEventContent(messageType: post, senderID: "@bob:matrix.org", senderDisplayName: nil)
            == .interactivePost(title: "a counter"))

        // Everything else keeps travelling as it did.
        let text = MessageType.text(content: .init(body: "hello", formatted: nil))
        guard case .message(.text(let content)) = factory.buildEventContent(messageType: text,
                                                                            senderID: "@bob:matrix.org",
                                                                            senderDisplayName: nil) else {
            Issue.record("a text message stopped being a text message")
            return
        }
        #expect(content.body == "hello")
    }
    
    // AGENT-PLATFORM (Brief 0066 § 5.89)
    /// The agent-tools fallback reaches the factory as `.other`. It must come
    /// out as the state row it stands in for — and any other `.other` must
    /// stay hidden, as upstream has it.
    // AGENT-PLATFORM (Brief 0073): only an agent's notice becomes a card; a
    // person sending the same msgtype gets plain text, so nobody can forge a
    // «sign-in phrase changed» card.
    @Test
    func aNoticeIsACardOnlyFromAnAgent() throws {
        let factory = RoomTimelineItemFactory(userID: "@alice:spiral.md",
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: "@alice:spiral.md"))
        
        let fromAgent = EventTimelineItemProxy(item: .mockSpiralNotice(sender: "@assistant-alice:spiral.md"), uniqueID: .init("0"))
        #expect(factory.buildTimelineItem(for: fromAgent, isDM: true) is SpiralNoticeRoomTimelineItem)
        
        let fromPerson = EventTimelineItemProxy(item: .mockSpiralNotice(sender: "@mallory:spiral.md"), uniqueID: .init("1"))
        let item = try #require(factory.buildTimelineItem(for: fromPerson, isDM: true) as? TextRoomTimelineItem)
        #expect(item.content.body == "fallback")
    }
    
    // AGENT-PLATFORM (decision 371): the summary's card is a message, for what a person does with it; from a person,
    // or in a shape this build doesn't know, it's the plain text it says.
    @Test
    func aCallSummaryIsACardOnlyFromAnAgent() throws {
        let factory = RoomTimelineItemFactory(userID: "@alice:spiral.md",
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: "@alice:spiral.md"))
        let facts = #"{"kind":"call_summary","title":"Call summary","summary":"We agreed.","decisions":["Ship it"],"action_items":["Send it"]}"#
        
        let fromAgent = EventTimelineItemProxy(item: .mockCallSummary(sender: "@assistant-alice:spiral.md", facts: facts), uniqueID: .init("0"))
        let card = try #require(factory.buildTimelineItem(for: fromAgent, isDM: true) as? CallSummaryRoomTimelineItem)
        #expect(card.summary == SpiralCallSummary(title: "Call summary", text: "We agreed.", decisions: ["Ship it"], actionItems: ["Send it"]))
        #expect(card.body == "The whole summary")
        #expect(card.isCopyable)
        #expect(!card.isEditable)
        
        let fromPerson = EventTimelineItemProxy(item: .mockCallSummary(sender: "@mallory:spiral.md", facts: facts), uniqueID: .init("1"))
        #expect(factory.buildTimelineItem(for: fromPerson, isDM: true) is TextRoomTimelineItem)
        
        let newerShape = #"{"kind":"call_summary","summary":{"paragraphs":["We agreed."]},"decisions":[],"action_items":[]}"#
        let unknown = EventTimelineItemProxy(item: .mockCallSummary(sender: "@assistant-alice:spiral.md", facts: newerShape), uniqueID: .init("2"))
        let text = try #require(factory.buildTimelineItem(for: unknown, isDM: true) as? TextRoomTimelineItem)
        #expect(text.content.body == "The whole summary")
    }
    
    // AGENT-PLATFORM (security pass 2, M1): a draft card publishes its code
    // as the reader with one tap, into the room it names — so only an agent's
    // draft is one. Anyone else's reads as the text it is.
    @Test
    func aDraftIsAPublishCardOnlyFromAnAgent() throws {
        let factory = RoomTimelineItemFactory(userID: "@alice:spiral.md",
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: "@alice:spiral.md"))
        
        let fromAgent = EventTimelineItemProxy(item: .mockInteractiveDraft(sender: "@assistant-alice:spiral.md"), uniqueID: .init("0"))
        #expect(factory.buildTimelineItem(for: fromAgent, isDM: true) is InteractiveDraftRoomTimelineItem)
        
        let fromPerson = EventTimelineItemProxy(item: .mockInteractiveDraft(sender: "@mallory:spiral.md", body: "Draft: Poll"), uniqueID: .init("1"))
        let item = try #require(factory.buildTimelineItem(for: fromPerson, isDM: true) as? TextRoomTimelineItem)
        #expect(item.content.body == "Draft: Poll")
        
        // N6: the agent namespaces are this server's; elsewhere they are names.
        let fromAForeignAssistant = EventTimelineItemProxy(item: .mockInteractiveDraft(sender: "@assistant-alice:evil.example"), uniqueID: .init("2"))
        #expect(factory.buildTimelineItem(for: fromAForeignAssistant, isDM: true) is TextRoomTimelineItem)
    }
    
    @Test
    func agentToolsFallbackBecomesAStateRow() throws {
        let ownUserID = "@alice:matrix.org"
        let agent = "@assistant-alice:matrix.org"
        let stateEventStringBuilder = RoomStateEventStringBuilder(userID: ownUserID)
        let factory = RoomTimelineItemFactory(userID: ownUserID,
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: stateEventStringBuilder)
        let fallback = """
        {"type":"com.spiral.tools.changed","sender":"\(agent)",
         "content":{"version":1,"by":"\(ownUserID)","at":1000,"tools":[{"tool":"summarize","enabled":true}],"fallback":true}}
        """
        
        let item = EventTimelineItemProxy(item: .mockOtherMessageLike(sender: agent, originalJSON: fallback), uniqueID: .init("0"))
        let row = try #require(factory.buildTimelineItem(for: item, isDM: false) as? StateRoomTimelineItem,
                               "the fallback is a state row")
        let expected = try #require(spiralToolsFallbackRow(rawJson: fallback, sender: agent, ownUserId: ownUserID))
        #expect(row.body == stateEventStringBuilder.buildSpiralToolsRowString(expected, sender: TimelineItemSender(id: agent)))
        
        let unknown = #"{"type":"com.example.unknown","sender":"@bob:matrix.org","content":{}}"#
        let other = EventTimelineItemProxy(item: .mockOtherMessageLike(sender: "@bob:matrix.org", originalJSON: unknown), uniqueID: .init("1"))
        #expect(factory.buildTimelineItem(for: other, isDM: false) == nil, "any other custom event stays hidden")
    }
    
    @Test
    func agentToolRowsAreMarkedForTheFold() throws {
        let agent = "@assistant-alice:matrix.org"
        let factory = RoomTimelineItemFactory(userID: "@alice:matrix.org",
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: "@alice:matrix.org"))
        let json = """
        {"type":"com.spiral.tools","state_key":"\(agent)","sender":"\(agent)",
         "content":{"by":"@alice:matrix.org","at":1000,"tools":[{"tool":"summarize","enabled":true}],
                    "changes":[{"action":"armed","tool":"summarize","actor":"owner"}]}}
        """
        let content = TimelineItemContent.state(stateKey: agent, content: .custom(eventType: "com.spiral.tools"))
        let item = EventTimelineItemProxy(item: .init(configuration: .init(sender: agent, originalJSON: json, content: content)), uniqueID: .init("0"))
        let row = try #require(factory.buildTimelineItem(for: item, isDM: false) as? StateRoomTimelineItem)
        #expect(row.isAgentToolChange)
        #expect(row.isAgentToolChangeByYou)
        
        let otherRow = StateRoomTimelineItem(id: .randomVirtual, body: "", timestamp: .mock, isOutgoing: false, isEditable: false, canBeRepliedTo: false, sender: .init(id: ""))
        #expect(CollapsibleTimelineItem(items: [row, row]).isOnlyAgentToolChanges)
        #expect(!CollapsibleTimelineItem(items: [row, otherRow]).isOnlyAgentToolChanges)
    }
    
    @Test
    func anEventThatChangedNothingHasNoRow() {
        let agent = "@assistant-alice:matrix.org"
        let factory = RoomTimelineItemFactory(userID: "@alice:matrix.org",
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: "@alice:matrix.org"))
        let content = #""content":{"by":"@alice:matrix.org","at":1000,"tools":[{"tool":"summarize","enabled":true}],"changes":[]}"#
        let state = #"{"type":"com.spiral.tools","state_key":"\#(agent)","sender":"\#(agent)",\#(content)}"#
        let stateItem = EventTimelineItemProxy(item: .init(configuration: .init(sender: agent,
                                                                                originalJSON: state,
                                                                                content: .state(stateKey: agent, content: .custom(eventType: "com.spiral.tools")))),
                                               uniqueID: .init("0"))
        #expect(factory.buildTimelineItem(for: stateItem, isDM: false) == nil)
        
        let fallback = #"{"type":"com.spiral.tools.changed","sender":"\#(agent)",\#(content)}"#
        let fallbackItem = EventTimelineItemProxy(item: .mockOtherMessageLike(sender: agent, originalJSON: fallback), uniqueID: .init("1"))
        #expect(factory.buildTimelineItem(for: fallbackItem, isDM: false) == nil)
    }
    
    // AGENT-PLATFORM (S4): opening a thread on a message leaves the SDK an empty summary for it.
    @Test
    func aThreadWithNoRepliesHasNoSummary() throws {
        for latestEvent in [EmbeddedEventDetails.unavailable, .pending] {
            let item = try Self.textItem(threadSummary: Self.threadSummary(numberOfReplies: 0, latestEvent: latestEvent))
            #expect(item.properties.threadSummary == nil)
        }
    }
    
    @Test
    func aThreadWithRepliesSummarisesItsLatestReply() throws {
        let reply = EventTimelineItem.mockMessage.content
        let latestEvent = EmbeddedEventDetails.ready(content: reply, sender: Self.peer, senderProfile: .pending,
                                                     timestamp: Self.at(5), eventOrTransactionId: .eventId(eventId: "$reply"))
        let item = try Self.textItem(threadSummary: Self.threadSummary(numberOfReplies: 2, latestEvent: latestEvent))
        
        guard case .loaded(let senderID, _, _, let numberOfReplies) = item.properties.threadSummary else {
            Issue.record("Expected a loaded summary, got \(String(describing: item.properties.threadSummary))")
            return
        }
        #expect(senderID == Self.peer)
        #expect(numberOfReplies == 2)
    }
    
    /// A thread with replies keeps its placeholder until the latest reply arrives.
    @Test
    func aThreadWithRepliesNotYetLoadedShowsThePlaceholder() throws {
        let item = try Self.textItem(threadSummary: Self.threadSummary(numberOfReplies: 1, latestEvent: .unavailable))
        #expect(item.properties.threadSummary == .notLoaded)
    }
    
    private static func threadSummary(numberOfReplies: UInt64, latestEvent: EmbeddedEventDetails) -> ThreadSummarySDKMock {
        let summary = ThreadSummarySDKMock()
        summary.numRepliesReturnValue = numberOfReplies
        summary.latestEventReturnValue = latestEvent
        return summary
    }
    
    private static func textItem(threadSummary: ThreadSummary) throws -> TextRoomTimelineItem {
        let factory = RoomTimelineItemFactory(userID: me,
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: me))
        let body = "Interactive post"
        let content = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: .text(content: .init(body: body, formatted: nil)),
                                                                                               body: body,
                                                                                               isEdited: false,
                                                                                               mentions: nil)),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: threadSummary))
        let proxy = EventTimelineItemProxy(item: .init(configuration: .init(sender: me, isOwn: true, content: content)), uniqueID: .init("0"))
        return try #require(factory.buildTimelineItem(for: proxy, isDM: true) as? TextRoomTimelineItem, "Incorrect item type")
    }
}

// AGENT-PLATFORM: what stands in for a message — reply quotes, thread summaries, the pinned banner.
extension TimelineItemFactoryTests {
    /// A quoted notice reads as one only from an agent, as the row does.
    @Test
    func aQuotedNoticeReadsAsANoticeOnlyFromAnAgent() throws {
        let factory = RoomTimelineItemFactory(userID: "@alice:spiral.md",
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: "@alice:spiral.md"))
        let data = #"{"com.spiral.notice":{"kind":"phrase_changed","device_name":"iPhone"}}"#
        let notice = try #require(SpiralNotice(msgtype: SpiralNotice.msgtype, data: data))
        let quoted = MessageType.other(msgtype: SpiralNotice.msgtype, body: "fallback", data: data)
        
        guard case .text(let fromAgent) = factory.buildMessageTimelineItemContent(messageType: quoted, senderID: "@assistant-bob:spiral.md", senderDisplayName: nil),
              case .text(let fromPerson) = factory.buildMessageTimelineItemContent(messageType: quoted, senderID: "@mallory:spiral.md", senderDisplayName: nil) else {
            Issue.record("a quoted notice stopped being text")
            return
        }
        #expect(fromAgent.body == notice.plainText)
        #expect(fromPerson.body == "fallback")
    }
    
    /// The quote and the thread stand-in title a template's post as its card does, in the reader's language.
    @Test
    func aQuotedTemplatePostReadsInTheReadersLanguage() throws {
        let suite = "TimelineItemFactoryTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let index = """
        {"runtime":"1","sections":[],"items":[{"id":"tug-of-war","title":"Перетягування каната","titles":{"en":"Tug of war"},
         "description":"","aspect":"1:1","source":"tug-of-war/app.jsx","manifest":"tug-of-war/manifest.json"}]}
        """
        let titles = SpiralAppTemplateTitles(defaults: defaults)
        try titles.store(titlesJSON: spiralCatalogParse(indexJson: index, languages: []).titlesJson())
        let factory = RoomTimelineItemFactory(userID: "@alice:spiral.md",
                                              attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                              stateEventStringBuilder: RoomStateEventStringBuilder(userID: "@alice:spiral.md"),
                                              templateTitles: titles)
        let post = MessageType.interactivePost(content: .init(body: "", appId: "tpl-tug-of-war", runtime: "1", title: "Перетягування каната",
                                                              aspect: "1:1", stateChannel: "matrix", sha256: String(repeating: "a", count: 64),
                                                              url: "mxc://spiral.md/abc", fileJson: nil))
        let readerTitle = try #require(titles.title(forAppID: "tpl-tug-of-war"))
        
        #expect(factory.buildEventContent(messageType: post, senderID: "@bob:spiral.md", senderDisplayName: nil) == .interactivePost(title: readerTitle))
        guard case .text(let pinned) = factory.buildMessageTimelineItemContent(messageType: post, senderID: "@bob:spiral.md", senderDisplayName: nil) else {
            Issue.record("a quoted post stopped being text")
            return
        }
        #expect(pinned.body == readerTitle)
        #expect(readerTitle == "Tug of war", "the test simulator reads English")
    }
}

// AGENT-PLATFORM (1.0.4, AD66): a notice card, a call summary card and the «generating» row come only from THIS
// server's agents. `@agent-x:other.org` is anybody's name on another server, and gets the plain text it carries.
extension TimelineItemFactoryTests {
    private static let ownUserID = "@alice:spiral.md"
    private static let localAgent = "@agent-x:spiral.md"
    private static let foreignAgent = "@agent-x:other.org"
    private static let person = "@mallory:spiral.md"
    
    private static func noticeFactory() -> RoomTimelineItemFactory {
        RoomTimelineItemFactory(userID: ownUserID,
                                attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                stateEventStringBuilder: RoomStateEventStringBuilder(userID: ownUserID))
    }
    
    private static func build(_ item: EventTimelineItem) -> RoomTimelineItemProtocol? {
        noticeFactory().buildTimelineItem(for: EventTimelineItemProxy(item: item, uniqueID: .init("0")), isDM: true)
    }
    
    @Test
    func aNoticeIsACardFromThisServersAgent() {
        #expect(Self.build(.mockSpiralNotice(sender: Self.localAgent)) is SpiralNoticeRoomTimelineItem)
    }
    
    @Test
    func aNoticeFromAnotherServersAgentIsItsPlainBody() throws {
        let item = try #require(Self.build(.mockSpiralNotice(sender: Self.foreignAgent)) as? TextRoomTimelineItem)
        #expect(item.content.body == "fallback")
    }
    
    @Test
    func aNoticeFromAPersonIsItsPlainBody() throws {
        let item = try #require(Self.build(.mockSpiralNotice(sender: Self.person)) as? TextRoomTimelineItem)
        #expect(item.content.body == "fallback")
    }
    
    private static let summaryFacts = #"{"kind":"call_summary","title":"Call summary","summary":"We agreed.","decisions":[],"action_items":[]}"#
    
    @Test
    func aCallSummaryIsACardFromThisServersAgent() {
        #expect(Self.build(.mockCallSummary(sender: Self.localAgent, facts: Self.summaryFacts)) is CallSummaryRoomTimelineItem)
    }
    
    @Test
    func aCallSummaryFromAnotherServersAgentIsItsPlainBody() throws {
        let item = try #require(Self.build(.mockCallSummary(sender: Self.foreignAgent, facts: Self.summaryFacts)) as? TextRoomTimelineItem)
        #expect(item.content.body == "The whole summary")
    }
    
    @Test
    func aCallSummaryFromAPersonIsItsPlainBody() throws {
        let item = try #require(Self.build(.mockCallSummary(sender: Self.person, facts: Self.summaryFacts)) as? TextRoomTimelineItem)
        #expect(item.content.body == "The whole summary")
    }
    
    @Test
    func theGeneratingRowComesFromThisServersAgent() throws {
        let item = try #require(Self.build(Self.generating(sender: Self.localAgent)) as? InteractiveGeneratingRoomTimelineItem)
        #expect(item.body == "Making a draft v1…")
    }
    
    @Test
    func generatingFromAnotherServersAgentIsAPlainNotice() throws {
        let item = try #require(Self.build(Self.generating(sender: Self.foreignAgent)) as? TextRoomTimelineItem)
        #expect(item.content.body == "Making a draft v1…")
    }
    
    @Test
    func generatingFromAPersonIsAPlainNotice() throws {
        let item = try #require(Self.build(Self.generating(sender: Self.person)) as? TextRoomTimelineItem)
        #expect(item.content.body == "Making a draft v1…")
    }
    
    /// The reply quotation follows the row: only this server's agent's notice reads as one.
    @Test
    func aQuotedNoticeReadsAsANoticeOnlyFromThisServersAgent() throws {
        let data = #"{"com.spiral.notice":{"kind":"phrase_changed","device_name":"iPhone"}}"#
        let notice = try #require(SpiralNotice(msgtype: SpiralNotice.msgtype, data: data))
        let quoted = MessageType.other(msgtype: SpiralNotice.msgtype, body: "fallback", data: data)
        let factory = Self.noticeFactory()
        
        let bodies = [Self.localAgent, Self.foreignAgent, Self.person].map { senderID -> String? in
            guard case .text(let content) = factory.buildMessageTimelineItemContent(messageType: quoted, senderID: senderID, senderDisplayName: nil) else {
                return nil
            }
            return content.body
        }
        #expect(bodies == [notice.plainText, "fallback", "fallback"])
    }
    
    /// The agent's «generating» marker as the SDK fork hands it over: `.other(msgtype, body, data)`.
    private static func generating(sender: String, body: String = "Making a draft v1…") -> EventTimelineItem {
        let messageType = MessageType.other(msgtype: InteractiveGeneratingRoomTimelineItem.msgtype, body: body, data: "{}")
        let content = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: messageType,
                                                                                               body: body,
                                                                                               isEdited: false,
                                                                                               mentions: nil)),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        return .init(configuration: .init(sender: sender, content: content))
    }
}
