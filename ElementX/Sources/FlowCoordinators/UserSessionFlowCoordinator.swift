//
// Copyright 2025 Element Creations Ltd.
// Copyright 2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Compound
import SwiftState
import SwiftUI

enum UserSessionFlowCoordinatorAction {
    case addAccount
    case switchAccount(userID: String)
    
    case logout
    case clearCache
    /// Logout without any confirmation. The account was deactivated.
    case accountDeactivated
    /// Logout and disable App Lock without any confirmation. The user forgot their PIN.
    case forceLogout
}

class UserSessionFlowCoordinator: FlowCoordinatorProtocol {
    // AGENT-PLATFORM: added `.agents` case so the tab bar carries a
    // destination for the agent-platform feature.
    // AGENT-PLATFORM: feed (Brief 0082): `.feed`, second after Chats (D-P9).
    enum HomeTab: Hashable { case chats, feed, spaces, agents, settings } // AGENT-PLATFORM (Brief 0083, question 343): settings, no search tab
    
    private let navigationRootCoordinator: NavigationRootCoordinator
    private let navigationTabCoordinator: NavigationTabCoordinator<HomeTab>
    private let appLockService: AppLockServiceProtocol
    private let flowParameters: CommonFlowParameters
    // periphery:ignore - retaining purpose
    private let presenceService: PresenceService
    
    // AGENT-PLATFORM (Brief 0073): the inviter, and what to do once the welcome is really on screen (1.0.3: the
    // platform records it then, not when it is queued — a queue lost with the app must leave it owed).
    private var pendingInviteWelcome: (inviterUserID: String, onShown: () -> Void)?
    /// AGENT-PLATFORM (1.0.4 defect 5): the agents whose «Message» is on its way; a second tap is ignored, so it can't
    /// make a second DM. `stop()` cancels them, so none opens or tells anything on an ended session.
    private var agentDMsOpening: [String: Task<Void, Never>] = [:]
    /// AGENT-PLATFORM (1.0.4 defect 5): how long «Message» waits for the spaces to say whose an agent is; a test sets it.
    var agentOwnershipWait = OwnAgentDM.ownershipWait
    /// AGENT-PLATFORM (review round 2): how long «Message» may take in all; a test sets it.
    var agentDMDeadline = OwnAgentDM.messageDeadline
    /// AGENT-PLATFORM (1.0.4 defect 5): the loading indicator while «Message» waits for whose an agent is.
    static let agentDMLoadingIndicatorID = "\(UserSessionFlowCoordinator.self)-AgentDMLoading"
    
    private var userSession: UserSessionProtocol {
        flowParameters.userSession
    }
    
    private let onboardingFlowCoordinator: OnboardingFlowCoordinator
    /// AGENT-PLATFORM (1.0.3): how long the sign-in's logo may wait for onboarding's cover, from the session's start.
    var signInCoverTimeout: TimeInterval = 3
    private let onboardingStackCoordinator: NavigationStackCoordinator
    private let chatsTabFlowCoordinator: ChatsTabFlowCoordinator
    private let chatsTabDetails: NavigationTabCoordinator<HomeTab>.TabDetails
    // AGENT-PLATFORM (decision 301): `nil` while `spacesEnabled` is off.
    private let spacesTabFlowCoordinator: SpacesTabFlowCoordinator?
    // AGENT-PLATFORM: Agents tab flow + tab metadata (S150).
    private let agentsTabFlowCoordinator: AgentSpacesTabFlowCoordinator
    private let agentsTabDetails: NavigationTabCoordinator<HomeTab>.TabDetails
    // AGENT-PLATFORM: feed (Brief 0082)
    private let feedTabFlowCoordinator: FeedTabFlowCoordinator
    private let feedTabDetails: NavigationTabCoordinator<HomeTab>.TabDetails
    
    let searchScreenCoordinator: SearchScreenCoordinator? // AGENT-PLATFORM (Brief 0083): readable, so a test can open a result.
    
    // AGENT-PLATFORM (Brief 0083, question 343): Settings is the person's tab, not a sheet.
    private let settingsFlowCoordinator: SettingsFlowCoordinator
    private let settingsStackCoordinator: NavigationStackCoordinator
    private let settingsTabDetails: NavigationTabCoordinator<HomeTab>.TabDetails
    private var settingsTabAvatar: SpiralTabAvatarLoader? // AGENT-PLATFORM
    private var accountSwitcherCancellable: AnyCancellable? // AGENT-PLATFORM (1.0.4, multi-account iOS-5): the accounts sheet's actions
    private var secureBackupLogoutFlowCoordinator: SecureBackupLogoutFlowCoordinator?
    
    enum State: StateType {
        /// The state machine hasn't started.
        case initial
        /// The root screen for this flow.
        case tabBar
    }
    
    enum Event: EventType {
        /// The flow is being started.
        case start
    }
    
    private let stateMachine: StateMachine<State, Event>
    private var cancellables: Set<AnyCancellable> = []
    // AGENT-PLATFORM (1.0.4, dev walk 2026-12-13): the one subscription to incoming verification requests. The
    // security state publishes dozens of times while a session starts, and every value used to add another
    // subscriber: seven of them each presented a verification screen for one request, and six failed to
    // acknowledge it. Upstream moved this to the root flow coordinator (4b32efde7f); this guard holds until that sync.
    private var sessionVerificationRequestsCancellable: AnyCancellable?
    
    let actionsSubject: PassthroughSubject<UserSessionFlowCoordinatorAction, Never> = .init() // AGENT-PLATFORM (1.0.4): internal, tests send as the flow.
    var actionsPublisher: AnyPublisher<UserSessionFlowCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(isNewLogin: Bool,
         navigationRootCoordinator: NavigationRootCoordinator,
         appLockService: AppLockServiceProtocol,
         flowParameters: CommonFlowParameters) {
        self.navigationRootCoordinator = navigationRootCoordinator
        self.appLockService = appLockService
        self.flowParameters = flowParameters
        presenceService = PresenceService(presenceLane: flowParameters.userSession.presenceLane, // AGENT-PLATFORM (1.0.4)
                                          userSettings: flowParameters.userSession.userSettings)
        // AGENT-PLATFORM (1.0.4): paused by a switch; resumed before any screen of this flow observes, as one ignores
        // what is observed while paused.
        flowParameters.userSession.presenceObserverService?.resume()
        
        navigationTabCoordinator = NavigationTabCoordinator()
        navigationRootCoordinator.setRootCoordinator(navigationTabCoordinator)
        
        // AGENT-PLATFORM (Brief 0083, question 343): search is Chats' field now, so its coordinator comes first.
        if flowParameters.userSession.userSettings.app.globalSearchEnabled {
            let searchCoordinator = SearchScreenCoordinator(parameters: .init(roomSummaryProvider: flowParameters.userSession.clientProxy.alternateRoomSummaryProvider,
                                                                              userSession: flowParameters.userSession,
                                                                              userIndicatorController: flowParameters.userIndicatorController))
            searchCoordinator.start()
            searchScreenCoordinator = searchCoordinator
        } else {
            searchScreenCoordinator = nil
        }
        
        let chatsSplitCoordinator = NavigationSplitCoordinator(placeholderCoordinator: PlaceholderScreenCoordinator(hideBrandChrome: flowParameters.userSession.userSettings.app.hideBrandChrome))
        chatsTabFlowCoordinator = ChatsTabFlowCoordinator(navigationSplitCoordinator: chatsSplitCoordinator,
                                                          searchContext: searchScreenCoordinator?.context, // AGENT-PLATFORM (Brief 0083, question 343)
                                                          flowParameters: flowParameters)
        chatsTabDetails = .init(tag: HomeTab.chats,
                                title: L10n.screenHomeTabChats,
                                symbol: SpiralTabSymbol.chats, // AGENT-PLATFORM (decision 386): Crest
                                accessibilityIdentifier: A11yIdentifiers.homeTabs.chats)
        
        chatsTabDetails.navigationSplitCoordinator = chatsSplitCoordinator
        
        // AGENT-PLATFORM: feed (Brief 0082)
        let feedSplitCoordinator = NavigationSplitCoordinator(placeholderCoordinator: PlaceholderScreenCoordinator(hideBrandChrome: flowParameters.userSession.userSettings.app.hideBrandChrome))
        feedTabFlowCoordinator = FeedTabFlowCoordinator(navigationSplitCoordinator: feedSplitCoordinator,
                                                        flowParameters: flowParameters)
        feedTabDetails = .init(tag: HomeTab.feed,
                               title: UntranslatedL10n.screenHomeTabFeed,
                               symbol: SpiralTabSymbol.feed, // AGENT-PLATFORM (decision 386): Crest
                               accessibilityIdentifier: A11yIdentifiers.feedScreen.tab)
        feedTabDetails.navigationSplitCoordinator = feedSplitCoordinator
        
        // AGENT-PLATFORM (decision 301): without the flag there is no Spaces tab; spaces open in Chats.
        let spacesTab: NavigationTabCoordinator<HomeTab>.Tab?
        if flowParameters.userSession.userSettings.app.spacesEnabled {
            let spacesSplitCoordinator = NavigationSplitCoordinator(placeholderCoordinator: PlaceholderScreenCoordinator(hideBrandChrome: flowParameters.userSession.userSettings.app.hideBrandChrome))
            spacesTabFlowCoordinator = SpacesTabFlowCoordinator(navigationSplitCoordinator: spacesSplitCoordinator,
                                                                flowParameters: flowParameters)
            let spacesTabDetails = NavigationTabCoordinator<HomeTab>.TabDetails(tag: HomeTab.spaces,
                                                                                title: L10n.screenHomeTabSpaces,
                                                                                icon: \.space,
                                                                                selectedIcon: \.spaceSolid,
                                                                                accessibilityIdentifier: A11yIdentifiers.homeTabs.spaces)
            
            spacesTabDetails.navigationSplitCoordinator = spacesSplitCoordinator
            spacesTab = .init(coordinator: spacesSplitCoordinator, details: spacesTabDetails)
        } else {
            spacesTabFlowCoordinator = nil
            spacesTab = nil
        }
        
        // AGENT-PLATFORM: Agents tab — Brief 0037 rebuild on the
        // Spaces model (Organization = space → Agent = child →
        // Room = deeper). Owns the agent-spaces directory and will
        // host the approvals inbox bell in its nav bar.
        let agentsSplitCoordinator = NavigationSplitCoordinator(placeholderCoordinator: PlaceholderScreenCoordinator(hideBrandChrome: flowParameters.userSession.userSettings.app.hideBrandChrome))
        agentsTabFlowCoordinator = AgentSpacesTabFlowCoordinator(navigationSplitCoordinator: agentsSplitCoordinator,
                                                                 flowParameters: flowParameters)
        agentsTabDetails = .init(tag: HomeTab.agents, title: UntranslatedL10n.screenHomeTabAgents, symbol: SpiralTabSymbol.agents,
                                 accessibilityIdentifier: A11yIdentifiers.homeTabs.agents)
        agentsTabDetails.navigationSplitCoordinator = agentsSplitCoordinator
        
        onboardingStackCoordinator = NavigationStackCoordinator()
        onboardingFlowCoordinator = OnboardingFlowCoordinator(isNewLogin: isNewLogin,
                                                              appLockService: appLockService,
                                                              navigationStackCoordinator: onboardingStackCoordinator,
                                                              flowParameters: flowParameters)
        
        // AGENT-PLATFORM (Brief 0083, question 343): the person's tab, with Settings as its root.
        settingsStackCoordinator = NavigationStackCoordinator()
        settingsFlowCoordinator = SettingsFlowCoordinator(appLockService: appLockService,
                                                          isInSecondaryWindow: false,
                                                          navigationStackCoordinator: settingsStackCoordinator,
                                                          flowParameters: flowParameters)
        settingsTabDetails = .init(tag: HomeTab.settings, title: L10n.commonSettings, icon: \.userProfile, selectedIcon: \.userProfileSolid,
                                   accessibilityIdentifier: A11yIdentifiers.homeScreen.userAvatar)
        
        // AGENT-PLATFORM (decision 301): optional entries, for the Spaces tab.
        let tabEntries: [NavigationTabCoordinator<HomeTab>.Tab?] = [
            .init(coordinator: chatsSplitCoordinator, details: chatsTabDetails),
            .init(coordinator: feedSplitCoordinator, details: feedTabDetails), // AGENT-PLATFORM: feed (Brief 0082)
            spacesTab, // AGENT-PLATFORM (decision 301)
            // AGENT-PLATFORM: third tab for the agents feature.
            .init(coordinator: agentsSplitCoordinator, details: agentsTabDetails),
            .init(coordinator: settingsStackCoordinator, details: settingsTabDetails) // AGENT-PLATFORM (Brief 0083, question 343)
        ]
        
        navigationTabCoordinator.setTabs(tabEntries.compactMap(\.self))
        
        stateMachine = flowParameters.stateMachineFactory.makeUserSessionFlowStateMachine(state: .initial)
        configureStateMachine()
        
        setupObservers()
        
        // AGENT-PLATFORM (1.0.4, defect #30's remainder): a chat in a tab that isn't selected, or under the call screen,
        // isn't in front of the person. Each split hears it from its tab, and a room's flow from the split of its stack.
        for tab in tabEntries.compactMap(\.self) {
            guard let split = tab.coordinator as? NavigationSplitCoordinator else { continue }
            let tag = tab.details.tag
            split.isShowing = { [weak tabs = navigationTabCoordinator] in tabs?.isShowingTab(tag) ?? false }
        }
    }
    
