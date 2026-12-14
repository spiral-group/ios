//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: the Agents tab (decision 289, contract § 5 "Agents", § 7;
// 1.0.4 R1). The session's one copy of what the Agents tab reads: the spaces
// and their agent cards, an agent's detail, activity, usage, blocks and queue,
// what waits for the owner (the badge and the hub), public profiles, a room's
// tools, the AI consent and an agent's edit limits. Every Agents screen renders
// from here and holds only ids and its own UI state, so a change shows on
// every screen holding the item. Nothing here is kept on disk.
//
// The rules are spiral-platform's (`SpiralAgentsCore`, the SDK's platform
// sync): what a sync change marks stale, what is read again and when, the
// retries, and whether an answer may be written over what is held. This store
// holds the values the core never sees, performs the reads it asks for with
// the app's REST service, and writes each answer as the core's verdict says.
//

import Foundation
import MatrixRustSDK
import Observation

/// What the Agents tab reads, named by what a sync change says to read again.
nonisolated enum AgentsResource: Hashable, CustomStringConvertible {
    /// The spaces and every space's agent cards.
    case spaces
    /// One agent's read model, rooms and pending verifications.
    case agent(agentID: String)
    case activity(agentID: String, filter: ActionOutcomeFilter)
    case usage(agentID: String)
    case blocks(agentID: String)
    case outreach(agentID: String, status: OutreachTargetStatus?)
    /// What waits for the owner and the visitors' entries: the badges and the hub's top.
    case needsAction
    /// The hub's activity, every agent's.
    case hubActivity
    case publicProfile(userID: String)
    case roomTools(roomID: String)
    case toolsCatalog(agentID: String, roomID: String)
    /// The person's AI consent. No sync kind names it: a control that writes it reads it first (`reread`).
    case aiConsent
    /// What an agent's edit form may hold. No sync kind names it either: the limits belong to the agent's kind.
    case editSchema(agentID: String)
    /// One approval, as its open card shows it: the card reads it (`showApproval`).
    case approval(approvalID: String)

    var isAgent: Bool {
        if case .agent = self { true } else { false }
    }

    /// Ids only, never an MXID (a log line).
    var description: String {
        switch self {
        case .spaces: "spaces"
        case .agent(let agentID): "agent \(agentID)"
        case .activity(let agentID, let filter): "activity \(agentID) \(filter.rawValue)"
        case .usage(let agentID): "usage \(agentID)"
        case .blocks(let agentID): "blocks \(agentID)"
        case .outreach(let agentID, _): "outreach \(agentID)"
        case .needsAction: "needs action"
        case .hubActivity: "hub activity"
        case .publicProfile: "a public profile"
        case .roomTools(let roomID): "room tools \(roomID)"
        case .toolsCatalog(let agentID, let roomID): "tools catalog \(agentID) \(roomID)"
        case .aiConsent: "AI consent"
        case .editSchema(let agentID): "edit schema \(agentID)"
        case .approval(let approvalID): "approval \(approvalID)"
        }
    }

    /// The page a first read asks for; `nil` for a resource that is not paged.
    var pageSize: Int? {
        switch self {
        case .activity, .hubActivity: 25
        case .blocks: 50
        default: nil
        }
    }
}

/// The spaces as last read. A space whose read failed keeps what was read of it before.
nonisolated struct AgentsSpaces: Equatable {
    let directory: AgentSpacesDirectory
    /// By space id; a space missing here has never been read.
    let details: [String: AgentSpaceDetail]
    /// The spaces whose last read failed; what `details` holds of one is older than the directory.
    let failedSpaceIDs: Set<String>

    /// Every listed space answered its last read and no assistant is being set up,
    /// so an agent that isn't here is not the person's.
    var isComplete: Bool {
        failedSpaceIDs.isEmpty && directory.provisioningStatus != .inProgress
    }

    /// The agent's card, from whichever space holds it.
    func card(agentID: String) -> AgentSpaceAgentCard? {
        for space in directory.spaces {
            if let card = details[space.orgID]?.agents.first(where: { $0.agentID == agentID }) {
                return card
            }
        }
        return nil
    }

    /// The company whose space holds the agent, as the Agents tab names it on the agent's screen; `nil` for the
    /// Personal space.
    func companyName(agentID: String) -> String? {
        directory.spaces.first { space in
            space.kind == .company && details[space.orgID]?.agents.contains { $0.agentID == agentID } == true
        }?.displayName
    }

    /// Every agent's card by id.
    var cards: [String: AgentSpaceAgentCard] {
        var cards: [String: AgentSpaceAgentCard] = [:]
        for detail in details.values {
            for card in detail.agents {
                cards[card.agentID] = card
            }
        }
        return cards
    }
}

extension AgentSpacesDirectory {
    /// The spaces the app reads and shows. With `SpiralFeatures.companySpaces` off (396), no company: one an older
    /// account still has is neither read nor listed, so its agents open nowhere.
    nonisolated var shown: AgentSpacesDirectory {
        guard !SpiralFeatures.companySpaces else { return self }
        return AgentSpacesDirectory(spaces: spaces.filter { $0.kind != .company }, provisioningStatus: provisioningStatus)
    }
}

/// Whose an agent is. Only a complete read says it isn't the person's: a space that failed may hold it.
nonisolated enum AgentOwnership: Equatable {
    case own(AgentSpaceAgentCard)
    case someoneElses
    /// `isReading`: an answer is on its way, the first or a retry's. Otherwise what was read can't say: a read failed,
    /// which the store retries, or an assistant is being set up, which a sync change ends.
    case unknown(isReading: Bool)
}

/// One agent as its screen reads it.
nonisolated struct AgentsAgentDetail: Equatable {
    let readModel: AgentReadModel
    let rooms: [AgentRoomEntry]
    /// `nil` until a read of them succeeded: a failed one keeps the last.
    let pendingVerifications: [VerificationSummary]?
}

