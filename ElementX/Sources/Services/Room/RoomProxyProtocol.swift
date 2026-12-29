//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Algorithms
import Combine
import Foundation
import MatrixRustSDK

enum RoomProxyError: Error {
    case sdkError(Error)
    
    case invalidURL
    case invalidMedia
    case eventNotFound
    case failedCreatingPinnedTimeline
    case timelineError(TimelineProxyError)
    case liveLocationSessionIsNotActive
    /// AGENT-PLATFORM (Brief 0066 § 5.87): a raw send that encryption refused
    /// because a verified user has unsigned devices or a changed identity —
    /// resolvable as a wedged send-queue item is.
    case verifiedUser(TimelineItemSendFailure.VerifiedUser)
    /// AGENT-PLATFORM (1.0.4, SDK spiral.25): a post's write may have reached the server (`RawSendError::MaybeSent`):
    /// not «not sent». It is answered as sent and sent again under the same transaction id.
    case spiralMaybeSent
    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): encryption refused a raw send until this session is verified
    /// (`RawSendError::CrossVerificationRequired`). Nothing to send anyway: the person verifies this session.
    case spiralCrossVerificationRequired
    /// AGENT-PLATFORM (1.0.5): an agent's invite stopped at its state-row grant (§ 5.88), before any invite was sent:
    /// told apart from a refused invite, after which an invite already standing may still be accepted.
    case spiralAgentGrantFailed(Error)
}

/// An enum that describes the relationship between the current user and the room, and contains a reference to the specific implementation of the `RoomProxy`.
/// AGENT-PLATFORM (1.0.4, SDK spiral.27): why `JoinedRoomProxyProtocol.spiralRawEvent` gave no event.
enum SpiralRawEventError: Error, Equatable {
    /// A definite answer: the server has no such event, or the ID is one the SDK refuses to parse.
    case notFound
    /// The read didn't get an answer (offline, a timeout, a server error): nothing is known about the event.
    case unavailable

    /// The SDK's error, typed where the SDK types it: the server's `M_NOT_FOUND` is `ClientError.MatrixApi`. An ID the
    /// SDK refuses has no typed error: `From<IdParseError> for ClientError` flattens it into `Generic`, its `Debug` (the
    /// variant's name, ruma's `IdParseError` for an event ID) as the details, matched whole.
    init(_ error: Error) {
        switch error as? ClientError {
        case .MatrixApi(kind: .notFound, _, _, _):
            self = .notFound
        case .Generic(_, let details?) where Self.idParseErrors.contains(details):
            self = .notFound
        default:
            self = .unavailable
        }
    }

    /// What ruma's `EventId` parse can refuse an ID with.
    private static let idParseErrors: Set<String> = ["Empty", "InvalidCharacters", "InvalidServerName", "MaximumLengthExceeded",
                                                     "MissingColon", "MissingLeadingSigil"]
}

enum RoomProxyType {
    case joined(JoinedRoomProxyProtocol)
    case invited(InvitedRoomProxyProtocol)
    case knocked(KnockedRoomProxyProtocol)
    case banned(BannedRoomProxyProtocol)
    case left
}

// sourcery: AutoMockable
protocol RoomProxyProtocol: Sendable {
    var id: String { get }
    var ownUserID: String { get }
}

// sourcery: AutoMockable
protocol InvitedRoomProxyProtocol: RoomProxyProtocol {
    var info: BaseRoomInfoProxyProtocol { get }
    var inviter: RoomMemberProxyProtocol? { get }
    func rejectInvitation() async -> Result<Void, RoomProxyError>
}

// sourcery: AutoMockable
protocol KnockedRoomProxyProtocol: RoomProxyProtocol {
    var info: BaseRoomInfoProxyProtocol { get }
    func cancelKnock() async -> Result<Void, RoomProxyError>
}

// sourcery: AutoMockable
protocol BannedRoomProxyProtocol: RoomProxyProtocol {
    var info: BaseRoomInfoProxyProtocol { get }
    func forgetRoom() async -> Result<Void, RoomProxyError>
}

enum KnockRequestsState {
    case loading
    case loaded([KnockRequestProxyProtocol])
}

