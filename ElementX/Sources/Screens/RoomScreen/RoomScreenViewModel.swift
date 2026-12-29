//
// Copyright 2025 Element Creations Ltd.
// Copyright 2024-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDK
import OrderedCollections
import SwiftUI

typealias RoomScreenViewModelType = StateStoreViewModel<RoomScreenViewState, RoomScreenViewAction>

class RoomScreenViewModel: RoomScreenViewModelType, RoomScreenViewModelProtocol {
    private let clientProxy: ClientProxyProtocol
    private let roomProxy: JoinedRoomProxyProtocol
    private let userSettings: UserSettings
    // AGENT-PLATFORM (Brief 0072, ADR-0083): the DM recipient's presence while
    // this screen is open; observed on open, released in `stop()`.
    private let presenceObserverService: PresenceObserverServiceProtocol?
    private let agentsStore: AgentsStore?
    private var dmPresenceObservation: PresenceObservation?
    private let analyticsService: AnalyticsServiceProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    // AGENT-PLATFORM: optional — nil when no orchestrator is configured
    // (Brief 0036). Drives the in-chat active-tools banner.
    private let agentPlatformService: (any AgentPlatformServiceProtocol)?
    /// AGENT-PLATFORM (Brief 0044): the REST snapshot of the room's active
    /// tools, read once at room open. Seeds the banner so a tool armed long
    /// ago (whose `com.spiral.tools` event has scrolled out of the live
    /// timeline window) still shows. The timeline is authoritative for any
    /// agent it mentions; the seed only fills in agents the timeline window
    /// says nothing about. Empty until the snapshot resolves.
    private var restSeed: [SpiralToolsSeedAgent] = []
    /// The phone's clock when the read `restSeed` came from started (ms).
    private var restSeedAtMs: Int64 = 0
    /// AGENT-PLATFORM (W6 § 6): the loaded window's events as Rust reads them, one per event.
    private let toolsWindow: SpiralToolsTimelineWindow
    /// AGENT-PLATFORM (1.0.4, lane CG): the banner being made from the latest window. A redacted membership is read
    /// by the room, so a newer window replaces it rather than waits for it; `stop()` cancels it.
    private var toolsBannerBuild: Task<Void, Never>?
    /// AGENT-PLATFORM (defect 13, W6 § 6.2): the seed is read again for each
    /// local agent's re-join, told apart by event id. `restSeedGeneration`
    /// numbers the reads, so only the latest one lands; the joins it covers
    /// count as read only once it succeeds. `restSeedJoinFloor` is the
    /// server's time of the newest event at the first read: an older join is
    /// history paginated in.
    /// `restSeedHandledJoinIDs` are the joins a landed read covered, or whose
    /// read gave up. A cold open (an empty window) sets the floor and the
    /// handled joins from the first window that arrives.
    private var restSeedGeneration = 0
    private var restSeedHandledJoinIDs: Set<String> = []
    private var restSeedPendingJoinIDs: Set<String>?
    private var restSeedJoinFloor: Int64?
    private var restSeedWindowAnchored = false
    /// The read in flight or waiting to retry: replacing it, `stop()` or the
    /// view model going away cancels it.
    private var restSeedRead: AnyCancellable?
    private var isStopped = false
    /// AGENT-PLATFORM (defect 13): a failed read, the first one or a re-join's,
    /// waits these out in turn, then gives up until a new re-join; the sleep is
    /// injected so tests need not wait.
    private static let restSeedRetryDelays: [Duration] = [.seconds(2), .seconds(8), .seconds(30)]
    private let restSeedRetrySleep: @Sendable (Duration) async -> Void
    
    private var initialSelectedPinnedEventID: String?
    private let pinnedEventStringBuilder: RoomEventStringBuilder
    
    private var identityPinningViolations = [String: RoomMemberProxyProtocol]()
    private var identityVerificationViolations = [String: RoomMemberProxyProtocol]()
    
    private let actionsSubject: PassthroughSubject<RoomScreenViewModelAction, Never> = .init()
    var actions: AnyPublisher<RoomScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    private var pinnedEventsTimelineItemProvider: TimelineItemProviderProtocol? {
        didSet {
            guard let pinnedEventsTimelineItemProvider else {
                return
            }
            
            buildPinnedEventContents(timelineItems: pinnedEventsTimelineItemProvider.itemProxies)
            pinnedEventsTimelineItemProvider.updatePublisher
                // When pinning or unpinning an item, the timeline might return empty for a short while, so we need to debounce it to prevent weird UI behaviours like the banner disappearing
                .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
                .sink { [weak self] updatedItems, _ in
                    guard let self else { return }
                    buildPinnedEventContents(timelineItems: updatedItems)
                }
                .store(in: &cancellables)
        }
    }
    
