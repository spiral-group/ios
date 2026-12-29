//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import Foundation
import MatrixRustSDK

// AGENT-PLATFORM (Brief 0063): app-owned view of the Rust MatrixRTC session.
// Nothing above this layer imports MatrixRustSDK.

enum MatrixRTCSessionError: Error {
    case roomInvalid
    /// AGENT-PLATFORM (1.0.4, the ring bound): the join couldn't read the room's members in time, or didn't start
    /// its ring (or publish its membership) in time. Rust rang nobody and withdrew what it may have published.
    case joinConnection
    /// AGENT-PLATFORM (1.0.5, SDK spiral.5/.6): encrypting the ring was refused over the one person Rust named, whom
    /// the user had verified. Nobody was rung.
    case ringRefused(NativeCallRingRefusal)
    /// AGENT-PLATFORM (1.0.5, SDK spiral.5): the ring's key couldn't be shared (the network, a timeout, or this device
    /// not verified yet), or a refusal named nobody. Nobody was rung.
    case ringKeysNotShared
    case sdkError(Error)
}

/// AGENT-PLATFORM (1.0.5, SDK spiral.6): the one person a ring was refused over, as Rust named them (whom it names, and
/// in what order over several tries, is Rust's: `ring-refusal-order.json`). `insecureDevices` are their devices they
/// didn't verify, or `nil` when their verified identity was reset. The own user is the own-device case either way.
struct NativeCallRingRefusal: Equatable {
    let userID: String
    let insecureDevices: [String]?

    /// The person Rust named in `problem`, `nil` when it named nobody (the keys weren't shared).
    init?(_ problem: SpiralVerifiedUserProblem) {
        if let userID = problem.changedIdentityUsers.first {
            self.init(userID: userID, insecureDevices: nil)
        } else if let named = problem.unsignedDevices.min(by: { $0.key < $1.key }) {
            self.init(userID: named.key, insecureDevices: named.value)
        } else {
            return nil
        }
    }

    init(userID: String, insecureDevices: [String]?) {
        self.userID = userID
        self.insecureDevices = insecureDevices
    }
}

enum NativeCallMedia: Equatable {
    case audio
    case video
}

enum NativeCallScope: Equatable {
    /// A 1:1 with a human.
    case direct
    /// A 1:1 with one's own assistant (operator report 2026-09-11: it rang
    /// until the no-answer timeout although the agent had joined within
    /// seconds). The agent IS the peer here: its presence answers the ring,
    /// its departure ends the call, and it is the stage, not a capsule.
    /// Nothing about the agent's ROLE — translator today, a conversational
    /// assistant later (backend `OwnerAssistant`) — lives in this value;
    /// that is the agent's own state document.
    case assistant
    case group

    /// Direct and assistant calls share the 1:1 shape: one peer, a ring
    /// that a presence answers, a hang-up when that peer goes.
    var isOneToOne: Bool {
        self != .group
    }
}

/// What a freshly started call tells the room (MSC4075).
enum NativeCallNotification: Equatable {
    /// Every member's phone rings.
    case ring
    /// A silent banner; nobody's phone rings.
    case notification
}

struct NativeCallConfiguration: Equatable {
    /// AGENT-PLATFORM (1.0.5, R-B): whether a call in a room of this encryption state is encrypted. An unknown state
    /// is encrypted: Rust's rule takes `is_call_encrypted = true` until it is known, so a call never publishes or
    /// plays clear media on a guess (fail closed). The flow resolves the state before the session where it can.
    static func isCallEncrypted(_ encryptionState: EncryptionState) -> Bool {
        encryptionState != .notEncrypted
    }

    /// How long a call's start waits for the server to say a room's unknown encryption (`encryptionStateForCall`).
    static let encryptionStateWait: Duration = .milliseconds(1500)

    /// AGENT-PLATFORM (1.0.5, R-B): the encryption state a call about to start takes, on every way a call starts: the
    /// room's as known, at no wait; else the server's answer (`resolveEncryptionState`), for at most `timeout`, since
    /// the client's request can retry for minutes on a stalled network while CallKit already shows the call. Still
    /// unknown then, the call is encrypted (`isCallEncrypted`); the request is cancelled and its late answer unused.
    static func encryptionStateForCall(in roomProxy: JoinedRoomProxyProtocol, timeout: Duration = encryptionStateWait) async -> EncryptionState {
        let known = roomProxy.infoPublisher.value.encryptionState
        guard known == .unknown else { return known }
        let resolve = Task { await roomProxy.resolveEncryptionState() }
        let race = EncryptionStateRace()
        let resolved = await withCheckedContinuation { (continuation: CheckedContinuation<EncryptionState?, Never>) in
            race.continuation = continuation
            Task { race.finish(await resolve.value) }
            race.timer = Task {
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                race.finish(nil)
            }
        }
        guard let resolved else {
            resolve.cancel()
            MXLog.warning("The encryption of \(roomProxy.id) wasn't known within \(timeout); the call is encrypted")
            return .unknown
        }
        return resolved
    }

