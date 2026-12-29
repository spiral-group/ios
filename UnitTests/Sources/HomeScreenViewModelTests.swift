//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Foundation
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
final class HomeScreenViewModelTests {
    var viewModel: HomeScreenViewModelProtocol!
    var context: HomeScreenViewModelType.Context! {
        viewModel.context
    }
    
    var clientProxy: ClientProxyMock!
    var roomSummaryProvider: RoomSummaryProviderMock!
    var notificationService: NotificationServiceMock!
    private let userSettings: UserSettings
    /// The accounts on the phone, as the session manager publishes them. AGENT-PLATFORM (1.0.5, Q9 group 5)
    private var availableSessionsSubject: CurrentValueSubject<[UserSessionDetails], Never>!
    
    var cancellables = Set<AnyCancellable>()
    
    init() {
        userSettings = UserSettings.mock()
    }
    
    // AGENT-PLATFORM (operator 2026-12-12): the chats' title says «Connecting…» while sync isn't live, in place of a toast.
    @Test("The title says it is connecting while sync isn't live")
    func connectingTitle() async throws {
        let loadingState = CurrentValueSubject<ClientProxyLoadingState, Never>(.notLoading)
        setupViewModel(loadingState: loadingState)
        
        func waitUntil(_ isConnecting: Bool) async throws {
            for _ in 0..<200 where context.viewState.isConnecting != isConnecting {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(context.viewState.isConnecting == isConnecting)
        }
        
        try await waitUntil(false)
        loadingState.send(.loading)
        try await waitUntil(true)
        loadingState.send(.notLoading)
        try await waitUntil(false)
    }
    
    @Test("The title says it is connecting at once when opened offline, and not while the client is suspended")
    func connectingTitleOfflineAndSuspended() async throws {
        let reachability = CurrentValueSubject<HomeserverReachability, Never>(.unreachable)
        setupViewModel(reachability: reachability)
        
        for _ in 0..<30 where !context.viewState.isConnecting {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(context.viewState.isConnecting, "Within 0.3 s, well before a blip's second")
        
        reachability.send(.suspended)
        for _ in 0..<200 where context.viewState.isConnecting {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!context.viewState.isConnecting, "An intentional pause isn't a lost connection")
    }
    
    @Test("Selecting a room asks to present it")
    func selectRoom() async {
        setupViewModel()
        
        let mockRoomID = "mock_room_id"
        var correctResult = false
        var selectedRoomID = ""
        
        viewModel.actions
            .sink { action in
                switch action {
                case .presentRoom(let roomID):
                    correctResult = true
                    selectedRoomID = roomID
                default:
                    break
                }
            }
            .store(in: &cancellables)
        
        context.send(viewAction: .selectRoom(roomIdentifier: mockRoomID))
        await Task.yield()
        #expect(correctResult)
        #expect(mockRoomID == selectedRoomID)
    }
    
    @Test("Leaving a room shows a confirmation alert for that room")
    func leaveRoomAlert() async throws {
        setupViewModel()
        
        let mockRoomID = "1"
        
        clientProxy.roomForIdentifierClosure = { _ in .joined(JoinedRoomProxyMock(.init(id: mockRoomID, name: "Some room"))) }
        
        let deferred = deferFulfillment(context.$viewState) { value in
            value.bindings.leaveRoomAlertItem != nil
        }
        
        context.send(viewAction: .leaveRoom(roomIdentifier: mockRoomID))
        
        try await deferred.fulfill()
        
        #expect(context.leaveRoomAlertItem?.roomID == mockRoomID)
    }
    
    @Test
    func markingARoomAsReadTakesNewAwayToo() async {
        setupViewModel()
        let room = JoinedRoomProxyMock(.init(id: "1", name: "Some room"))
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        
        await waitForConfirmation("Both receipts", expectedCount: 2) { confirm in
            room.markAsReadReceiptTypeClosure = { _ in
                confirm()
                return .success(())
            }
            context.send(viewAction: .markRoomAsRead(roomIdentifier: "1"))
        }
        
        #expect(room.markAsReadReceiptTypeReceivedInvocations.contains(.fullyRead))
    }
    
    @Test("Failing to leave a room shows an error alert")
    func leaveRoomError() async throws {
        setupViewModel()
        
        let mockRoomID = "1"
        let room = JoinedRoomProxyMock(.init(id: mockRoomID, name: "Some room"))
        room.leaveRoomClosure = { .failure(.sdkError(ClientProxyMockError.generic)) }
        
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        
        let deferred = deferFulfillment(context.$viewState) { value in
            value.bindings.alertInfo != nil
        }
        
        context.send(viewAction: .confirmLeaveRoom(roomIdentifier: mockRoomID))
        
        try await deferred.fulfill()
        
        #expect(context.alertInfo != nil)
    }
    
    @Test("Leaving a room reports it as left without showing an alert")
    func leaveRoomSuccess() async throws {
        setupViewModel()
        
        let mockRoomID = "1"
        
        let room = JoinedRoomProxyMock(.init(id: mockRoomID, name: "Some room"))
        room.leaveRoomClosure = { .success(()) }
        
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        
        let deferred = deferFulfillment(viewModel.actions) { action in
            if case .roomLeft(let roomIdentifier) = action {
                return roomIdentifier == mockRoomID
            }
            return false
        }
        
        context.send(viewAction: .confirmLeaveRoom(roomIdentifier: mockRoomID))
        try await deferred.fulfill()
        #expect(context.alertInfo == nil)
    }
    
    @Test("Showing a room's details asks to present them")
    func showRoomDetails() async {
        setupViewModel()
        
        let mockRoomID = "1"
        var correctResult = false
        viewModel.actions
            .sink { action in
                switch action {
                case .presentRoomDetails(let roomIdentifier):
                    correctResult = roomIdentifier == mockRoomID
                default:
                    break
                }
            }
            .store(in: &cancellables)
        context.send(viewAction: .showRoomDetails(roomIdentifier: mockRoomID))
        await Task.yield()
        #expect(context.alertInfo == nil)
        #expect(correctResult)
    }
    
    @Test("The people filter only lists direct chats")
    func filters() async throws {
        setupViewModel()
        
        context.filtersState.activateFilter(.people)
        try await Task.sleep(for: .milliseconds(100))
        #expect(roomSummaryProvider.roomListPublisher.value.count == 2)
        #expect(roomSummaryProvider.roomListPublisher.value.first?.name == "Foundation and Earth")
    }
    
    @Test("Searching only lists the rooms whose names match the query")
    func search() async throws {
        setupViewModel()
        
        context.isSearchFieldFocused = true
        context.searchQuery = "lude to Found"
        try await Task.sleep(for: .milliseconds(100))
        #expect(roomSummaryProvider.roomListPublisher.value.first?.name == "Prelude to Foundation")
        #expect(roomSummaryProvider.roomListPublisher.value.count == 1)
    }
    
    @Test("Filters without any match show the empty state, unless searching")
    func filtersEmptyState() async throws {
        setupViewModel()
        
        context.filtersState.activateFilter(.people)
        context.filtersState.activateFilter(.favourites)
        try await Task.sleep(for: .milliseconds(100))
        #expect(context.viewState.shouldShowEmptyFilterState)
        context.isSearchFieldFocused = true
        #expect(!context.viewState.shouldShowEmptyFilterState)
    }
    
    @Test("The set up recovery banner shows while recovery is disabled and hides once it's enabled")
    func setUpRecoveryBannerState() async throws {
        // Given a view model without a visible security banner.
        let securityStateStateSubject = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .verified, recoveryState: .unknown))
        setupViewModel(securityStatePublisher: securityStateStateSubject.asCurrentValuePublisher())
        #expect(context.viewState.securityBannerMode == .none)
        
        // When the recovery state comes through as disabled.
        var deferred = deferFulfillment(context.$viewState) { $0.securityBannerMode == .show(.setUpRecovery) }
        securityStateStateSubject.send(.init(verificationState: .verified, recoveryState: .disabled))
        
        // Then the banner should be shown to set up recovery.
        try await deferred.fulfill()
        
        // When the recovery is enabled.
        deferred = deferFulfillment(context.$viewState) { $0.securityBannerMode == .none }
        securityStateStateSubject.send(.init(verificationState: .verified, recoveryState: .enabled))
        
        // Then the banner should no longer be shown.
        try await deferred.fulfill()
    }
    
