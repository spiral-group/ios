//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

enum SettingsFlowCoordinatorAction {
    // AGENT-PLATFORM (Brief 0073): someone who joined by invitation was
    // tapped — the session flow opens their profile on the Chats tab.
    case openUserProfile(userID: String)
    case fromProfile(PushedProfileAction) // AGENT-PLATFORM (1.0.5): from a profile opened on the list of who was invited.
    // AGENT-PLATFORM (1.0.4, multi-account iOS-5): upstream's senders, from Settings' account list.
    case addAccount
    case switchAccount(userID: String)
    case clearCache
    case runLogoutFlow
    /// Logout without a confirmation. The account was deactivated.
    case accountDeactivated
    /// Logout without a confirmation. The user forgot their PIN.
    case forceLogout
}

class SettingsFlowCoordinator: FlowCoordinatorProtocol {
    private let appLockService: AppLockServiceProtocol
    private let isInSecondaryWindow: Bool
    private let navigationStackCoordinator: NavigationStackCoordinator
    private let flowParameters: CommonFlowParameters
    
    private var userSettings: UserSettings {
        flowParameters.userSession.userSettings
    }
    
    // periphery:ignore - retaining purpose
    private var appLockSetupFlowCoordinator: AppLockSetupFlowCoordinator?
    private var bugReportFlowCoordinator: BugReportFlowCoordinator?
    // periphery:ignore - retaining purpose
    private var encryptionSettingsFlowCoordinator: EncryptionSettingsFlowCoordinator?
    // periphery:ignore - retaining purpose
    private var linkNewDeviceFlowCoordinator: LinkNewDeviceFlowCoordinator?
    
    private var cancellables = Set<AnyCancellable>()
    
    private let actionsSubject: PassthroughSubject<SettingsFlowCoordinatorAction, Never> = .init()
    var actions: AnyPublisher<SettingsFlowCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(appLockService: AppLockServiceProtocol,
         isInSecondaryWindow: Bool,
         navigationStackCoordinator: NavigationStackCoordinator,
         flowParameters: CommonFlowParameters) {
        self.appLockService = appLockService
        self.isInSecondaryWindow = isInSecondaryWindow
        self.navigationStackCoordinator = navigationStackCoordinator
        self.flowParameters = flowParameters
    }
    
    func start(animated: Bool) {
        fatalError("Unavailable")
    }
    
    func handleAppRoute(_ appRoute: AppRoute, animated: Bool) {
        MXLog.info("Handling app route: \(appRoute)")
        
        switch appRoute {
        case .settings:
            presentSettingsScreen(animated: animated)
        case .chatBackupSettings:
            startEncryptionSettingsFlow()
        case .aiConsentSettings: // AGENT-PLATFORM (decisions 150, 187): the toggle is the first row of Privacy.
            presentModerationAndSafetySettings()
        case .phoneNumberSettings: // AGENT-PLATFORM (1.0.5, Brief 0088)
            presentPhoneNumber()
        default:
            break
        }
    }
    
    func clearRoute(animated: Bool) {
        fatalError("Unavailable")
    }
    
    // MARK: - Private
    