/// A value of the store, by the kind of what was read.
nonisolated enum AgentsValue: Equatable {
    case spaces(AgentsSpaces)
    case agent(AgentsAgentDetail)
    case activity(AgentActivityPage)
    case usage(AgentUsage)
    case blocks(AgentBlockedContactsPage)
    case outreach([OutreachQueueEntry])
    case needsAction(NotificationsSnapshot)
    case hubActivity(AgentActivityPage)
    case publicProfile(UserProfileView)
    case roomTools(RoomToolsView)
    case toolsCatalog(ToolsCatalogView)
    case aiConsent(AIConsent)
    case editSchema(AgentEditSchema)
    /// An approval card read itself; its value is the card's.
    case approval

    var spaces: AgentsSpaces? {
        if case .spaces(let value) = self { value } else { nil }
    }

    var agent: AgentsAgentDetail? {
        if case .agent(let value) = self { value } else { nil }
    }

    var activity: AgentActivityPage? {
        if case .activity(let value) = self { value } else { nil }
    }

    var usage: AgentUsage? {
        if case .usage(let value) = self { value } else { nil }
    }

    var blocks: AgentBlockedContactsPage? {
        if case .blocks(let value) = self { value } else { nil }
    }

    var outreach: [OutreachQueueEntry]? {
        if case .outreach(let value) = self { value } else { nil }
    }

    var needsAction: NotificationsSnapshot? {
        if case .needsAction(let value) = self { value } else { nil }
    }

    var hubActivity: AgentActivityPage? {
        if case .hubActivity(let value) = self { value } else { nil }
    }

    var publicProfile: UserProfileView? {
        if case .publicProfile(let value) = self { value } else { nil }
    }

    var roomTools: RoomToolsView? {
        if case .roomTools(let value) = self { value } else { nil }
    }

    var toolsCatalog: ToolsCatalogView? {
        if case .toolsCatalog(let value) = self { value } else { nil }
    }

    var aiConsent: AIConsent? {
        if case .aiConsent(let value) = self { value } else { nil }
    }

    var editSchema: AgentEditSchema? {
        if case .editSchema(let value) = self { value } else { nil }
    }
}

/// Where a resource stands for a screen.
nonisolated enum AgentsReadState<Value> {
    /// Nothing to show yet; a read is on its way or about to start.
    case loading
    case loaded(Value)
    /// Nothing to show: the last read failed. Never "nothing there".
    case failed(AgentPlatformError)
}

@Observable
final class AgentsStore {
    @ObservationIgnored let service: AgentPlatformServiceProtocol
    @ObservationIgnored private let core: SpiralAgentsCoreProtocol

    private(set) var values: [AgentsResource: AgentsValue] = [:]
    /// Moves whenever the core's side of what screens render may have changed (a read starts or ends, a failure,
    /// the line at the top): `observe` follows it with the values.
    private var revision = 0
    private(set) var syncStatus: PlatformSyncStatus?

    /// Why the last read of a resource failed, as the service said it; shown while the core holds a failure for it.
    @ObservationIgnored private var errors: [AgentsResource: AgentPlatformError] = [:]
    /// The waits before a retry, by the core's ticket.
    @ObservationIgnored private var retries: [UInt64: Task<Void, Never>] = [:]
    /// Open approval cards, which read their approval themselves.
    @ObservationIgnored private var approvalReaders: [String: [ObjectIdentifier: @MainActor @Sendable () async -> Bool]] = [:]
    @ObservationIgnored private var statusSubscription: TaskHandle?
    /// Who shows what, for `isShown`; the core keeps its own count.
    @ObservationIgnored private var shownBy: [AgentsResource: Set<ObjectIdentifier>] = [:]
    /// The reads running now, for tests to wait on.
    @ObservationIgnored private(set) var readTasks: [UUID: Task<Void, Never>] = [:]
    /// The core's side of what screens render, for every resource anyone looks at or waits on: `revision` moves only
    /// when it changes, so observers don't render again for nothing (review O3).
    @ObservationIgnored private var renderedCoreSide: [AgentsResource: CoreSide] = [:]
    /// Resources a `reread` or `readAgentDetail` waits on, counted.
    @ObservationIgnored private var waitedOn: [AgentsResource: Int] = [:]
    /// 1.0.4 (dev walk 2026-12-07): the reads of tools catalogues running now, every one of them, which the agent's join
    /// in their room may wake.
    @ObservationIgnored private var roomKindWaits: [AgentsResource: [ObjectIdentifier: RoomKindWait]] = [:]
    /// Of those reads, the ones the platform said wait for the agent to join the room.
    @ObservationIgnored private var waitingForTheAgent: [AgentsResource: Set<ObjectIdentifier>] = [:]
    /// The agents joined to each room as the room last said, by Matrix ID; a room is here once the room has said.
    @ObservationIgnored private var joinedAgentsByRoom: [String: Set<String>] = [:]

    init(service: AgentPlatformServiceProtocol, core: SpiralAgentsCoreProtocol) {
        self.service = service
        self.core = core
        statusSubscription = try? core.subscribe(view: .status, listener: AgentsChangeListener { [weak self] in self?.coreChanged() })
        syncStatus = core.status().map(PlatformSyncStatus.init)
    }

