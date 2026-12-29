//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRustSDK

/// A quick summary of a Room, useful to describe and give quick informations for the room list
nonisolated struct RoomSummary {
    enum JoinRequestType {
        case invite(inviter: RoomMemberProxyProtocol?)
        case knock
        
        var isInvite: Bool {
            switch self {
            case .invite: true
            default: false
            }
        }
    }
    
    enum LastMessageState { case sending, failed }
    
    let room: Room
    
    let id: String
    
    let joinRequestType: JoinRequestType?
    let isJoined: Bool
    
    let name: String
    /// AGENT-PLATFORM (1.0.5): the ``name`` of a chat nobody else is in any more; nil for any other.
    var emptyTitle: String?
    let isDirect: Bool
    let isSpace: Bool
    let avatarURL: URL?
    
    let heroes: [UserProfile]
    let activeMembersCount: UInt
    /// AGENT-PLATFORM (1.0.4, lane AZ): the joined and invited members the room's member hint names (its agents),
    /// which the heroes already leave out; `roomListDescription`'s «others» leave them out too.
    var activeServiceMembersCount: UInt = 0
    /// AGENT-PLATFORM (1.0.5): whether the person may invite here, as Rust's power levels answer; false when
    /// the room's power levels aren't known.
    var canOwnUserInvite = false
    
    let lastMessage: AttributedString?
    let lastMessageDate: Date?
    let lastMessageState: LastMessageState?
    /// AGENT-PLATFORM (1.0.5): when the latest event is a call and Rust knows how it went, the line the row draws.
    var lastCall: RoomListCallLine?
    let unreadMessagesCount: UInt
    let unreadMentionsCount: UInt
    let unreadNotificationsCount: UInt
    let notificationMode: RoomNotificationModeProxy?
    let canonicalAlias: String?
    let alternativeAliases: Set<String>
    
    let hasOngoingCall: Bool
    let activeCallIntent: CallIntent?
    
    let isMarkedUnread: Bool
    let isFavourite: Bool
    let isTombstoned: Bool
    
    var hasUnreadMessages: Bool {
        unreadMessagesCount > 0
    }
    
    var hasUnreadMentions: Bool {
        unreadMentionsCount > 0
    }
    
    var hasUnreadNotifications: Bool {
        unreadNotificationsCount > 0
    }
    
    var isMuted: Bool {
        notificationMode == .mute
    }
    
    /// Whether this room shows the room-list dot.
    ///
    /// AGENT-PLATFORM: computed from the SDK's client-side unread counters
    /// (decrypted, and deliberately blind to the event types we hide), like
    /// ``countsTowardsBadge(seenInvites:)``, never from the homeserver's push
    /// count, which in an encrypted room counts every event — call notices,
    /// agent control flips, reactions.
    func needsAttention(showAllActivity: Bool,
                        seenInvites: Set<String>) -> Bool {
        let isUnseenInvite = joinRequestType?.isInvite == true && !seenInvites.contains(id)
        
        return if showAllActivity {
            hasUnreadMessages || hasUnreadMentions || hasUnreadNotifications || isMarkedUnread || isUnseenInvite
        } else {
            (!isMuted && (hasUnreadNotifications || hasUnreadMentions)) || isMarkedUnread || isUnseenInvite
        }
    }
    
    // AGENT-PLATFORM: badge (decision 256).
    /// Whether this room counts on the Chats-tab and app-icon badges: what matters, whatever
    /// "show all activity" says — unread notifications or mentions in a room that isn't muted
    /// (a mentions-only room counts its mentions; a muted one counts nothing), a room marked
    /// unread, or an unseen invite. Plain unread messages that notify nobody don't count.
    func countsTowardsBadge(seenInvites: Set<String>) -> Bool {
        needsAttention(showAllActivity: false, seenInvites: seenInvites)
    }
}