    private func presentSettingsScreen(animated: Bool) {
        // AGENT-PLATFORM (1.0.4, multi-account iOS-5): the account list is back, in Spiral's Settings.
        let settingsScreenCoordinator = SettingsScreenCoordinator(parameters: .init(userSession: flowParameters.userSession,
                                                                                    availableSessionsPublisher: flowParameters.availableSessionsPublisher,
                                                                                    isInSecondaryWindow: isInSecondaryWindow,
                                                                                    userIndicatorController: flowParameters.userIndicatorController))
        
        settingsScreenCoordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .userDetails:
                    presentUserDetailsEditScreen()
                case .addAccount: // AGENT-PLATFORM (1.0.4, multi-account iOS-5)
                    actionsSubject.send(.addAccount)
                case .switchAccount(let userID): // AGENT-PLATFORM (1.0.4, multi-account iOS-5)
                    actionsSubject.send(.switchAccount(userID: userID))
                case let .userStatusExpressionPicker(continuation):
                    presentExpressionPicker(expressionPickerContinuation: continuation)
                case .invitePeople: // AGENT-PLATFORM (Brief 0073).
                    presentInvitePeopleScreen()
                case .security: // AGENT-PLATFORM (decision 187).
                    presentSecuritySettings()
                case .phoneNumber: // AGENT-PLATFORM (1.0.5, Brief 0088).
                    presentPhoneNumber()
                case .privacy: // AGENT-PLATFORM (decision 187): upstream's Moderation and safety plus AI consent.
                    presentModerationAndSafetySettings()
                case .notifications:
                    presentNotificationSettings()
                case .yourData: // AGENT-PLATFORM (Brief 0078).
                    presentYourDataScreen()
                case .appearanceAndMedia: // AGENT-PLATFORM (decision 187).
                    presentAppearanceAndMediaSettings()
                case .analytics:
                    presentAnalyticsScreen()
                case .bugReport:
                    bugReportFlowCoordinator = BugReportFlowCoordinator(parameters: .init(flow: .userSession(flowParameters.userSession),
                                                                                          presentationMode: .push(navigationStackCoordinator),
                                                                                          bugReportService: flowParameters.bugReportService,
                                                                                          bugReportHook: flowParameters.userSession.userHooks.bugReportHook,
                                                                                          userIndicatorController: flowParameters.userIndicatorController))
                    bugReportFlowCoordinator?.start()
                case .about:
                    presentLegalInformationScreen()
                case .labs:
                    presentLabs()
                case .developerOptions:
                    presentDeveloperOptions()
                case .logout:
                    actionsSubject.send(.runLogoutFlow)
                case .deactivateAccount:
                    presentDeactivateAccount()
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.setRootCoordinator(settingsScreenCoordinator, animated: animated)
    }
    
    // AGENT-PLATFORM (decision 188): no row opens Labs; kept for upstream syncs.
    private func presentLabs() {
        let coordinator = LabsScreenCoordinator(parameters: .init(userSettings: userSettings))
        coordinator.actions
            .sink { [weak self] action in
                switch action {
                case .clearCache:
                    self?.actionsSubject.send(.clearCache)
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator)
    }
    
    private func startEncryptionSettingsFlow() {
        let coordinator = EncryptionSettingsFlowCoordinator(parameters: .init(userSession: flowParameters.userSession,
                                                                              userIndicatorController: flowParameters.userIndicatorController,
                                                                              navigationStackCoordinator: navigationStackCoordinator))
        coordinator.actionsPublisher.sink { [weak self] action in
            switch action {
            case .complete:
                // The flow coordinator tidies up the stack, no need to do anything.
                self?.encryptionSettingsFlowCoordinator = nil
            }
        }
        .store(in: &cancellables)
        
        encryptionSettingsFlowCoordinator = coordinator
        coordinator.start()
    }
    
    private func presentExpressionPicker(expressionPickerContinuation: ExpressionPickerScreenContinuation) {
        let coordinator = ExpressionPickerScreenCoordinator(parameters: .init(mode: .userStatus,
                                                                              selectedEmojis: [],
                                                                              emojiProvider: flowParameters.emojiProvider,
                                                                              continuation: expressionPickerContinuation))
        coordinator.actions
            .sink { [weak self] action in
                switch action {
                case .dismiss:
                    self?.navigationStackCoordinator.setSheetCoordinator(nil)
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.setSheetCoordinator(coordinator)
    }
    
    private func presentUserDetailsEditScreen() {
        let coordinator = UserDetailsEditScreenCoordinator(parameters: .init(userSession: flowParameters.userSession,
                                                                             mediaUploadingPreprocessor: MediaUploadingPreprocessor(userSettings: userSettings),
                                                                             navigationStackCoordinator: navigationStackCoordinator,
                                                                             appMediator: flowParameters.appMediator,
                                                                             userIndicatorController: flowParameters.userIndicatorController))
        coordinator.actions
            .sink { [weak self] action in
                switch action {
                case .dismiss:
                    self?.navigationStackCoordinator.pop()
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator)
    }
    
    private func startLinkNewDeviceFlow() {
        let stackCoordinator = NavigationStackCoordinator()
        let flowCoordinator = LinkNewDeviceFlowCoordinator(navigationStackCoordinator: stackCoordinator,
                                                           appLockService: appLockService,
                                                           flowParameters: flowParameters)
        flowCoordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .dismiss:
                    navigationStackCoordinator.setSheetCoordinator(nil)
                case .requestOAuthAuthorisation(let url, let continuation):
                    presentAccountManagementURL(url, continuation: continuation)
                case .forceLogout:
                    actionsSubject.send(.forceLogout)
                }
            }
            .store(in: &cancellables)
        
        linkNewDeviceFlowCoordinator = flowCoordinator
        flowCoordinator.start()
        
        navigationStackCoordinator.setSheetCoordinator(stackCoordinator) { [weak self] in
            self?.linkNewDeviceFlowCoordinator = nil
        }
    }
    
    private func presentAnalyticsScreen() {
        let coordinator = AnalyticsSettingsScreenCoordinator(parameters: .init(userSettings: userSettings,
                                                                               analytics: flowParameters.analytics))
        navigationStackCoordinator.push(coordinator)
    }
    
    private func presentAppLockSetupFlow() {
        let coordinator = AppLockSetupFlowCoordinator(presentingFlow: .settings,
                                                      appLockService: appLockService,
                                                      navigationStackCoordinator: navigationStackCoordinator)
        coordinator.actions.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .complete:
                // The flow coordinator tidies up the stack, no need to do anything.
                appLockSetupFlowCoordinator = nil
            case .forceLogout:
                actionsSubject.send(.forceLogout)
            }
        }
        .store(in: &cancellables)
        
        appLockSetupFlowCoordinator = coordinator
        coordinator.start()
    }
    
