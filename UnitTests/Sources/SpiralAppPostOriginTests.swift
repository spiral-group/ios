//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, SDK spiral.27): «Change» on a published post asks Rust whether the manifest's origin is the
// post's generation thread (`spiralPostOriginCheck`, the real FFI here). These pin the app's part: what it gathers
// for the question, and that it acts on the answer — the Editing marker goes only into the person's own thread.
// AGENT-PLATFORM (1.0.4, SDK spiral.28): the origin room is checked against the person's agent DMs from their read
// models, never the room's roster.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct SpiralAppPostOriginTests {
    private static let me = "@owner:spiral.md"
    private static let agent = "@assistant-owner:spiral.md"
    private static let origin = SpiralAppOrigin(roomID: "!dm:spiral.md", threadRootEventID: "$root")
    private static let marker = #"{"msgtype":"m.text","body":"📌 Editing"}"#
    /// The person's one agent and its DM with them, as the backend lists it.
    private static let agentDMs = [SpiralPostAgentDm(agentUserId: agent, ownerDmRoomId: origin.roomID)]
    /// The agent's DM is another room: the origin is not the person's thread.
    private static let otherDMs = [SpiralPostAgentDm(agentUserId: agent, ownerDmRoomId: "!elsewhere:spiral.md")]

    /// The person's own request root, as the server holds it.
    private static let ownRoot = #"{"type":"m.room.message","event_id":"$root","sender":"@owner:spiral.md","origin_server_ts":1000,"content":{"msgtype":"m.text","body":"Interactive post for «Group»","com.spiral.interactive":{"v":1,"target_room_id":"!group:spiral.md","target_room_name":"Group","members":[{"user_id":"@bob:spiral.md","name":"Bob"}],"language":"en"}}}"#

    // MARK: - Acting on the answer

    /// A manifest anyone could have written, aimed at a group the person is in, with a root of theirs there: no
    /// Editing marker goes into that room, and «Change» takes the path of a post without an origin.
    @Test
    func aCraftedOriginAtAGroupSendsNoMarker() async {
        let group = Self.room(id: "!group:spiral.md", isDirect: false,
                              others: [Self.member(Self.agent), Self.member("@bob:spiral.md")],
                              root: .success(Self.ownRoot.replacingOccurrences(of: Self.origin.roomID, with: "!group:spiral.md")))
        let crafted = SpiralAppOrigin(roomID: "!group:spiral.md", threadRootEventID: "$root")
        let route = await SpiralAppPostOrigin.route(crafted, agentDMs: Self.agentDMs, marker: Self.marker, clientProxy: Self.client(with: group))

        #expect(route.isNoOrigin)
        #expect(!group.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCalled, "nothing is sent into the group")
    }

    /// A DM, but with someone who is not one of the person's agents: not their thread either.
    @Test
    func aDMWithSomeoneElseSendsNoMarker() async {
        let dm = Self.room(id: "!bob:spiral.md", isDirect: true, others: [Self.member("@bob:spiral.md")], root: .success(Self.ownRoot))
        let route = await SpiralAppPostOrigin.route(SpiralAppOrigin(roomID: "!bob:spiral.md", threadRootEventID: "$root"),
                                                    agentDMs: Self.agentDMs, marker: Self.marker, clientProxy: Self.client(with: dm))

        #expect(route.isNoOrigin)
        #expect(!dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCalled)
    }

    /// A room merely direct with the person's agent is not its DM: only the room the backend lists for that agent is.
    @Test
    func aRoomDirectWithTheAgentButNotItsListedDMSendsNoMarker() async {
        let other = Self.room(id: "!other:spiral.md", isDirect: true, others: [Self.member(Self.agent)],
                              root: .success(Self.ownRoot.replacingOccurrences(of: Self.origin.roomID, with: "!other:spiral.md")))
        let route = await SpiralAppPostOrigin.route(SpiralAppOrigin(roomID: "!other:spiral.md", threadRootEventID: "$root"),
                                                    agentDMs: Self.agentDMs, marker: Self.marker, clientProxy: Self.client(with: other))

        #expect(route.isNoOrigin)
        #expect(!other.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCalled)
    }

    /// The agent's listed DM is the person's thread whatever the room's roster says, and the roster is never read.
    @Test
    func theListedDMOpensWhateverItsRoster() async throws {
        let dm = Self.room(id: Self.origin.roomID, isDirect: false, others: [Self.member("@bob:spiral.md")], root: .success(Self.ownRoot))
        let route = await SpiralAppPostOrigin.route(Self.origin, agentDMs: Self.agentDMs, marker: Self.marker, clientProxy: Self.client(with: dm))

        let opened = try #require(route.thread)
        #expect(opened.dm === dm)
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedArguments?.content == Self.marker)
        #expect(!dm.updateMembersCalled, "the roster isn't read")
    }

    /// An agent with no DM listed opens nothing: no pair names the origin room.
    @Test
    func noListedDMSendsNoMarker() async {
        let dm = Self.room(id: Self.origin.roomID, isDirect: true, others: [Self.member(Self.agent)], root: .success(Self.ownRoot))
        let route = await SpiralAppPostOrigin.route(Self.origin, agentDMs: [], marker: Self.marker, clientProxy: Self.client(with: dm))

        #expect(route.isNoOrigin)
        #expect(!dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCalled)
    }

    /// The person's own thread with their agent: the marker goes into it, then it opens.
    @Test
    func theOwnThreadSendsTheMarkerAndOpens() async throws {
        let dm = Self.room(id: Self.origin.roomID, isDirect: true, others: [Self.member(Self.agent)], root: .success(Self.ownRoot))
        let route = await SpiralAppPostOrigin.route(Self.origin, agentDMs: Self.agentDMs, marker: Self.marker, clientProxy: Self.client(with: dm))

        let opened = try #require(route.thread)
        #expect(opened.dm === dm)
        #expect(opened.rootEventID == "$root")
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 1)
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedArguments?.type == "m.room.message")
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedArguments?.content == Self.marker)
        #expect(dm.spiralRawEventEventIDReceivedEventID == "$root", "the root is read from the origin room by its id")
    }

    /// The root couldn't be read (offline, a timeout, a server error): the thread opens so the person keeps their conversation, with no marker.
    @Test
    func theRootNotAtHandOpensTheThreadWithNoMarker() async throws {
        let dm = Self.room(id: Self.origin.roomID, isDirect: true, others: [Self.member(Self.agent)], root: .failure(.unavailable))
        let route = await SpiralAppPostOrigin.route(Self.origin, agentDMs: Self.agentDMs, marker: Self.marker, clientProxy: Self.client(with: dm))

        let opened = try #require(route.thread)
        #expect(opened.dm === dm)
        #expect(opened.rootEventID == "$root")
        #expect(!dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCalled)
    }

    /// Someone else's root in the person's DM with their agent is not their thread.
    @Test
    func anotherSendersRootSendsNoMarker() async {
        let root = Self.ownRoot.replacingOccurrences(of: #""sender":"@owner:spiral.md""#, with: #""sender":"@assistant-owner:spiral.md""#)
        let dm = Self.room(id: Self.origin.roomID, isDirect: true, others: [Self.member(Self.agent)], root: .success(root))
        let route = await SpiralAppPostOrigin.route(Self.origin, agentDMs: Self.agentDMs, marker: Self.marker, clientProxy: Self.client(with: dm))

        #expect(route.isNoOrigin)
        #expect(!dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCalled)
    }

    /// An origin room the person isn't in holds no thread of theirs: the path of a post without an origin.
    @Test
    func anOriginRoomNotJoinedTakesTheNoOriginPath() async {
        let client = ClientProxyMock(.init(userID: Self.me))
        client.roomForIdentifierClosure = { _ in nil }
        let route = await SpiralAppPostOrigin.route(Self.origin, agentDMs: Self.agentDMs, marker: Self.marker, clientProxy: client)

        #expect(route.isNoOrigin)
    }

    /// A root the server says doesn't exist, in the person's real DM with their agent: no thread to open, so the
    /// generation sheet never opens on a made-up root and nothing is sent.
    @Test
    func aRootTheServerHasNotTakesTheNoOriginPath() async {
        let dm = Self.room(id: Self.origin.roomID, isDirect: true, others: [Self.member(Self.agent)], root: .failure(.notFound))
        let route = await SpiralAppPostOrigin.route(Self.origin, agentDMs: Self.agentDMs, marker: Self.marker, clientProxy: Self.client(with: dm))

        #expect(route.isNoOrigin)
        #expect(!dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCalled)
    }

    /// The root read's failure, as the SDK gives it: «not found» from the server and an ID the SDK can't parse are
    /// definite; anything else got no answer.
    @Test
    func aRootReadFailureIsDefiniteOnlyForNotFoundOrABadID() {
        let notFound = ClientError.MatrixApi(kind: .notFound, code: "M_NOT_FOUND", msg: "Event not found.", details: nil)
        #expect(SpiralRawEventError(notFound) == .notFound)
        // `From<IdParseError> for ClientError` flattens the parse error into `Generic`, its `Debug` as the details.
        for variant in ["Empty", "InvalidCharacters", "InvalidServerName", "MaximumLengthExceeded", "MissingColon", "MissingLeadingSigil"] {
            let badID = ClientError.Generic(msg: "leading sigil is incorrect or missing", details: variant)
            #expect(SpiralRawEventError(badID) == .notFound, "\(variant)")
        }

        let forbidden = ClientError.MatrixApi(kind: .forbidden, code: "M_FORBIDDEN", msg: "", details: nil)
        #expect(SpiralRawEventError(forbidden) == .unavailable)
        let offline = ClientError.Generic(msg: "error sending request", details: "Reqwest(reqwest::Error { kind: Request })")
        #expect(SpiralRawEventError(offline) == .unavailable)
        #expect(SpiralRawEventError(ClientError.Generic(msg: "x", details: nil)) == .unavailable)
        #expect(SpiralRawEventError(URLError(.timedOut)) == .unavailable)
    }

    /// A root that couldn't be read in a room that is no DM with the person's agent: not their thread either.
    @Test
    func aFailedRootReadOutsideAnAgentDMTakesTheNoOriginPath() async {
        let group = Self.room(id: "!group:spiral.md", isDirect: false, others: [Self.member(Self.agent), Self.member("@bob:spiral.md")],
                              root: .failure(.unavailable))
        let route = await SpiralAppPostOrigin.route(SpiralAppOrigin(roomID: "!group:spiral.md", threadRootEventID: "$root"),
                                                    agentDMs: Self.agentDMs, marker: Self.marker, clientProxy: Self.client(with: group))

        #expect(route.isNoOrigin)
        #expect(!group.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCalled)
    }

    /// An origin room the person is only invited to, or has left: the path of a post without an origin.
    @Test(arguments: [true, false])
    func anInvitedOrLeftOriginRoomTakesTheNoOriginPath(invited: Bool) async {
        let client = ClientProxyMock(.init(userID: Self.me))
        let invitedRoom = InvitedRoomProxyMock(.init(id: Self.origin.roomID))
        client.roomForIdentifierClosure = { _ in invited ? .invited(invitedRoom) : .left }
        let route = await SpiralAppPostOrigin.route(Self.origin, agentDMs: Self.agentDMs, marker: Self.marker, clientProxy: client)

        #expect(route.isNoOrigin)
    }

    /// The person's own thread with no marker to send: it opens, and nothing goes into it.
    @Test
    func theOwnThreadWithNoMarkerOpensAndSendsNothing() async throws {
        let dm = Self.room(id: Self.origin.roomID, isDirect: true, others: [Self.member(Self.agent)], root: .success(Self.ownRoot))
        let route = await SpiralAppPostOrigin.route(Self.origin, agentDMs: Self.agentDMs, marker: nil, clientProxy: Self.client(with: dm))

        let opened = try #require(route.thread)
        #expect(opened.dm === dm)
        #expect(!dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCalled)
    }

    // MARK: - What «Change» does (`RoomFlowCoordinator.presentInteractivePostEditor` acts on it)

    /// A failed read of the person's agents is no answer: an error, and nothing is read or sent anywhere.
    @Test(arguments: [true, false])
    func aFailedAgentsReadFailsTheChange(hasOrigin: Bool) async {
        let dm = Self.room(id: Self.origin.roomID, isDirect: true, others: [Self.member(Self.agent)], root: .success(Self.ownRoot))
        let client = Self.client(with: dm)
        let change = await SpiralAppPostOrigin.change(origin: hasOrigin ? Self.origin : nil, readAgents: { nil }, readAgentDMs: { _ in Self.agentDMs },
                                                      marker: { _ in Self.marker }, clientProxy: client)

        #expect(change.isFailed)
        #expect(client.roomForIdentifierCallsCount == 0)
        #expect(!dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCalled)
    }

    /// Not the person's thread (the agent's DM is another room), or no origin at all: a new thread with their one agent, seeded from the post.
    @Test(arguments: [true, false])
    func noOriginWithOneAgentStartsANewThread(hasOrigin: Bool) async {
        let group = Self.room(id: Self.origin.roomID, isDirect: false, others: [Self.member(Self.agent)], root: .success(Self.ownRoot))
        let change = await SpiralAppPostOrigin.change(origin: hasOrigin ? Self.origin : nil, readAgents: { [Self.agentItem(Self.agent)] }, readAgentDMs: { _ in Self.otherDMs },
                                                      marker: { _ in Self.marker }, clientProxy: Self.client(with: group))

        #expect(change.newThreadAgent == Self.agent)
        #expect(!group.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCalled)
    }

    /// No thread to open and not exactly one agent: «Change» says so.
    @Test(arguments: [0, 2])
    func noOriginWithoutExactlyOneAgentSaysSo(count: Int) async {
        let group = Self.room(id: Self.origin.roomID, isDirect: false, others: [Self.member(Self.agent)], root: .success(Self.ownRoot))
        let agents = [Self.agent, "@agent-acme-1:spiral.md"].prefix(count).map { Self.agentItem($0) }
        let change = await SpiralAppPostOrigin.change(origin: Self.origin, readAgents: { agents }, readAgentDMs: { _ in Self.otherDMs },
                                                      marker: { _ in Self.marker }, clientProxy: Self.client(with: group))

        #expect(change.isNoAgent)
    }

    /// A failed read of the agents' DMs is no answer: «Change» fails, and nothing is read from or sent into the origin.
    @Test
    func aFailedAgentDMsReadFailsTheChange() async {
        let dm = Self.room(id: Self.origin.roomID, isDirect: true, others: [Self.member(Self.agent)], root: .success(Self.ownRoot))
        let client = Self.client(with: dm)
        let change = await SpiralAppPostOrigin.change(origin: Self.origin, readAgents: { [Self.agentItem(Self.agent)] }, readAgentDMs: { _ in nil },
                                                      marker: { _ in Self.marker }, clientProxy: client)

        #expect(change.isFailed)
        #expect(client.roomForIdentifierCallsCount == 0)
        #expect(!dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCalled)
    }

    /// A post without an origin needs no agent DMs: they aren't read.
    @Test
    func noOriginReadsNoAgentDMs() async {
        var read = false
        let change = await SpiralAppPostOrigin.change(origin: nil, readAgents: { [Self.agentItem(Self.agent)] },
                                                      readAgentDMs: { _ in read = true; return nil },
                                                      marker: { _ in Self.marker }, clientProxy: ClientProxyMock(.init(userID: Self.me)))

        #expect(change.newThreadAgent == Self.agent)
        #expect(!read)
    }

    /// The person's own thread: it opens, with the marker for that origin.
    @Test
    func theOwnThreadOpensFromTheChange() async {
        let dm = Self.room(id: Self.origin.roomID, isDirect: true, others: [Self.member(Self.agent)], root: .success(Self.ownRoot))
        let change = await SpiralAppPostOrigin.change(origin: Self.origin, readAgents: { [Self.agentItem(Self.agent)] }, readAgentDMs: { _ in Self.agentDMs },
                                                      marker: { $0 == Self.origin ? Self.marker : nil }, clientProxy: Self.client(with: dm))

        #expect(change.threadRoot == "$root")
        #expect(dm.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedArguments?.content == Self.marker)
    }

    // MARK: - The agent DMs

    /// Each agent's owner DM from its read model: the one held, else one read now; an agent without one is left out.
    @Test
    func theAgentDMsComeFromTheReadModelsHeldOrRead() async throws {
        let agents = [Self.agentItem(Self.agent), Self.agentItem("@agent-acme-1:spiral.md"), Self.agentItem("@agent-acme-2:spiral.md")]
        var reads: [String] = []
        let dms = await SpiralAppPostOrigin.agentDMs(of: agents,
                                                     held: { $0 == Self.agent ? Self.readModel(Self.agent, ownerDM: "!dm:spiral.md") : nil },
                                                     read: { agentID in
                                                         reads.append(agentID)
                                                         return .success(Self.readModel(agentID, ownerDM: agentID == "@agent-acme-1:spiral.md" ? "!acme:spiral.md" : nil))
                                                     })

        let got = try #require(dms)
        #expect(got == [SpiralPostAgentDm(agentUserId: Self.agent, ownerDmRoomId: "!dm:spiral.md"),
                        SpiralPostAgentDm(agentUserId: "@agent-acme-1:spiral.md", ownerDmRoomId: "!acme:spiral.md")])
        #expect(reads == ["@agent-acme-1:spiral.md", "@agent-acme-2:spiral.md"], "only the read models not held are read")
    }

    /// A read model that can't be read is no answer, never an agent without a DM.
    @Test
    func aFailedReadModelReadIsNoAnswer() async {
        let dms = await SpiralAppPostOrigin.agentDMs(of: [Self.agentItem(Self.agent)],
                                                     held: { _ in nil },
                                                     read: { _ in .failure(.transport(underlying: URLError(.notConnectedToInternet))) })

        #expect(dms == nil)
    }

    // MARK: - Helpers

    private static func member(_ userID: String, _ membership: MembershipState = .join) -> RoomMemberProxyMock {
        RoomMemberProxyMock(with: .init(userID: userID, membership: membership))
    }

    /// A joined room with the person and `others`, whose root read gives `root`.
    private static func room(id: String,
                             isDirect: Bool,
                             others: [RoomMemberProxyMock],
                             root: Result<String, SpiralRawEventError> = .failure(.unavailable)) -> JoinedRoomProxyMock {
        let room = JoinedRoomProxyMock(.init(id: id, isDirect: isDirect, members: [member(me)] + others, ownUserID: me))
        room.spiralRawEventEventIDReturnValue = root
        room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .success("$marker")
        return room
    }

    private static func agentItem(_ userID: String) -> AgentPickerItem {
        AgentPickerItem(agentID: userID, matrixUserID: userID, displayName: "Agent", activeToolCount: 0)
    }

    /// An agent's read model, its id its Matrix ID, with the owner DM `ownerDM`.
    private static func readModel(_ userID: String, ownerDM: String?) -> AgentReadModel {
        AgentReadModel(agentID: userID, matrixUserID: userID, displayName: "Agent", avatarMXC: nil, kind: "personal_assistant",
                       visibility: "private", lifecycleState: "active", organizationID: "org-1", roomCount: 1, activeToolCount: 0,
                       configVersionNumber: 1, persona: nil, ownerDMReachable: true, ownerDMRoomID: ownerDM)
    }

    private static func client(with room: JoinedRoomProxyMock) -> ClientProxyMock {
        let client = ClientProxyMock(.init(userID: me))
        client.roomForIdentifierClosure = { identifier in identifier == room.id ? .joined(room) : nil }
        return client
    }
}

private extension SpiralAppPostOriginRoute {
    var thread: (dm: JoinedRoomProxyMock, rootEventID: String)? {
        guard case .thread(let dm, let root) = self, let mock = dm as? JoinedRoomProxyMock else { return nil }
        return (mock, root)
    }

    var isNoOrigin: Bool {
        if case .noOrigin = self { true } else { false }
    }
}

private extension SpiralAppPostChange {
    var isFailed: Bool {
        if case .failed = self { true } else { false }
    }

    var isNoAgent: Bool {
        if case .noAgent = self { true } else { false }
    }

    var newThreadAgent: String? {
        if case .newThread(let agent) = self { agent.matrixUserID } else { nil }
    }

    var threadRoot: String? {
        if case .thread(_, let root) = self { root } else { nil }
    }
}