nonisolated extension RoomSummary: CustomStringConvertible {
    var description: String {
        """
        RoomSummary: - id: \(id) \
        - isDirect: \(isDirect) \
        - unreadMessagesCount: \(unreadMessagesCount) \
        - unreadMentionsCount: \(unreadMentionsCount) \
        - unreadNotificationsCount: \(unreadNotificationsCount) \
        - notificationMode: \(notificationMode?.rawValue ?? "nil")
        """
    }
    
    /// Used where summaries are shown in a list e.g. message forwarding,
    /// global search, share destination list etc.
    var roomListDescription: String {
        if isDirect {
            return canonicalAlias ?? ""
        }
        
        if let alias = canonicalAlias {
            return alias
        }
        
        guard !heroes.isEmpty else {
            return ""
        }
        
        var heroComponents = heroes.compactMap(\.displayName)
        
        // AGENT-PLATFORM (1.0.4, lane AZ, operator's Q5): the room's agents aren't «others».
        let othersCount = SpiralRoomPeople.othersCount(activeMembersCount: Int(activeMembersCount),
                                                       activeServiceMembersCount: Int(activeServiceMembersCount),
                                                       heroesCount: heroes.count)
        if othersCount > 0 {
            heroComponents.append(L10n.commonManyMembers(othersCount))
        }
        
        return heroComponents.formatted(.list(type: .and))
    }
}

nonisolated extension RoomSummary {
    /// An empty summary used when the room info is momentarily unavailable (e.g. while the client tears
    /// down on logout). Keeps the diff indices aligned with the SDK instead of crashing.
    nonisolated static func placeholder(room: Room) -> RoomSummary {
        RoomSummary(room: room,
                    id: room.id(),
                    joinRequestType: nil,
                    isJoined: false,
                    name: room.id(),
                    isDirect: false,
                    isSpace: false,
                    avatarURL: nil,
                    heroes: [],
                    activeMembersCount: 0,
                    lastMessage: nil,
                    lastMessageDate: nil,
                    lastMessageState: nil,
                    unreadMessagesCount: 0,
                    unreadMentionsCount: 0,
                    unreadNotificationsCount: 0,
                    notificationMode: nil,
                    canonicalAlias: nil,
                    alternativeAliases: [],
                    hasOngoingCall: false,
                    activeCallIntent: nil,
                    isMarkedUnread: false,
                    isFavourite: false,
                    isTombstoned: false)
    }
    
    init(room: Room, id: String, settingsMode: RoomNotificationModeProxy, hasUnreadMessages: Bool, hasUnreadMentions: Bool, hasUnreadNotifications: Bool) {
        self.room = room
        self.id = id
        let string = "\(settingsMode) - messages: \(hasUnreadMessages) - mentions: \(hasUnreadMentions) - notifications: \(hasUnreadNotifications)"
        name = string
        isDirect = true
        isSpace = false
        avatarURL = nil
        
        heroes = []
        activeMembersCount = 0
        
        lastMessage = AttributedString(string)
        lastMessageDate = .mock
        lastMessageState = nil
        unreadMessagesCount = hasUnreadMessages ? 1 : 0
        unreadMentionsCount = hasUnreadMentions ? 1 : 0
        unreadNotificationsCount = hasUnreadNotifications ? 1 : 0
        notificationMode = settingsMode
        canonicalAlias = nil
        alternativeAliases = []
        hasOngoingCall = false
        activeCallIntent = nil
        
        joinRequestType = nil
        isJoined = true
        isMarkedUnread = false
        isFavourite = false
        isTombstoned = false
    }
    
    /// This doesn't have to work properly for DM invites, the heroes are always empty
    var avatar: RoomAvatar {
        guard !isTombstoned else {
            return .tombstoned
        }
        
        return .make(id: id, name: name, avatarURL: avatarURL, isDirect: isDirect, isSpace: isSpace, heroes: heroes)
    }
    
    var statusEmoji: Character? {
        guard case let .heroes(heroes) = avatar else { return nil }
        return heroes.first?.status.displayed?.emoji
    }
    
    // AGENT-PLATFORM (Brief 0072, ADR-0083): the DM's other person, by the
    // same rule as `statusEmoji`.
    var dmUserID: String? {
        guard case let .heroes(heroes) = avatar, heroes.count == 1 else { return nil }
        return heroes[0].id
    }
}