    private func presentLegalInformationScreen() {
        navigationStackCoordinator.push(LegalInformationScreenCoordinator(userSettings: userSettings,
                                                                          appMediator: flowParameters.appMediator)) // AGENT-PLATFORM (Brief 0078)
    }
    
    // AGENT-PLATFORM (Brief 0073 / ADR-0008).
    private var invitePeopleFlow: InvitePeopleFlow?
    private func presentInvitePeopleScreen() {
        let flow = InvitePeopleFlow(navigationStackCoordinator: navigationStackCoordinator, flowParameters: flowParameters) { [weak self] action in
            switch action {
            case .openUser(let userID): self?.actionsSubject.send(.openUserProfile(userID: userID))
            case .fromProfile(let action): self?.actionsSubject.send(.fromProfile(action))
            }
        }
        invitePeopleFlow = flow
        flow.start()
    }
    
    // AGENT-PLATFORM (Brief 0075): a new account phrase from this device.
    // 1.0.3: an account made with Apple has none yet, so the same flow adds its first.
    private var newPhrasePresenter: NewPhrasePresenter?
    private func startNewPhrase(addsFirstPhrase: Bool) {
        // One sign-in flow at a time: a second tap while one runs starts nothing.
        guard newPhrasePresenter == nil, providerLinkPresenter == nil else { return }
        guard let service = flowParameters.userSession.agentPlatformService else {
            securitySettingsCoordinator?.signInFlowFinished()
            return
        }
        let presenter = NewPhrasePresenter(agentPlatformService: service,
                                           presentationAnchor: flowParameters.windowManager.mainWindow,
                                           addsFirstPhrase: addsFirstPhrase)
        newPhrasePresenter = presenter
        let account = signInFlowAccount
        runSignInFlow(account: account) { [weak self] in
            let outcome = await presenter.start()
            self?.newPhrasePresenter = nil
            // AGENT-PLATFORM (1.0.4, lane BU): the outcome's words live beside it, where they are tested.
            return await Self.newPhraseIndicator(after: outcome,
                                                 addsFirstPhrase: addsFirstPhrase,
                                                 phraseBefore: presenter.phraseBefore,
                                                 securityScreen: self?.securitySettingsCoordinator,
                                                 account: account,
                                                 agentPlatformService: service)
        }
    }
    
    // AGENT-PLATFORM (1.0.4, lane BU round 4, rule A): a sign-in flow's result is said only while the Settings flow it
    // ran from is alive, for that account. The flow and the words after it are one of this coordinator's tasks,
    // cancelled when this Settings flow stops — `UserSessionFlowCoordinator.stop`, which every way out of the account's
    // flow passes through (Add account, a switch, sign-out's teardown, clearing the cache), for the tab's flow and the
    // Mac's Settings window alike — or goes away (a Settings window closed).
    // A cancelled task counts as a gone account (`SignInFlowAccount.isGone`), so it reads nothing more and says nothing.
    // AGENT-PLATFORM (1.0.4, lane BU round 5): every flow still running, not only the last: a second flow started while
    // the first's re-read is out (Add phrase right after adding Apple) no longer silences the first's words.
    /// The sign-in flows running from this Settings flow, with the words after them; each leaves when it ends.
    private(set) var signInFlowTasks: [UUID: Task<Void, Never>] = [:]
    