    /// Above this many joined humans a fresh call notifies instead of
    /// ringing (ADR-0079 D3). Formerly the native-eligibility cap; every room
    /// is native now, so this is the only thing the figure still guards.
    static let ringMemberLimit = 8
    
    let media: NativeCallMedia
    let scope: NativeCallScope
    /// What starting a NEW call in this room sends. Joining an ongoing call
    /// sends nothing, whatever this says.
    let freshCallNotification: NativeCallNotification
    /// Who is in the chat of an `.assistant` call, as the start knows it; nil in one with people. Whom the call is with is
    /// Rust's to tell from it (`spiral_call_party`), and it is told again of every change (`NativeCallSession.setChat`).
    let chat: SpiralAssistantChat?
    
    init(media: NativeCallMedia, scope: NativeCallScope, freshCallNotification: NativeCallNotification = .ring, chat: SpiralAssistantChat? = nil) {
        self.media = media
        self.scope = scope
        self.chat = scope == .assistant ? chat ?? SpiralAssistantChat(joined: nil, hinted: []) : nil
        self.freshCallNotification = freshCallNotification
    }
    
    /// `members` are the room's loaded members (empty, or partial, while
    /// they load).
    init(media: NativeCallMedia, roomInfo: RoomInfoProxyProtocol, members: [RoomMemberProxyProtocol], ownUserID: String) {
        let activeAgentHintsCount = Self.activeAgentHintsCount(roomInfo: roomInfo, members: members, ownUserID: ownUserID)
        let otherMemberIDs = Self.otherMemberIDs(members: members,
                                                 ownUserID: ownUserID,
                                                 heroIDs: roomInfo.heroes.map(\.userId),
                                                 joinedMembersCount: roomInfo.joinedMembersCount)
        self.init(media: media,
                  scope: Self.scope(isDM: roomInfo.isDM,
                                    joinedMembersCount: roomInfo.joinedMembersCount,
                                    activeAgentHintsCount: activeAgentHintsCount,
                                    otherMemberIDs: otherMemberIDs,
                                    ownUserID: ownUserID),
                  freshCallNotification: Self.freshCallNotification(isDM: roomInfo.isDM,
                                                                    isSpace: roomInfo.isSpace,
                                                                    isPrivate: roomInfo.isPrivate,
                                                                    joinedMembersCount: roomInfo.joinedMembersCount - activeAgentHintsCount),
                  chat: Self.assistantChat(roomInfo: roomInfo, members: members))
    }

    /// Who is in the chat, as it is and whole, for Rust to tell whom the call is with: who joined, nil while the members
    /// aren't all loaded, and whomever the room names until then.
    static func assistantChat(roomInfo: RoomInfoProxyProtocol, members: [RoomMemberProxyProtocol]) -> SpiralAssistantChat {
        SpiralAssistantChat(joined: membersAreLoaded(members, joinedMembersCount: roomInfo.joinedMembersCount)
            ? members.filter { $0.membership == .join }.map(\.userID)
            : nil,
            hinted: roomInfo.serviceMembers + roomInfo.heroes.map(\.userId))
    }

    /// How many of this server's agents the room's member hints name that have joined: an agent only invited doesn't
    /// make a call the assistant's (operator, 2026-11-29, «Лише приєднаних»). Only this server's agents count: adding
    /// an agent opens `io.element.functional_members` to default-level members (defect 4, adjacent), so in Alice and
    /// Bob's DM with Alice's assistant, Bob naming himself would make the DM read as the assistant's and keep him off
    /// the ring count. Before the members load, a DM has only the SDK's `activeServiceMembersCount` (hinted members
    /// joined or invited), held to the hinted agents; where that is ambiguous (`isAgentCountAmbiguousBeforeMembersLoad`)
    /// a DM dialled from a profile waits longer for its members. A group counts none until they load.
    static func activeAgentHintsCount(roomInfo: RoomInfoProxyProtocol,
                                      members: [RoomMemberProxyProtocol],
                                      ownUserID: String) -> Int {
        let hintedAgents = roomInfo.serviceMembers.filter { isAgent($0, ownUserID: ownUserID) }
        guard membersAreLoaded(members, joinedMembersCount: roomInfo.joinedMembersCount) else {
            // AGENT-PLATFORM (1.0.4, lane BA): the SDK counts a hinted id with no stored member event as active, so
            // outside a DM made-up `@agent-…` ids would come off the ring limit and ring everyone. Ring too few instead.
            guard roomInfo.isDM else { return 0 }
            return min(roomInfo.activeServiceMembersCount, hintedAgents.count)
        }
        return members.count { hintedAgents.contains($0.userID) && $0.membership == .join }
    }