    /// Calls `onChange` after changes to what screens render, coalesced per
    /// turn of the main actor, for as long as it answers `true` (its owner lives).
    func observe(_ onChange: @escaping @MainActor @Sendable () -> Bool) {
        withObservationTracking {
            _ = values
            _ = revision
            _ = syncStatus
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, onChange() else { return }
                observe(onChange)
            }
        }
    }

    // MARK: - Reads

    func value(_ resource: AgentsResource) -> AgentsValue? {
        values[resource]
    }

    /// Why the last read of each resource failed, for those whose last read failed.
    var failures: [AgentsResource: AgentPlatformError] {
        _ = revision
        return errors.filter { core.failure(resource: $0.key.spiral) != nil }
    }

    func readState<Value>(_ resource: AgentsResource, _ extract: (AgentsValue) -> Value?) -> AgentsReadState<Value> {
        _ = revision
        if let value = values[resource].flatMap(extract) {
            return .loaded(value)
        }
        if core.failure(resource: resource.spiral) != nil {
            return .failed(errors[resource] ?? .serverError(status: 0))
        }
        return .loading
    }

    /// 1.0.4 (dev walk 2026-12-07): a read of it waits for the agent to join the room ("the agent has not joined this
    /// room yet"), so a screen says the agent is joining rather than loading.
    func isWaitingForTheAgentToJoin(_ resource: AgentsResource) -> Bool {
        _ = revision
        return waitingForTheAgent[resource]?.isEmpty == false
    }
    
    /// The agents joined to `roomID`, as the room says now (Matrix IDs). A read of an agent's catalogue for the room that
    /// waits for it wakes when the room shows that agent joined: newly, or already there in the room's first word. Another
    /// agent's join wakes nothing, nor does an agent the room showed joined before (a member list published twice). A read
    /// that starts later asks what the room said last itself (`isJoined`).
    func roomAgentsChanged(roomID: String, joined: Set<String>) {
        let before = joinedAgentsByRoom.updateValue(joined, forKey: roomID)
        let newcomers = before.map { joined.subtracting($0) } ?? []
        for (resource, waits) in roomKindWaits {
            guard case .toolsCatalog(let agentID, roomID) = resource else { continue }
            let wakes = if let matrixUserID = matrixUserID(ofAgent: agentID, inRoom: roomID) {
                newcomers.contains(matrixUserID) || (before == nil && joined.contains(matrixUserID))
            } else {
                // Reached only with neither a spaces card nor a `roomTools` entry for the agent: any agent's join wakes the
                // read, but not an agent already in the room's first word (it may be another agent while this one still
                // joins); otherwise the read's `Retry-After`, at most 5 s, is the bound.
                !newcomers.isEmpty
            }
            if wakes {
                waits.values.forEach { $0.agentJoined() }
            }
        }
    }
    
    /// The room's tools flow ended: what the room said of its agents goes with it. Kept, it would be a list no one updates,
    /// and a later read would take an agent it shows for one joined now and spend its one wake on a quick round; the next
    /// flow's first word is again who is there.
    func roomAgentsUnwatched(roomID: String) {
        joinedAgentsByRoom[roomID] = nil
    }
    
    /// This server's agents joined in a room's member list, or `nil` while the list isn't read yet (empty: a joined room
    /// has at least the person), so a list read in two steps doesn't make the agents in it look newly joined. An agent of
    /// another server is a stranger here (`SpiralAgentID.isLocalAgent`): its join wakes no read of our agents.
    nonisolated static func joinedAgents(in members: [(userID: String, isJoined: Bool)], ownUserID: String) -> Set<String>? {
        guard !members.isEmpty else { return nil }
        return Set(members.filter { $0.isJoined && SpiralAgentID.isLocalAgent($0.userID, ownUserID: ownUserID) }.map(\.userID))
    }
    
    /// The agent's Matrix ID: its card's, or the room's tools read's.
    private func matrixUserID(ofAgent agentID: String, inRoom roomID: String) -> String? {
        if let card = spaces?.cards[agentID] {
            return card.matrixUserID
        }
        if case .roomTools(let view)? = values[.roomTools(roomID: roomID)] {
            return view.agents.first { $0.agentID == agentID }?.matrixUserID
        }
        return nil
    }
    
    private func isJoined(agentID: String, roomID: String) -> Bool {
        guard let joined = joinedAgentsByRoom[roomID], let matrixUserID = matrixUserID(ofAgent: agentID, inRoom: roomID) else { return false }
        return joined.contains(matrixUserID)
    }
    
    var spaces: AgentsSpaces? {
        if case .spaces(let spaces)? = values[.spaces] { spaces } else { nil }
    }

    /// The card as the spaces last read it, so a header follows the list.
    func card(agentID: String) -> AgentSpaceAgentCard? {
        spaces?.card(agentID: agentID)
    }

    /// The owner's card of the agent with this Matrix ID, as the spaces last read it.
    func card(matrixUserID: String) -> AgentSpaceAgentCard? {
        spaces?.cards.values.first { $0.matrixUserID == matrixUserID }
    }

    /// The id of the agent with this Matrix ID whose DM can't reach the person, as its screen last read it
    /// (`owner_dm_reachable` false). `nil` once a read or a re-invite says it does, and for an agent with no detail held.
    func agentIDWithUnreachableOwnerDM(matrixUserID: String) -> String? {
        values.values.lazy
            .compactMap(\.agent?.readModel)
            .first { $0.matrixUserID == matrixUserID && !$0.ownerDMReachable }?
            .agentID
    }

    /// The agent with this Matrix ID whose owner DM reaches the person and has a room, as its screen last read it
    /// (`owner_dm_reachable` true, `owner_dm_room_id` set — only the person the agent acts for reads a room).
    func heldOwnerDM(matrixUserID: String) -> (agentID: String, roomID: String)? {
        values.values.lazy
            .compactMap(\.agent?.readModel)
            .compactMap { readModel in
                guard readModel.matrixUserID == matrixUserID, readModel.ownerDMReachable, let roomID = readModel.ownerDMRoomID else { return nil }
                return (readModel.agentID, roomID)
            }
            .first
    }

    /// The agent's page as a read made now answers it, waiting at most `timeout`: a read on its way answers for this one
    /// too, unless the person's own write since makes that read drop its answer; then the read after it answers (the
    /// core's `read_fresh`). What is held answers only when the read fails, runs out or is cancelled; `nil` with nothing
    /// held then, or once the agent is gone. For «Message» on the person's own agent, which must not trust a held
    /// `owner_dm_reachable`: the backend doesn't tell the app when the person leaves the owner DM (2026-11-30).
    func readAgentDetail(agentID: String, waitingAtMost timeout: Duration) async -> AgentsAgentDetail? {
        let resource = AgentsResource.agent(agentID: agentID)
        waitedOn[resource, default: 0] += 1
        defer { endWait(on: resource) }
        core.readFresh(resource: resource.spiral)
        coreChanged()
        await wait(atMost: timeout) { [core] in !core.isReading(resource: resource.spiral) }
        return values[resource]?.agent
    }

    /// Whose the agent with this Matrix ID is. A card stands for what a read said, also after a later failure;
    /// no card is only an answer when nothing failed.
    func ownership(matrixUserID: String) -> AgentOwnership {
        if let card = card(matrixUserID: matrixUserID) {
            return .own(card)
        }
        let isReading = core.isReading(resource: AgentsResource.spaces.spiral)
        let hasFailed = core.failure(resource: AgentsResource.spaces.spiral) != nil
        guard let spaces else {
            return .unknown(isReading: isReading || !hasFailed)
        }
        return spaces.isComplete && !hasFailed ? .someoneElses : .unknown(isReading: isReading)
    }

    /// Whose the agent is once an answer on its way has come, waiting at most `timeout` (1.0.4 defect 5): a read of the
    /// spaces, or the person's assistant being set up, which a sync change ends with a read. A failed read answers at
    /// once, and a wait that runs out answers what is known then. With nothing read and nothing reading, it reads.
    /// A cancelled wait (the session signed out) ends at once and answers what is known then.
    func ownership(matrixUserID: String, waitingAtMost timeout: Duration) async -> AgentOwnership {
        let spaces = AgentsResource.spaces.spiral
        if values[.spaces] == nil, core.failure(resource: spaces) == nil, !core.isReading(resource: spaces) {
            core.refresh(resource: spaces)
            coreChanged()
        }
        await wait(atMost: timeout) { [weak self] in
            self.map { !$0.isOwnershipOnItsWay(matrixUserID: matrixUserID) } ?? true
        }
        return ownership(matrixUserID: matrixUserID)
    }

    /// Whether an answer to whose the agent is is on its way, so `ownership(matrixUserID:waitingAtMost:)` would wait.
    func isOwnershipOnItsWay(matrixUserID: String) -> Bool {
        switch ownership(matrixUserID: matrixUserID) {
        case .unknown(isReading: true):
            true
        case .unknown(isReading: false):
            // Only an assistant being set up is on its way; a space that failed is a failed read.
            core.failure(resource: AgentsResource.spaces.spiral) == nil
                && spaces.map { $0.failedSpaceIDs.isEmpty && $0.directory.provisioningStatus == .inProgress } == true
        case .own, .someoneElses:
            false
        }
    }

    /// Returns once `isDone` holds, after `timeout`, or at the wait's cancellation; `isDone` is asked again after
    /// every change of what screens render.
    private func wait(atMost timeout: Duration, until isDone: @escaping @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !Task.isCancelled, !isDone() {
            let left = ContinuousClock.now.duration(to: deadline)
            guard left > .zero else { return }
            await nextChange(waitingAtMost: left)
        }
    }

    /// Returns after the next change of what screens render, `timeout`, or the wait's cancellation.
    private func nextChange(waitingAtMost timeout: Duration) async {
        let waiter = ChangeWaiter()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                waiter.continuation = continuation
                observe { waiter.resume(); return false }
                waiter.timer = Task {
                    try? await Task.sleep(for: timeout)
                    waiter.resume()
                }
            }
        } onCancel: {
            Task { @MainActor in waiter.resume() }
        }
    }

    /// The person's consent as last read or written; `nil` before either.
    var aiConsent: AIConsent? {
        values[.aiConsent]?.aiConsent
    }

    /// What waits for the owner, as last read; `nil` before a read succeeded (never a made-up `0`).
    var needsAction: [NeedsActionItem]? {
        if case .needsAction(let snapshot)? = values[.needsAction] { snapshot.needsAction } else { nil }
    }

    var visitorMessages: [VisitorMessage]? {
        if case .needsAction(let snapshot)? = values[.needsAction] { snapshot.visitorMessages } else { nil }
    }

    func isStale(_ resource: AgentsResource) -> Bool {
        core.isStale(resource: resource.spiral)
    }

    /// A read of it is on its way (asked for; its effect may not have reached the store yet).
    func isReading(_ resource: AgentsResource) -> Bool {
        core.isReading(resource: resource.spiral)
    }

    // MARK: - What is shown

    /// `owner` shows `resource`: it is read now when nothing was read, or it went stale meanwhile.
    func show(_ resource: AgentsResource, by owner: AnyObject) {
        shownBy[resource, default: []].insert(ObjectIdentifier(owner))
        core.show(resource: resource.spiral, owner: Self.owner(owner))
        coreChanged()
    }

    func stopShowing(_ resource: AgentsResource, by owner: AnyObject) {
        shownBy[resource]?.remove(ObjectIdentifier(owner))
        if shownBy[resource]?.isEmpty == true {
            shownBy[resource] = nil
        }
        core.stopShowing(resource: resource.spiral, owner: Self.owner(owner))
    }

    /// A screen shows it now.
    func isShown(_ resource: AgentsResource) -> Bool {
        shownBy[resource] != nil
    }

    /// A read the core asked for hasn't answered: one the store runs, or one of a shown resource (or of what waits)
    /// whose effect is still on its way here — the core's effects come over the sync's task, then the main queue.
    var hasReadsOnTheirWay: Bool {
        !readTasks.isEmpty
            || core.isReading(resource: AgentsResource.needsAction.spiral)
            || shownBy.keys.contains { core.isReading(resource: $0.spiral) }
    }

    /// An open approval card: `reread` reads the card again (`true` once read) when the core says so — its own
    /// `approval.changed`, a lost position, or a resumed stream after a read of it failed.
    func showApproval(_ approvalID: String, by owner: AnyObject, reread: @escaping @MainActor @Sendable () async -> Bool) {
        approvalReaders[approvalID, default: [:]][ObjectIdentifier(owner)] = reread
        show(.approval(approvalID: approvalID), by: owner)
    }

    func stopShowingApproval(_ approvalID: String, by owner: AnyObject) {
        approvalReaders[approvalID]?[ObjectIdentifier(owner)] = nil
        if approvalReaders[approvalID]?.isEmpty == true {
            approvalReaders[approvalID] = nil
        }
        stopShowing(.approval(approvalID: approvalID), by: owner)
    }

    /// Reads it now (Retry, or after the person's own write) and returns once
    /// it is read; a read on its way is followed by one more, which this waits for.
    func reread(_ resource: AgentsResource) async {
        waitedOn[resource, default: 0] += 1
        defer { endWait(on: resource) }
        core.reread(resource: resource.spiral)
        coreChanged()
        await wait(atMost: .seconds(3600)) { [core] in !core.isReading(resource: resource.spiral) }
    }

    private func endWait(on resource: AgentsResource) {
        waitedOn[resource, default: 1] -= 1
        if waitedOn[resource] == 0 {
            waitedOn[resource] = nil
        }
    }

    /// A screen came into view, or the person tapped Retry: what it shows is read unless a read is on its way, so
    /// what the person looks at follows a change the stream didn't bring.
    func refresh(_ resource: AgentsResource) {
        core.refresh(resource: resource.spiral)
        coreChanged()
    }

    /// Reads it by a request that leaves after this call, one more after a read on its way, without waiting: for a
    /// screen that the read on its way doesn't answer (a second approval card opened while the first one's read runs).
    func readOnceMore(_ resource: AgentsResource) {
        core.reread(resource: resource.spiral)
        coreChanged()
    }

    /// The next page of a paged list, after what is held. `false` when it could not be read.
    @discardableResult
    func loadMore(_ resource: AgentsResource) async -> Bool {
        guard let pageSize = resource.pageSize, let value = values[resource] else { return false }
        switch (resource, value) {
        case (.activity(let agentID, let filter), .activity(let page)):
            guard let cursor = page.nextCursor else { return true }
            switch await service.listAgentActivity(agentID: agentID, filter: filter, cursor: cursor, limit: pageSize) {
            case .success(let next):
                append(next, to: resource) { .activity($0) } extract: { if case .activity(let page) = $0 { page } else { nil } }
                return true
            case .failure(let error):
                MXLog.error("Could not read more of \(resource): \(error)")
                return false
            }
        case (.hubActivity, .hubActivity(let page)):
            guard let cursor = page.nextCursor else { return true }
            switch await service.fetchNotifications(activityCursor: cursor, limit: pageSize) {
            case .success(let snapshot):
                let next = AgentActivityPage(items: snapshot.activity, nextCursor: snapshot.nextActivityCursor)
                append(next, to: resource) { .hubActivity($0) } extract: { if case .hubActivity(let page) = $0 { page } else { nil } }
                return true
            case .failure(let error):
                MXLog.error("Could not read more of \(resource): \(error)")
                return false
            }
        case (.blocks(let agentID), .blocks(let page)):
            guard let cursor = page.nextCursor else { return true }
            switch await service.listBlockedContacts(agentID: agentID, cursor: cursor, limit: pageSize) {
            case .success(let next):
                guard case .blocks(let current)? = values[resource] else { return true }
                // An unblock while the page was out may have removed a row; a person already held is never held twice.
                let held = Set(current.blocks.map(\.contactMXID))
                let blocks = current.blocks + next.blocks.filter { !held.contains($0.contactMXID) }
                values[resource] = .blocks(AgentBlockedContactsPage(blocks: blocks, nextCursor: next.nextCursor))
                core.setRows(resource: resource.spiral, rows: UInt32(blocks.count))
                return true
            case .failure(let error):
                MXLog.error("Could not read more of \(resource): \(error)")
                return false
            }
        default:
            return false
        }
    }

    /// The person unblocked someone: the row goes at once, before the stream says so.
    func removeBlock(of contactMXID: String, agentID: String) {
        let resource = AgentsResource.blocks(agentID: agentID)
        guard case .blocks(let page)? = values[resource] else { return }
        let blocks = page.blocks.filter { $0.contactMXID != contactMXID }
        values[resource] = .blocks(AgentBlockedContactsPage(blocks: blocks, nextCursor: page.nextCursor))
        core.setRows(resource: resource.spiral, rows: UInt32(blocks.count))
    }

    /// Opening the hub is the "seen" gesture (decision 8); nothing shown counts unseen, so nothing changes here.
    func markNotificationsSeen() async {
        switch await service.markNotificationsSeen() {
        case .success:
            MXLog.info("The notifications' last-seen marker moved")
        case .failure(let error):
            MXLog.error("Could not move the notifications' last-seen marker: \(error)")
        }
    }

    // MARK: - Writes

    /// The person's own edit of an agent (S5): the server's answer shows at once on every screen holding the agent,
    /// the Agents tab's row included, before the stream says so. Its rooms and verifications stay as read; the
    /// agent and the spaces are read again (the core's `own_edit`), so what the answer doesn't carry follows, and a
    /// read on its way that left before the edit doesn't put the older copy back.
    func agentEdited(_ readModel: AgentReadModel) {
        let agentResource = AgentsResource.agent(agentID: readModel.agentID)
        let hasCard = spaces?.card(agentID: readModel.agentID) != nil
        core.ownEdit(agent: readModel.agentID, hasCard: hasCard, writer: OwnEditWriter { [weak self] edit in
            guard let self else { return }
            if edit.writeAgent, case .agent(let detail)? = values[agentResource] {
                values[agentResource] = .agent(AgentsAgentDetail(readModel: readModel, rooms: detail.rooms,
                                                                 pendingVerifications: detail.pendingVerifications))
            }
            if edit.writeCard, case .spaces(let spaces)? = values[.spaces] {
                let details = spaces.details.mapValues { detail in
                    AgentSpaceDetail(orgID: detail.orgID, name: detail.name, kind: detail.kind, avatarMXC: detail.avatarMXC,
                                     industry: detail.industry, website: detail.website,
                                     agents: detail.agents.map { $0.agentID == readModel.agentID ? $0.edited(readModel) : $0 })
                }
                values[.spaces] = .spaces(AgentsSpaces(directory: spaces.directory, details: details, failedSpaceIDs: spaces.failedSpaceIDs))
            }
        })
        coreChanged()
    }

    /// AGENT-PLATFORM (1.0.4, the owner-left banner): the platform invited the person back into their DM with the
    /// agent, which makes `owner_dm_reachable` `true` at once on the server. Every screen holding the agent reads it
    /// reachable at once, before the stream's `agent.updated` re-read says so, and in `roomID` when the platform named
    /// the room (a repair may move the owner DM to a new one); its rooms and verifications stay as read. An agent the
    /// store holds no detail of gets none made up (the core's `own_write`).
    func ownerDMInvited(agentID: String, roomID: String? = nil) {
        let agentResource = AgentsResource.agent(agentID: agentID)
        guard values[agentResource]?.agent != nil else { return }
        _ = core.ownWrite(resource: agentResource.spiral, writer: OwnWriteWriter { [weak self] in
            guard let self, case .agent(let detail)? = values[agentResource] else { return }
            var readModel = detail.readModel
            readModel.ownerDMReachable = true
            if let roomID {
                readModel.ownerDMRoomID = roomID
            }
            values[agentResource] = .agent(AgentsAgentDetail(readModel: readModel, rooms: detail.rooms, pendingVerifications: detail.pendingVerifications))
        })
        coreChanged()
    }

    /// Records the person's decision, and every reader follows what the server answers. A write
    /// that failed may still have landed, so what is held is read again.
    func setAIConsent(granted: Bool) async -> Result<AIConsent, AgentPlatformError> {
        let result = await service.setAIConsent(granted: granted)
        switch result {
        case .success(let consent):
            core.consentWritten(writer: ConsentWriter { [weak self] in
                self?.values[.aiConsent] = .aiConsent(consent)
            })
        case .failure:
            core.consentWriteFailed()
        }
        coreChanged()
        return result
    }

    // MARK: - What the core asks for

    /// The core's effects, in order, on the main actor.
    func perform(_ effects: [SpiralAgentsEffect]) {
        for effect in effects {
            switch effect {
            case .read(let resource, let ticket, let limit):
                guard let resource = AgentsResource(resource) else {
                    // Newer than this build: nothing here reads it.
                    core.finish(ticket: ticket, outcome: .failed(code: "unknown_resource"), hasNeedsAction: false, writer: AnswerWriter { _ in })
                    continue
                }
                read(resource, ticket: ticket, limit: limit.map(Int.init))
            case .retry(_, let ticket, let afterMs):
                retries[ticket] = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(Int(clamping: afterMs)))
                    guard !Task.isCancelled, let self else { return }
                    retries[ticket] = nil
                    core.retryDue(ticket: ticket)
                    coreChanged()
                }
            case .cancelRetry(_, let ticket):
                retries.removeValue(forKey: ticket)?.cancel()
            }
        }
        coreChanged()
    }

    private func read(_ resource: AgentsResource, ticket: UInt64, limit: Int?) {
        let id = UUID()
        readTasks[id] = Task { [weak self] in
            defer { self?.readTasks[id] = nil }
            guard let self else { return }
            let answer = await fetchWaitingForTheAgent(resource, limit: limit)
            let outcome: SpiralAgentsOutcome
            switch answer.result {
            case .success(let value):
                outcome = answer.isPartial ? .partlyRead : .read(rows: UInt32(value.rows))
            case .failure(.notFound) where resource.isAgent:
                // Deleted elsewhere: an answer, not a read to try again. What was shown of it goes.
                MXLog.info("\(resource) is gone")
                errors[resource] = .notFound
                outcome = .notFound
            case .failure(let error):
                // What is shown stays; the core says when it is read again.
                MXLog.error("Could not read \(resource): \(error)")
                errors[resource] = error
                // One retry layer: a 503 the service retried (`AgentPlatformService.isRoomKindUnread`) isn't retried again.
                outcome = Self.wasRetriedByTheService(resource, error) ? .failedAfterRetries(code: error.spiralCode) : .failed(code: error.spiralCode)
            }
            core.finish(ticket: ticket, outcome: outcome, hasNeedsAction: answer.needsAction != nil, writer: AnswerWriter { [weak self] verdict in
                guard let self else { return }
                if verdict.gone {
                    values[resource] = nil
                } else if verdict.write, case .success(let value) = answer.result, values[resource] != value {
                    values[resource] = value
                }
                if verdict.writeNeedsAction, let needsAction = answer.needsAction, values[.needsAction] != needsAction {
                    values[.needsAction] = needsAction
                }
            })
            coreChanged()
        }
    }

    /// A tools catalogue is read with a `RoomKindWait` around it, so its 503 waits for the agent's join and says so.
    private func fetchWaitingForTheAgent(_ resource: AgentsResource, limit: Int?) async -> Answer {
        guard case .toolsCatalog(let agentID, let roomID) = resource else {
            return await fetch(resource, limit: limit)
        }
        var id: ObjectIdentifier?
        let wait = RoomKindWait { [weak self] in
            guard let self, let id, waitingForTheAgent[resource, default: []].insert(id).inserted else { return }
            revision &+= 1
        } isAgentJoined: { [weak self] in
            self?.isJoined(agentID: agentID, roomID: roomID) ?? false
        }
        id = ObjectIdentifier(wait)
        let key = ObjectIdentifier(wait)
        roomKindWaits[resource, default: [:]][key] = wait
        let answer = await RoomKindWait.$current.withValue(wait) {
            await fetch(resource, limit: limit)
        }
        roomKindWaits[resource]?[key] = nil
        if roomKindWaits[resource]?.isEmpty == true {
            roomKindWaits[resource] = nil
        }
        // The answer, a value or a failure, ends this read's joining state together with the core's own change; another
        // read of the catalogue that still waits keeps it.
        waitingForTheAgent[resource]?.remove(key)
        if waitingForTheAgent[resource]?.isEmpty == true {
            waitingForTheAgent[resource] = nil
        }
        return answer
    }
    
    /// The service already tried it again: the tools catalog's 503 waited out `roomKindRetryDelays` (review M1, one
    /// retry layer), so the screen shows the error and its Try again rather than more rounds of the core's waits.
    /// It depends on `AgentPlatformService.isRoomKindUnread`, the service's own test of which failures it retried:
    /// change them together (RoomToolsWireTests pins it with the real service).
    /// An approval card isn't read again on a timer either: a failed re-read keeps the card, and the next read comes
    /// from its `approval.changed`, a resumed stream, the foreground or the card showing again (as before 1.0.4 R1).
    private static func wasRetriedByTheService(_ resource: AgentsResource, _ error: AgentPlatformError) -> Bool {
        switch resource {
        case .toolsCatalog: AgentPlatformService.isRoomKindUnread(error)
        case .approval: true
        default: false
        }
    }

    /// A read's answer: the value, whether part of it failed, and the hub's part of what waits.
    private struct Answer {
        var result: Result<AgentsValue, AgentPlatformError>
        var isPartial = false
        var needsAction: AgentsValue?
    }

    private func fetch(_ resource: AgentsResource, limit: Int?) async -> Answer {
        let limit = limit ?? resource.pageSize ?? 100
        switch resource {
        case .spaces:
            return await fetchSpaces()
        case .agent(let agentID):
            return await Answer(result: fetchAgent(agentID))
        case .activity(let agentID, let filter):
            return await Answer(result: service.listAgentActivity(agentID: agentID, filter: filter, cursor: nil, limit: limit).map(AgentsValue.activity))
        case .usage(let agentID):
            return await Answer(result: service.fetchAgentUsage(agentID: agentID).map(AgentsValue.usage))
        case .blocks(let agentID):
            return await Answer(result: service.listBlockedContacts(agentID: agentID, cursor: nil, limit: limit).map(AgentsValue.blocks))
        case .outreach(let agentID, let status):
            return await Answer(result: service.listOutreachQueue(agentID: agentID, status: status, limit: limit).map(AgentsValue.outreach))
        case .needsAction:
            // The whole needs-action set and the visitors' entries come with any page.
            return await Answer(result: service.fetchNotifications(activityCursor: nil, limit: 1).map { .needsAction($0.needsActionPart) })
        case .hubActivity:
            // The same answer holds the whole needs-action set: the core says whether it may be written.
            let result = await service.fetchNotifications(activityCursor: nil, limit: limit)
            return Answer(result: result.map { .hubActivity(AgentActivityPage(items: $0.activity, nextCursor: $0.nextActivityCursor)) },
                          needsAction: try? result.map { .needsAction($0.needsActionPart) }.get())
        case .publicProfile(let userID):
            return await Answer(result: service.fetchUserProfile(mxid: userID).map(AgentsValue.publicProfile))
        case .roomTools(let roomID):
            return await Answer(result: service.fetchRoomTools(roomID: roomID).map(AgentsValue.roomTools))
        case .toolsCatalog(let agentID, let roomID):
            return await Answer(result: service.fetchToolsCatalog(agentID: agentID, roomID: roomID).map(AgentsValue.toolsCatalog))
        case .aiConsent:
            return await Answer(result: service.fetchAIConsent().map(AgentsValue.aiConsent))
        case .editSchema(let agentID):
            return await Answer(result: service.fetchAgentEditSchema(agentID: agentID).map(AgentsValue.editSchema))
        case .approval(let approvalID):
            // Every card open on it reads itself (two cards of one approval: back and open again while the first
            // read runs, review O1); with no card left there is nothing to read, and the next show reads it.
            guard let readers = approvalReaders[approvalID].map({ Array($0.values) }), !readers.isEmpty else {
                return Answer(result: .failure(.serverError(status: 0)))
            }
            var isRead = true
            for reread in readers where !(await reread()) {
                isRead = false
            }
            return Answer(result: isRead ? .success(.approval) : .failure(.serverError(status: 0)))
        }
    }

    /// Each space's agents, in the directory's order. Sequential: a person
    /// has a handful of spaces, and the service existential is not Sendable.
    private func fetchSpaces() async -> Answer {
        let directory: AgentSpacesDirectory
        switch await service.listMyAgentSpaces() {
        case .success(let read): directory = read.shown
        case .failure(let error): return Answer(result: .failure(error))
        }
        var details: [String: AgentSpaceDetail] = [:]
        var failedSpaceIDs: Set<String> = []
        for space in directory.spaces {
            switch await service.fetchAgentSpace(orgID: space.orgID) {
            case .success(let detail):
                details[space.orgID] = detail
            case .failure(let error):
                MXLog.error("Could not read agent space \(space.orgID): \(error)")
                details[space.orgID] = spaces?.details[space.orgID]
                failedSpaceIDs.insert(space.orgID)
            }
        }
        return Answer(result: .success(.spaces(AgentsSpaces(directory: directory, details: details, failedSpaceIDs: failedSpaceIDs))),
                      isPartial: !failedSpaceIDs.isEmpty)
    }

    private func fetchAgent(_ agentID: String) async -> Result<AgentsValue, AgentPlatformError> {
        let readModel = await service.fetchAgentReadModel(agentID: agentID)
        let rooms = await service.fetchAgentRooms(agentID: agentID)
        let verifications = await service.listVerificationsForAgent(agentID: agentID)
        switch (readModel, rooms) {
        case (.success(let readModel), .success(let rooms)):
            let shown: [VerificationSummary]? = if case .agent(let detail)? = values[.agent(agentID: agentID)] { detail.pendingVerifications } else { nil }
            let pending = (try? verifications.get()) ?? shown
            return .success(.agent(AgentsAgentDetail(readModel: readModel, rooms: rooms, pendingVerifications: pending)))
        case (.failure(let error), _), (_, .failure(let error)):
            return .failure(error)
        }
    }

    private func append(_ next: AgentActivityPage,
                        to resource: AgentsResource,
                        wrap: (AgentActivityPage) -> AgentsValue,
                        extract: (AgentsValue) -> AgentActivityPage?) {
        guard let current = values[resource].flatMap(extract) else { return }
        let held = Set(current.items.map(\.id))
        let items = current.items + next.items.filter { !held.contains($0.id) }
        values[resource] = wrap(AgentActivityPage(items: items, nextCursor: next.nextCursor))
        core.setRows(resource: resource.spiral, rows: UInt32(items.count))
    }

    /// Something of the core's that screens render may have changed.
    private func coreChanged() {
        let watched = Set(shownBy.keys).union(values.keys).union(errors.keys).union(waitedOn.keys)
            .union(approvalReaders.keys.map { AgentsResource.approval(approvalID: $0) })
            .union([.spaces, .needsAction])
        var side: [AgentsResource: CoreSide] = [:]
        for resource in watched {
            let spiral = resource.spiral
            side[resource] = CoreSide(isReading: core.isReading(resource: spiral),
                                      isStale: core.isStale(resource: spiral),
                                      failure: core.failure(resource: spiral),
                                      error: errors[resource]?.description)
        }
        if side != renderedCoreSide {
            renderedCoreSide = side
            revision &+= 1
        }
        let status = core.status().map(PlatformSyncStatus.init)
        if status != syncStatus {
            syncStatus = status
        }
    }

    /// The core's number for a screen.
    private static func owner(_ owner: AnyObject) -> UInt64 {
        UInt64(UInt(bitPattern: ObjectIdentifier(owner).hashValue))
    }
}