// sourcery: AutoMockable
protocol JoinedRoomProxyProtocol: RoomProxyProtocol {
    var infoPublisher: CurrentValuePublisher<RoomInfoProxyProtocol, Never> { get }
    
    var membersPublisher: CurrentValuePublisher<[RoomMemberProxyProtocol], Never> { get }
    
    var typingMembersPublisher: CurrentValuePublisher<[String], Never> { get }
    
    var identityStatusChangesPublisher: CurrentValuePublisher<[IdentityStatusChange], Never> { get }
    
    var knockRequestsStatePublisher: CurrentValuePublisher<KnockRequestsState, Never> { get }
    
    var timeline: TimelineProxyProtocol { get }
    
    var predecessorRoom: PredecessorRoom? { get }
    
    func subscribeForUpdates() async
    
    func subscribeToRoomInfoUpdates()
    
    func timelineFocusedOnEvent(eventID: String, numberOfEvents: UInt16) async -> Result<TimelineProxyProtocol, RoomProxyError>
    
    func threadTimeline(eventID: String) async -> Result<TimelineProxyProtocol, RoomProxyError>
    
    func threadListService() -> RoomThreadListServiceProxyProtocol
    
    func loadOrFetchEventDetails(for eventID: String) async -> Result<TimelineEvent, RoomProxyError>
    
    // MARK: - AGENT-PLATFORM (Brief 0066, ADR-0007): Interactive Posts
    
    /// Every `m.reference` child of `eventID`, as raw decrypted event JSON.
    ///
    /// The authoritative read for a post's state. May return a PARTIAL set
    /// without saying so — see `DESIGNS/spiral-app-runtime.md` §3.15 — so the
    /// caller checks completeness rather than trusting the result.
    func loadSpiralAppRelations(for eventID: String) async -> Result<[String], RoomProxyError>
    
    /// Observe events of `types` as they reach this room, below the timeline's
    /// filter and above decryption.
    ///
    /// The caller MUST retain the returned handle: dropping it unsubscribes.
    /// Retaining it also pins this room's events in memory, so subscribe when
    /// a room opens and release on close.
    ///
    /// Takes the listener rather than a closure because that is what survives
    /// mock generation — `subscribeToCallDeclineEvents` is the same shape.
    /// Build one with `SDKListener.onMainActor { … }`.
    func subscribeToSpiralEvents(types: [String],
                                 listener: SpiralEventListener) async -> Result<TaskHandle, RoomProxyError>
    