    /// How long a call dialled from a profile waits for an ambiguous DM's members (`awaitFirstMembers`).
    static let ambiguousMembersWait: DispatchQueue.SchedulerTimeType.Stride = .seconds(5)

    /// Whether the SDK's count can't say how many hinted agents joined before the members load: it counts hinted
    /// members joined or invited, so with someone invited, or a hinted member who isn't an agent, an agent invited
    /// or one that left reads like one that joined (review, 2026-11-30). The room info names neither the invited nor
    /// the hinted members' memberships. AGENT-PLATFORM (1.0.4, lane AZ): since SDK spiral.8 it also counts a hinted
    /// user whose member event isn't stored, so a made-up `@agent-…` id that whoever may write the hint names reads as
    /// a joined agent too: any hinted agent leaves the count ambiguous until the members say who joined.
    nonisolated static func isAgentCountAmbiguousBeforeMembersLoad(roomInfo: RoomInfoProxyProtocol, ownUserID: String) -> Bool {
        roomInfo.serviceMembers.contains { isAgent($0, ownUserID: ownUserID) }
    }
    
    /// AGENT-PLATFORM (1.0.4, lane AZ): whether a group's fresh call rings or notifies only because of the hinted
    /// agents its ring limit could leave out. Before the members load those can't be told from made-up ids, so the
    /// limit counts none (lane BA); such a group waits for its members like a DM (`awaitFirstMembers`) to know.
    static func ringDependsOnAgentHints(roomInfo: RoomInfoProxyProtocol, ownUserID: String) -> Bool {
        guard !roomInfo.isDM else { return false }
        let hintedAgentsCount = min(roomInfo.activeServiceMembersCount, roomInfo.serviceMembers.count { isAgent($0, ownUserID: ownUserID) })
        guard hintedAgentsCount > 0 else { return false }
        let withHints = freshCallNotification(isDM: false, isSpace: roomInfo.isSpace, isPrivate: roomInfo.isPrivate,
                                              joinedMembersCount: roomInfo.joinedMembersCount - hintedAgentsCount)
        let withoutHints = freshCallNotification(isDM: false, isSpace: roomInfo.isSpace, isPrivate: roomInfo.isPrivate,
                                                 joinedMembersCount: roomInfo.joinedMembersCount)
        return withHints != withoutHints
    }
    
    /// Who else is in the room, for the scope: the joined members other than
    /// me once the room's members are loaded. The heroes are only the
    /// fallback — a naming hint the server sends while the room has no name
    /// or alias, which the SDK keeps without its service members — so a
    /// renamed DM, or a named one after a fresh login, has none.
    static func otherMemberIDs(members: [RoomMemberProxyProtocol],
                               ownUserID: String,
                               heroIDs: [String],
                               joinedMembersCount: Int) -> [String] {
        guard membersAreLoaded(members, joinedMembersCount: joinedMembersCount) else { return heroIDs }
        return members.filter { $0.membership == .join && $0.userID != ownUserID }.map(\.userID)
    }

    /// Whether `members` are the room's, not a part of them: `updateMembers()`
    /// publishes the store's members first (`membersNoSync`), which under
    /// lazy member loading can be just me, then the full list. Loaded is
    /// as many joined members as the room counts.
    nonisolated static func membersAreLoaded(_ members: [RoomMemberProxyProtocol], joinedMembersCount: Int) -> Bool {
        !members.isEmpty && members.count(where: { $0.membership == .join }) >= joinedMembersCount
    }