    @Test("A dismissed set up recovery banner stays hidden when recovery is reported as disabled again")
    func dismissSetUpRecoveryBannerState() async throws {
        // Given a view model with the setup recovery banner shown.
        let securityStateStateSubject = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .verified, recoveryState: .unknown))
        setupViewModel(securityStatePublisher: securityStateStateSubject.asCurrentValuePublisher())
        var deferred = deferFulfillment(context.$viewState) { $0.securityBannerMode == .show(.setUpRecovery) }
        securityStateStateSubject.send(.init(verificationState: .verified, recoveryState: .disabled))
        try await deferred.fulfill()
        
        // When the banner is dismissed.
        deferred = deferFulfillment(context.$viewState) { $0.securityBannerMode == .dismissed }
        context.send(viewAction: .skipRecoveryKeyConfirmation)
        
        // Then the banner should no longer be shown.
        try await deferred.fulfill()
        
        // And when the recovery state comes through a second time the banner should still not be shown.
        let failure = deferFailure(context.$viewState, timeout: .milliseconds(300)) { $0.securityBannerMode != .dismissed }
        securityStateStateSubject.send(.init(verificationState: .verified, recoveryState: .disabled))
        try await failure.fulfill()
    }
    
    @Test("The out of sync recovery banner shows while recovery is incomplete and hides once it's enabled")
    func outOfSyncRecoveryBannerState() async throws {
        // Given a view model without a visible security banner.
        let securityStateStateSubject = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .verified, recoveryState: .unknown))
        setupViewModel(securityStatePublisher: securityStateStateSubject.asCurrentValuePublisher())
        #expect(context.viewState.securityBannerMode == .none)
        
        // When the recovery state comes through as incomplete.
        var deferred = deferFulfillment(context.$viewState) { $0.securityBannerMode == .show(.recoveryOutOfSync) }
        securityStateStateSubject.send(.init(verificationState: .verified, recoveryState: .incomplete))
        
        // Then the banner should be shown for out of sync recovery.
        try await deferred.fulfill()
        
        // When the recovery is enabled.
        deferred = deferFulfillment(context.$viewState) { $0.securityBannerMode == .none }
        securityStateStateSubject.send(.init(verificationState: .verified, recoveryState: .enabled))
        
        // Then the banner should no longer be shown.
        try await deferred.fulfill()
    }
    
    // AGENT-PLATFORM (1.0.5)
    @Test("The out of sync recovery banner waits for a recovery under way, and shows only if it ends without success", arguments: [true, false])
    func outOfSyncRecoveryBannerDuringConfirmation(succeeds: Bool) async throws {
        let isConfirming = CurrentValueSubject<Bool, Never>(true)
        let securityState = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .verified, recoveryState: .incomplete))
        setupViewModel(securityStatePublisher: securityState.asCurrentValuePublisher(), isConfirmingRecoveryKey: isConfirming)
        
        let early = deferFailure(context.$viewState, timeout: .milliseconds(300)) { $0.securityBannerMode != .none }
        try await early.fulfill()
        
        if succeeds {
            let never = deferFailure(context.$viewState, timeout: .milliseconds(300)) { $0.securityBannerMode != .none }
            securityState.send(.init(verificationState: .verified, recoveryState: .enabled))
            isConfirming.send(false)
            try await never.fulfill()
        } else {
            let deferred = deferFulfillment(context.$viewState) { $0.securityBannerMode == .show(.recoveryOutOfSync) }
            isConfirming.send(false)
            try await deferred.fulfill()
        }
    }
    
    @Test("The set up recovery banner starts creating the recovery key")
    func setUpRecovery() async throws {
        setupViewModel()
        
        let deferred = deferFulfillment(viewModel.actions) { $0 == .presentRecoveryKeyScreen }
        context.send(viewAction: .setupRecovery)
        try await deferred.fulfill()
    }
    
    @Test("The out of sync banner asks for the recovery key")
    func confirmRecoveryKey() async throws {
        setupViewModel()
        
        let deferred = deferFulfillment(viewModel.actions) { $0 == .presentRecoveryKeyScreen }
        context.send(viewAction: .confirmRecoveryKey)
        try await deferred.fulfill()
    }
    
    @Test("Invites show an unread dot until they've been seen")
    func inviteUnreadBadge() async throws {
        setupViewModel(invites: .rooms)
        var invites = context.viewState.rooms.invites
        #expect(invites.count == 2)
        
        for invite in invites {
            #expect(invite.badges.isDotShown)
        }
        
        let deferred = deferFulfillment(context.$viewState) { state in
            state.rooms.contains { room in
                room.roomID == invites[0].roomID && room.badges.isDotShown == false
            }
        }
        userSettings.account.seenInvites = Set(invites.compactMap(\.roomID))
        try await deferred.fulfill()
        invites = context.viewState.rooms.invites
        
        for invite in invites {
            #expect(!invite.badges.isDotShown)
        }
    }
    
    @Test("Accepting an invite presents the room and forgets that it was seen")
    func acceptInvite() async throws {
        setupViewModel(invites: .rooms)
        
        let invitedRoomIDs = context.viewState.rooms.invites.compactMap(\.roomID)
        userSettings.account.seenInvites = Set(invitedRoomIDs)
        #expect(invitedRoomIDs.count == 2)
        
        let deferred = deferFulfillment(viewModel.actions) { $0 == .presentRoom(roomIdentifier: invitedRoomIDs[0]) }
        context.send(viewAction: .acceptInvite(roomIdentifier: invitedRoomIDs[0]))
        try await deferred.fulfill()
        
        #expect(userSettings.account.seenInvites == [invitedRoomIDs[1]])
        #expect(!notificationService.removeDeliveredMessageNotificationsForCalled, "The notification will be dismissed when opening the room.")
    }
    
    @Test("Accepting a space invite presents the space and forgets that it was seen")
    func acceptSpaceInvite() async throws {
        setupViewModel(invites: .spaces)
        
        let invitedRoomIDs = context.viewState.rooms.invites.compactMap(\.roomID)
        userSettings.account.seenInvites = Set(invitedRoomIDs)
        #expect(invitedRoomIDs.count == 2)
        
        let deferred = deferFulfillment(viewModel.actions) {
            $0 == .presentSpace(SpaceRoomListProxyMock(.init(spaceServiceRoom: SpaceServiceRoom.mock(id: invitedRoomIDs[0], isSpace: true))))
        }
        context.send(viewAction: .acceptInvite(roomIdentifier: invitedRoomIDs[0]))
        try await deferred.fulfill()
        
        #expect(userSettings.account.seenInvites == [invitedRoomIDs[1]])
        #expect(!notificationService.removeDeliveredMessageNotificationsForCalled, "The notification will be dismissed when opening the room.")
    }
    
    @Test("Declining an invite rejects it, forgets that it was seen and removes its notifications")
    func declineInvite() async throws {
        setupViewModel(invites: .rooms)
        let invitedRoomIDs = context.viewState.rooms.invites.compactMap(\.roomID)
        userSettings.account.seenInvites = Set(invitedRoomIDs)
        #expect(invitedRoomIDs.count == 2)
        
        let deferred = deferFulfillment(context.$viewState) { $0.bindings.alertInfo != nil }
        context.send(viewAction: .declineInvite(roomIdentifier: invitedRoomIDs[0]))
        try await deferred.fulfill()
        
        var rejectCalled = false
        clientProxy.roomForIdentifierClosure = { _ in
            let roomProxy = InvitedRoomProxyMock(.init())
            roomProxy.rejectInvitationClosure = {
                rejectCalled = true
                return .success(())
            }
            
            return .invited(roomProxy)
        }
        context.viewState.bindings.alertInfo?.verticalButtons?[0].action?()
        
        // Wait for the async action to complete
        try await Task.sleep(for: .milliseconds(100))
        #expect(rejectCalled)
        
        #expect(userSettings.account.seenInvites == [invitedRoomIDs[1]])
        #expect(notificationService.removeDeliveredMessageNotificationsForCalled)
        #expect(notificationService.removeDeliveredMessageNotificationsForReceivedInvocations == [invitedRoomIDs[0]])
    }
    
    @Test("Declining and blocking an invite asks to present the decline and block screen")
    func declineAndBlockInvite() async throws {
        setupViewModel(invites: .rooms)
        let invitedRoomIDs = context.viewState.rooms.invites.compactMap(\.roomID)
        userSettings.account.seenInvites = Set(invitedRoomIDs)
        #expect(invitedRoomIDs.count == 2)
        
        let deferred = deferFulfillment(context.$viewState) { $0.bindings.alertInfo != nil }
        context.send(viewAction: .declineInvite(roomIdentifier: invitedRoomIDs[0]))
        try await deferred.fulfill()
        
        let deferredAction = deferFulfillment(viewModel.actions) { $0 == .presentDeclineAndBlock(userID: RoomMemberProxyMock.mockCharlie.userID, roomID: invitedRoomIDs[0]) }
        context.viewState.bindings.alertInfo?.secondaryButton?.action?()
        try await deferredAction.fulfill()
    }
    
    @Test("The new sound banner shows until it's dismissed")
    func newSoundBanner() {
        userSettings.app.hasSeenNewSoundBanner = false
        
        setupViewModel()
        #expect(context.viewState.shouldShowBanner)
        #expect(context.viewState.shouldShowNewSoundBanner)
        
        context.send(viewAction: .dismissNewSoundBanner)
        #expect(!context.viewState.shouldShowBanner)
        #expect(!context.viewState.shouldShowNewSoundBanner)
        #expect(userSettings.app.hasSeenNewSoundBanner)
    }
    
    // AGENT-PLATFORM (1.0.5, Q9 group 5): upstream's gesture banner, wired; it teaches the Settings tab's long press.
    @Test("The multi-account gesture banner shows with several accounts until it's dismissed")
    func multiAccountGestureBanner() async throws {
        userSettings.app.hasSeenNewSoundBanner = true
        userSettings.app.hasSeenMultiAccountGestureBanner = false
        
        setupViewModel(otherAccountUserIDs: ["@other:client.com"])
        let deferred = deferFulfillment(context.$viewState) { $0.shouldShowMultiAccountGestureBanner }
        try await deferred.fulfill()
        #expect(context.viewState.showsMultiAccountGestureBanner(offersTabLongPress: true))
        
        context.send(viewAction: .dismissMultiAccountGestureBanner)
        let deferredDismissal = deferFulfillment(context.$viewState) { !$0.shouldShowMultiAccountGestureBanner }
        try await deferredDismissal.fulfill()
        #expect(!context.viewState.showsMultiAccountGestureBanner(offersTabLongPress: true))
        #expect(userSettings.app.hasSeenMultiAccountGestureBanner)
    }
    
    @Test("The multi-account gesture banner never shows with one account")
    func multiAccountGestureBannerOneAccount() async throws {
        userSettings.app.hasSeenNewSoundBanner = true
        userSettings.app.hasSeenMultiAccountGestureBanner = false
        
        setupViewModel()
        let deferred = deferFailure(context.$viewState, timeout: .milliseconds(300)) { $0.shouldShowMultiAccountGestureBanner }
        try await deferred.fulfill()
        #expect(!context.viewState.showsMultiAccountGestureBanner(offersTabLongPress: true))
    }
    
    @Test("The multi-account gesture banner goes when the accounts come down to one")
    func multiAccountGestureBannerDownToOneAccount() async throws {
        userSettings.app.hasSeenNewSoundBanner = true
        userSettings.app.hasSeenMultiAccountGestureBanner = false
        setupViewModel(otherAccountUserIDs: ["@other:client.com"])
        try await deferFulfillment(context.$viewState) { $0.shouldShowMultiAccountGestureBanner }.fulfill()
        
        let deferred = deferFulfillment(context.$viewState) { !$0.shouldShowMultiAccountGestureBanner }
        availableSessionsSubject.send(Array(availableSessionsSubject.value.prefix(1)))
        try await deferred.fulfill()
        #expect(!userSettings.app.hasSeenMultiAccountGestureBanner, "signing out isn't dismissing it")
    }
    
    @Test("The recovery and new-sound banners win over the multi-account gesture banner")
    func multiAccountGestureBannerYieldsToOtherBanners() async throws {
        userSettings.app.hasSeenMultiAccountGestureBanner = false
        userSettings.app.hasSeenNewSoundBanner = false
        setupViewModel(otherAccountUserIDs: ["@other:client.com"])
        try await deferFulfillment(context.$viewState) { $0.shouldShowMultiAccountGestureBanner }.fulfill()
        #expect(!context.viewState.showsMultiAccountGestureBanner(offersTabLongPress: true), "the new-sound banner is up")
        
        context.send(viewAction: .dismissNewSoundBanner)
        #expect(context.viewState.showsMultiAccountGestureBanner(offersTabLongPress: true))
        
        let recoveryOff = SessionSecurityState(verificationState: .verified, recoveryState: .disabled)
        setupViewModel(otherAccountUserIDs: ["@other:client.com"],
                       securityStatePublisher: CurrentValueSubject(recoveryOff).asCurrentValuePublisher())
        try await deferFulfillment(context.$viewState) { $0.shouldShowMultiAccountGestureBanner && $0.securityBannerMode.isShown }.fulfill()
        #expect(!context.viewState.showsMultiAccountGestureBanner(offersTabLongPress: true), "the recovery banner is up")
    }
    
    @Test("The multi-account gesture banner shows only where the layout has the long press it teaches")
    func multiAccountGestureBannerNeedsTheLongPress() async throws {
        userSettings.app.hasSeenNewSoundBanner = true
        userSettings.app.hasSeenMultiAccountGestureBanner = false
        setupViewModel(otherAccountUserIDs: ["@other:client.com"])
        try await deferFulfillment(context.$viewState) { $0.shouldShowMultiAccountGestureBanner }.fulfill()
        
        #expect(context.viewState.showsMultiAccountGestureBanner(offersTabLongPress: true))
        #expect(!context.viewState.showsMultiAccountGestureBanner(offersTabLongPress: false))
    }
    
    @Test("The multi-account gesture banner goes once the gesture is used elsewhere")
    func multiAccountGestureBannerSeenElsewhere() async throws {
        userSettings.app.hasSeenMultiAccountGestureBanner = false
        setupViewModel(otherAccountUserIDs: ["@other:client.com"])
        try await deferFulfillment(context.$viewState) { $0.shouldShowMultiAccountGestureBanner }.fulfill()
        
        let deferred = deferFulfillment(context.$viewState) { !$0.shouldShowMultiAccountGestureBanner }
        userSettings.app.hasSeenMultiAccountGestureBanner = true // As the Settings tab's long press does.
        try await deferred.fulfill()
    }
    
    // AGENT-PLATFORM (1.0.4, multi-account iOS-5, question Q7): upstream's announcement is never shown; the accounts are
    // in Settings, and a long press on the Settings tab opens them. Upstream's tests of when it shows went with it.
    @Test("The multi-account announcement is never presented, even with a verified session and one account")
    func multiAccountAnnouncementNeverPresented() async throws {
        userSettings.app.hasSeenMultiAccountAnnouncement = false
        setupViewModel()
        
        let deferred = deferFailure(context.$viewState, timeout: .milliseconds(300)) { $0.bindings.isPresentingMultiAccountAnnouncement }
        context.send(viewAction: .screenAppeared)
        try await deferred.fulfill()
    }
    
    // MARK: - Helpers
    
    enum InviteType { case rooms, spaces }
    
    @Test("The room list mode is set synchronously when the rooms are already loaded")
    func roomListModeWarmLaunch() {
        setupViewModel()
        
        // No awaiting, the mode must not need the subscription's async delivery.
        #expect(context.viewState.roomListMode == .rooms)
    }
    
    @Test("The room list shows skeletons until the rooms have been published")
    func roomListModeSkeletons() async throws {
        let (roomListSubject, stateSubject) = setupViewModelWithManualProvider()
        
        #expect(context.viewState.roomListMode == .skeletons)
        
        // The provider reports loaded before the first summaries have been published.
        let failure = deferFailure(context.$viewState, timeout: .milliseconds(300)) { $0.roomListMode != .skeletons }
        stateSubject.send(.loaded(totalNumberOfRooms: 8))
        try await failure.fulfill()
        
        let deferred = deferFulfillment(context.$viewState) { $0.roomListMode == .rooms }
        roomListSubject.send(.mockRooms)
        try await deferred.fulfill()
    }
    
    @Test("An empty filtered room list doesn't keep showing skeletons")
    func roomListModeEmptyFilter() async throws {
        let (roomListSubject, stateSubject) = setupViewModelWithManualProvider()
        #expect(context.viewState.roomListMode == .skeletons)
        
        // A filter is active before anything has published and the filtered list is loaded but empty.
        context.filtersState.activateFilter(.people)
        let deferred = deferFulfillment(context.$viewState) { $0.roomListMode == .rooms }
        roomListSubject.send([])
        stateSubject.send(.loaded(totalNumberOfRooms: 8))
        try await deferred.fulfill()
    }
    
    @Test("A loaded room list goes straight to the cached rooms once they're published")
    func roomListModeCachedRooms() async throws {
        let (roomListSubject, _) = setupViewModelWithManualProvider(state: .loaded(totalNumberOfRooms: 8))
        #expect(context.viewState.roomListMode == .awaitingCachedRooms)
        
        let deferred = deferFulfillment(context.$viewState) { $0.roomListMode == .rooms }
        roomListSubject.send(.mockRooms)
        try await deferred.fulfill()
    }
    
    @Test("Skeletons are shown when the cached rooms are slow to publish")
    func roomListModeSlowCachedRooms() async throws {
        _ = setupViewModelWithManualProvider(state: .loaded(totalNumberOfRooms: 8))
        #expect(context.viewState.roomListMode == .awaitingCachedRooms)
        
        let deferred = deferFulfillment(context.$viewState) { $0.roomListMode == .skeletons }
        try await deferred.fulfill()
    }
    
    @Test("The room list doesn't return to skeletons when every room is filtered out")
    func roomListModeFilteredOut() async throws {
        let (roomListSubject, stateSubject) = setupViewModelWithManualProvider()
        
        stateSubject.send(.loaded(totalNumberOfRooms: 8))
        let deferred = deferFulfillment(context.$viewState) { $0.roomListMode == .rooms }
        roomListSubject.send(.mockRooms)
        try await deferred.fulfill()
        
        // A filter or a search without matches empties the list, the mode must not regress.
        let failure = deferFailure(context.$viewState, timeout: .milliseconds(300)) { $0.roomListMode != .rooms }
        roomListSubject.send([])
        stateSubject.send(.loaded(totalNumberOfRooms: 9))
        try await failure.fulfill()
    }
    
    // AGENT-PLATFORM (1.0.5): Synapse counts a room the person was removed from, which the list leaves out.
    @Test("A loaded list read empty shows the empty state after the delay, though the server counts a room")
    func roomListModeCountedButEmpty() async throws {
        let (roomListSubject, stateSubject) = setupViewModelWithManualProvider(hasReadRooms: true, emptinessDelay: .milliseconds(500))
        
        let early = deferFailure(context.$viewState, timeout: .milliseconds(250)) { $0.roomListMode == .empty }
        roomListSubject.send([])
        stateSubject.send(.loaded(totalNumberOfRooms: 1))
        try await early.fulfill()
        #expect(context.viewState.roomListMode == .skeletons)
        
        let empty = deferFulfillment(context.$viewState) { $0.roomListMode == .empty }
        try await empty.fulfill()
        
        // A room that comes later replaces the empty state at once.
        let rooms = deferFulfillment(context.$viewState, timeout: .milliseconds(200)) { $0.roomListMode == .rooms }
        roomListSubject.send(.mockRooms)
        try await rooms.fulfill()
    }
    
    @Test("A list emptied after it showed rooms settles as empty too")
    func roomListModeEmptiedAfterRooms() async throws {
        let (roomListSubject, stateSubject) = setupViewModelWithManualProvider(hasReadRooms: true, emptinessDelay: .milliseconds(300))
        stateSubject.send(.loaded(totalNumberOfRooms: 1))
        let rooms = deferFulfillment(context.$viewState) { $0.roomListMode == .rooms }
        roomListSubject.send(Array([RoomSummary].mockRooms.prefix(1)))
        try await rooms.fulfill()
        
        let empty = deferFulfillment(context.$viewState) { $0.roomListMode == .empty }
        roomListSubject.send([])
        try await empty.fulfill()
    }
    
    @Test("No empty state before the list's first reading, so a slow first sync keeps its skeletons")
    func roomListModeCountedButNotRead() async throws {
        let (roomListSubject, stateSubject) = setupViewModelWithManualProvider(hasReadRooms: false, emptinessDelay: .milliseconds(100))
        
        let failure = deferFailure(context.$viewState, timeout: .milliseconds(500)) { $0.roomListMode == .empty }
        roomListSubject.send([])
        stateSubject.send(.loaded(totalNumberOfRooms: 1))
        try await failure.fulfill()
        #expect(context.viewState.roomListMode == .skeletons)
    }
    
    @Test("No empty state while a filter is on; it settles once the filter is off")
    func roomListModeCountedButEmptyWhileFiltering() async throws {
        let (roomListSubject, stateSubject) = setupViewModelWithManualProvider(hasReadRooms: true, emptinessDelay: .milliseconds(200))
        context.filtersState.activateFilter(.people)
        
        let failure = deferFailure(context.$viewState, timeout: .milliseconds(600)) { $0.roomListMode == .empty }
        roomListSubject.send([])
        stateSubject.send(.loaded(totalNumberOfRooms: 1))
        try await failure.fulfill()
        #expect(context.viewState.roomListMode == .rooms)
        
        let empty = deferFulfillment(context.$viewState) { $0.roomListMode == .empty }
        context.filtersState.deactivateFilter(.people)
        roomListSubject.send([])
        try await empty.fulfill()
    }
    
    // AGENT-PLATFORM (decision 301): the space filter button follows the spaces flag.
    @Test
    func spaceFiltersAreShownWhenSpacesAreEnabled() async throws {
        userSettings.app.spacesEnabled = true
        setupViewModel(spaceServiceConfiguration: .populated)
        
        let deferred = deferFulfillment(context.$viewState) { $0.shouldShowSpaceFilters }
        try await deferred.fulfill()
    }
    
    @Test
    func spaceFiltersAreHiddenWhenSpacesAreHidden() async throws {
        userSettings.app.spacesEnabled = false
        setupViewModel(spaceServiceConfiguration: .populated)
        
        let deferredFailure = deferFailure(context.$viewState, timeout: .seconds(1)) { $0.shouldShowSpaceFilters }
        try await deferredFailure.fulfill()
    }
    
    private func setupViewModelWithManualProvider(state: RoomSummaryProviderState = .notLoaded,
                                                  hasReadRooms: Bool = false,
                                                  emptinessDelay: Duration = .seconds(2)) -> (CurrentValueSubject<[RoomSummary], Never>, CurrentValueSubject<RoomSummaryProviderState, Never>) {
        let roomListSubject = CurrentValueSubject<[RoomSummary], Never>([])
        let stateSubject = CurrentValueSubject<RoomSummaryProviderState, Never>(state)
        
        let provider = RoomSummaryProviderMock()
        provider.roomListPublisher = roomListSubject.asCurrentValuePublisher()
        provider.statePublisher = stateSubject.asCurrentValuePublisher()
        provider.hasReadRooms = hasReadRooms // AGENT-PLATFORM (1.0.5)
        
        setupViewModel(roomSummaryProvider: provider, emptinessDelay: emptinessDelay)
        
        return (roomListSubject, stateSubject)
    }
    
    private func setupViewModel(otherAccountUserIDs: [String] = [], securityStatePublisher: CurrentValuePublisher<SessionSecurityState, Never>? = nil, invites: InviteType? = nil, roomSummaryProvider: RoomSummaryProviderMock? = nil,
                                spaceServiceConfiguration: SpaceServiceProxyMock.Configuration? = nil,
                                loadingState: CurrentValueSubject<ClientProxyLoadingState, Never>? = nil,
                                reachability: CurrentValueSubject<HomeserverReachability, Never>? = nil,
                                isConfirmingRecoveryKey: CurrentValueSubject<Bool, Never>? = nil, // AGENT-PLATFORM (1.0.5)
                                emptinessDelay: Duration = .seconds(2)) {
        cancellables.removeAll()
        
        var rooms: [RoomSummary] = .mockRooms
        
        switch invites {
        case .rooms:
            rooms += .mockInvites
        case .spaces:
            rooms += .mockSpaceInvites
        case nil:
            break
        }
        
        self.roomSummaryProvider = roomSummaryProvider ?? RoomSummaryProviderMock(.init(state: .loaded(rooms)))
        
        clientProxy = ClientProxyMock(.init(userID: "@mock:client.com",
                                            roomSummaryProvider: self.roomSummaryProvider))
        
        clientProxy.joinRoomViaReturnValue = .success(())
        clientProxy.joinRoomAliasReturnValue = .success(())
        if let isConfirmingRecoveryKey { // AGENT-PLATFORM (1.0.5)
            clientProxy.secureBackupController = SecureBackupControllerMock(.init(isConfirmingRecoveryKey: isConfirmingRecoveryKey))
        }
        if let loadingState { // AGENT-PLATFORM (operator 2026-12-12)
            clientProxy.loadingStatePublisher = loadingState.asCurrentValuePublisher()
        }
        if let reachability {
            clientProxy.homeserverReachabilityPublisher = reachability.asCurrentValuePublisher()
        }
        if let spaceServiceConfiguration { // AGENT-PLATFORM (decision 301)
            clientProxy.spaceService = SpaceServiceProxyMock(spaceServiceConfiguration)
        }
        
        switch invites {
        case .rooms:
            clientProxy.roomForIdentifierClosure = { roomID in .invited(InvitedRoomProxyMock(.init(id: roomID))) }
        case .spaces:
            clientProxy.roomForIdentifierClosure = { spaceID in .invited(InvitedRoomProxyMock(.init(id: spaceID, isSpace: true))) }
            
            let spaceServiceProxy = SpaceServiceProxyMock(.init())
            spaceServiceProxy.spaceRoomListSpaceIDClosure = { spaceID in
                .success(SpaceRoomListProxyMock(.init(spaceServiceRoom: SpaceServiceRoom.mock(id: spaceID, isSpace: true))))
            }
            clientProxy.spaceService = spaceServiceProxy
        case nil:
            break
        }
        
        notificationService = NotificationServiceMock(.init())
        let userSession = UserSessionMock(.init(clientProxy: clientProxy, userSettings: userSettings, notificationService: notificationService))
        if let securityStatePublisher {
            userSession.sessionSecurityStatePublisher = securityStatePublisher
        }
        
        let availableSessions = [UserSessionDetails(userSession: userSession)] + otherAccountUserIDs.map {
            UserSessionDetails(userProfile: .init(userID: $0), unreadCount: 0, mediaProvider: MediaProviderMock(.init()))
        }
        
        availableSessionsSubject = CurrentValueSubject(availableSessions)
        viewModel = HomeScreenViewModel(userSession: userSession,
                                        availableSessionsPublisher: availableSessionsSubject.asCurrentValuePublisher(),
                                        selectedRoomPublisher: CurrentValueSubject<String?, Never>(nil).asCurrentValuePublisher(),
                                        analyticsService: AnalyticsServiceMock(.init()),
                                        bugReportService: BugReportServiceMock(.init()),
                                        userIndicatorController: UserIndicatorControllerMock(),
                                        emptinessDelay: emptinessDelay)
    }
}

