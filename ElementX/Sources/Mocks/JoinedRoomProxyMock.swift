//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDK

enum RoomProxyMockError: Error {
    case generic
}

@MainActor
struct JoinedRoomProxyMockConfiguration {
    var id = UUID().uuidString
    var name: String?
    /// AGENT-PLATFORM (1.0.5): whether everybody else has left, and the name is the app's own words for that.
    var isEmptied = false
    var topic: String?
    var avatarURL: URL?
    var isDirect = false
    var isSpace = false
    var isEncrypted = true
    var isEncryptionStateKnown = true
    var hasOngoingCall = true
    var activeRoomCallParticipants: [String] = []
    var canonicalAlias: String?
    var alternativeAliases: [String] = []
    var pinnedEventIDs: Set<String> = []
    var historyVisibility: RoomHistoryVisibility = .shared
    var unreadMessagesCount: UInt = 0
    
    var timelineStartReached = false
    
    var members: [RoomMemberProxyMock] = .allMembers
    var heroes: [RoomMemberProxyMock] = []
    var knockRequestsState: KnockRequestsState = .loaded([])
    var ownUserID = RoomMemberProxyMock.mockMe.userID
    var inviter: RoomMemberProxyProtocol?
    
    var shouldUseAutoUpdatingTimeline = false
    
    var joinRule: JoinRule? = .invite
    var membership: Membership = .joined
    
    var isVisibleInPublicDirectory = false
    var predecessor: PredecessorRoom?
    var successor: SuccessorRoom?
    
    var powerLevelsConfiguration = RoomPowerLevelsProxyMock.Configuration()
}

@MainActor
extension JoinedRoomProxyMock {
    convenience init(_ configuration: JoinedRoomProxyMockConfiguration) {
        self.init()
        
        id = configuration.id
        
        timeline = TimelineProxyMock(.init(isAutoUpdating: configuration.shouldUseAutoUpdatingTimeline,
                                           timelineStartReached: configuration.timelineStartReached))
        
        pinnedEventsTimelineReturnValue = .failure(.failedCreatingPinnedTimeline)
        
        ownUserID = configuration.ownUserID
        
        membersPublisher = CurrentValueSubject(configuration.members).asCurrentValuePublisher()
        knockRequestsStatePublisher = CurrentValueSubject(configuration.knockRequestsState).asCurrentValuePublisher()
        typingMembersPublisher = CurrentValueSubject([]).asCurrentValuePublisher()
        identityStatusChangesPublisher = CurrentValueSubject([]).asCurrentValuePublisher()
        effectiveRetentionMaxLifetimePublisher = CurrentValueSubject(nil).asCurrentValuePublisher()
        
        makeLiveLocationServiceReturnValue = RoomLiveLocationServiceMock(.init())
        
        updateMembersClosure = { .success(()) } // AGENT-PLATFORM (1.0.3 B14)
        setNameClosure = { _ in .success(()) }
        setTopicClosure = { _ in .success(()) }
        getMemberUserIDClosure = { [weak self] userID in
            guard let member = self?.membersPublisher.value.first(where: { $0.userID == userID }) else {
                return .failure(.sdkError(RoomProxyMockError.generic))
            }
            return .success(member)
        }
        // AGENT-PLATFORM (1.0.5): the fresh read answers from the same members unless a test says otherwise.
        getUpdatedMemberUserIDClosure = { [weak self] userID in
            guard let member = self?.membersPublisher.value.first(where: { $0.userID == userID }) else {
                return .failure(.sdkError(RoomProxyMockError.generic))
            }
            return .success(member)
        }
        
        ignoreDeviceTrustAndResendDevicesSendHandleReturnValue = .success(())
        withdrawVerificationAndResendUserIDsSendHandleReturnValue = .success(())
        // AGENT-PLATFORM (Brief 0066 § 5.87): a refused raw send's answers.
        ignoreDeviceTrustDevicesReturnValue = .success(())
        withdrawVerificationUserIDsReturnValue = .success(())
        // AGENT-PLATFORM (1.0.5): what the server would say, the room info's state as configured.
        resolveEncryptionStateReturnValue = !configuration.isEncryptionStateKnown ? .unknown : configuration.isEncrypted ? .encrypted : .notEncrypted
        // AGENT-PLATFORM (1.0.4, spiral.21): a read that fails, so a test that publishes from a thread says what the
        // server answers; «no post» by default would let a forgotten setup send.
        spiralPostLivePostThreadRootDraftEventIDReturnValue = .failure(.Unavailable(msg: "not set up"))
        // AGENT-PLATFORM (1.0.4, SDK spiral.29): no edit built, so a test that updates a post says what Rust answers.
        spiralPostEditContentPostFileJSONEventIDReturnValue = .failure(.ReadFailed)
        spiralPostEditCheckPostEventIDReturnValue = .failure(.ReadFailed)
        
        flagAsUnreadReturnValue = .success(())
        declineCallNotificationIDReturnValue = .success(())
        ringCallStateCallerIDRingTimestampRingEventIDReturnValue = .notSyncedYet // AGENT-PLATFORM (1.0.5, ring end)
        markAsReadReceiptTypeReturnValue = .success(())
        loadOrFetchEventDetailsForReturnValue = .failure(.eventNotFound)
        flagAsFavouriteReturnValue = .success(())
        
        applyPowerLevelChangesReturnValue = .success(())
        resetPowerLevelsReturnValue = .success(())
        updatePowerLevelsForUsersReturnValue = .success(())
        
        let powerLevelsProxyMock = RoomPowerLevelsProxyMock(configuration.powerLevelsConfiguration)
        
        powerLevelsProxyMock.canOwnUserSendStateEventClosure = { [weak self] _ in
            self?.membersPublisher.value.first { $0.userID == configuration.ownUserID }?.role ?? .user != .user
        }
        
        powerLevelsProxyMock.canOwnUserKickClosure = { [weak self] in
            self?.membersPublisher.value.first { $0.userID == configuration.ownUserID }?.role ?? .user != .user
        }
        
        powerLevelsProxyMock.canOwnUserBanClosure = { [weak self] in
            self?.membersPublisher.value.first { $0.userID == configuration.ownUserID }?.role ?? .user != .user
        }
        
        powerLevelsProxyMock.canOwnUserEditRolesAndPermissionsClosure = { [weak self] in
            self?.membersPublisher.value.first { $0.userID == configuration.ownUserID }?.role.isAdminOrHigher ?? false
        }
        
        inviteUserIDReturnValue = .success(())
        kickUserReasonReturnValue = .success(())
        banUserReasonReturnValue = .success(())
        unbanUserReturnValue = .success(())
        
        // AGENT-PLATFORM (Brief 0067): no Element Call widget driver to mock (ADR-0079).
        permalinkReturnValue = .success(.homeDirectory)
        eventPermalinkReturnValue = .success(.homeDirectory)
        loadDraftThreadRootEventIDReturnValue = .success(nil)
        clearDraftThreadRootEventIDReturnValue = .success(())
        sendTypingNotificationIsTypingReturnValue = .success(())
        isVisibleInRoomDirectoryReturnValue = .success(configuration.isVisibleInPublicDirectory)
        // AGENT-PLATFORM (Brief 0083 final pass): an interactive post's session reads its relations and listens for its
        // events as soon as it shows; unset, the generated mock stopped previews and AccessibilityTests on the first call.
        loadSpiralAppRelationsForReturnValue = .success([])
        redactLostSpiralWriteReasonReturnValue = .success(())
        subscribeToSpiralEventsTypesListenerReturnValue = .failure(.eventNotFound)
        
        predecessorRoom = configuration.predecessor
        
        let roomInfoProxyMock = RoomInfoProxyMock(configuration)
        roomInfoProxyMock.powerLevels = powerLevelsProxyMock
        
        infoPublisher = CurrentValueSubject(roomInfoProxyMock).asCurrentValuePublisher()
    }
}

