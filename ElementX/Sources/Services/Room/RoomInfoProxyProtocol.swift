//
// Copyright 2025 Element Creations Ltd.
// Copyright 2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRustSDK

nonisolated protocol BaseRoomInfoProxyProtocol: Sendable {
    var id: String { get }
    var displayName: String? { get }
    var topic: String? { get }
    var canonicalAlias: String? { get }
    var avatarURL: URL? { get }
    var activeMembersCount: Int { get }
    var joinedMembersCount: Int { get }
    var isDirect: Bool { get }
    var isSpace: Bool { get }
    
    var successor: SuccessorRoom? { get }
    var heroes: [RoomHero] { get }
}

// sourcery: AutoMockable
nonisolated protocol RoomInfoProxyProtocol: BaseRoomInfoProxyProtocol {
    var id: String { get }
    // periphery:ignore - might be useful to have
    var creators: [String] { get }
    var displayName: String? { get }
    /// AGENT-PLATFORM (1.0.5): the ``displayName`` to begin editing from; nil for an emptied chat, shown by the app's own words.
    var editableName: String? { get }
    // periphery:ignore - might be useful to have
    var rawName: String? { get }
    var topic: String? { get }
    /// The room's avatar URL. Use this for editing and favour ``avatar`` for display.
    var avatarURL: URL? { get }
    
    var isEncrypted: Bool { get }
    /// AGENT-PLATFORM (1.0.5, posts in clear): the room's encryption with «not known yet» kept.
    var encryptionState: EncryptionState { get }
    var isKnownUnencrypted: Bool { get }
    var isDirect: Bool { get }
    var isDM: Bool { get }
    var isSpace: Bool { get }
    var isFavourite: Bool { get }
    
    var canonicalAlias: String? { get }
    var alternativeAliases: [String] { get }
    var membership: Membership { get }
    // periphery:ignore - might be useful to have
    var inviter: RoomMemberProxyProtocol? { get }
    
    var activeMembersCount: Int { get }
    // periphery:ignore - might be useful to have
    var invitedMembersCount: Int { get }
    var joinedMembersCount: Int { get }
    // AGENT-PLATFORM (Brief 0063): service-member hints (agents) from the SDK fork.
    /// Joined/invited members flagged as service accounts in the room's member hints.
    var activeServiceMembersCount: Int { get }
    /// MXIDs the room's member hints (`io.element.functional_members`) declare as service accounts (agents).
    var serviceMembers: Set<String> { get }
    // periphery:ignore - might be useful to have
    var highlightCount: Int { get }
    // periphery:ignore - might be useful to have
    var notificationCount: Int { get }
    // periphery:ignore - might be useful to have
    var cachedUserDefinedNotificationMode: RoomNotificationMode? { get }
    var hasRoomCall: Bool { get }
    var activeRoomCallIntent: CallIntent? { get }
    var activeRoomCallParticipants: [String] { get }
    // periphery:ignore - might be useful to have
    var isMarkedUnread: Bool { get }
    // periphery:ignore - might be useful to have
    var unreadMessagesCount: UInt { get }
    // periphery:ignore - might be useful to have
    var unreadNotificationsCount: UInt { get }
    // periphery:ignore - might be useful to have
    var unreadMentionsCount: UInt { get }
    var pinnedEventIDs: Set<String> { get }
    var joinRule: JoinRule? { get }
    var historyVisibility: RoomHistoryVisibility { get }
    
    var powerLevels: RoomPowerLevelsProxyProtocol? { get }
}

extension BaseRoomInfoProxyProtocol {
    /// The room's avatar info for use in a ``RoomAvatarImage``.
    var avatar: RoomAvatar {
        guard successor == nil else {
            return .tombstoned
        }
        
        return .make(id: id, name: displayName, avatarURL: avatarURL, isDirect: isDirect, isSpace: isSpace, heroes: heroes.map(UserProfile.init))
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

extension RoomInfoProxyProtocol {
    /// AGENT-PLATFORM (1.0.5, SDK spiral.10): whether a tap on the room's call joins it: another person is in it. With
    /// only one's own other device or an assistant left a tap rings the room (`spiralCallStartRings`, the start's own
    /// rule), so the screens offer the ordinary call buttons.
    nonisolated func hasCallToJoin(ownUserID: String) -> Bool {
        !spiralCallStartRings(isAnswer: false, participantUserIds: activeRoomCallParticipants, ownUserId: ownUserID)
    }
    
    /// A room might be non public but also not private given the fact that the join rule might be missing or unsupported.
    var isPrivate: Bool? {
        guard let joinRule else {
            return nil
        }
        
        return switch joinRule {
        case .invite, .knock, .restricted, .knockRestricted:
            true
        case .public:
            false
        case .custom: // We don't know how to handle this
            nil
        }
    }
    
    /// Checks if the other person left the room in a direct chat
    var isUserAloneInDirectRoom: Bool {
        isDirect && activeMembersCount == 1
    }
    
    /// The room's name, falling back to its identifier when it doesn't have one.
    var displayNameOrID: String {
        displayName ?? id
    }
    
    /// Find the first alias that matches the given homeserver
    /// - Parameters:
    ///   - serverName: the homserver in question
    ///   - useFallback: whether to return any alias if none match
    func firstAliasMatching(serverName: String?, useFallback: Bool) -> String? {
        guard let serverName else { return nil }
        
        // Check if the canonical alias matches the homeserver
        if let canonicalAlias,
           canonicalAlias.contains(serverName) {
            return canonicalAlias
        }
        
        // Otherwise check the alternative aliases and return the first one that matches
        if let matchingAlternativeAlias = alternativeAliases.first(where: { $0.contains(serverName) }) {
            return matchingAlternativeAlias
        }
        
        guard useFallback else {
            return nil
        }
        
        // Or just return the canonical alias if any
        if let canonicalAlias {
            return canonicalAlias
        }
        
        // And finally return whatever the first alternative alias is
        return alternativeAliases.first
    }
    
    /// If present, the state of history sharing in this room.
    var historySharingState: RoomHistorySharingState? {
        guard isEncrypted else {
            return nil
        }
        return switch historyVisibility {
        case .joined, .invited:
            .hidden
        case .shared:
            .shared
        case .worldReadable:
            .worldReadable
        case .custom:
            nil
        }
    }
}