    init(userSession: UserSessionProtocol,
         roomProxy: JoinedRoomProxyProtocol,
         initialSelectedPinnedEventID: String?,
         ongoingCallRoomIDPublisher: CurrentValuePublisher<String?, Never>,
         analyticsService: AnalyticsServiceProtocol,
         userIndicatorController: UserIndicatorControllerProtocol,
         restSeedRetrySleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         // AGENT-PLATFORM (1.0.5): the tools window's one re-ask waits this out; tests pass one they release.
         toolsReaskSleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         toolsDebounce: DispatchQueue.SchedulerTimeType.Stride = .milliseconds(300)) { // AGENT-PLATFORM (1.0.5)
        clientProxy = userSession.clientProxy
        self.restSeedRetrySleep = restSeedRetrySleep
        // AGENT-PLATFORM (1.0.4, lane CG): a membership redacted live is read by the room. 1.0.5: a read that failed
        // is asked again once by the window itself, after a few seconds (`toolsReaskSleep`).
        toolsWindow = SpiralToolsTimelineWindow(ownUserID: roomProxy.ownUserID, sleep: toolsReaskSleep) { [roomProxy] eventID, userID, timestamp in
            await roomProxy.spiralToolsRedactedMembership(eventID: eventID, userID: userID, originServerTimestamp: timestamp)
        }
        presenceObserverService = userSession.presenceObserverService
        agentsStore = userSession.agentsStore
        self.roomProxy = roomProxy
        userSettings = userSession.userSettings
        self.analyticsService = analyticsService
        self.userIndicatorController = userIndicatorController
        agentPlatformService = userSession.agentPlatformService
        
        self.initialSelectedPinnedEventID = initialSelectedPinnedEventID
        pinnedEventStringBuilder = .pinnedEventStringBuilder(userID: roomProxy.ownUserID, permalinkBuilder: PermalinkBuilder(userSettings: userSettings))
        
        let viewState = RoomScreenViewState(roomTitle: roomProxy.infoPublisher.value.displayNameOrID,
                                            roomAvatar: roomProxy.infoPublisher.value.avatar,
                                            isNativeCallingEnabled: userSettings.app.nativeCallEnabled,
                                            hasOngoingCall: roomProxy.infoPublisher.value.hasCallToJoin(ownUserID: roomProxy.ownUserID), // AGENT-PLATFORM (1.0.5)
                                            isDM: roomProxy.infoPublisher.value.isDM,
                                            hasSuccessor: roomProxy.infoPublisher.value.successor != nil,
                                            roomHistorySharingState: roomProxy.infoPublisher.value.historySharingState)
        super.init(initialViewState: userSession.userHooks.roomScreenHook.update(viewState),
                   mediaProvider: userSession.mediaProvider)
        
        updateRoomInfo(roomProxy.infoPublisher.value)
        setupSubscriptions(ongoingCallRoomIDPublisher: ongoingCallRoomIDPublisher)
        
        Task {
            await updateVerificationBadge()
        }

        // AGENT-PLATFORM (Brief 0044, ADR-0058): the all-participant tools
        // banner is HYBRID — a REST snapshot seed + live timeline deltas.
        //
        // The live timeline (`com.spiral.tools` state + `m.room.member` events,
        // read from each item's raw `debugInfo.originalJSON`) is the LIVE
        // source: one `updatePublisher` subscription covers arming/disabling a
        // tool, an agent leaving (its tools drop out), and an agent rejoining +
        // re-arming (its tools reappear the instant those events land; its
        // tools from before the removal stay off, defect 13). We do
        // NOT use `roomProxy.membersPublisher` — it isn't reactive to
        // mid-session membership changes (only refreshed on room entry /
        // member-list open), which left the banner stale after a leave→rejoin.
        //
        // But the live timeline is a SLIDING WINDOW: in a long chat a tool
        // armed long ago (with no change since) has its state event outside the
        // loaded window, so a timeline-only banner would be blank on open. So
        // we ALSO seed once from `GET /rooms/{room}/tools` — the authoritative
        // snapshot of every in-room agent's current tools. The timeline stays
        // authoritative for any agent it mentions; the seed only fills in
        // agents whose event scrolled out of the window. Snapshot is read once
        // on open (timeline keeps it live thereafter). Rust's
        // `spiralToolsBanner` makes the banner from both.
        // AGENT-PLATFORM (1.0.5): a quiet room brings no next diff; the window's own re-ask settles the banner.
        toolsWindow.onReasked = { [weak self] events in
            guard let self, !isStopped else { return }
            showActiveToolsBanner(events: events)
        }
        buildActiveToolsBanner(timelineItems: roomProxy.timeline.timelineItemProvider.itemProxies)
        roomProxy.timeline.timelineItemProvider.updatePublisher
            .debounce(for: toolsDebounce, scheduler: DispatchQueue.main)
            .sink { [weak self] updatedItems, _ in
                self?.buildActiveToolsBanner(timelineItems: updatedItems)
            }
            .store(in: &cancellables)
        seedActiveToolsBanner()
    }