    /// Send an event of a custom type, bypassing the timeline's send path.
    ///
    /// Interactive Post actions go out this way because routing them through
    /// the timeline would create a local echo for an event the timeline is
    /// deliberately not allowed to show. Returns the event id: a post's action
    /// knows its own event by it when it comes back, and a published post
    /// starts a thread on it.
    ///
    /// Fails with `.verifiedUser` when encryption refused a verified user's
    /// devices or identity (§ 5.87); see `RawSendResolution`.
    ///
    /// AGENT-PLATFORM (1.0.4): `transactionID` is the one every try of the event goes under, so a try whose answer
    /// was lost is one event at the server; nil lets the SDK make one.
    func sendSpiralRawEventReturningEventID(type: String, content: String, transactionID: String?) async -> Result<String, RoomProxyError>
    /// AGENT-PLATFORM (1.0.4, SDK spiral.29): the `m.room.message` content of an edit replacing the post `eventID` in
    /// this room with `post` and its upload `fileJSON`, built and checked in Rust (`Room.spiralPostEditContent`), to go
    /// out through `sendSpiralRawEventReturningEventID`, whose refusals reach the person. Every failure is Rust's
    /// `SpiralPostEditRefusal`; one the SDK gives untyped is `.ReadFailed`, never an answer about the post.
    func spiralPostEditContent(post: InteractivePostContent, fileJSON: String, eventID: String) async -> Result<String, SpiralPostEditRefusal>
    /// AGENT-PLATFORM (1.0.5, SDK spiral.34): whether `spiralPostEditContent` would refuse to replace `eventID` with
    /// `post`, asked before the new artifact is uploaded (`Room.spiralPostEditCheck`): the same refusals.
    func spiralPostEditCheck(post: InteractivePostContent, eventID: String) async -> Result<Void, SpiralPostEditRefusal>
    /// AGENT-PLATFORM (1.0.4, SDK spiral.25): a post's action (`com.spiral.app.action`), every try under
    /// `transactionID`. A write's send (`spiral-write-`) is bounded at 29 s from `start`, the host's start on it
    /// (`SpiralWriteStart`, the touches' clock; nil: the call's own start), and fails with `.spiralMaybeSent` when it may
    /// have reached the server; a start already 29 s back sends nothing. Refusals as `sendSpiralRawEventReturningEventID`.
    /// AGENT-PLATFORM (1.0.4, SDK spiral.26): `mayHaveSent` on every resend of a write an earlier send answered
    /// `.spiralMaybeSent`: such a send never answers «not sent», only its event, an encryption refusal or
    /// `.spiralMaybeSent` again. A send that no try could have got to the server answers «not sent» (`.sdkError`).
    func sendSpiralPostAction(content: String, transactionID: String, start: SpiralWriteStart?, mayHaveSent: Bool) async -> Result<String, RoomProxyError>
    /// AGENT-PLATFORM (1.0.4, spiral.21): the newest live-post marker of the generation thread `threadRoot`, read from
    /// the server when the person taps the draft `draftEventID` (`Room.spiralPostLivePost`, ordered in Rust): the post
    /// «Update the post» replaces, nil when the thread holds none, or one that can't be updated, a deleted one too. Every
    /// failure is a `SpiralThreadReadError`, never nil.
    func spiralPostLivePost(threadRoot: String, draftEventID: String) async -> Result<SpiralLivePostMarker?, SpiralThreadReadError>
    /// AGENT-PLATFORM (1.0.4, SDK spiral.27): the SDK's raw JSON of `eventID` in this room, decrypted when this device
    /// could, from the event cache or else the server (`Room.spiralLoadOrFetchEventWithRelations`): what Rust's
    /// `spiralPostOriginCheck` reads as a generation thread's root. Never an event assembled from a timeline item.
    func spiralRawEvent(eventID: String) async -> Result<String, SpiralRawEventError>
    /// Redact an event this user sent outside the timeline: a post's lost action (W9 `own_write`), with the reason
    /// that hides it everywhere (`spiralLostWriteRedactionReason`, Q4).
    func redactLostSpiralWrite(_ eventID: String, reason: String) async -> Result<Void, RoomProxyError>
    /// AGENT-PLATFORM (1.0.4, lane CG): a membership item of the loaded timeline that the timeline redacted live, so
    /// it has no original JSON left, as Rust reads it for the tools banner with the room's member state of `userID`.
    /// Fails only when the room's store couldn't be read twice in a row (`.StoreUnavailable`): that is neither «no
    /// membership» nor an answer, and the caller asks again on the timeline's next diff.
    func spiralToolsRedactedMembership(eventID: String, userID: String, originServerTimestamp: Int64) async -> Result<SpiralToolsTimelineEvent, SpiralToolsRedactedMembershipError>
    /// AGENT-PLATFORM (§ 5.87): the answers to a refused raw send: share with these unsigned devices
    /// after all, or stop holding these users to their old identity. The
    /// queue's `…AndResend` without the resend.
    func ignoreDeviceTrust(devices: [String: [String]]) async -> Result<Void, RoomProxyError>
    /// AGENT-PLATFORM (1.0.5): the room's encryption state, asked of the server when it isn't known yet; `.unknown`
    /// when the server couldn't say.
    func resolveEncryptionState() async -> EncryptionState
    func withdrawVerification(userIDs: [String]) async -> Result<Void, RoomProxyError>
    
    func messageFilteredTimeline(focus: TimelineFocus,
                                 allowedMessageTypes: [TimelineAllowedMessageType],
                                 presentation: TimelineKind.MediaPresentation) async -> Result<TimelineProxyProtocol, RoomProxyError>
    
