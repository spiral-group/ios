//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): a person's profile pushed on the stack it is opened from, so that the way back is to the list it was
// opened on, and the owner's rows of an agent's page on it. Contacts and the list of who was invited open them so. What leaves
// the stack is the session flow's to show (`UserSessionFlowCoordinator.handleProfileAction(_:)`), wherever the profile was opened.
//

import Combine
import Foundation

enum PushedProfileAction: Equatable {
    case call(roomID: String, isVoiceCall: Bool, name: String)
    /// A person's chat, or a page of Settings: the app's own routes, shown in their tabs.
    case open(AppRoute)
    case showAgentsTab
    case verifyUser(userID: String)
}

final class PushedProfiles {
    private let navigationStackCoordinator: NavigationStackCoordinator
    private let flowParameters: CommonFlowParameters
    private let onAction: (PushedProfileAction) -> Void
    
    /// Readable, so a test can send what a chat of the page would.
    private(set) var agentRowFlowCoordinator: AgentRowFlowCoordinator?
    private var cancellables = Set<AnyCancellable>()
    
    init(navigationStackCoordinator: NavigationStackCoordinator, flowParameters: CommonFlowParameters, onAction: @escaping (PushedProfileAction) -> Void) {
        self.navigationStackCoordinator = navigationStackCoordinator
        self.flowParameters = flowParameters
        self.onAction = onAction
    }
    
    func show(userID: String) {
        navigationStackCoordinator.push(page(userID: userID))
    }
    
    /// The person's page, for a tab that opens it by its own rule on the same stack (`TabColumns`).
    func page(userID: String) -> UserProfileScreenCoordinator {
        let coordinator = UserProfileScreenCoordinator(parameters: .init(userID: userID,
                                                                         isPresentedModally: false,
                                                                         userSession: flowParameters.userSession,
                                                                         analytics: flowParameters.analytics,
                                                                         userIndicatorController: flowParameters.userIndicatorController))
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .openDirectChat(let roomID):
                    openChat(roomID: roomID)
                case .startCall(let roomProxy, let isVoiceCall):
                    call(roomProxy, isVoiceCall: isVoiceCall)
                case .dismiss:
                    break // Only from a sheet.
                case .openAgentRow(let row, let card):
                    showAgentRow(row, card: card)
                }
            }
            .store(in: &cancellables)
        return coordinator
    }
    
    // MARK: - Private
    
    /// One of the owner's rows of their agent's page.
    private func showAgentRow(_ row: AgentPageRow, card: AgentSpaceAgentCard) {
        guard let coordinator = AgentRowFlowCoordinator(row: row,
                                                        card: card,
                                                        navigationStackCoordinator: navigationStackCoordinator,
                                                        flowParameters: flowParameters,
                                                        showOriginRoom: { [weak self] in
                                                            self?.openChat(roomID: $0)
                                                            return self != nil
                                                        }) else {
            flowParameters.userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
            return
        }
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .finished:
                    agentRowFlowCoordinator = nil
                case .presentCallScreen(let roomProxy, let isVoiceCall):
                    call(roomProxy, isVoiceCall: isVoiceCall)
                case .presentAIConsentSettings:
                    onAction(.open(.aiConsentSettings))
                case .presentAgentsTab:
                    onAction(.showAgentsTab)
                case .verifyUser(let userID):
                    onAction(.verifyUser(userID: userID))
                }
            }
            .store(in: &cancellables)
        agentRowFlowCoordinator = coordinator
        coordinator.start(animated: true)
    }
    
    private func openChat(roomID: String) {
        onAction(.open(.room(roomID: roomID, via: [])))
    }
    
    private func call(_ roomProxy: JoinedRoomProxyProtocol, isVoiceCall: Bool) {
        onAction(.call(roomID: roomProxy.id, isVoiceCall: isVoiceCall, name: roomProxy.infoPublisher.value.displayName ?? L10n.commonNoRoomName))
    }
}