    /// Read the REST snapshot and rebuild the banner with it as the seed.
    /// A failed read is retried like a re-join's; until one lands, or once
    /// they give up, the banner is timeline-only. The joins already in the
    /// window are what this read is for; a later re-join reads it again
    /// (`rereadSeedForNewAgentJoins`).
    private func seedActiveToolsBanner() {
        guard agentPlatformService != nil else { return }
        restSeedRead = Task { [weak self] in
            guard let self else { return }
            let events = await toolsWindow.events(of: roomProxy.timeline.timelineItemProvider.itemProxies)
            guard !Task.isCancelled else { return }
            anchorSeedWindow(events: events)
            readSeed(forJoins: [])
        }
        .asCancellable()
    }

    /// AGENT-PLATFORM (defect 13): the window the first read is for. Its joins
    /// count as handled, and the server's time of its newest event is the
    /// floor below which a join is history paginated in. An empty window (a
    /// cold open) waits for the first one that has events.
    private func anchorSeedWindow(events: [SpiralToolsTimelineEvent]) {
        guard let newest = spiralToolsNewestServerTime(events: events) else { return }
        restSeedWindowAnchored = true
        restSeedJoinFloor = newest
        restSeedHandledJoinIDs.formUnion(spiralToolsSeedRejoins(events: events, ownUserId: roomProxy.ownUserID, notBeforeMs: nil))
    }

    /// AGENT-PLATFORM (defect 13): one read of the snapshot, for `joinIDs`, replacing any read before it.
    /// Only the latest read lands: an older one finishing after it would put
    /// back the seed it replaced. A failed read, the first one included, is
    /// tried again after `restSeedRetryDelays` in turn, with no new read
    /// meanwhile for the same joins; a 403/404 or the last failure gives up on
    /// them until a new re-join. A re-join's read replaces the first read's
    /// retries.
    private func readSeed(forJoins joinIDs: Set<String>) {
        guard let agentPlatformService, !isStopped else { return }
        restSeedGeneration += 1
        let generation = restSeedGeneration
        restSeedPendingJoinIDs = joinIDs
        let roomID = roomProxy.id
        let delays = Self.restSeedRetryDelays
        let sleep = restSeedRetrySleep
        restSeedRead = Task { [weak self] in
            for attempt in 0... {
                // Stamped when the read starts: a removal during the read may be
                // missing from it (defect 13).
                let readStartedAt = Date()
                let result = await agentPlatformService.fetchRoomTools(roomID: roomID)
                guard !Task.isCancelled,
                      let delay = self?.landSeedRead(result, readStartedAt: readStartedAt, generation: generation,
                                                     joinIDs: joinIDs, retryDelay: delays[safe: attempt]) else {
                    return
                }
                await sleep(delay)
                guard !Task.isCancelled else { return }
            }
        }
        .asCancellable()
    }