    /// Runs `flow` (a sign-in flow and the words it ends with) as one of this Settings flow's tasks; its words are
    /// submitted only if, right then, the flow's account is still on screen and this Settings flow still runs.
    @discardableResult
    func runSignInFlow(account: SignInFlowAccount, _ flow: @escaping () async -> UserIndicator?) -> Task<Void, Never> {
        let indicators = flowParameters.userIndicatorController
        let id = UUID()
        let task = Task { [weak self] in
            defer { self?.signInFlowTasks[id] = nil }
            let indicator = await flow()
            // The last guard, right before the words land.
            guard let indicator, !account.isGone else { return }
            indicators.submitIndicator(indicator)
        }
        signInFlowTasks[id] = task
        return task
    }
    
    /// This Settings flow stops: no sign-in flow's words still to come are said.
    func stop() {
        signInFlowTasks.values.forEach { $0.cancel() }
        signInFlowTasks.removeAll()
    }
    
    isolated deinit {
        signInFlowTasks.values.forEach { $0.cancel() }
    }
    
    // AGENT-PLATFORM (1.0.4, lane BU; operator 2026-12-07 «Як в Apple і Google»): a failure after the page opened says
    // «Something went wrong», or «added» when the re-read shows the first phrase there, as adding Apple or Google does.
    /// What Settings says once the new-phrase or add-phrase flow ends. Every outcome reloads the Security screen (a
    /// sheet closed after the page already saved still changed the account); only an interrupted add waits for that
    /// read, or one of its own when the screen is gone or its read brought no answer. That add is said as added only
    /// when the server said «no phrase» as the flow began (`phraseBefore`, read beside the ticket): the screen's state may
    /// be old, and a phrase added on another device meanwhile would read the same. Nothing is said or read once the
    /// flow's account is gone (`SignInFlowAccount`).
    static func newPhraseIndicator(after outcome: NewPhrasePresenter.Outcome,
                                   addsFirstPhrase: Bool,
                                   phraseBefore: Bool?,
                                   securityScreen: SecuritySettingsScreenCoordinator?,
                                   account: SignInFlowAccount,
                                   agentPlatformService: AgentPlatformServiceProtocol) async -> UserIndicator? {
        guard !account.isGone else { return nil }
        let screenRead = securityScreen?.signInFlowFinished()
        guard outcome == .interrupted, addsFirstPhrase, phraseBefore == false else {
            return outcome.indicator(addsFirstPhrase: addsFirstPhrase)
        }
        switch await signInFlowRead(screenRead: screenRead, readsOwnWhenUnanswered: true,
                                    account: account, agentPlatformService: agentPlatformService) {
        case .accountGone:
            return nil
        case .methods(let methods):
            return outcome.confirmed(by: methods, addsFirstPhrase: addsFirstPhrase).indicator(addsFirstPhrase: addsFirstPhrase)
        }
    }
    
    // AGENT-PLATFORM (1.0.4, lane BU rounds 2–3): a flow's words and reads belong to the account it ran for. Covered:
    // that account signed out (its settings reset: `UserSessionManager.logout` resets them, and the Security screen's
    // read then answers nil on purpose), and another account switched to (`selectAccount` puts it first in the sessions
    // the flow parameters publish). Either way a read of the flow's own would ask the old account's service, and the
    // app-wide indicator would land over the sign-in screen or the other account. Checked before each read, after each,
    // and right before the indicator is submitted. Round 4 (rule A): a cancelled task — its Settings flow stopped —
    // counts as gone too.
    /// The account a sign-in flow ran for, and whether it is gone: signed out, no longer the account on screen, or its
    /// Settings flow stopped (the current task cancelled).
    struct SignInFlowAccount {
        let accountSettings: AccountSettings
        /// Whether the flow's account is still the one on screen.
        let isShown: () -> Bool
        
        var isGone: Bool {
            accountSettings.isReset || !isShown() || Task.isCancelled
        }
    }
    
    /// This flow's account.
    var signInFlowAccount: SignInFlowAccount {
        Self.signInFlowAccount(for: flowParameters.userSession, sessions: flowParameters.availableSessionsPublisher)
    }
    