    func start(animated: Bool) {
        // AGENT-PLATFORM (Brief 0067): no per-account native call stack to enable, Spiral's call is CallKitService's (ADR-0079).
        stateMachine.tryEvent(.start)
    }
    
    func stop() {
        stop(keepingCallInRoomID: nil)
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): `roomID` is the call answered for the account the app switches to,
    /// still live, which that account's flow joins: this flow's stop doesn't end it. This flow's own screens still go.
    func stop(keepingCallInRoomID roomID: String?) {
        isStopped = true // AGENT-PLATFORM (1.0.4, multi-account iOS-3)
        // AGENT-PLATFORM (1.0.4): a stopped flow presents no verification request; its account's next flow does.
        sessionVerificationRequestsCancellable = nil
        // AGENT-PLATFORM (1.0.4): its «Sign out?» would stay over the account shown next, a button that does nothing.
        if let ownRootAlertID, navigationRootCoordinator.alertInfo?.id == ownRootAlertID {
            navigationRootCoordinator.alertInfo = nil
        }
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): its in-app ring goes with it; the ring rings on in CallKit's terms
        // and is shown again only by a flow it rings in.
        if let inAppIncomingRoomID {
            dismissInAppIncomingScreen(roomID: inAppIncomingRoomID, showsWaitingWelcome: false)
        }
        // Audit W6-6-1: a live call must be torn down BEFORE this flow is
        // deallocated. The overlay's teardown lives in the navigation
        // module's `didSet`, which never fires on deallocation — signing
        // out with a minimized call left the session running with no
        // screen, no Matrix leave, a ghost CallKit call, and a process-
        // wide audio-ownership hold that silenced every later call until
        // relaunch.
        if navigationTabCoordinator.overlayCoordinator != nil {
            MXLog.warning("Stopping the user session with a live call overlay; tearing the call down first")
            navigationTabCoordinator.setOverlayCoordinator(nil)
        }
        if let roomID, flowParameters.callKitService.ongoingCallRoomIDPublisher.value == roomID {
            MXLog.info("Stopping the user session for the account of the call answered in \(roomID); keeping that call")
            // This account's own accepted in-app ring goes, as the unscoped teardown would have given it up.
            flowParameters.callKitService.declineAcceptedInAppRing(ofAccount: userSession.clientProxy.userID)
        } else {
            flowParameters.callKitService.tearDownCallSession(forRoomID: nil)
        }
        // AGENT-PLATFORM: platform sync (decisions 154, 289): the session's sync
        // stream must not reconnect with the ended session's token.
        flowParameters.userSession.platformSync?.stop()
        // AGENT-PLATFORM (1.0.3): nor may presence: an ended session's screens can
        // outlive it, and its poll kept refreshing the dead token on every foreground.
        // 1.0.4: paused, the session lives on when another account is shown; its
        // logout stops the poll for good (`UserSessionManager.logout`).
        flowParameters.userSession.presenceObserverService?.pause()
        presenceService.stop() // AGENT-PLATFORM (1.0.3): the own presence PUTs too.
        // AGENT-PLATFORM (1.0.4 defect 5): a «Message» on its way makes no room and shows nothing on the ended session.
        agentDMsOpening.values.forEach { $0.cancel() }
        agentDMsOpening.removeAll()
        removeSignInCover() // AGENT-PLATFORM (1.0.3): no sign-in's logo outlives its session.
        // AGENT-PLATFORM (1.0.4, lane BU round 4): a sign-in flow's words still to come are never said over what follows.
        // Round 5: the Mac's Settings window too, stopped here rather than left to its deinit.
        settingsFlowCoordinator.stop()
        detachedSettingsFlowCoordinator?.stop()
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account): stops the flow of an account that stays signed in while another account,
    /// or a sign-in, is shown: as `stop()`, and its own presence reports away instead of staying online.
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): `roomID` is a call kept for the account switched to, as in `stop`.
    func stopShowingAccount(keepingCallInRoomID roomID: String? = nil) {
        presenceService.stopReportingAway()
        stop(keepingCallInRoomID: roomID)
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): the rooms of the call screens being looked up before they show
    /// (lane BH: by room, so a tap waiting for its members can tell another room's answer from its own).
    private var callScreensOpening: [String] = []
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): a screen still being looked up when the flow stopped never shows:
    /// as an outgoing call it would end the call another account's flow now has.
    private var isStopped = false
    /// AGENT-PLATFORM (1.0.4): the ID of this flow's own alert on the shared root (the sign-out prompt), which its stop
    /// takes away; another flow's is left alone.
    private var ownRootAlertID: UUID?
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): a call screen is shown, parked or on its way, which a switch of
    /// account would end, though CallKit may not have the call yet.
    var hasCallScreen: Bool {
        navigationTabCoordinator.overlayCoordinator is NativeCallScreenCoordinator || heldCallCoordinator != nil || !callScreensOpening.isEmpty
    }
    
    func handleAppRoute(_ appRoute: AppRoute, animated: Bool) {
        MXLog.info("Handling app route: \(appRoute)")
        
        switch appRoute {
        case .authentication, .oAuthCallback, .inviteLink: // AGENT-PLATFORM: .inviteLink (Brief 0073), no .accountProvisioningLink (Brief 0083 L1b)
            break // We always ignore these flows when logged in.
        case .settings, .chatBackupSettings, .aiConsentSettings: // AGENT-PLATFORM: .aiConsentSettings (decision 150)
            if isiOSAppOnMac, flowParameters.windowManager.secondaryWindowsEnabled {
                startDetachedSettingsFlow()
            } else {
                // AGENT-PLATFORM (Brief 0083, question 343): the route opens the person's tab, at the screen it names.
                settingsStackCoordinator.popToRoot(animated: false)
                if appRoute != .settings {
                    settingsFlowCoordinator.handleAppRoute(appRoute, animated: animated)
                }
                navigationTabCoordinator.selectedTab = .settings
            }
        case .call(let roomID, let isVoiceCall):
            Task { await presentCallScreen(roomID: roomID, isVoiceCall: isVoiceCall) }
        // AGENT-PLATFORM: route approval-detail + verification-detail
        // deep links into the Agents tab. Listed before the chats
        // catch-all so the explicit cases win.
        case .approvalDetail, .verificationDetail, .publicProfile:
            closeSettingsSheet(animated: animated) // AGENT-PLATFORM (DEBT B10)
            agentsTabFlowCoordinator.handleAppRoute(appRoute, animated: animated)
            if navigationTabCoordinator.selectedTab != .agents {
                navigationTabCoordinator.selectedTab = .agents
            }
        case .feedPost, .feedNotices: // AGENT-PLATFORM: feed (Brief 0082)
            closeSettingsSheet(animated: animated) // AGENT-PLATFORM (DEBT B10)
            feedTabFlowCoordinator.handleAppRoute(appRoute, animated: animated)
            if navigationTabCoordinator.selectedTab != .feed {
                navigationTabCoordinator.selectedTab = .feed
            }
        // AGENT-PLATFORM (Brief 0060): `.userProfile` lands on Element's
        // canonical UserProfileScreen — avatar, display name, MXID and a
        // way to message the person.
        //
        // It used to be promoted to our `.publicProfile` screen whenever
        // the MXID was on a homeserver we provision (v1.7.x chore P4,
        // aimed at memory-recall mentions, where browsing the contact's
        // public agents was the point). That test became universally
        // true once spiral.md became the only homeserver (ADR-0060), so
        // EVERY profile link started landing on a screen that reads
        // "no public agents" for anyone who has none. A shared profile
        // link must show the person. `.publicProfile` stays reachable
        // from the agent surfaces, where public agents are the subject.
        case .userProfile, .roomList, .room, .roomAlias, .childRoom, .childRoomAlias,
             .roomDetails, .roomMemberDetails,
             .event, .eventOnRoomAlias, .childEvent, .childEventOnRoomAlias,
             .share, .transferOwnership, .thread,
             .catalogTemplate: // AGENT-PLATFORM (decision 111): the chat picker is the chats tab's.
            closeSettingsSheet(animated: animated) // AGENT-PLATFORM (DEBT B10)
            chatsTabFlowCoordinator.handleAppRoute(appRoute, animated: animated)
            if navigationTabCoordinator.selectedTab != .chats {
                navigationTabCoordinator.selectedTab = .chats
            }
        case .search:
            // AGENT-PLATFORM (Brief 0083, question 343): search is Chats' field when it's available (flag enabled), otherwise ignore.
            if let searchScreenCoordinator {
                closeSettingsSheet(animated: false) // AGENT-PLATFORM (DEBT B10)
                // AGENT-PLATFORM (Brief 0083): in compact width an open room covers Chats, and the field with it.
                if flowParameters.windowManager.mainWindow.traitCollection.horizontalSizeClass == .compact {
                    clearRoute(animated: false)
                }
                navigationTabCoordinator.selectedTab = .chats
                searchScreenCoordinator.presentSearch()
            }
        }
    }

    func clearRoute(animated: Bool) {
        chatsTabFlowCoordinator.clearRoute(animated: animated)
    }
    
    /// AGENT-PLATFORM (DEBT B10): Settings is a tab now, so a route to another tab closes the sheet over Settings
    /// (Link new device, say) as upstream closed the Settings sheet itself. A sheet a call leaves up stays.
    private func closeSettingsSheet(animated: Bool) {
        guard let sheet = settingsStackCoordinator.sheetCoordinator,
              !NavigationTabCoordinator<HomeTab>.modalRefusesToBeClosedByACall(sheet) else {
            return
        }
        settingsStackCoordinator.setSheetCoordinator(nil, animated: animated)
    }
    
    // MARK: - Invite welcome (AGENT-PLATFORM, Brief 0073)
    
    /// After an invited registration: who invited you, and a way to write to
    /// them. Waits until onboarding has settled (G05: the consent read could
    /// start onboarding after the welcome showed, and its cover replaced it).
    func presentInviteWelcome(inviterUserID: String, onShown: @escaping () -> Void = { }) {
        pendingInviteWelcome = (inviterUserID, onShown)
        showPendingInviteWelcomeIfOnboardingSettled()
    }
    
    /// `replacingCover`: only onboarding's own dismissal hands its cover over; any other cover stays.
    private func showPendingInviteWelcomeIfOnboardingSettled(replacingCover: Bool = false) {
        guard replacingCover || navigationTabCoordinator.fullScreenCoverCoordinator == nil,
              onboardingFlowCoordinator.isSettled,
              let pending = pendingInviteWelcome.take() else {
            return
        }
        showInviteWelcome(inviterUserID: pending.inviterUserID)
        pending.onShown()
    }
    
    private func showInviteWelcome(inviterUserID: String) {
        let coordinator = InviteWelcomeScreenCoordinator(parameters: .init(inviterUserID: inviterUserID,
                                                                           clientProxy: userSession.clientProxy,
                                                                           mediaProvider: userSession.mediaProvider))
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                navigationTabCoordinator.setFullScreenCoverCoordinator(nil)
                switch action {
                case .openDirectChat(let roomID):
                    handleAppRoute(.room(roomID: roomID, via: []), animated: true)
                case .dismiss:
                    break
                }
            }
            .store(in: &cancellables)
        coordinator.start()
        navigationTabCoordinator.setFullScreenCoverCoordinator(coordinator)
    }
    
    func isDisplayingRoomScreen(withRoomID roomID: String) -> Bool {
        guard navigationTabCoordinator.selectedTab == .chats else { return false }
        return chatsTabFlowCoordinator.isDisplayingRoomScreen(withRoomID: roomID)
    }
    
    // MARK: - Private
    
    private func configureStateMachine() {
        stateMachine.addRoutes(event: .start, transitions: [.initial => .tabBar]) { [weak self] _ in
            guard let self else { return }
            
            chatsTabFlowCoordinator.start()
            settingsFlowCoordinator.handleAppRoute(.settings, animated: false) // AGENT-PLATFORM (Brief 0083, question 343)
            spacesTabFlowCoordinator?.start() // AGENT-PLATFORM (decision 301)
            agentsTabFlowCoordinator.start() // AGENT-PLATFORM: bring up Agents tab.
            feedTabFlowCoordinator.start() // AGENT-PLATFORM: feed (Brief 0082)
            // AGENT-PLATFORM: platform sync (decision 289): the session's one stream, for every tab.
            // 1.0.4: back on a switch, it resumes from its position, and its `ready` re-reads what went stale.
            flowParameters.userSession.platformSync?.start()
            attemptStartingOnboarding()
            // AGENT-PLATFORM (1.0.3): nothing to wait for; else a cover that never appears (one doesn't show over a
            // sheet a route opened meanwhile) must not leave the logo over the app.
            if navigationTabCoordinator.fullScreenCoverCoordinator !== onboardingStackCoordinator {
                removeSignInCover()
            } else {
                removeSignInCover(after: signInCoverTimeout)
            }
            // AGENT-PLATFORM (Brief 0078 phase 2): ask about third-party AI once the server says so.
            Task { [weak self] in
                await self?.onboardingFlowCoordinator.refreshAIConsent()
                self?.attemptStartingOnboarding()
                self?.showPendingInviteWelcomeIfOnboardingSettled()
            }
        }
        
        stateMachine.addErrorHandler { context in
            fatalError("Unexpected transition: \(context)")
        }
    }
    
    // AGENT-PLATFORM: the Agents tab and call observers keep this past upstream's cap.
    // swiftlint:disable:next function_body_length
    private func setupObservers() {
        chatsTabFlowCoordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .switchToChatsTab:
                    navigationTabCoordinator.selectedTab = .chats
                case .showChatBackupSettings:
                    handleAppRoute(.chatBackupSettings, animated: true)
                case .sessionVerification(let flow):
                    presentSessionVerificationScreen(flow: flow)
                case .showCallScreen(let roomProxy, let isVoiceCall):
                    presentCallScreenOnceMembersLoad(roomProxy: roomProxy, voiceOnly: isVoiceCall) // AGENT-PLATFORM (1.0.4, lane BA)
                case .showAIConsentSettings: // AGENT-PLATFORM (decision 150)
                    handleAppRoute(.aiConsentSettings, animated: true)
                case .showAgentsTab: // AGENT-PLATFORM (question 412)
                    showAgentsTab()
                case .hideCallScreenOverlay:
                    hideCallScreenOverlay()
                case .logout:
                    Task { await self.runLogoutFlow() }
                }
            }
            .store(in: &cancellables)
        
        spacesTabFlowCoordinator?.actionsPublisher // AGENT-PLATFORM (decision 301)
            .sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .presentCallScreen(let roomProxy, let isVoiceCall):
                    presentCallScreenOnceMembersLoad(roomProxy: roomProxy, voiceOnly: isVoiceCall) // AGENT-PLATFORM (1.0.4, lane BA)
                case .presentAIConsentSettings: // AGENT-PLATFORM (decision 150)
                    handleAppRoute(.aiConsentSettings, animated: true)
                case .presentAgentsTab: // AGENT-PLATFORM (question 412)
                    showAgentsTab()
                case .verifyUser(let userID):
                    presentSessionVerificationScreen(flow: .userInitiator(userID: userID))
                case .showSettings:
                    handleAppRoute(.settings, animated: true) // AGENT-PLATFORM (Brief 0083, question 343)
                }
            }
            .store(in: &cancellables)
        
        // AGENT-PLATFORM: relay actions from the Agents tab (Brief
        // 0037 rebuild). Keeping the subscription in place means the
        // action enum can grow without touching wiring code each time.
        agentsTabFlowCoordinator.actionsPublisher
            .sink { [weak self] action in
                self?.handleAgentsTabAction(action)
            }
            .store(in: &cancellables)
        
        // AGENT-PLATFORM: feed (Brief 0082)
        feedTabFlowCoordinator.actionsPublisher
            .sink { [weak self] action in
                switch action {
                case .openRoom(let roomID):
                    self?.handleAppRoute(.room(roomID: roomID, via: []), animated: true)
                }
            }
            .store(in: &cancellables)
        // AGENT-PLATFORM: feed (Brief 0082, lane I5): unread activity and notices on the tab.
        feedTabFlowCoordinator.badgeCountPublisher
            .weakAssign(to: \.badgeCount, on: feedTabDetails)
            .store(in: &cancellables)

        // AGENT-PLATFORM: platform sync (decision 289): the Agents tab badge is
        // what waits for the owner, held by the session for as long as it
        // lives, so it moves while the person is in Chats too.
        if let agentsStore = userSession.agentsStore {
            agentsStore.show(.needsAction, by: self)
            agentsStore.observe { [weak self] in
                guard let self else { return false }
                updateAgentsBadge()
                return true
            }
        }
        
        userSession.sessionSecurityStatePublisher
            .map(\.verificationState)
            .filter { $0 != .unknown }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                
                attemptStartingOnboarding()
                showPendingInviteWelcomeIfOnboardingSettled()
                setupSessionVerificationRequestsObserver()
            }
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (operator 2026-12-12): no toast for being offline or syncing, as in Telegram: they covered the
        // bar of whatever screen was up. The screens that name themselves say «Connecting…» instead (a room's header,
        // the chats' title: `ClientProxyProtocol.isConnectingPublisher`).
        userSession.clientProxy.homeserverReachabilityPublisher.removeDuplicates()
            .sink { MXLog.info("Homeserver reachability: \($0)") }
            .store(in: &cancellables)
        
        onboardingFlowCoordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .requestPresentation(let animated):
                    // AGENT-PLATFORM (1.0.4, multi-account iOS-3): an in-app ring in the cover goes first, the screen
                    // and its count as a call in progress; the ring rings on, unseen, to its end.
                    if let inAppIncomingRoomID {
                        dismissInAppIncomingScreen(roomID: inAppIncomingRoomID, showsWaitingWelcome: false)
                    }
                    // AGENT-PLATFORM (1.0.3): the sign-in's logo stays over the tabs until onboarding covers them.
                    let onCoverPresented: () -> Void = { [weak self] in self?.removeSignInCover(after: 0.3) }
                    navigationTabCoordinator.setFullScreenCoverCoordinator(onboardingStackCoordinator, animated: animated,
                                                                           presentationCallback: onCoverPresented)
                case .dismiss:
                    // Another cover (the in-app incoming call) may have taken onboarding's
                    // place: it stays, and the welcome waits for it to go.
                    guard navigationTabCoordinator.fullScreenCoverCoordinator === onboardingStackCoordinator else {
                        // No cover at all (a ring took onboarding's place and has gone): the welcome can show.
                        showPendingInviteWelcomeIfOnboardingSettled()
                        break
                    }
                    // The welcome, when it waited for onboarding, takes the cover's place.
                    if pendingInviteWelcome != nil, onboardingFlowCoordinator.isSettled {
                        showPendingInviteWelcomeIfOnboardingSettled(replacingCover: true)
                    } else {
                        navigationTabCoordinator.setFullScreenCoverCoordinator(nil)
                    }
                case .logoutWithoutConfirmation:
                    actionsSubject.send(.logout)
                }
            }
            .store(in: &cancellables)
        
        flowParameters.callKitService.actions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] action in
                switch action {
                case .endCall:
                    // AGENT-PLATFORM (Brief 0067): the call screen's own view
                    // model ends the call and dismisses; upstream's WebView
                    // dismissal here is gone with the widget (ADR-0079).
                    break
                case .startInAppRinging(let roomID, let callerDisplayName, let callerAvatarData, let isVoiceCall, let rtcNotificationID, let receiverID):
                    // AGENT-PLATFORM (Brief 0063, G15): the CallKit-
                    // unavailable fallback ring.
                    // AGENT-PLATFORM (1.0.4, multi-account iOS-3): only this
                    // account's, as accepting another's would join as this one.
                    // Unanswered, it says «Missed call» for its own account.
                    guard let self, receiverID == nil || receiverID == userSession.clientProxy.userID else {
                        MXLog.info("Not showing the in-app ring in \(roomID), it rings for another account")
                        return
                    }
                    presentInAppIncomingScreen(roomID: roomID,
                                               callerDisplayName: callerDisplayName,
                                               callerAvatarData: callerAvatarData,
                                               isVoiceCall: isVoiceCall,
                                               rtcNotificationID: rtcNotificationID)
                case .stopInAppRinging(let roomID):
                    self?.dismissInAppIncomingScreen(roomID: roomID)
                case .activeCallChanged(let roomID):
                    // Brief 0068 Slice 2 — call waiting: the parked call is
                    // the active one now; its screen comes forward and the
                    // other one waits behind it.
                    self?.bringHeldCallForward(roomID: roomID)
                default:
                    break
                }
            }
            .store(in: &cancellables)
        setupUnreadNotificationsObserver()
        
        searchScreenCoordinator?.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .presentRoom(let roomID, let eventID):
                    if let eventID {
                        handleAppRoute(.event(eventID: eventID, roomID: roomID, via: []), animated: true)
                    } else {
                        handleAppRoute(.room(roomID: roomID, via: []), animated: true)
                    }
                }
            }
            .store(in: &cancellables)
        
        observeSettingsFlow(settingsFlowCoordinator) // AGENT-PLATFORM (Brief 0083, question 343)
        setupSettingsTabAvatar() // AGENT-PLATFORM (Brief 0083, question 343)
        setupAccountsOnTheSettingsTab() // AGENT-PLATFORM (1.0.4, multi-account iOS-5)
    }

    private func handleAgentsTabAction(_ action: AgentSpacesTabFlowCoordinatorAction) {
        switch action {
        case .openDMWithAgent(let matrixUserID):
            // 'Contact agent' hand-off (Brief 0038 I5): open the agent's DM or its invite; see `openDMWithAgent`.
            openDMWithAgent(matrixUserID: matrixUserID)
        case .openRoom(let roomID):
            handleAppRoute(.room(roomID: roomID, via: []), animated: true)
        case .presentCallScreen(let roomProxy, let isVoiceCall):
            presentCallScreenOnceMembersLoad(roomProxy: roomProxy, voiceOnly: isVoiceCall) // AGENT-PLATFORM (1.0.4, lane BA)
        case .presentAIConsentSettings: // AGENT-PLATFORM (decision 150)
            handleAppRoute(.aiConsentSettings, animated: true)
        case .presentAgentsTab: // AGENT-PLATFORM (question 412)
            showAgentsTab()
        case .verifyUser(let userID):
            presentSessionVerificationScreen(flow: .userInitiator(userID: userID))
        }
    }

    /// AGENT-PLATFORM (question 412): the Agents tab at its list, where the person's agent is or is being set up —
    /// what «Create an agent» on a post the agent fills in leads to.
    private func showAgentsTab() {
        agentsTabFlowCoordinator.clearRoute(animated: false)
        navigationTabCoordinator.selectedTab = .agents
    }

    /// AGENT-PLATFORM: what waits for the owner, as the store last read it.
    private func updateAgentsBadge() {
        let count = userSession.agentsStore?.needsAction?.count ?? 0
        if agentsTabDetails.badgeCount != count {
            agentsTabDetails.badgeCount = count
        }
    }
    
    // MARK: - Onboarding
    
    // AGENT-PLATFORM (1.0.3, operator 2026-11-23): the logo the sign-in left over the root (`AuthenticationFlowCoordinator`
    // sets it while the OAuth callback is exchanged) hid the tabs, which showed for a moment before onboarding's cover.
    // The cover can be reported on screen a frame or two before it is drawn, so the logo under it goes a moment later.
    // Each delayed removal takes only the cover it was scheduled for.
    private func removeSignInCover(after delay: TimeInterval? = nil) {
        guard let cover = navigationRootCoordinator.coverCoordinator else { return }
        guard let delay else {
            navigationRootCoordinator.setCoverCoordinator(nil)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, navigationRootCoordinator.coverCoordinator === cover else { return }
            navigationRootCoordinator.setCoverCoordinator(nil)
        }
    }
    
    private func attemptStartingOnboarding() {
        MXLog.info("Attempting to start onboarding")
        
        if onboardingFlowCoordinator.shouldStart {
            clearRoute(animated: false)
            onboardingFlowCoordinator.start()
        }
    }
    
    // MARK: - Settings
    
    /// AGENT-PLATFORM (1.0.4, lane BU round 6): whether Settings opens in its own window; set by tests.
    var isiOSAppOnMac = ProcessInfo.processInfo.isiOSAppOnMac
    
    /// AGENT-PLATFORM (1.0.4, lane BU round 5): the Mac's Settings window's flow, which the window keeps alive; `stop`
    /// stops it with the tab's, so a sign-in flow run from it says nothing over another account or the sign-in.
    private weak var detachedSettingsFlowCoordinator: SettingsFlowCoordinator?
    
    private func observeSettingsFlow(_ coordinator: SettingsFlowCoordinator) {
        coordinator.actions.sink { [weak self] action in
            guard let self else { return }
            
            switch action {
            case .openUserProfile(let userID): // AGENT-PLATFORM (Brief 0073).
                handleAppRoute(.userProfile(userID: userID), animated: true)
            case .addAccount: // AGENT-PLATFORM (1.0.4, multi-account iOS-5): Settings' account list.
                actionsSubject.send(.addAccount)
            case .switchAccount(let userID): // AGENT-PLATFORM (1.0.4, multi-account iOS-5)
                actionsSubject.send(.switchAccount(userID: userID))
            case .clearCache:
                actionsSubject.send(.clearCache)
            case .runLogoutFlow:
                Task { await self.runLogoutFlow() }
            case .accountDeactivated:
                actionsSubject.send(.accountDeactivated)
            case .forceLogout:
                actionsSubject.send(.forceLogout)
            }
        }
        .store(in: &cancellables)
    }
    
    // AGENT-PLATFORM (Brief 0083, question 343): the person's tab draws their avatar: the monogram at once, then the photo.
    private func setupSettingsTabAvatar() {
        let mediaProvider = flowParameters.userSession.mediaProvider
        let settingsTabAvatar = SpiralTabAvatarLoader { url in
            guard let source = try? MediaSourceProxy(url: url, mimeType: "image/jpeg") else { return nil }
            return try? await mediaProvider.loadImageRetryingOnReconnection(source, size: Avatars.Size.user(on: .chats).scaledSize).value
        } onChange: { [weak self] avatar in
            self?.settingsTabDetails.avatar = avatar
        }
        self.settingsTabAvatar = settingsTabAvatar
        flowParameters.userSession.clientProxy.userProfilePublisher
            .receive(on: DispatchQueue.main)
            .sink { profile in
                settingsTabAvatar.update(name: profile.displayName, contentID: profile.id, photoURL: profile.avatarURL)
            }
            .store(in: &cancellables)
    }
    
    // MARK: - AGENT-PLATFORM (1.0.4, multi-account iOS-5): the accounts on the Settings tab
    
    /// A long press on the Settings tab opens the accounts sheet, and the tab counts the other accounts' unread messages,
    /// each as its own Chats tab counts them. Multi-account is the only path (Q9), one account too.
    private func setupAccountsOnTheSettingsTab() {
        let shownUserID = userSession.clientProxy.userID
        settingsTabDetails.badgeAccessibilityDescription = UntranslatedL10n.a11yTabBadgeOtherAccounts
        
        navigationTabCoordinator.tabLongPress = .init(tag: .settings,
                                                      accessibilityActionName: UntranslatedL10n.screenAccountSwitcherTitle) { [weak self] in
            self?.presentAccountSwitcher()
        }
        
        settingsTabDetails.badgeCount = UserSessionDetails.otherAccountsUnreadCount(flowParameters.availableSessionsPublisher.value,
                                                                                    shownUserID: shownUserID)
        flowParameters.availableSessionsPublisher
            .map { UserSessionDetails.otherAccountsUnreadCount($0, shownUserID: shownUserID) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .weakAssign(to: \.badgeCount, on: settingsTabDetails)
            .store(in: &cancellables)
    }
    
    /// The accounts sheet. Picking another account and Add account go up to the root as Settings' list sends them, where
    /// a live call refuses them with its toast; the sheet goes first, so the toast isn't under it.
    private func presentAccountSwitcher() {
        guard navigationTabCoordinator.sheetCoordinator == nil else {
            MXLog.info("Not opening the accounts: another sheet is up.")
            return
        }
        let coordinator = AccountSwitcherScreenCoordinator(parameters: .init(shownProfilePublisher: userSession.clientProxy.userProfilePublisher,
                                                                             availableSessionsPublisher: flowParameters.availableSessionsPublisher))
        accountSwitcherCancellable = coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                navigationTabCoordinator.setSheetCoordinator(nil)
                switch action {
                case .switchAccount(let userID):
                    actionsSubject.send(.switchAccount(userID: userID))
                case .addAccount:
                    actionsSubject.send(.addAccount)
                case .dismiss:
                    break
                }
            }
        navigationTabCoordinator.setSheetCoordinator(coordinator)
    }
    
    // MARK: - Session Verification
    
    private func setupSessionVerificationRequestsObserver() {
        // AGENT-PLATFORM (1.0.4): once only; the controller can be missing on the first values, so the next one retries.
        guard sessionVerificationRequestsCancellable == nil else { return }
        
        sessionVerificationRequestsCancellable = userSession.clientProxy.sessionVerificationController?.actions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] action in
                guard let self, case .receivedVerificationRequest(let details) = action else {
                    return
                }
                
                MXLog.info("Received session verification request")
                
                if details.senderProfile.id == userSession.clientProxy.userID {
                    presentSessionVerificationScreen(flow: .deviceResponder(requestDetails: details))
                } else {
                    presentSessionVerificationScreen(flow: .userResponder(requestDetails: details))
                }
            }
    }
    
    private func presentSessionVerificationScreen(flow: SessionVerificationScreenFlow) {
        guard let sessionVerificationController = userSession.clientProxy.sessionVerificationController else {
            fatalError("The sessionVerificationController should aways be valid at this point")
        }
        
        let navigationStackCoordinator = NavigationStackCoordinator()
        
        let parameters = SessionVerificationScreenCoordinatorParameters(sessionVerificationControllerProxy: sessionVerificationController,
                                                                        flow: flow,
                                                                        userSession: userSession)
        
        let coordinator = SessionVerificationScreenCoordinator(parameters: parameters)
        
        coordinator.actions
            .sink { [weak self] action in
                switch action {
                case .done:
                    self?.navigationTabCoordinator.setSheetCoordinator(nil)
                }
            }
            .store(in: &cancellables)
        
        navigationStackCoordinator.setRootCoordinator(coordinator)
        
        navigationTabCoordinator.setSheetCoordinator(navigationStackCoordinator)
    }
    
    // MARK: - Calls
    
    private func presentCallScreen(roomID: String, isVoiceCall: Bool, isAnsweringInAppRing: Bool = false) async {
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): a screen on its way counts as a call (`hasCallScreen`).
        callScreensOpening.append(roomID)
        defer { finishOpeningCallScreen(roomID: roomID) }
        // AGENT-PLATFORM (Brief 0067, call audit 2026-09-05): an ANSWERED
        // call arrives here with CallKit already holding it as ongoing. The
        // room lookup below suspends, and the user can End from the system
        // UI in that window — `endCall(matching:)` tears the CallKit session
        // down and emits `.endCall`, which nobody handles because no view
        // model exists yet. The lookup then resumed and started a session
        // that knew nothing of the end: a fresh CallKit call, a MatrixRTC
        // join and a published microphone for a call the user had refused.
        // The ongoing-room value is the call's generation: captured before
        // the await, re-checked after it.
        let wasAnsweredCall = flowParameters.callKitService.ongoingCallRoomIDPublisher.value == roomID
        
        let lookup = await userSession.clientProxy.roomForIdentifier(roomID)
        guard !isStopped else {
            MXLog.info("The flow stopped while the room of the call in \(roomID) was being looked up; not presenting it")
            return
        }
        guard case let .joined(roomProxy) = lookup else {
            // Audit W6-6-2: this leg can run AFTER a CXAnswerCallAction was
            // fulfilled — the activation-audio claim is held and CallKit
            // shows a live call. Silently returning left both standing for
            // a call that will never exist; the user stared at a lying
            // system UI until they ended it by hand.
            MXLog.error("Cannot present a call for \(roomID): the room is not joined; tearing the CallKit session down")
            flowParameters.callKitService.tearDownCallSession(forRoomID: roomID)
            // AGENT-PLATFORM (1.0.4): a call placed from here (a Recents redial whose room this account hasn't joined)
            // says why nothing happened instead of failing silently. An answered call already shows CallKit's end.
            if !wasAnsweredCall, !isAnsweringInAppRing {
                flowParameters.userIndicatorController.submitIndicator(UserIndicator(title: UntranslatedL10n.screenCallBackOpenChat))
            }
            return
        }
        
        // AGENT-PLATFORM: the scope reads the members this fresh proxy is
        // still loading; the check below covers an end during the wait too.
        await NativeCallConfiguration.awaitFirstMembers(of: roomProxy)
        guard !isStopped else { return } // AGENT-PLATFORM (1.0.4, multi-account iOS-3)
        
        if wasAnsweredCall, flowParameters.callKitService.ongoingCallRoomIDPublisher.value != roomID {
            MXLog.info("The answered call in \(roomID) was ended while its room was being looked up; not presenting it")
            return
        }
        
        // Follow-up L1: the in-app ring is not CallKit's ongoing call until
        // its screen registers, so the check above never saw it end — its
        // generation is the ring itself.
        if isAnsweringInAppRing, !flowParameters.callKitService.isAcceptedRingLive(forRoomID: roomID) {
            MXLog.info("The accepted ring in \(roomID) ended while its room was being looked up; not presenting it")
            // The call parked for it at the tap comes back — unless the
            // room's call went live another way (a redial answered from
            // CallKit), which that route presents; a teardown by room
            // would end it.
            if flowParameters.callKitService.ongoingCallRoomIDPublisher.value != roomID {
                flowParameters.callKitService.tearDownCallSession(forRoomID: roomID)
            }
            return
        }
        
        presentCallScreen(roomProxy: roomProxy, voiceOnly: isVoiceCall, isAnswer: wasAnsweredCall || isAnsweringInAppRing)
    }
    
    private func setupUnreadNotificationsObserver() {
        userSession.notificationService.badgeCountPublisher
            .removeDuplicates()
            .weakAssign(to: \.badgeCount, on: chatsTabDetails)
            .store(in: &cancellables)
    }
    
    private func presentCallScreen(roomProxy: JoinedRoomProxyProtocol, voiceOnly: Bool, isAnswer: Bool = false) {
        // AGENT-PLATFORM (Brief 0063/0067): every room is a native call
        // (ADR-0079 D3); the room's shape only decides scope and whether a
        // fresh call rings or merely notifies.
        let roomInfo = roomProxy.infoPublisher.value
        let media: NativeCallMedia = voiceOnly ? .audio : .video
        let members = roomProxy.membersPublisher.value
        let configuration = NativeCallConfiguration(media: media, roomInfo: roomInfo, members: members, ownUserID: roomProxy.ownUserID)
        MXLog.info("Routing call in \(roomProxy.id): media \(media), scope \(configuration.scope), notification \(String(describing: configuration.freshCallNotification)), hasRoomCall \(roomInfo.hasRoomCall)")
        // AGENT-PLATFORM: what the scope read, so a `.direct` mis-route can be
        // told apart in the log (no members loaded, no heroes in a named room).
        MXLog.info("""
        Routing topology in \(roomProxy.id): isDM \(roomInfo.isDM), isDirect \(roomInfo.isDirect), \
        active \(roomInfo.activeMembersCount), joined \(roomInfo.joinedMembersCount), invited \(roomInfo.invitedMembersCount), \
        activeService \(roomInfo.activeServiceMembersCount), serviceMembers \(roomInfo.serviceMembers), \
        members \(members.count), heroes \(roomInfo.heroes.count), hasRawName \(roomInfo.rawName != nil)
        """)
        
        presentNativeCallScreen(roomProxy: roomProxy, configuration: configuration, isAnswer: isAnswer)
    }
    
    // AGENT-PLATFORM (Brief 0063)
    private func presentNativeCallScreen(roomProxy: JoinedRoomProxyProtocol, configuration: NativeCallConfiguration, isAnswer: Bool) {
        // Keyed on the OVERLAY's room, not on `ongoingCallRoomID` (audit C6):
        // the published id only appears at `.ringing`/`.connected`, so during
        // the connect window a re-tap (or a double-tapped Accept) used to
        // pass the old guard, replace the overlay, and race the first
        // session's `leave()` against the second's `join()` on the same
        // device membership — the leave could delete the fresh membership.
        if returnedToExistingCallScreen(for: roomProxy.id, isAnswer: isAnswer) {
            return
        }
        // Read after an ended screen came down: its call is ending by then.
        let isOngoingCall = flowParameters.ongoingCallRoomIDPublisher.value == roomProxy.id
        // Brief 0068 Slice 2: the room whose call is parked behind the active
        // one — a tap on it is a swap, through CallKit, not a second join.
        if let held = heldCallCoordinator, held.callRoomID == roomProxy.id {
            MXLog.info("Swapping to the held call in \(roomProxy.id).")
            flowParameters.callKitService.swapCalls()
            return
        }
        
        // Ring only when starting a fresh call: answering our own CallKit ring
        // or joining a call that is already active in the room must not ring
        // the other members again. An answer never rings, even when the room
        // does not show the call (yet, or any more) — follow-up L1.
        let notifyRoom = !isAnswer && !isOngoingCall && !roomProxy.infoPublisher.value.hasRoomCall
        let coordinator = NativeCallScreenCoordinator(parameters: .init(roomProxy: roomProxy,
                                                                        callKitService: flowParameters.callKitService,
                                                                        agentPlatformService: flowParameters.userSession.agentPlatformService,
                                                                        agentsStore: flowParameters.userSession.agentsStore, // AGENT-PLATFORM: S5
                                                                        isRoomEncrypted: roomProxy.infoPublisher.value.isEncrypted,
                                                                        notifyRoom: notifyRoom,
                                                                        isAnswer: isAnswer,
                                                                        configuration: configuration,
                                                                        appMediator: flowParameters.appMediator,
                                                                        mediaProvider: flowParameters.userSession.mediaProvider))
        
        coordinator.actions
            .sink { [weak self, weak coordinator] action in
                guard let self, let coordinator else { return }
                // Brief 0068 Slice 2: two call screens can be alive; only the
                // one on screen may drive the overlay.
                let isOnScreen = navigationTabCoordinator.overlayCoordinator === coordinator
                switch action {
                case .dismiss:
                    if isOnScreen {
                        dismissCallScreenOnScreen(coordinator)
                    } else if heldCallCoordinator === coordinator {
                        // The parked call ended (from the system UI, or a
                        // third call displaced it): its screen was never on
                        // screen to be torn down, so stop it here.
                        heldCallCoordinator = nil
                        coordinator.isParked = false
                        coordinator.stop()
                    }
                case .minimize:
                    // G13 — back to the chat with the call running; the
                    // coordinator (and the call it owns) stays alive and
                    // renders the bar.
                    guard isOnScreen else { return }
                    navigationTabCoordinator.setOverlayPresentationMode(.minimized)
                case .expand:
                    // Covers the bar tap AND the window's restore button —
                    // either way the full screen returns, so the window goes
                    // (a no-op for the restore path, where AVKit is already
                    // stopping it).
                    guard isOnScreen else { return }
                    coordinator.stopPictureInPictureForFullScreenReturn()
                    dismissModalsCoveringTheCallScreen() // AGENT-PLATFORM (1.0.2): the PiP restore can come under a sheet
                    navigationTabCoordinator.setOverlayPresentationMode(.fullScreen)
                case .pictureInPictureStarted:
                    // The picture lives in the floating window now; the
                    // overlay steps aside so the app underneath is usable.
                    guard isOnScreen else { return }
                    navigationTabCoordinator.setOverlayPresentationMode(.minimized)
                // AGENT-PLATFORM (Brief 0083, question 401): the assistant's "…" menu in the call opens its profile
                // with the call on its bar, as the bar's own way back to the chat does.
                case .showProfile(let userID):
                    guard isOnScreen else { return }
                    navigationTabCoordinator.setOverlayPresentationMode(.minimized)
                    handleAppRoute(.userProfile(userID: userID), animated: true)
                }
            }
            .store(in: &cancellables)
        
        // Brief 0068 Slice 2: an answered second call HOLDS the first — the
        // service parks it synchronously with the answer (both the CallKit
        // banner and the in-app ring), so the held slot names the screen on
        // screen right now. It stays alive behind the new one: `isParked`
        // is what keeps the tab coordinator's teardown of the replaced
        // overlay from stopping the call. An outgoing call while one is
        // live still replaces it; CallKit ends the old one once the new
        // call reaches `setupCallSession`.
        if let current = navigationTabCoordinator.overlayCoordinator as? NativeCallScreenCoordinator,
           flowParameters.callKitService.heldCallPublisher.value?.roomID == current.callRoomID {
            MXLog.info("Parking the call screen for \(current.callRoomID) behind \(roomProxy.id).")
            current.isParked = true
            heldCallCoordinator = current
        }
        dismissModalsCoveringTheCallScreen() // AGENT-PLATFORM (1.0.2)
        navigationTabCoordinator.setOverlayCoordinator(coordinator, animated: true)
        
        flowParameters.analytics.track(screen: .RoomCall)
    }
    
    /// AGENT-PLATFORM (1.0.2, DEBT "a call under the sheet"): the call screen is the tab view's overlay, drawn
    /// under every sheet and cover: answered with Settings open, the call ran with its controls hidden until the
    /// sheet was swiped away. As the screen comes up, the viewers over the app and the modals their owners let go
    /// close — the call wins (the operator, 2026-11-14).
    private func dismissModalsCoveringTheCallScreen(animated: Bool = true) {
        NotificationCenter.default.post(name: .callScreenWillCoverTheApp, object: nil)
        navigationTabCoordinator.dismissModalsCoveringTheOverlay(sparing: callSpares, animated: animated)
    }
    
    /// What a call leaves above its screen (review of 93d0663ef). A sheet goes unless it shows a screen its
    /// person can't swipe away either (``HoldsItsModalAboveACall``). A cover can't be swiped away at all, so its owner may not handle losing it:
    /// only the room directory's does. Onboarding and the invite welcome stay (their flows stall or lose the
    /// welcome when torn down), and so does the in-app ring, above an ongoing call on purpose (G15).
    private func callSpares(_ coordinator: any CoordinatorProtocol, as modal: NavigationTabCoordinator<HomeTab>.OverlayCoveringModal) -> Bool {
        switch modal {
        case .sheet:
            NavigationTabCoordinator<HomeTab>.modalRefusesToBeClosedByACall(coordinator)
        case .fullScreenCover:
            !(coordinator is RoomDirectorySearchScreenCoordinator)
        }
    }
    
    /// The call screen on screen goes. The parked call comes forward the
    /// moment the active one goes. Its promotion (and the CallKit resume) is
    /// asked for NOW, scoped to the ending call — the ending screen's own
    /// teardown lands seconds later, after its session has stopped, and until
    /// then the parked screen would sit "On hold" with no control.
    private func dismissCallScreenOnScreen(_ coordinator: NativeCallScreenCoordinator) {
        navigationTabCoordinator.setOverlayCoordinator(nil)
        guard let held = heldCallCoordinator else {
            showPendingInviteWelcomeIfOnboardingSettled() // AGENT-PLATFORM (Brief 0073): it waited for the call
            return
        }
        flowParameters.callKitService.tearDownCallSession(forRoomID: coordinator.callRoomID, callKitID: coordinator.callKitID)
        // Still parked after that, it waits for a newer in-app accept, which
        // gave this screen up: that answer's screen comes next, or the
        // service brings this one back (`.activeCallChanged`).
        guard flowParameters.callKitService.heldCallPublisher.value?.roomID != held.callRoomID else {
            MXLog.info("The parked call in \(held.callRoomID) stays parked for a newer accept.")
            return
        }
        heldCallCoordinator = nil
        presentParkedCallScreen(held)
    }
    
    /// The call screen on screen, for a route to `roomID`: its room's live
    /// one is returned to, and one that shows its call's end comes down
    /// first. Returns whether it returned.
    private func returnedToExistingCallScreen(for roomID: String, isAnswer: Bool) -> Bool {
        guard let existing = navigationTabCoordinator.overlayCoordinator as? NativeCallScreenCoordinator else { return false }
        if existing.callRoomID == roomID {
            return returnedToCallScreen(existing, isAnswer: isAnswer)
        }
        // Another room's call goes the same way. A route to the parked room
        // is a swap, which needs the ended call there to hold.
        if existing.hasCallEnded, heldCallCoordinator?.callRoomID != roomID {
            replaceEndedCallScreen(existing)
        }
        return false
    }

    /// Returns to the room's screen, unless it shows its call's end ("Call
    /// ended", a failure): that one comes down first, its call over, so the
    /// fresh screen that replaces it does not take that call. Returns whether
    /// it returned.
    private func returnedToCallScreen(_ existing: NativeCallScreenCoordinator, isAnswer: Bool) -> Bool {
        guard !existing.hasCallEnded else {
            replaceEndedCallScreen(existing)
            return false
        }
        returnToCallScreen(existing, isAnswer: isAnswer)
        return true
    }

    /// A screen that shows its call's end, about to be replaced. Like its
    /// dismissal, its call goes now, scoped to it: its own teardown lands
    /// later and brought the parked call back over the fresh screen (M1
    /// review; for another room's route, follow-ups 3). Unlike its dismissal,
    /// the parked screen stays parked: the fresh screen's registration
    /// settles it, an answer keeping it behind, an outgoing call replacing it.
    private func replaceEndedCallScreen(_ existing: NativeCallScreenCoordinator) {
        MXLog.info("Replacing the ended call screen for \(existing.callRoomID).")
        navigationTabCoordinator.setOverlayCoordinator(nil)
        flowParameters.callKitService.tearDownReplacedCallSession(forRoomID: existing.callRoomID, callKitID: existing.callKitID)
    }

    private func returnToCallScreen(_ existing: NativeCallScreenCoordinator, isAnswer: Bool) {
        MXLog.info("Returning to existing native call.")
        // An answer landing here is this screen's call now, so its teardown
        // ends it: a call the screen started and never registered has none
        // of its own, and an in-app ring accepted here outlived the screen and
        // was later adopted by a call CallKit never had (N1 review).
        if isAnswer, let callKitID = flowParameters.callKitService.callKitID(forRoomID: existing.callRoomID) {
            existing.bind(toCallKitID: callKitID)
        }
        // The full screen is coming back by a route that is not the PiP
        // window's restore button — the window must come down or the
        // same call shows twice.
        existing.stopPictureInPictureForFullScreenReturn()
        dismissModalsCoveringTheCallScreen() // AGENT-PLATFORM (1.0.2)
        // G9 — the call may be living behind its bar; returning to it
        // restores the full screen.
        navigationTabCoordinator.setOverlayPresentationMode(.fullScreen)
    }
    
    // AGENT-PLATFORM (Brief 0068 Slice 2): the second call's screen, parked.
    private var heldCallCoordinator: NativeCallScreenCoordinator?
    
    /// Put a parked screen back on screen. `start()` is latched inside the
    /// coordinator, so re-presenting does not re-join the call.
    private func presentParkedCallScreen(_ coordinator: NativeCallScreenCoordinator) {
        coordinator.isParked = false
        dismissModalsCoveringTheCallScreen() // AGENT-PLATFORM (1.0.2)
        navigationTabCoordinator.setOverlayCoordinator(coordinator, animated: true)
    }
    
    private func bringHeldCallForward(roomID: String) {
        if let onScreen = navigationTabCoordinator.overlayCoordinator as? NativeCallScreenCoordinator,
           onScreen.callRoomID == roomID {
            return
        }
        guard let held = heldCallCoordinator, held.callRoomID == roomID else {
            MXLog.warning("No parked call screen for \(roomID) to bring forward.")
            return
        }
        if let current = navigationTabCoordinator.overlayCoordinator as? NativeCallScreenCoordinator {
            current.isParked = true
            heldCallCoordinator = current
        } else {
            heldCallCoordinator = nil
        }
        presentParkedCallScreen(held)
    }
    
    // AGENT-PLATFORM (Brief 0063, G15): the in-app incoming screen — the
    // fallback for the rings CallKit cannot present. Same accept/decline
    // semantics; presented as a full-screen cover so it never competes with
    // an ongoing overlay call.
    private var inAppIncomingRoomID: String?
    /// Drives the in-app ring's haptic pulse (audit T4).
    private var inAppRingingHaptic: Task<Void, Never>?

    private func presentInAppIncomingScreen(roomID: String,
                                            callerDisplayName: String,
                                            callerAvatarData: Data?,
                                            isVoiceCall: Bool,
                                            rtcNotificationID: String?) {
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): a stopped flow shows, and so reports, no ring.
        guard !isStopped, inAppIncomingRoomID == nil else { return }
        inAppIncomingRoomID = roomID
        flowParameters.callKitService.inAppRingShown(roomID: roomID) // AGENT-PLATFORM (1.0.4, multi-account iOS-3)
        startInAppRingingHaptic()

        let coordinator = NativeCallIncomingScreenCoordinator(parameters: .init(callerDisplayName: callerDisplayName,
                                                                                callerAvatarData: callerAvatarData,
                                                                                isVoiceCall: isVoiceCall,
                                                                                agentPreflightText: nil))
        // One decision per ring (audit C6). The buttons stay tappable for the
        // dismissal transition's duration, so without the latch a double-tap
        // Accept raced two `presentCallScreen`s, and Accept-then-Decline sent
        // an MSC4310 decline for a call the user had just answered — the
        // caller saw "declined" while the callee was joining.
        var decisionMade = false
        coordinator.actions
            .sink { [weak self] action in
                guard let self else { return }
                guard !decisionMade else {
                    MXLog.info("Ignoring a second decision for the in-app ring: \(action)")
                    return
                }
                decisionMade = true
                // An answer's call screen comes next; the welcome waits for it to end.
                let isAnswer = if case .accept = action { true } else { false }
                dismissInAppIncomingScreen(roomID: roomID, showsWaitingWelcome: !isAnswer)
                switch action {
                case .accept:
                    // Synchronous with the tap — the seconds until
                    // `setupCallSession` must not race the missed-call timer.
                    flowParameters.callKitService.handleInAppRingDecision(roomID: roomID, accepted: true)
                    Task { await self.presentCallScreen(roomID: roomID, isVoiceCall: isVoiceCall, isAnsweringInAppRing: true) }
                case .decline:
                    flowParameters.callKitService.handleInAppRingDecision(roomID: roomID, accepted: false)
                    guard let rtcNotificationID else { return }
                    Task {
                        // MSC4310 — the caller sees an explicit refusal, the
                        // same signal the CallKit decline path sends.
                        guard case let .joined(roomProxy) = await self.userSession.clientProxy.roomForIdentifier(roomID) else { return }
                        _ = await roomProxy.declineCall(notificationID: rtcNotificationID)
                    }
                }
            }
            .store(in: &cancellables)

        // AGENT-PLATFORM (1.0.2, DEBT "a call under the sheet"): a cover can't present over the tab view while
        // a sheet is up there or in a tab, so the ring never showed. What a call may close closes at once,
        // unanimated, so the cover presents in this same pass; a cover already up is replaced below, as before.
        dismissModalsCoveringTheCallScreen(animated: false)
        navigationTabCoordinator.setFullScreenCoverCoordinator(coordinator)
    }

    private func dismissInAppIncomingScreen(roomID: String, showsWaitingWelcome: Bool = true) {
        guard inAppIncomingRoomID == roomID else { return }
        inAppIncomingRoomID = nil
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): the ring counts as a call in progress only while it is shown.
        flowParameters.callKitService.inAppRingHidden(roomID: roomID)
        inAppRingingHaptic?.cancel()
        inAppRingingHaptic = nil
        if navigationTabCoordinator.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator {
            navigationTabCoordinator.setFullScreenCoverCoordinator(nil)
            if showsWaitingWelcome {
                showPendingInviteWelcomeIfOnboardingSettled() // AGENT-PLATFORM (Brief 0073): it waited for the ring
            }
        }
    }

    /// Pulse while the in-app incoming screen is up (audit T4).
    ///
    /// A haptic and NOT a ring tone, deliberately. This screen has exactly
    /// one trigger: CallKit refused to report the call. The most common
    /// reason for that refusal is Do Not Disturb or a Focus mode — and we
    /// cannot tell that case apart from a provider misconfiguration or a
    /// region where CallKit is unavailable. Playing audio into a phone whose
    /// owner has explicitly asked for silence would be worse than the
    /// silence this fixes, and a tone would also need an audio session
    /// nobody has activated here: the tone player's own rule is that a tone
    /// may only start on a session the system has already brought up, and
    /// the CallKit-refused path is precisely the one where it has not.
    ///
    /// A haptic needs no session, respects the ring/silent switch by nature,
    /// and is noticeable in the pocket, which is the actual complaint: this
    /// screen used to appear with no cue of any kind.
    private func startInAppRingingHaptic() {
        inAppRingingHaptic?.cancel()
        inAppRingingHaptic = Task { @MainActor in
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.prepare()
            // Roughly the ETSI ring cadence the tone player uses for
            // ringback: a pulse, then a long gap, so it reads as a call
            // rather than a notification.
            while !Task.isCancelled {
                generator.impactOccurred()
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                generator.impactOccurred()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    // AGENT-PLATFORM (Brief 0063/0067): the call keeps its own PiP session;
    // for an AUDIO call `startPictureInPicture()` is a no-op by design and
    // minimizing to the bar is the whole answer. Upstream's WebView branch
    // (`callScreenPictureInPictureController` / `dismissCallScreenIfNeeded`)
    // is gone with the widget (ADR-0079).
    private func hideCallScreenOverlay() {
        guard let nativeCallCoordinator = navigationTabCoordinator.overlayCoordinator as? NativeCallScreenCoordinator else {
            return
        }
        MXLog.info("Hiding the call overlay behind picture in picture / the call bar.")
        nativeCallCoordinator.startPictureInPicture()
        navigationTabCoordinator.setOverlayPresentationMode(.minimized)
    }
    
    // MARK: - Logout
    
    // AGENT-PLATFORM (decision 187): internal for tests; the confirmations say
    // «Sign out», not upstream's «Remove this device».
    func runLogoutFlow() async {
        let secureBackupController = userSession.clientProxy.secureBackupController
        
        let hasDevicesToVerifyAgainst = await userSession.clientProxy.hasDevicesToVerifyAgainst()
        // AGENT-PLATFORM (1.0.4): a switch during the check stopped this flow. Its prompt would show over the account
        // switched to, on the shared root, and the root would sign that one out.
        guard !isStopped else {
            MXLog.info("Not asking to sign out: the flow stopped while checking for other devices.")
            return
        }
        let alertID = UUID()
        ownRootAlertID = alertID
        guard case let .success(hasOtherVerifiedDevice) = hasDevicesToVerifyAgainst else {
            navigationRootCoordinator.alertInfo = .init(id: alertID)
            return
        }
        
        switch AvailableRecoveryOptions(hasOtherVerifiedDevice: hasOtherVerifiedDevice, recoveryState: secureBackupController.recoveryState.value) {
        case .otherVerifiedDevice:
            navigationRootCoordinator.alertInfo = .init(id: alertID,
                                                        title: UntranslatedL10n.screenSignoutConfirmationDialogTitleSpiral,
                                                        message: UntranslatedL10n.screenSignoutConfirmationDialogContentSpiral,
                                                        primaryButton: .init(title: UntranslatedL10n.screenSignoutConfirmationDialogSubmitSpiral, role: .destructive) { [weak self] in
                                                            self?.actionsSubject.send(.logout)
                                                        })
        case .recoveryKeyOnly:
            guard secureBackupController.keyBackupState.value == .enabled else {
                navigationRootCoordinator.alertInfo = .init(id: alertID,
                                                            title: L10n.screenSignoutKeyBackupDisabledTitle,
                                                            message: L10n.screenSignoutKeyBackupDisabledSubtitle,
                                                            primaryButton: .init(title: UntranslatedL10n.screenSignoutConfirmationDialogSubmitSpiral, role: .destructive) { [weak self] in // AGENT-PLATFORM (decision 187)
                                                                self?.actionsSubject.send(.logout)
                                                            }, secondaryButton: .init(title: L10n.commonSettings, role: .cancel) { [weak self] in
                                                                self?.chatsTabFlowCoordinator.handleAppRoute(.chatBackupSettings, animated: true)
                                                            })
                return
            }
            
            presentSecureBackupLogoutConfirmationScreen(mode: .saveRecoveryKey)
        case .noOptions:
            presentSecureBackupLogoutConfirmationScreen(mode: .noRecovery)
        }
    }
    
    private func presentSecureBackupLogoutConfirmationScreen(mode: SecureBackupLogoutConfirmationScreenViewMode) {
        let sheetNavigationStackCoordinator = NavigationStackCoordinator()
        let coordinator = SecureBackupLogoutFlowCoordinator(parameters: .init(userSession: userSession,
                                                                              userIndicatorController: flowParameters.userIndicatorController,
                                                                              navigationStackCoordinator: sheetNavigationStackCoordinator,
                                                                              mode: mode))
        
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                
                switch action {
                case .cancel:
                    navigationTabCoordinator.setSheetCoordinator(nil)
                case .logout:
                    actionsSubject.send(.logout)
                }
            }
            .store(in: &cancellables)
        
        secureBackupLogoutFlowCoordinator = coordinator
        coordinator.start()
        navigationTabCoordinator.setSheetCoordinator(sheetNavigationStackCoordinator, animated: true) { [weak self] in
            self?.secureBackupLogoutFlowCoordinator = nil
        }
    }
}

// MARK: - «Message» on an agent

// AGENT-PLATFORM (1.0.4 defect 5, owner DM re-invite): kept out of the class body, which is at SwiftLint's length limit.
// AGENT-PLATFORM (1.0.4, lane BU round 6): out of the class body, which is at its length limit.
extension UserSessionFlowCoordinator {
    // AGENT-PLATFORM (Brief 0083, question 343): only the Mac's own window builds a flow on demand; the tab's lives with the session.
    private func startDetachedSettingsFlow() {
        let navigationStackCoordinator = NavigationStackCoordinator()
        let coordinator = SettingsFlowCoordinator(appLockService: appLockService,
                                                  isInSecondaryWindow: true,
                                                  navigationStackCoordinator: navigationStackCoordinator,
                                                  flowParameters: flowParameters)
        observeSettingsFlow(coordinator)
        detachedSettingsFlowCoordinator = coordinator // AGENT-PLATFORM (1.0.4, lane BU round 5)
        coordinator.handleAppRoute(.settings, animated: false)
        flowParameters.windowManager.registerCoordinator(navigationStackCoordinator,
                                                         flowCoordinator: coordinator,
                                                         forWindowType: .settings)
    }
}

extension UserSessionFlowCoordinator {
    /// AGENT-PLATFORM (1.0.4 defect 5, owner DM re-invite): «Message» on an agent opens its DM, joined or still an
    /// invite, and lands in the Chats tab room. Someone else's agent opens the DM on the client, or gets a new one. The
    /// person's own agent never gets one the app makes: the backend keeps one owner DM, so a room the app made would be a
    /// plain DM that gets none of its notices. Its DM opens by the rule its page and its profiles follow
    /// (`OwnAgentDM.roomToOpen`): while a read of its page says the DM can't reach the person, the platform invites them
    /// back (`POST /agents/{id}/owner-dm/invite`, operator 2026-11-30, «Завжди повторно запрошувати») and no other DM
    /// with the agent opens; the room it answers opens as a push notification's invite does, awaited until the sync
    /// delivers it, and the app joins nothing (ADR-0017). While the page says the DM reaches the person and names its
    /// room, that room opens («Завжди власний DM»). Unless the spaces already said it is someone else's, Message
    /// waits for whose the agent is under the loading indicator (as the profiles do, review round 2), so a tap in a
    /// new account's first moments doesn't skip that rule; one still unknown opens only a DM on the client. All of it
    /// within `agentDMDeadline`. A paused agent, the platform's minute between new rooms and a homeserver that refused the
    /// repair each get their own toast; any other failure gets the generic one. A second tap while one is on its way is
    /// ignored and gets the first's task. The wait holds this coordinator weakly and `stop()` cancels it, so after a
    /// sign-out nothing is made or shown.
    @discardableResult
    func openDMWithAgent(matrixUserID: String) -> Task<Void, Never> {
        if let opening = agentDMsOpening[matrixUserID] {
            MXLog.info("«Message» on \(matrixUserID) is already on its way")
            return opening
        }
        let task = Task { [weak self] in
            defer { self?.agentDMsOpening[matrixUserID] = nil }
            await self?.openAgentDM(matrixUserID: matrixUserID)
        }
        agentDMsOpening[matrixUserID] = task
        return task
    }
    
    private func openAgentDM(matrixUserID: String) async {
        guard let store = userSession.agentsStore, let service = userSession.agentPlatformService else {
            MXLog.error("No agents platform to say whose \(matrixUserID) is")
            openAgentDMOnTheClient(matrixUserID: matrixUserID)
            return
        }
        guard store.ownership(matrixUserID: matrixUserID) != .someoneElses else {
            await openSomeoneElsesAgentDM(matrixUserID: matrixUserID)
            return
        }
        showAgentDMLoading()
        defer { flowParameters.userIndicatorController.retractIndicatorWithId(Self.agentDMLoadingIndicatorID) }
        let choice = await OwnAgentDM.choose(for: matrixUserID, store: store, service: service,
                                             clientProxy: userSession.clientProxy,
                                             userIndicatorController: flowParameters.userIndicatorController,
                                             ownershipWait: agentOwnershipWait, deadline: agentDMDeadline)
        guard !Task.isCancelled else { return }
        switch choice {
        case .own(.open(let roomID)):
            handleAppRoute(.room(roomID: roomID, via: []), animated: true)
        case .own(.nothing):
            break
        case .someoneElses:
            await openSomeoneElsesAgentDM(matrixUserID: matrixUserID)
        case .unknown:
            openAgentDMOnTheClient(matrixUserID: matrixUserID)
        case .own(.lookupFailed), nil:
            MXLog.error("Message on the person's own agent \(matrixUserID) found no DM to open in time")
            showAgentDMFailed()
        }
    }
    
    /// Someone else's agent: its DM or invite on the client, else a new DM.
    private func openSomeoneElsesAgentDM(matrixUserID: String) async {
        switch userSession.clientProxy.directRoomOrPendingInviteForUserID(matrixUserID) {
        case .success(.some(let roomID)):
            handleAppRoute(.room(roomID: roomID, via: []), animated: true)
        case .success(.none):
            await createAgentDM(matrixUserID: matrixUserID)
        case .failure(let error):
            MXLog.error("Failed to resolve agent DM: \(error)")
            showAgentDMFailed()
        }
    }
    
    /// An agent whose ownership can't be said: only its DM or invite on the client opens; the app makes none, since it
    /// may be the person's own.
    private func openAgentDMOnTheClient(matrixUserID: String) {
        if case .success(.some(let roomID)) = userSession.clientProxy.directRoomOrPendingInviteForUserID(matrixUserID) {
            handleAppRoute(.room(roomID: roomID, via: []), animated: true)
        } else {
            MXLog.error("No DM or invite with the agent \(matrixUserID), which may be the person's own")
            showAgentDMFailed()
        }
    }
    
    /// Someone else's agent gets a new DM.
    private func createAgentDM(matrixUserID: String) async {
        let created = await userSession.clientProxy.createRoom(.directRoom(userID: matrixUserID))
        guard !Task.isCancelled else { return }
        switch created {
        case .success(let roomID):
            handleAppRoute(.room(roomID: roomID, via: []), animated: true)
        case .failure(let error):
            MXLog.error("Failed to create agent DM: \(error)")
            showAgentDMFailed()
        }
    }
    
    private func showAgentDMLoading() {
        OwnAgentDM.showLoading(id: Self.agentDMLoadingIndicatorID, on: flowParameters.userIndicatorController)
    }
    
    private func showAgentDMFailed() {
        flowParameters.userIndicatorController.submitIndicator(.init(title: UntranslatedL10n.screenFeedAuthorChatFailed))
    }
}

// MARK: - A call placed from a screen

// AGENT-PLATFORM (1.0.4, lane BA): kept out of the class body, which is at SwiftLint's length limit.
extension UserSessionFlowCoordinator {
    /// A call placed from a screen: a room, a tab, a profile. A room whose call reads its members before they load
    /// (`NativeCallConfiguration.waitsForMembers`: a DM, or a group whose ring turns on its hinted agents) waits for
    /// them under a loader, the one wait on this path. An ambiguous DM waits longer (`ambiguousMembersWait`). Another
    /// room's call that comes during the wait (an answer, a route) wins: the tap then presents nothing (lane BH).
    func presentCallScreenOnceMembersLoad(roomProxy: JoinedRoomProxyProtocol, voiceOnly: Bool) {
        guard NativeCallConfiguration.waitsForMembers(of: roomProxy) else {
            presentCallScreen(roomProxy: roomProxy, voiceOnly: voiceOnly)
            return
        }
        let callsAtTap = callsNow
        Task {
            let loaderID = "\(Self.self)-CallMembers-\(roomProxy.id)"
            flowParameters.userIndicatorController.submitIndicator(UserIndicator(id: loaderID,
                                                                                 type: .modal(progress: .indeterminate,
                                                                                              interactiveDismissDisabled: true,
                                                                                              allowsInteraction: false),
                                                                                 title: L10n.commonLoading,
                                                                                 persistent: true),
                                                                   delay: .milliseconds(200))
            await NativeCallConfiguration.awaitFirstMembers(of: roomProxy, ambiguousTimeout: NativeCallConfiguration.ambiguousMembersWait)
            flowParameters.userIndicatorController.retractIndicatorWithId(loaderID)
            guard !isStopped else { return }
            // AGENT-PLATFORM (1.0.4, lane BH): as an outgoing call the tap would replace a call answered in the wait.
            if let otherRoomID = anotherRoomsCall(since: callsAtTap, roomID: roomProxy.id) {
                MXLog.info("A call in \(otherRoomID) came while the call in \(roomProxy.id) waited for its members; not presenting it")
                return
            }
            presentCallScreen(roomProxy: roomProxy, voiceOnly: voiceOnly)
        }
    }
    
    /// The calls there when a tap started waiting for its room's members: CallKit's call, the call on screen (CallKit
    /// gets an outgoing one only once it rings) and the parked one, each by its CallKit call where it has one (lane BZ:
    /// a call there at the tap can end and its room ring again within one wait), else by room.
    private struct CallsAtTap {
        let roomIDs: Set<String>
        let callKitIDs: Set<UUID>
        /// The rooms of the calls that had no CallKit call at the tap: a later one there is told by its room only.
        let roomIDsWithoutCallKitID: Set<String>
        
        init(calls: [(roomID: String, callKitID: UUID?)]) {
            roomIDs = Set(calls.map(\.roomID))
            callKitIDs = Set(calls.compactMap(\.callKitID))
            roomIDsWithoutCallKitID = Set(calls.filter { $0.callKitID == nil }.map(\.roomID))
        }
        
        /// Whether the call of `roomID`, CallKit's `callKitID` if it has one, was there at the tap. A room that had a call
        /// with no CallKit ID at the tap, even beside one with an ID, is told by room.
        func contains(roomID: String, callKitID: UUID?) -> Bool {
            guard let callKitID, !roomIDsWithoutCallKitID.contains(roomID) else { return roomIDs.contains(roomID) }
            return callKitIDs.contains(callKitID)
        }
    }
    
    private var callsNow: CallsAtTap {
        let callKitService = flowParameters.callKitService
        let screen = navigationTabCoordinator.overlayCoordinator as? NativeCallScreenCoordinator
        var calls: [(roomID: String, callKitID: UUID?)] = []
        if let ongoing = callKitService.ongoingCallRoomIDPublisher.value {
            calls.append((ongoing, callKitService.callKitID(forRoomID: ongoing)))
        }
        for coordinator in [screen, heldCallCoordinator].compactMap(\.self) {
            calls.append((coordinator.callRoomID, coordinator.callKitID))
        }
        return CallsAtTap(calls: calls)
    }
    
    /// The room of a call other than `roomID`'s that came since the tap: one CallKit made live (an answer), one on
    /// screen (a screen that came up, or the screen there at the tap taking a new call), or one whose screen is on its
    /// way (an in-app answer, a route). A call there before the tap is not one, even registered, swapped in or brought
    /// forward since: the tap's outgoing call replaces it, as a tap without a wait does. A call there is the same one by
    /// its CallKit call, so a room whose call ended and rang again during the wait has a new one (lane BZ).
    private func anotherRoomsCall(since tap: CallsAtTap, roomID: String) -> String? {
        let isNew = { (otherRoomID: String, callKitID: UUID?) in
            otherRoomID != roomID && !tap.contains(roomID: otherRoomID, callKitID: callKitID)
        }
        let callKitService = flowParameters.callKitService
        if let ongoing = callKitService.ongoingCallRoomIDPublisher.value, isNew(ongoing, callKitService.callKitID(forRoomID: ongoing)) {
            return ongoing
        }
        if let screen = navigationTabCoordinator.overlayCoordinator as? NativeCallScreenCoordinator,
           isNew(screen.callRoomID, screen.callKitID) {
            return screen.callRoomID
        }
        return callScreensOpening.first { $0 != roomID }
    }
    
    private func finishOpeningCallScreen(roomID: String) {
        if let index = callScreensOpening.firstIndex(of: roomID) {
            callScreensOpening.remove(at: index)
        }
    }
}

// AGENT-PLATFORM (1.0.2, DEBT "a call under the sheet"): the viewers presented over the app, outside the
// coordinators (the media viewer, a post played full screen), close on this as a call screen or the in-app ring
// comes up.
extension Notification.Name {
    static let callScreenWillCoverTheApp = Notification.Name("SpiralCallScreenWillCoverTheApp")
}

// AGENT-PLATFORM (1.0.2, review of 93d0663ef): screens their person can't swipe away; a call leaves the
// modal showing them up.
extension SecureBackupRecoveryKeyScreenCoordinator: HoldsItsModalAboveACall { }
extension SecureBackupKeyBackupScreenCoordinator: HoldsItsModalAboveACall { }
extension EncryptionResetScreenCoordinator: HoldsItsModalAboveACall { }
extension EncryptionResetPasswordScreenCoordinator: HoldsItsModalAboveACall { }
extension AppLockSetupPINScreenCoordinator: HoldsItsModalAboveACall { }
extension AppLockSetupBiometricsScreenCoordinator: HoldsItsModalAboveACall { }
extension AppLockScreenCoordinator: HoldsItsModalAboveACall { }
extension BugReportScreenCoordinator: HoldsItsModalAboveACall { }
extension ReportContentScreenCoordinator: HoldsItsModalAboveACall { }
