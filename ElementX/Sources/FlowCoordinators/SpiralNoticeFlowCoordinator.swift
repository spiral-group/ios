//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, docs/DESIGNS/age-signal-check.md §§ 5, 11, 13): the closed app. One screen, and from it what the
// person can still do with their accounts: the screens Settings uses to export and delete, and its sign-out. Nothing
// syncs behind it. Its types and log lines say a notice, never why.

import Combine
import SwiftUI

enum SpiralNoticeFlowCoordinatorAction {
    /// Nobody is signed in, and the person wants to export or delete.
    case signIn
}

final class SpiralNoticeFlowCoordinator: FlowCoordinatorProtocol {
    private let ageCheckService: AgeCheckService
    private let userSessionManager: UserSessionManagerProtocol
    private let navigationRootCoordinator: NavigationRootCoordinator
    private let navigationStackCoordinator = NavigationStackCoordinator()
    private let userIndicatorController: UserIndicatorControllerProtocol
    private let appSettings: AppSettings
    private let appHooks: AppHooks
    /// Asks the person whether to sign an account out although the server can't be told.
    private let leavesAnyway: (_ userID: String) async -> Bool
    /// Asks the same when no server said whether this is the account's only device, and signs it out.
    private let signOutWithNoServer: (_ userID: String, _ warnOfTheOnlyDevice: @escaping () async -> Void) async -> Void
    
    let viewModel: SpiralNoticeScreenViewModel
    
    /// The account whose page or sheet is open over the notice.
    private var openUserID: String?
    /// An asked-for sign-out is asked about or running.
    private var isSignOutOnItsWay = false
    private var askedUserIDs: Set<String> = []
    // periphery:ignore - retaining purpose
    private var secureBackupLogoutFlowCoordinator: SecureBackupLogoutFlowCoordinator?
    private var cancellables = Set<AnyCancellable>()
    
    private let actionsSubject: PassthroughSubject<SpiralNoticeFlowCoordinatorAction, Never> = .init()
    var actionsPublisher: AnyPublisher<SpiralNoticeFlowCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(ageCheckService: AgeCheckService,
         userSessionManager: UserSessionManagerProtocol,
         navigationRootCoordinator: NavigationRootCoordinator,
         userIndicatorController: UserIndicatorControllerProtocol,
         appSettings: AppSettings,
         appHooks: AppHooks,
         leavesAnyway: @escaping (_ userID: String) async -> Bool,
         signOutWithNoServer: @escaping (_ userID: String, _ warnOfTheOnlyDevice: @escaping () async -> Void) async -> Void) {
        self.ageCheckService = ageCheckService
        self.userSessionManager = userSessionManager
        self.navigationRootCoordinator = navigationRootCoordinator
        self.userIndicatorController = userIndicatorController
        self.appSettings = appSettings
        self.appHooks = appHooks
        self.leavesAnyway = leavesAnyway
        self.signOutWithNoServer = signOutWithNoServer
        
        let accountsPublisher = userSessionManager.sessionsPublisher.map { [weak userSessionManager] _ in
            (userSessionManager?.userIDs ?? []).map { userID in
                let session = userSessionManager?.session(for: userID)
                return SpiralNoticeAccount(userID: userID,
                                           name: session?.clientProxy.userProfilePublisher.value.displayName ?? userID,
                                           isReady: session != nil)
            }
        }
        viewModel = SpiralNoticeScreenViewModel(closedReasonPublisher: ageCheckService.closedReasonPublisher,
                                                accountsPublisher: accountsPublisher,
                                                supportURL: URL(string: "mailto:\(appSettings.sourceRequestAddress)")) { await ageCheckService.checkAgain() }
    }
    
