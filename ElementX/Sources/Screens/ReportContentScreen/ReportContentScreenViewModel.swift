//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

typealias ReportContentScreenViewModelType = StateStoreViewModelV2<ReportContentScreenViewState, ReportContentScreenViewAction>

class ReportContentScreenViewModel: ReportContentScreenViewModelType, ReportContentScreenViewModelProtocol {
    private let eventID: String
    private let senderID: String
    private let roomProxy: JoinedRoomProxyProtocol
    private let clientProxy: ClientProxyProtocol
    // AGENT-PLATFORM (1.0.4, AD63): whose agent the sender is, when an agent sent it.
    private let agentsStore: AgentsStore?
    private var senderCardObservation: AgentCardObservation?
    private let actionsSubject: PassthroughSubject<ReportContentScreenViewModelAction, Never> = .init()
    
    var actions: AnyPublisher<ReportContentScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(eventID: String, senderID: String, roomProxy: JoinedRoomProxyProtocol, clientProxy: ClientProxyProtocol,
         agentsStore: AgentsStore? = nil) {
        self.eventID = eventID
        self.senderID = senderID
        self.roomProxy = roomProxy
        self.clientProxy = clientProxy
        self.agentsStore = agentsStore
        
        super.init(initialViewState: ReportContentScreenViewState(bindings: ReportContentScreenViewStateBindings(reasonText: "", ignoreUser: false)))
        
        // AGENT-PLATFORM (1.0.4, AD63): an agent whose owner isn't known may be the person's own: no «Block user».
        senderCardObservation = AgentCardObservation(userID: senderID, store: agentsStore) { [weak self] ownership in
            guard let self else { return }
            let offersBlock = SpiralBlockRule.offersBlock(userID: senderID, ownership: ownership, isBlocked: false)
            state.offersBlock = offersBlock
            if !offersBlock {
                state.bindings.ignoreUser = false
            }
        }
    }
    
    // MARK: - Public
    
    override func process(viewAction: ReportContentScreenViewAction) {
        switch viewAction {
        case .cancel:
            actionsSubject.send(.cancel)
        case .submit:
            Task { await submitReport() }
        }
    }
    
    // MARK: Private
    
    private func submitReport() async {
        actionsSubject.send(.submitStarted)
        
        if case let .failure(error) = await roomProxy.reportContent(eventID, reason: state.bindings.reasonText) {
            MXLog.error("Submit Report Content failed: \(error)")
            actionsSubject.send(.submitFailed(message: error.localizedDescription))
            return
        }
        
        // Ignore the sender if the user wants to, and may (AGENT-PLATFORM 1.0.4: checked again).
        if state.bindings.ignoreUser, agentsStore?.offersBlock(userID: senderID, isBlocked: false) ?? true,
           case let .failure(error) = await clientProxy.ignoreUser(senderID) {
            MXLog.error("Ignore user failed: \(error)")
            actionsSubject.send(.submitFailed(message: error.localizedDescription))
            return
        }
        
        MXLog.info("Submit Report Content succeeded")
        actionsSubject.send(.submitFinished)
    }
}
