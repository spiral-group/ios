//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import BackgroundTasks
import Combine
import Intents
import MatrixRustSDK
import SwiftUI
import Version

// AGENT-PLATFORM: our NSE tap-routing + approval reconcile hooks
// push the upstream class over the 1000-line cap (same escape hatch as
// ClientProxy.swift).
// swiftlint:disable:next type_body_length
class AppCoordinator: AppCoordinatorProtocol, NotificationManagerDelegate, SecureWindowManagerDelegate {
    private let stateMachine: AppCoordinatorStateMachine
    private let navigationRootCoordinator: NavigationRootCoordinator
    private let userSessionManager: UserSessionManagerProtocol
    private let targetConfiguration: Target.ConfigurationResult
    private let appMediator: AppMediator
    private let appSettings: AppSettings
    private let analyticsService: AnalyticsServiceProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    
    private let appDelegate: AppDelegate
    private let bugReportService: BugReportServiceProtocol
    private let deviceCallLanguages: DeviceCallLanguages // AGENT-PLATFORM (1.0.5)
    private let callKitService: CallKitServiceProtocol // AGENT-PLATFORM (Brief 0067)
    
    /// Common background task to continue long-running tasks in the background.
    private var backgroundTask: UIBackgroundTaskIdentifier?
    
    private var backgroundRefreshSyncObserver: AnyCancellable?
    
    private var userSession: UserSessionProtocol? {
        userSessionManager.activeSession
    }
    
    private let ageCheckService: AgeCheckService // AGENT-PLATFORM (1.0.5)
    private let rootFlowCoordinator: RootFlowCoordinator
    private let appLockFlowCoordinator: AppLockFlowCoordinator
    
    private var appDelegateObserver: AnyCancellable?
    /// AGENT-PLATFORM (1.0.4 cold start): whether `start()` has been asked once; a signed-in launch is restoring by then.
    private var hasStarted = false
    /// Becomes `true` once the app is no longer waiting on a session restore, whatever the outcome.
    private let isSessionRestoredSubject = CurrentValueSubject<Bool, Never>(false)
    private var cancellables = Set<AnyCancellable>()
    private var earlySessionRestore: EarlySessionRestore? // AGENT-PLATFORM (1.0.4 cold start)
    
    let windowManager: SecureWindowManagerProtocol
    let notificationManager: NotificationManagerProtocol
    
    // AGENT-PLATFORM: the lock-screen decisions on their way, per account (defect 8 a). Nothing is
    // ever sent from it again (AD49): an attempt a killed launch left is only reported, once the
    // account's session is ready, and an account's attempts go with it at sign-out.
    private let approvalAttemptStore: ApprovalAttemptStore
    
    // AGENT-PLATFORM: backing impl for approve/reject lock-screen
    // actions, each sent with its push's account (multi-account
    // iOS-2), shown or not. Captures `self` weakly so the runner
    // doesn't retain the AppCoordinator.
    private lazy var approvalActionRunner: ApprovalActionRunner = .init(serviceForAccount: { [weak self] userID in
                                                                            self?.userSessionManager.session(for: userID)?.agentPlatformService
                                                                        },
                                                                        isSignedIn: { [weak self] userID in
                                                                            self?.userSessionManager.userIDs.contains(userID) ?? false
                                                                        },
                                                                        attemptStore: approvalAttemptStore)
    
    // AGENT-PLATFORM (Brief 0073): public lookup of an invitation's state.
    private let inviteLinkResolver: InviteLinkResolverProtocol = InviteLinkResolver()
    
    private let appRouteURLParser: AppRouteURLParser
    
    /// A reply made from a notification before its account was live.
    private var storedInlineReply: PendingInlineReplyDetails?
    
    // swiftlint:disable:next function_body_length
    init(appDelegate: AppDelegate) {
        let appHooksStep = Signposter.beginLaunchStep(.appHooks) // AGENT-PLATFORM (1.0.4 cold start)
        let appHooks = AppHooks()
        appHooks.setUp()
        
        // Let the hook do its thing before we start building any components.
        appHooks.appCoordinatorHook.configure()
        appHooksStep.end() // AGENT-PLATFORM (1.0.4 cold start)
        
        windowManager = WindowManager(appDelegate: appDelegate)
        let networkMonitor = NetworkMonitor()
        appMediator = AppMediator(windowManager: windowManager, networkMonitor: networkMonitor)
        
        guard let userDefaults = TrackedUserDefaults(suiteName: AppSettings.suiteName) else {
            fatalError("Catastrophic error retrieving user defaults for \(AppSettings.suiteName)")
        }
        let appSettings = appHooks.appSettingsHook.configure(AppSettings(store: userDefaults))
        self.appSettings = appSettings
        
        let platformStep = Signposter.beginLaunchStep(.platform) // AGENT-PLATFORM (1.0.4 cold start)
        let keychainController = KeychainController(service: .sessions,
                                                    accessGroup: InfoPlistReader.main.keychainAccessGroupIdentifier)
        
        targetConfiguration = Target.mainApp.configure(logLevel: appSettings.logLevel,
                                                       traceLogPacks: appSettings.traceLogPacks,
                                                       sentryURL: nil, // AGENT-PLATFORM (Brief 0078): no crash reporter.
                                                       keychainController: keychainController,
                                                       appHooks: appHooks)
        platformStep.end() // AGENT-PLATFORM (1.0.4 cold start)
        // AGENT-PLATFORM (1.0.5): logs from before the new file prefix may hold chats' names; never mailed.
        Tracing.deleteRetiredLogFiles()
        
        let appName = InfoPlistReader.main.bundleDisplayName
        let appVersion = InfoPlistReader.main.bundleShortVersionString
        let appBuild = InfoPlistReader.main.bundleVersion
        MXLog.info("\(appName) \(appVersion) (\(appBuild))")
        
        guard let currentVersion = Version(appVersion) else {
            fatalError("The app's version number **must** use semver for migration purposes.")
        }
        
        if ProcessInfo.processInfo.environment["RESET_APP_SETTINGS"].map(Bool.init) == true {
            appSettings.resetAllSettings()
        }
        let previousVersion = appSettings.lastVersionLaunched.flatMap(Version.init)
        // AGENT-PLATFORM (1.0.3): upstream's migrations compare Element X releases, not our 1.0.x (`UpstreamMigrationBaseline`).
        let upstreamBaseline = UpstreamMigrationBaseline(marker: appSettings.upstreamMigrationsVersion,
                                                         accountFallback: appSettings.upstreamAccountMigrationsFallback,
                                                         previousAppVersion: previousVersion,
                                                         appVersion: currentVersion)
        
        self.appDelegate = appDelegate
        
        appRouteURLParser = AppRouteURLParser(appSettings: appSettings)
        
        // AGENT-PLATFORM (Brief 0078): Spiral links no analytics SDK (PostHog removed).
        analyticsService = AnalyticsService(client: DisabledAnalyticsClient(), appSettings: appSettings)
        
        userIndicatorController = UserIndicatorController()
        
        // AGENT-PLATFORM (Brief 0067): CallKit + native MatrixRTC replace ElementCallManager (ADR-0079).
        let callKitStep = Signposter.beginLaunchStep(.callKit) // AGENT-PLATFORM (1.0.4 cold start)
        let callKitService = CallKitService()
        callKitStep.end() // AGENT-PLATFORM (1.0.4 cold start)
        self.callKitService = callKitService
        
        navigationRootCoordinator = NavigationRootCoordinator()
        
        stateMachine = AppCoordinatorStateMachine()
        
        navigationRootCoordinator.setLaunchCoordinator(SplashScreenCoordinator()) // AGENT-PLATFORM (1.0.4 cold start): hands off to the first root.
        
        // AGENT-PLATFORM (1.0.5): read before anything is restored, so a closed app syncs nothing from its first moment.
        let ageCheckService = Self.makeAgeCheckService(windowManager: windowManager, networkMonitor: networkMonitor)
        self.ageCheckService = ageCheckService
        
        let sessionsKeychainStep = Signposter.beginLaunchStep(.sessionsKeychain) // AGENT-PLATFORM (1.0.4 cold start)
        let userSessionStore = UserSessionStore(keychainController: keychainController,
                                                appSettings: appSettings,
                                                analyticsService: analyticsService,
                                                appHooks: appHooks,
                                                networkMonitor: networkMonitor,
                                                targetContext: targetConfiguration.context,
                                                isOnHold: { ageCheckService.isClosed }) // AGENT-PLATFORM (1.0.5)
        sessionsKeychainStep.end() // AGENT-PLATFORM (1.0.4 cold start)
        let notificationManagerStep = Signposter.beginLaunchStep(.notificationManager) // AGENT-PLATFORM (1.0.4 cold start)
        notificationManager = NotificationManager(notificationCenter: UNUserNotificationCenter.current(),
                                                  appSettings: appSettings,
                                                  storedSpiralPushSecret: { keychainController.storedSpiralPushSecret(ofSignedInUserID: $0) }) // AGENT-PLATFORM (1.0.5)
        notificationManagerStep.end() // AGENT-PLATFORM (1.0.4 cold start)
        let userSessionManagerStep = Signposter.beginLaunchStep(.userSessionManager) // AGENT-PLATFORM (1.0.4 cold start)
        userSessionManager = UserSessionManager(userSessionStore: userSessionStore,
                                                appSettings: appSettings,
                                                notificationManager: notificationManager,
                                                liveLocationManager: LiveLocationManager(appSettings: appSettings),
                                                userSessionMigrator: UserSessionMigrator(newVersion: currentVersion, oldAppVersion: previousVersion, appSettings: appSettings),
                                                signposter: analyticsService.signpost,
                                                // AGENT-PLATFORM (1.0.4): the stopped flow's call declines go out with the token.
                                                beforeRevokingToken: { await callKitService.waitForDeclines(upTo: .seconds(3)) },
                                                waitsForCachedRooms: { // AGENT-PLATFORM (1.0.5)
                                                    LaunchRestorePolicy.waitsForCachedRooms(sceneStates: UIApplication.shared.connectedScenes.map(\.activationState),
                                                                                            isCallInProgress: callKitService.hasCallInProgress)
                                                })
        userSessionManagerStep.end() // AGENT-PLATFORM (1.0.4 cold start)
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): a ring is watched, answered and declined in its own account.
        callKitService.observeSessions(userSessionManager.sessionsPublisher) { [weak userSessionManager] in userSessionManager?.userIDs ?? [] }
        // AGENT-PLATFORM (1.0.5): 1.0.4's call languages go to the accounts as their sessions come.
        deviceCallLanguages = DeviceCallLanguages(sessions: userSessionManager.sessionsPublisher.eraseToAnyPublisher()) { [weak userSessionManager] in userSessionManager?.userIDs ?? [] }
        
