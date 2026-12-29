//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI

typealias SettingsScreenViewModelType = StateStoreViewModelV2<SettingsScreenViewState, SettingsScreenViewAction>

class SettingsScreenViewModel: SettingsScreenViewModelType, SettingsScreenViewModelProtocol {
    private let userSettings: UserSettings
    private let clientProxy: ClientProxyProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    // AGENT-PLATFORM (Brief 0078): App Review 2.3.1 — no hidden features in a Release build.
    /// Whether Developer options may appear at all: Debug and Nightly builds only.
    private let allowsDeveloperOptions: Bool
    // AGENT-PLATFORM (1.0.5, operator 2026-12-18): with no rageshake server, «Report a problem» mails the logs to support.
    private let logReporter: SpiralLogReporter
    private var isPreparingLogReport = false
    /// The archive Mail or the share sheet has open, removed once it closes.
    private var openLogArchive: URL?
    
    private var actionsSubject: PassthroughSubject<SettingsScreenViewModelAction, Never> = .init()
    
    var actions: AnyPublisher<SettingsScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(userSession: UserSessionProtocol,
         availableSessionsPublisher: CurrentValuePublisher<[UserSessionDetails], Never>, // AGENT-PLATFORM (1.0.4)
         isInSecondaryWindow: Bool,
         userIndicatorController: UserIndicatorControllerProtocol,
         allowsDeveloperOptions: Bool = AppSettings.appBuildType != .release, // AGENT-PLATFORM (Brief 0078)
         logReporter: SpiralLogReporter = .live) { // AGENT-PLATFORM (1.0.5)
        userSettings = userSession.userSettings
        clientProxy = userSession.clientProxy
        self.userIndicatorController = userIndicatorController
        self.allowsDeveloperOptions = allowsDeveloperOptions
        self.logReporter = logReporter
        
        super.init(initialViewState: .init(deviceID: userSession.clientProxy.deviceID,
                                           userProfile: userSession.clientProxy.userProfilePublisher.value,
                                           // AGENT-PLATFORM (1.0.3): the same link other people's profiles share.
                                           shareLink: SpiralLink(userID: userSession.clientProxy.userID)?.webURL,
                                           // AGENT-PLATFORM (1.0.4): nothing pops in.
                                           otherAccounts: Self.otherAccounts(in: availableSessionsPublisher.value, shownUserID: userSession.clientProxy.userID),
                                           // AGENT-PLATFORM (Brief 0078): a Spiral account is deleted through the platform.
                                           showAccountDeactivation: userSession.clientProxy.canDeactivateAccount || userSession.agentPlatformService != nil,
                                           showYourData: userSession.agentPlatformService != nil, // AGENT-PLATFORM (Brief 0078)
                                           showPhoneNumber: userSession.contacts?.number.statePublisher.value.isOffered ?? false, // AGENT-PLATFORM (1.0.5, Brief 0088)
                                           showDeveloperOptions: allowsDeveloperOptions && userSettings.app.developerOptionsEnabled, // AGENT-PLATFORM (Brief 0078)
                                           showAnalyticsSettings: userSettings.app.canPromptForAnalytics,
                                           navigationBarVisibility: isInSecondaryWindow ? .hidden : .automatic,
                                           bindings: .init(userSettings: userSettings)),
                   mediaProvider: userSession.mediaProvider)
        
        userSettings.app.developerOptionsEnabledPublisher
            .map { allowsDeveloperOptions && $0 } // AGENT-PLATFORM (Brief 0078): a stored `true` from an older build stays hidden.
            .weakAssign(to: \.state.showDeveloperOptions, on: self)
            .store(in: &cancellables)
        
        let shownUserID = userSession.clientProxy.userID
        availableSessionsPublisher
            .dropFirst()
            .map { Self.otherAccounts(in: $0, shownUserID: shownUserID) }
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.otherAccounts, on: self)
            .store(in: &cancellables)
        
