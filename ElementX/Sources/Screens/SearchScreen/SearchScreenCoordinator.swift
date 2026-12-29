//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

struct SearchScreenCoordinatorParameters {
    let roomSummaryProvider: RoomSummaryProviderProtocol
    let userSession: UserSessionProtocol
    let userIndicatorController: UserIndicatorControllerProtocol
    /// AGENT-PLATFORM (1.0.5): whether a room opened from search is pushed over Chats (compact width), not shown beside it.
    var opensRoomsOverChats: () -> Bool = { false }
}

enum SearchScreenCoordinatorAction {
    case presentRoom(roomID: String, eventID: String?)
}

// AGENT-PLATFORM (Brief 0083, question 343): not a coordinator of a screen any more; Chats draws the field and the results.
final class SearchScreenCoordinator {
    private let viewModel: SearchScreenViewModelProtocol
    private let opensRoomsOverChats: () -> Bool // AGENT-PLATFORM (1.0.5)
    /// AGENT-PLATFORM (1.0.5): a result's room, held until the search field's dismissal has finished.
    private var roomWaitingForSearchToClose: (roomID: String, eventID: String?)?
    
    private var cancellables = Set<AnyCancellable>()
    
    private let actionsSubject: PassthroughSubject<SearchScreenCoordinatorAction, Never> = .init()
    var actionsPublisher: AnyPublisher<SearchScreenCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(parameters: SearchScreenCoordinatorParameters) {
        viewModel = SearchScreenViewModel(roomSummaryProvider: parameters.roomSummaryProvider,
                                          userSession: parameters.userSession,
                                          userIndicatorController: parameters.userIndicatorController)
        opensRoomsOverChats = parameters.opensRoomsOverChats
    }
    
    func start() {
        viewModel.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .presentRoom(let roomID, let eventID):
                // AGENT-PLATFORM (1.0.5): over Chats the room is pushed on the stack the search field is dismissing from,
                // and UIKit drops a push made during that dismissal: no room, the row selected, a second tap did nothing.
                // So the room waits for the dismissal to finish there; beside Chats it opens at once.
                let waitsForSearchToClose = viewModel.context.isSearchPresented && opensRoomsOverChats()
                viewModel.context.isSearchPresented = false // AGENT-PLATFORM (Brief 0083): back from the room lands on Chats.
                if waitsForSearchToClose {
                    roomWaitingForSearchToClose = (roomID, eventID)
                } else {
                    actionsSubject.send(.presentRoom(roomID: roomID, eventID: eventID))
                }
            case .cancel:
                viewModel.context.isSearchPresented = false // AGENT-PLATFORM (Brief 0083, question 343)
            case .searchClosed: // AGENT-PLATFORM (1.0.5)
                guard let room = roomWaitingForSearchToClose else { return }
                roomWaitingForSearchToClose = nil
                actionsSubject.send(.presentRoom(roomID: room.roomID, eventID: room.eventID))
            }
        }
        .store(in: &cancellables)
    }
    
    var context: SearchScreenViewModelType.Context {
        viewModel.context
    }
    
    func presentSearch() {
        viewModel.context.isFieldReturning = false // AGENT-PLATFORM (Brief 0083): this one is asked for, so the focus stays.
        dropRoomWaitingForSearchToClose() // AGENT-PLATFORM (1.0.5): search asked for again, so it stays and the room doesn't open.
        viewModel.context.isSearchPresented = true
    }
    
    /// AGENT-PLATFORM (1.0.5): another route (a notification, a link) came while a result's room waited: it wins,
    /// and the result's room doesn't open over it once the field has closed.
    func dropRoomWaitingForSearchToClose() {
        roomWaitingForSearchToClose = nil
    }
}
