//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 defect 5, the owner-left banner; operator 2026-11-30, «Завжди повторно запрошувати»,
// «Так, і в профілі» and «Завжди власний DM»): which DM «Message» opens with the person's own agent, and the one
// re-invite into it, for the Agents tab, an agent's page pushed from a chat's Settings and the agent's profiles alike.
//

import Foundation

enum OwnAgentDM {
    /// What «Message» does with the person's own agent.
    enum Answer: Equatable {
        case open(roomID: String)
        /// Nothing opens; the person was told why in a toast.
        case nothing
        /// The client couldn't look up its DMs.
        case lookupFailed
    }

    /// Which way «Message» on an agent goes, once whose it is is known as far as it can be.
    enum Choice: Equatable {
        /// The person's own agent, and what its DM answered.
        case own(Answer)
        case someoneElses
        /// Whose it is can't be said: only a DM on the device may open.
        case unknown
    }

    /// Message's deadline, as the work it bounds sees it.
    final class Deadline {
        let end: ContinuousClock.Instant
        /// Set once it passed, when the work's task is cancelled too: a re-invite the server answers after it still
        /// counts for the store.
        fileprivate(set) var hasPassed = false
        /// The platform's answer to a re-invite made in time, which says whether the room it gives back is joined or an
        /// invite before the sync brings it.
        fileprivate(set) var reinvite: OwnerDMInvite?
        /// The longest the owner DM the page names is waited for, before the half of the time left applies.
        private let ownerDMRoomWaitCap: Duration

        init(after duration: Duration, ownerDMRoomWait: Duration = OwnAgentDM.ownerDMRoomWait) {
            end = ContinuousClock.now.advanced(by: duration)
            ownerDMRoomWaitCap = ownerDMRoomWait
        }

        /// How long the read of the agent's page may take: half the time left, so that what the store holds can still
        /// answer and the DM on the device open, or the re-invite get its share (review, round 3).
        var pageReadWait: Duration {
            max(.zero, ContinuousClock.now.duration(to: end)) / 2
        }

        /// How long the owner DM the page names may take to reach the device: `OwnAgentDM.ownerDMRoomWait` at most, and
        /// no more than half the time left, so that the platform's answer still gets its share.
        var ownerDMRoomWait: Duration {
            min(ownerDMRoomWaitCap, pageReadWait)
        }
    }

    /// How long Message waits to learn whose the agent is, on the Agents tab and in the profiles alike.
    static let ownershipWait: Duration = .seconds(5)
    /// How long Message may take in all under its indicator, which can't be swiped away (review, round 2): whose
    /// the agent is, the read of its page and the re-invite together. Past it the person is told the chat couldn't open.
    static let messageDeadline: Duration = .seconds(15)
    /// How long Message waits at most for the owner DM the agent's page names to reach the device, before it asks the
    /// platform for it.
    static let ownerDMRoomWait: Duration = .seconds(3)

    /// Which way Message on the agent with this Matrix ID goes: whose it is, waited for up to `ownershipWait`, then for
    /// the person's own agent the DM `roomToOpen` answers. An agent whose ownership stays unknown, but whose page the store
    /// holds (only the person's own agents have one), follows what that page says: not reaching them, it is re-invited
    /// all the same; reaching them and naming the owner DM, that room opens by the owner-DM rule (`ownerDMAnswer`), never
    /// another DM. `nil` once `deadline` passed first, which cancels what still runs.
    static func choose(for matrixUserID: String,
                       store: AgentsStore,
                       service: AgentPlatformServiceProtocol,
                       clientProxy: ClientProxyProtocol,
                       userIndicatorController: UserIndicatorControllerProtocol,
                       ownershipWait: Duration = ownershipWait,
                       deadline: Duration = messageDeadline) async -> Choice? {
        await withinDeadline(deadline) { deadline in
            switch await store.ownership(matrixUserID: matrixUserID, waitingAtMost: ownershipWait) {
            case .own(let card):
                return await .own(roomToOpen(with: card, store: store, service: service, clientProxy: clientProxy,
                                             userIndicatorController: userIndicatorController, deadline: deadline))
            case .someoneElses:
                return .someoneElses
            case .unknown:
                guard !Task.isCancelled else { return .unknown }
                if let agentID = store.agentIDWithUnreachableOwnerDM(matrixUserID: matrixUserID) {
                    MXLog.info("Whose \(matrixUserID) is is unknown, but its owner DM doesn't reach the person; asking the platform to invite them back")
                    return await .own(reinviteAnswer(agentID: agentID, service: service, store: store, clientProxy: clientProxy,
                                                     userIndicatorController: userIndicatorController, deadline: deadline))
                }
                if let held = store.heldOwnerDM(matrixUserID: matrixUserID) {
                    MXLog.info("Whose \(matrixUserID) is is unknown, but its page names the owner DM; opening that")
                    return await .own(ownerDMAnswer(held.roomID, agentID: held.agentID, store: store, service: service, clientProxy: clientProxy,
                                                    userIndicatorController: userIndicatorController, deadline: deadline))
                }
                return .unknown
            }
        }
    }