    /// `userSession`'s account, on screen while it is first among `sessions`: the session manager publishes the active
    /// account first (`UserSessionManager.activeSession`, reordered by `selectAccount`).
    static func signInFlowAccount(for userSession: UserSessionProtocol,
                                  sessions: CurrentValuePublisher<[UserSessionDetails], Never>) -> SignInFlowAccount {
        let userID = userSession.clientProxy.userID
        return SignInFlowAccount(accountSettings: userSession.userSettings.account) {
            sessions.value.first?.userID == userID
        }
    }
    
    enum SignInFlowRead: Equatable {
        /// The flow's account was signed out or switched away from before or during the read: say nothing, read nothing
        /// more.
        case accountGone
        /// The account's sign-in methods; `nil` when no read answered.
        case methods(SignInMethods?)
    }
    
    /// The read that confirms a sign-in flow's outcome: the Security screen's, then — when it brought no answer and the
    /// outcome wants one — one of the flow's own, unless the flow's account is gone at any point.
    static func signInFlowRead(screenRead: Task<SignInMethods?, Never>?,
                               readsOwnWhenUnanswered: Bool,
                               account: SignInFlowAccount,
                               agentPlatformService: AgentPlatformServiceProtocol) async -> SignInFlowRead {
        guard !account.isGone else { return .accountGone }
        var methods = await screenRead?.value
        guard !account.isGone else { return .accountGone }
        if methods == nil, readsOwnWhenUnanswered {
            methods = try? await agentPlatformService.fetchSignInMethods().get()
            guard !account.isGone else { return .accountGone }
        }
        return .methods(methods)
    }
    
    // AGENT-PLATFORM (1.0.3, operator 2026-11-20): add Sign in with Apple to a phrase account; 1.0.4 (G7): or Google.
    private var providerLinkPresenter: ProviderLinkPresenter?
    private func startProviderLink(_ provider: SignInProvider) {
        guard newPhrasePresenter == nil, providerLinkPresenter == nil else { return }
        guard let service = flowParameters.userSession.agentPlatformService else {
            securitySettingsCoordinator?.signInFlowFinished()
            return
        }
        let presenter = ProviderLinkPresenter(provider: provider,
                                              agentPlatformService: service,
                                              presentationAnchor: flowParameters.windowManager.mainWindow)
        providerLinkPresenter = presenter
        let account = signInFlowAccount
        runSignInFlow(account: account) { [weak self] in
            let claimed = await presenter.start()
            self?.providerLinkPresenter = nil
            // AGENT-PLATFORM (1.0.4, multi-account iOS-5): the outcome's words live beside it, where they are tested.
            return await Self.providerLinkIndicator(after: claimed,
                                                    provider: provider,
                                                    securityScreen: self?.securitySettingsCoordinator,
                                                    account: account,
                                                    agentPlatformService: service)
        }
    }
    
    // AGENT-PLATFORM (1.0.4, lane AN): the flow ends before the re-read, so a stalled network doesn't hold the rows;
    // the return URL is only a claim, so «added» and «taken» wait for that read.
    /// What Settings says once adding Sign in with Apple or Google ends: the claimed outcome, confirmed by the read that
    /// ends the flow on the Security screen, or by one read of its own when that screen is gone or its read brought no
    /// answer. Nothing is said or read once the flow's account is gone (1.0.4, lane BU rounds 2–3).
    static func providerLinkIndicator(after claimed: ProviderLinkPresenter.Outcome,
                                      provider: SignInProvider,
                                      securityScreen: SecuritySettingsScreenCoordinator?,
                                      account: SignInFlowAccount,
                                      agentPlatformService: AgentPlatformServiceProtocol) async -> UserIndicator? {
        guard !account.isGone else { return nil }
        // AGENT-PLATFORM (1.0.4 hardening): the screen's read failed, or another flow's read superseded it — on a
        // slow network that swallowed a true «added». One read of its own then decides.
        switch await signInFlowRead(screenRead: securityScreen?.signInFlowFinished(),
                                    readsOwnWhenUnanswered: claimed == .linked || claimed == .taken || claimed == .interrupted,
                                    account: account,
                                    agentPlatformService: agentPlatformService) {
        case .accountGone:
            return nil
        case .methods(let methods):
            return claimed.confirmed(by: methods, for: provider).indicator(for: provider)
        }
    }
    
    // AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100): the account's phone number and the page that confirms one.
    /// Held weakly: the navigation stack owns it.
    private weak var phoneNumberCoordinator: PhoneNumberScreenCoordinator?
    private var phoneNumberCancellable: AnyCancellable?
    /// Replaced by the tests.
    lazy var makePhoneLinkPresenter: (PhoneLinkServiceProtocol) -> PhoneLinkPresenter = { [flowParameters] in
        PhoneLinkPresenter(links: $0, presentationAnchor: flowParameters.windowManager.mainWindow)
    }
    
    private var isPhonePageOpen = false
    
    private func presentPhoneNumber() {
        guard let contacts = flowParameters.userSession.contacts else { return }
        let coordinator = PhoneNumberScreenCoordinator(parameters: .init(number: contacts.number, links: contacts.links))
        phoneNumberCancellable = coordinator.actionsPublisher
            .sink { [weak self, weak coordinator] action in
                switch action {
                case .confirmNumber:
                    self?.openPhonePage(links: contacts.links)
                case .close:
                    guard let self, let coordinator, navigationStackCoordinator.stackCoordinators.last === coordinator else { return }
                    navigationStackCoordinator.pop()
                }
            }
        phoneNumberCoordinator = coordinator
        navigationStackCoordinator.push(coordinator)
    }
    
    /// One of this flow's tasks, as a sign-in flow is: when another account comes on screen, the page goes with the flow it
    /// was opened from. What it came back with is taken to its account whatever happens here.
    func openPhonePage(links: PhoneLinkServiceProtocol) {
        guard !isPhonePageOpen else { return }
        isPhonePageOpen = true
        let presenter = makePhoneLinkPresenter(links)
        runSignInFlow(account: signInFlowAccount) { [weak self, phoneLinkReturned = flowParameters.phoneLinkReturned] in
            let outcome = await presenter.start()
            if case .returned(let phoneReturn) = outcome {
                phoneLinkReturned(phoneReturn)
            }
            self?.isPhonePageOpen = false
            self?.phoneNumberCoordinator?.pageClosed(outcome)
            return nil // The page with the number says how it went.
        }
    }
    
    // AGENT-PLATFORM (Brief 0078): the account export and one call's export.
    private func presentYourDataScreen() {
        guard let service = flowParameters.userSession.agentPlatformService else { return }
        let coordinator = YourDataScreenCoordinator(parameters: .init(agentPlatformService: service,
                                                                      clientProxy: flowParameters.userSession.clientProxy,
                                                                      userIndicatorController: flowParameters.userIndicatorController))
        navigationStackCoordinator.push(coordinator)
    }
    
    private func presentBlockedUsersScreen() {
        let coordinator = BlockedUsersScreenCoordinator(parameters: .init(hideProfiles: userSettings.app.hideIgnoredUserProfiles,
                                                                          userSession: flowParameters.userSession,
                                                                          userIndicatorController: flowParameters.userIndicatorController))
        navigationStackCoordinator.push(coordinator)
    }
    
    private func presentNotificationSettings() {
        let notificationParameters = NotificationSettingsScreenCoordinatorParameters(navigationStackCoordinator: navigationStackCoordinator,
                                                                                     userSession: flowParameters.userSession,
                                                                                     userNotificationCenter: UNUserNotificationCenter.current(),
                                                                                     userIndicatorController: flowParameters.userIndicatorController,
                                                                                     isModallyPresented: false)
        let coordinator = NotificationSettingsScreenCoordinator(parameters: notificationParameters)
        navigationStackCoordinator.push(coordinator)
    }
    