@MainActor
private extension [HomeScreenRoom] {
    var invites: [HomeScreenRoom] {
        filter { room in
            if case .invite = room.type {
                true
            } else {
                false
            }
        }
    }
}

@MainActor
extension HomeScreenViewModelAction: @MainActor @retroactive Equatable {
    public static func == (lhs: HomeScreenViewModelAction, rhs: HomeScreenViewModelAction) -> Bool {
        switch (lhs, rhs) {
        case (.presentRoom(let lhsID), .presentRoom(let rhsID)):
            lhsID == rhsID
        case (.presentRoomDetails(let lhsID), .presentRoomDetails(let rhsID)):
            lhsID == rhsID
        case (.presentReportRoom(let lhsID), .presentReportRoom(let rhsID)):
            lhsID == rhsID
        case (.presentDeclineAndBlock(let lhsUserID, let lhsRoomID), .presentDeclineAndBlock(let rhsUserID, let rhsRoomID)):
            lhsUserID == rhsUserID && lhsRoomID == rhsRoomID
        case (.presentSpace(let lhsSpaceRoomListProxy), .presentSpace(let rhsSpaceRoomListProxy)):
            lhsSpaceRoomListProxy.id == rhsSpaceRoomListProxy.id
        case (.roomLeft(let lhsID), .roomLeft(let rhsID)):
            lhsID == rhsID
        case (.transferOwnership(let lhsID), .transferOwnership(let rhsID)):
            lhsID == rhsID
        case (.presentRecoveryKeyScreen, .presentRecoveryKeyScreen):
            true
        case (.presentEncryptionResetScreen, .presentEncryptionResetScreen):
            true
        case (.presentFeedbackScreen, .presentFeedbackScreen):
            true
        case (.presentStartChatScreen, .presentStartChatScreen):
            true
        case (.addAccount, .addAccount):
            true
        default:
            false
        }
    }
}