// MARK: - The core's terms

extension AgentsResource {
    nonisolated var spiral: SpiralAgentsResource {
        switch self {
        case .spaces: .spaces
        case .agent(let agentID): .agent(agent: agentID)
        case .activity(let agentID, let filter): .activity(agent: agentID, filter: filter.rawValue)
        case .usage(let agentID): .usage(agent: agentID)
        case .blocks(let agentID): .blocks(agent: agentID)
        case .outreach(let agentID, let status): .outreach(agent: agentID, status: status?.wireValue)
        case .needsAction: .needsAction
        case .hubActivity: .hubActivity
        case .publicProfile(let userID): .publicProfile(user: userID)
        case .roomTools(let roomID): .roomTools(room: roomID)
        case .toolsCatalog(let agentID, let roomID): .toolsCatalog(agent: agentID, room: roomID)
        case .aiConsent: .aiConsent
        case .editSchema(let agentID): .editSchema(agent: agentID)
        case .approval(let approvalID): .approval(approval: approvalID)
        }
    }

    /// `nil` for a filter this build doesn't know.
    nonisolated init?(_ resource: SpiralAgentsResource) {
        switch resource {
        case .spaces: self = .spaces
        case .agent(let agent): self = .agent(agentID: agent)
        case .activity(let agent, let filter):
            guard let filter = ActionOutcomeFilter(rawValue: filter) else { return nil }
            self = .activity(agentID: agent, filter: filter)
        case .usage(let agent): self = .usage(agentID: agent)
        case .blocks(let agent): self = .blocks(agentID: agent)
        case .outreach(let agent, let status): self = .outreach(agentID: agent, status: status.map(OutreachTargetStatus.init(wire:)))
        case .needsAction: self = .needsAction
        case .hubActivity: self = .hubActivity
        case .publicProfile(let user): self = .publicProfile(userID: user)
        case .roomTools(let room): self = .roomTools(roomID: room)
        case .toolsCatalog(let agent, let room): self = .toolsCatalog(agentID: agent, roomID: room)
        case .aiConsent: self = .aiConsent
        case .editSchema(let agent): self = .editSchema(agentID: agent)
        case .approval(let approval): self = .approval(approvalID: approval)
        }
    }
}