        let appLockStep = Signposter.beginLaunchStep(.appLock) // AGENT-PLATFORM (1.0.4 cold start)
        let appLockService = AppLockService(keychainController: keychainController, appSettings: appSettings)
        appLockStep.end() // AGENT-PLATFORM (1.0.4 cold start)
        let appLockNavigationCoordinator = NavigationRootCoordinator()
        appLockFlowCoordinator = AppLockFlowCoordinator(appLockService: appLockService,
                                                        navigationCoordinator: appLockNavigationCoordinator,
                                                        appSettings: appSettings)
        
        // AGENT-PLATFORM: in App Group UserDefaults, where the retired replay queue lived (its entries are deleted here).
        approvalAttemptStore = ApprovalAttemptStore(userDefaults: UserDefaults(suiteName: InfoPlistReader.main.appGroupIdentifier) ?? .standard)
        
        let bugReportStep = Signposter.beginLaunchStep(.bugReportService) // AGENT-PLATFORM (1.0.4 cold start)
        bugReportService = BugReportService(applicationID: appSettings.bugReportApplicationID,
                                            sdkGitSHA: sdkGitSha(),
                                            appHooks: appHooks)
        bugReportStep.end() // AGENT-PLATFORM (1.0.4 cold start)
        
        let rootFlowStep = Signposter.beginLaunchStep(.rootFlow) // AGENT-PLATFORM (1.0.4 cold start)
        rootFlowCoordinator = RootFlowCoordinator(navigationRootCoordinator: navigationRootCoordinator,
                                                  userSessionManager: userSessionManager,
                                                  callKitService: callKitService,
                                                  appLockService: appLockService,
                                                  bugReportService: bugReportService,
                                                  appMediator: appMediator,
                                                  appSettings: appSettings,
                                                  appHooks: appHooks,
                                                  analyticsService: analyticsService,
                                                  userIndicatorController: userIndicatorController,
                                                  targetContext: targetConfiguration.context,
                                                  ageCheckService: ageCheckService) // AGENT-PLATFORM (1.0.5)
        rootFlowStep.end() // AGENT-PLATFORM (1.0.4 cold start)
        
        // AGENT-PLATFORM (Brief 0078): no Sentry to set up.
        analyticsService.startIfEnabled()
        
        windowManager.delegate = self
        
        configureNotificationManager()
        
        // AGENT-PLATFORM (Brief 0086): taken before the migrations, as a first launch's wipe clears the App Group's
        // defaults, where the App Clip left the invitation.
        let clipInvite = ClipInviteHandOff(bundle: .main)?.take()
        
        let migrationsStep = Signposter.beginLaunchStep(.migrations) // AGENT-PLATFORM (1.0.4 cold start)
        if let previousVersion {
            performMigrationsIfNecessary(from: previousVersion, to: currentVersion, upstreamBaseline: upstreamBaseline)
        } else {
            // The app has been deleted since the previous run. Reset everything.
            wipeUserData(includingSettings: true)
        }
        migrationsStep.end() // AGENT-PLATFORM (1.0.4 cold start)
        // AGENT-PLATFORM (1.0.3): the fallback and marker first; a launch that kept only `lastVersionLaunched`
        // would derive 26.10.8 from it next time, and a 1.0.1 account would skip its 26.10.x migrations.
        appSettings.upstreamAccountMigrationsFallback = upstreamBaseline.accountFallbackAfterLaunch // AGENT-PLATFORM (1.0.3)
        appSettings.upstreamMigrationsVersion = upstreamBaseline.markerAfterLaunch // AGENT-PLATFORM (1.0.3)
        appSettings.lastVersionLaunched = currentVersion.description
        
        // AGENT-PLATFORM (Brief 0086): before the start screen shows, so its invitation banner is there from the start.
        adoptClipInvite(clipInvite)
        
        setupStateMachine()
        
        observeApplicationState()
        observeUserSessionChanges()
        observeAppLockChanges()
        observeRootFlowActions()
        // AGENT-PLATFORM (1.0.5)
        ageCheckService.pauseAccountsWhileClosed(userSessionManager: userSessionManager, notificationManager: notificationManager)
            .store(in: &cancellables)
        
        registerBackgroundAppRefresh()
        registerSearchBackfill()
        
        let callsStep = Signposter.beginLaunchStep(.calls) // AGENT-PLATFORM (1.0.4 cold start)
        configureCalls()
        callsStep.end() // AGENT-PLATFORM (1.0.4 cold start)
        
        windowManager.secondaryWindowsEnabled = !appLockService.isEnabled
        appLockService.isEnabledPublisher.sink { [weak windowManager] appLockEnabled in
            windowManager?.secondaryWindowsEnabled = !appLockEnabled
        }
        .store(in: &cancellables)
        