    /// A room proxy fresh from `roomForIdentifier` — answering a call,
    /// calling from a profile — loads its members in a task of its own, and
    /// without them a renamed DM's scope falls back to heroes it does not
    /// have. Waits until they are loaded (`membersAreLoaded` — a partial
    /// first list does not end the wait), at most `timeout`, and only for a
    /// DM: a room whose members are loaded, or a group, calls at once (but a
    /// group whose ring turns on its hinted agents, `ringDependsOnAgentHints`). Given
    /// an `ambiguousTimeout` — a call dialled from a profile, which shows its
    /// loading indicator meanwhile — a room (a profile dials DMs) whose agent count is ambiguous
    /// without them (`isAgentCountAmbiguousBeforeMembersLoad`) waits up to
    /// that instead, then calls on the SDK's count. An answer doesn't: CallKit
    /// already shows a live call, and a longer blank start is worse.
    static func awaitFirstMembers(of roomProxy: JoinedRoomProxyProtocol,
                                  timeout: DispatchQueue.SchedulerTimeType.Stride = .seconds(1),
                                  ambiguousTimeout: DispatchQueue.SchedulerTimeType.Stride? = nil) async {
        guard waitsForMembers(of: roomProxy) else { return }
        let roomInfo = roomProxy.infoPublisher.value
        let joinedMembersCount = roomInfo.joinedMembersCount
        let timeout = if let ambiguousTimeout, isAgentCountAmbiguousBeforeMembersLoad(roomInfo: roomInfo, ownUserID: roomProxy.ownUserID) {
            ambiguousTimeout
        } else {
            timeout
        }
        var iterator = roomProxy.membersPublisher
            .first { membersAreLoaded($0, joinedMembersCount: joinedMembersCount) }
            .timeout(timeout, scheduler: DispatchQueue.main)
            .values
            .makeAsyncIterator()
        // A cancelled caller ends the wait too; only a real timeout is logged.
        if await iterator.next(isolation: #isolation) == nil, !Task.isCancelled {
            MXLog.info("""
            Calling in \(roomProxy.id) before its members loaded: waited \(Double(timeout.magnitude) / 1_000_000_000) s, \
            members \(roomProxy.membersPublisher.value.count), heroes \(roomProxy.infoPublisher.value.heroes.count)
            """)
        }
    }

    /// Whether `awaitFirstMembers` waits at all: a DM, or a group whose ring turns on its hinted agents
    /// (AGENT-PLATFORM, 1.0.4, lane AZ), whose members aren't loaded yet.
    static func waitsForMembers(of roomProxy: JoinedRoomProxyProtocol) -> Bool {
        let roomInfo = roomProxy.infoPublisher.value
        guard roomInfo.isDM || ringDependsOnAgentHints(roomInfo: roomInfo, ownUserID: roomProxy.ownUserID) else { return false }
        return !membersAreLoaded(roomProxy.membersPublisher.value, joinedMembersCount: roomInfo.joinedMembersCount)
    }

    /// Who a call takes for an agent — the one rule the scope and the
    /// in-call derivation share: one of this server's agents
    /// (`SpiralAgentRoomGrants.isLocalAgent`; ADR-0082's application-service
    /// namespaces are exclusive, so an `@assistant-…` of another server is
    /// a person).
    nonisolated static func isAgent(_ userID: String, ownUserID: String) -> Bool {
        SpiralAgentRoomGrants.isLocalAgent(userID, ownUserID: ownUserID)
    }

    /// A DM is a call with its other member. When everyone else who joined
    /// is an agent, the call is with the assistant. A DM with a human whose
    /// agent also sits in the room stays `.direct`: there, the agent only
    /// attaches.
    ///
    /// AGENT-PLATFORM: an agent is known two ways. The member hints say it
    /// (`activeAgentHintsCount`, the same joined-minus-agents arithmetic the
    /// ring limit uses) — but since backend `02043c5e` (2026-10-08) an agent is a
    /// service member only beside two people, so a DM with one's own
    /// assistant has no hints and is named after the agent rather than
    /// «Empty Room». There the other members say it, by `isAgent`. The
    /// heroes fallback can name someone only invited, so the joined count
    /// still has to fit: an assistant that has not joined yet is nobody to
    /// answer.
    static func scope(isDM: Bool,
                      joinedMembersCount: Int,
                      activeAgentHintsCount: Int,
                      otherMemberIDs: [String],
                      ownUserID: String) -> NativeCallScope {
        guard isDM else { return .group }
        let humansBesidesMe = joinedMembersCount - activeAgentHintsCount - 1
        if activeAgentHintsCount > 0, humansBesidesMe <= 0 {
            return .assistant
        }
        let othersJoined = joinedMembersCount - 1
        let otherAgents = otherMemberIDs.filter { isAgent($0, ownUserID: ownUserID) }.count
        let othersAreAgents = otherAgents == otherMemberIDs.count
        return othersJoined > 0 && othersAreAgents && othersJoined <= otherAgents ? .assistant : .direct
    }

