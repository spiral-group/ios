//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): «Invite to Spiral» and the page of everyone who came by the link, on the stack they are opened from.
// Settings, Start chat and Contacts open them alike; only where a face of the invite screen leads is each one's own.
//

import Combine
import Foundation

enum InvitePeopleFlowAction: Equatable {
    /// A face of the invite screen, or who invited the person.
    case openUser(userID: String)
    /// Of a profile opened on the page of everyone, which this flow pushes itself.
    case fromProfile(PushedProfileAction)
}

final class InvitePeopleFlow {
    private let navigationStackCoordinator: NavigationStackCoordinator
    private let flowParameters: CommonFlowParameters
    /// Readable, so a test can send what a chat of an agent's page would.
    let profiles: PushedProfiles
    private let onAction: (InvitePeopleFlowAction) -> Void
    private var cancellables = Set<AnyCancellable>()
    
    init(navigationStackCoordinator: NavigationStackCoordinator, flowParameters: CommonFlowParameters, onAction: @escaping (InvitePeopleFlowAction) -> Void) {
        self.navigationStackCoordinator = navigationStackCoordinator
        self.flowParameters = flowParameters
        self.onAction = onAction
        profiles = PushedProfiles(navigationStackCoordinator: navigationStackCoordinator, flowParameters: flowParameters) { onAction(.fromProfile($0)) }
    }
    
    /// Pushes «Invite to Spiral» on the stack.
    func start() {
        navigationStackCoordinator.push(page())
    }
    
    /// «Invite to Spiral», for a tab that opens it by its own rule on the same stack (`TabColumns`).
    func page() -> InvitePeopleScreenCoordinator {
        let coordinator = InvitePeopleScreenCoordinator(parameters: .init(userSession: flowParameters.userSession,
                                                                          userIndicatorController: flowParameters.userIndicatorController))
        coordinator.actionsPublisher
            .sink { [weak self] action in
                switch action {
                case .openUser(let userID): self?.onAction(.openUser(userID: userID))
                case .showEveryone(let people): self?.showEveryone(people)
                }
            }
            .store(in: &cancellables)
        return coordinator
    }
    
    private func showEveryone(_ people: InvitedPeople) {
        let coordinator = InvitedPeopleScreenCoordinator(people: people, mediaProvider: flowParameters.userSession.mediaProvider)
        coordinator.actionsPublisher
            .sink { [weak self] action in
                switch action {
                case .openProfile(let userID): self?.profiles.show(userID: userID)
                }
            }
            .store(in: &cancellables)
        navigationStackCoordinator.push(coordinator)
    }
}