@MainActor
extension RoomInfoProxyMock {
    convenience init(_ configuration: JoinedRoomProxyMockConfiguration) {
        self.init()
        
        id = configuration.id
        isEncrypted = configuration.isEncryptionStateKnown && configuration.isEncrypted
        isKnownUnencrypted = configuration.isEncryptionStateKnown && !configuration.isEncrypted
        // AGENT-PLATFORM (1.0.5)
        encryptionState = !configuration.isEncryptionStateKnown ? .unknown : configuration.isEncrypted ? .encrypted : .notEncrypted
        displayName = configuration.name
        editableName = configuration.isEmptied ? nil : configuration.name // AGENT-PLATFORM (1.0.5)
        topic = configuration.topic
        avatarURL = configuration.avatarURL
        isDirect = configuration.isDirect
        isSpace = configuration.isSpace
        successor = configuration.successor
        isFavourite = false
        canonicalAlias = configuration.canonicalAlias
        alternativeAliases = configuration.alternativeAliases
        membership = configuration.membership
        heroes = configuration.heroes.map(RoomHero.init)
        activeMembersCount = configuration.members.filter { $0.membership == .join || $0.membership == .invite }.count
        joinedMembersCount = configuration.members.filter { $0.membership == .join }.count
        invitedMembersCount = configuration.members.filter { $0.membership == .invite }.count
        isDM = isDirect && activeMembersCount <= 2
        // AGENT-PLATFORM (Brief 0063): service-member hints (agents), see RoomInfoProxyProtocol. AGENT-PLATFORM (1.0.4,
        // lane AZ): the members marked as service members, as the SDK counts them from the room's member hint.
        serviceMembers = Set(configuration.members.filter(\.isServiceMember).map(\.userID))
        activeServiceMembersCount = configuration.members.count { $0.isServiceMember && ($0.membership == .join || $0.membership == .invite) }
        hasRoomCall = configuration.hasOngoingCall
        // AGENT-PLATFORM (1.0.5): an ongoing call has somebody in it; with only oneself there it isn't one to join.
        activeRoomCallParticipants = configuration.hasOngoingCall && configuration.activeRoomCallParticipants.isEmpty
            ? ["@caller:matrix.org"]
            : configuration.activeRoomCallParticipants
        pinnedEventIDs = configuration.pinnedEventIDs
        joinRule = configuration.joinRule
        historyVisibility = configuration.historyVisibility
        unreadMessagesCount = configuration.unreadMessagesCount
        
        powerLevels = RoomPowerLevelsProxyMock(configuration.powerLevelsConfiguration)
    }
}

private extension RoomHero {
    init(from memberProxy: RoomMemberProxyMock) {
        self.init(userId: memberProxy.userID,
                  displayName: memberProxy.displayName,
                  avatarUrl: memberProxy.avatarURL?.absoluteString,
                  status: memberProxy.status.raw?.rustValue,
                  call: memberProxy.status.call?.rustValue)
    }
}

@MainActor
extension Array where Element == JoinedRoomProxyProtocol {
    static var mockRooms: [JoinedRoomProxyProtocol] {
        [
            JoinedRoomProxyMock(.init(id: "1", name: "Room Name", canonicalAlias: "#room-name:example.com")),
            JoinedRoomProxyMock(.init(id: "2", name: "Room Name", canonicalAlias: "#room-name:example.com")),
            JoinedRoomProxyMock(.init(id: "3", name: "Room Name", canonicalAlias: "#room-name:example.com"))
        ]
    }
}