    func start(animated: Bool) {
        viewModel.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .showAccounts:
                    navigationStackCoordinator.push(SpiralNoticeAccountsScreenCoordinator(viewModel: viewModel))
                case .exportData(let userID):
                    showExport(userID: userID)
                case .signOut(let userID):
                    Task { await self.confirmSignOut(userID: userID) }
                case .deleteAccount(let userID):
                    showDeletion(userID: userID)
                case .signIn:
                    actionsSubject.send(.signIn)
                case .developerOptions:
                    showDeveloperOptions()
                }
            }
            .store(in: &cancellables)
        
        userSessionManager.sessionsPublisher
            .sink { [weak self] sessions in
                sessions.forEach { self?.askServer(about: $0) }
            }
            .store(in: &cancellables)
        
        userSessionManager.callbacksPublisher
            .sink { [weak self] callback in
                guard case .didRemoveAccount(let userID, _) = callback else { return }
                self?.accountWasRemoved(userID: userID)
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.setRootCoordinator(SpiralNoticeScreenCoordinator(viewModel: viewModel))
        navigationRootCoordinator.setRootCoordinator(navigationStackCoordinator, animated: animated)
    }
    
    func handleAppRoute(_ appRoute: AppRoute, animated: Bool) {
        // The root drops every route while the app is closed.
    }
    
    func clearRoute(animated: Bool) {
        navigationStackCoordinator.popToRoot(animated: animated)
    }
    
    // MARK: - Private
    
    /// With no sync, nothing else would find out that the server ended a session: the person would be left with a card
    /// whose every button fails. One request per account that needs its token; refused, the SDK reports the session and
    /// the session manager removes the account, as it does in an open app.
    private func askServer(about userSession: UserSessionProtocol) {
        let userID = userSession.clientProxy.userID
        guard askedUserIDs.insert(userID).inserted else { return }
        Task { [clientProxy = userSession.clientProxy] in _ = await clientProxy.userPresence(for: userID) }
    }
    
    private func accountWasRemoved(userID: String) {
        askedUserIDs.remove(userID)
        hideLoadingIndicator()
        guard openUserID == userID || userSessionManager.userIDs.isEmpty else { return }
        openUserID = nil
        // The deletion screen leaves its «Please wait…» to whoever signs the account out, as the open app does.
        userIndicatorController.retractAllIndicators()
        navigationStackCoordinator.setSheetCoordinator(nil)
        navigationStackCoordinator.popToRoot()
    }
    
    private func showExport(userID: String) {
        guard let userSession = userSessionManager.session(for: userID), let agentPlatformService = userSession.agentPlatformService else { return }
        openUserID = userID
        navigationStackCoordinator.push(YourDataScreenCoordinator(parameters: .init(agentPlatformService: agentPlatformService,
                                                                                    clientProxy: userSession.clientProxy,
                                                                                    userIndicatorController: userIndicatorController)))
    }
    
    private func showDeletion(userID: String) {
        guard let userSession = userSessionManager.session(for: userID) else { return }
        openUserID = userID
        let coordinator = DeactivateAccountScreenCoordinator(parameters: .init(clientProxy: userSession.clientProxy,
                                                                               mediaProvider: userSession.mediaProvider,
                                                                               userIndicatorController: userIndicatorController,
                                                                               // No platform sync to stop and start: none runs here.
                                                                               spiralDeletion: userSession.agentPlatformService.map {
                                                                                   SpiralAccountDeletion(agentPlatformService: $0) { [weak self] in
                                                                                       self?.signOut(userID: userID)
                                                                                   }
                                                                               },
                                                                               // AGENT-PLATFORM (1.0.5, Q9 review)
                                                                               setRemovalExpected: { [weak manager = userSessionManager] expected in
                                                                                   manager?.setRemovalExpected(expected, userID: userID)
                                                                               }))
        coordinator.actionsPublisher
            .sink { [weak self] action in
                switch action {
                case .accountDeactivated:
                    self?.signOut(userID: userID)
                }
            }
            .store(in: &cancellables)
        navigationStackCoordinator.push(coordinator)
    }
    
    /// What Settings asks before a sign-out (`UserSessionFlowCoordinator.runLogoutFlow`), but for its way to the chat
    /// backup's settings, which a closed app doesn't have. `isOnlyDevice` when it is known already.
    private func confirmSignOut(userID: String, isOnlyDevice: Bool = false) async {
        guard let userSession = userSessionManager.session(for: userID) else { return }
        let secureBackupController = userSession.clientProxy.secureBackupController
        
        showLoadingIndicator()
        let otherDevicesCheck = isOnlyDevice ? .known(hasOtherVerifiedDevice: false) : await userSession.clientProxy.checkForOtherDevices()
        hideLoadingIndicator()
        // Removed meanwhile, or the app opened again.
        guard userSessionManager.session(for: userID) != nil, ageCheckService.isClosed else { return }
        
        let hasOtherVerifiedDevice: Bool
        switch otherDevicesCheck {
        case .known(let hasDevice):
            hasOtherVerifiedDevice = hasDevice
        case .noServer:
            await signOutWithNoServer(userID) { [weak self] in await self?.confirmSignOut(userID: userID, isOnlyDevice: true) }
            return
        case .failed:
            navigationRootCoordinator.alertInfo = .init(id: .init())
            return
        }
        
        switch AvailableRecoveryOptions(hasOtherVerifiedDevice: hasOtherVerifiedDevice, recoveryState: secureBackupController.recoveryState.value) {
        case .otherVerifiedDevice:
            showSecureBackupSheet(for: userSession, mode: .confirmationOnly) // Upstream 26.12.3's confirmation (Q9).
        case .recoveryKeyOnly where secureBackupController.keyBackupState.value != .enabled:
            showSignOutAlert(for: userSession,
                             title: L10n.screenSignoutKeyBackupDisabledTitle,
                             message: L10n.screenSignoutKeyBackupDisabledSubtitle)
        case .recoveryKeyOnly:
            showSecureBackupSheet(for: userSession, mode: .saveRecoveryKey)
        case .noOptions:
            showSecureBackupSheet(for: userSession, mode: .noRecovery)
        }
    }
    
    private func showSignOutAlert(for userSession: UserSessionProtocol, title: String, message: String) {
        let userID = userSession.clientProxy.userID
        let account = userSession.clientProxy.userProfilePublisher.value
        navigationRootCoordinator.alertInfo = .init(id: .init(),
                                                    title: title,
                                                    message: account.signOutAlertMessage(message, namesAccount: hasSeveralAccounts),
                                                    primaryButton: .init(title: UntranslatedL10n.screenSignoutConfirmationDialogSubmitSpiral, role: .destructive) { [weak self] in
                                                        self?.signOutAsAsked(userID: userID)
                                                    },
                                                    secondaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil))
    }
    
    private var hasSeveralAccounts: Bool {
        userSessionManager.userIDs.count > 1
    }
    
    private func showSecureBackupSheet(for userSession: UserSessionProtocol, mode: SecureBackupLogoutConfirmationScreenViewMode) {
        let userID = userSession.clientProxy.userID
        let sheetNavigationStackCoordinator = NavigationStackCoordinator()
        let coordinator = SecureBackupLogoutFlowCoordinator(parameters: .init(userSession: userSession,
                                                                              userIndicatorController: userIndicatorController,
                                                                              navigationStackCoordinator: sheetNavigationStackCoordinator,
                                                                              mode: mode,
                                                                              namesAccount: hasSeveralAccounts))
        coordinator.actionsPublisher
            .sink { [weak self] action in
                self?.navigationStackCoordinator.setSheetCoordinator(nil)
                if case .logout = action {
                    self?.signOutAsAsked(userID: userID)
                }
            }
            .store(in: &cancellables)
        
        openUserID = userID
        secureBackupLogoutFlowCoordinator = coordinator
        coordinator.start()
        navigationStackCoordinator.setSheetCoordinator(sheetNavigationStackCoordinator) { [weak self] in
            self?.secureBackupLogoutFlowCoordinator = nil
        }
    }
    
    /// The person confirmed it, so they hear when the server can't be told, and may stay.
    private func signOutAsAsked(userID: String) {
        guard !isSignOutOnItsWay else { return } // It would take away the first one's indicator.
        isSignOutOnItsWay = true
        showLoadingIndicator()
        Task { [userSessionManager, leavesAnyway, weak self] in
            await userSessionManager.signOut(userID: userID) {
                self?.hideLoadingIndicator()
                let isLeaving = await leavesAnyway(userID)
                if isLeaving {
                    self?.showLoadingIndicator()
                }
                return isLeaving
            }
            self?.isSignOutOnItsWay = false
            self?.hideLoadingIndicator()
        }
    }
    
    /// The account was deleted.
    private func signOut(userID: String) {
        showLoadingIndicator()
        Task { [userSessionManager, weak self] in
            await userSessionManager.logout(userID: userID)
            self?.hideLoadingIndicator()
        }
    }
    
    private func showDeveloperOptions() {
        let stackCoordinator = NavigationStackCoordinator()
        stackCoordinator.setRootCoordinator(DeveloperOptionsScreenCoordinator(appSettings: appSettings,
                                                                              screenHook: appHooks.developerOptionsScreenHook,
                                                                              clientProxy: nil))
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator)
    }
    
    // MARK: - User Indicators
    
    private let loadingIndicatorID = "\(SpiralNoticeFlowCoordinator.self)-Loading"
    
    private func showLoadingIndicator() {
        userIndicatorController.submitIndicator(UserIndicator(id: loadingIndicatorID, type: .modal, title: L10n.commonLoading, persistent: true))
    }
    
    private func hideLoadingIndicator() {
        userIndicatorController.retractIndicatorWithId(loadingIndicatorID)
    }
}