        // AGENT-PLATFORM (1.0.4 cold start): the first scene coming to the foreground is what tells a foreground launch
        // from a background one, which connects no scene; neither `init` nor the end of the launch can tell (the
        // application is still in the background then, and the protected data reads unavailable in `init`). It is
        // posted on the main thread before the scene's first frame.
        earlySessionRestore = EarlySessionRestore(foregroundEntries: NotificationCenter.default.publisher(for: UIScene.willEnterForegroundNotification),
                                                  hasAccounts: { [weak self] in self?.userSessionManager.userIDs.isEmpty == false },
                                                  isProtectedDataAvailable: { UIApplication.shared.isProtectedDataAvailable },
                                                  start: { [weak self] scene in self?.startRestoringSessionsEarly(scene: scene) })
    }
    
    func start() {
        // AGENT-PLATFORM (1.0.4 cold start): the first request starts; with accounts the restore runs since `init`.
        guard !hasStarted else {
            MXLog.info("Received a start request when already started")
            return
        }
        hasStarted = true
        Task(priority: .background) { await LaunchTemporaryFiles.deleteSetAside() } // AGENT-PLATFORM (1.0.5 cold start)
        guard let event = LaunchRestorePolicy.startEvent(state: stateMachine.state, hasAccounts: !userSessionManager.userIDs.isEmpty) else { return }
        stateMachine.processEvent(event)
    }
    
    /// AGENT-PLATFORM (1.0.4 cold start): on a foreground launch with an account on the phone, starts its restore as
    /// the first scene comes to the foreground, ahead of its first frame (`EarlySessionRestore`); upstream starts it
    /// from `start()`, once the first frame is up, and a background launch still does. It is `start()`'s own path,
    /// taken earlier: the same state machine event, so a restore's callbacks find it restoring as before, and `start()`
    /// then finds it running.
    private func startRestoringSessionsEarly(scene: UIWindowScene?) {
        guard !hasStarted, stateMachine.state == .initial else { return }
        // The restore builds the client, whose user agent carries the scale the scene's `task` would have set by then.
        if let scale = scene?.screen.scale, scale > 0 {
            UserAgentBuilder.displayScale = scale
        }
        MXLog.info("Session restore starts early (display scale: \(UserAgentBuilder.displayScale))")
        stateMachine.processEvent(.startWithExistingSession)
    }
    
    func toPresentable() -> AnyView {
        AnyView(navigationRootCoordinator.toPresentable()
            .environment(\.analyticsService, analyticsService)
            .onReceive(appSettings.appAppearancePublisher) { [weak self] appAppearance in
                guard let self else { return }
                
                windowManager.windows.forEach { window in
                    // Unfortunately .preferredColorScheme doesn't propagate properly throughout the app when changed
                    window.overrideUserInterfaceStyle = appAppearance.interfaceStyle
                }
            }
            .modifier(SnowEffect(isEnabledPublisher: appSettings.snowEnabledPublisher)))
    }
    
    func handlePotentialPhishingAttempt(url: URL, openURLAction: @escaping (URL) -> Void) -> Bool {
        guard let confirmationParameters = url.confirmationParameters else {
            return false
        }
        navigationRootCoordinator.alertInfo = .init(id: .init(),
                                                    title: L10n.dialogConfirmLinkTitle,
                                                    message: L10n.dialogConfirmLinkMessage(confirmationParameters.displayString,
                                                                                           confirmationParameters.internalURL.absoluteString),
                                                    primaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil),
                                                    secondaryButton: .init(title: L10n.actionContinue) { openURLAction(confirmationParameters.internalURL) })
        return true
    }
    
    func handleAppRoute(_ appRoute: AppRoute, windowType: SecondaryWindowType?) {
        // Read before resuming the services, by which time a push tap or deep link will have made the app active.
        let animated = appMediator.appState == .active
        Task { await handleAppRoute(appRoute, userID: nil, awaitsRoom: false, windowType: windowType, animated: animated) }
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): a call route in the account it is for.
    private func handleAppRoute(_ appRoute: AppRoute, userID: String?) {
        let animated = appMediator.appState == .active
        Task { await handleAppRoute(appRoute, userID: userID, awaitsRoom: false, windowType: nil, animated: animated) }
    }
    
    private func handleAppRoute(_ appRoute: AppRoute, userID: String?, awaitsRoom: Bool, windowType: SecondaryWindowType?, animated: Bool) async {
        // The animated parameter can be removed once iOS 18 is dropped in favour of using `Task.immediate` to read it in here.
        // let animated = appMediator.appState == .active
        
        MXLog.info("Handling app route:  \(appRoute)")
        
        await resumeClientServices()
        
        if let windowType {
            windowManager.handleRoute(appRoute, windowType: windowType)
            return
        }
        
        rootFlowCoordinator.handleAppRoute(appRoute, userID: userID, awaitsRoom: awaitsRoom, animated: animated)
    }
    
    func handleDeepLink(_ url: URL, isExternalURL: Bool, windowType: SecondaryWindowType?) -> Bool {
        // AGENT-PLATFORM (1.0.5, Brief 0088): ahead of the routes, which are logged: this link holds a one-time code.
        if let isTaken = rootFlowCoordinator.phoneLinkReturns.receive(url, isExternalURL: isExternalURL) {
            return isTaken
        }
        
        // Parse into an AppRoute to redirect these in a type safe way.
        
        if let route = appRouteURLParser.route(from: url) {
            switch route {
            case .inviteLink where ageCheckService.isClosed, .share where ageCheckService.isClosed: // AGENT-PLATFORM (1.0.5): kept nowhere; the root drops the rest.
                break
            // AGENT-PLATFORM (Brief 0083 L1b): no .accountProvisioningLink.
            case .inviteLink(let link):
                // AGENT-PLATFORM (Brief 0073 / ADR-0008).
                handleInviteLink(link, windowType: windowType)
            case .oAuthCallback:
                rootFlowCoordinator.handleAppRoute(route, animated: true)
            case .userProfile(let userID):
                if isExternalURL {
                    handleAppRoute(route,
                                   windowType: windowType)
                } else {
                    handleAppRoute(.roomMemberDetails(userID: userID),
                                   windowType: windowType)
                }
            case .room(let roomID, let via):
                if isExternalURL {
                    handleAppRoute(route,
                                   windowType: windowType)
                } else {
                    handleAppRoute(.childRoom(roomID: roomID, via: via),
                                   windowType: windowType)
                }
            case .roomAlias(let alias):
                if isExternalURL {
                    handleAppRoute(route,
                                   windowType: windowType)
                } else {
                    handleAppRoute(.childRoomAlias(alias),
                                   windowType: windowType)
                }
            case .event(let eventID, let roomID, let via):
                if isExternalURL {
                    handleAppRoute(route,
                                   windowType: windowType)
                } else {
                    handleAppRoute(.childEvent(eventID: eventID, roomID: roomID, via: via),
                                   windowType: windowType)
                }
            case .eventOnRoomAlias(let eventID, let alias):
                if isExternalURL {
                    handleAppRoute(route,
                                   windowType: windowType)
                } else {
                    handleAppRoute(.childEventOnRoomAlias(eventID: eventID, alias: alias),
                                   windowType: windowType)
                }
            case .share(let payload):
                guard isExternalURL else {
                    MXLog.error("Received unexpected internal share route")
                    break
                }
                
                do {
                    let shareRoute = try AppRoute.share(payload.withDefaultTemporaryDirectory())
                    let animated = appMediator.appState == .active
                    // A share made from a suggestion goes to the account its room was used with.
                    Task { await handleAppRoute(shareRoute, userID: payload.userID, awaitsRoom: false, windowType: windowType, animated: animated) }
                } catch {
                    MXLog.error("Failed moving payload out of the app group container: \(error)")
                }
            case .catalogTemplate, .feedPost: // AGENT-PLATFORM: .feedPost (Brief 0082)
                // AGENT-PLATFORM (decision 111): without this case `default`
                // swallows the link. Signed out it is stored and replayed.
                handleAppRoute(route, windowType: windowType)
            default:
                break
            }
            
            return true
        }
        
        return false
    }
    
    func handleUserActivity(_ userActivity: NSUserActivity) {
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): a call back from Recents opens in its entry's account, which the
        // root finds, switches to, or says why it can't (`RootFlowCoordinator.handleCallBack(_:animated:)`).
        guard let callBack = Self.callBack(for: userActivity, signedInUserIDs: userSessionManager.userIDs) else {
            MXLog.error("Failed retrieving call details from user activity: \(userActivity.activityType)")
            return
        }
        let animated = appMediator.appState == .active
        Task { [weak self] in
            guard let self else { return }
            await Self.deliverCallBack(callBack, animated: animated, to: rootFlowCoordinator, userSessionManager: userSessionManager, pausing: self)
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): delivers a call back with the client services resumed for it, and
    /// paused again, as the background path does, should the person have left the app meanwhile.
    static func deliverCallBack(_ callBack: CallBack,
                                animated: Bool,
                                to rootFlowCoordinator: RootFlowCoordinator,
                                userSessionManager: UserSessionManagerProtocol,
                                pausing: ClientServicesPausing) async {
        await rootFlowCoordinator.deliverCallBack(callBack,
                                                  animated: animated,
                                                  resumingServices: { await userSessionManager.resumeServices() },
                                                  pausingServices: { pausing.scheduleDelayedPauseServices() })
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): what a call from Recents or Siri opens, and in which account.
    struct CallDetails {
        let roomID: String
        let isVoiceCall: Bool
        /// The account of the Recents entry.
        let userID: String
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): a call back, or why there is none yet.
    enum CallBack {
        case details(CallDetails)
        /// A room handle naming no account (one account signed in at the call, or before 1.0.4): the root calls back in
        /// the account that has the room joined (`RootFlowCoordinator.handleCallBack(toRoom:isVoiceCall:animated:)`).
        case room(roomID: String, isVoiceCall: Bool)
        /// The entry's account isn't signed in.
        case accountSignedOut
        /// The entry doesn't say which account's chat it is: an old entry more than one account has, a room no single
        /// account has joined, or an entry its signed-in account has no room for.
        case openTheChat
        /// AGENT-PLATFORM (1.0.5): a phone number of somebody the phone book found: the root calls them in their direct chat, or
        /// opens it (`RootFlowCoordinator.handleCallBack(toPerson:accountID:isVoiceCall:animated:)`).
        case person(personID: String, accountID: String, isVoiceCall: Bool)
        /// AGENT-PLATFORM (1.0.5): the number of somebody the phone book didn't find, on whose contact card iOS offers Spiral too.
        case nobodyFound
        /// AGENT-PLATFORM (1.0.5): a number the phone book can't be asked about, with no access to it. They may well be here.
        case noContactsAccess(isRefused: Bool)
    }
    
    static func callBack(for userActivity: NSUserActivity,
                         roomRouting: CallKitRoomRouting = .standard,
                         phoneBookCallers: PhoneBookCallers = .system,
                         signedInUserIDs: [String]) -> CallBack? {
        switch userActivity.interaction?.intent {
        case let intent as INStartCallIntent:
            return callBack(for: intent, roomRouting: roomRouting, phoneBookCallers: phoneBookCallers, signedInUserIDs: signedInUserIDs)
        case let intent as INStartAudioCallIntent:
            return callBack(contacts: intent.contacts, callRecord: nil, isVoiceCall: true, roomRouting: roomRouting, phoneBookCallers: phoneBookCallers, signedInUserIDs: signedInUserIDs)
        case let intent as INStartVideoCallIntent:
            return callBack(contacts: intent.contacts, callRecord: nil, isVoiceCall: false, roomRouting: roomRouting, phoneBookCallers: phoneBookCallers, signedInUserIDs: signedInUserIDs)
        default:
            return nil
        }
    }
    
    static func callBack(for intent: INStartCallIntent,
                         roomRouting: CallKitRoomRouting = .standard,
                         phoneBookCallers: PhoneBookCallers = .system,
                         signedInUserIDs: [String]) -> CallBack? {
        callBack(contacts: intent.contacts,
                 callRecord: intent.callRecordToCallBack,
                 isVoiceCall: intent.callCapability != .videoCall,
                 roomRouting: roomRouting,
                 phoneBookCallers: phoneBookCallers,
                 signedInUserIDs: signedInUserIDs)
    }
    
    private static func callBack(contacts: [INPerson]?,
                                 callRecord: INCallRecord?,
                                 isVoiceCall: Bool,
                                 roomRouting: CallKitRoomRouting,
                                 phoneBookCallers: PhoneBookCallers,
                                 signedInUserIDs: [String]) -> CallBack? {
        let contact = contacts?.first ?? callRecord?.participants?.first
        // AGENT-PLATFORM (1.0.5): a number, of a call with somebody the phone book found or of a tapped contact card.
        if let callBack = phoneBookCallers.callBack(to: contact, isVoiceCall: isVoiceCall, accountIDs: signedInUserIDs, calls: roomRouting.matchedCalls) {
            return callBack
        }
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): a handle may name its account (`CallKitRecentsHandle`).
        let identifiers = [contact?.customIdentifier,
                           contact?.personHandle?.value,
                           callRecord?.identifier].compactMap { $0 }.map(CallKitRecentsHandle.init)
        let userID = identifiers.lazy.compactMap(\.userID).first
        // Outgoing calls hand CallKit the room ID itself, incoming ones the caller's,
        // so fall back to the routing table only when the handle isn't a room.
        if let roomID = identifiers.lazy.map(\.value).first(where: MatrixEntityRegex.isMatrixRoomID) {
            guard let userID else { return .room(roomID: roomID, isVoiceCall: isVoiceCall) }
            return .details(CallDetails(roomID: roomID, isVoiceCall: isVoiceCall, userID: userID))
        }
        // A caller's handle naming its account resolves in that account's table only.
        if let userID {
            return identifiers.lazy.compactMap { roomRouting.roomID(for: $0.value, userID: userID) }.first
                .map { .details(CallDetails(roomID: $0, isVoiceCall: isVoiceCall, userID: userID)) }
                ?? (signedInUserIDs.contains(userID) ? .openTheChat : .accountSignedOut)
        }
        // A bare one (one account signed in at the call, or before 1.0.4) resolves where a single account has it.
        for identifier in identifiers {
            let entries = roomRouting.entries(for: identifier.value)
            if entries.count > 1 {
                return .openTheChat
            }
            if let entry = entries.first {
                return .details(CallDetails(roomID: entry.roomID, isVoiceCall: isVoiceCall, userID: entry.userID))
            }
        }
        return nil
    }
    
    // MARK: - WindowManagerDelegate
    
    func windowManagerDidConfigureWindows(_ windowManager: SecureWindowManagerProtocol) {
        windowManager.alternateWindow.rootViewController = UIHostingController(rootView: appLockFlowCoordinator.toPresentable())
        userIndicatorController.window = windowManager.overlayWindow
    }
    
    // MARK: - NotificationManagerDelegate
    
    func registerForRemoteNotifications() {
        UIApplication.shared.registerForRemoteNotifications()
    }
    
    func unregisterForRemoteNotifications() {
        UIApplication.shared.unregisterForRemoteNotifications()
    }
    
    func shouldDisplayInAppNotification(content: UNNotificationContent) -> Bool {
        Self.shouldDisplayInAppNotification(content: content, activeUserID: userSession?.clientProxy.userID, isDisplaying: rootFlowCoordinator.isDisplayingRoomScreen)
    }
    
    /// AGENT-PLATFORM (1.0.5): static, for tests; `isDisplaying` is asked about the very chat or thread the message is in.
    static func shouldDisplayInAppNotification(content: UNNotificationContent, activeUserID: String?,
                                               isDisplaying: (_ roomID: String, _ threadRootEventID: String?) -> Bool) -> Bool {
        guard let roomID = content.roomID else {
            return true
        }
        // Only the active account's rooms can be on screen.
        if let receiverID = content.receiverID, receiverID != activeUserID {
            return true
        }
        return !isDisplaying(roomID, content.threadRootEventID)
    }
    
    func notificationTapped(content: UNNotificationContent) async {
        MXLog.info("Tapped Notification")
        
        // AGENT-PLATFORM: an approval push opens its decide
        // screen on the Agents tab rather than a chat room.
        if let tap = content.agentPlatformTap {
            // AGENT-PLATFORM (1.0.3): with the push's account, so the root's account check drops a push for an account
            // that signed out meanwhile instead of opening its card in another account's session.
            let animated = appMediator.appState == .active
            Task { await handleAppRoute(tap.route, userID: tap.userID, awaitsRoom: false, windowType: nil, animated: animated) }
            return
        }
        
        guard let roomID = content.roomID,
              let receiverID = content.receiverID else {
            return
        }
        
        // AGENT-PLATFORM (Brief 0066, § 5.82): a game's ping opens the room on
        // the post it came from, as a link to a message does.
        if let spiralPostRoute = content.spiralPostRoute {
            analyticsService.signpost.startTransaction(.notificationToMessage)
            let animated = appMediator.appState == .active
            Task { await handleAppRoute(spiralPostRoute, userID: receiverID, awaitsRoom: false, windowType: nil, animated: animated) }
            return
        }
        
        let eventID = appSettings.focusEventOnNotificationTap ? content.eventID : nil
        let isInvite = content.categoryIdentifier == NotificationConstants.Category.invite
        let appRoute: AppRoute
        if isInvite {
            appRoute = .room(roomID: roomID, via: [])
        } else if appSettings.threadsEnabled, let threadRootEventID = content.threadRootEventID {
            appRoute = .thread(roomID: roomID, threadRootEventID: threadRootEventID, focusEventID: eventID)
        } else if let eventID {
            // Only track main timeline event deeplinking
            analyticsService.signpost.startTransaction(.notificationToMessage)
            appRoute = .event(eventID: eventID, roomID: roomID, via: [])
        } else {
            appRoute = .room(roomID: roomID, via: [])
        }
        
        let animated = appMediator.appState == .active
        Task { await handleAppRoute(appRoute, userID: receiverID, awaitsRoom: true, windowType: nil, animated: animated) }
    }
    
    func handleInlineReply(_ service: NotificationManagerProtocol, content: UNNotificationContent, replyText: String) async {
        MXLog.info("Handle notification reply")
        guard !ageCheckService.isClosed else { return } // AGENT-PLATFORM (1.0.5)
        
        guard let roomID = content.roomID,
              let receiverID = content.receiverID else {
            return
        }
        
        let threadRootEventID = appSettings.threadsEnabled ? content.threadRootEventID : nil
        
        guard let userSession = userSessionManager.session(for: receiverID) else {
            // Store the data so it can be sent once the receiver's session is live.
            storedInlineReply = PendingInlineReplyDetails(userID: receiverID, roomID: roomID, threadRootEventID: threadRootEventID, message: replyText)
            return
        }
        
        await processInlineReply(replyText, roomID: roomID, threadRootEventID: threadRootEventID, userSession: userSession)
    }
    
    // AGENT-PLATFORM: thin wrapper that forwards to
    // `ApprovalActionRunner`. Heavy lifting (background task,
    // session-wait, the attempt record, the notices) lives
    // in the runner to keep this file under SwiftLint's
    // type_body_length cap. The push's account goes with it: the
    // runner decides only with that account's session.
    func handleApprovalAction(_ service: NotificationManagerProtocol,
                              content: UNNotificationContent,
                              decision: ApprovalDecision) async {
        guard !ageCheckService.isClosed else { return } // AGENT-PLATFORM (1.0.5)
        guard let approvalID = content.agentApprovalID else {
            MXLog.error("handleApprovalAction: notification missing agentApprovalID")
            return
        }
        await approvalActionRunner.run(approvalID: approvalID,
                                       decision: decision,
                                       userID: content.receiverID,
                                       userInfo: content.userInfo,
                                       threadIdentifier: content.threadIdentifier)
    }
    
    // MARK: - Private
    
    /// Perform any required migrations for the app to function correctly.
    private func performMigrationsIfNecessary(from oldAppVersion: Version, to newVersion: Version, upstreamBaseline: UpstreamMigrationBaseline) {
        // AGENT-PLATFORM (1.0.3): the thresholds below are Element X releases; compare the one already migrated to, not our 1.0.x.
        guard upstreamBaseline.needsMigrations else { return }
        let oldVersion = upstreamBaseline.appliedRelease
        
        // Be tidy and clean up after ourselves every now and then (because Apple is lazy)
        clearTemporaryDirectories()
        
        MXLog.info("The app was upgraded from \(oldAppVersion) to \(newVersion), upstream migrations from \(oldVersion)") // AGENT-PLATFORM (1.0.3)
        
        if oldVersion < Version(1, 6, 7) {
            Tracing.deleteLogFiles(in: Tracing.legacyLogsDirectory)
            MXLog.info("Migrating to v1.6.7, log files have been wiped")
        }
        
        if oldVersion < Version(25, 7, 4) {
            Tracing.migrateLogFiles()
            MXLog.info("Migrating to version 25.07.4, log files have been moved.")
        }
        
        if oldVersion < Version(26, 10, 2) {
            MXLog.info("Migrating to version 26.10.2, moving notification sounds.")
            let soundsDirectory = URL.libraryDirectory.appending(component: "Sounds", directoryHint: .isDirectory)
            
            // Sounds are now referenced directly, the duplicate file can go.
            try? FileManager.default.removeItem(at: soundsDirectory.appending(component: "currentAlert.caf"))
            
            let oldCustomTonesLocation = soundsDirectory.appending(component: "AvailableSounds", directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: oldCustomTonesLocation.path(percentEncoded: false)) {
                do {
                    try FileManager.default.moveItem(at: oldCustomTonesLocation, to: URL.customTonesDirectory)
                } catch {
                    MXLog.error("Failed moving custom notification sounds: \(error)")
                }
            }
        }
        
        if oldVersion < Version(26, 11, 3) {
            MXLog.info("Migrating to version 26.11.3, carrying the link previews setting over.")
            appSettings.migrateLinkPreviewsSetting()
        }
    }
    
    /// Clears the keychain, app support directory etc ready for a fresh use.
    /// - Parameter includingSettings: Whether to additionally wipe the user's app settings too.
    private func wipeUserData(includingSettings: Bool = false) {
        if includingSettings {
            appSettings.resetAllSettings()
            appLockFlowCoordinator.appLockService.disable()
        }
        // AGENT-PLATFORM: the lock-screen decisions on their way go with the accounts.
        for userID in userSessionManager.userIDs {
            approvalAttemptStore.removeAll(userID: userID)
        }
        userSessionManager.reset()
    }
    
    /// Manually cleans up any files in the app group's `tmp` directory.
    ///
    /// **Note:** If there is a single file we consider it to be an active share payload and ignore it.
    private func clearTemporaryDirectories() {
        // First get rid of everything in the App's temporary directory
        do {
            let fileURLs = try FileManager.default.contentsOfDirectory(at: URL.temporaryDirectory, includingPropertiesForKeys: nil, options: [])
            
            fileURLs.forEach { url in
                do {
                    try LaunchTemporaryFiles.setAside(url) // AGENT-PLATFORM (1.0.5 cold start)
                } catch {
                    MXLog.warning("Failed to remove file from temporary directory: \(error)")
                }
            }
        } catch {
            MXLog.warning("Failed to enumerate temporary directory: \(error)")
        }
        
        // Manual clean to handle the potential case where the app crashes before moving a shared file.
        do {
            let fileURLs = try FileManager.default.contentsOfDirectory(at: URL.appGroupTemporaryDirectory, includingPropertiesForKeys: nil, options: [])
            
            guard fileURLs.count > 1 else {
                return // If there is only a single item in here, there's likely a pending share payload that is yet to be processed.
            }
            
            for url in fileURLs {
                do {
                    try LaunchTemporaryFiles.setAside(url) // AGENT-PLATFORM (1.0.5 cold start)
                } catch {
                    MXLog.warning("Failed to remove file from app group temporary directory: \(error)")
                }
            }
        } catch {
            MXLog.warning("Failed to enumerate app group temporary directory: \(error)")
        }
    }
    
    private func setupStateMachine() {
        stateMachine.addTransitionHandler { [weak self] context in
            guard let self else { return }
            
            if context.toState != .restoringSession {
                isSessionRestoredSubject.send(true)
            }
            
            switch (context.fromState, context.event, context.toState) {
            case (.initial, .startWithAuthentication, .running):
                startAuthentication()
            case (.initial, .startWithExistingSession, .restoringSession):
                restoreUserSessions()
            case (.restoringSession, .restoredSession, .running),
                 (.restoringSession, .failedRestoringSession, .running):
                break
            default:
                fatalError("Unknown transition: \(context)")
            }
        }
        
        stateMachine.addErrorHandler { context in
            if context.fromState == context.toState {
                MXLog.error("Failed transition from equal states: \(context.fromState)")
            } else {
                fatalError("Failed transition with context: \(context)")
            }
        }
    }
    
    private func restoreUserSessions() {
        Task {
            let restoreStep = Signposter.beginLaunchStep(.restore) // AGENT-PLATFORM (1.0.4 cold start)
            await userSessionManager.restoreSessions()
            restoreStep.end() // AGENT-PLATFORM (1.0.4 cold start)
            
            if stateMachine.state == .restoringSession {
                MXLog.error("Failed to restore an existing session.")
                stateMachine.processEvent(.failedRestoringSession)
            }
        }
    }
    
    /// Resumes the services once a session is live, and stops waiting for a restore.
    private func finishSessionRestoration() {
        guard stateMachine.state == .restoringSession else { return }
        
        Task { await resumeClientServices() }
        stateMachine.processEvent(.restoredSession)
    }
    
    /// Sends a reply made from a notification before its account was live.
    private func sendStoredInlineReply(from userSession: UserSessionProtocol) {
        guard let storedInlineReply, storedInlineReply.userID == userSession.clientProxy.userID else { return }
        self.storedInlineReply = nil
        
        Task {
            await processInlineReply(storedInlineReply.message,
                                     roomID: storedInlineReply.roomID,
                                     threadRootEventID: storedInlineReply.threadRootEventID,
                                     userSession: userSession)
        }
    }
    
    private func startAuthentication() {
        rootFlowCoordinator.handleAppRoute(.authentication, animated: true)
    }
    
    // MARK: - Invite links (Brief 0073 / ADR-0008)
    
    // AGENT-PLATFORM: a tapped `spiral.md/join/{token}`. Logged out, the
    // invitation is remembered for the OAuth round-trip and the start
    // screen says who is inviting; logged in, the link is just a way to
    // reach the inviter — their profile opens, no seat is touched.
    private func handleInviteLink(_ link: SpiralInviteLink, windowType: SecondaryWindowType?) {
        if userSession != nil {
            Task {
                switch await inviteLinkResolver.resolve(link) {
                case .success(.valid(let inviter?)):
                    handleAppRoute(.userProfile(userID: inviter.mxid), windowType: windowType)
                case .success:
                    userIndicatorController.submitIndicator(UserIndicator(title: UntranslatedL10n.inviteLinkOpenedWhileSignedIn, icon: \.userAdd))
                case .failure:
                    userIndicatorController.submitIndicator(UserIndicator(title: L10n.errorUnknown, icon: \.close))
                }
            }
            return
        }
        
        PendingInviteRefresh.remember(link, appSettings: appSettings)
        handleAppRoute(.inviteLink(link), windowType: windowType)
        
        Task { await PendingInviteRefresh.refresh(link, resolver: inviteLinkResolver, appSettings: appSettings) } // AGENT-PLATFORM (Brief 0086)
    }
    
    // AGENT-PLATFORM (Brief 0086): the invitation the App Clip carried across the install, on a launch with no session.
    // The Clip may have saved a bare token (offline, or Install tapped before its answer) and the invitation may have
    // been used up since, so the server is asked again, as for a tapped link — on every launch with no session, not
    // only the adopting one: a first check that failed would leave a bare token, and a used-up one a live banner.
    private func adoptClipInvite(_ clipInvite: ClipInvite?) {
        let hasSession = !userSessionManager.userIDs.isEmpty
        if let pendingInvite = ClipInviteAdoption.pendingInvite(from: clipInvite, existing: appSettings.pendingInvite, hasSession: hasSession) {
            appSettings.pendingInvite = pendingInvite
        }

        if let link = ClipInviteAdoption.inviteToRecheck(appSettings.pendingInvite, hasSession: hasSession) {
            Task { await PendingInviteRefresh.refresh(link, resolver: inviteLinkResolver, appSettings: appSettings) }
        }
    }
    
    /// Logs out every account, then disables App Lock if requested (e.g. when the user forgot their PIN).
    private func logoutAllAccounts(disableAppLock: Bool) async {
        await userSessionManager.logoutAll()
        if disableAppLock {
            await disableAppLockAfterSigningOut()
        }
    }
    
    private func disableAppLockAfterSigningOut() async {
        // Ensure the navigation stack has settled.
        try? await Task.sleep(for: .milliseconds(500))
        
        // Never unlock while an account remains, its flow would be shown without a PIN.
        guard userSessionManager.userIDs.isEmpty else {
            MXLog.error("Not disabling App Lock, an account is still signed in.")
            return
        }
        
        appLockFlowCoordinator.appLockService.disable()
        windowManager.switchToMain()
    }
    
    private func configureNotificationManager() {
        notificationManager.delegate = self
        notificationManager.start()
        
        appDelegateObserver = appDelegate.callbacks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] callback in
                switch callback {
                case .registeredNotifications(let deviceToken):
                    Task { await self?.notificationManager.register(with: deviceToken) }
                case .failedToRegisteredNotifications(let error):
                    self?.notificationManager.registrationFailed(with: error)
                }
            }
    }
    
    // AGENT-PLATFORM (Brief 0067): Spiral's CallKitService, where upstream has its ElementCallManager.
    private func configureCalls() {
        callKitService.actions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] action in
                switch action {
                case .startCall(let roomID, let isVoiceCall, let receiverID):
                    // AGENT-PLATFORM (1.0.4, multi-account iOS-3): in the ring's account, switched to when another is shown.
                    self?.handleAppRoute(.call(roomID: roomID, isVoiceCall: isVoiceCall), userID: receiverID)
                case .receivedIncomingCallRequest:
                    // When reporting a VoIP call through the CXProvider's `reportNewIncomingVoIPPushPayload`
                    // the UIApplication states don't change and services are neither started nor ran on
                    // a background task. Handle both manually here.
                    Task {
                        await self?.resumeClientServices()
                        self?.scheduleDelayedPauseServices()
                    }
                default:
                    break
                }
            }
            .store(in: &cancellables)
    }
    
    private func observeUserSessionChanges() {
        // Delivered synchronously, so a restored session is shown before the manager resumes it.
        userSessionManager.callbacksPublisher
            .sink { [weak self] callback in
                guard let self else { return }
                switch callback {
                case .didRestoreSession(let userID):
                    if let userSession = userSessionManager.session(for: userID) {
                        finishSessionRestoration()
                        sendStoredInlineReply(from: userSession)
                        reportUnansweredApprovalAttempts(userID: userID) // AGENT-PLATFORM: defect 8 a, the cold launch
                        // AGENT-PLATFORM (1.0.5): a launch into the background, for a call's push, asked for no refresh.
                        userSession.owedAssistantRemovals?.askForBackgroundRefresh = { [weak self] in self?.scheduleBackgroundAppRefresh() }
                        CallKitRoomRouting.standard.adoptUnownedEntries(userID: userID) // AGENT-PLATFORM (1.0.4): a 1.0.3 table
                    }
                case .didSelectAccount:
                    break
                case .willRemoveAccount: // AGENT-PLATFORM (1.0.3)
                    break
                case .didRemoveAccount(let userID, _):
                    // AGENT-PLATFORM: nothing of this account's lock-screen decisions is left for the next one.
                    approvalAttemptStore.removeAll(userID: userID)
                    handleAccountRemoval()
                }
            }
            .store(in: &cancellables)
    }
    
    /// AGENT-PLATFORM (defect 8 a): an account's unanswered lock-screen decisions, said once, checked with its own
    /// session whether it is shown or not (multi-account iOS-2).
    private func reportUnansweredApprovalAttempts(userID: String) {
        Task { await approvalActionRunner.reportUnansweredAttempts(userID: userID) }
    }
    
    /// AGENT-PLATFORM (defect 8 a): every live account's.
    private func reportUnansweredApprovalAttemptsOfLiveAccounts() {
        for userID in userSessionManager.userIDs where userSessionManager.session(for: userID) != nil {
            reportUnansweredApprovalAttempts(userID: userID)
        }
    }
    
    private func handleAccountRemoval() {
        // AGENT-PLATFORM (Brief 0083 L1b): no remoteSettingsHook cache to load or reset.
        
        // Signed in accounts that aren't live yet still count.
        guard userSessionManager.userIDs.isEmpty else { return }
        
        notificationManager.reset()
        analyticsService.optOut()
        analyticsService.resetConsentState()
    }
    
    private func observeAppLockChanges() {
        rootFlowCoordinator.phoneLinkReturns.follow(appLock: appLockFlowCoordinator.actions) // AGENT-PLATFORM (1.0.5, Brief 0088)
        appLockFlowCoordinator.actions.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .lockApp:
                windowManager.switchToAlternate()
            case .unlockApp:
                windowManager.switchToMain()
                checkAgeAtLaunch() // AGENT-PLATFORM (1.0.5): not under the lock, where the store's sheet couldn't show.
            case .forceLogout:
                Task { await logoutAllAccounts(disableAppLock: true) }
            }
        }
        .store(in: &cancellables)
    }
    
    private func observeRootFlowActions() {
        rootFlowCoordinator.actionsPublisher.sink { [weak self] action in
            guard let self else { return }
            switch action {
            case .closeSecondaryWindows:
                windowManager.closeAllSecondaryWindows()
            case .forceLogout:
                Task { await logoutAllAccounts(disableAppLock: true) }
            }
        }
        .store(in: &cancellables)
    }
    
    // MARK: - The age check (AGENT-PLATFORM, 1.0.5, docs/DESIGNS/age-signal-check.md)
    
    private static func makeAgeCheckService(windowManager: SecureWindowManagerProtocol, networkMonitor: NetworkMonitorProtocol) -> AgeCheckService {
        // The store asks over whatever is on screen, a sheet included.
        let appleStore = AppleAgeStore(isConnected: { networkMonitor.reachabilityPublisher.value == .reachable }, presentingViewController: { [weak windowManager] in
            var top = windowManager?.mainWindow?.rootViewController
            while let presented = top?.presentedViewController {
                top = presented
            }
            return top
        })
        #if DEBUG || SPIRAL_STAGING
        return AgeCheckService(store: MadeUpAgeStore(insteadOf: appleStore))
        #else
        return AgeCheckService(store: appleStore)
        #endif
    }
    
    /// The app's start: beside the restore, which doesn't wait for it.
    private func checkAgeAtLaunch() {
        Task { await ageCheckService.checkAtLaunch(hasAccounts: !userSessionManager.userIDs.isEmpty, isCallInProgress: callKitService.hasCallInProgress) }
    }
    
    private func processInlineReply(_ replyText: String, roomID: String, threadRootEventID: String?, userSession: UserSessionProtocol) async {
        guard case let .joined(roomProxy) = await userSession.clientProxy.roomForIdentifier(roomID) else {
            MXLog.error("Tried to reply in an unjoined room: \(roomID)")
            return
        }
        
        let timeline: TimelineProxyProtocol? = if let threadRootEventID {
            try? await roomProxy.threadTimeline(eventID: threadRootEventID).get()
        } else {
            roomProxy.timeline
        }
        
        switch await timeline?.sendMessage(replyText,
                                           html: nil,
                                           inReplyToEventID: nil,
                                           intentionalMentions: .empty) {
        case .success:
            break
        default:
            await notificationManager.showLocalNotification(with: "⚠️ " + L10n.commonError,
                                                            subtitle: L10n.errorSomeMessagesHaveNotBeenSent)
        }
    }
    
    // MARK: - Application State
    
    private func pauseClientServices(isBackgroundTask: Bool) async {
        if isBackgroundTask, UIApplication.shared.applicationState == .active {
            // Attempt to pause the background task services cleanly, only if the app not already running
            return
        }
        
        await userSessionManager.pauseServices()
    }
    
    private func resumeClientServices() async {
        await userSessionManager.resumeServices()
    }
    
    private func observeApplicationState() {
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(applicationWillResignActive),
                                               name: UIApplication.willResignActiveNotification,
                                               object: nil)
        
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(applicationDidEnterBackground),
                                               name: UIApplication.didEnterBackgroundNotification,
                                               object: nil)
        
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(applicationWillEnterForeground),
                                               name: UIApplication.willEnterForegroundNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(applicationDidBecomeActive),
                                               name: UIApplication.didBecomeActiveNotification,
                                               object: nil)
        
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(applicationWillTerminate),
                                               name: UIApplication.willTerminateNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(didChangeContentSizeCategory),
                                               name: UIContentSizeCategory.didChangeNotification,
                                               object: nil)
        // AGENT-PLATFORM (Brief 0083, question 359)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(didReceiveMemoryWarning),
                                               name: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil)
    }
    
    @objc
    private func didReceiveMemoryWarning() {
        TimelineCaches.purge()
    }
    
    @objc
    private func didChangeContentSizeCategory() {
        AttributedStringBuilder.invalidateCaches()
        // AGENT-PLATFORM (1.0.4): the timeline's own caches (reserved sizes, pooled text views, formatted times) were
        // made at the old text size; the snapshot tests found rows drawn with what an earlier text size left there.
        TimelineCaches.purge()
    }
    
    @objc
    private func applicationWillTerminate() {
        MXLog.info("Application will terminate")
        Task { await pauseClientServices(isBackgroundTask: false) }
    }
    
    @objc
    private func applicationDidEnterBackground() {
        MXLog.info("Application did enter background")
        
        scheduleDelayedPauseServices()
        scheduleBackgroundAppRefresh()
        scheduleSearchBackfill()
    }
    
    @objc
    private func applicationWillResignActive() {
        MXLog.info("Application will resign active")
    }
    
    func scheduleDelayedPauseServices() { // AGENT-PLATFORM (1.0.4, multi-account iOS-3): `ClientServicesPausing`
        guard backgroundTask == nil else {
            return
        }
        
        backgroundTask = appMediator.beginBackgroundTask {
            MXLog.info("Background task is about to expire.")
            
            // We're intentionally strongly retaining self here to an EXC_BAD_ACCESS
            // `backgroundTask` will be eventually released in `endActiveBackgroundTask`
            // https://sentry.tools.element.io/organizations/element/issues/4477794/events/9cfd04e4d045440f87498809cf718de5/
            Task { @MainActor in
                await self.pauseClientServices(isBackgroundTask: true)
                self.endActiveBackgroundTask()
            }
        }
    }
    
    @objc
    private func applicationWillEnterForeground() {
        MXLog.info("Application will enter foreground")
        endActiveBackgroundTask()
        userSessionManager.restoreHiddenAccountsSyncPresence() // AGENT-PLATFORM (1.0.5)
        Task {
            await resumeClientServices()
        }
        // AGENT-PLATFORM: say which lock-screen decisions a killed launch left unanswered (defect 8 a); nothing is
        // sent again (AD49). A cold launch does it once the session is restored.
        reportUnansweredApprovalAttemptsOfLiveAccounts()
    }
    
    @objc
    private func applicationDidBecomeActive() {
        MXLog.info("Application did become active")
        
        // AGENT-PLATFORM: the icon badge is written by the NSE from the
        // homeserver's push count and by nothing else, so it survives
        // untouched after the user has read everything — the reported
        // "badge says 2, there is nothing unread" — until some later push
        // happens to carry a different number. Recompute from the room list
        // the moment the user looks at the phone, which is when a wrong
        // number is actually visible.
        // The accounts' counts come from their room lists (`NotificationService.attentionCount`).
        notificationManager.updateAppBadgeCount()
        if !appLockFlowCoordinator.appLockService.isEnabled { // AGENT-PLATFORM (1.0.5)
            checkAgeAtLaunch()
        }
    }
    
    private func endActiveBackgroundTask() {
        guard let backgroundTask else {
            return
        }
        
        MXLog.info("Ending background task.")
        appMediator.endBackgroundTask(backgroundTask)
        self.backgroundTask = nil
    }
}