    /// AGENT-PLATFORM (defect 13): the outcome of one read; the delay before trying it again, or nil.
    private func landSeedRead(_ result: Result<RoomToolsView, AgentPlatformError>,
                              readStartedAt: Date,
                              generation: Int,
                              joinIDs: Set<String>,
                              retryDelay: Duration?) -> Duration? {
        guard generation == restSeedGeneration else { return nil }
        switch result {
        case .success(let roomTools):
            restSeedPendingJoinIDs = nil
            restSeedHandledJoinIDs.formUnion(joinIDs)
            restSeed = spiralToolsSeed(roomTools: roomTools.rustValue)
            restSeedAtMs = Int64(readStartedAt.timeIntervalSince1970 * 1000)
            buildActiveToolsBanner(timelineItems: roomProxy.timeline.timelineItemProvider.itemProxies)
            return nil
        case .failure(let error):
            switch (error, retryDelay) {
            case (.forbidden, _), (.notFound, _), (_, nil):
                restSeedPendingJoinIDs = nil
                restSeedHandledJoinIDs.formUnion(joinIDs)
                return nil
            case (_, .some(let delay)):
                return delay
            }
        }
    }

    /// AGENT-PLATFORM (defect 13): a local agent's re-join the seed wasn't read for: the seed may predate
    /// a kick and re-add the backend publishes nothing for, so read it again,
    /// once per such join, by timeline arrival rather than by comparing the
    /// phone's clock with the server's (defect 13, W6 § 6.2). A read already
    /// on its way (or waiting to retry) for all of them is left alone; one
    /// that misses a newer join is replaced.
    private func rereadSeedForNewAgentJoins(events: [SpiralToolsTimelineEvent]) {
        guard restSeedGeneration > 0, !isStopped else { return }
        guard restSeedWindowAnchored else {
            anchorSeedWindow(events: events)
            return
        }
        let unread = Set(spiralToolsSeedRejoins(events: events, ownUserId: roomProxy.ownUserID, notBeforeMs: restSeedJoinFloor))
            .subtracting(restSeedHandledJoinIDs)
        guard !unread.isEmpty else { return }
        if let pending = restSeedPendingJoinIDs, unread.isSubset(of: pending) { return }
        readSeed(forJoins: unread.union(restSeedPendingJoinIDs ?? []))
    }

    // MARK: - Agent tools banner (Brief 0044 / ADR-0058, hybrid seed + timeline)

    /// One banner item per active tool, as Rust's `spiralToolsBanner` makes it from the window's events, in timeline
    /// order, and the room's read: the timeline speaks for any agent it mentions, the read fills in the rest, and a
    /// departed agent's tools drop out. The banner tap rotates through each tool.
    private func buildActiveToolsBanner(timelineItems: [TimelineItemProxy]) {
        guard !isStopped else { return }
        toolsBannerBuild?.cancel()
        toolsBannerBuild = Task { [weak self] in
            guard let self else { return }
            let events = await toolsWindow.events(of: timelineItems)
            guard !Task.isCancelled else { return }
            showActiveToolsBanner(events: events)
        }
    }

    private func showActiveToolsBanner(events: [SpiralToolsTimelineEvent]) {
        let items = spiralToolsBanner(events: events, seed: restSeed, seedAtMs: restSeedAtMs).map { item in
            BannerToolItem(id: item.id,
                           title: spiralToolPublicLabel(kind: item.tool.kind, targetLanguage: item.tool.targetLanguage).title,
                           icon: ToolDisplayName.icon(forKind: item.tool.kind),
                           agentMatrixUserID: item.agentUserId)
        }
        rereadSeedForNewAgentJoins(events: events)
        guard !items.isEmpty else {
            state.activeToolsBannerState = .loading
            return
        }
        state.activeToolsBannerState.setItems(items)
    }

    // AGENT-PLATFORM (1.0.4, SDK spiral.28; docs DESIGNS/posts-moves-simplified.md): every refused post move shows the
    // banner, a new one replacing it; nothing is remembered. It shows over Element's identity banner, which doesn't
    // resolve every refusal (an unsigned device, this session unverified); theirs comes back once ours goes.
    func showSpiralMovesPaused(_ paused: SpiralMovesPaused) {
        state.spiralMovesPaused = paused
    }
    
    func hideSpiralMovesPaused() {
        state.spiralMovesPaused = nil
    }

