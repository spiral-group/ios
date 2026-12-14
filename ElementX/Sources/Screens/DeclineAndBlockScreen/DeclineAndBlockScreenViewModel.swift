//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

typealias DeclineAndBlockScreenViewModelType = StateStoreViewModelV2<DeclineAndBlockScreenViewState, DeclineAndBlockScreenViewAction>

class DeclineAndBlockScreenViewModel: DeclineAndBlockScreenViewModelType, DeclineAndBlockScreenViewModelProtocol {
    let userID: String
    let roomID: String
    let clientProxy: ClientProxyProtocol
    let userIndicatorController: UserIndicatorControllerProtocol
    // AGENT-PLATFORM (1.0.4, AD63): whose agent the inviter is, when an agent invited.
    private let agentsStore: AgentsStore?
    private var inviterCardObservation: AgentCardObservation?
    
    private let actionsSubject: PassthroughSubject<DeclineAndBlockScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<DeclineAndBlockScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(userID: String,
         roomID: String,
         clientProxy: ClientProxyProtocol,
         userIndicatorController: UserIndicatorControllerProtocol,
         agentsStore: AgentsStore? = nil) {
        self.userID = userID
        self.roomID = roomID
        self.clientProxy = clientProxy
        self.userIndicatorController = userIndicatorController
        self.agentsStore = agentsStore
        super.init(initialViewState: DeclineAndBlockScreenViewState())
        
        // AGENT-PLATFORM (1.0.4, AD63): an agent whose owner isn't known may be the person's own: decline and report only.
        inviterCardObservation = AgentCardObservation(userID: userID, store: agentsStore) { [weak self] ownership in
            guard let self else { return }
            let offersBlock = SpiralBlockRule.offersBlock(userID: userID, ownership: ownership, isBlocked: false)
            state.offersBlock = offersBlock
            if !offersBlock {
                state.bindings.shouldBlockUser = false
            }
        }
    }
    
    // MARK: - Public
    
    override func process(viewAction: DeclineAndBlockScreenViewAction) {
        MXLog.info("View model: received view action: \(viewAction)")
        
        switch viewAction {
        case .dismiss:
            actionsSubject.send(.dismiss(hasDeclined: false))
        case .decline:
            Task { await decline() }
        }
    }
    
    private func decline() async {
        showLoadingIndicator()
        guard case let .invited(roomProxy) = await clientProxy.roomForIdentifier(roomID) else {
            MXLog.error("DeclineAndBlockScreenViewModel: Unable to find an invited room for identifier \(roomID)")
            hideLoadingIndicator()
            showTryAgainAlert { [weak self] in Task { await self?.decline() } }
            return
        }
        
        switch await roomProxy.rejectInvitation() {
        case .success:
            var shouldShowFailure = false
            if state.bindings.shouldReport {
                shouldShowFailure = await clientProxy.reportRoomForIdentifier(roomID, reason: state.bindings.reportReason).isFailure
            }
            
            // AGENT-PLATFORM (re-walk review): a failed report must not be
            // overwritten by a successful block and end in the success toast.
            if state.bindings.shouldBlockUser, agentsStore?.offersBlock(userID: userID, isBlocked: false) ?? true, // AGENT-PLATFORM (1.0.4)
               await clientProxy.ignoreUser(userID).isFailure {
                shouldShowFailure = true
            }
            
            hideLoadingIndicator()
            if shouldShowFailure {
                showError()
            } else {
                showSuccess()
            }
            actionsSubject.send(.dismiss(hasDeclined: true))
        case .failure:
            hideLoadingIndicator()
            showTryAgainAlert { [weak self] in Task { await self?.decline() } }
        }
    }
    
    private static let loadingIndicator = "\(DeclineAndBlockScreenViewModel.self).loadingIndicator"
    
    private func showLoadingIndicator() {
        userIndicatorController.submitIndicator(.init(id: Self.loadingIndicator,
                                                      type: .modal(progress: .indeterminate,
                                                                   interactiveDismissDisabled: true,
                                                                   allowsInteraction: false),
                                                      title: L10n.commonLoading,
                                                      persistent: true))
    }
    
    private func hideLoadingIndicator() {
        userIndicatorController.retractIndicatorWithId(Self.loadingIndicator)
    }
    
    private func showError() {
        userIndicatorController.submitIndicator(.init(title: L10n.errorUnknown))
    }
    
    private func showTryAgainAlert(retryAction: @escaping () -> Void) {
        state.bindings.alert = .init(id: .declineFailed,
                                     title: L10n.commonSomethingWentWrong,
                                     message: L10n.commonSomethingWentWrongMessage,
                                     primaryButton: .init(title: L10n.actionDismiss, role: .cancel, action: nil),
                                     secondaryButton: .init(title: L10n.actionTryAgain, action: retryAction))
    }
    
    private func showSuccess() {
        userIndicatorController.submitIndicator(.init(title: L10n.commonSuccess, icon: \.check))
    }
}