    func pinnedEventsTimeline() async -> Result<TimelineProxyProtocol, RoomProxyError>
    
    func enableEncryption() async -> Result<Void, RoomProxyError>
    
    func reportContent(_ eventID: String, reason: String?) async -> Result<Void, RoomProxyError>
    
    func reportRoom(reason: String) async -> Result<Void, RoomProxyError>
    
    func leaveRoom() async -> Result<Void, RoomProxyError>
    
    /// AGENT-PLATFORM (1.0.3 B14): the server read's result, so a screen with nothing to show can say it failed.
    @discardableResult func updateMembers() async -> Result<Void, RoomProxyError>
    
    func getMember(userID: String) async -> Result<RoomMemberProxyProtocol, RoomProxyError>
    
    /// AGENT-PLATFORM (1.0.5): the member from the room's store as last synced, never the member list read earlier.
    func getUpdatedMember(userID: String) async -> Result<RoomMemberProxyProtocol, RoomProxyError>
    
    func invite(userID: String) async -> Result<Void, RoomProxyError>
    
    func setName(_ name: String) async -> Result<Void, RoomProxyError>
    
    func setTopic(_ topic: String) async -> Result<Void, RoomProxyError>
    
    func removeAvatar() async -> Result<Void, RoomProxyError>
    
    func uploadAvatar(media: MediaInfo) async -> Result<Void, RoomProxyError>
    
    func markAsRead(receiptType: ReceiptType) async -> Result<Void, RoomProxyError>
    
    /// https://spec.matrix.org/v1.9/client-server-api/#typing-notifications
    @discardableResult func sendTypingNotification(isTyping: Bool) async -> Result<Void, RoomProxyError>
    
    func ignoreDeviceTrustAndResend(devices: [String: [String]], sendHandle: SendHandleProxy) async -> Result<Void, RoomProxyError>
    
    func withdrawVerificationAndResend(userIDs: [String], sendHandle: SendHandleProxy) async -> Result<Void, RoomProxyError>
    
    // MARK: - Privacy settings
    
    func updateJoinRule(_ rule: JoinRule) async -> Result<Void, RoomProxyError>
    func updateHistoryVisibility(_ visibility: RoomHistoryVisibility) async -> Result<Void, RoomProxyError>
    
    func isVisibleInRoomDirectory() async -> Result<Bool, RoomProxyError>
    func updateRoomDirectoryVisibility(_ visibility: RoomVisibility) async -> Result<Void, RoomProxyError>
    
    // MARK: - Canonical Alias
    
    func updateCanonicalAlias(_ alias: String?, altAliases: [String]) async -> Result<Void, RoomProxyError>
    
    func publishRoomAliasInRoomDirectory(_ alias: String) async -> Result<Bool, RoomProxyError>
    func removeRoomAliasFromRoomDirectory(_ alias: String) async -> Result<Bool, RoomProxyError>
    
    // MARK: - Room Flags
    
    func flagAsUnread(_ isUnread: Bool) async -> Result<Void, RoomProxyError>
    
    func flagAsFavourite(_ isFavourite: Bool) async -> Result<Void, RoomProxyError>
    
    // MARK: - Power Levels
    
    func applyPowerLevelChanges(_ changes: RoomPowerLevelChanges) async -> Result<Void, RoomProxyError>
    func resetPowerLevels() async -> Result<Void, RoomProxyError>
    func updatePowerLevelsForUsers(_ updates: [(userID: String, powerLevel: Int64)]) async -> Result<Void, RoomProxyError>
    
    // MARK: - Moderation
    
    func kickUser(_ userID: String, reason: String?) async -> Result<Void, RoomProxyError>
    /// AGENT-PLATFORM (bug S2): `userID`'s room membership as the local store has it now, the member list fetched
    /// first if it never was; nil when it could not be read or the room has no member event for them.
    func membership(of userID: String) async -> MembershipState?
    func banUser(_ userID: String, reason: String?) async -> Result<Void, RoomProxyError>
    func unbanUser(_ userID: String) async -> Result<Void, RoomProxyError>
    
    // MARK: - Retention
    
