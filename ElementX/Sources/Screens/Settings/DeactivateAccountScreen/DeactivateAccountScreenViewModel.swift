//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

typealias DeactivateAccountScreenViewModelType = StateStoreViewModelV2<DeactivateAccountScreenViewState, DeactivateAccountScreenViewAction>

// AGENT-PLATFORM (Brief 0078): what deleting a Spiral account needs.
struct SpiralAccountDeletion {
    let agentPlatformService: AgentPlatformServiceProtocol
    /// 1.0.4 R1: the session's platform sync, stopped before the request (the SDK keeps the tokens after it) and
    /// started again when the deletion fails, if the session still stands. Weak: it goes with the session.
    weak var platformSync: PlatformSync?
    /// 1.0.4 R1 (reviews L2, round 5): a deletion the server took signs this account out, by its ID, through the session
    /// manager: the one logout of a deletion. It outlives this screen's flow and the session object; the flow's teardown
    /// closes the screen.
    let accountDeleted: @MainActor () -> Void
    var authenticator: DeviceOwnerAuthenticatorProtocol = DeviceOwnerAuthenticator()
}

class DeactivateAccountScreenViewModel: DeactivateAccountScreenViewModelType, DeactivateAccountScreenViewModelProtocol {
    private let clientProxy: ClientProxyProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    private let spiralDeletion: SpiralAccountDeletion? // AGENT-PLATFORM (Brief 0078)
    /// AGENT-PLATFORM (1.0.5, Q9 review): the account's removal, asked for while the request is out.
    private let setRemovalExpected: @MainActor (_ expected: Bool) -> Void
    