    // AGENT-PLATFORM (decision 187): «Privacy» is upstream's Moderation and
    // safety screen plus the AI consent row.
    private func presentModerationAndSafetySettings() {
        let parameters = ModerationAndSafetySettingsScreenCoordinatorParameters(userSession: flowParameters.userSession,
                                                                                userIndicatorController: flowParameters.userIndicatorController)
        let coordinator = ModerationAndSafetySettingsScreenCoordinator(parameters: parameters)
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .blockedUsers:
                    presentBlockedUsersScreen()
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator)
    }
    
    // AGENT-PLATFORM (decision 187): the Security hub; each row opens a presenter of this flow.
    /// Held weakly: the navigation stack owns it, and a sign-in method added from it reloads its rows.
    private weak var securitySettingsCoordinator: SecuritySettingsScreenCoordinator?
    private func presentSecuritySettings() {
        let coordinator = SecuritySettingsScreenCoordinator(parameters: .init(userSession: flowParameters.userSession,
                                                                              appSettings: flowParameters.userSession.userSettings.app))
        securitySettingsCoordinator = coordinator
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .newPhrase(let addsFirstPhrase):
                    startNewPhrase(addsFirstPhrase: addsFirstPhrase)
                case .addProvider(let provider):
                    startProviderLink(provider)
                case .manageAccount(let url):
                    presentAccountManagementURL(url)
                case .linkNewDevice:
                    startLinkNewDeviceFlow()
                case .secureBackup:
                    startEncryptionSettingsFlow()
                case .appLock:
                    presentAppLockSetupFlow()
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator)
    }
    
    // AGENT-PLATFORM (decision 187): upstream's inline Appearance picker and MediaUploadQualitySettingsScreen, as one screen.
    private func presentAppearanceAndMediaSettings() {
        let coordinator = AppearanceAndMediaSettingsScreenCoordinator(parameters: .init(appSettings: flowParameters.userSession.userSettings.app,
                                                                                        analytics: flowParameters.analytics))
        navigationStackCoordinator.push(coordinator)
    }
    
    private func presentDeveloperOptions() {
        let coordinator = DeveloperOptionsScreenCoordinator(appSettings: userSettings.app,
                                                            screenHook: flowParameters.userSession.userHooks.developerOptionsScreenHook,
                                                            clientProxy: flowParameters.userSession.clientProxy)
        
        coordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .clearCache:
                    actionsSubject.send(.clearCache)
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator)
    }
    
    private func presentDeactivateAccount() {
        let parameters = DeactivateAccountScreenCoordinatorParameters(clientProxy: flowParameters.userSession.clientProxy,
                                                                      mediaProvider: flowParameters.userSession.mediaProvider, // AGENT-PLATFORM (1.0.4)
                                                                      userIndicatorController: flowParameters.userIndicatorController,
                                                                      // AGENT-PLATFORM (Brief 0078)
                                                                      spiralDeletion: flowParameters.userSession.agentPlatformService.map {
                                                                          SpiralAccountDeletion(agentPlatformService: $0,
                                                                                                platformSync: flowParameters.userSession.platformSync,
                                                                                                accountDeleted: { [signOut = flowParameters.signOutDeletedAccount,
                                                                                                                   userID = flowParameters.userSession.clientProxy.userID] in
                                                                                                    signOut(userID)
                                                                                                })
                                                                      },
                                                                      // AGENT-PLATFORM (1.0.5, Q9 review)
                                                                      setRemovalExpected: { [setRemovalExpected = flowParameters.setRemovalExpected,
                                                                                             userID = flowParameters.userSession.clientProxy.userID] expected in
                                                                          setRemovalExpected(expected, userID)
                                                                      })
        let coordinator = DeactivateAccountScreenCoordinator(parameters: parameters)
        
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .accountDeactivated:
                    actionsSubject.send(.accountDeactivated)
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.push(coordinator)
    }
    
    // MARK: OAuth Account Management
    
    /// AGENT-PLATFORM (1.0.5): «Devices & sessions», the page of the Security hub's row, for a screen outside Settings that sends
    /// the person there. It opens over whatever is on screen.
    func showDevices() {
        let account = signInFlowAccount
        Task { [weak self, flowParameters] in
            let url = await flowParameters.userSession.clientProxy.accountURL(action: .profile)
            guard !account.isGone else { return } // Another account is on screen: this one's page isn't for it.
            guard let url else {
                MXLog.error("No address for «Devices & sessions»")
                flowParameters.userIndicatorController.submitIndicator(UserIndicator(title: L10n.commonSomethingWentWrong))
                return
            }
            self?.presentAccountManagementURL(url)
        }
    }
    
    private var accountSettingsPresenter: OAuthAccountSettingsPresenter?
    private func presentAccountManagementURL(_ url: URL, continuation: OAuthAccountSettingsPresenter.Continuation? = nil) {
        // Note to anyone in the future if you come back here to make this open in Safari instead of a WAS.
        // As of iOS 16, there is an issue on the simulator with accessing the cookie but it works on a device. 🤷‍♂️
        accountSettingsPresenter = OAuthAccountSettingsPresenter(accountURL: url,
                                                                 presentationAnchor: flowParameters.windowManager.mainWindow,
                                                                 appMediator: flowParameters.appMediator,
                                                                 userSession: flowParameters.userSession,
                                                                 continuation: continuation)
        accountSettingsPresenter?.start()
    }
}