private extension AgentsValue {
    /// The rows of a page that grows, for the core's next read of it; 0 for anything else.
    nonisolated var rows: Int {
        switch self {
        case .activity(let page), .hubActivity(let page): page.items.count
        case .blocks(let page): page.blocks.count
        default: 0
        }
    }
}

extension AgentPlatformError {
    /// The core's name of a failure. `forbidden` (a 403) and `not_found` (a 404) are final for it: no timed retry
    /// follows (SDK `2c9f7414c`); a Retry or the next show reads again.
    nonisolated var spiralCode: String {
        switch self {
        case .forbidden: "forbidden"
        case .notFound: "not_found"
        // The service's error stays with the store; the core needs only that it failed.
        default: "failed"
        }
    }
}

/// Called by the core under its lock, on the thread that called it: the store's own, the main actor.
private nonisolated final class AnswerWriter: SpiralAgentsAnswerWriter {
    private let body: @MainActor (SpiralVerdict) -> Void

    init(_ body: @escaping @MainActor (SpiralVerdict) -> Void) {
        self.body = body
    }

    func write(verdict: SpiralVerdict) {
        MainActor.assumeIsolated { body(verdict) }
    }
}

private nonisolated final class OwnEditWriter: SpiralOwnEditWriter {
    private let body: @MainActor (SpiralOwnEdit) -> Void

    init(_ body: @escaping @MainActor (SpiralOwnEdit) -> Void) {
        self.body = body
    }

    func write(edit: SpiralOwnEdit) {
        MainActor.assumeIsolated { body(edit) }
    }
}

