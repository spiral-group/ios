//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import AnalyticsEvents
import Combine
import MatrixRustSDK
import SwiftUI

typealias HomeScreenViewModelType = StateStoreViewModel<HomeScreenViewState, HomeScreenViewAction>

class HomeScreenViewModel: HomeScreenViewModelType, HomeScreenViewModelProtocol {
    private let userSession: UserSessionProtocol
    private let availableSessionsPublisher: CurrentValuePublisher<[UserSessionDetails], Never>
    private let spaceFilterSubject: CurrentValueSubject<SpaceServiceFilter?, Never>
    private let analyticsService: AnalyticsServiceProtocol
    private let userSettings: UserSettings
    private let userIndicatorController: UserIndicatorControllerProtocol
    
    private let roomSummaryProvider: RoomSummaryProviderProtocol?
    /// AGENT-PLATFORM (1.0.3 A2): tells the person's own assistant's invite from any other.
    private var assistantInviteWatch: AssistantInviteSpacesWatch?
    
    // AGENT-PLATFORM (1.0.3): the decline alert on screen and its room, taken down if the answer forbids declining.
    private var declineAlertID: UUID?
    private var declineAlertRoomID: String?
    
    // AGENT-PLATFORM (1.0.5): a loaded list that has stayed without rooms says so, though the server still counts some.
    private let emptinessDelay: Duration
    private var emptinessTask: Task<Void, Never>?
    private var isEmptinessSettled = false
    