    /// What `operation` answers, or `nil` once `duration` passed first or the caller was cancelled; either cancels
    /// `operation`, whose answer is then left unread. It doesn't wait for `operation` to end: a request without a
    /// timeout of its own may take a minute to notice. `operation` sees the deadline, to share out its time.
    static func withinDeadline<T: Sendable>(_ duration: Duration, _ operation: @escaping (Deadline) async -> T) async -> T? {
        let deadline = Deadline(after: duration)
        let work = Task { await operation(deadline) }
        let race = DeadlineRace<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
                guard !Task.isCancelled else {
                    work.cancel()
                    continuation.resume(returning: nil)
                    return
                }
                race.continuation = continuation
                Task { await race.finish(work.value) }
                race.timer = Task {
                    try? await Task.sleep(until: deadline.end)
                    guard !Task.isCancelled else { return }
                    MXLog.error("Message ran out of time")
                    deadline.hasPassed = true
                    work.cancel()
                    race.finish(nil)
                }
            }
        } onCancel: {
            work.cancel()
            Task { @MainActor in race.finish(nil) }
        }
    }

    /// Where a post's generation thread with the person's own agent starts (1.0.4): the DM «Message» opens
    /// (`roomToOpen`), never one the app makes, so a DM invite not yet accepted no longer gets a second DM that the agent
    /// doesn't read as the owner DM.
    enum PostThreadDM {
        /// The joined DM: the thread starts there.
        case write(JoinedRoomProxyProtocol)
        /// The DM is still an invite: it opens for the person to accept with the stock Accept (ADR-0017), and nothing is
        /// sent.
        case invite(roomID: String)
        /// Nothing opens; the person was told why in a toast.
        case nothing
        /// No DM could be looked up, or reached the device as joined or invited, in time.
        case failed
    }

    /// The DM a post's thread with the person's own agent goes to, by Message's rule, the room's lookup included, within
    /// Message's deadline: written into only once the person joined it. A room the platform just invited the person to
    /// again is an invite at once; any other room not on the device in time fails, rather than show a join screen for a
    /// room the person may already be in.
    static func postThreadDM(agentID: String,
                             matrixUserID: String,
                             store: AgentsStore,
                             service: AgentPlatformServiceProtocol,
                             clientProxy: ClientProxyProtocol,
                             userIndicatorController: UserIndicatorControllerProtocol,
                             deadline: Duration = messageDeadline) async -> PostThreadDM {
        let dm = await withinDeadline(deadline) { deadline -> PostThreadDM in
            let answer = await roomToOpen(agentID: agentID, matrixUserID: matrixUserID, store: store, service: service,
                                          clientProxy: clientProxy, userIndicatorController: userIndicatorController, deadline: deadline)
            switch answer {
            case .open(let roomID):
                // The platform's answer is enough: waiting for the invite to reach the device could run out the deadline,
                // and the join screen loads a room that isn't on the device yet.
                if deadline.reinvite == OwnerDMInvite(roomID: roomID, membership: .invite) {
                    MXLog.info("The platform invited the person to \(roomID) again; opening it to accept")
                    return .invite(roomID: roomID)
                }
                switch await clientProxy.roomForIdentifier(roomID) {
                case .joined(let joined):
                    return .write(joined)
                case .invited:
                    MXLog.info("The DM \(roomID) with the person's own agent \(agentID) is an invite; opening it to accept")
                    return .invite(roomID: roomID)
                default:
                    MXLog.error("The DM \(roomID) with the person's own agent \(agentID) isn't on the device as joined or invited")
                    return .failed
                }
            case .nothing:
                return .nothing
            case .lookupFailed:
                return .failed
            }
        }
        guard let dm else {
            MXLog.error("No DM with the person's own agent \(agentID) for a post's thread in time")
            return .failed
        }
        return dm
    }

    /// The DM «Message» opens with the person's own agent, on its page and in its profiles alike. While a read of the page
    /// made now, given half of `deadline`'s time left, says the DM can't reach the person (what the store holds says it
    /// only when that read fails or runs out),
    /// the platform invites them back and no other DM with the agent opens. While it says the DM reaches them and names
    /// its room, that room opens: joined, or the invite on the join screen (never joined for them, ADR-0017); a room the
    /// sync hasn't brought yet is waited for up to `Deadline.ownerDMRoomWait`, and if it still doesn't come the platform
    /// gives the DM back as when nothing is on the device: no other DM with the agent opens while its room is known
    /// (operator, «Завжди власний DM»; the coordinator, 2026-11-30). Only when nothing can say or the page names no room,
    /// the DM on the device opens, a pending invite from the agent before a joined one; with neither, the platform gives
    /// the DM back, since the app never makes one with the person's own agent.
    static func roomToOpen(with card: AgentSpaceAgentCard,
                           store: AgentsStore,
                           service: AgentPlatformServiceProtocol,
                           clientProxy: ClientProxyProtocol,
                           userIndicatorController: UserIndicatorControllerProtocol,
                           deadline: Deadline) async -> Answer {
        await roomToOpen(agentID: card.agentID, matrixUserID: card.matrixUserID, store: store, service: service,
                         clientProxy: clientProxy, userIndicatorController: userIndicatorController, deadline: deadline)
    }

    /// `roomToOpen(with:)` for the person's own agent known by its IDs alone, as a post's agent picker knows it.
    static func roomToOpen(agentID: String,
                           matrixUserID: String,
                           store: AgentsStore,
                           service: AgentPlatformServiceProtocol,
                           clientProxy: ClientProxyProtocol,
                           userIndicatorController: UserIndicatorControllerProtocol,
                           deadline: Deadline) async -> Answer {
        let detail = await store.readAgentDetail(agentID: agentID, waitingAtMost: deadline.pageReadWait)
        guard !Task.isCancelled else { return .nothing }
        if detail?.readModel.ownerDMReachable == false {
            MXLog.info("The owner DM of \(agentID) doesn't reach the person; asking the platform to invite them back")
            return await reinviteAnswer(agentID: agentID, service: service, store: store, clientProxy: clientProxy,
                                        userIndicatorController: userIndicatorController, deadline: deadline)
        }

        if let readModel = detail?.readModel, readModel.ownerDMReachable, let ownerDM = readModel.ownerDMRoomID {
            return await ownerDMAnswer(ownerDM, agentID: agentID, store: store, service: service, clientProxy: clientProxy,
                                       userIndicatorController: userIndicatorController, deadline: deadline)
        }

        if let invite = ClientProxy.pendingDirectInvite(from: matrixUserID, in: clientProxy.staticRoomSummaryProvider.roomListPublisher.value) {
            return .open(roomID: invite)
        }
        switch clientProxy.directRoomOrPendingInviteForUserID(matrixUserID) {
        case .success(let roomID?):
            return .open(roomID: roomID)
        case .success(nil):
            MXLog.info("No DM with the person's own agent \(agentID) on the device; asking the platform for it")
            return await reinviteAnswer(agentID: agentID, service: service, store: store, clientProxy: clientProxy,
                                        userIndicatorController: userIndicatorController, deadline: deadline)
        case .failure:
            return .lookupFailed
        }
    }

    /// The owner-DM rule, for a page that says the owner DM reaches the person and names its room («Завжди власний DM»):
    /// that room opens once it is on the device, waited for up to `Deadline.ownerDMRoomWait`; if it doesn't come, the
    /// platform gives the DM back as when nothing is on the device. No other DM with the agent opens.
    private static func ownerDMAnswer(_ ownerDM: String,
                                      agentID: String,
                                      store: AgentsStore,
                                      service: AgentPlatformServiceProtocol,
                                      clientProxy: ClientProxyProtocol,
                                      userIndicatorController: UserIndicatorControllerProtocol,
                                      deadline: Deadline) async -> Answer {
        if await isOnDevice(ownerDM, clientProxy: clientProxy, waitingAtMost: deadline.ownerDMRoomWait) {
            return .open(roomID: ownerDM)
        }
        guard !Task.isCancelled else { return .nothing }
        MXLog.warning("The owner DM \(ownerDM) of \(agentID) didn't reach the device in time; asking the platform for it")
        return await reinviteAnswer(agentID: agentID, service: service, store: store, clientProxy: clientProxy,
                                    userIndicatorController: userIndicatorController, deadline: deadline)
    }

    /// Whether the room is on the device as one the person joined or is invited to, waiting up to `wait` for the sync to
    /// bring it. A cancelled wait answers `false`.
    private static func isOnDevice(_ roomID: String, clientProxy: ClientProxyProtocol, waitingAtMost wait: Duration) async -> Bool {
        let rooms = clientProxy.staticRoomSummaryProvider.roomListPublisher
        func holds(_ summaries: [RoomSummary]) -> Bool {
            summaries.contains { $0.id == roomID && ($0.isJoined || $0.joinRequestType?.isInvite == true) }
        }
        if holds(rooms.value) {
            return true
        }
        MXLog.info("Waiting for the owner DM \(roomID) to reach the device")
        let arrival = Task {
            for await summaries in rooms.values where holds(summaries) {
                return true
            }
            return false
        }
        let timer = Task {
            try? await Task.sleep(for: wait)
            arrival.cancel()
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await arrival.value
        } onCancel: {
            arrival.cancel()
        }
    }

    /// Message's loading indicator: it shows only when the answer takes a moment, and it can't be swiped away, since a
    /// chat that opened after the person thought the wait gone would surprise them. Leaving the screen cancels the wait.
    static func showLoading(id: String, on userIndicatorController: UserIndicatorControllerProtocol) {
        userIndicatorController.submitIndicator(UserIndicator(id: id,
                                                              type: .modal(progress: .indeterminate, interactiveDismissDisabled: true, allowsInteraction: false),
                                                              title: L10n.commonLoading,
                                                              persistent: true),
                                                delay: loadingDelay)
    }

    /// How long Message waits before it shows its loading indicator, as the profile's other waits do.
    static let loadingDelay: Duration = .milliseconds(100)

    /// The platform invites the person to their own agent's DM again (`POST /agents/{id}/owner-dm/invite`) and answers
    /// the room, which the sync may not have delivered yet, so its lookup will wait for it. On success the agent's
    /// screens read the DM reachable at once, so the owner-left banner goes, also when the answer came after `deadline`
    /// (review, round 3), though nothing opens then; a failure keeps it and says why in a toast. Returns the room to
    /// open, or `nil` when there is none (or the task was cancelled meanwhile).
    private static func reinvite(agentID: String,
                                 service: AgentPlatformServiceProtocol,
                                 store: AgentsStore,
                                 clientProxy: ClientProxyProtocol,
                                 userIndicatorController: UserIndicatorControllerProtocol,
                                 deadline: Deadline) async -> String? {
        let invited = await service.inviteOwnerToAgentDM(agentID: agentID)
        if case .success(let invite) = invited, !Task.isCancelled || deadline.hasPassed {
            MXLog.info("The platform answered the owner DM of \(agentID) as \(invite.membership)")
            store.ownerDMInvited(agentID: agentID, roomID: invite.roomID)
        }
        guard !Task.isCancelled else { return nil }
        switch invited {
        case .success(let invite):
            deadline.reinvite = invite
            clientProxy.roomsToAwait.insert(invite.roomID)
            return invite.roomID
        case .failure(.agentPaused):
            // A retry can't help until the person resumes the agent, so they are told that instead.
            MXLog.error("The person's own agent \(agentID) is paused; its DM wasn't given back")
            userIndicatorController.submitIndicator(.init(title: UntranslatedL10n.screenFeedAuthorChatAgentPaused))
        case .failure(.rateLimited):
            // A new owner DM was minted moments ago: a retry within the minute meets the same answer.
            MXLog.error("The owner DM of \(agentID) was minted moments ago; ask again in a minute")
            userIndicatorController.submitIndicator(.init(title: UntranslatedL10n.screenFeedAuthorChatRateLimited))
        case .failure(.homeserverRefused):
            // The homeserver refused the repair, which a retry can't change.
            MXLog.error("The homeserver refused the owner DM repair of \(agentID)")
            userIndicatorController.submitIndicator(.init(title: UntranslatedL10n.screenFeedAuthorChatSetupFailed))
        case .failure(let error):
            MXLog.error("Failed to invite the owner to the DM of \(agentID): \(error)")
            userIndicatorController.submitIndicator(.init(title: UntranslatedL10n.screenFeedAuthorChatFailed))
        }
        return nil
    }

    private static func reinviteAnswer(agentID: String,
                                       service: AgentPlatformServiceProtocol,
                                       store: AgentsStore,
                                       clientProxy: ClientProxyProtocol,
                                       userIndicatorController: UserIndicatorControllerProtocol,
                                       deadline: Deadline) async -> Answer {
        let roomID = await reinvite(agentID: agentID, service: service, store: store, clientProxy: clientProxy,
                                    userIndicatorController: userIndicatorController, deadline: deadline)
        guard let roomID, !Task.isCancelled else { return .nothing }
        return .open(roomID: roomID)
    }
}

/// The first of `withinDeadline`'s answer, its deadline and its caller's cancellation.
private final class DeadlineRace<T: Sendable> {
    var continuation: CheckedContinuation<T?, Never>?
    var timer: Task<Void, Never>?

    func finish(_ value: T?) {
        timer?.cancel()
        timer = nil
        continuation?.resume(returning: value)
        continuation = nil
    }
}