/// 1.0.4 (AD63): the decline alert in Chats offers «Decline and block» only for an inviter that may be blocked at that
/// moment (`SpiralBlockRule`), else only Decline.
@MainActor
struct HomeScreenInviteBlockTests {
    private static let roomID = "!agent-invite"
    
    @Test
    func aPersonsInviteOffersDeclineAndBlock() async throws {
        let viewModel = try await makeViewModel(inviterID: "@bob:spiral.md", spacesRead: .answers)
        let alert = try await Self.declineAlert(viewModel)
        #expect(alert.secondaryButton?.title == L10n.actionDeclineAndBlock)
        #expect(alert.verticalButtons?.map { $0.title } == [L10n.actionDecline])
    }
    
    @Test
    func someoneElsesAgentsInviteOffersDeclineAndBlock() async throws {
        let viewModel = try await makeViewModel(inviterID: AgentProfileMock.othersAgentID, spacesRead: .answers)
        let alert = try await Self.declineAlert(viewModel)
        #expect(alert.secondaryButton?.title == L10n.actionDeclineAndBlock)
        
        let presented = deferFulfillment(viewModel.actions) { $0 == .presentDeclineAndBlock(userID: AgentProfileMock.othersAgentID, roomID: Self.roomID) }
        alert.secondaryButton?.action?()
        try await presented.fulfill()
    }
    
