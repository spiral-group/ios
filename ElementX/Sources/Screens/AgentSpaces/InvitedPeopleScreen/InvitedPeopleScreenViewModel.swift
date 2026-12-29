//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import SwiftUI

typealias InvitedPeopleScreenViewModelType = StateStoreViewModelV2<InvitedPeopleScreenViewState, InvitedPeopleScreenViewAction>

/// Everyone who came by the person's link, read further as they scroll. The list is the invite screen's own.
class InvitedPeopleScreenViewModel: InvitedPeopleScreenViewModelType, InvitedPeopleScreenViewModelProtocol {
    private let people: InvitedPeople
    
    private let actionsSubject: PassthroughSubject<InvitedPeopleScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<InvitedPeopleScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(people: InvitedPeople, mediaProvider: MediaProviderProtocol?) {
        self.people = people
        super.init(initialViewState: .init(everyone: people.statePublisher.value), mediaProvider: mediaProvider)
        
        people.statePublisher
            .weakAssign(to: \.state.everyone, on: self)
            .store(in: &cancellables)
    }
    
    override func process(viewAction: InvitedPeopleScreenViewAction) {
        switch viewAction {
        case .appeared(let userID):
            people.appeared(userID)
        case .disappeared(let userID):
            people.disappeared(userID)
        case .openProfile(let userID):
            actionsSubject.send(.openProfile(userID: userID))
        case .retry:
            people.loadMore()
        }
    }
}
