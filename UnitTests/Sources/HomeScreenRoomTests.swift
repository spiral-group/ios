//
// Copyright 2025 Element Creations Ltd.
// Copyright 2024-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
struct HomeScreenRoomTests {
    var roomSummary: RoomSummary!
    
    mutating func setupRoomSummary(isMarkedUnread: Bool,
                                   unreadMessagesCount: UInt,
                                   unreadMentionsCount: UInt,
                                   unreadNotificationsCount: UInt,
                                   notificationMode: RoomNotificationModeProxy,
                                   hasOngoingCall: Bool,
                                   activeCallIntent: CallIntent? = nil,
                                   lastCall: RoomListCallLine? = nil) { // AGENT-PLATFORM (1.0.5)
        roomSummary = RoomSummary(room: RoomSDKMock(),
                                  id: "Test room",
                                  joinRequestType: nil,
                                  isJoined: true,
                                  name: "Test room",
                                  isDirect: false,
                                  isSpace: false,
                                  avatarURL: nil,
                                  heroes: [],
                                  activeMembersCount: 0,
                                  lastMessage: nil,
                                  lastMessageDate: nil,
                                  lastMessageState: nil,
                                  lastCall: lastCall,
                                  unreadMessagesCount: unreadMessagesCount,
                                  unreadMentionsCount: unreadMentionsCount,
                                  unreadNotificationsCount: unreadNotificationsCount,
                                  notificationMode: notificationMode,
                                  canonicalAlias: nil,
                                  alternativeAliases: [],
                                  hasOngoingCall: hasOngoingCall,
                                  activeCallIntent: activeCallIntent,
                                  isMarkedUnread: isMarkedUnread,
                                  isFavourite: false,
                                  isTombstoned: false)
    }
    
    // AGENT-PLATFORM (1.0.5, operator «Лише на початку»): the live call shows once, at the start of its line.
    @Test
    mutating func aLiveCallLineHasNoTrailingCallBadge() {
        setupRoomSummary(isMarkedUnread: false, unreadMessagesCount: 0, unreadMentionsCount: 0, unreadNotificationsCount: 0,
                         notificationMode: .allMessages, hasOngoingCall: true, activeCallIntent: .audio,
                         lastCall: RoomListCallLine(words: L10n.commonCallInProgress, symbol: "phone.fill", tone: .success, isRunning: true))
        #expect(HomeScreenRoom(summary: roomSummary).badges.callBadgeType == .none)
    }

    /// A tombstoned room and a failed send say so instead of the call.
    @Test
    func theCallLineGivesWayToATombstoneAndAFailedSend() {
        let line = RoomListCallLine(words: UntranslatedL10n.screenNativeCallTileMissed, symbol: "phone.arrow.down.left", tone: .critical, isRunning: false)
        var room = HomeScreenRoom(summary: Self.summary(lastCall: line, isTombstoned: false, lastMessageState: nil))
        #expect(room.displayedLastCall == line)
        room = HomeScreenRoom(summary: Self.summary(lastCall: line, isTombstoned: true, lastMessageState: nil))
        #expect(room.displayedLastCall == nil)
        room = HomeScreenRoom(summary: Self.summary(lastCall: line, isTombstoned: false, lastMessageState: .failed))
        #expect(room.displayedLastCall == nil)
    }

    private static func summary(lastCall: RoomListCallLine, isTombstoned: Bool, lastMessageState: RoomSummary.LastMessageState?) -> RoomSummary {
        RoomSummary(room: RoomSDKMock(), id: "Test room", joinRequestType: nil, isJoined: true, name: "Test room", isDirect: true,
                    isSpace: false, avatarURL: nil, heroes: [], activeMembersCount: 0, lastMessage: nil, lastMessageDate: nil,
                    lastMessageState: lastMessageState, lastCall: lastCall, unreadMessagesCount: 0, unreadMentionsCount: 0,
                    unreadNotificationsCount: 0, notificationMode: .allMessages, canonicalAlias: nil, alternativeAliases: [],
                    hasOngoingCall: false, activeCallIntent: nil, isMarkedUnread: false, isFavourite: false, isTombstoned: isTombstoned)
    }