    override func process(viewAction: RoomScreenViewAction) {
        switch viewAction {
        case .tappedPinnedEventsBanner:
            handleTappedPinnedEventsBanner()
        case .viewAllPins:
            analyticsService.trackInteraction(name: .PinnedMessageBannerViewAllButton)
            actionsSubject.send(.displayPinnedEventsTimeline)
        case .tappedActiveToolsBanner:
            actionsSubject.send(.displayAgentTools)
        case .rotateActiveToolsBanner:
            state.activeToolsBannerState.rotate()
        case .displayRoomDetails:
            actionsSubject.send(.displayRoomDetails)
        case .displayCall(let isVoiceCall):
            actionsSubject.send(.displayCall(isVoiceCall: isVoiceCall))
            actionsSubject.send(.removeComposerFocus)
            analyticsService.trackInteraction(name: .MobileRoomCallButton)
        case .footerViewAction(let action):
            switch action {
            case .resolvePinViolation(let userID):
                Task { await resolveIdentityPinningViolation(userID) }
            case .resolveVerificationViolation(let userID):
                Task { await resolveIdentityVerificationViolation(userID) }
            case .reviewSpiralMovesPaused: // AGENT-PLATFORM (1.0.4, SDK spiral.28)
                if let paused = state.spiralMovesPaused {
                    actionsSubject.send(.displaySpiralMovesPausedReview(paused))
                }
            case .closeSpiralMovesPaused:
                state.spiralMovesPaused = nil
            }
        case .acceptKnock(let eventID):
            Task { await acceptKnock(eventID: eventID) }
        case .dismissKnockRequests:
            Task { await markAllKnocksAsSeen() }
        case .viewKnockRequests:
            actionsSubject.send(.displayKnockRequests)
        case .displaySuccessorRoom:
            guard let successorID = roomProxy.infoPublisher.value.successor?.roomId else { return }
            let serverNames = roomProxy.knownServerNames(maxCount: 50) // Limit to the same number used by ClientProxy.resolveRoomAlias(_:)
            actionsSubject.send(.displayRoom(roomID: successorID, via: Array(serverNames)))
        case .tappedStopLiveLocation:
            actionsSubject.send(.stopLiveLocationSharing)
        case .tappedOpenLiveLocation:
            actionsSubject.send(.displayLiveLocation)
        }
    }
    
    func stop() {
        // AGENT-PLATFORM (Brief 0072, ADR-0083)
        dmPresenceObservation = nil
        // AGENT-PLATFORM (defect 13): no tools seed read outlives the room.
        isStopped = true
        restSeedRead = nil
        toolsBannerBuild?.cancel() // AGENT-PLATFORM (1.0.4, lane CG)
        toolsWindow.stop() // AGENT-PLATFORM (1.0.5): no re-ask outlives the room
        // AGENT-PLATFORM: no mark as read here, only the rows seen are (`277aad5e24`), where upstream 26.12 marks the room.
        state.bindings.mediaPreviewViewModel?.dismissImmediately()
        state.bindings.mediaPreviewViewModel = nil
    }
    
    func timelineHasScrolled(direction: ScrollDirection) {
        state.lastScrollDirection = direction
    }
    
    func setSelectedPinnedEventID(_ eventID: String) {
        state.pinnedEventsBannerState.setSelectedPinnedEventID(eventID)
    }

    // AGENT-PLATFORM: re-pull the active tools so the banner reflects an
    // arm / edit / disable from the agent-tools sheet (Brief 0036 F2).
    func refreshAgentToolsBanner() {
        // Brief 0044: banner is timeline-driven; nothing to refetch here.
    }
    