// MARK: Background app refresh

private extension AppCoordinator {
    func registerBackgroundAppRefresh() {
        let result = BGTaskScheduler.shared.register(forTaskWithIdentifier: appSettings.backgroundAppRefreshTaskIdentifier, using: .main) { [weak self] task in
            guard let task = task as? BGAppRefreshTask else {
                MXLog.error("Invalid background app refresh configuration")
                return
            }
            
            Task {
                await self?.handleBackgroundAppRefresh(task)
            }
        }
        
        MXLog.info("Register background app refresh with result: \(result)")
    }
    
    func scheduleBackgroundAppRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: appSettings.backgroundAppRefreshTaskIdentifier)
        
        // We have other background tasks that keep the app alive
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30)
        
        do {
            try BGTaskScheduler.shared.submit(request)
            MXLog.info("Successfully scheduled background app refresh task")
        } catch {
            MXLog.error("Failed scheduling background app refresh with error :\(error)")
        }
    }
    
    func handleBackgroundAppRefresh(_ task: BGAppRefreshTask) async {
        MXLog.info("Started background app refresh")
        
        // This is important for the app to keep refreshing in the background
        scheduleBackgroundAppRefresh()
        
        // We have a lot of crashes stemming here which we previously believed were caused by pauseServices not being
        // async on the client proxy side. We have now realised that will likely not fix anything but we also noticed
        // this does not crash on the main thread, even though the whole AppCoordinator is on the Main actor. As such,
        // we hop onto the main actor explicitly before pausing.
        // https://sentry.tools.element.io/organizations/element/issues/4477794/
        // BGTask isn't annotated but is documented as thread-safe, with
        // setTaskCompleted(success:) being callable from any thread.
        nonisolated(unsafe) let task = task
        task.expirationHandler = { @Sendable [weak self] in
            MXLog.info("Background app refresh task is about to expire.")
            
            Task { @MainActor in
                await self?.pauseClientServices(isBackgroundTask: true)
                MXLog.info("Marking Background app refresh task as complete.")
                task.setTaskCompleted(success: true)
            }
        }
        
        await waitForSessionRestore()
        
        guard let userSession, !ageCheckService.isClosed else { // AGENT-PLATFORM (1.0.5)
            MXLog.info("Background app refresh: no user session, giving up.")
            task.setTaskCompleted(success: false)
            return
        }
        
        // AGENT-PLATFORM (1.0.5): beside the sync; asked for no sooner than any refresh, which is as soon as iOS lets it be.
        let owedRemovals = Task { await userSessionManager.sendOwedAssistantRemovals(within: .seconds(10)) }
        
        // Configure the background-refresh sync to carry set_presence=offline so it doesn't mark the
        // user online or idle. Note: If already online/idle then setting offline shouldn't override that.
        await userSessionManager.configurePresence(.offline, sendImmediately: false)
        
        await resumeClientServices()
        
        // Be a good citizen, run for a max of 10 SS responses or 10 seconds
        // An SS request will time out after 30 seconds if no new data is available
        backgroundRefreshSyncObserver = userSession.clientProxy
            .actionsPublisher
            .filter(\.isSyncUpdate)
            .collect(.byTimeOrCount(DispatchQueue.main, .seconds(10), 10))
            .sink { [weak self] _ in
                guard let self else { return }
                MXLog.info("Background app refresh finished")
                backgroundRefreshSyncObserver?.cancel()
                
                // Make sure we stop the sync loop, otherwise the ongoing request is immediately
                // handled the next time the app refreshes, which can trigger timeout failures.
                Task {
                    await owedRemovals.value // AGENT-PLATFORM (1.0.5): iOS suspends the app once the task is complete.
                    await self.pauseClientServices(isBackgroundTask: true)
                    MXLog.info("Marking Background app refresh task as complete.")
                    task.setTaskCompleted(success: true)
                }
            }
    }
    
    /// When iOS relaunches a terminated app for a background task, the session needs restoring before the task can run.
    private func waitForSessionRestore() async {
        // A background launch doesn't necessarily connect a scene, which is what normally calls `start()`.
        if stateMachine.state == .initial, !userSessionManager.userIDs.isEmpty {
            start()
        }
        
        for await isSessionRestored in isSessionRestoredSubject.timeout(.seconds(5), scheduler: DispatchQueue.main).values where isSessionRestored {
            return
        }
    }
}