    /// A call still running under a newer line (a message after the ring, or how an earlier call ended) keeps its badge.
    @Test
    mutating func aRunningCallUnderAnotherLineKeepsItsBadge() {
        setupRoomSummary(isMarkedUnread: false, unreadMessagesCount: 0, unreadMentionsCount: 0, unreadNotificationsCount: 0,
                         notificationMode: .allMessages, hasOngoingCall: true, activeCallIntent: .audio)
        #expect(HomeScreenRoom(summary: roomSummary).badges.callBadgeType == .voice)

        setupRoomSummary(isMarkedUnread: false, unreadMessagesCount: 0, unreadMentionsCount: 0, unreadNotificationsCount: 0,
                         notificationMode: .allMessages, hasOngoingCall: true, activeCallIntent: .video,
                         lastCall: RoomListCallLine(words: UntranslatedL10n.screenNativeCallTileMissed, symbol: "phone.arrow.down.left", tone: .critical, isRunning: false))
        #expect(HomeScreenRoom(summary: roomSummary).badges.callBadgeType == .video)
    }

    @Test
    mutating func noBadge() {
        setupRoomSummary(isMarkedUnread: false,
                         unreadMessagesCount: 0,
                         unreadMentionsCount: 0,
                         unreadNotificationsCount: 0,
                         notificationMode: .allMessages,
                         hasOngoingCall: false)
        
        let room = HomeScreenRoom(summary: roomSummary)
        
        #expect(!room.isHighlighted)
        #expect(!room.badges.isDotShown)
        #expect(room.badges.notificationCount == 0)
        #expect(room.badges.callBadgeType == .none)
        #expect(!room.badges.isMuteShown)
        #expect(!room.badges.isMentionShown)
    }
    
    @Test
    mutating func allBadgesExceptMute() {
        setupRoomSummary(isMarkedUnread: true,
                         unreadMessagesCount: 5,
                         unreadMentionsCount: 5,
                         unreadNotificationsCount: 5,
                         notificationMode: .allMessages,
                         hasOngoingCall: true)
        
        let room = HomeScreenRoom(summary: roomSummary)
        
        #expect(room.isHighlighted)
        #expect(room.badges.isDotShown)
        #expect(room.badges.notificationCount == 5)
        #expect(room.badges.callBadgeType == .video)
        #expect(!room.badges.isMuteShown)
        #expect(room.badges.isMentionShown)
    }
    
    @Test
    mutating func voiceCallBadge() {
        setupRoomSummary(isMarkedUnread: true,
                         unreadMessagesCount: 0,
                         unreadMentionsCount: 0,
                         unreadNotificationsCount: 0,
                         notificationMode: .allMessages,
                         hasOngoingCall: true,
                         activeCallIntent: .audio)
        
        let room = HomeScreenRoom(summary: roomSummary)
        
        #expect(room.badges.callBadgeType == .voice)
    }
    
    @Test
    mutating func unhighlightedDot() {
        setupRoomSummary(isMarkedUnread: false,
                         unreadMessagesCount: 5,
                         unreadMentionsCount: 0,
                         unreadNotificationsCount: 0,
                         notificationMode: .allMessages,
                         hasOngoingCall: false)
        
        let room = HomeScreenRoom(summary: roomSummary)
        
        #expect(!room.isHighlighted)
        #expect(room.badges.isDotShown)
        #expect(room.badges.notificationCount == 0)
        #expect(room.badges.callBadgeType == .none)
        #expect(!room.badges.isMuteShown)
        #expect(!room.badges.isMentionShown)
    }
    
    @Test
    mutating func highlightedDot() {
        setupRoomSummary(isMarkedUnread: false,
                         unreadMessagesCount: 0,
                         unreadMentionsCount: 0,
                         unreadNotificationsCount: 5,
                         notificationMode: .allMessages,
                         hasOngoingCall: false)
        
        let room = HomeScreenRoom(summary: roomSummary)
        
        #expect(room.isHighlighted)
        #expect(room.badges.isDotShown)
        #expect(room.badges.notificationCount == 5)
        #expect(room.badges.callBadgeType == .none)
        #expect(!room.badges.isMuteShown)
        #expect(!room.badges.isMentionShown)
    }
    
    @Test
    mutating func highlightedMentionAndDot() {
        setupRoomSummary(isMarkedUnread: false,
                         unreadMessagesCount: 0,
                         unreadMentionsCount: 5,
                         unreadNotificationsCount: 0,
                         notificationMode: .allMessages,
                         hasOngoingCall: false)
        
        let room = HomeScreenRoom(summary: roomSummary)
        
        #expect(room.isHighlighted)
        #expect(room.badges.isDotShown)
        #expect(room.badges.notificationCount == 0)
        #expect(room.badges.callBadgeType == .none)
        #expect(!room.badges.isMuteShown)
        #expect(room.badges.isMentionShown)
    }
    
