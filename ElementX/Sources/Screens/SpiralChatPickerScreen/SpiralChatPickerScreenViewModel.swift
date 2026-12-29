//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

typealias SpiralChatPickerScreenViewModelType = StateStoreViewModel<SpiralChatPickerScreenViewState, SpiralChatPickerScreenViewAction>

class SpiralChatPickerScreenViewModel: SpiralChatPickerScreenViewModelType, SpiralChatPickerScreenViewModelProtocol {
    private let roomSummaryProvider: RoomSummaryProviderProtocol
    private let roomFilter: (RoomSummary) -> Bool // AGENT-PLATFORM (Agents tab step B)
    private let emptyStateForRooms: (([RoomSummary], Bool) -> SpiralChatPickerScreenEmptyState)? // AGENT-PLATFORM
    
    private var actionsSubject: PassthroughSubject<SpiralChatPickerScreenViewModelAction, Never> = .init()
    
    var actionsPublisher: AnyPublisher<SpiralChatPickerScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(userSession: UserSessionProtocol,
         roomSummaryProvider: RoomSummaryProviderProtocol,
         confirmTitle: String = L10n.actionShare, // AGENT-PLATFORM (decision 111)
         roomFilter: @escaping (RoomSummary) -> Bool = { _ in true },
         emptyState: (([RoomSummary], Bool) -> SpiralChatPickerScreenEmptyState)? = nil) { // AGENT-PLATFORM
        self.roomSummaryProvider = roomSummaryProvider
        self.roomFilter = roomFilter
        emptyStateForRooms = emptyState
        
        super.init(initialViewState: SpiralChatPickerScreenViewState(confirmTitle: confirmTitle), mediaProvider: userSession.mediaProvider)
        
        state.isListLoaded = roomSummaryProvider.statePublisher.value.isLoaded // AGENT-PLATFORM
        roomSummaryProvider.statePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] providerState in
                self?.state.isListLoaded = providerState.isLoaded
            }
            .store(in: &cancellables)
        
        roomSummaryProvider.roomListPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateRooms()
            }
            .store(in: &cancellables)
        
        context.$viewState
            .map(\.bindings.searchQuery)
            .removeDuplicates()
            .sink { [weak self] searchQuery in
                if searchQuery.isEmpty {
                    self?.roomSummaryProvider.setFilter(.all(filters: []))
                } else {
                    self?.roomSummaryProvider.setFilter(.search(query: searchQuery))
                }
            }
            .store(in: &cancellables)
        
        updateRooms()
    }
    
    override func process(viewAction: SpiralChatPickerScreenViewAction) {
        switch viewAction {
        case .cancel:
            actionsSubject.send(.dismiss)
        case .confirm:
            guard let selectedRoomID = state.selectedRoomID else {
                return
            }
            
            actionsSubject.send(.confirm(roomID: selectedRoomID))
        case .selectRoom(let roomID):
            state.selectedRoomID = roomID
        case .reachedTop:
            updateVisibleRange(edge: .top)
        case .reachedBottom:
            updateVisibleRange(edge: .bottom)
        }
    }
    
    func stop() {
        // This is a shared provider so we should reset the filtering when we are done with the view
        roomSummaryProvider.setFilter(.all(filters: []))
    }
    
    // MARK: - Private
    
    private func updateRooms() {
        var rooms = [SpiralChatPickerRoom]()
        let summaries = roomSummaryProvider.roomListPublisher.value
        
        for summary in summaries where !summary.isTombstoned && roomFilter(summary) {
            rooms.append(.init(id: summary.id,
                               title: summary.name,
                               description: summary.roomListDescription,
                               avatar: summary.avatar))
        }
        
        state.rooms = rooms
        // AGENT-PLATFORM (1.0.5): a filter that keeps nothing never scrolls, so the list's next page is asked for here,
        // until a room fits or the list ends.
        let mayHaveMoreRooms = roomSummaryProvider.mayHaveMoreRooms
        if rooms.isEmpty, mayHaveMoreRooms, state.bindings.searchQuery.isEmpty {
            updateVisibleRange(edge: .bottom)
        }
        state.emptyState = emptyStateForRooms?(summaries, mayHaveMoreRooms)
    }
    
    /// The actual range values don't matter as long as they contain the lower
    /// or upper bounds. updateVisibleRange is a hybrid API that powers both
    /// sliding sync visible range update and list paginations
    /// For lists other than the home screen one we don't care about visible ranges,
    /// we just need the respective bounds to be there to trigger a next page load or
    /// a reset to just one page
    private func updateVisibleRange(edge: UIRectEdge) {
        switch edge {
        case .top:
            roomSummaryProvider.updateVisibleRange(0..<0)
        case .bottom:
            let roomCount = roomSummaryProvider.roomListPublisher.value.count
            roomSummaryProvider.updateVisibleRange(roomCount..<roomCount)
        default:
            break
        }
    }
}
