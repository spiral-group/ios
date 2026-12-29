//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

typealias IdentityConfirmationScreenViewModelType = StateStoreViewModelV2<IdentityConfirmationScreenViewState, IdentityConfirmationScreenViewAction>

class IdentityConfirmationScreenViewModel: IdentityConfirmationScreenViewModelType, IdentityConfirmationScreenViewModelProtocol {
    private let userSession: UserSessionProtocol
    private let hasSeveralAccounts: @MainActor () -> Bool // AGENT-PLATFORM (1.0.5)
    
    private let actionsSubject: PassthroughSubject<IdentityConfirmationScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<IdentityConfirmationScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(userSession: UserSessionProtocol, userSettings: UserSettings, canSignOut: Bool = true, // AGENT-PLATFORM (spiral.28): `canSignOut`
         hasSeveralAccounts: @escaping @MainActor () -> Bool = { false }) { // AGENT-PLATFORM (1.0.5)
        self.userSession = userSession
        self.hasSeveralAccounts = hasSeveralAccounts
        
        super.init(initialViewState: IdentityConfirmationScreenViewState(isUnverified: userSession.sessionSecurityStatePublisher.value.verificationState == .unverified,
                                                                         learnMoreURL: userSettings.app.deviceVerificationURL,
                                                                         canSignOut: canSignOut, // AGENT-PLATFORM (spiral.28)
                                                                         account: userSession.clientProxy.userProfilePublisher.value), // AGENT-PLATFORM (1.0.5, Q9)
                   mediaProvider: userSession.mediaProvider) // AGENT-PLATFORM (1.0.5, Q9): the account's avatar
        
        // AGENT-PLATFORM (1.0.5, Q9): the account's name and avatar as they load.
        userSession.clientProxy.userProfilePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.state.account = $0 }
            .store(in: &cancellables)
        
        Task { [weak self] in
            for await state in userSession.sessionSecurityStatePublisher.values {
                // We need to call this inside an AsyncSequence otherwise there's a race condition when the method suspends.
                await self?.updateWithSessionSecurityState(state)
            }
        }
        .store(in: &cancellables)
    }
    
    // MARK: - Public
    
    override func process(viewAction: IdentityConfirmationScreenViewAction) {
        MXLog.info("View model: received view action: \(viewAction)")
        switch viewAction {
        case .otherDevice:
            actionsSubject.send(.otherDevice)
        case .recoveryKey:
            actionsSubject.send(.recoveryKey)
        case .skip:
            actionsSubject.send(.skip)
        case .reset:
            actionsSubject.send(.reset(hasConfirmationOptions: state.availableActions?.isEmpty == false))
        case .logout:
            confirmLogout()
        case .close: // AGENT-PLATFORM (1.0.4, SDK spiral.28)
            actionsSubject.send(.close)
        }
    }
    
    // MARK: - Private
    
    private func updateWithSessionSecurityState(_ sessionSecurityState: SessionSecurityState) async {
        // AGENT-PLATFORM (1.0.3): no modal «Loading…» while the state is unknown. It blocked the window, so a person
        // signed in offline couldn't reach Sign out; until the actions are set the screen shows its own placeholders.
        state.isUnverified = sessionSecurityState.verificationState == .unverified
        
        guard sessionSecurityState.verificationState == .unverified else {
            return
        }
        
        // Continue to show the loading action button until we know that there's a recovery set up.
        // https://github.com/element-hq/element-x-ios/issues/4699
        guard sessionSecurityState.recoveryState != .unknown else {
            return
        }
        
        var availableActions: [IdentityConfirmationScreenViewState.AvailableActions] = []
        
        if case let .success(hasDevicesToVerifyAgainst) = await userSession.clientProxy.hasDevicesToVerifyAgainst(),
           hasDevicesToVerifyAgainst {
            availableActions.append(.interactiveVerification)
        }
        
        if sessionSecurityState.recoveryState == .enabled || sessionSecurityState.recoveryState == .incomplete {
            availableActions.append(.recovery)
        }
        
        state.availableActions = availableActions
    }
    
    // AGENT-PLATFORM (Brief 0083, decision 314): upstream 26.11 signs out without asking, as nothing is lost before the
    // identity is confirmed; Spiral keeps asking first, in its sign-out copy (decision 187). The alert is shown within
    // this flow, as letting the user session flow show it would dismiss the onboarding modal. Once confirmed, the flows
    // above sign out without asking again.
    private func confirmLogout() {
        let account = userSession.clientProxy.userProfilePublisher.value
        state.bindings.alertInfo = .init(id: .logout,
                                         title: UntranslatedL10n.screenIdentityConfirmationSignOutTitleSpiral,
                                         message: account.signOutAlertMessage(UntranslatedL10n.screenIdentityConfirmationSignOutContentSpiral,
                                                                              namesAccount: hasSeveralAccounts()),
                                         primaryButton: .init(title: UntranslatedL10n.screenIdentityConfirmationSignOutSubmitSpiral, role: .destructive) { [weak self] in
                                             self?.actionsSubject.send(.logoutWithoutConfirmation)
                                         })
    }
}