    @Test
    func theOwnAgentsInviteOffersOnlyDecline() async throws {
        let viewModel = try await makeViewModel(inviterID: AgentProfileMock.salesAgent.matrixUserID, spacesRead: .answers)
        let alert = try await Self.declineAlert(viewModel)
        #expect(alert.secondaryButton?.title == L10n.actionDecline)
        #expect(alert.verticalButtons == nil || alert.verticalButtons?.isEmpty == true)
    }
    
    @Test
    func anAgentWhoseOwnerCantBeReadOffersOnlyDecline() async throws {
        let viewModel = try await makeViewModel(inviterID: AgentProfileMock.othersAgentID, spacesRead: .fails)
        let alert = try await Self.declineAlert(viewModel)
        #expect(alert.secondaryButton?.title == L10n.actionDecline)
        #expect(alert.verticalButtons == nil || alert.verticalButtons?.isEmpty == true)
    }
    
    // MARK: - Helpers
    
    private static func declineAlert(_ viewModel: HomeScreenViewModel) async throws -> AlertInfo<UUID> {
        try await deferFulfillment(viewModel.context.$viewState) { state in state.rooms.contains { $0.id == roomID } }.fulfill()
        let shown = deferFulfillment(viewModel.context.$viewState) { $0.bindings.alertInfo != nil }
        viewModel.context.send(viewAction: .declineInvite(roomIdentifier: roomID))
        try await shown.fulfill()
        return try #require(viewModel.context.alertInfo)
    }
    