// MARK: Search backfill

private extension AppCoordinator {
    func registerSearchBackfill() {
        let result = BGTaskScheduler.shared.register(forTaskWithIdentifier: appSettings.searchBackfillTaskIdentifier, using: .main) { [weak self] task in
            guard let task = task as? BGProcessingTask else {
                MXLog.error("Invalid search backfill configuration")
                return
            }
            
            Task {
                await self?.handleSearchBackfill(task)
            }
        }
        
        MXLog.info("Register search backfill with result: \(result)")
    }
    
    func scheduleSearchBackfill() {
        guard let userSession, userSession.userSettings.app.globalSearchEnabled else {
            return
        }
        
        let request = BGProcessingTaskRequest(identifier: appSettings.searchBackfillTaskIdentifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = true
        
        do {
            try BGTaskScheduler.shared.submit(request)
            MXLog.info("Successfully scheduled search backfill task")
        } catch {
            MXLog.error("Failed scheduling search backfill with error: \(error)")
        }
    }
    
    func handleSearchBackfill(_ task: BGProcessingTask) async {
        MXLog.info("Started search backfill task")
        
        await waitForSessionRestore()
        
        task.expirationHandler = { @Sendable [weak self] in
            MXLog.info("Search backfill task is about to expire.")
            Task { @MainActor in self?.userSessionManager.stopSearchBackfill() }
        }
        
        if !ageCheckService.isClosed { // AGENT-PLATFORM (1.0.5)
            userSessionManager.startSearchBackfill(strategy: .background)
        }
        
        // TaskHandle can't be awaited, so poll until every sweep finishes or is stopped on expiry.
        while userSessionManager.isSearchBackfillRunning {
            try? await Task.sleep(for: .seconds(1))
        }
        
        MXLog.info("Marking search backfill task as complete.")
        task.setTaskCompleted(success: true)
    }
}

private struct PendingInlineReplyDetails {
    let userID: String
    let roomID: String
    let threadRootEventID: String?
    let message: String
}

/// Shows the snow for as long as its developer option is enabled.
private struct SnowEffect: ViewModifier {
    let isEnabledPublisher: AnyPublisher<Bool, Never>
    
    @State private var isEnabled = false
    
    func body(content: Content) -> some View {
        content
            .particleEffect(isEnabled ? .snow : nil)
            .onReceive(isEnabledPublisher) { isEnabled = $0 }
    }
}

/// AGENT-PLATFORM (1.0.4, multi-account iOS-3): the app's way of pausing the client services in the background, which a
/// call back dropped because the person left uses too.
protocol ClientServicesPausing: AnyObject {
    func scheduleDelayedPauseServices()
}

extension AppCoordinator: ClientServicesPausing { }