    private var actionsSubject: PassthroughSubject<HomeScreenViewModelAction, Never> = .init()
    var actions: AnyPublisher<HomeScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    // swiftlint:disable:next function_body_length
    init(userSession: UserSessionProtocol,
         availableSessionsPublisher: CurrentValuePublisher<[UserSessionDetails], Never>,
         selectedRoomPublisher: CurrentValuePublisher<String?, Never>,
         analyticsService: AnalyticsServiceProtocol,
         bugReportService: BugReportServiceProtocol,
         userIndicatorController: UserIndicatorControllerProtocol,
         assistantInviteUnconfirmedLimit: Duration = .seconds(30), // AGENT-PLATFORM (1.0.3): tests shorten the bound
         emptinessDelay: Duration = .seconds(2)) { // AGENT-PLATFORM (1.0.5): Android's `emptinessDelay`
        self.emptinessDelay = emptinessDelay
        self.userSession = userSession
        self.availableSessionsPublisher = availableSessionsPublisher
        self.analyticsService = analyticsService
        userSettings = userSession.userSettings
        self.userIndicatorController = userIndicatorController
        
        spaceFilterSubject = CurrentValueSubject<SpaceServiceFilter?, Never>(nil)
        
        roomSummaryProvider = userSession.clientProxy.roomSummaryProvider
        
        super.init(initialViewState: .init(bindings: .init(filtersState: .init(userSettings: userSession.userSettings))),
                   mediaProvider: userSession.mediaProvider)
        
        if let agentsStore = userSession.agentsStore { // AGENT-PLATFORM (1.0.3 A2)
            assistantInviteWatch = AssistantInviteSpacesWatch(store: agentsStore, unconfirmedLimit: assistantInviteUnconfirmedLimit) { [weak self] in
                self?.updateRooms()
            }
            // AGENT-PLATFORM (question 359): whose an assistant is decides its row's Leave; the Agents tab keeps it read.
            agentsStore.observe { [weak self] in
                guard let self else { return false }
                if state.rooms.contains(where: { $0.dmUserID.map(SpiralAppPostSession.isAgent) == true }) {
                    updateRooms()
                }
                return true
            }
        }
        
        if userSettings.app.globalSearchEnabled {
            state.isRoomListSearchEnabled = false
        }
        
        // AGENT-PLATFORM (Brief 0072, ADR-0083): the online dot on DM rows.
        // The service polls the DMs on screen (`updateVisibleItemRange` tells
        // it which); a change re-derives the rows, identity by room id, so
        // only the changed rows redraw.
        userSession.presenceObserverService?.presencePublisher
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateRooms() }
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (1.0.5): the first run comes here with the recovery still going, so the banner waits for its end. The
        // flag takes the same two hops as the state, which is sent before it.
        userSession.sessionSecurityStatePublisher
            .combineLatest(userSession.clientProxy.secureBackupController.isConfirmingRecoveryKey.receive(on: DispatchQueue.main))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] securityState, isConfirmingRecoveryKey in
                guard let self else { return }
                
                switch securityState.recoveryState {
                case .incomplete where isConfirmingRecoveryKey: // AGENT-PLATFORM (1.0.5)
                    state.securityBannerMode = .none
                case .disabled:
                    if !state.securityBannerMode.isDismissed {
                        state.securityBannerMode = .show(.setUpRecovery)
                    }
                case .incomplete:
                    state.securityBannerMode = .show(.recoveryOutOfSync)
                default:
                    state.securityBannerMode = .none
                }
            }
            .store(in: &cancellables)
        
        userSession.sessionSecurityStatePublisher
            .receive(on: DispatchQueue.main)
            .filter { state in
                state.verificationState != .unknown
                    && state.recoveryState != .settingUp
                    && state.recoveryState != .unknown
            }
            .sink { [weak self] state in
                guard let self else { return }
                
                self.analyticsService.updateUserProperties(AnalyticsEvent.newVerificationStateUserProperty(verificationState: state.verificationState, recoveryState: state.recoveryState))
                self.analyticsService.trackSessionSecurityState(state)
            }
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (decision 301): no space filter while spaces are hidden.
        if userSettings.app.spacesEnabled {
            userSession.clientProxy.spaceService.spaceFilterPublisher
                .receive(on: DispatchQueue.main)
                .sink { [weak self] filters in
                    guard let self else { return }
                    
                    state.shouldShowSpaceFilters = !filters.isEmpty
                    
                    if let selectedSpaceFilter = spaceFilterSubject.value,
                       !filters.contains(selectedSpaceFilter) {
                        // Clear the spaces filter if the space has been left.
                        spaceFilterSubject.send(nil)
                    }
                }
                .store(in: &cancellables)
        }
        
        selectedRoomPublisher
            .weakAssign(to: \.state.selectedRoomID, on: self)
            .store(in: &cancellables)
        
        userSettings.account.showAllRoomListActivityPublisher
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.updateRooms()
            }
            .store(in: &cancellables)
        
        userSettings.account.seenInvitesPublisher
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.updateRooms()
            }
            .store(in: &cancellables)
        
        setupInvitesSubscription()
        
        userSettings.app.hasSeenNewSoundBannerPublisher
            .sink { [weak self] hasSeenNewSoundBanner in
                self?.state.shouldShowNewSoundBanner = !hasSeenNewSoundBanner
            }
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (1.0.5, Q9 group 5): upstream's rule, only with several accounts until it's dismissed; the long
        // press on the Settings tab it teaches dismisses it too (`UserSessionFlowCoordinator.presentAccountSwitcher`).
        availableSessionsPublisher
            .combineLatest(userSettings.app.hasSeenMultiAccountGestureBannerPublisher)
            .map { sessions, hasSeenMultiAccountGestureBanner in sessions.count > 1 && !hasSeenMultiAccountGestureBanner }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.shouldShowMultiAccountGestureBanner, on: self)
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (operator 2026-12-12): «Connecting…» as the title while sync isn't live.
        userSession.clientProxy.isConnectingPublisher
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.isConnecting, on: self)
            .store(in: &cancellables)
        
        userSession.clientProxy.hideInviteAvatarsPublisher
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.hideInviteAvatars, on: self)
            .store(in: &cancellables)
        
        spaceFilterSubject
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.selectedSpaceFilter, on: self)
            .store(in: &cancellables)
        
        bugReportService.lastCrashEventIDSubject
            .compactMap { $0 }
            .first()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.presentCrashedLastRunAlert()
            }
            .store(in: &cancellables)
        
        Task {
            state.reportRoomEnabled = await userSession.clientProxy.isReportRoomSupported
        }
        
        let isSearchFieldFocused = context.$viewState.map(\.bindings.isSearchFieldFocused)
        let searchQuery = context.$viewState.map(\.bindings.searchQuery)
        let activeFilters = context.$viewState.map(\.bindings.filtersState.activeFilters)
        isSearchFieldFocused
            .combineLatest(searchQuery, activeFilters, spaceFilterSubject)
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] isSearchFieldFocused, _, _, _ in
                guard let self else { return }
                // isSearchFieldFocused` is sometimes turning to true after cancelling the search. So to be extra sure we are updating the values correctly we read them directly in the next run loop, and we add a small delay if the value has changed
                let delay = isSearchFieldFocused == self.context.viewState.bindings.isSearchFieldFocused ? 0.0 : 0.05
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    self.updateFilter()
                }
            }
            .store(in: &cancellables)
        
        setupRoomListSubscriptions()
        
        updateRooms()
        
        if let roomSummaryProvider {
            updateRoomListMode(with: roomSummaryProvider.statePublisher.value,
                               hasRooms: !roomSummaryProvider.roomListPublisher.value.isEmpty)
        }
        
        // Fall back to the skeletons if the cached rooms take too long to publish.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, state.roomListMode == .awaitingCachedRooms else { return }
            state.roomListMode = .skeletons
        }
    }
    
    // MARK: - Public
    
    // swiftlint:disable:next function_body_length // AGENT-PLATFORM: Spiral's actions on top of upstream's.
    override func process(viewAction: HomeScreenViewAction) {
        switch viewAction {
        case .selectRoom(let roomIdentifier):
            actionsSubject.send(.presentRoom(roomIdentifier: roomIdentifier))
        case .detachRoom(let roomIdentifier):
            actionsSubject.send(.detachRoom(roomIdentifier: roomIdentifier))
        case .showRoomDetails(let roomIdentifier):
            actionsSubject.send(.presentRoomDetails(roomIdentifier: roomIdentifier))
        case .leaveRoom(let roomIdentifier):
            startLeaveRoomProcess(roomID: roomIdentifier)
        case .confirmLeaveRoom(let roomIdentifier):
            guard offersLeave(roomID: roomIdentifier) else { return } // AGENT-PLATFORM (1.0.4): asked again on confirm
            Task { await leaveRoom(roomID: roomIdentifier) }
        case .reportRoom(let roomIdentifier):
            // AGENT-PLATFORM (1.0.4, AD62): Report room can leave the room too, so a chat with no Leave has no Report.
            guard offersLeave(roomID: roomIdentifier) else { return }
            actionsSubject.send(.presentReportRoom(roomIdentifier: roomIdentifier))
        case .setupRecovery, .confirmRecoveryKey:
            actionsSubject.send(.presentRecoveryKeyScreen)
        case .resetEncryption:
            actionsSubject.send(.presentEncryptionResetScreen)
        case .skipRecoveryKeyConfirmation:
            state.securityBannerMode = .dismissed
        case .dismissNewSoundBanner:
            userSettings.app.hasSeenNewSoundBanner = true
        case .dismissMultiAccountGestureBanner: // AGENT-PLATFORM (1.0.5, Q9 group 5)
            userSettings.app.hasSeenMultiAccountGestureBanner = true
        case .screenAppeared:
            screenAppeared() // AGENT-PLATFORM (1.0.3 A2)
        case .multiAccountAnnouncementAppeared:
            MXLog.info("The multi-account announcement has been seen.")
            userSettings.app.hasSeenMultiAccountAnnouncement = true
        case .dismissMultiAccountAnnouncement:
            state.bindings.isPresentingMultiAccountAnnouncement = false
        case .addAccount:
            state.bindings.isPresentingMultiAccountAnnouncement = false
            actionsSubject.send(.addAccount)
        case .updateVisibleItemRange(let range):
            roomSummaryProvider?.updateVisibleRange(range)
            // AGENT-PLATFORM (Brief 0072, ADR-0083): the DMs on screen are the
            // ones whose presence is worth asking for.
            let rooms = state.rooms
            let lower = max(0, min(range.lowerBound, rooms.count))
            let upper = max(lower, min(range.upperBound, rooms.count))
            userSession.presenceObserverService?.setObserved(Set(rooms[lower..<upper].compactMap(\.dmUserID)),
                                                              scope: "homeScreen")
        case .startChat:
            actionsSubject.send(.presentStartChatScreen)
        case .spaceFilters:
            if spaceFilterSubject.value != nil {
                spaceFilterSubject.send(nil)
            } else {
                state.bindings.spaceFiltersViewModel = ChatsSpaceFiltersScreenViewModel(spaceService: userSession.clientProxy.spaceService,
                                                                                        mediaProvider: userSession.mediaProvider)
                
                state.bindings.spaceFiltersViewModel?.actionsPublisher.sink { [weak self] action in
                    guard let self else { return }
                    
                    switch action {
                    case .confirm(let spaceServiceFilter):
                        spaceFilterSubject.send(spaceServiceFilter)
                        state.bindings.spaceFiltersViewModel = nil
                    case .cancel:
                        state.bindings.spaceFiltersViewModel = nil
                    }
                }
                .store(in: &cancellables)
            }
        case .markRoomAsUnread(let roomIdentifier):
            Task {
                guard case let .joined(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomIdentifier) else {
                    MXLog.error("Failed retrieving room for identifier: \(roomIdentifier)")
                    return
                }
                
                switch await roomProxy.flagAsUnread(true) {
                case .success:
                    analyticsService.trackInteraction(name: .MobileRoomListRoomContextMenuUnreadToggle)
                case .failure(let error):
                    MXLog.error("Failed marking room \(roomIdentifier) as unread with error: \(error)")
                }
            }
        case .markRoomAsRead(let roomIdentifier):
            Task {
                guard case let .joined(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomIdentifier) else {
                    MXLog.error("Failed retrieving room for identifier: \(roomIdentifier)")
                    return
                }
                
                switch await roomProxy.flagAsUnread(false) {
                case .success:
                    analyticsService.trackInteraction(name: .MobileRoomListRoomContextMenuUnreadToggle)
                    
                    if case .failure(let error) = await roomProxy.markAsRead(receiptType: userSettings.account.sharePresence ? .read : .readPrivate) {
                        MXLog.error("Failed marking room \(roomIdentifier) as read with error: \(error)")
                    }
                    // AGENT-PLATFORM (Brief 0083, question 363): the chat opens at "New", which you've just said is read.
                    if case .failure(let error) = await roomProxy.markAsRead(receiptType: .fullyRead) {
                        MXLog.error("Failed marking room \(roomIdentifier) as fully read with error: \(error)")
                    }
                case .failure(let error):
                    MXLog.error("Failed flagging room \(roomIdentifier) as read with error: \(error)")
                }
            }
        case .markRoomAsFavourite(let roomIdentifier, let isFavourite):
            Task {
                await markRoomAsFavourite(roomIdentifier, isFavourite: isFavourite)
            }
        case .acceptInvite(let roomIdentifier):
            Task {
                await acceptInvite(roomID: roomIdentifier)
            }
        case .declineInvite(let roomIdentifier):
            confirmDecliningInvite(roomID: roomIdentifier) // AGENT-PLATFORM (1.0.3 A2)
        }
    }
    
    private func presentCrashedLastRunAlert() {
        guard userSettings.account.bugReportRageshakeConfiguration.publisher.value.isEnabled else { return }
        
        // Delay setting the alert otherwise it automatically gets dismissed. Same as the force logout one.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            state.bindings.alertInfo = AlertInfo(id: UUID(),
                                                 title: L10n.crashDetectionDialogContent(InfoPlistReader.main.bundleDisplayName),
                                                 primaryButton: .init(title: L10n.actionNo, action: nil),
                                                 secondaryButton: .init(title: L10n.actionYes) { [weak self] in
                                                     self?.actionsSubject.send(.presentFeedbackScreen)
                                                 })
        }
    }
    
    // MARK: - Private
    
    private func updateFilter() {
        if state.shouldHideRoomList {
            roomSummaryProvider?.setFilter(.excludeAll)
        } else if state.bindings.isSearchFieldFocused {
            roomSummaryProvider?.setFilter(.search(query: state.bindings.searchQuery))
        } else if let spaceFilter = spaceFilterSubject.value {
            roomSummaryProvider?.setFilter(.rooms(roomsIDs: spaceFilter.descendants,
                                                  filters: state.bindings.filtersState.activeFilters.set))
        } else {
            roomSummaryProvider?.setFilter(.all(filters: state.bindings.filtersState.activeFilters.set))
        }
    }
    
    private func setupRoomListSubscriptions() {
        guard let roomSummaryProvider else {
            MXLog.error("Room summary provider unavailable")
            return
        }
        
        // Combined so that the mode and the rooms are always updated from the same pair of
        // values: the state can report loaded before the first summaries have published and
        // flipping to .rooms then would flash an empty list.
        roomSummaryProvider.statePublisher
            .combineLatest(roomSummaryProvider.roomListPublisher)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state, rooms in
                guard let self else { return }
                
                updateRooms()
                updateRoomListMode(with: state, hasRooms: !rooms.isEmpty)
            }
            .store(in: &cancellables)
    }
    
    private func setupInvitesSubscription() {
        // The main room list is filtered and paginated so the invites are looked up in the static one.
        userSession.clientProxy.staticRoomSummaryProvider.roomListPublisher
            .combineLatest(userSettings.app.prominentInvitesFilterEnabledPublisher, spaceFilterSubject)
            .map { rooms, isEnabled, spaceFilter -> Bool? in
                guard isEnabled else { return nil }
                return rooms
                    .filter { $0.joinRequestType?.isInvite == true }
                    .contains { spaceFilter?.descendants.contains($0.id) ?? true }
            }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.bindings.filtersState.hasInvites, on: self)
            .store(in: &cancellables)
    }
    
    private func updateRoomListMode(with roomSummaryProviderState: RoomSummaryProviderState, hasRooms: Bool) {
        let isFiltering = state.bindings.filtersState.isFiltering || state.selectedSpaceFilter != nil || state.bindings.isSearchFieldFocused
        
        settleEmptiness(isLoaded: roomSummaryProviderState.isLoaded, hasRooms: hasRooms, isFiltering: isFiltering) // AGENT-PLATFORM (1.0.5)
        
        let roomListMode: HomeScreenRoomListMode = if !roomSummaryProviderState.isLoaded {
            .skeletons // Still loading.
        } else if roomSummaryProviderState.totalNumberOfRooms == 0 {
            .empty // Loaded, there are no rooms at all.
        } else if hasRooms || isFiltering {
            .rooms // Loaded and the summaries have published (or filtered down to nothing).
        } else if isEmptinessSettled {
            .empty // AGENT-PLATFORM (1.0.5): the server counts a room the list leaves out (one the person was removed from).
        } else if state.roomListMode == .skeletons || state.roomListMode == .awaitingCachedRooms {
            state.roomListMode // Loaded but nothing published yet, flipping to .rooms would flash an empty list.
        } else {
            .rooms
        }
        
        guard roomListMode != state.roomListMode else {
            return
        }
        
        if roomListMode == .rooms, state.roomListMode == .skeletons || state.roomListMode == .awaitingCachedRooms {
            analyticsService.signpost.finishTransaction(.cachedRoomList)
            // AGENT-PLATFORM (1.0.5): the rooms are drawn once frames come on time again.
            Task {
                await OnTimeFrames.wait(atMost: .seconds(5))
                Signposter.markLaunchMoment(.chatsShown)
            }
        }
        
        state.roomListMode = roomListMode
        
        MXLog.info("Received room summary provider update, setting view room list mode to \"\(state.roomListMode)\"")
        // Delay user profile detail loading until after the initial room list loads
        if roomListMode == .rooms {
            Task {
                await self.userSession.clientProxy.loadUserProfileIfNeeded()
            }
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): Synapse counts a room the person was removed or banned from, and a withdrawn invite, which
    /// Rust's `nonLeft` filter leaves out, so the list can be loaded and counted, and stay empty. Its first reading being
    /// empty for `emptinessDelay`, with no filter on, settles it as empty, as on Android (`ChatsPresenter`). The state is
    /// loaded only once the sync's rooms are in Rust's store (`SlidingSync::handle_response`), so the delay covers
    /// building their summaries, not the network. A room that comes later replaces the empty state at once.
    private func settleEmptiness(isLoaded: Bool, hasRooms: Bool, isFiltering: Bool) {
        guard isLoaded, !hasRooms, roomSummaryProvider?.hasReadRooms == true else {
            emptinessTask?.cancel()
            emptinessTask = nil
            isEmptinessSettled = false
            return
        }
        guard !isEmptinessSettled, emptinessTask == nil || isFiltering else { return }
        emptinessTask?.cancel()
        emptinessTask = nil
        guard !isFiltering else { return } // Settled once the filters are off again for the whole delay.
        
        emptinessTask = Task { [weak self, emptinessDelay] in
            try? await Task.sleep(for: emptinessDelay)
            guard !Task.isCancelled, let self, let roomSummaryProvider else { return }
            emptinessTask = nil
            isEmptinessSettled = true
            updateRoomListMode(with: roomSummaryProvider.statePublisher.value, hasRooms: !roomSummaryProvider.roomListPublisher.value.isEmpty)
        }
    }
    
    private func updateRooms() {
        guard let roomSummaryProvider else {
            MXLog.error("Room summary provider unavailable")
            return
        }
        
        var rooms = [HomeScreenRoom]()
        let seenInvites = userSettings.account.seenInvites
        // AGENT-PLATFORM (Brief 0072, ADR-0083)
        let presences = userSession.presenceObserverService?.presencePublisher.value ?? [:]
        
        for summary in roomSummaryProvider.roomListPublisher.value {
            let room = HomeScreenRoom(summary: summary,
                                      showAllActivity: userSettings.account.showAllRoomListActivity,
                                      seenInvites: seenInvites,
                                      presences: presences)
            rooms.append(room)
        }
        
        state.rooms = markingLeave(in: markingAssistantInvite(in: rooms)) // AGENT-PLATFORM (1.0.3 A2, question 359)
        dismissDeclineAlertNoLongerAllowed() // AGENT-PLATFORM (1.0.3)
    }
    
    /// AGENT-PLATFORM (question 359): the chat with the person's own assistant has no Leave, as on the chat's page —
    /// by the page's rule (`SpiralAgentProfile.offersLeave`), so an assistant whose owner is being read keeps none either.
    private func markingLeave(in rooms: [HomeScreenRoom]) -> [HomeScreenRoom] {
        guard let store = userSession.agentsStore else { return rooms }
        var rooms = rooms
        for index in rooms.indices where rooms[index].type == .room {
            guard let userID = rooms[index].dmUserID,
                  let profile = SpiralAgentProfile(userID: userID, ownership: store.ownership(matrixUserID: userID)) else { continue }
            rooms[index].offersLeave = profile.offersLeave
        }
        return rooms
    }
    
    /// AGENT-PLATFORM (1.0.3 A2): Chats showing again asks again about an assistant's invite whose owner couldn't be told.
    private func screenAppeared() {
        assistantInviteWatch?.refreshIfUnconfirmed()
        // Use a task otherwise the presentation isn't animated.
        Task { presentMultiAccountAnnouncementIfNeeded() }
    }
    
    /// AGENT-PLATFORM (1.0.3 A2): the person's own assistant waits on top of Chats until they start their chat with it.
    private func markingAssistantInvite(in rooms: [HomeScreenRoom]) -> [HomeScreenRoom] {
        let isCandidate = { (room: HomeScreenRoom) in
            guard case .invite = room.type else { return false }
            // 1.0.4: a direct invite whose sender couldn't be read is one too.
            return AssistantInvite.isCandidate(inviterID: room.inviter?.id, isDirect: room.isDirect)
        }
        assistantInviteWatch?.update(isNeeded: rooms.contains(where: isCandidate))
        guard let assistantInviteWatch else { return rooms }
        
        var rooms = rooms
        for index in rooms.indices where isCandidate(rooms[index]) {
            rooms[index].assistantInvite = assistantInviteWatch.invite(inviterID: rooms[index].inviter?.id, isDirect: rooms[index].isDirect)
        }
        if let index = rooms.firstIndex(where: { $0.assistantInvite == .own }), index > 0 {
            rooms.insert(rooms.remove(at: index), at: 0)
        }
        return rooms
    }
    
    private func markRoomAsFavourite(_ roomID: String, isFavourite: Bool) async {
        guard case let .joined(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomID) else {
            MXLog.error("Failed retrieving room for identifier: \(roomID)")
            return
        }
        
        switch await roomProxy.flagAsFavourite(isFavourite) {
        case .success:
            analyticsService.trackInteraction(name: .MobileRoomListRoomContextMenuFavouriteToggle)
        case .failure(let error):
            MXLog.error("Failed marking room \(roomID) as favourite: \(isFavourite) with error: \(error)")
        }
    }
    
    private static let leaveRoomLoadingID = "LeaveRoomLoading"
    
    private func startLeaveRoomProcess(roomID: String) {
        Task { [self] in
            defer {
                userIndicatorController.retractIndicatorWithId(Self.leaveRoomLoadingID)
            }
            userIndicatorController.submitIndicator(UserIndicator(id: Self.leaveRoomLoadingID, type: .modal, title: L10n.commonLoading, persistent: true))
            
            guard case let .joined(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomID) else {
                state.bindings.alertInfo = AlertInfo(id: UUID(), title: L10n.errorUnknown)
                return
            }
            
            guard roomProxy.infoPublisher.value.joinedMembersCount > 1 else {
                state.bindings.leaveRoomAlertItem = LeaveRoomAlertItem(roomID: roomID,
                                                                       isDM: roomProxy.infoPublisher.value.isDM,
                                                                       state: roomProxy.infoPublisher.value.isPrivate ?? true ? .empty : .public)
                return
            }
            
            if !roomProxy.infoPublisher.value.isDM {
                if case let .success(ownMember) = await roomProxy.getMember(userID: roomProxy.ownUserID),
                   ownMember.role.isOwner {
                    // Manually check that the room's members are up to date before continuing.
                    await roomProxy.updateMembers()
                    var isLastOwner = true
                    for member in roomProxy.membersPublisher.value where member.userID != roomProxy.ownUserID && member.membership == .join {
                        if member.role.isOwner {
                            isLastOwner = false
                            break
                        }
                    }
                    
                    if isLastOwner {
                        state.bindings.alertInfo = .init(id: UUID(),
                                                         title: L10n.leaveRoomAlertSelectNewOwnerTitle,
                                                         message: L10n.leaveRoomAlertSelectNewOwnerSubtitle,
                                                         primaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil),
                                                         secondaryButton: .init(title: L10n.leaveRoomAlertSelectNewOwnerAction, role: .destructive) { [weak self] in
                                                             self?.actionsSubject.send(.transferOwnership(roomIdentifier: roomID))
                                                         })
                        return
                    }
                }
            }
            
            state.bindings.leaveRoomAlertItem = LeaveRoomAlertItem(roomID: roomID, isDM: roomProxy.infoPublisher.value.isDM, state: roomProxy.infoPublisher.value.isPrivate ?? true ? .private : .public)
        }
    }
    
    private func leaveRoom(roomID: String) async {
        defer {
            userIndicatorController.retractIndicatorWithId(Self.leaveRoomLoadingID)
        }
        userIndicatorController.submitIndicator(UserIndicator(id: Self.leaveRoomLoadingID, type: .modal, title: L10n.commonLeavingRoom, persistent: true))
        
        guard case let .joined(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomID),
              case .success = await roomProxy.leaveRoom() else {
            state.bindings.alertInfo = AlertInfo(id: UUID(), title: L10n.errorUnknown)
            return
        }
        
        userIndicatorController.submitIndicator(UserIndicator(id: UUID().uuidString,
                                                              type: .toast,
                                                              title: L10n.commonCurrentUserLeftRoom,
                                                              icon: \.check))
        actionsSubject.send(.roomLeft(roomIdentifier: roomID))
    }
    
    // MARK: Multi-account announcement
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-5, question Q7): upstream's announcement is never shown.
    private static let announcesMultiAccount = false
    
    private func presentMultiAccountAnnouncementIfNeeded() {
        // AGENT-PLATFORM (1.0.4, multi-account iOS-5, question Q7): never announced; the accounts are in Settings, and
        // a long press on the Settings tab opens them.
        guard Self.announcesMultiAccount else { return }
        // Never announce it to someone who already uses several accounts, even once they've removed some.
        if availableSessionsPublisher.value.count > 1, !userSettings.app.hasSeenMultiAccountAnnouncement {
            MXLog.info("Several accounts are signed in, marking the multi-account announcement as seen.")
            userSettings.app.hasSeenMultiAccountAnnouncement = true
        }
        
        // An unverified session gets the identity confirmation cover first, the room list appears again once it's dismissed.
        // AGENT-PLATFORM (1.0.4, multi-account Q9): no flag to check, multi-account is the only path.
        guard !userSettings.app.hasSeenMultiAccountAnnouncement,
              userSession.sessionSecurityStatePublisher.value.verificationState == .verified,
              !state.bindings.isPresentingMultiAccountAnnouncement else {
            return
        }
        
        MXLog.info("Presenting the multi-account announcement.")
        state.bindings.isPresentingMultiAccountAnnouncement = true
    }
    
    // MARK: Invites
    
    private func acceptInvite(roomID: String) async {
        defer {
            userIndicatorController.retractIndicatorWithId(roomID)
        }
        
        userIndicatorController.submitIndicator(UserIndicator(id: roomID, type: .modal, title: L10n.commonLoading, persistent: true))
        
        guard case let .invited(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomID) else {
            displayError()
            return
        }
        
        switch await userSession.clientProxy.joinRoom(roomID, via: []) {
        case .success:
            await finishAcceptInvite(roomProxy: roomProxy)
        case .failure(let error):
            switch error {
            case .invalidInvite:
                displayError(title: L10n.dialogTitleError, message: L10n.errorInvalidInvite)
            default:
                displayError()
            }
        }
    }
    
    private func finishAcceptInvite(roomProxy: InvitedRoomProxyProtocol) async {
        if roomProxy.info.isSpace {
            let spaceService = userSession.clientProxy.spaceService
            
            switch await spaceService.spaceRoomList(spaceID: roomProxy.id) {
            case .success(let spaceRoomListProxy):
                actionsSubject.send(.presentSpace(spaceRoomListProxy))
            case .failure(let error):
                MXLog.error("Failed to get the space room list after accepting invite: \(error)")
                displayError()
                return
            }
        } else {
            actionsSubject.send(.presentRoom(roomIdentifier: roomProxy.id))
        }
        
        analyticsService.trackJoinedRoom(isDM: roomProxy.info.isDirect,
                                         isSpace: roomProxy.info.isSpace,
                                         activeMemberCount: UInt(roomProxy.info.activeMembersCount))
        userSettings.account.seenInvites.remove(roomProxy.id)
    }
    
    /// AGENT-PLATFORM (1.0.3 A2, ADR-0017): the assistant's chat is never declined; its row offers no way to.
    private func confirmDecliningInvite(roomID: String) {
        guard allowsDecline(roomID: roomID) else { return }
        Task { await showDeclineInviteConfirmationAlert(roomID: roomID) }
    }
    
    /// AGENT-PLATFORM (1.0.3): asked when the alert opens and again when it is confirmed, as the answer about whose
    /// assistant asks can arrive in between.
    private func allowsDecline(roomID: String) -> Bool {
        guard state.rooms.first(where: { $0.id == roomID })?.assistantInvite.allowsDecline != false else {
            MXLog.error("Ignoring a decline of the assistant's invite to \(roomID)")
            return false
        }
        return true
    }
    
    /// AGENT-PLATFORM (1.0.3): a decline alert opened while it was allowed goes once the answer forbids it.
    private func dismissDeclineAlertNoLongerAllowed() {
        guard let roomID = declineAlertRoomID, state.bindings.alertInfo?.id == declineAlertID else { return }
        // AGENT-PLATFORM (1.0.4): an alert offering «Decline and block» also goes once the block no longer may be.
        let offeredBlock = state.bindings.alertInfo?.secondaryButton?.title == L10n.actionDeclineAndBlock
        let room = state.rooms.first { $0.id == roomID }
        let blockGone = offeredBlock && !(room?.inviter.map { offersBlock($0.id, roomID: roomID) } ?? false)
        if room?.assistantInvite.allowsDecline == false || blockGone {
            state.bindings.alertInfo = nil
            declineAlertRoomID = nil
        }
    }
    
    private func showDeclineInviteConfirmationAlert(roomID: String) async {
        guard let room = state.rooms.first(where: { $0.id == roomID }) else {
            displayError()
            return
        }
        
        let roomPlaceholder = room.isDirect ? (room.inviter?.displayName ?? room.name) : room.name
        let title = room.isDirect ? L10n.screenInvitesDeclineDirectChatTitle : L10n.screenInvitesDeclineChatTitle
        var message = room.isDirect ? L10n.screenInvitesDeclineDirectChatMessage(roomPlaceholder) : L10n.screenInvitesDeclineChatMessage(roomPlaceholder)
        if room.assistantInvite.declineNeedsWarning { // AGENT-PLATFORM (1.0.3): an assistant whose owner couldn't be told
            message += "\n\n" + UntranslatedL10n.screenInvitesAssistantDeclineWarningSpiral
        }
        
        let alertID = UUID()
        declineAlertID = alertID // AGENT-PLATFORM (1.0.3)
        declineAlertRoomID = roomID
        if await userSession.clientProxy.isReportRoomSupported, let userID = room.inviter?.id, offersBlock(userID, roomID: roomID) {
            state.bindings.alertInfo = .init(id: alertID,
                                             title: title,
                                             message: message,
                                             primaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil),
                                             secondaryButton: .init(title: L10n.actionDeclineAndBlock, role: .destructive) { [weak self] in self?.declineAndBlockInvite(userID: userID, roomID: roomID) },
                                             verticalButtons: [.init(title: L10n.actionDecline) { [weak self] in Task { await self?.declineInvite(roomID: room.id) } }])
        } else {
            state.bindings.alertInfo = .init(id: alertID,
                                             title: title,
                                             message: message,
                                             primaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil),
                                             secondaryButton: .init(title: L10n.actionDecline, role: .destructive) { [weak self] in Task { await self?.declineInvite(roomID: room.id) } })
        }
    }
    
    private func declineAndBlockInvite(userID: String, roomID: String) {
        guard allowsDecline(roomID: roomID) else { return } // AGENT-PLATFORM (1.0.3): checked again on confirm
        guard offersBlock(userID, roomID: roomID) else { // AGENT-PLATFORM (1.0.4): and whether it may be the person's own agent
            MXLog.error("Ignoring a block of an agent whose owner isn't known")
            return
        }
        actionsSubject.send(.presentDeclineAndBlock(userID: userID, roomID: roomID))
    }
    
    /// AGENT-PLATFORM (1.0.4, AD63): an agent whose owner isn't known may be the person's own, so the invite offers no
    /// block for it (`SpiralBlockRule`); the spaces as last read decide. Nor an assistant's invite still being told
    /// (`AssistantInvite` other than `none`): its «someone else's» may be the first read of a new account, read again.
    private func offersBlock(_ userID: String, roomID: String) -> Bool {
        // `AssistantInvite.none`, spelled out: a bare `.none` beside an optional is `Optional.none`.
        let invite = state.rooms.first { $0.id == roomID }?.assistantInvite ?? AssistantInvite.none
        guard invite == AssistantInvite.none else { return false }
        return userSession.agentsStore?.offersBlock(userID: userID, isBlocked: false) ?? true
    }
    
    /// AGENT-PLATFORM (1.0.4, AD62): the row's Leave rule, for its confirm and for Report room.
    private func offersLeave(roomID: String) -> Bool {
        guard state.rooms.first(where: { $0.id == roomID })?.offersLeave != false else {
            MXLog.error("Ignoring a leave of a chat that offers none: \(roomID)")
            return false
        }
        return true
    }
    
    private func declineInvite(roomID: String) async {
        guard allowsDecline(roomID: roomID) else { return } // AGENT-PLATFORM (1.0.3): checked again on confirm
        defer {
            userIndicatorController.retractIndicatorWithId(roomID)
        }
        
        userIndicatorController.submitIndicator(UserIndicator(id: roomID, type: .modal, title: L10n.commonLoading, persistent: true))
        
        guard case let .invited(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomID) else {
            displayError()
            return
        }
        
        let result = await roomProxy.rejectInvitation()
        
        switch result {
        case .success:
            userSession.notificationService.removeDeliveredMessageNotifications(for: roomID) // Normally handled by the room flow, but that's never presented in this case.
            userSettings.account.seenInvites.remove(roomID)
        case .failure:
            displayError()
        }
    }
    
    private func displayError(title: String? = nil, message: String? = nil) {
        state.bindings.alertInfo = .init(id: UUID(),
                                         title: title ?? L10n.commonError,
                                         message: message ?? L10n.errorUnknown)
    }
}