    /// Chats holding one invite from `inviterID`, with the person's spaces already read as `spacesRead` says.
    private func makeViewModel(inviterID: String, spacesRead: AgentProfileMock.SpacesRead) async throws -> HomeScreenViewModel {
        let userSession = UserSessionMock(.init(userSettings: UserSettings.mock()))
        let service = AgentProfileMock.configure(userSession)
        if spacesRead == .fails {
            service.listMyAgentSpacesReturnValue = .failure(.serverError(status: 503))
        }
        try await #require(userSession.agentsStore).reread(.spaces)
        
        let rooms: [RoomSummary] = .mockRooms + [Self.invite(from: inviterID)]
        let clientProxy = ClientProxyMock(.init(userID: "@anna:spiral.md", roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(rooms)))))
        clientProxy.roomForIdentifierClosure = { roomID in .invited(InvitedRoomProxyMock(.init(id: roomID))) }
        userSession.clientProxy = clientProxy
        return HomeScreenViewModel(userSession: userSession,
                                   availableSessionsPublisher: .init([.init(userSession: userSession)]),
                                   selectedRoomPublisher: CurrentValueSubject<String?, Never>(nil).asCurrentValuePublisher(),
                                   analyticsService: AnalyticsServiceMock(.init()),
                                   bugReportService: BugReportServiceMock(.init()),
                                   userIndicatorController: UserIndicatorControllerMock())
    }
    
    private static func invite(from inviterID: String) -> RoomSummary {
        let inviter = RoomMemberProxyMock(with: .init(userID: inviterID, displayName: "Inviter", membership: .join))
        return RoomSummary(room: RoomSDKMock(), id: roomID, joinRequestType: .invite(inviter: inviter), isJoined: false, name: "Inviter",
                           isDirect: true, isSpace: false, avatarURL: nil, heroes: [.init(userID: inviterID)], activeMembersCount: 1,
                           lastMessage: nil, lastMessageDate: nil, lastMessageState: nil, unreadMessagesCount: 0, unreadMentionsCount: 0,
                           unreadNotificationsCount: 0, notificationMode: nil, canonicalAlias: nil, alternativeAliases: [],
                           hasOngoingCall: false, activeCallIntent: nil, isMarkedUnread: false, isFavourite: false, isTombstoned: false)
    }
}