private nonisolated final class OwnWriteWriter: SpiralOwnWriteWriter {
    private let body: @MainActor () -> Void

    init(_ body: @escaping @MainActor () -> Void) {
        self.body = body
    }

    func write() {
        MainActor.assumeIsolated { body() }
    }
}

private nonisolated final class ConsentWriter: SpiralConsentWriter {
    private let body: @MainActor () -> Void

    init(_ body: @escaping @MainActor () -> Void) {
        self.body = body
    }

    func write() {
        MainActor.assumeIsolated { body() }
    }
}

/// Tells that the line at the top changed; the store reads it itself, on the main actor.
private nonisolated final class AgentsChangeListener: SpiralAgentsListener {
    private let onChange: @MainActor () -> Void

    init(_ onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    func onUpdate(value: SpiralAgentsViewValue) {
        DispatchQueue.main.async { [onChange] in
            MainActor.assumeIsolated { onChange() }
        }
    }
}

private extension AgentSpaceAgentCard {
    /// The card as an edit's answer says it is now; its counts stay until the spaces are read again.
    nonisolated func edited(_ readModel: AgentReadModel) -> AgentSpaceAgentCard {
        AgentSpaceAgentCard(agentID: agentID, matrixUserID: matrixUserID, displayName: readModel.displayName, avatarMXC: readModel.avatarMXC,
                            kind: kind, visibility: readModel.visibility, lifecycleState: readModel.lifecycleState,
                            roomCount: roomCount, activeToolCount: activeToolCount, isPaused: readModel.paused)
    }
}

private extension NotificationsSnapshot {
    /// What waits and the visitors' entries only: a 100-row hub answer and a 1-row badge answer
    /// of the same moment are then the same value and re-render nobody.
    nonisolated var needsActionPart: NotificationsSnapshot {
        NotificationsSnapshot(needsAction: needsAction, activity: [], nextActivityCursor: nil, lastSeenAt: lastSeenAt, unseenCount: 0,
                              visitorMessages: visitorMessages)
    }
}

/// One wait of `AgentsStore.nextChange`: whichever of its wake-ups comes first resumes it, once.
private final class ChangeWaiter {
    var continuation: CheckedContinuation<Void, Never>?
    var timer: Task<Void, Never>?

    func resume() {
        timer?.cancel()
        timer = nil
        continuation?.resume()
        continuation = nil
    }
}

/// Where the core stands on one resource, as screens render it.
private struct CoreSide: Equatable {
    let isReading: Bool
    let isStale: Bool
    let failure: String?
    /// The service's words for the failure, which a screen shows.
    let error: String?
}