        userSession.clientProxy.userProfilePublisher
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.userProfile, on: self)
            .store(in: &cancellables)
        
        userSession.contacts?.number.statePublisher // AGENT-PLATFORM (1.0.5, Brief 0088)
            .map(\.isOffered)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.state.showPhoneNumber, on: self)
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (decision 187): Encryption lives in the Security hub;
        // its badge stays visible here, on the hub's row.
        userSession.sessionSecurityStatePublisher
            .receive(on: DispatchQueue.main)
            .map(\.needsRecoverySetup)
            .weakAssign(to: \.state.showSecuritySectionBadge, on: self)
            .store(in: &cancellables)
        
        Task {
            if case .success(true) = await userSession.clientProxy.isUserStatusSupported() {
                state.showUserStatusInput = true
            }
            await userSession.clientProxy.loadUserProfileIfNeeded()
        }
    }
    
    override func process(viewAction: SettingsScreenViewAction) {
        switch viewAction {
            
        case .userDetails:
            actionsSubject.send(.userDetails)
        case .addAccount: // AGENT-PLATFORM (1.0.4, multi-account iOS-5)
            actionsSubject.send(.addAccount)
        case .switchAccount(let userID): // AGENT-PLATFORM (1.0.4, multi-account iOS-5): the shown one is already shown.
            guard userID != clientProxy.userID else { return }
            actionsSubject.send(.switchAccount(userID: userID))
        case .userStatus(.pickStatus):
            state.bindings.isPresentingStatusPicker = true
        case .userStatus(.customStatus):
            state.bindings.isPresentingStatusPicker = false
            state.bindings.isShowingCustomStatusField = true
        case .userStatus(.pickCustomEmoji):
            pickCustomEmoji()
        case .userStatus(.set(let status)):
            Task { await setUserStatus(status) }
        case .userStatus(.clear):
            Task { await clearUserStatus() }
        case .userStatus(.cancel):
            state.bindings.isPresentingStatusPicker = false
            state.bindings.isShowingCustomStatusField = false
        case .invitePeople: // AGENT-PLATFORM (Brief 0073).
            actionsSubject.send(.invitePeople)
        case .security: // AGENT-PLATFORM (decision 187).
            actionsSubject.send(.security)
        case .phoneNumber: // AGENT-PLATFORM (1.0.5, Brief 0088).
            actionsSubject.send(.phoneNumber)
        case .privacy: // AGENT-PLATFORM (decision 187).
            actionsSubject.send(.privacy)
        case .notifications:
            actionsSubject.send(.notifications)
        case .yourData: // AGENT-PLATFORM (Brief 0078).
            actionsSubject.send(.yourData)
        case .appearanceAndMedia: // AGENT-PLATFORM (decision 187).
            actionsSubject.send(.appearanceAndMedia)
        case .analytics:
            actionsSubject.send(.analytics)
        case .reportBug:
            // AGENT-PLATFORM (1.0.5): Element's report screen needs a rageshake server; without one the logs go by email.
            if userSettings.account.bugReportRageshakeConfiguration.publisher.value.isEnabled {
                actionsSubject.send(.reportBug)
            } else if !isPreparingLogReport {
                isPreparingLogReport = true
                Task { await prepareLogReport() }
            }
        case .logReportClosed: // AGENT-PLATFORM (1.0.5)
            if let openLogArchive {
                SpiralLogArchive.remove(openLogArchive)
            }
            openLogArchive = nil
        case .about:
            actionsSubject.send(.about)
        case .labs:
            actionsSubject.send(.labs)
        case .logout:
            actionsSubject.send(.logout)
        case .enableDeveloperOptions:
            guard allowsDeveloperOptions else { return } // AGENT-PLATFORM (Brief 0078): seven taps do nothing in Release.
            userSettings.app.developerOptionsEnabled.toggle()
        case .developerOptions:
            actionsSubject.send(.developerOptions)
        case .deactivateAccount:
            actionsSubject.send(.deactivateAccount)
        }
    }
    
    // MARK: - Private
    
    /// AGENT-PLATFORM (1.0.4, multi-account; operator 2026-11-30, concept A): the accounts Settings lists, every one
    /// but the shown one, which the profile card above already is.
    private static func otherAccounts(in accounts: [UserSessionDetails], shownUserID: String) -> [UserSessionDetails] {
        accounts.filter { $0.userID != shownUserID }
    }
    
    private var pickCustomEmojiCancellable: AnyCancellable?
    private func pickCustomEmoji() {
        let (stream, continuation) = AsyncStream<ExpressionPickerItem>.makeStream()
        actionsSubject.send(.userStatusExpressionPicker(continuation))
        
        pickCustomEmojiCancellable = Task { [weak self] in
            for await case let .emoji(emoji) in stream {
                self?.state.bindings.customStatusEmoji = Character(emoji)
            }
        }
        .asCancellable()
    }
    
    private func setUserStatus(_ status: UserStatus.Raw) async {
        showSavingIndicator()
        defer { hideSavingIndicator() }
        
        state.bindings.isPresentingStatusPicker = false
        state.bindings.isShowingCustomStatusField = false
        
        if case .failure = await clientProxy.setUserStatus(status) {
            showFailureIndicator()
        }
    }
    
    /// Clears both the `UserStatus.Raw` and `UserStatus.Call` values simultaneously.
    private func clearUserStatus() async {
        showSavingIndicator()
        defer { hideSavingIndicator() }
        
        state.bindings.isPresentingStatusPicker = false
        state.bindings.isShowingCustomStatusField = false
        
        if case .failure = await clientProxy.clearUserStatus() {
            showFailureIndicator()
        }
    }
    
    /// AGENT-PLATFORM (1.0.5, operator 2026-12-18): zips the logs, then opens Mail to support with the archive, or the
    /// share sheet on a phone without Mail. A second tap while zipping does nothing.
    private func prepareLogReport() async {
        defer { isPreparingLogReport = false }
        
        let indicatorID = "\(Self.self)-LogReport"
        userIndicatorController.submitIndicator(UserIndicator(id: indicatorID,
                                                              type: .modal(progress: .indeterminate, interactiveDismissDisabled: true, allowsInteraction: false),
                                                              title: L10n.commonLoading,
                                                              persistent: true))
        defer { userIndicatorController.retractIndicatorWithId(indicatorID) }
        
        let archiveURL: URL
        do {
            archiveURL = try await logReporter.makeArchive()
        } catch {
            MXLog.error("Failed to zip the logs for a report: \(error)")
            showFailureIndicator()
            return
        }
        
        let delivery: SpiralLogReport.Delivery
        if logReporter.canSendMail() {
            // Read before the composer opens: a mail that says the logs are attached must carry them.
            do {
                delivery = try await .mail(recipient: userSettings.app.sourceRequestAddress, attachment: logReporter.readArchive(archiveURL))
            } catch {
                MXLog.error("Failed to read the log archive for a report: \(error)")
                SpiralLogArchive.remove(archiveURL)
                showFailureIndicator()
                return
            }
        } else {
            delivery = .share
        }
        
        openLogArchive = archiveURL
        state.bindings.logReport = SpiralLogReport(archiveURL: archiveURL, delivery: delivery)
    }
    
    // MARK: - Indicators
    
    private static var savingIndicatorID: String {
        "\(Self.self)-Saving"
    }
    
    private static var failureIndicatorID: String {
        "\(Self.self)-Failure"
    }
    
    private func showSavingIndicator() {
        userIndicatorController.submitIndicator(UserIndicator(id: Self.savingIndicatorID,
                                                              type: .toast(progress: .indeterminate),
                                                              title: L10n.commonSaving,
                                                              persistent: true))
    }
    
    private func hideSavingIndicator() {
        userIndicatorController.retractIndicatorWithId(Self.savingIndicatorID)
    }
    
    private func showFailureIndicator() {
        userIndicatorController.submitIndicator(UserIndicator(id: Self.failureIndicatorID,
                                                              type: .toast,
                                                              title: L10n.commonFailed,
                                                              icon: \.close))
    }
}