    func displayMediaPreview(_ mediaPreviewViewModel: TimelineMediaPreviewViewModel) {
        mediaPreviewViewModel.actions.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .dismiss:
                state.bindings.mediaPreviewViewModel = nil
            case .displayMessageForwarding(let forwardingPayload):
                state.bindings.mediaPreviewViewModel = nil
                // We need a small delay because we need to wait for the media preview to be fully dismissed.
                DispatchQueue.main.asyncAfter(deadline: .now() + TimelineMediaPreviewViewModel.displayMessageForwardingDelay) {
                    self.actionsSubject.send(.displayMessageForwarding(forwardingPayload))
                }
            case .viewInRoomTimeline:
                fatalError("\(action) should not be visible on a room preview.")
            }
        }
        .store(in: &cancellables)
        
        state.bindings.mediaPreviewViewModel = mediaPreviewViewModel
    }
    
    // MARK: - Private
    
    private func setupSubscriptions(ongoingCallRoomIDPublisher: CurrentValuePublisher<String?, Never>) {
        userSettings.account.liveLocationSharingSessionsByRoomIDPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sessionsByRoomID in
                guard let self else { return }
                state.isSharingLiveLocation = sessionsByRoomID.keys.contains(roomProxy.id)
            }
            .store(in: &cancellables)
        
        roomProxy.infoPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] roomInfo in
                self?.updateRoomInfo(roomInfo)
            }
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (1.0.4): once the members are read, they say exactly who of the joined the hint names.
        roomProxy.membersPublisher
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] members in
                guard let self else { return }
                updateMemberCount(roomInfo: roomProxy.infoPublisher.value, members: members)
            }
            .store(in: &cancellables)
        
        let identityStatusChangesPublisher = roomProxy.identityStatusChangesPublisher.receive(on: DispatchQueue.main)
        
        Task { [weak self] in
            for await changes in identityStatusChangesPublisher.values {
                guard !Task.isCancelled else {
                    return
                }
                
                await self?.processIdentityStatusChanges(changes)
                await self?.updateVerificationBadge()
            }
        }
        .store(in: &cancellables)
        
        // AGENT-PLATFORM (operator 2026-12-12): «Connecting…» in the header while sync isn't live. A room opened offline
        // says so at once, never a stale «online» first.
        clientProxy.isConnectingPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isConnecting in
                self?.state.isConnecting = isConnecting
            }
            .store(in: &cancellables)
        
        clientProxy.homeserverReachabilityPublisher
            .filter { $0 == .reachable }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.setupPinnedEventsTimelineItemProviderIfNeeded()
            }
            .store(in: &cancellables)
        
        ongoingCallRoomIDPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ongoingCallRoomID in
                guard let self else { return }
                state.isParticipatingInOngoingCall = ongoingCallRoomID == roomProxy.id
            }
            .store(in: &cancellables)
        
        roomProxy.knockRequestsStatePublisher
            // We only care about unseen requests
            .map { knockRequestsState in
                guard case let .loaded(requests) = knockRequestsState else {
                    return []
                }
                
                return requests
                    .filter { !$0.isSeen }
                    .map(KnockRequestInfo.init)
            }
            // If the requests have the same event ids we can discard the output
            .removeDuplicates { Set($0.map(\.eventID)) == Set($1.map(\.eventID)) }
            .throttle(for: .milliseconds(100), scheduler: DispatchQueue.main, latest: true)
            .weakAssign(to: \.state.unseenKnockRequests, on: self)
            .store(in: &cancellables)
        
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.roomProxy.timeline.retryDecryption(sessionIDs: nil)
            }
            .store(in: &cancellables)
    }
    
    private func processIdentityStatusChanges(_ changes: [IdentityStatusChange]) async {
        for change in changes {
            switch change.changedTo {
            case .pinViolation:
                guard case let .success(member) = await roomProxy.getMember(userID: change.userId) else {
                    MXLog.error("Failed retrieving room member for identity status change: \(change)")
                    continue
                }
                
                identityPinningViolations[change.userId] = member
            case .verificationViolation:
                guard case let .success(member) = await roomProxy.getMember(userID: change.userId) else {
                    MXLog.error("Failed retrieving room member for identity status change: \(change)")
                    continue
                }
                
                identityVerificationViolations[change.userId] = member
            default:
                identityVerificationViolations[change.userId] = nil
                identityPinningViolations[change.userId] = nil
            }
        }
        
        if let member = identityVerificationViolations.values.first {
            state.footerDetails = .verificationViolation(member: member,
                                                         learnMoreURL: userSettings.app.identityPinningViolationDetailsURL)
        } else if let member = identityPinningViolations.values.first {
            state.footerDetails = .pinViolation(member: member,
                                                learnMoreURL: userSettings.app.identityPinningViolationDetailsURL)
        } else {
            state.footerDetails = nil
        }
    }
    
    private func updateVerificationBadge() async {
        // The DM's person, as presence reads it: an agent added to the DM is a member too.
        guard roomProxy.infoPublisher.value.isDM,
              let dmUserID = roomProxy.infoPublisher.value.dmUserID,
              case let .success(userIdentity) = await clientProxy.userIdentity(for: dmUserID, fallBackToServer: true) else {
            state.dmRecipientDetails.verification = .notVerified
            return
        }
        
        guard let userIdentity else {
            MXLog.failure("User identity should be known at this point")
            state.dmRecipientDetails.verification = .notVerified
            return
        }
        
        state.dmRecipientDetails.verification = userIdentity.verificationState
    }
    
    private func resolveIdentityPinningViolation(_ userID: String) async {
        defer {
            hideLoadingIndicator()
        }
        
        showLoadingIndicator()
        
        if case .failure = await clientProxy.pinUserIdentity(userID) {
            state.bindings.alertInfo = .init(id: .unknown, title: L10n.commonError)
        }
    }
    
    private func resolveIdentityVerificationViolation(_ userID: String) async {
        defer {
            hideLoadingIndicator()
        }
        
        showLoadingIndicator()
        
        if case .failure = await clientProxy.withdrawUserIdentityVerification(userID) {
            state.bindings.alertInfo = .init(id: .unknown, title: L10n.commonError)
        }
    }
    
    private func buildPinnedEventContents(timelineItems: [TimelineItemProxy]) {
        var pinnedEventContents = OrderedDictionary<String, AttributedString>()
        
        for item in timelineItems {
            // Only remote events are pinned
            if case let .event(event) = item,
               let eventID = event.id.eventID {
                pinnedEventContents.updateValue(pinnedEventStringBuilder.buildAttributedString(for: event) ?? AttributedString(L10n.commonUnsupportedEvent),
                                                forKey: eventID)
            }
        }
        
        state.pinnedEventsBannerState.setPinnedEventContents(pinnedEventContents)
        
        // If it's the first time we are setting the pinned events, we should select the initial event if available.
        if let initialSelectedPinnedEventID {
            state.pinnedEventsBannerState.setSelectedPinnedEventID(initialSelectedPinnedEventID)
            self.initialSelectedPinnedEventID = nil
        }
    }
    
    // AGENT-PLATFORM (Brief 0072, ADR-0083): follow the DM's other person.
    private func observeDMPresence(_ dmUserID: String?) {
        guard dmUserID != dmPresenceObservation?.userID else { return }
        dmPresenceObservation = nil
        state.dmRecipientDetails.presence = nil
        dmPresenceObservation = PresenceObservation(userID: dmUserID,
                                                    ownUserID: roomProxy.ownUserID,
                                                    service: presenceObserverService,
                                                    agentsStore: agentsStore) { [weak self] presence in
            self?.state.dmRecipientDetails.presence = presence
        }
    }
    
    private func updateRoomInfo(_ roomInfo: RoomInfoProxyProtocol) {
        state.roomTitle = roomInfo.displayNameOrID
        state.roomAvatar = roomInfo.avatar
        state.dmRecipientDetails.statusEmoji = roomInfo.statusEmoji
        observeDMPresence(roomInfo.dmUserID)
        updateMemberCount(roomInfo: roomInfo, members: roomProxy.membersPublisher.value) // AGENT-PLATFORM (1.0.4)
        state.hasOngoingCall = roomInfo.hasCallToJoin(ownUserID: roomProxy.ownUserID) // AGENT-PLATFORM (1.0.5)
        state.activeRoomCallIntent = roomInfo.activeRoomCallIntent
        state.hasSuccessor = roomInfo.successor != nil
        state.isDM = roomInfo.isDM
        // AGENT-PLATFORM (Brief 0063/0067): every non-DM room offers a voice call (ADR-0079 D3).
        state.canStartGroupVoiceCall = !roomInfo.isDM
        
        let pinnedEventIDs = roomInfo.pinnedEventIDs
        // Only update the loading state of the banner
        if state.pinnedEventsBannerState.isLoading {
            state.pinnedEventsBannerState = .loading(numbersOfEvents: pinnedEventIDs.count)
        }
        
        switch (roomInfo.isDM, roomInfo.joinRule) {
        case (false, .knock), (false, .knockRestricted):
            state.isKnockableRoom = true
        default:
            state.isKnockableRoom = false
        }
        
        if let powerLevels = roomInfo.powerLevels {
            state.canSendMessage = powerLevels.canOwnUserSendMessage(isEncrypted: roomInfo.isEncrypted)
            state.canJoinCall = powerLevels.canOwnUserJoinCall()
            state.canAcceptKnocks = powerLevels.canOwnUserInvite()
            state.canDeclineKnocks = powerLevels.canOwnUserKick()
            state.canBan = powerLevels.canOwnUserBan()
        }
        
        state.roomHistorySharingState = roomInfo.historySharingState
    }
    
    // AGENT-PLATFORM (Brief 0083, question 392): no count yet is no line, never «0 members». AGENT-PLATFORM (1.0.4):
    // people only, the agents the room's member hint names left out.
    private func updateMemberCount(roomInfo: RoomInfoProxyProtocol, members: [RoomMemberProxyProtocol]) {
        let count = SpiralRoomPeople.joinedCount(of: roomInfo, members: members)
        state.memberCount = roomInfo.isDM || count < 1 ? nil : count
    }
    
    private func setupPinnedEventsTimelineItemProviderIfNeeded() {
        guard pinnedEventsTimelineItemProvider == nil else {
            return
        }
        
        Task {
            guard case let .success(pinnedEventsTimeline) = await roomProxy.pinnedEventsTimeline() else {
                return
            }
            
            if pinnedEventsTimelineItemProvider == nil {
                pinnedEventsTimelineItemProvider = pinnedEventsTimeline.timelineItemProvider
            }
        }
    }
    
    private func acceptKnock(eventID: String) async {
        guard case let .loaded(requests) = roomProxy.knockRequestsStatePublisher.value,
              let request = requests.first(where: { $0.eventID == eventID }) else {
            return
        }
        
        state.handledEventIDs.insert(eventID)
        switch await request.accept() {
        case .success:
            break
        case .failure:
            userIndicatorController.submitIndicator(.init(id: Self.errorIndicatorIdentifier, type: .toast, title: L10n.errorUnknown))
            state.handledEventIDs.remove(eventID)
        }
    }
    
    private func markAllKnocksAsSeen() async {
        guard case let .loaded(requests) = roomProxy.knockRequestsStatePublisher.value else {
            return
        }
        state.handledEventIDs.formUnion(Set(requests.map(\.eventID)))
        
        let failedIDs = await withTaskGroup(of: (String, Result<Void, KnockRequestProxyError>).self) { group in
            for request in requests {
                group.addTask {
                    await (request.eventID, request.markAsSeen())
                }
            }
            
            var failedIDs = [String]()
            for await result in group where result.1.isFailure {
                failedIDs.append(result.0)
            }
            return failedIDs
        }
        state.handledEventIDs.subtract(failedIDs)
    }
    
    private func handleTappedPinnedEventsBanner() {
        analyticsService.trackInteraction(name: .PinnedMessageBannerClick)
        if let eventID = state.pinnedEventsBannerState.selectedPinnedEventID {
            Task {
                switch await roomProxy.loadOrFetchEventDetails(for: eventID) {
                case .success(let event):
                    if userSettings.app.threadsEnabled,
                       let threadRootEventID = event.threadRootEventId() {
                        actionsSubject.send(.focusEvent(eventID: threadRootEventID))
                        actionsSubject.send(.displayThread(threadRootEventID: threadRootEventID, focussedEventID: eventID))
                    } else {
                        actionsSubject.send(.focusEvent(eventID: eventID))
                    }
                case .failure:
                    userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
                }
            }
        }
        state.pinnedEventsBannerState.previousPin()
    }
    
    // MARK: Loading indicators
    
    private static let loadingIndicatorIdentifier = "\(RoomScreenViewModel.self)-Loading"
    private static let errorIndicatorIdentifier = "\(RoomScreenViewModel.self)-Error"
    
    private func showLoadingIndicator() {
        userIndicatorController.submitIndicator(.init(id: Self.loadingIndicatorIdentifier, type: .toast, title: L10n.commonLoading))
    }
    
    private func hideLoadingIndicator() {
        userIndicatorController.retractIndicatorWithId(Self.loadingIndicatorIdentifier)
    }
}

extension RoomScreenViewModel {
    static func mock(roomProxyMock: JoinedRoomProxyMock,
                     userSession: UserSessionProtocol = UserSessionMock(.init())) -> RoomScreenViewModel {
        RoomScreenViewModel(userSession: userSession,
                            roomProxy: roomProxyMock,
                            initialSelectedPinnedEventID: nil,
                            ongoingCallRoomIDPublisher: .init(.init(nil)),
                            analyticsService: AnalyticsServiceMock(.init()),
                            userIndicatorController: UserIndicatorControllerMock())
    }
}

private extension KnockRequestInfo {
    init(from proxy: KnockRequestProxyProtocol) {
        self.init(displayName: proxy.displayName,
                  avatarURL: proxy.avatarURL,
                  userID: proxy.userID,
                  reason: proxy.reason,
                  eventID: proxy.eventID)
    }
}