    @Test
    mutating func unhighlightedCall() {
        setupRoomSummary(isMarkedUnread: false,
                         unreadMessagesCount: 0,
                         unreadMentionsCount: 0,
                         unreadNotificationsCount: 0,
                         notificationMode: .allMessages,
                         hasOngoingCall: true)
        
        let room = HomeScreenRoom(summary: roomSummary)
        
        #expect(!room.isHighlighted)
        #expect(!room.badges.isDotShown)
        #expect(room.badges.callBadgeType == .video)
        #expect(!room.badges.isMuteShown)
        #expect(!room.badges.isMentionShown)
    }
    
    @Test
    mutating func mentionAndKeywordsUnhighlightedDot() {
        setupRoomSummary(isMarkedUnread: false,
                         unreadMessagesCount: 10,
                         unreadMentionsCount: 0,
                         unreadNotificationsCount: 0,
                         notificationMode: .mentionsAndKeywordsOnly,
                         hasOngoingCall: false)
        
        let room = HomeScreenRoom(summary: roomSummary)
        
        #expect(!room.isHighlighted)
        #expect(room.badges.isDotShown)
        #expect(room.badges.callBadgeType == .none)
        #expect(!room.badges.isMuteShown)
        #expect(!room.badges.isMentionShown)
    }
    
    @Test
    mutating func mentionAndKeywordsUnhighlightedDotHiddenWhenNotShowingAllActivity() {
        setupRoomSummary(isMarkedUnread: false,
                         unreadMessagesCount: 10,
                         unreadMentionsCount: 0,
                         unreadNotificationsCount: 0,
                         notificationMode: .mentionsAndKeywordsOnly,
                         hasOngoingCall: false)
        
        let room = HomeScreenRoom(summary: roomSummary, showAllActivity: false)
        
        #expect(!room.isHighlighted)
        #expect(!room.badges.isDotShown)
        #expect(room.badges.callBadgeType == .none)
        #expect(!room.badges.isMuteShown)
        #expect(!room.badges.isMentionShown)
    }
    
    // MARK: - Mark unread
    
    @Test
    mutating func markedUnreadDot() {
        setupRoomSummary(isMarkedUnread: true,
                         unreadMessagesCount: 0,
                         unreadMentionsCount: 0,
                         unreadNotificationsCount: 0,
                         notificationMode: .allMessages,
                         hasOngoingCall: false)
        
        let room = HomeScreenRoom(summary: roomSummary)
        
        #expect(room.isHighlighted)
        #expect(room.badges.isDotShown)
        #expect(room.badges.notificationCount == 0)
        #expect(room.badges.callBadgeType == .none)
        #expect(!room.badges.isMuteShown)
        #expect(!room.badges.isMentionShown)
    }
    
    @Test
    mutating func markedUnreadDotAndMention() {
        setupRoomSummary(isMarkedUnread: true,
                         unreadMessagesCount: 0,
                         unreadMentionsCount: 5,
                         unreadNotificationsCount: 0,
                         notificationMode: .allMessages,
                         hasOngoingCall: false)
        
        let room = HomeScreenRoom(summary: roomSummary)
        
        #expect(room.isHighlighted)
        #expect(room.badges.isDotShown)
        #expect(room.badges.notificationCount == 0)
        #expect(room.badges.callBadgeType == .none)
        #expect(!room.badges.isMuteShown)
        #expect(room.badges.isMentionShown)
    }
    
    @Test
    mutating func markedUnreadMuteDotAndCall() {
        setupRoomSummary(isMarkedUnread: true,
                         unreadMessagesCount: 5,
                         unreadMentionsCount: 5,
                         unreadNotificationsCount: 5,
                         notificationMode: .mute,
                         hasOngoingCall: true)
        
        let room = HomeScreenRoom(summary: roomSummary)
        
        #expect(room.isHighlighted)
        #expect(room.badges.isDotShown)
        #expect(room.badges.notificationCount == 5)
        #expect(room.badges.callBadgeType == .video)
        #expect(room.badges.isMuteShown)
        #expect(!room.badges.isMentionShown)
    }
}