    private let actionsSubject: PassthroughSubject<DeactivateAccountScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<DeactivateAccountScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(clientProxy: ClientProxyProtocol,
         mediaProvider: MediaProviderProtocol? = nil, // AGENT-PLATFORM (1.0.4): the account's avatar
         userIndicatorController: UserIndicatorControllerProtocol,
         spiralDeletion: SpiralAccountDeletion? = nil, // AGENT-PLATFORM (Brief 0078)
         setRemovalExpected: @escaping @MainActor (_ expected: Bool) -> Void = { _ in }) { // AGENT-PLATFORM (1.0.5, Q9 review)
        self.clientProxy = clientProxy
        self.userIndicatorController = userIndicatorController
        self.spiralDeletion = spiralDeletion
        self.setRemovalExpected = setRemovalExpected
        
        super.init(initialViewState: DeactivateAccountScreenViewState(account: clientProxy.userProfilePublisher.value, // AGENT-PLATFORM (1.0.4)
                                                                      isSpiralAccount: spiralDeletion != nil),
                   mediaProvider: mediaProvider)
        
        // AGENT-PLATFORM (1.0.4): the account's own profile, its name and avatar as they load or change.
        clientProxy.userProfilePublisher
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.account, on: self)
            .store(in: &cancellables)
    }
    
    override func process(viewAction: DeactivateAccountScreenViewAction) {
        MXLog.info("View model: received view action: \(viewAction)")
        
        switch viewAction {
        case .deactivate:
            showDeactivationConfirmation()
        }
    }
    
    // MARK: - Private
    
    private let deactivatingIndicatorID = "\(DeactivateAccountScreenViewModel.self)-Deactivating"
    
    func showDeactivationConfirmation() {
        state.bindings.alertInfo = .init(id: .confirmation,
                                         title: L10n.screenDeactivateAccountTitle,
                                         // AGENT-PLATFORM (1.0.4): with two accounts on the phone, it names the one it deletes.
                                         message: UntranslatedL10n.screenDeactivateAccountSpiralConfirmation(accountName),
                                         primaryButton: .init(title: L10n.actionDelete) {
                                             Task {
                                                 // AGENT-PLATFORM (Brief 0078): the platform deletes a Spiral account.
                                                 if let spiralDeletion = self.spiralDeletion {
                                                     await self.deleteSpiralAccount(spiralDeletion)
                                                 } else {
                                                     await self.deactivateAccount()
                                                 }
                                             }
                                         },
                                         secondaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil))
    }
    
    // AGENT-PLATFORM (Brief 0078): Face ID / the passcode, then `DELETE /me`.
    // Decision 112: a phone with no passcode has no owner check, so the
    // account's handle, typed out, confirms instead. A cancel or a lockout
    // still deletes nothing.
    func deleteSpiralAccount(_ deletion: SpiralAccountDeletion) async {
        switch await deletion.authenticator.authenticate(reason: UntranslatedL10n.screenDeactivateAccountSpiralAuthReason) {
        case .cancelled:
            return
        case .passcodeRequired:
            confirmWithHandle(deletion)
        case .authenticated:
            await deleteSpiralAccountConfirmed(deletion)
        }
    }
    
    private func confirmWithHandle(_ deletion: SpiralAccountDeletion) {
        let userID = clientProxy.userID
        var typed = ""
        let binding = Binding<String>(get: { typed }, set: { typed = $0 })
        state.bindings.alertInfo = .init(id: .handleConfirmation,
                                         title: L10n.screenDeactivateAccountTitle,
                                         message: UntranslatedL10n.screenDeactivateAccountSpiralHandlePrompt(Self.handle(of: userID)),
                                         primaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil),
                                         secondaryButton: .init(title: L10n.actionDelete, role: .destructive) { [weak self] in
                                             guard let self else { return }
                                             guard Self.isHandle(typed, of: userID) else {
                                                 state.bindings.alertInfo = .init(id: .deactivationFailed,
                                                                                  title: L10n.screenDeactivateAccountTitle,
                                                                                  message: UntranslatedL10n.screenDeactivateAccountSpiralHandleMismatch)
                                                 return
                                             }
                                             Task { await self.deleteSpiralAccountConfirmed(deletion) }
                                         },
                                         textFields: [.init(placeholder: UntranslatedL10n.screenDeactivateAccountSpiralHandlePlaceholder,
                                                            text: binding,
                                                            autoCapitalization: .never,
                                                            autoCorrectionDisabled: true)])
    }
    
    /// AGENT-PLATFORM (1.0.4): the account as the account switcher names it, the one the screen draws.
    private var accountName: String {
        Self.accountName(displayName: state.account.displayName, userID: clientProxy.userID)
    }
    
    /// «Alice (@alice:spiral.md)», or the ID alone when the account has no display name or only spaces: the row's
    /// name (`SpiralAccountRow.name`). The name is a bidi isolate, so a right-to-left
    /// override in it can't reorder the ID after it.
    static func accountName(displayName: String?, userID: String) -> String {
        guard let displayName = DeactivateAccountScreenViewState.normalisedName(displayName) else {
            return userID
        }
        return "\u{2068}\(displayName)\u{2069} (\(userID))"
    }
    
    /// The handle as the person knows it: `@alice` for `@alice:spiral.md`.
    static func handle(of userID: String) -> String {
        "@" + localpart(of: userID)
    }
    
    /// The typed handle, with or without the `@`, in any case; with a server,
    /// it must be the account's own.
    static func isHandle(_ typed: String, of userID: String) -> Bool {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !typed.isEmpty, !typed.hasSuffix(":") else { return false }
        if typed.contains(":") {
            return (typed.hasPrefix("@") ? typed : "@" + typed) == userID.lowercased()
        }
        return localpart(of: typed) == localpart(of: userID).lowercased()
    }
    
    private static func localpart(of userID: String) -> String {
        let withoutSigil = userID.hasPrefix("@") ? String(userID.dropFirst()) : userID
        return withoutSigil.split(separator: ":", maxSplits: 1).first.map(String.init) ?? withoutSigil
    }
    
    /// AGENT-PLATFORM (1.0.4): only a 200 is a deletion. `DELETE /me` answers 200 even with nothing left to erase,
    /// so a 404 comes from a proxy or a wrong route, and the person would be signed out with their data still there.
    private func deleteSpiralAccountConfirmed(_ deletion: SpiralAccountDeletion) async {
        userIndicatorController.submitIndicator(UserIndicator(id: deactivatingIndicatorID,
                                                              type: .modal(progress: .indeterminate, interactiveDismissDisabled: true, allowsInteraction: false),
                                                              title: L10n.commonPleaseWait,
                                                              persistent: true))
        MXLog.warning("Deleting the Spiral account.")
        deletion.platformSync?.stopForASignOutRequest()
        // AGENT-PLATFORM (1.0.5, Q9 review): the server ends the session before it answers; that isn't a remote logout.
        setRemovalExpected(true)
        
        switch await deletion.agentPlatformService.deleteAccount() {
        case .success:
            MXLog.info("Spiral account deleted.")
            // 1.0.4 R1 (review round 5): no `.accountDeactivated`. The root logs out whichever account is shown on it,
            // so a flow replaced while the request was out would have signed out the account on screen.
            deletion.accountDeleted()
        case .failure(let error):
            MXLog.error("Spiral account deletion failed: \(error)")
            setRemovalExpected(false) // AGENT-PLATFORM (1.0.5, Q9 review)
            deletion.platformSync?.startAgainAfterAFailedSignOutRequest()
            userIndicatorController.retractIndicatorWithId(deactivatingIndicatorID)
            state.bindings.alertInfo = .init(id: .deactivationFailed,
                                             title: L10n.errorUnknown,
                                             message: UntranslatedL10n.screenDeactivateAccountSpiralFailed)
        }
    }
    
    func deactivateAccount() async {
        userIndicatorController.submitIndicator(UserIndicator(id: deactivatingIndicatorID,
                                                              type: .modal(progress: .indeterminate, interactiveDismissDisabled: true, allowsInteraction: false),
                                                              title: L10n.commonPleaseWait,
                                                              persistent: true))
        
        MXLog.warning("Deactivating account.")
        setRemovalExpected(true) // AGENT-PLATFORM (1.0.5, Q9 review): as the Spiral account's deletion.
        
        switch await clientProxy.deactivateAccount(password: state.bindings.password, eraseData: state.bindings.eraseData) {
        case .success:
            MXLog.info("Account deactivated.")
            actionsSubject.send(.accountDeactivated)
            return
        case .failure(let failure):
            MXLog.info("Deactivation failed \(failure).")
            setRemovalExpected(false) // AGENT-PLATFORM (1.0.5, Q9 review)
            state.bindings.alertInfo = .init(id: .deactivationFailed,
                                             title: L10n.errorUnknown,
                                             message: String(describing: failure))
            userIndicatorController.retractIndicatorWithId(deactivatingIndicatorID)
        }
    }
}