    var effectiveRetentionMaxLifetimePublisher: CurrentValuePublisher<Duration?, Never> { get }
    
    // MARK: - Calls
    
    // AGENT-PLATFORM (Brief 0063/0067): the native MatrixRTC session is the
    // only call surface; the Element Call widget driver is gone (ADR-0079).
    func matrixRTCSession() -> Result<MatrixRTCSessionProtocol, RoomProxyError>
    /// AGENT-PLATFORM (1.0.5): sent directly, never through the room's send queue (`SpiralDirectSend`).
    func declineCall(notificationID: String) async -> Result<Void, SpiralDirectSendFailure>
    func subscribeToCallDeclineEvents(rtcNotificationEventID: String, listener: CallDeclineListener) -> Result<TaskHandle, RoomProxyError>
    /// AGENT-PLATFORM (1.0.5, ring end): what the call a ring from `callerID`, sent at `ringTimestamp` (server ms) as
    /// `ringEventID` when known, rang for amounts to now: live, over, or not synced to this device yet. Read from the
    /// store, no request; a store that can't answer is «not synced yet».
    func ringCallState(callerID: String, ringTimestamp: UInt64, ringEventID: String?) async -> RingCallState
    
    // MARK: - Permalinks
    
    func permalink() async -> Result<URL, RoomProxyError>
    func eventPermalink(_ eventID: String) async -> Result<URL, RoomProxyError>
    
    // MARK: - Drafts
    
    func saveDraft(_ draft: ComposerDraft, threadRootEventID: String?) async -> Result<Void, RoomProxyError>
    func loadDraft(threadRootEventID: String?) async -> Result<ComposerDraft?, RoomProxyError>
    func clearDraft(threadRootEventID: String?) async -> Result<Void, RoomProxyError>
    
    // MARK: - Live Location
    
    func makeLiveLocationService() async -> RoomLiveLocationServiceProtocol
    
    func startLiveLocationShare(duration: Duration) async -> Result<String, RoomProxyError>
    func sendLiveLocation(geoURI: GeoURI) async -> Result<Void, RoomProxyError>
    func stopLiveLocationShare() async -> Result<Void, RoomProxyError>
}

extension JoinedRoomProxyProtocol {
    var details: RoomDetails {
        let historySharingState: RoomHistorySharingState? = if infoPublisher.value.isEncrypted {
            infoPublisher.value.historySharingState
        } else {
            nil
        }
        
        return RoomDetails(id: id,
                           name: infoPublisher.value.displayName,
                           avatar: infoPublisher.value.avatar,
                           canonicalAlias: infoPublisher.value.canonicalAlias,
                           isEncrypted: infoPublisher.value.isEncrypted,
                           isPublic: !(infoPublisher.value.isPrivate ?? false),
                           isDirect: infoPublisher.value.isDirect,
                           historySharingState: historySharingState)
    }
    
    func members() async -> [RoomMemberProxyProtocol]? {
        await updateMembers()
        return membersPublisher.value
    }
    
    /// AGENT-PLATFORM (bug S2): removes `userID` from the room. One already out of it, by an earlier removal or
    /// someone else's, counts as removed: the server refuses to kick a user who is not in the room. The rule is Rust's
    /// for a call (`SpiralAgentCenterAnswer.kick`); this one is the chat's Agents page, which no Rust object serves.
    func removeFromRoom(_ userID: String) async -> Result<Void, RoomProxyError> {
        let result = await kickUser(userID, reason: nil)
        guard case .failure = result, let membership = await membership(of: userID) else { return result }
        switch membership {
        case .leave, .ban:
            MXLog.info("\(userID) is already out of \(id); the removal stands")
            return .success(())
        case .join, .invite, .knock, .custom:
            return result
        }
    }
    
    /// This is a horrible workaround for not having any server names available when using tombstone links with v12 room IDs.
    func knownServerNames(maxCount: Int) -> any Sequence<String> {
        membersPublisher.value
            .prefix(1000) // No need to go crazy here…
            .compactMap { try? serverNameFromUserId(userId: $0.userID) }
            .uniqued()
            .prefix(maxCount)
    }
}