    /// Ring a DM and a small private room; a public room, a space or a
    /// large group gets a silent notification. Starting a call in a public
    /// room must never ring every phone in it.
    static func freshCallNotification(isDM: Bool,
                                      isSpace: Bool,
                                      isPrivate: Bool?,
                                      joinedMembersCount: Int) -> NativeCallNotification {
        guard !isDM else { return .ring }
        return !isSpace && isPrivate == true && joinedMembersCount <= ringMemberLimit ? .ring : .notification
    }
}

/// A device taking part in the call.
nonisolated struct MatrixRTCParticipant: Hashable {
    let userID: String
    let deviceID: String
    /// The identity this participant uses on the SFU.
    let identity: String
    /// "My language" as this membership publishes it (ADR-0094 A.1, `com.matrixagent.language`): opaque, nil when
    /// absent or empty. Only a catalog code is ever published; anything else reads as no language.
    var language: String?
}

/// Credentials for the SFU carrying the call's media.
struct MatrixRTCTransportCredentials {
    let url: URL
    /// Bearer credential for the SFU. Never log or persist it.
    let token: String
    // periphery:ignore - documents the schema, parsed but not consumed yet
    let identity: String
}

/// A media key belonging to a participant.
struct MatrixRTCEncryptionKey: Hashable {
    let participantIdentity: String
    let index: Int32
    let key: Data
}

enum MatrixRTCSessionUpdate {
    case participantsChanged([MatrixRTCParticipant])
    /// Outgoing media must be encrypted with this key from now on.
    case ownEncryptionKeyChanged(MatrixRTCEncryptionKey)
    /// A participant shared the key their media is encrypted with.
    case encryptionKeyReceived(MatrixRTCEncryptionKey)
    case ended
}

// sourcery: AutoMockable
protocol MatrixRTCSessionProtocol: AnyObject {
    /// The identity this client uses on the SFU.
    var ownIdentity: String { get }
    
    var updates: AnyPublisher<MatrixRTCSessionUpdate, Never> { get }
    
    /// Publish our membership and start driving the session. `notification`
    /// is what a FRESH call tells the room; `nil` joins silently.
    /// `language` is "my language" as a catalog code (ADR-0094 A.1); nil publishes none.
    func join(encryptMedia: Bool, notification: NativeCallNotification?, media: NativeCallMedia, language: String?) async -> Result<Void, MatrixRTCSessionError>

    /// Republish our live membership with a new language (ADR-0094 A.1), everything else unchanged. The same value
    /// again is a no-op; fails when not joined.
    func updateLanguage(_ language: String?) async -> Result<Void, MatrixRTCSessionError>

    /// Republish our live membership with a new per-participant media intent.
    func setMedia(_ media: NativeCallMedia) async -> Result<Void, MatrixRTCSessionError>
    
    /// The `m.rtc.notification` event this join sent, if it rang the room.
    /// Callers watch MSC4310 decline events for it to detect a refusal.
    func rtcNotificationEventID() async -> String?
    
    /// Withdraw our membership and stop driving the session.
    ///
    /// Returns a result like every other call here, because a leave that
    /// FAILS and a leave that succeeds have very different consequences: the
    /// membership stands until it expires, and no retry is possible — the SDK
    /// is already `Idle` by then, so a second `leave()` is a no-op.
    func leave() async -> Result<Void, MatrixRTCSessionError>
    
    /// Get credentials for the SFU carrying this session.
    func transportCredentials() async -> Result<MatrixRTCTransportCredentials, MatrixRTCSessionError>
    
    /// The call memberships in the room's state now, this device's own
    /// included. Read from the local store: a leave counts only once it has
    /// synced back. The SDK counts only joined members of the room (bug S2),
    /// and fails while a call member's room membership can't be told yet.
    func memberships() async -> Result<[MatrixRTCParticipant], MatrixRTCSessionError>
}

/// The first of `encryptionStateForCall`'s answer and its time running out.
private final class EncryptionStateRace {
    var continuation: CheckedContinuation<EncryptionState?, Never>?
    var timer: Task<Void, Never>?

    func finish(_ state: EncryptionState?) {
        timer?.cancel()
        timer = nil
        continuation?.resume(returning: state)
        continuation = nil
    }
}
