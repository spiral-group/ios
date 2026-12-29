//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import CallKit
import Combine
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
import os
import PushKit
@testable import Spiral
import SwiftUI
import Synchronization
import Testing

@MainActor
// swiftlint:disable:next type_body_length
struct UserSessionFlowCoordinatorTests {
    private var userSessionFlowCoordinator: UserSessionFlowCoordinator!
    private var appMediator: AppMediatorMock! // AGENT-PLATFORM (1.0.5): what the app's state is.
    private var rootCoordinator: NavigationRootCoordinator!
    private let userIndicatorController: UserIndicatorControllerMock
    private let clientProxy: ClientProxyMock
    private let userSession: UserSessionMock
    private let callKitService: CallKitServiceMock
    private let stateMachineFactory = PublishedStateMachineFactory()
    private let timelineControllerFactory = TimelineControllerFactoryMock(.init())
    private let recents = IsolatedRecents() // AGENT-PLATFORM (1.0.4)
    private let mainWindow = SizeClassWindow()
    
    private let networkReachabilitySubject: CurrentValueSubject<NetworkMonitorReachability, Never> = .init(.reachable)
    private let homeserverReachabilitySubject: CurrentValueSubject<HomeserverReachability, Never> = .init(.reachable)
    private let loadingStateSubject: CurrentValueSubject<ClientProxyLoadingState, Never> = .init(.notLoading)
    /// Settings is the last tab, and a tab's root.
    private var settingsStack: NavigationStackCoordinator? {
        tabCoordinator?.tabCoordinators.last as? NavigationStackCoordinator
    }
    
    private var tabCoordinator: NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab>? {
        rootCoordinator?.rootCoordinator as? NavigationTabCoordinator
    }
    
    private var chatsSplitCoordinator: NavigationSplitCoordinator? {
        tabCoordinator?.tabCoordinators.first as? NavigationSplitCoordinator
    }
    
    private var detailCoordinator: CoordinatorProtocol? {
        chatsSplitCoordinator?.detailCoordinator
    }
    
    private var detailNavigationStack: NavigationStackCoordinator? {
        detailCoordinator as? NavigationStackCoordinator
    }
    
    init() async throws {
        let clientProxy = ClientProxyMock(.init(userID: "hi@bob", roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(.mockRooms)))))
        clientProxy.homeserverReachabilityPublisher = homeserverReachabilitySubject.asCurrentValuePublisher()
        clientProxy.loadingStatePublisher = loadingStateSubject.asCurrentValuePublisher()
        // A join screen opened by a test that didn't stub the preview reads it as private, instead of crashing the
        // test host on the mock's unset return value (the owner DM re-invite tests open join screens).
        clientProxy.roomPreviewForIdentifierViaReturnValue = .failure(.roomPreviewIsPrivate)
        self.clientProxy = clientProxy
        let callKitService = CallKitServiceMock(.init())
        self.callKitService = callKitService
        
        userIndicatorController = UserIndicatorControllerMock()
        
        userSession = UserSessionMock(.init(clientProxy: clientProxy))
        
        startCoordinator(callKitService: callKitService)
    }
    
    /// A fresh coordinator over `callKitService`: the mock, or a real service
    /// for the call paths whose state lives in it.
    private mutating func startCoordinator(callKitService: CallKitServiceProtocol, signInCover: CoordinatorProtocol? = nil,
                                           signInCoverTimeout: TimeInterval = 3,
                                           hasSeveralAccounts: Bool = false, // AGENT-PLATFORM (1.0.5)
                                           startsChatsFirst: Bool = false, // AGENT-PLATFORM (1.0.5)
                                           chatsFirstTimeout: Duration = .seconds(60), // AGENT-PLATFORM (1.0.5)
                                           chatsFramesTimeout: Duration = .milliseconds(100), // AGENT-PLATFORM (1.0.5)
                                           lock: UIWindow? = nil, // AGENT-PLATFORM (1.0.5): the app lock's window
                                           configureSettings: (AppSettings) -> Void = { _ in }) {
        rootCoordinator = NavigationRootCoordinator()
        rootCoordinator.setCoverCoordinator(signInCover) // AGENT-PLATFORM (1.0.3): the logo the OAuth sign-in leaves.
        
        let networkMonitor = NetworkMonitorMock(.init())
        networkMonitor.reachabilityPublisher = networkReachabilitySubject.asCurrentValuePublisher()
        let appMediator = AppMediatorMock(.init())
        self.appMediator = appMediator // AGENT-PLATFORM (1.0.5)
        appMediator.networkMonitor = networkMonitor
        (appMediator.windowManager as? WindowManagerMock)?.mainWindow = mainWindow
        (appMediator.windowManager as? WindowManagerMock)?.alternateWindow = lock
        
        configureSettings(userSession.userSettings.app)
        
        let flowParameters = CommonFlowParameters(userSession: userSession,
                                                  availableSessionsPublisher: .init([.init(userSession: userSession)]),
                                                  bugReportService: BugReportServiceMock(.init()),
                                                  callKitService: callKitService,
                                                  timelineControllerFactory: timelineControllerFactory,
                                                  emojiProvider: EmojiProvider(userSettings: userSession.userSettings),
                                                  linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                                  appMediator: appMediator,
                                                  analytics: AnalyticsServiceMock(.init()),
                                                  userIndicatorController: userIndicatorController,
                                                  stateMachineFactory: stateMachineFactory,
                                                  signOutDeletedAccount: { _ in }, // AGENT-PLATFORM (1.0.4 R1)
                                                  hasSeveralAccounts: { hasSeveralAccounts }) // AGENT-PLATFORM (1.0.5)
        
        userSessionFlowCoordinator = UserSessionFlowCoordinator(isNewLogin: false,
                                                                startsChatsFirst: startsChatsFirst, // AGENT-PLATFORM (1.0.5)
                                                                navigationRootCoordinator: rootCoordinator,
                                                                appLockService: AppLockServiceMock(),
                                                                flowParameters: flowParameters)
        userSessionFlowCoordinator.signInCoverTimeout = signInCoverTimeout // AGENT-PLATFORM (1.0.3)
        userSessionFlowCoordinator.chatsFirstTimeout = chatsFirstTimeout // AGENT-PLATFORM (1.0.5)
        userSessionFlowCoordinator.chatsFramesTimeout = chatsFramesTimeout // AGENT-PLATFORM (1.0.5)
        // AGENT-PLATFORM (1.0.5): whoever is asked agrees; the tests of the question put somebody else in place.
        askBeforeCalls { true }
        
        userSessionFlowCoordinator.start()
    }
    
    // MARK: Navigation
    
    @Test("The flow starts on the room list without a room")
    func initialState() {
        #expect(chatsSplitCoordinator != nil)
        #expect(detailCoordinator == nil)
    }
    
    @Test("The settings route presents the settings screen")
    mutating func settingsPresentation() async throws {
        try await process(route: .settings)
        #expect(tabCoordinator?.selectedTab == .settings)
        #expect(settingsStack?.rootCoordinator is SettingsScreenCoordinator)
    }
    
    /// AGENT-PLATFORM (DEBT B10): a notification tap under the Link new device sheet opened the room behind it.
    @Test
    mutating func aRouteToAnotherTabClosesTheSheetOverSettings() async throws {
        try await process(route: .settings)
        let linkNewDevice = NavigationStackCoordinator()
        linkNewDevice.setRootCoordinator(BlankFormCoordinator())
        try #require(settingsStack).setSheetCoordinator(linkNewDevice)
        
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        
        #expect(tabCoordinator?.selectedTab == .chats)
        #expect(settingsStack?.sheetCoordinator == nil)
        
        try #require(settingsStack).setSheetCoordinator(linkNewDevice)
        try await process(route: .feedPost(postID: "1"))
        #expect(tabCoordinator?.selectedTab == .feed)
        #expect(settingsStack?.sheetCoordinator == nil)
    }
    
    /// AGENT-PLATFORM (DEBT B10): a route keeps what a call keeps, a recovery key being noted down, say.
    @Test
    mutating func aRouteToAnotherTabKeepsTheSheetsTheirPersonCantSwipeAway() async throws {
        try await process(route: .settings)
        let keyStack = NavigationStackCoordinator()
        keyStack.setRootCoordinator(SwipeRefusingScreen())
        try #require(settingsStack).setSheetCoordinator(keyStack)
        
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        
        #expect(settingsStack?.sheetCoordinator === keyStack)
    }
    
    // AGENT-PLATFORM (decisions 150, 187): «Open Settings» lands on Privacy,
    // whose first row is the AI consent toggle.
    @Test
    mutating func aiConsentRouteOpensPrivacy() async throws {
        try await process(route: .aiConsentSettings)
        #expect(tabCoordinator?.selectedTab == .settings)
        let stack = try #require(settingsStack)
        #expect(stack.rootCoordinator is SettingsScreenCoordinator)
        #expect(stack.stackCoordinators.last is ModerationAndSafetySettingsScreenCoordinator)
    }
    
    /// AGENT-PLATFORM (1.0.5, Brief 0088): a number confirmed by a link from outside opens the page that says how it went.
    @Test
    mutating func thePhoneNumbersRouteOpensItsPage() async throws {
        userSession.contacts = .mock(number: .missing(isReconfirmNeeded: false))
        try await process(route: .phoneNumberSettings)
        #expect(tabCoordinator?.selectedTab == .settings)
        #expect(settingsStack?.stackCoordinators.last is PhoneNumberScreenCoordinator)
        try await process(route: .phoneNumberSettings)
        #expect(settingsStack?.stackCoordinators.count == 1, "one page, however many come back")
    }
    
    // AGENT-PLATFORM (1.0.5, Q9): upstream 26.12.3's confirmation sheet, where Spiral had an alert, in decision 187's
    // words: «Sign out?», not upstream's «Remove this device from your account?».
    @Test("With another verified device the sign-out asks on upstream's confirmation sheet, saying «Sign out»")
    func signOutConfirmationSaysSignOut() async throws {
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(true)
        await userSessionFlowCoordinator.runLogoutFlow()
        
        #expect(rootCoordinator.alertInfo == nil)
        let viewState = try #require(signOutSheetViewModel()).context.viewState
        #expect(viewState.mode == .confirmationOnly)
        #expect(viewState.title == UntranslatedL10n.screenSignoutConfirmationDialogTitleSpiral)
        #expect(viewState.subtitle == UntranslatedL10n.screenSignoutConfirmationDialogContentSpiral)
        #expect(viewState.signOutButtonTitle == UntranslatedL10n.screenSignoutConfirmationDialogSubmitSpiral)
        #expect(!viewState.mode.showsCloseButton)
    }
    
    // AGENT-PLATFORM (1.0.5, Q9)
    @Test("The confirmation sheet's «Sign out» signs out, and Cancel closes it")
    func confirmationSheetButtons() async throws {
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(true)
        let flow = try #require(userSessionFlowCoordinator)
        var actions: [UserSessionFlowCoordinatorAction] = []
        let cancellable = flow.actionsPublisher.sink { actions.append($0) }
        defer { cancellable.cancel() }
        
        await flow.runLogoutFlow()
        try #require(signOutSheetViewModel()).context.send(viewAction: .cancel)
        #expect(tabCoordinator?.sheetCoordinator == nil)
        #expect(actions.isEmpty)
        
        await flow.runLogoutFlow()
        try #require(signOutSheetViewModel()).context.send(viewAction: .logout)
        guard actions.count == 1, case .logout = actions.first else {
            Issue.record("Expected a logout, got \(actions)")
            return
        }
    }
    
    // AGENT-PLATFORM (1.0.5)
    @Test("A sign-out called off closes its sheet, and no other")
    func aCancelledSignOutClosesItsSheet() async throws {
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(true)
        let flow = try #require(userSessionFlowCoordinator)
        await flow.runLogoutFlow()
        #expect(signOutSheetViewModel() != nil)
        
        flow.signOutWasCancelled()
        #expect(tabCoordinator?.sheetCoordinator == nil)
        
        let anotherSheet = NavigationStackCoordinator()
        tabCoordinator?.setSheetCoordinator(anotherSheet)
        flow.signOutWasCancelled()
        #expect(tabCoordinator?.sheetCoordinator === anotherSheet)
    }
    
    // AGENT-PLATFORM (decision 187): upstream's key backup warning, with the «Sign out» button. Without recovery,
    // upstream's 26.11 flow shows the sign-out screen instead of an alert.
    @Test
    func signingOutTheLastDeviceWithoutKeyBackupWarnsAndSaysSignOut() async throws {
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(false)
        clientProxy.secureBackupController = SecureBackupControllerMock(.init(recoveryState: .enabled, keyBackupState: .unknown))
        await userSessionFlowCoordinator.runLogoutFlow()
        
        let alert = try #require(rootCoordinator.alertInfo)
        #expect(alert.title == L10n.screenSignoutKeyBackupDisabledTitle)
        #expect(alert.primaryButton.title == UntranslatedL10n.screenSignoutConfirmationDialogSubmitSpiral)
    }

    // AGENT-PLATFORM (1.0.5): with the key backup off, the one sign-out that is still an alert (Q9).
    @Test("The sign-out alert's first line names the account when the phone has another")
    mutating func signOutAlertNamesTheAccount() async {
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(false)
        clientProxy.secureBackupController = SecureBackupControllerMock(.init(recoveryState: .enabled, keyBackupState: .unknown))
        let message = L10n.screenSignoutKeyBackupDisabledSubtitle
        
        await userSessionFlowCoordinator.runLogoutFlow()
        #expect(rootCoordinator.alertInfo?.message == message)
        
        startCoordinator(callKitService: callKitService, hasSeveralAccounts: true)
        await userSessionFlowCoordinator.runLogoutFlow()
        #expect(rootCoordinator.alertInfo?.message == "\u{2068}User display name\u{2069} (hi@bob)\n\n" + message)
    }
    
    @Test("Without a display name the sign-out alert's first line is the address alone", arguments: [nil, "  "])
    func signOutAlertWithoutADisplayName(displayName: String?) {
        let account = UserProfile(userID: "@oksana:spiral.md", displayName: displayName)
        #expect(account.signOutAlertMessage("Sign in again.", namesAccount: true) == "@oksana:spiral.md\n\nSign in again.")
        #expect(account.signOutAlertMessage("Sign in again.", namesAccount: false) == "Sign in again.")
    }

    // AGENT-PLATFORM (1.0.5): with the recovery key to save, and (Q9) with another verified device.
    @Test("The sign-out sheet names the account when the phone has another", arguments: [false, true], [false, true])
    mutating func signOutSheetNamesTheAccount(hasAnotherAccount: Bool, hasOtherVerifiedDevice: Bool) async throws {
        startCoordinator(callKitService: callKitService, hasSeveralAccounts: hasAnotherAccount)
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(hasOtherVerifiedDevice)
        clientProxy.secureBackupController = SecureBackupControllerMock(.init(recoveryState: .enabled, keyBackupState: .enabled))
        
        await userSessionFlowCoordinator.runLogoutFlow()
        
        let viewState = try #require(signOutSheetViewModel()).context.viewState
        #expect(viewState.mode == (hasOtherVerifiedDevice ? .confirmationOnly : .saveRecoveryKey))
        #expect(viewState.account?.id == (hasAnotherAccount ? "hi@bob" : nil))
    }
    
    /// The view model of the sign-out sheet on the tab bar, if it shows.
    private func signOutSheetViewModel() -> SecureBackupLogoutConfirmationScreenViewModel? {
        let sheet = tabCoordinator?.sheetCoordinator as? NavigationStackCoordinator
        let screen = sheet?.rootCoordinator as? SecureBackupLogoutConfirmationScreenCoordinator
        return screen.flatMap { Mirror(reflecting: $0).descendant("viewModel") as? SecureBackupLogoutConfirmationScreenViewModel }
    }

    // AGENT-PLATFORM (1.0.4): the root is shared by every account's flow, so a prompt shown after a switch is over the
    // account switched to, and its «Sign out» would sign that one out.
    @Test("A switch while the sign-out checks for other devices shows no prompt over the account switched to")
    func aSwitchDuringTheSignOutCheckShowsNoPrompt() async throws {
        let (checkAnswered, answerCheck) = AsyncStream<Void>.makeStream()
        clientProxy.hasDevicesToVerifyAgainstClosure = {
            for await _ in checkAnswered {
                break
            }
            return .success(true)
        }
        let flow = try #require(userSessionFlowCoordinator)
        var actions: [UserSessionFlowCoordinatorAction] = []
        let cancellable = flow.actionsPublisher.sink { actions.append($0) }
        defer { cancellable.cancel() }

        let logoutFlow = Task { await flow.runLogoutFlow() }
        for _ in 0..<300 where !clientProxy.hasDevicesToVerifyAgainstCalled {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(clientProxy.hasDevicesToVerifyAgainstCalled)
        flow.stopShowingAccount() // What a switch to another account does to this flow.
        answerCheck.yield()
        await logoutFlow.value

        #expect(rootCoordinator.alertInfo == nil, "the sign-out prompt showed over the account switched to")
        #expect(tabCoordinator?.sheetCoordinator == nil, "the sign-out sheet showed after the switch") // AGENT-PLATFORM (1.0.5, Q9)
        #expect(actions.isEmpty)
    }

    // AGENT-PLATFORM (1.0.4): the root is shared, so a stop takes away only the alert this flow put there.
    @Test("A flow's stop leaves an alert it didn't show on the shared root")
    func stopLeavesAnotherFlowsAlert() async throws {
        // AGENT-PLATFORM (1.0.5, Q9): the key backup's warning, the sign-out that is still an alert.
        clientProxy.hasDevicesToVerifyAgainstReturnValue = .success(false)
        clientProxy.secureBackupController = SecureBackupControllerMock(.init(recoveryState: .enabled, keyBackupState: .unknown))
        await userSessionFlowCoordinator.runLogoutFlow()
        try #require(rootCoordinator.alertInfo != nil)
        let othersAlertID = UUID()
        rootCoordinator.alertInfo = .init(id: othersAlertID)
        
        userSessionFlowCoordinator.stopShowingAccount()
        
        #expect(rootCoordinator.alertInfo?.id == othersAlertID)
    }
    
    @Test("The room route presents the room")
    mutating func roomPresentation() async throws {
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
    }
    
    @Test
    mutating func roomPresentationLeavesTheSettingsTab() async throws {
        try await process(route: .settings)
        #expect(tabCoordinator?.selectedTab == .settings)
        #expect(settingsStack?.rootCoordinator is SettingsScreenCoordinator)
        #expect(detailCoordinator == nil)
        
        try await process(route: .room(roomID: "1", via: []),
                          expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        #expect(tabCoordinator?.selectedTab == .chats)
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
    }
    
    @Test("The child room route pushes the room above the current one")
    mutating func childRoomPresentation() async throws {
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let detailNavigationStack = try #require(detailNavigationStack, "There must be a navigation stack.")
        #expect(detailNavigationStack.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
        
        let deferred = deferFulfillment(detailNavigationStack.observe(\.stackCoordinators.count)) { $0 == 1 }
        try await process(route: .childRoom(roomID: "2", via: []))
        try await deferred.fulfill()
        #expect(detailNavigationStack.rootCoordinator is RoomScreenCoordinator)
        #expect(detailCoordinator != nil)
        #expect(detailNavigationStack.stackCoordinators.count == 1)
        #expect(detailNavigationStack.stackCoordinators.first is RoomScreenCoordinator)
    }
    
    @Test("A chat's own messages drop no banner while it is on the screen, a thread's and another chat's do")
    mutating func theChatOnScreenIsKnown() async throws {
        startWithOnboardingDone()
        #expect(!isDisplaying("1"))
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        #expect(isDisplaying("1"))
        #expect(!isDisplaying("1", thread: "$thread"))
        #expect(!isDisplaying("2"))
    }
    
    @Test("A thread on the screen quiets itself alone, and its chat again once it closes")
    mutating func theThreadOnScreenIsKnown() async throws {
        startWithOnboardingDone()
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let stack = try #require(detailNavigationStack)
        let opened = deferFulfillment(stack.observe(\.stackCoordinators.count)) { $0 == 1 }
        try await process(route: .thread(roomID: "1", threadRootEventID: "$thread", focusEventID: nil))
        try await opened.fulfill()
        #expect(stack.stackCoordinators.last is ThreadTimelineScreenCoordinator)
        #expect(isDisplaying("1", thread: "$thread"))
        #expect(!isDisplaying("1", thread: "$another"))
        #expect(!isDisplaying("1"))
        
        stack.pop()
        #expect(isDisplaying("1"), "the chat under it is on the screen again")
        #expect(!isDisplaying("1", thread: "$thread"))
        
        tabCoordinator?.selectedTab = .settings
        #expect(!isDisplaying("1"))
    }
    
    private func isDisplaying(_ roomID: String, thread: String? = nil) -> Bool {
        userSessionFlowCoordinator.isDisplayingRoomScreen(withRoomID: roomID, threadRootEventID: thread)
    }
    
    @Test("Sharing media to a room opens the room with an upload preview")
    mutating func shareMediaRouteWithRoom() async throws {
        try await process(route: .event(eventID: "1", roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(tabCoordinator?.sheetCoordinator == nil)
        #expect(chatsSplitCoordinator?.sheetCoordinator == nil)
        
        let sharePayload: ShareExtensionPayload = .mediaFiles(roomID: "2", mediaFiles: [.init(url: .picturesDirectory, suggestedName: nil)])
        try await process(route: .share(sharePayload),
                          expectedChatsState: .roomList(detailState: .room(roomID: "2")))
        
        let splitCoordinator = try #require(chatsSplitCoordinator)
        let deferredSheet = deferFulfillment(splitCoordinator.observe(\.sheetCoordinatorID)) { $0 != nil }
        try await deferredSheet.fulfill()
        
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(tabCoordinator?.sheetCoordinator == nil)
        #expect(splitCoordinator.sheetCoordinator is MediaUploadPreviewScreenCoordinator)
    }
    
    @Test("Sharing text to a room opens the room without an upload preview")
    mutating func shareTextRouteWithRoom() async throws {
        try await process(route: .event(eventID: "1", roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(tabCoordinator?.sheetCoordinator == nil)
        #expect(chatsSplitCoordinator?.sheetCoordinator == nil)
        
        let sharePayload: ShareExtensionPayload = .text(roomID: "2", text: "Important text")
        try await process(route: .share(sharePayload),
                          expectedChatsState: .roomList(detailState: .room(roomID: "2")))
        
        #expect(detailNavigationStack?.rootCoordinator is RoomScreenCoordinator)
        #expect(tabCoordinator?.sheetCoordinator == nil)
        #expect(chatsSplitCoordinator?.sheetCoordinator == nil, "The media upload sheet shouldn't be shown when sharing text.")
    }
    
    // MARK: Search (AGENT-PLATFORM, Brief 0083)
    
    @Test
    func openingASearchResultBesideChatsClosesSearch() async throws {
        mainWindow.horizontalSizeClass = .regular
        let search = try #require(userSessionFlowCoordinator.searchScreenCoordinator)
        search.presentSearch()
        search.context.searchQuery = "Room"
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "1")) }
        search.context.send(viewAction: .selectRoom(roomID: "1"))
        try await deferred.fulfill()
        
        #expect(!search.context.isSearchPresented)
        #expect(search.context.searchQuery.isEmpty)
    }
    
    @Test
    func openingAMessageResultBesideChatsClosesSearch() async throws {
        mainWindow.horizontalSizeClass = .regular
        let search = try #require(userSessionFlowCoordinator.searchScreenCoordinator)
        search.presentSearch()
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "1")) }
        search.context.send(viewAction: .selectMessage(roomID: "1", eventID: "$event"))
        try await deferred.fulfill()
        
        #expect(!search.context.isSearchPresented)
    }
    
    /// AGENT-PLATFORM (1.0.5): over Chats the room was pushed while the field's dismissal ran, and UIKit dropped the
    /// push: no room, the row selected, a second tap did nothing. The room now waits for the dismissal to finish.
    @Test
    func openingASearchResultOverChatsWaitsForSearchToClose() async throws {
        mainWindow.horizontalSizeClass = .compact
        let search = try #require(userSessionFlowCoordinator.searchScreenCoordinator)
        search.presentSearch()
        search.context.searchQuery = "Room"
        
        let noRoomYet = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { state in
            if case .roomList(detailState: .room?) = state { true } else { false }
        }
        search.context.send(viewAction: .selectRoom(roomID: "1"))
        try await noRoomYet.fulfill()
        
        #expect(!search.context.isSearchPresented, "Search closes at the tap.")
        #expect(search.context.searchQuery.isEmpty)
        
        let room = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "1")) }
        search.context.send(viewAction: .searchClosed)
        try await room.fulfill()
    }
    
    @Test
    func openingAMessageResultOverChatsWaitsForSearchToClose() async throws {
        mainWindow.horizontalSizeClass = .compact
        let search = try #require(userSessionFlowCoordinator.searchScreenCoordinator)
        search.presentSearch()
        
        let noRoomYet = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { state in
            if case .roomList(detailState: .room?) = state { true } else { false }
        }
        search.context.send(viewAction: .selectMessage(roomID: "1", eventID: "$event"))
        try await noRoomYet.fulfill()
        #expect(!search.context.isSearchPresented)
        
        let room = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "1")) }
        search.context.send(viewAction: .searchClosed)
        try await room.fulfill()
    }
    
    /// A second close after the waiting room was delivered opens nothing more.
    @Test
    func aSecondCloseAfterTheRoomOpenedOpensNothingMore() async throws {
        mainWindow.horizontalSizeClass = .compact
        let search = try #require(userSessionFlowCoordinator.searchScreenCoordinator)
        search.presentSearch()
        search.context.send(viewAction: .selectRoom(roomID: "1"))
        let room = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "1")) }
        search.context.send(viewAction: .searchClosed)
        try await room.fulfill()
        
        let nothingMore = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { _ in true }
        search.context.send(viewAction: .searchClosed)
        try await nothingMore.fulfill()
    }
    
    /// Close on a fresh search, with no result tapped: the search closes and its finished dismissal opens nothing.
    @Test
    func cancellingAFreshSearchOpensNothing() async throws {
        mainWindow.horizontalSizeClass = .compact
        let search = try #require(userSessionFlowCoordinator.searchScreenCoordinator)
        search.presentSearch()
        
        let nothing = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { _ in true }
        search.context.send(viewAction: .cancel)
        search.context.send(viewAction: .searchClosed)
        try await nothing.fulfill()
        
        #expect(!search.context.isSearchPresented)
    }
    
    /// A route that comes while a result's room waits (a notification, a link) wins: the waiting room never opens over it.
    @Test
    func aRouteDuringTheCloseWinsOverTheWaitingRoom() async throws {
        mainWindow.horizontalSizeClass = .compact
        let search = try #require(userSessionFlowCoordinator.searchScreenCoordinator)
        search.presentSearch()
        search.context.send(viewAction: .selectRoom(roomID: "1"))
        
        try await process(route: .room(roomID: "2", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "2")))
        
        let noWaitingRoom = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { state in
            if case .roomList(detailState: .room(roomID: "1")?) = state { true } else { false }
        }
        search.context.send(viewAction: .searchClosed)
        try await noWaitingRoom.fulfill()
    }
    
    /// ⌘K while a result's room waits asks for search again: search stays and that room doesn't open.
    @Test
    func askingForSearchAgainDropsTheRoomWaitingForIt() async throws {
        mainWindow.horizontalSizeClass = .compact
        let search = try #require(userSessionFlowCoordinator.searchScreenCoordinator)
        search.presentSearch()
        search.context.send(viewAction: .selectRoom(roomID: "1"))
        
        search.presentSearch()
        let noRoom = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { state in
            if case .roomList(detailState: .room?) = state { true } else { false }
        }
        search.context.send(viewAction: .searchClosed)
        try await noRoom.fulfill()
        
        #expect(search.context.isSearchPresented)
    }
    
    @Test
    func askingForAHiddenSearchKeepsTheFieldsFocus() throws {
        let search = try #require(userSessionFlowCoordinator.searchScreenCoordinator)
        search.presentSearch()
        search.context.isFieldReturning = true
        
        search.presentSearch()
        
        #expect(!search.context.isFieldReturning)
    }
    
    @Test
    mutating func searchInCompactWidthClearsTheRoomCoveringChats() async throws {
        mainWindow.horizontalSizeClass = .compact
        let search = try #require(userSessionFlowCoordinator.searchScreenCoordinator)
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        
        try await process(route: .search, expectedChatsState: .roomList(detailState: nil))
        
        try await waitFor { detailCoordinator == nil }
        #expect(tabCoordinator?.selectedTab == .chats)
        #expect(search.context.isSearchPresented)
    }
    
    @Test
    mutating func searchInRegularWidthKeepsTheRoomBesideChats() async throws {
        mainWindow.horizontalSizeClass = .regular
        let search = try #require(userSessionFlowCoordinator.searchScreenCoordinator)
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        
        try await process(route: .search)
        
        #expect(detailCoordinator != nil)
        #expect(search.context.isSearchPresented)
    }
    
    /// AGENT-PLATFORM (1.0.5): ⌘F under a modal kept above the tabs (a recovery key, say) opens nothing, in either width.
    @Test(arguments: [false, true])
    mutating func searchIsIgnoredUnderAKeptModal(isRegularWidth: Bool) async throws {
        mainWindow.horizontalSizeClass = isRegularWidth ? .regular : .compact
        let search = try #require(userSessionFlowCoordinator.searchScreenCoordinator)
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let keyStack = NavigationStackCoordinator()
        keyStack.setRootCoordinator(SwipeRefusingScreen())
        try #require(chatsSplitCoordinator).setSheetCoordinator(keyStack)
        
        userSessionFlowCoordinator.handleAppRoute(.search, animated: true)
        try await Task.sleep(for: .milliseconds(100))
        
        #expect(!search.context.isSearchPresented)
        #expect(detailCoordinator != nil, "the chat stays")
        #expect(chatsSplitCoordinator?.sheetCoordinator === keyStack)
    }
    
    /// AGENT-PLATFORM (1.0.5): a Chats route waiting for the chats' kept sheet is dropped by a newer route to another
    /// tab; otherwise the profile would open on Chats, over the chat, once the sheet closed.
    @Test
    mutating func aRouteToAnotherTabDropsTheChatsRouteWaitingForTheKeptSheet() async throws {
        let flow = try #require(userSessionFlowCoordinator)
        let chatsState = try #require(Mirror(reflecting: flow).descendant("chatsTabFlowCoordinator", "stateMachine") as? ChatsTabFlowCoordinatorStateMachine)
        chatsState.processEvent(.feedbackScreen)
        try await waitFor { chatsSplitCoordinator?.sheetCoordinator != nil }
        
        flow.handleAppRoute(.userProfile(userID: "@alice:matrix.org"), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(chatsState.state == .feedbackScreen(detailState: nil), "the profile waits for the form")
        
        try await process(route: .feedPost(postID: "1"))
        #expect(tabCoordinator?.selectedTab == .feed)
        try #require(chatsSplitCoordinator).setSheetCoordinator(nil)
        try await Task.sleep(for: .milliseconds(500))
        
        #expect(chatsState.state == .roomList(detailState: nil), "the stale profile route didn't run")
        #expect(tabCoordinator?.selectedTab == .feed)
    }
    
    /// AGENT-PLATFORM (1.0.5): a route waiting for a sheet the open chat keeps (Report a message, the identity review on
    /// its recovery key) is dropped by a newer route to another tab: the chat and its sheet stay as they were once it
    /// closes.
    @Test
    mutating func aRouteToAnotherTabDropsTheRouteWaitingForAChatsKeptSheet() async throws {
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let chat = detailNavigationStack?.rootCoordinator
        let keptSheet = NavigationStackCoordinator()
        keptSheet.setRootCoordinator(SwipeRefusingScreen())
        try #require(detailNavigationStack).setSheetCoordinator(keptSheet) // the room flow's, through its stack
        
        userSessionFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(chatsSplitCoordinator?.sheetCoordinator === keptSheet, "the route closed the chat's sheet")
        #expect(detailNavigationStack?.rootCoordinator === chat, "the route replaced the chat under its sheet")
        
        try await process(route: .feedPost(postID: "1"))
        #expect(tabCoordinator?.selectedTab == .feed)
        try #require(chatsSplitCoordinator).setSheetCoordinator(nil)
        try await Task.sleep(for: .milliseconds(500))
        
        #expect(detailNavigationStack?.rootCoordinator === chat, "the stale chat route ran")
        #expect(tabCoordinator?.selectedTab == .feed)
    }
    
    /// AGENT-PLATFORM (1.0.5): a ring may be declined or missed: the route waiting for the chat's kept sheet keeps
    /// waiting through it, and runs once the sheet closes.
    @Test
    mutating func aDeclinedRingLeavesTheRouteWaitingForTheChatsKeptSheet() async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        let gate = LookupGate()
        gate.open()
        startWithAIConsentRead(needsDecision: false, gate: gate)
        try await Task.sleep(for: .milliseconds(50)) // the consent read's task
        userSession.agentPlatformService = nil
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let keptSheet = NavigationStackCoordinator()
        keptSheet.setRootCoordinator(SwipeRefusingScreen())
        try #require(detailNavigationStack).setSheetCoordinator(keptSheet)
        userSessionFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        
        ringActions.send(.startInAppRinging(roomID: "3", callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true,
                                            rtcNotificationID: nil, receiverID: clientProxy.userID))
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        let incoming = try #require(tabCoordinator?.fullScreenCoverCoordinator as? NativeCallIncomingScreenCoordinator)
        incoming.send(.decline)
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator == nil }
        #expect(chatsSplitCoordinator?.sheetCoordinator === keptSheet)
        
        let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "2")) }
        try #require(chatsSplitCoordinator).setSheetCoordinator(nil)
        try await deferred.fulfill()
    }
    
    /// AGENT-PLATFORM (1.0.5): an answered ring brings the call screen up full screen over the chat's kept sheet; the
    /// route that waited for the sheet is dropped, so the sheet's close doesn't send the call to its bar.
    @Test
    mutating func anAnsweredRingDropsTheRouteWaitingForTheChatsKeptSheet() async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        callKitService.isAcceptedRingLiveForRoomIDReturnValue = true
        let gate = LookupGate()
        gate.open()
        startWithAIConsentRead(needsDecision: false, gate: gate)
        try await Task.sleep(for: .milliseconds(50)) // the consent read's task
        userSession.agentPlatformService = nil
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let chat = detailNavigationStack?.rootCoordinator
        let keptSheet = NavigationStackCoordinator()
        keptSheet.setRootCoordinator(SwipeRefusingScreen())
        try #require(detailNavigationStack).setSheetCoordinator(keptSheet)
        userSessionFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        ringActions.send(.startInAppRinging(roomID: "3", callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true,
                                            rtcNotificationID: nil, receiverID: clientProxy.userID))
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        let incoming = try #require(tabCoordinator?.fullScreenCoverCoordinator as? NativeCallIncomingScreenCoordinator)
        incoming.send(.accept)
        _ = try await waitForCallScreen(roomID: "3")
        #expect(chatsSplitCoordinator?.sheetCoordinator === keptSheet, "the call closed the chat's kept sheet")
        
        try #require(chatsSplitCoordinator).setSheetCoordinator(nil)
        try await Task.sleep(for: .milliseconds(500))
        #expect(detailNavigationStack?.rootCoordinator === chat, "the route that waited ran after the call")
        #expect(tabCoordinator?.overlayPresentationMode == .fullScreen, "the call went to its bar")
    }
    
    /// AGENT-PLATFORM (1.0.5): a stopped flow (a switch to another account, for its call or push) opens no chat that
    /// waited, even once its kept sheet is gone.
    @Test
    mutating func aStoppedFlowRunsNoRouteThatWaitedForAKeptSheet() async throws {
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let keptSheet = NavigationStackCoordinator()
        keptSheet.setRootCoordinator(SwipeRefusingScreen())
        try #require(detailNavigationStack).setSheetCoordinator(keptSheet)
        userSessionFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        let split = try #require(chatsSplitCoordinator)
        
        userSessionFlowCoordinator.stopShowingAccount()
        let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(600)) { $0 == .roomList(detailState: .room(roomID: "2")) }
        split.setSheetCoordinator(nil)
        try await failure.fulfill()
    }
    
    /// AGENT-PLATFORM (1.0.5, hardening): a sign-out, a remote one included, stops the flow; a route on its way then
    /// opens nothing in it: one its kept sheet's close released a moment before, or an alias still resolving. The
    /// released route (`isAlias: false`) is a regression test: it passes on `main` too, where `stop` already drops it.
    @Test("A flow that stops runs no route on its way: one a kept sheet just released, or an alias still resolving",
          arguments: [false, true])
    mutating func aStoppedFlowRunsNoRouteOnItsWay(isAlias: Bool) async throws {
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let aliasGate = LookupGate()
        if isAlias {
            clientProxy.resolveRoomAliasClosure = { _ in
                await aliasGate.wait()
                return .success(.init(roomId: "2", servers: []))
            }
            userSessionFlowCoordinator.handleAppRoute(.roomAlias("#two:matrix.org"), animated: true)
        } else {
            let keptSheet = NavigationStackCoordinator()
            keptSheet.setRootCoordinator(SwipeRefusingScreen())
            try #require(detailNavigationStack).setSheetCoordinator(keptSheet)
            userSessionFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
            try await Task.sleep(for: .milliseconds(100))
            try #require(chatsSplitCoordinator).setSheetCoordinator(nil) // Released: it runs a moment later.
        }
        try await Task.sleep(for: .milliseconds(50))
        
        userSessionFlowCoordinator.stop()
        let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(600)) { $0 == .roomList(detailState: .room(roomID: "2")) }
        aliasGate.open()
        try await failure.fulfill()
    }
    
    /// AGENT-PLATFORM (1.0.5, hardening): the newest route wins over an alias route still resolving, and so does a
    /// clear of the route (a share sheet, a search).
    @Test("An alias route still resolving is dropped by a newer route, or by clearing the route", arguments: [false, true])
    mutating func anAliasRouteResolvingIsDroppedByANewerRoute(byClearRoute: Bool) async throws {
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let aliasGate = LookupGate()
        clientProxy.resolveRoomAliasClosure = { _ in
            await aliasGate.wait()
            return .success(.init(roomId: "2", servers: []))
        }
        userSessionFlowCoordinator.handleAppRoute(.roomAlias("#two:matrix.org"), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        
        if byClearRoute {
            userSessionFlowCoordinator.clearRoute(animated: true)
        } else {
            try await process(route: .room(roomID: "3", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "3")))
        }
        let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(600)) { $0 == .roomList(detailState: .room(roomID: "2")) }
        aliasGate.open()
        try await failure.fulfill()
    }
    
    /// AGENT-PLATFORM (1.0.5, hardening): a route's first step closes a sheet over the chats and waits a moment; a call
    /// answered then (its route) drops the route, which would otherwise open its chat and send the call to its bar.
    @Test("A route still closing a sheet over the chats when a call is answered is dropped; the call stays full screen",
          arguments: [false, true])
    mutating func aRouteInItsFirstStepIsDroppedByACall(isAlias: Bool) async throws {
        clientProxy.resolveRoomAliasClosure = { _ in .success(.init(roomId: "2", servers: [])) }
        let sheet = NavigationStackCoordinator()
        sheet.setRootCoordinator(BlankFormCoordinator())
        try #require(chatsSplitCoordinator).setSheetCoordinator(sheet) // A sheet a route closes, then waits 0.25 s.
        let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .seconds(1)) { $0 == .roomList(detailState: .room(roomID: "2")) }
        userSessionFlowCoordinator.handleAppRoute(isAlias ? .roomAlias("#two:matrix.org") : .room(roomID: "2", via: []), animated: true)
        try await Task.sleep(for: .milliseconds(50))
        
        callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>("3").asCurrentValuePublisher()
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: true)
        _ = try await waitForCallScreen(roomID: "3")
        
        try await failure.fulfill()
        #expect(tabCoordinator?.overlayPresentationMode == .fullScreen, "the call went to its bar")
    }
    
    /// AGENT-PLATFORM (1.0.5, hardening): an alias link still resolving when a ring comes waits through the ring, as a
    /// route waiting for a kept sheet does. Answered, the call screen drops it: resolved, it would open its chat over
    /// the call and send the call to its bar. Declined, it opens.
    @Test("An alias route resolving through a ring: an answer drops it, the call stays full screen; a decline lets it open",
          arguments: [true, false])
    mutating func anAliasRouteResolvingThroughARing(isAnswered: Bool) async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        callKitService.isAcceptedRingLiveForRoomIDReturnValue = true
        let gate = LookupGate()
        gate.open()
        startWithAIConsentRead(needsDecision: false, gate: gate)
        try await Task.sleep(for: .milliseconds(50)) // the consent read's task
        userSession.agentPlatformService = nil
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        let aliasGate = LookupGate()
        clientProxy.resolveRoomAliasClosure = { _ in
            await aliasGate.wait()
            return .success(.init(roomId: "2", servers: []))
        }
        userSessionFlowCoordinator.handleAppRoute(.roomAlias("#two:matrix.org"), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        
        ringActions.send(.startInAppRinging(roomID: "3", callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true,
                                            rtcNotificationID: nil, receiverID: clientProxy.userID))
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        let incoming = try #require(tabCoordinator?.fullScreenCoverCoordinator as? NativeCallIncomingScreenCoordinator)
        if isAnswered {
            incoming.send(.accept)
            _ = try await waitForCallScreen(roomID: "3")
            
            let failure = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(600)) { $0 == .roomList(detailState: .room(roomID: "2")) }
            aliasGate.open()
            try await failure.fulfill()
            #expect(tabCoordinator?.overlayPresentationMode == .fullScreen, "the call went to its bar")
        } else {
            incoming.send(.decline)
            try await waitFor { tabCoordinator?.fullScreenCoverCoordinator == nil }
            
            let deferred = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "2")) }
            aliasGate.open()
            try await deferred.fulfill()
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): a call still comes up while the open chat keeps a sheet, as it does under the chats'
    /// own kept sheets: the call screen shows and the sheet and its chat stay. The call's own route (a call
    /// notification) replaces the one that waited, as any newer route does; a call that is no route is
    /// `anAnsweredRingDropsTheRouteWaitingForTheChatsKeptSheet`.
    @Test
    mutating func aCallStillShowsWhileTheOpenChatKeepsASheet() async throws {
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let chat = detailNavigationStack?.rootCoordinator
        let keptSheet = NavigationStackCoordinator()
        keptSheet.setRootCoordinator(SwipeRefusingScreen())
        try #require(detailNavigationStack).setSheetCoordinator(keptSheet)
        userSessionFlowCoordinator.handleAppRoute(.room(roomID: "2", via: []), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        
        callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>("3").asCurrentValuePublisher()
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: true)
        try await waitFor { tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator }
        
        #expect(tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator)
        #expect(chatsSplitCoordinator?.sheetCoordinator === keptSheet, "the call closed the chat's sheet")
        #expect(detailNavigationStack?.rootCoordinator === chat)
        
        try #require(chatsSplitCoordinator).setSheetCoordinator(nil)
        try await Task.sleep(for: .milliseconds(500))
        #expect(detailNavigationStack?.rootCoordinator === chat, "the route the call's route replaced ran")
        #expect(tabCoordinator?.overlayPresentationMode == .fullScreen, "the call went to its bar")
    }
    
    /// AGENT-PLATFORM (1.0.5, R-B): a call in a room whose encryption isn't known yet (a freshly joined room, a cold
    /// CallKit answer) asks the server first, and a state still unknown is encrypted: the call never goes out in
    /// the clear on a guess. A room the server says is unencrypted calls unencrypted.
    @Test(arguments: [(EncryptionState.unknown, true), (.encrypted, true), (.notEncrypted, false)])
    mutating func aCallWhoseRoomsEncryptionIsUnknownAsksAndFailsClosed(resolved: EncryptionState, encryptsMedia: Bool) async throws {
        callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>("3").asCurrentValuePublisher()
        let room = Self.callableRoom(id: "3", isEncryptionStateKnown: false)
        room.resolveEncryptionStateReturnValue = resolved
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }

        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: true)
        _ = try await waitForCallScreen(roomID: "3")
        try await waitFor { rtcSession.joinEncryptMediaNotificationMediaLanguageCalled }

        #expect(room.resolveEncryptionStateCalled)
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.encryptMedia == encryptsMedia)
    }

    /// A state no route resolved (the call started from the room's own button) is encrypted while unknown too.
    @Test
    func anUnknownEncryptionStateIsAnEncryptedCall() {
        #expect(NativeCallConfiguration.isCallEncrypted(.unknown))
        #expect(NativeCallConfiguration.isCallEncrypted(.encrypted))
        #expect(!NativeCallConfiguration.isCallEncrypted(.notEncrypted))
    }

    /// AGENT-PLATFORM (1.0.5, review N1): the server is asked briefly. A request that never comes back (a stalled
    /// network, the client retrying for minutes) doesn't hold an answered call off screen: once the wait passes it
    /// comes, encrypted.
    @Test
    mutating func anAnsweredCallWhoseEncryptionRequestStallsComesEncryptedInTime() async throws {
        callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>("3").asCurrentValuePublisher()
        let room = Self.callableRoom(id: "3", isEncryptionStateKnown: false)
        room.resolveEncryptionStateClosure = Self.stalledEncryptionRequest
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        let start = ContinuousClock.now

        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: true)
        try await waitFor(attempts: 400) { rtcSession.joinEncryptMediaNotificationMediaLanguageCalled }

        #expect(ContinuousClock.now - start < .seconds(3), "the wait is bounded")
        #expect(ContinuousClock.now - start >= NativeCallConfiguration.encryptionStateWait, "the server was waited for")
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.encryptMedia == true)
    }

    /// The bounded wait itself: a known state asks nothing; a stalled request gives an unknown (encrypted) state
    /// in time; an answer in time is used.
    @Test
    func theEncryptionWaitAsksOnlyWhenUnknownAndIsBounded() async {
        let known = Self.callableRoom(id: "known")
        #expect(await NativeCallConfiguration.encryptionStateForCall(in: known) == .encrypted)
        #expect(!known.resolveEncryptionStateCalled, "a known state costs nothing")

        let stalled = Self.callableRoom(id: "stalled", isEncryptionStateKnown: false)
        stalled.resolveEncryptionStateClosure = Self.stalledEncryptionRequest
        let start = ContinuousClock.now
        #expect(await NativeCallConfiguration.encryptionStateForCall(in: stalled, timeout: .milliseconds(100)) == .unknown)
        #expect(ContinuousClock.now - start < .seconds(1))

        let answered = Self.callableRoom(id: "answered", isEncryptionStateKnown: false)
        answered.resolveEncryptionStateReturnValue = .notEncrypted
        #expect(await NativeCallConfiguration.encryptionStateForCall(in: answered) == .notEncrypted)
    }

    /// AGENT-PLATFORM (1.0.5, review N2): a call started from a screen (a room's, a tab's, a profile's button, and
    /// «Call anyway», which goes the same way) in a room whose encryption isn't known yet asks the server too, so
    /// a truly unencrypted room gets a plain call its peers can hear; a stalled request leaves it encrypted.
    @Test(arguments: [(EncryptionState.notEncrypted, false), (.encrypted, true), (.unknown, true)])
    mutating func aCallFromAScreenAsksForAnUnknownEncryption(resolved: EncryptionState, encryptsMedia: Bool) async throws {
        let room = Self.callableRoom(id: "3", hasOngoingCall: false, isEncryptionStateKnown: false)
        if resolved == .unknown {
            room.resolveEncryptionStateClosure = Self.stalledEncryptionRequest
        } else {
            room.resolveEncryptionStateReturnValue = resolved
        }
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: room, voiceOnly: true)
        try await waitFor(attempts: 400) { rtcSession.joinEncryptMediaNotificationMediaLanguageCalled }

        #expect(room.resolveEncryptionStateCalled)
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.encryptMedia == encryptsMedia)
    }

    /// A known state starts the call at once, without asking.
    @Test
    mutating func aCallFromAScreenInARoomOfKnownEncryptionDoesNotAsk() {
        let room = Self.callableRoom(id: "3", hasOngoingCall: false)

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: room, voiceOnly: true)

        #expect((tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)?.callRoomID == "3", "on screen at once")
        #expect(!room.resolveEncryptionStateCalled)
    }

    /// A request for a room's encryption that never comes back, until it is cancelled.
    private nonisolated static func stalledEncryptionRequest() async -> EncryptionState {
        try? await Task.sleep(for: .seconds(3600))
        return .notEncrypted
    }

    /// AGENT-PLATFORM (1.0.5): «Call anyway» sets the person aside and places the same call again on screen: the
    /// same media, ringing even though the room's call membership (stale, our own ended join) says a call is on.
    /// A double tap places it once. Review N4: when someone else started a call in the room during the alert, the
    /// call is joined without ringing.
    @Test(arguments: [false, true])
    mutating func callAnywayPlacesTheRingingCallAgainOnce(someoneElseCalledMeanwhile: Bool) async throws {
        callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>("3").asCurrentValuePublisher()
        let room = Self.callableRoom(id: "3")
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        let refusal = NativeCallRingRefusal(userID: "@bob:matrix.org", insecureDevices: ["BOBPHONE"])
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { [rtcSession] _, _, _, _ in
            rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == 1 ? .failure(.ringRefused(refusal)) : .success(())
        }
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }

        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: true)
        let refused = try await waitForCallScreen(roomID: "3")
        try await waitFor { refused.alertInfo?.primaryButton.title == UntranslatedL10n.screenNativeCallRingRefusedCallAnyway }

        // Our own refused join may still be in the room's call (stale); someone else may have started one meanwhile.
        let roomInfo = try #require(room.infoPublisher.value as? RoomInfoProxyMock)
        roomInfo.activeRoomCallParticipants = someoneElseCalledMeanwhile ? [room.ownUserID, "@carol:matrix.org"] : [room.ownUserID]
        let callAnyway = try #require(refused.alertInfo?.primaryButton.action)
        callAnyway()
        callAnyway()
        try await waitFor { (tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator).map { $0 !== refused } ?? false }
        try await waitFor { rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == 2 }
        try await Task.sleep(for: .milliseconds(300))

        #expect(room.ignoreDeviceTrustDevicesCallsCount == 1)
        #expect(room.ignoreDeviceTrustDevicesReceivedDevices == ["@bob:matrix.org": ["BOBPHONE"]])
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == 2, "a double tap places one call")
        let redial = try #require(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedInvocations.last)
        #expect((redial.notification != nil) == !someoneElseCalledMeanwhile, "the call placed again rings unless joined")
        #expect(redial.media == .audio)
        #expect(tabCoordinator?.overlayPresentationMode == .fullScreen)
    }

    /// AGENT-PLATFORM (1.0.5): a call one's own unconfirmed device didn't let go out leads to that device's page: the ended
    /// call goes, and Settings' «Devices & sessions» is asked for.
    @Test
    mutating func aCallStoppedByAnOwnDeviceLeadsToTheDevicesPage() async throws {
        callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>("3").asCurrentValuePublisher()
        let room = Self.callableRoom(id: "3")
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        let refusal = NativeCallRingRefusal(userID: room.ownUserID, insecureDevices: ["OTHER"])
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in .failure(.ringRefused(refusal)) }
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        clientProxy.accountURLActionClosure = { _ in nil } // No page, or the test would open the browser's sheet.

        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: true)
        let refused = try await waitForCallScreen(roomID: "3")
        try await waitFor { refused.alertInfo?.primaryButton.title == UntranslatedL10n.screenSettingsDevicesTitle }
        let showDevices = try #require(refused.alertInfo?.primaryButton.action)
        showDevices()

        try await waitFor { clientProxy.accountURLActionCalled }
        #expect(tabCoordinator?.overlayCoordinator == nil)
        try await waitFor { userIndicatorController.submitIndicatorDelayReceivedArguments?.indicator.title == L10n.commonSomethingWentWrong }
    }

    // MARK: Indicators
    
    /// AGENT-PLATFORM (ADR-0087): the route an approval push resolves to —
    /// a first contact's included — opens the approval card on the Agents tab,
    /// above the notifications hub.
    @Test
    func approvalRouteOpensTheApprovalCardOnTheAgentsTab() throws {
        let platform = AgentPlatformServiceMock()
        platform.feed = FeedServiceMock.empty() // AGENT-PLATFORM: feed (Brief 0082)
        platform.fetchNotificationsActivityCursorLimitReturnValue = .success(.init(needsAction: [], activity: [], nextActivityCursor: nil,
                                                                                   lastSeenAt: nil, unseenCount: 0))
        platform.listMyAgentSpacesReturnValue = .success(.init(spaces: [], provisioningStatus: .ready))
        userSession.agentPlatformService = platform
        userSession.agentsStore = AgentsStore.standalone(service: platform)
        
        userSessionFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "approval-1"), animated: false)
        
        let tabCoordinator = try #require(tabCoordinator)
        #expect(tabCoordinator.selectedTab == .agents)
        let agentsIndex = try #require(tabCoordinator.tabTags.firstIndex(of: .agents)) // AGENT-PLATFORM: the Spaces tab is optional (decision 301)
        let agentsSplitCoordinator = try #require(tabCoordinator.tabCoordinators[agentsIndex] as? NavigationSplitCoordinator)
        let agentsStack = try #require(agentsSplitCoordinator.sidebarCoordinator as? NavigationStackCoordinator)
        #expect(agentsStack.stackCoordinators.last is ApprovalDetailScreenCoordinator)
        #expect(agentsStack.stackCoordinators.dropLast().last is NotificationsHubScreenCoordinator)
    }
    
    // MARK: Spaces (AGENT-PLATFORM, decision 301)
    
    @Test
    func theTabsLeaveOutSpacesWhenSpacesAreHidden() throws {
        let tabCoordinator = try #require(tabCoordinator)
        #expect(tabCoordinator.tabTags == [.chats, .feed, .agents, .settings])
    }
    
    @Test
    mutating func theTabsIncludeSpacesWhenSpacesAreEnabled() throws {
        startCoordinator(callKitService: callKitService) { $0.spacesEnabled = true }
        
        let tabCoordinator = try #require(tabCoordinator)
        #expect(tabCoordinator.tabTags == [.chats, .feed, .spaces, .agents, .settings])
    }
    
    /// A space link, a notification or an accepted space invite: the space opens in Chats.
    @Test
    mutating func aSpaceRouteOpensTheSpaceInChatsWhenSpacesAreHidden() async throws {
        let space = try #require([SpaceServiceRoom].mockJoinedSpaces.first)
        clientProxy.spaceService = SpaceServiceProxyMock(.populated)
        clientProxy.roomForIdentifierClosure = { roomID in
            .joined(JoinedRoomProxyMock(.init(id: roomID, name: space.name, isSpace: true)))
        }
        let tabCoordinator = try #require(tabCoordinator)
        tabCoordinator.selectedTab = .agents
        
        try await process(route: .room(roomID: space.id, via: []), expectedChatsState: .roomList(detailState: .space))
        
        #expect(tabCoordinator.selectedTab == .chats)
        #expect(!tabCoordinator.tabTags.contains(.spaces))
        try await waitFor { detailNavigationStack?.rootCoordinator is SpaceScreenCoordinator }
    }
    
    // MARK: Chats first on a cold launch (AGENT-PLATFORM, 1.0.5)
    
    /// A cold launch whose chats are still to be read from the store: `read` publishes their first reading.
    private struct ColdLaunch {
        let rooms: CurrentValueSubject<[RoomSummary], Never>
        let provider: RoomSummaryProviderMock
        let platform: AgentPlatformServiceMock
        
        func read(_ summaries: [RoomSummary]) {
            provider.hasReadRooms = true
            rooms.send(summaries)
        }
    }
    
    private mutating func startColdLaunch(chatsFirstTimeout: Duration = .seconds(60), consentNeedsDecision: Bool = false) -> ColdLaunch {
        let rooms = CurrentValueSubject<[RoomSummary], Never>([])
        let roomSummaryProvider = RoomSummaryProviderMock(.init(state: .loading))
        roomSummaryProvider.roomListPublisher = rooms.asCurrentValuePublisher()
        roomSummaryProvider.hasReadRooms = false
        clientProxy.roomSummaryProvider = roomSummaryProvider
        let platform = AgentPlatformServiceMock()
        platform.fetchAIConsentClosure = { .success(AIConsent(isGranted: !consentNeedsDecision, currentVersion: "1", decidedVersion: consentNeedsDecision ? nil : "1")) }
        platform.feed = FeedServiceMock.empty()
        platform.fetchNotificationsActivityCursorLimitReturnValue = .success(.init(needsAction: [], activity: [], nextActivityCursor: nil,
                                                                                   lastSeenAt: nil, unseenCount: 0))
        platform.listMyAgentSpacesReturnValue = .success(.init(spaces: [], provisioningStatus: .ready))
        userSession.agentPlatformService = platform
        userSession.agentsStore = AgentsStore.standalone(service: platform)
        userSession.feedStore = FeedStore.standalone(feedService: FeedServiceMock.empty(), currentUserID: clientProxy.userID)
        userSession.userSettings.account.hasRunIdentityConfirmationOnboarding = true
        startCoordinator(callKitService: callKitService, startsChatsFirst: true, chatsFirstTimeout: chatsFirstTimeout) { settings in
            settings.hasRunNotificationPermissionsOnboarding = true
        }
        return ColdLaunch(rooms: rooms, provider: roomSummaryProvider, platform: platform)
    }
    
    /// The screens of a tab from its root up, with two columns the left one's and then the right one's: empty until the tab starts.
    private func screens(of tab: UserSessionFlowCoordinator.HomeTab) -> [CoordinatorProtocol] {
        guard let tabCoordinator, let index = tabCoordinator.tabTags.firstIndex(of: tab) else { return [] }
        let coordinator = tabCoordinator.tabCoordinators[index]
        if let split = coordinator as? NavigationSplitCoordinator {
            return split.compactLayoutRootCoordinator.map { [$0] + split.compactLayoutStackCoordinators } ?? []
        }
        let stack = coordinator as? NavigationStackCoordinator
        return (stack?.rootCoordinator).map { [$0] + (stack?.stackCoordinators ?? []) } ?? []
    }
    
    private var otherTabsStarted: Bool {
        !screens(of: .feed).isEmpty && !screens(of: .agents).isEmpty && !screens(of: .settings).isEmpty
    }
    
    @Test
    mutating func onAColdLaunchTheOtherTabsStartOnceTheChatsShow() async throws {
        let launch = startColdLaunch()
        try await Task.sleep(for: .milliseconds(100))
        
        #expect(!screens(of: .chats).isEmpty)
        #expect(screens(of: .feed).isEmpty)
        #expect(screens(of: .agents).isEmpty)
        #expect(screens(of: .settings).isEmpty)
        #expect(!userSessionFlowCoordinator.hasStartedTheRest)
        
        launch.read(.mockRooms)
        try await waitFor { otherTabsStarted }
        #expect(userSessionFlowCoordinator.hasStartedTheRest)
        #expect(tabCoordinator?.selectedTab == .chats)
    }
    
    /// Its rooms all filtered out (only spaces, only rooms it left): the first reading is empty, and that's the chats.
    @Test
    mutating func onAColdLaunchAnEmptyFirstReadingStartsTheOtherTabs() async throws {
        let launch = startColdLaunch()
        
        launch.read([])
        
        try await waitFor { otherTabsStarted }
        #expect(userSessionFlowCoordinator.hasStartedTheRest)
    }
    
    /// No reading at all, as an app launched in the background may see.
    @Test
    mutating func onAColdLaunchTheOtherTabsDoNotWaitForRoomsForever() async throws {
        _ = startColdLaunch(chatsFirstTimeout: .milliseconds(50))
        #expect(screens(of: .feed).isEmpty)
        
        try await waitFor { otherTabsStarted }
    }
    
    /// The AI consent is read at the flow's start: an onboarding step waiting for it doesn't wait for the chats too.
    @Test
    mutating func onAColdLaunchTheAIConsentIsAskedWithoutWaitingForTheChats() async throws {
        let launch = startColdLaunch(consentNeedsDecision: true)
        
        try await waitFor { launch.platform.fetchAIConsentCalled }
        try await waitForCover { $0 is NavigationStackCoordinator }
        
        #expect(tabCoordinator?.fullScreenCoverCoordinator is NavigationStackCoordinator, "the consent prompt is up")
        #expect(!userSessionFlowCoordinator.hasStartedTheRest, "the chats were never read, so the rest still waits")
    }
    
    /// A push or a link that launched the app: its tab gets its root first, the route's screen on top, and the rest of
    /// the start leaves both alone.
    @Test
    mutating func aRouteArrivingBeforeItsTabStartsOpensOnTheTabsRoot() async throws {
        let launch = startColdLaunch()
        
        userSessionFlowCoordinator.handleAppRoute(.approvalDetail(approvalID: "approval-1"), animated: false)
        #expect(tabCoordinator?.selectedTab == .agents)
        let agentsScreens = screens(of: .agents)
        #expect(agentsScreens.count == 3)
        #expect(agentsScreens.first is AgentSpacesScreenCoordinator)
        #expect(agentsScreens.last is ApprovalDetailScreenCoordinator)
        #expect(screens(of: .feed).isEmpty, "only the route's tab starts early")
        
        userSessionFlowCoordinator.handleAppRoute(.aiConsentSettings, animated: false)
        #expect(tabCoordinator?.selectedTab == .settings)
        let settingsScreens = screens(of: .settings)
        #expect(settingsScreens.first is SettingsScreenCoordinator)
        #expect(settingsScreens.last is ModerationAndSafetySettingsScreenCoordinator)
        
        userSessionFlowCoordinator.handleAppRoute(.feedPost(postID: "1"), animated: false)
        #expect(tabCoordinator?.selectedTab == .feed)
        let feedScreens = screens(of: .feed)
        #expect(feedScreens.count == 2)
        #expect(feedScreens.first is FeedScreenCoordinator)
        
        launch.read(.mockRooms)
        try await waitFor { userSessionFlowCoordinator.hasStartedTheRest }
        #expect(screens(of: .agents).map { ObjectIdentifier($0) } == agentsScreens.map { ObjectIdentifier($0) })
        #expect(screens(of: .settings).map { ObjectIdentifier($0) } == settingsScreens.map { ObjectIdentifier($0) })
        #expect(screens(of: .feed).map { ObjectIdentifier($0) } == feedScreens.map { ObjectIdentifier($0) })
        #expect(tabCoordinator?.selectedTab == .feed)
    }
    
    /// The other routes into a tab: the Feed's notices, and a public profile on Agents.
    @Test
    mutating func otherEarlyRoutesOpenOnTheirTabsRoot() {
        _ = startColdLaunch()
        
        userSessionFlowCoordinator.handleAppRoute(.feedNotices, animated: false)
        #expect(tabCoordinator?.selectedTab == .feed)
        #expect(screens(of: .feed).first is FeedScreenCoordinator)
        #expect(screens(of: .feed).last is FeedNoticesScreenCoordinator)
        
        userSessionFlowCoordinator.handleAppRoute(.publicProfile(targetMXID: "@bob:matrix.org"), animated: false)
        #expect(tabCoordinator?.selectedTab == .agents)
        #expect(screens(of: .agents).first is AgentSpacesScreenCoordinator)
        #expect(screens(of: .agents).last is PublicProfileScreenCoordinator)
    }
    
    /// «Create an agent» on a post, before the Agents tab's turn.
    @Test
    mutating func theAgentsTabShownEarlyHasItsRoot() {
        _ = startColdLaunch()
        
        userSessionFlowCoordinator.showAgentsTab()
        
        #expect(tabCoordinator?.selectedTab == .agents)
        #expect(screens(of: .agents).first is AgentSpacesScreenCoordinator)
    }
    
    @Test(arguments: [UserSessionFlowCoordinator.HomeTab.feed, .agents, .settings])
    mutating func aTabOpenedBeforeItStartsStartsThen(tab: UserSessionFlowCoordinator.HomeTab) {
        _ = startColdLaunch()
        #expect(screens(of: tab).isEmpty)
        
        tabCoordinator?.selectFromTabBar(tab)
        
        #expect(!screens(of: tab).isEmpty)
    }
    
    /// Signed out or switched away from before the chats showed.
    @Test
    mutating func aFlowStoppedBeforeTheChatsShowStartsNothingMore() async throws {
        let launch = startColdLaunch(chatsFirstTimeout: .milliseconds(100))
        
        userSessionFlowCoordinator.stop()
        launch.read(.mockRooms)
        try await Task.sleep(for: .milliseconds(400))
        
        #expect(!userSessionFlowCoordinator.hasStartedTheRest)
        #expect(screens(of: .feed).isEmpty)
        #expect(screens(of: .agents).isEmpty)
    }
    
    // MARK: Invite welcome (AGENT-PLATFORM, Brief 0073)
    
    /// A session whose only onboarding step is the AI consent prompt, whose
    /// consent read waits on `gate`.
    private mutating func startWithAIConsentRead(needsDecision: Bool, gate: LookupGate, signInCover: CoordinatorProtocol? = nil) {
        let platform = AgentPlatformServiceMock()
        platform.fetchAIConsentClosure = {
            await gate.wait()
            return .success(AIConsent(isGranted: !needsDecision, currentVersion: "1", decidedVersion: nil))
        }
        platform.feed = FeedServiceMock.empty() // AGENT-PLATFORM: feed (Brief 0082)
        platform.fetchNotificationsActivityCursorLimitReturnValue = .success(.init(needsAction: [], activity: [], nextActivityCursor: nil,
                                                                                   lastSeenAt: nil, unseenCount: 0))
        platform.listMyAgentSpacesReturnValue = .success(.init(spaces: [], provisioningStatus: .ready))
        userSession.agentPlatformService = platform
        userSession.agentsStore = AgentsStore.standalone(service: platform) // AGENT-PLATFORM (Brief 0083, question 359): the consent's read goes through it.
        userSession.userSettings.account.hasRunIdentityConfirmationOnboarding = true
        startCoordinator(callKitService: callKitService, signInCover: signInCover) { settings in
            settings.hasRunNotificationPermissionsOnboarding = true
        }
    }
    
    /// G05 (1 run in 5): the welcome, offered before the consent read came
    /// back, showed at once and the consent prompt then replaced it for good.
    /// It now waits for onboarding to settle.
    @Test
    mutating func theInviteWelcomeWaitsForTheAIConsentPrompt() async throws {
        let gate = LookupGate()
        startWithAIConsentRead(needsDecision: true, gate: gate)
        
        userSessionFlowCoordinator.presentInviteWelcome(inviterUserID: "@inviter:spiral.md")
        #expect(!(tabCoordinator?.fullScreenCoverCoordinator is InviteWelcomeScreenCoordinator),
                "the welcome must not show before onboarding knows whether to ask about AI")
        
        gate.open()
        try await waitForCover { $0 is NavigationStackCoordinator }
        #expect(tabCoordinator?.fullScreenCoverCoordinator is NavigationStackCoordinator, "the consent prompt is up")
    }
    
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): onboarding's cover replaced the in-app ring's without taking it
    /// down, and the ring went on counting as a call in progress nobody could see.
    @Test("Onboarding taking the cover from an in-app ring takes the ring down first, so it no longer counts")
    mutating func onboardingTakesTheRingDown() async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        let gate = LookupGate()
        startWithAIConsentRead(needsDecision: true, gate: gate)
        ringActions.send(.startInAppRinging(roomID: "3", callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true, rtcNotificationID: nil, receiverID: clientProxy.userID))
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }

        gate.open()
        try await waitForCover { $0 is NavigationStackCoordinator }

        #expect(tabCoordinator?.fullScreenCoverCoordinator is NavigationStackCoordinator, "the consent prompt is up")
        #expect(callKitService.inAppRingHiddenRoomIDReceivedInvocations == ["3"], "the ring is no longer shown, and says so")
    }

    @Test
    mutating func theInviteWelcomeShowsOnceOnboardingHasNothingToAsk() async throws {
        let gate = LookupGate()
        startWithAIConsentRead(needsDecision: false, gate: gate)
        
        var shownCount = 0
        userSessionFlowCoordinator.presentInviteWelcome(inviterUserID: "@inviter:spiral.md") { shownCount += 1 }
        #expect(tabCoordinator?.fullScreenCoverCoordinator == nil)
        #expect(shownCount == 0, "queued, not shown: nothing to record yet")
        
        gate.open()
        try await waitForCover { $0 is InviteWelcomeScreenCoordinator }
        #expect(tabCoordinator?.fullScreenCoverCoordinator is InviteWelcomeScreenCoordinator)
        #expect(shownCount == 1, "recorded once it is on screen")
    }
    
    /// A session that starts unverified, so onboarding opens on identity
    /// confirmation; the consent read (nothing to ask) waits on `gate`.
    @discardableResult
    private mutating func startUnverified(gate: LookupGate, signInCover: CoordinatorProtocol? = nil,
                                          signInCoverTimeout: TimeInterval = 3) -> CurrentValueSubject<SessionSecurityState, Never> {
        let securityState = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .unverified, recoveryState: .enabled))
        userSession.sessionSecurityStatePublisher = securityState.asCurrentValuePublisher()
        let platform = AgentPlatformServiceMock()
        platform.fetchAIConsentClosure = {
            await gate.wait()
            return .success(AIConsent(isGranted: true, currentVersion: "1", decidedVersion: "1"))
        }
        platform.feed = FeedServiceMock.empty() // AGENT-PLATFORM: feed (Brief 0082)
        platform.fetchNotificationsActivityCursorLimitReturnValue = .success(.init(needsAction: [], activity: [], nextActivityCursor: nil,
                                                                                   lastSeenAt: nil, unseenCount: 0))
        platform.listMyAgentSpacesReturnValue = .success(.init(spaces: [], provisioningStatus: .ready))
        userSession.agentPlatformService = platform
        userSession.agentsStore = AgentsStore.standalone(service: platform) // AGENT-PLATFORM (Brief 0083, question 359): the consent's read goes through it.
        startCoordinator(callKitService: callKitService, signInCover: signInCover, signInCoverTimeout: signInCoverTimeout) { settings in
            settings.hasRunNotificationPermissionsOnboarding = true
        }
        return securityState
    }
    
    /// Taps Skip on the identity confirmation screen onboarding is showing.
    private func skipIdentityConfirmation() async throws {
        let onboarding = try #require(onboardingStack)
        // AGENT-PLATFORM (1.0.3): the screen opens once the account's identity is found, after a wait on the logo.
        try await waitFor { onboarding.rootCoordinator is IdentityConfirmationScreenCoordinator }
        let screen = try #require(onboarding.rootCoordinator as? IdentityConfirmationScreenCoordinator)
        let viewModel = try #require(Mirror(reflecting: screen).descendant("viewModel") as? IdentityConfirmationScreenViewModelProtocol)
        viewModel.context.send(viewAction: .skip)
    }
    
    private var onboardingStack: NavigationStackCoordinator? {
        Mirror(reflecting: userSessionFlowCoordinator!).descendant("onboardingStackCoordinator") as? NavigationStackCoordinator
    }
    
    /// review of 298fcce87: skipping identity confirmation leaves the
    /// session unverified, which counted as an onboarding step still due, so
    /// the welcome stayed pending at the end of onboarding and was lost.
    @Test
    mutating func theInviteWelcomeShowsWhenOnboardingEndsUnverified() async throws {
        let gate = LookupGate()
        startUnverified(gate: gate)
        #expect(tabCoordinator?.fullScreenCoverCoordinator is NavigationStackCoordinator, "onboarding opens on identity confirmation")
        
        userSessionFlowCoordinator.presentInviteWelcome(inviterUserID: "@inviter:spiral.md")
        #expect(!(tabCoordinator?.fullScreenCoverCoordinator is InviteWelcomeScreenCoordinator))
        
        gate.open()
        try await Task.sleep(for: .milliseconds(50)) // the consent read's task
        try await skipIdentityConfirmation()
        try await waitForCover { $0 is InviteWelcomeScreenCoordinator }
        #expect(tabCoordinator?.fullScreenCoverCoordinator is InviteWelcomeScreenCoordinator)
    }
    
    /// Onboarding finishing under another cover (the in-app incoming call
    /// screen took its place) neither removes that cover nor puts the welcome
    /// over it; the welcome waits.
    @Test
    mutating func onboardingEndingUnderAnotherCoverLeavesItAndTheWelcomeWaits() async throws {
        let gate = LookupGate()
        let securityState = startUnverified(gate: gate)
        userSessionFlowCoordinator.presentInviteWelcome(inviterUserID: "@inviter:spiral.md")
        // Past identity confirmation, onboarding waits for the consent answer. Verified
        // meanwhile, so an unverified session doesn't start onboarding over again.
        try await skipIdentityConfirmation()
        securityState.send(.init(verificationState: .verified, recoveryState: .enabled))
        
        let call = BlankFormCoordinator()
        tabCoordinator?.setFullScreenCoverCoordinator(call)
        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        
        #expect(tabCoordinator?.fullScreenCoverCoordinator === call, "the other cover stays")
    }
    
    /// A settled session (nothing to onboard, nothing to ask) whose in-app
    /// ring is driven through the returned subject; the welcome is offered
    /// while the ring is up, so it waits.
    private mutating func startRingingWithAWaitingWelcome() async throws -> PassthroughSubject<CallKitServiceAction, Never> {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        callKitService.isAcceptedRingLiveForRoomIDReturnValue = true
        let gate = LookupGate()
        gate.open()
        startWithAIConsentRead(needsDecision: false, gate: gate)
        try await Task.sleep(for: .milliseconds(50)) // the consent read's task
        // The consent is read; the call screens run without the platform, as the other call tests do.
        userSession.agentPlatformService = nil
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        
        ringActions.send(.startInAppRinging(roomID: "1", callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true, rtcNotificationID: nil, receiverID: nil))
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        userSessionFlowCoordinator.presentInviteWelcome(inviterUserID: "@inviter:spiral.md")
        #expect(tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator, "the ring stays up")
        return ringActions
    }
    
    /// review of 3301d3ed2: accepting the in-app ring put the welcome up
    /// as a cover over the call screen. It waits for the call to end.
    @Test
    mutating func acceptingTheInAppRingLeavesTheWelcomeForAfterTheCall() async throws {
        _ = try await startRingingWithAWaitingWelcome()
        let incoming = try #require(tabCoordinator?.fullScreenCoverCoordinator as? NativeCallIncomingScreenCoordinator)
        
        incoming.send(.accept)
        try await waitFor { tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator }
        #expect(!(tabCoordinator?.fullScreenCoverCoordinator is InviteWelcomeScreenCoordinator), "no welcome over the call")
        
        // The mocked call fails and its screen goes after showing the end.
        try await waitFor(attempts: 600) { tabCoordinator?.overlayCoordinator == nil }
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is InviteWelcomeScreenCoordinator }
        #expect(tabCoordinator?.fullScreenCoverCoordinator is InviteWelcomeScreenCoordinator, "the welcome after the call")
    }
    
    /// AGENT-PLATFORM (1.0.5): the in-app decline goes out directly (the proxy's `declineCall`) and a decline that
    /// failed for now is sent once more.
    @Test("Declining the in-app ring sends the decline, once more after a transient failure")
    mutating func decliningTheInAppRingRetriesATransientFailure() async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        let gate = LookupGate()
        gate.open()
        startWithAIConsentRead(needsDecision: false, gate: gate)
        try await Task.sleep(for: .milliseconds(50)) // the consent read's task
        userSession.agentPlatformService = nil
        var waits: [Duration] = []
        userSessionFlowCoordinator.callDeclineRetrySleep = { waits.append($0) }
        let room = Self.callableRoom(id: "1")
        room.declineCallNotificationIDClosure = { _ in room.declineCallNotificationIDCallsCount == 1 ? .failure(.transient) : .success(()) }
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        
        ringActions.send(.startInAppRinging(roomID: "1", callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true,
                                            rtcNotificationID: "$ring", receiverID: nil))
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        let incoming = try #require(tabCoordinator?.fullScreenCoverCoordinator as? NativeCallIncomingScreenCoordinator)
        incoming.send(.decline)
        
        try await waitFor { room.declineCallNotificationIDCallsCount == 2 }
        #expect(room.declineCallNotificationIDReceivedInvocations == ["$ring", "$ring"])
        #expect(waits == [SpiralDirectSendRetry.delay])
    }
    
    @Test
    mutating func aRingThatEndsUnansweredLetsTheWelcomeShow() async throws {
        let ringActions = try await startRingingWithAWaitingWelcome()
        
        ringActions.send(.stopInAppRinging(roomID: "1"))
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is InviteWelcomeScreenCoordinator }
        #expect(tabCoordinator?.fullScreenCoverCoordinator is InviteWelcomeScreenCoordinator)
    }
    
    /// The cover is set from the consent read's task; this waits on that state, at most 2 s.
    private func waitForCover(_ predicate: (CoordinatorProtocol?) -> Bool) async throws {
        for _ in 0..<200 where !predicate(tabCoordinator?.fullScreenCoverCoordinator) {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    
    /// AGENT-PLATFORM: platform sync (decision 289, review I7 L1): the
    /// session's one stream is the session's, not the Feed tab's: the session
    /// flow opens it for every tab, and its stop (sign-out) ends it for good.
    @Test
    mutating func theSessionOpensItsSyncStreamAndSignOutEndsIt() async throws {
        let platform = AgentPlatformServiceMock()
        platform.feed = FeedServiceMock.empty()
        platform.fetchAIConsentReturnValue = .success(AIConsent(isGranted: true, currentVersion: "1", decidedVersion: "1"))
        platform.fetchNotificationsActivityCursorLimitReturnValue = .success(.init(needsAction: [], activity: [], nextActivityCursor: nil,
                                                                                   lastSeenAt: nil, unseenCount: 0))
        platform.listMyAgentSpacesReturnValue = .success(.init(spaces: [], provisioningStatus: .ready))
        // 1.0.4 R1: the session's sync over a stream on 127.0.0.1, stopped until the session flow starts it.
        let stub = try await PlatformSyncStreamStub()
        let sync = try await stub.platformSync(feedService: platform.feed, agentsService: platform, currentUserID: "@hi:bob")
        sync.stop()
        try await syncEventually("the stub's stream closes") { stub.openStreams == 0 }
        userSession.agentPlatformService = platform
        userSession.agentsStore = sync.agentsStore
        userSession.feedStore = sync.feedStore
        userSession.platformSync = sync
        startCoordinator(callKitService: callKitService)

        try await syncEventually("the session opens its stream") { sync.state == .live && stub.openStreams == 1 }
        #expect(stub.requests.count == 2)
        #expect(stub.requests[1].path.contains("since="), "A start after a stop resumes from the position")

        userSessionFlowCoordinator.stop()
        try await syncEventually("sign-out ends the stream") { stub.openStreams == 0 }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(stub.requests.count == 2, "Nothing opens it again")
        #expect(sync.state == .idle)
    }

    /// AGENT-PLATFORM: platform sync (decision 289): the Agents tab badge is
    /// what waits for the owner, held by the session from its start, so it
    /// follows the stream's `approval.changed` while the person is anywhere.
    @Test
    mutating func theSessionHoldsWhatWaitsForTheAgentsBadge() async {
        let platform = AgentPlatformServiceMock()
        platform.feed = FeedServiceMock.empty()
        platform.fetchNotificationsActivityCursorLimitReturnValue = .success(.init(needsAction: [], activity: [], nextActivityCursor: nil,
                                                                                   lastSeenAt: nil, unseenCount: 0))
        platform.listMyAgentSpacesReturnValue = .success(.init(spaces: [], provisioningStatus: .ready))
        platform.fetchAIConsentReturnValue = .success(AIConsent(isGranted: true, currentVersion: "1", decidedVersion: "1"))
        let store = AgentsStore.standalone(service: platform)
        userSession.agentPlatformService = platform
        userSession.agentsStore = store
        startCoordinator(callKitService: callKitService)
        
        #expect(store.isShown(.needsAction))
        await store.settle()
        #expect(store.needsAction?.isEmpty == true)
    }
    
    // AGENT-PLATFORM (operator 2026-12-12): offline, unreachable and syncing raise no toast; the screens say «Connecting…».
    @Test("Being offline or syncing raises no toast")
    func noReachabilityOrSyncingToasts() async throws {
        try await Task.sleep(for: .milliseconds(100))
        homeserverReachabilitySubject.send(.unreachable)
        networkReachabilitySubject.send(.unreachable)
        loadingStateSubject.send(.loading)
        try await Task.sleep(for: .milliseconds(100))
        homeserverReachabilitySubject.send(.reachable)
        networkReachabilitySubject.send(.reachable)
        loadingStateSubject.send(.notLoading)
        try await Task.sleep(for: .milliseconds(100))
        
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(!titles.contains(L10n.commonOffline))
        #expect(!titles.contains(L10n.commonServerUnreachable))
        #expect(!titles.contains(L10n.commonSyncing))
    }
    
    // MARK: - Message on an agent (AGENT-PLATFORM, 1.0.4 defect 5)
    
    // Message on the Agents tab asked for joined DMs only, so with the assistant's invite still pending (a new account
    // before it taps Start) it made a second, plain DM that gets none of the agent's notices.
    
    @Test
    func messageOnAnAgentOpensItsJoinedDM() async throws {
        try await readTheAgentsSpaces()
        clientProxy.directRoomForUserIDReturnValue = .success("1")
        
        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: "1")
        
        #expect(!clientProxy.createRoomCalled)
    }
    
    @Test
    func messageOnTheOwnAgentOpensItsPendingInviteInsteadOfASecondChat() async throws {
        let platform = try await readTheAgentsSpaces()
        stubAgentDM(.success("1"))

        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: "1")

        #expect(clientProxy.directRoomOrPendingInviteForUserIDReceivedUserID == AgentProfileMock.assistant.matrixUserID)
        #expect(!clientProxy.createRoomCalled)
        #expect(!platform.inviteOwnerToAgentDMAgentIDCalled, "an invite the client has opens without asking the platform")
    }
    
    @Test
    func messageOnSomeoneElsesAgentOpensItsPendingInviteInsteadOfASecondChat() async throws {
        try await readTheAgentsSpaces()
        stubAgentDM(.success("1"))
        
        try await messageAgent(AgentProfileMock.othersAgentID, opens: "1")
        
        #expect(!clientProxy.createRoomCalled)
    }
    
    /// The invite opens as an invite, on the join screen: the person accepts it there (ADR-0017), the app joins nothing.
    @Test
    func messageOnTheOwnAgentShowsItsPendingInviteOnTheJoinScreenAndJoinsNothing() async throws {
        try await readTheAgentsSpaces()
        let inviteID = "!invite:spiral.md"
        stubAgentDM(.success(inviteID))
        let rooms = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { roomID in
            if roomID == inviteID {
                return .invited(InvitedRoomProxyMock(.init(id: roomID, name: "Anna Sampleton · assistant")))
            }
            return await rooms?(roomID)
        }
        clientProxy.roomPreviewForIdentifierViaClosure = { roomID, _ in .success(RoomPreviewProxyMock.invited(roomID: roomID)) }
        
        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: inviteID)
        try await waitFor { detailNavigationStack?.rootCoordinator is JoinRoomScreenCoordinator }
        
        #expect(detailNavigationStack?.rootCoordinator is JoinRoomScreenCoordinator)
        #expect(!clientProxy.joinRoomViaCalled)
        #expect(!clientProxy.joinRoomAliasCalled)
        #expect(!clientProxy.createRoomCalled)
    }
    
    // MARK: «Message» on the person's own agent with no chat (1.0.4: the owner DM re-invite)

    /// The person declined their assistant's invite, or left its DM: the client has neither. The backend keeps the one
    /// owner DM, so the app asks it to invite the person again (`POST /agents/{id}/owner-dm/invite`) for that agent's
    /// id, and opens the room it answers. It never makes a room of its own.
    @Test
    func messageOnTheOwnAgentWithNoChatAsksThePlatformToInviteTheOwnerAgainAndOpensThatRoom() async throws {
        let platform = try await readTheAgentsSpaces()
        stubAgentDM(.success(nil))
        platform.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "1", membership: .join))

        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: "1")

        #expect(platform.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(platform.inviteOwnerToAgentDMAgentIDReceivedAgentID == AgentProfileMock.assistant.agentID)
        #expect(!clientProxy.createRoomCalled)
    }

    /// The room the platform answers is one the client hasn't synced yet (a new invite, or one sent again): the app opens
    /// it the way it opens a push notification's invite, marking it to be awaited, so the room's lookup waits for the
    /// sync to deliver it before deciding what it is.
    @Test
    func messageOnTheOwnAgentWaitsForTheSyncToDeliverTheRoomThePlatformAnswered() async throws {
        let platform = try await readTheAgentsSpaces()
        stubAgentDM(.success(nil))
        let roomID = "!owner-dm:spiral.md"
        platform.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: roomID, membership: .invite))
        var awaitedWhenLookedUp: Bool?
        let rooms = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { [clientProxy] identifier in
            if identifier == roomID {
                awaitedWhenLookedUp = clientProxy.roomsToAwait.contains(roomID)
                return .invited(InvitedRoomProxyMock(.init(id: identifier, name: "Anna Sampleton · assistant")))
            }
            return await rooms?(identifier)
        }
        clientProxy.roomPreviewForIdentifierViaClosure = { identifier, _ in .success(RoomPreviewProxyMock.invited(roomID: identifier)) }

        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: roomID)
        try await waitFor { awaitedWhenLookedUp != nil }

        #expect(awaitedWhenLookedUp == true, "the room's lookup waits for the sync to deliver it")
    }

    /// The answer is an invite: it opens on the join screen, where the person accepts it (ADR-0017). The app joins
    /// nothing, on the client or through the platform.
    @Test
    func messageOnTheOwnAgentShowsTheNewInviteOnTheJoinScreenAndJoinsNothing() async throws {
        let platform = try await readTheAgentsSpaces()
        stubAgentDM(.success(nil))
        let inviteID = "!invite:spiral.md"
        platform.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: inviteID, membership: .invite))
        let rooms = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { roomID in
            if roomID == inviteID {
                return .invited(InvitedRoomProxyMock(.init(id: roomID, name: "Anna Sampleton · assistant")))
            }
            return await rooms?(roomID)
        }
        clientProxy.roomPreviewForIdentifierViaClosure = { roomID, _ in .success(RoomPreviewProxyMock.invited(roomID: roomID)) }

        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: inviteID)
        try await waitFor { detailNavigationStack?.rootCoordinator is JoinRoomScreenCoordinator }

        #expect(detailNavigationStack?.rootCoordinator is JoinRoomScreenCoordinator)
        #expect(!clientProxy.joinRoomViaCalled)
        #expect(!clientProxy.joinRoomAliasCalled)
        #expect(!platform.joinRoomAgentIDRoomIDCalled)
        #expect(!clientProxy.createRoomCalled)
    }

    /// The sync hasn't delivered the room by the time its screen stopped waiting: the join screen shows the invite from
    /// its preview, as for any room the client doesn't know yet. The person isn't left at «Couldn't open the chat».
    @Test
    func messageOnTheOwnAgentShowsTheJoinScreenWhenTheRoomHasNotSyncedYet() async throws {
        let platform = try await readTheAgentsSpaces()
        stubAgentDM(.success(nil))
        let inviteID = "!not-synced:spiral.md"
        platform.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: inviteID, membership: .invite))
        let rooms = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { roomID in
            roomID == inviteID ? nil : await rooms?(roomID)
        }
        clientProxy.roomPreviewForIdentifierViaClosure = { roomID, _ in .success(RoomPreviewProxyMock.invited(roomID: roomID)) }

        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: inviteID)
        try await waitFor { detailNavigationStack?.rootCoordinator is JoinRoomScreenCoordinator }

        #expect(detailNavigationStack?.rootCoordinator is JoinRoomScreenCoordinator)
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(!titles.contains(UntranslatedL10n.screenFeedAuthorChatFailed))
        #expect(!clientProxy.joinRoomViaCalled)
        #expect(!clientProxy.createRoomCalled)
    }

    /// The person left the DM they had joined: the SDK keeps a left room in its store, so the room's lookup finds it at
    /// once, left, and the join screen opens before the invite sent again has synced. Once the sync delivers it, the
    /// screen reloads and shows the invite to accept; nothing is joined or made.
    @Test
    func messageOnTheOwnAgentWhoseLeftRoomIsStillInTheStoreShowsTheInviteOnceItSyncs() async throws {
        let platform = try await readTheAgentsSpaces()
        stubAgentDM(.success(nil))
        let roomID = "!left:spiral.md"
        platform.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: roomID, membership: .invite))
        let roomList = CurrentValueSubject<[RoomSummary], Never>([])
        let summaries = RoomSummaryProviderMock(.init(state: .loaded([])))
        summaries.roomListPublisher = roomList.asCurrentValuePublisher()
        clientProxy.staticRoomSummaryProvider = summaries
        var inviteSynced = false
        var lookUps = 0
        var lookedUpAfterTheSync = false
        let rooms = clientProxy.roomForIdentifierClosure
        clientProxy.roomForIdentifierClosure = { identifier in
            guard identifier == roomID else { return await rooms?(identifier) }
            lookUps += 1
            guard inviteSynced else { return .left }
            lookedUpAfterTheSync = true
            return .invited(InvitedRoomProxyMock(.init(id: identifier, name: "Anna Sampleton · assistant")))
        }
        clientProxy.roomPreviewForIdentifierViaClosure = { identifier, _ in
            .success(inviteSynced ? RoomPreviewProxyMock.invited(roomID: identifier) : RoomPreviewProxyMock.inviteRequired)
        }

        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: roomID)
        try await waitFor { detailNavigationStack?.rootCoordinator is JoinRoomScreenCoordinator }
        // The room's route found it left, then its join screen did.
        try await waitFor { lookUps >= 2 }

        inviteSynced = true
        roomList.send([.mock(id: roomID, name: "Anna Sampleton · assistant", membership: .invited)])
        try await waitFor { lookedUpAfterTheSync }

        #expect(detailNavigationStack?.rootCoordinator is JoinRoomScreenCoordinator)
        #expect(!clientProxy.joinRoomViaCalled)
        #expect(!platform.joinRoomAgentIDRoomIDCalled)
        #expect(!clientProxy.createRoomCalled)
    }

    /// While the platform invites the person again, the loading indicator shows, so the tap doesn't look broken; it goes
    /// once the answer has come.
    @Test
    func messageOnTheOwnAgentShowsTheLoadingIndicatorWhileThePlatformInvitesTheOwner() async throws {
        let platform = try await readTheAgentsSpaces()
        stubAgentDM(.success(nil))
        let loadingID = UserSessionFlowCoordinator.agentDMLoadingIndicatorID
        var loadingWhileAsked: Bool?
        platform.inviteOwnerToAgentDMAgentIDClosure = { [userIndicatorController] _ in
            let shown = userIndicatorController.submitIndicatorDelayReceivedInvocations.contains { $0.indicator.id == loadingID }
            let retracted = userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains(loadingID)
            loadingWhileAsked = shown && !retracted
            return .success(OwnerDMInvite(roomID: "1", membership: .join))
        }

        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: "1")

        #expect(loadingWhileAsked == true, "the loading indicator is up while the platform answers")
        #expect(userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains(loadingID), "and goes after")
        let loading = userIndicatorController.submitIndicatorDelayReceivedInvocations.first { $0.indicator.id == loadingID }
        #expect(loading?.delay == OwnAgentDM.loadingDelay, "a quick answer shows no spinner")
        #expect(loading?.indicator.interactiveDismissDisabled == true, "it isn't swiped away while the chat is on its way")
    }

    /// Someone else's agent (403), one gone (404), an archived one (409 `conflict`), the homeserver down (503) or no
    /// network: the person is told the chat couldn't open, and nothing is made or joined. Refusals a retry can't help
    /// have their own toasts.
    @Test(arguments: [AgentPlatformError.forbidden,
                      .notFound,
                      .conflict(detail: "the agent is archived"),
                      .serverError(status: 503),
                      .transport(underlying: URLError(.notConnectedToInternet))])
    func messageOnTheOwnAgentWhoseReinviteFailsShowsAnErrorAndCreatesNothing(error: AgentPlatformError) async throws {
        let platform = try await readTheAgentsSpaces()
        stubAgentDM(.success(nil))
        platform.inviteOwnerToAgentDMAgentIDReturnValue = .failure(error)
        clientProxy.createRoomReturnValue = .success("2")
        let loadingID = UserSessionFlowCoordinator.agentDMLoadingIndicatorID
        let noRoom = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { state in
            if case .roomList(detailState: .room(roomID: _)?) = state { true } else { false }
        }

        await userSessionFlowCoordinator.openDMWithAgent(matrixUserID: AgentProfileMock.assistant.matrixUserID).value
        try await noRoom.fulfill()

        #expect(platform.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(detailCoordinator == nil)
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(titles.contains(UntranslatedL10n.screenFeedAuthorChatFailed), "the person is told why nothing opened")
        #expect(!clientProxy.createRoomCalled)
        #expect(!clientProxy.joinRoomViaCalled)
        #expect(!clientProxy.joinRoomAliasCalled)
        #expect(userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains(loadingID))
    }

    /// A refusal a retry now can't help has its own toast, not «Couldn't open the chat. Try again.»: a paused agent
    /// (409 `agent-paused`), a new room minted less than a minute ago (429) and a homeserver that refused the repair
    /// (502). Nothing is made or joined.
    @Test(arguments: [(AgentPlatformError.agentPaused, UntranslatedL10n.screenFeedAuthorChatAgentPaused),
                      (.rateLimited, UntranslatedL10n.screenFeedAuthorChatRateLimited),
                      (.homeserverRefused, UntranslatedL10n.screenFeedAuthorChatSetupFailed)])
    func messageOnTheOwnAgentWhoseRefusalARetryCantHelpSaysWhy(error: AgentPlatformError, toast: String) async throws {
        let platform = try await readTheAgentsSpaces()
        stubAgentDM(.success(nil))
        platform.inviteOwnerToAgentDMAgentIDReturnValue = .failure(error)
        let loadingID = UserSessionFlowCoordinator.agentDMLoadingIndicatorID
        let noRoom = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { state in
            if case .roomList(detailState: .room(roomID: _)?) = state { true } else { false }
        }

        await userSessionFlowCoordinator.openDMWithAgent(matrixUserID: AgentProfileMock.assistant.matrixUserID).value
        try await noRoom.fulfill()

        #expect(platform.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(detailCoordinator == nil)
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(titles.contains(toast), "the person is told why")
        #expect(!titles.contains(UntranslatedL10n.screenFeedAuthorChatFailed))
        #expect(!clientProxy.createRoomCalled)
        #expect(!clientProxy.joinRoomViaCalled)
        #expect(!clientProxy.joinRoomAliasCalled)
        #expect(userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains(loadingID))
    }

    // MARK: «Message» on the owner-left banner (1.0.4, operator 2026-11-29 «Не писати + банер»)

    /// The person left their assistant's DM, so its screen shows the banner. Message there takes this path; once the
    /// platform invited them back, the agent's screen reads the DM reachable at once and the banner goes, before the
    /// stream's `agent.updated` re-read confirms it.
    @Test
    func aReinviteThatSucceedsShowsTheOwnAgentsDMReachableAtOnce() async throws {
        let platform = try await readTheAgentsSpaces()
        let store = try await readTheAssistant(ownerDMReachable: false, platform: platform)
        stubAgentDM(.success(nil))
        platform.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "1", membership: .join))

        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: "1")

        #expect(platform.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(store.value(.agent(agentID: AgentProfileMock.assistant.agentID))?.agent?.readModel.ownerDMReachable == true)
    }

    /// A re-invite that failed changes nothing the banner says: it stays, and the person gets the toast Message always
    /// gives for that failure.
    @Test(arguments: [(AgentPlatformError.forbidden, UntranslatedL10n.screenFeedAuthorChatFailed),
                      (.serverError(status: 503), UntranslatedL10n.screenFeedAuthorChatFailed),
                      (.transport(underlying: URLError(.notConnectedToInternet)), UntranslatedL10n.screenFeedAuthorChatFailed),
                      (.agentPaused, UntranslatedL10n.screenFeedAuthorChatAgentPaused),
                      (.rateLimited, UntranslatedL10n.screenFeedAuthorChatRateLimited),
                      (.homeserverRefused, UntranslatedL10n.screenFeedAuthorChatSetupFailed)])
    func aReinviteThatFailsKeepsTheBannerAndSaysWhy(error: AgentPlatformError, toast: String) async throws {
        let platform = try await readTheAgentsSpaces()
        let store = try await readTheAssistant(ownerDMReachable: false, platform: platform)
        stubAgentDM(.success(nil))
        platform.inviteOwnerToAgentDMAgentIDReturnValue = .failure(error)
        let noRoom = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { state in
            if case .roomList(detailState: .room(roomID: _)?) = state { true } else { false }
        }

        await userSessionFlowCoordinator.openDMWithAgent(matrixUserID: AgentProfileMock.assistant.matrixUserID).value
        try await noRoom.fulfill()

        #expect(platform.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(store.value(.agent(agentID: AgentProfileMock.assistant.agentID))?.agent?.readModel.ownerDMReachable == false,
                "the banner stays")
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(titles.contains(toast), "the person is told why")
    }

    // MARK: «Message» always re-invites while the owner DM can't reach the person (operator 2026-11-30, «Завжди повторно запрошувати»)

    /// The person left their assistant's DM but shares another DM with it, made elsewhere. Message used to open that
    /// one, so the owner DM never came back and the banner stayed. While the agent's screen reads the owner DM
    /// unreachable, Message asks the platform to invite the person back and opens the room it answers; the other DM
    /// never opens, and the banner goes once the re-invite succeeded.
    @Test
    func messageWhileTheOwnAgentsDMIsUnreachableReinvitesAndNeverOpensAnotherDM() async throws {
        let platform = try await readTheAgentsSpaces()
        let store = try await readTheAssistant(ownerDMReachable: false, platform: platform)
        let otherDM = "!other-dm:spiral.md"
        stubAgentDM(.success(otherDM))
        platform.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "1", membership: .join))
        let otherDMOpened = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) {
            $0 == .roomList(detailState: .room(roomID: otherDM))
        }

        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: "1")
        try await otherDMOpened.fulfill()

        #expect(platform.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(platform.inviteOwnerToAgentDMAgentIDReceivedAgentID == AgentProfileMock.assistant.agentID)
        #expect(store.value(.agent(agentID: AgentProfileMock.assistant.agentID))?.agent?.readModel.ownerDMReachable == true,
                "the banner goes")
        #expect(!clientProxy.createRoomCalled)
    }

    /// While the owner DM reaches the person, Message opens the agent's DM as before and asks the platform nothing.
    @Test
    func messageWhileTheOwnAgentsDMIsReachableOpensItsDMAsBefore() async throws {
        let platform = try await readTheAgentsSpaces()
        _ = try await readTheAssistant(ownerDMReachable: true, platform: platform)
        stubAgentDM(.success("1"))

        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: "1")

        #expect(clientProxy.directRoomOrPendingInviteForUserIDReceivedUserID == AgentProfileMock.assistant.matrixUserID)
        #expect(!platform.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!clientProxy.createRoomCalled)
    }

    /// While the owner DM reaches the person, a pending invite from the agent opens before another DM the person
    /// joined, as on the agent's profile and on Android (the coordinator, 2026-11-30).
    @Test
    func messageWhileTheOwnAgentsDMIsReachableOpensAPendingInviteFromItBeforeAnotherJoinedDM() async throws {
        let platform = try await readTheAgentsSpaces()
        _ = try await readTheAssistant(ownerDMReachable: true, platform: platform)
        stubAgentDM(.success("!other-dm:spiral.md"))
        let inviter = AgentProfileMock.member(AgentProfileMock.assistant)
        clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([
            .mock(id: "1", name: "Anna", joinRequestType: .invite(inviter: inviter), isDirect: true,
                  isJoined: false, membership: .invited)
        ])))
        let otherDMOpened = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) {
            $0 == .roomList(detailState: .room(roomID: "!other-dm:spiral.md"))
        }
        
        try await messageAgent(AgentProfileMock.assistant.matrixUserID, opens: "1")
        try await otherDMOpened.fulfill()
        
        #expect(!platform.inviteOwnerToAgentDMAgentIDCalled)
        #expect(!clientProxy.createRoomCalled)
    }
    
    /// Whose the agent is is still being read at the tap, and the device holds another DM with it: Message waits for the
    /// answer (review round 2), so the person's own agent's page is read and, as it says the owner DM can't reach
    /// them, the platform re-invites; the other DM never opens.
    @Test
    func messageWaitsForWhoseTheAgentIsAndThenReinvitesTheOwnAgent() async throws {
        let (platform, store) = try configureTheAgentsSpaces()
        let spaces = AgentProfileMock.spaces
        platform.listMyAgentSpacesClosure = {
            try? await Task.sleep(for: .milliseconds(300))
            return spaces
        }
        store.refresh(.spaces)
        #expect(store.ownership(matrixUserID: AgentProfileMock.assistant.matrixUserID) == .unknown(isReading: true))
        let assistant = AgentProfileMock.assistant
        platform.fetchAgentReadModelAgentIDReturnValue = .success(AgentReadModel(agentID: assistant.agentID, matrixUserID: assistant.matrixUserID,
                                                                                 displayName: assistant.displayName, avatarMXC: nil,
                                                                                 kind: assistant.kind, visibility: assistant.visibility,
                                                                                 lifecycleState: assistant.lifecycleState, organizationID: "org-1",
                                                                                 roomCount: assistant.roomCount, activeToolCount: assistant.activeToolCount,
                                                                                 configVersionNumber: 1, persona: nil, ownerDMReachable: false))
        let otherDM = "!other-dm:spiral.md"
        stubAgentDM(.success(otherDM))
        platform.inviteOwnerToAgentDMAgentIDReturnValue = .success(OwnerDMInvite(roomID: "1", membership: .join))
        let otherDMOpened = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) {
            $0 == .roomList(detailState: .room(roomID: otherDM))
        }
        
        try await messageAgent(assistant.matrixUserID, opens: "1")
        try await otherDMOpened.fulfill()
        
        #expect(platform.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(!clientProxy.createRoomCalled)
    }
    
    /// The platform doesn't answer the re-invite within Message's deadline: the indicator goes and the person is told
    /// the chat couldn't open. Its answer after all opens nothing, but the banner goes, since the server did invite them.
    @Test
    func messagesDeadlineRunningOutTellsThePersonAndALateReinviteOpensNothing() async throws {
        let platform = try await readTheAgentsSpaces()
        let store = try await readTheAssistant(ownerDMReachable: false, platform: platform)
        stubAgentDM(.success(nil))
        userSessionFlowCoordinator.agentDMDeadline = .seconds(1)
        let invite = RequestGate()
        platform.inviteOwnerToAgentDMAgentIDClosure = { _ in
            await invite.wait()
            return .success(OwnerDMInvite(roomID: "1", membership: .join))
        }
        let loadingID = UserSessionFlowCoordinator.agentDMLoadingIndicatorID
        let agentPage = AgentsResource.agent(agentID: AgentProfileMock.assistant.agentID)
        
        await userSessionFlowCoordinator.openDMWithAgent(matrixUserID: AgentProfileMock.assistant.matrixUserID).value
        
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(titles.contains(UntranslatedL10n.screenFeedAuthorChatFailed), "the person is told why")
        #expect(userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains(loadingID))
        #expect(store.value(agentPage)?.agent?.readModel.ownerDMReachable == false)
        invite.open()
        for _ in 0..<1000 where store.value(agentPage)?.agent?.readModel.ownerDMReachable != true {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(store.value(agentPage)?.agent?.readModel.ownerDMReachable == true, "the banner goes")
        #expect(detailCoordinator == nil, "nothing opens")
        #expect(!clientProxy.roomsToAwait.contains("1"), "nothing waits for the room")
        #expect(!clientProxy.createRoomCalled)
    }
    
    /// The re-invite failed while another DM with the agent exists: that DM still doesn't open, the person gets the
    /// toast Message gives for that failure, and the banner stays.
    @Test(arguments: [(AgentPlatformError.serverError(status: 503), UntranslatedL10n.screenFeedAuthorChatFailed),
                      (.agentPaused, UntranslatedL10n.screenFeedAuthorChatAgentPaused),
                      (.rateLimited, UntranslatedL10n.screenFeedAuthorChatRateLimited)])
    func aReinviteThatFailsWhileAnotherDMExistsOpensNothingAndKeepsTheBanner(error: AgentPlatformError, toast: String) async throws {
        let platform = try await readTheAgentsSpaces()
        let store = try await readTheAssistant(ownerDMReachable: false, platform: platform)
        stubAgentDM(.success("!other-dm:spiral.md"))
        platform.inviteOwnerToAgentDMAgentIDReturnValue = .failure(error)
        let loadingID = UserSessionFlowCoordinator.agentDMLoadingIndicatorID
        let noRoom = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { state in
            if case .roomList(detailState: .room(roomID: _)?) = state { true } else { false }
        }

        await userSessionFlowCoordinator.openDMWithAgent(matrixUserID: AgentProfileMock.assistant.matrixUserID).value
        try await noRoom.fulfill()

        #expect(platform.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(detailCoordinator == nil)
        #expect(store.value(.agent(agentID: AgentProfileMock.assistant.agentID))?.agent?.readModel.ownerDMReachable == false,
                "the banner stays")
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(titles.contains(toast), "the person is told why")
        #expect(userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains(loadingID))
        #expect(!clientProxy.createRoomCalled)
    }

    /// Two quick taps on Message on the person's own agent: the second, while the platform is still answering the
    /// first, is ignored, so the person is invited once.
    @Test
    func aSecondTapOnMessageOnTheOwnAgentWhileTheReinviteIsOnItsWayAsksOnce() async throws {
        let platform = try await readTheAgentsSpaces()
        stubAgentDM(.success(nil))
        platform.inviteOwnerToAgentDMAgentIDClosure = { _ in
            try? await Task.sleep(for: .milliseconds(300))
            return .success(OwnerDMInvite(roomID: "1", membership: .join))
        }
        let coordinator = try #require(userSessionFlowCoordinator)
        let opened = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "1")) }

        let firstTap = coordinator.openDMWithAgent(matrixUserID: AgentProfileMock.assistant.matrixUserID)
        let secondTap = coordinator.openDMWithAgent(matrixUserID: AgentProfileMock.assistant.matrixUserID)
        await firstTap.value
        await secondTap.value
        try await opened.fulfill()

        #expect(platform.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(!clientProxy.createRoomCalled)
    }

    /// Signing out while the platform invites the person again: the wait ends, and nothing is opened or told on the
    /// ended session, even though the platform's answer came.
    @Test
    func messageOnTheOwnAgentWaitingForTheReinviteDoesNothingAfterTheSessionStops() async throws {
        let platform = try await readTheAgentsSpaces()
        stubAgentDM(.success(nil))
        platform.inviteOwnerToAgentDMAgentIDClosure = { _ in
            try? await Task.sleep(for: .seconds(30))
            return .success(OwnerDMInvite(roomID: "1", membership: .join))
        }
        let task = userSessionFlowCoordinator.openDMWithAgent(matrixUserID: AgentProfileMock.assistant.matrixUserID)
        try await waitFor { platform.inviteOwnerToAgentDMAgentIDCalled }
        let start = ContinuousClock.now

        userSessionFlowCoordinator.stop()
        await task.value

        #expect(ContinuousClock.now - start < .seconds(2), "the wait ended with the session")
        #expect(platform.inviteOwnerToAgentDMAgentIDCallsCount == 1)
        #expect(detailCoordinator == nil)
        #expect(!clientProxy.createRoomCalled)
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(!titles.contains(UntranslatedL10n.screenFeedAuthorChatFailed))
    }

    /// Until the spaces say whose the agent is, it may be the person's own: no room is made for it, and the platform
    /// isn't asked either (its route takes the person's own agent's id, which an unknown one doesn't have).
    @Test
    func messageOnAnAgentOfUnknownOwnershipWithNoChatCreatesNothing() async throws {
        let platform = try await readTheAgentsSpaces(.fails)
        try await messageAgentOpensNothing(AgentProfileMock.othersAgentID)
        #expect(!platform.inviteOwnerToAgentDMAgentIDCalled)
    }
    
    /// The SDK couldn't look the DM up: the person is told, and nothing is made.
    @Test
    func messageOnAnAgentWhoseDMLookupFailsShowsAnErrorAndCreatesNothing() async throws {
        try await readTheAgentsSpaces()
        try await messageAgentOpensNothing(AgentProfileMock.othersAgentID, lookup: .failure(.sdkError(ClientProxyMockError.generic)))
    }
    
    /// Making the DM failed: the person is told, where it only logged.
    @Test
    func messageOnSomeoneElsesAgentWhoseDMCantBeMadeShowsAnError() async throws {
        try await readTheAgentsSpaces()
        try await messageAgentOpensNothing(AgentProfileMock.othersAgentID, created: .failure(.sdkError(ClientProxyMockError.generic)))
        #expect(clientProxy.createRoomCallsCount == 1)
    }
    
    /// Someone else's agent with no DM gets one, as before.
    @Test
    func messageOnSomeoneElsesAgentWithNoChatCreatesTheDM() async throws {
        let platform = try await readTheAgentsSpaces()
        stubAgentDM(.success(nil))
        clientProxy.createRoomReturnValue = .success("2")

        try await messageAgent(AgentProfileMock.othersAgentID, opens: "2")

        #expect(clientProxy.createRoomCallsCount == 1)
        #expect(clientProxy.createRoomReceivedParameters == CreateRoomParameters.directRoom(userID: AgentProfileMock.othersAgentID))
        #expect(!platform.inviteOwnerToAgentDMAgentIDCalled, "the owner DM route is for the person's own agents")
    }
    
    /// A new account's first moments: the spaces are still being read when the person taps Message on someone else's
    /// agent. It waits for the answer, and then makes the DM, where it said it couldn't open the chat.
    @Test
    func messageWaitsForTheSpacesReadOnItsWayAndThenCreatesSomeoneElsesDM() async throws {
        let (platform, store) = try configureTheAgentsSpaces()
        let spaces = AgentProfileMock.spaces
        platform.listMyAgentSpacesClosure = {
            try? await Task.sleep(for: .milliseconds(300))
            return spaces
        }
        store.refresh(.spaces)
        #expect(store.ownership(matrixUserID: AgentProfileMock.othersAgentID) == .unknown(isReading: true))
        stubAgentDM(.success(nil))
        clientProxy.createRoomReturnValue = .success("2")
        
        try await messageAgent(AgentProfileMock.othersAgentID, opens: "2")
        
        #expect(clientProxy.createRoomCallsCount == 1)
        #expect(clientProxy.createRoomReceivedParameters == CreateRoomParameters.directRoom(userID: AgentProfileMock.othersAgentID))
    }
    
    /// Two quick taps on Message: the second, while the first is still making the DM, is ignored, so one DM is made.
    @Test
    func aSecondTapOnMessageWhileTheFirstIsOnItsWayMakesOneDM() async throws {
        try await readTheAgentsSpaces()
        stubAgentDM(.success(nil))
        clientProxy.createRoomClosure = { _ in
            try? await Task.sleep(for: .milliseconds(300))
            return .success("2")
        }
        let coordinator = try #require(userSessionFlowCoordinator)
        let opened = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "2")) }
        
        let firstTap = coordinator.openDMWithAgent(matrixUserID: AgentProfileMock.othersAgentID)
        let secondTap = coordinator.openDMWithAgent(matrixUserID: AgentProfileMock.othersAgentID)
        await firstTap.value
        await secondTap.value
        try await opened.fulfill()
        
        #expect(clientProxy.createRoomCallsCount == 1)
    }
    
    /// While Message waits for whose the agent is, the loading indicator shows, so the tap doesn't look broken; it goes
    /// once the answer has come.
    @Test
    func messageShowsTheLoadingIndicatorWhileItWaitsForWhoseTheAgentIsAndRemovesItAfter() async throws {
        let (platform, store) = try configureTheAgentsSpaces()
        let spaces = AgentProfileMock.spaces
        platform.listMyAgentSpacesClosure = {
            try? await Task.sleep(for: .milliseconds(300))
            return spaces
        }
        store.refresh(.spaces)
        stubAgentDM(.success(nil))
        let loadingID = UserSessionFlowCoordinator.agentDMLoadingIndicatorID
        var createdWhileLoading: Bool?
        clientProxy.createRoomClosure = { [userIndicatorController] _ in
            createdWhileLoading = userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains(loadingID) == false
            return .success("2")
        }
        
        try await messageAgent(AgentProfileMock.othersAgentID, opens: "2")
        
        let shown = userIndicatorController.submitIndicatorDelayReceivedInvocations.filter { $0.indicator.id == loadingID }
        #expect(shown.count == 1, "the loading indicator shows while the spaces are read")
        #expect(createdWhileLoading == true, "it stays up until the DM is made")
        #expect(userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains(loadingID), "and goes after")
    }
    
    /// The spaces never answer within the wait: whose the agent is stays unknown, so the person is told and nothing is
    /// made; the loading indicator goes.
    @Test
    func messageWhoseWaitForWhoseTheAgentIsRunsOutShowsAnErrorAndCreatesNothing() async throws {
        let (_, store) = try configureTheAgentsSpaces(.hangs)
        store.refresh(.spaces)
        #expect(store.ownership(matrixUserID: AgentProfileMock.othersAgentID) == .unknown(isReading: true))
        userSessionFlowCoordinator.agentOwnershipWait = .milliseconds(200)
        stubAgentDM(.success(nil))
        let loadingID = UserSessionFlowCoordinator.agentDMLoadingIndicatorID
        
        await userSessionFlowCoordinator.openDMWithAgent(matrixUserID: AgentProfileMock.othersAgentID).value
        
        #expect(!clientProxy.createRoomCalled)
        #expect(detailCoordinator == nil)
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(titles.contains(UntranslatedL10n.screenFeedAuthorChatFailed), "the person is told why nothing opened")
        #expect(userIndicatorController.submitIndicatorDelayReceivedInvocations.contains { $0.indicator.id == loadingID })
        #expect(userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains(loadingID))
    }
    
    /// Signing out while Message waits: the wait ends, and nothing is made or shown on the ended session.
    @Test
    func messageWaitingForWhoseTheAgentIsDoesNothingAfterTheSessionStops() async throws {
        let (_, store) = try configureTheAgentsSpaces(.hangs)
        store.refresh(.spaces)
        stubAgentDM(.success(nil))
        let loadingID = UserSessionFlowCoordinator.agentDMLoadingIndicatorID
        let task = userSessionFlowCoordinator.openDMWithAgent(matrixUserID: AgentProfileMock.othersAgentID)
        try await waitFor { userIndicatorController.submitIndicatorDelayReceivedInvocations.contains { $0.indicator.id == loadingID } }
        let start = ContinuousClock.now
        
        userSessionFlowCoordinator.stop()
        await task.value
        
        #expect(ContinuousClock.now - start < .seconds(2), "the wait ended with the session")
        #expect(!clientProxy.createRoomCalled)
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(!titles.contains(UntranslatedL10n.screenFeedAuthorChatFailed))
        #expect(userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains(loadingID))
    }
    
    /// What the SDK finds for the agent's DM, joined or an invite.
    private func stubAgentDM(_ lookup: Result<String?, ClientProxyError>) {
        clientProxy.directRoomOrPendingInviteForUserIDClosure = nil
        clientProxy.directRoomOrPendingInviteForUserIDReturnValue = lookup
    }
    
    /// The person's two agents in a store that has read nothing yet.
    private func configureTheAgentsSpaces(_ spacesRead: AgentProfileMock.SpacesRead = .answers) throws -> (AgentPlatformServiceMock, AgentsStore) {
        let platform = AgentProfileMock.configure(userSession, spacesRead: spacesRead)
        platform.feed = FeedServiceMock.empty() // AGENT-PLATFORM: feed (Brief 0082)
        platform.fetchNotificationsActivityCursorLimitReturnValue = .success(.init(needsAction: [], activity: [], nextActivityCursor: nil,
                                                                                   lastSeenAt: nil, unseenCount: 0))
        // What the opened chat's screens read, as `AgentFlowCoordinatorTests` gives them.
        platform.listMyPersonalAgentsReturnValue = .success(.init(agents: [], provisioningStatus: .ready))
        platform.fetchAgentRoomsAgentIDReturnValue = .success([])
        // Message reads the agent's page first: unread, it says nothing of the owner DM.
        platform.fetchAgentReadModelAgentIDReturnValue = .failure(.serverError(status: 503))
        // The session's onboarding asks for the AI consent as the store starts reading.
        platform.fetchAIConsentReturnValue = .success(AIConsent(isGranted: true, currentVersion: "1", decidedVersion: "1"))
        return try (platform, #require(userSession.agentsStore))
    }
    
    /// The person's two agents in the store; `.fails` leaves whose an agent is unknown.
    @discardableResult
    private func readTheAgentsSpaces(_ spacesRead: AgentProfileMock.SpacesRead = .answers) async throws -> AgentPlatformServiceMock {
        let (platform, store) = try configureTheAgentsSpaces(spacesRead)
        await store.reread(.spaces)
        switch spacesRead {
        case .answers:
            guard case .own = store.ownership(matrixUserID: AgentProfileMock.assistant.matrixUserID) else {
                Issue.record("The spaces didn't say the assistant is the person's own")
                return platform
            }
            #expect(store.ownership(matrixUserID: AgentProfileMock.othersAgentID) == .someoneElses)
        case .hangs, .fails:
            guard case .unknown = store.ownership(matrixUserID: AgentProfileMock.othersAgentID) else {
                Issue.record("The failed read still said whose the agent is")
                return platform
            }
        }
        return platform
    }
    
    /// The person's assistant as its screen holds it, whose owner DM does or doesn't reach them.
    private func readTheAssistant(ownerDMReachable: Bool, platform: AgentPlatformServiceMock) async throws -> AgentsStore {
        let store = try #require(userSession.agentsStore)
        let assistant = AgentProfileMock.assistant
        platform.fetchAgentReadModelAgentIDReturnValue = .success(AgentReadModel(agentID: assistant.agentID, matrixUserID: assistant.matrixUserID,
                                                                                 displayName: assistant.displayName, avatarMXC: nil,
                                                                                 kind: assistant.kind, visibility: assistant.visibility,
                                                                                 lifecycleState: assistant.lifecycleState, organizationID: "org-1",
                                                                                 roomCount: assistant.roomCount, activeToolCount: assistant.activeToolCount,
                                                                                 configVersionNumber: 1, persona: nil,
                                                                                 ownerDMReachable: ownerDMReachable))
        await store.reread(.agent(agentID: assistant.agentID))
        #expect(store.value(.agent(agentID: assistant.agentID))?.agent?.readModel.ownerDMReachable == ownerDMReachable)
        return store
    }
    
    private func messageAgent(_ matrixUserID: String, opens roomID: String) async throws {
        let opened = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: roomID)) }
        await userSessionFlowCoordinator.openDMWithAgent(matrixUserID: matrixUserID).value
        try await opened.fulfill()
        #expect(tabCoordinator?.selectedTab == .chats)
    }
    
    private func messageAgentOpensNothing(_ matrixUserID: String,
                                          lookup: Result<String?, ClientProxyError> = .success(nil),
                                          created: Result<String, ClientProxyError> = .success("2")) async throws {
        stubAgentDM(lookup)
        clientProxy.createRoomReturnValue = created
        let indicatorsBefore = userIndicatorController.submitIndicatorDelayCallsCount
        let noRoom = deferFailure(stateMachineFactory.chatsTabFlowStatePublisher, timeout: .milliseconds(300)) { state in
            if case .roomList(detailState: .room(roomID: _)?) = state { true } else { false }
        }
        
        await userSessionFlowCoordinator.openDMWithAgent(matrixUserID: matrixUserID).value
        try await noRoom.fulfill()
        
        if case .success = created {
            #expect(!clientProxy.createRoomCalled)
        }
        #expect(detailCoordinator == nil)
        let told = userIndicatorController.submitIndicatorDelayReceivedInvocations.dropFirst(indicatorsBefore)
            .filter { $0.indicator.id != UserSessionFlowCoordinator.agentDMLoadingIndicatorID }
        #expect(told.count == 1, "the person is told why nothing opened")
    }
    
    // MARK: - Calls (AGENT-PLATFORM, Brief 0067 call audit 2026-09-05)
    
    /// The user answered from CallKit, then pressed End while the room was
    /// still being looked up. The lookup used to resume into a fresh call
    /// screen — a new CallKit call, a MatrixRTC join, a published microphone —
    /// for a call the user had just refused. Now the resume sees the call's
    /// generation has moved and presents nothing.
    @Test
    func endingAnAnsweredCallDuringRoomLookupPresentsNothing() async throws {
        let ongoing = CurrentValueSubject<String?, Never>("1")
        callKitService.ongoingCallRoomIDPublisher = ongoing.asCurrentValuePublisher()
        let gate = LookupGate()
        clientProxy.roomForIdentifierClosure = { roomID in
            await gate.wait()
            return .joined(Self.callableRoom(id: roomID))
        }
        
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "1", isVoiceCall: true), animated: true)
        try await Task.sleep(for: .milliseconds(50))
        
        // End from the system UI: CallKit no longer holds the call.
        ongoing.send(nil)
        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        
        #expect(tabCoordinator?.overlayCoordinator == nil,
                "a call the user ended during the lookup must not come back as a call screen")
    }
    
    /// Control: the same route with the call still held presents the screen —
    /// the generation check must not swallow a legitimate answer.
    @Test
    func anAnsweredCallStillHeldAfterRoomLookupIsPresented() async throws {
        callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>("1").asCurrentValuePublisher()
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "1", isVoiceCall: true), animated: true)
        try await Task.sleep(for: .milliseconds(100))
        
        #expect(tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator)
    }

    // MARK: - A call placed from a screen waits for the members once (1.0.4, lane BA)

    /// A call placed from a screen in a DM whose members haven't loaded waits for them under the flow's loader, then
    /// presents its screen: the one wait on this path, never a blank one.
    @Test
    func aCallFromAScreenWaitsForTheMembersThenPresents() async throws {
        let (room, members) = try Self.dmWithMembersLoading(id: "!ba-dm:example.com")

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: room, voiceOnly: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(tabCoordinator?.overlayCoordinator == nil, "no screen before the members load")
        #expect(userIndicatorController.submitIndicatorDelayReceivedInvocations.contains { $0.indicator.id.contains("CallMembers") },
                "the wait shows a loader")

        members.send(Self.dmMembers)
        _ = try await waitForCallScreen(roomID: room.id)
        #expect(userIndicatorController.retractIndicatorWithIdReceivedInvocations.contains { $0.contains("CallMembers") })
    }

    /// A flow stopped during the wait (a switch to another account) presents nothing when the members arrive.
    @Test
    func aCallFromAScreenStoppedDuringTheWaitPresentsNothing() async throws {
        let (room, members) = try Self.dmWithMembersLoading(id: "!ba-dm:example.com")

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: room, voiceOnly: true)
        try await Task.sleep(for: .milliseconds(50))
        userSessionFlowCoordinator.stop()
        members.send(Self.dmMembers)
        try await Task.sleep(for: .milliseconds(300))

        #expect(tabCoordinator?.overlayCoordinator == nil)
        #expect(room.matrixRTCSessionCallsCount == 0, "no call session was opened")
    }

    /// A second tap during the wait doesn't make a second call screen: once the members arrive the first presents,
    /// and the second returns to it.
    @Test
    func twoCallsFromAScreenDuringTheWaitGiveOneCallScreen() async throws {
        let (room, members) = try Self.dmWithMembersLoading(id: "!ba-dm:example.com")
        let gate = LookupGate()
        try Self.holdJoin(of: room, on: gate)
        defer { gate.open() }

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: room, voiceOnly: true)
        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: room, voiceOnly: true)
        try await Task.sleep(for: .milliseconds(50))
        members.send(Self.dmMembers)
        let first = try await waitForCallScreen(roomID: room.id)
        try await Task.sleep(for: .milliseconds(200))

        #expect(tabCoordinator?.overlayCoordinator === first)
        #expect(room.matrixRTCSessionCallsCount == 1, "one call session")
    }

    // MARK: - A tap waiting for its members gives way to another room's call (1.0.4, lane BH)

    /// How another room's ring is answered while a tap waits for its members.
    enum AnswerDuringTheWait: CaseIterable {
        /// From CallKit: the call is live at once, its route not yet here when the wait ends.
        case callKit
        /// In the app: not CallKit's call until its screen registers, still on its way when the wait ends.
        case inAppStillOpening
        /// In the app, its screen already up when the wait ends.
        case inAppOnScreen
    }

    /// recheck of lane BA: a call placed from a screen waits up to a second for the DM's members; a ring for
    /// another room answered in that wait came up, then the tap presented its room as an outgoing call, which
    /// replaced the call just answered. The tap gives way: nothing presented for it, no call session.
    @Test("A call answered in another room while a tap waits for its members stays, and the tap presents nothing",
          arguments: AnswerDuringTheWait.allCases)
    mutating func aCallAnsweredDuringATapsMembersWaitStays(answer: AnswerDuringTheWait) async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        callKitService.isAcceptedRingLiveForRoomIDReturnValue = true
        startWithOnboardingDone()
        let (tapped, members) = try Self.dmWithMembersLoading(id: "!bh-tapped:example.com")
        let answeredRoomID = "!bh-answered:example.com"
        let answeredLookup = LookupGate()
        if answer == .inAppOnScreen {
            answeredLookup.open()
        }
        clientProxy.roomForIdentifierClosure = { roomID in
            await answeredLookup.wait()
            return .joined(Self.callableRoom(id: roomID))
        }

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: tapped, voiceOnly: true)
        try await Task.sleep(for: .milliseconds(50))
        switch answer {
        case .callKit:
            callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>(answeredRoomID).asCurrentValuePublisher()
        case .inAppStillOpening, .inAppOnScreen:
            ringActions.send(.startInAppRinging(roomID: answeredRoomID, callerDisplayName: "Bob", callerAvatarData: nil,
                                                isVoiceCall: true, rtcNotificationID: nil, receiverID: nil))
            try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
            let incoming = try #require(tabCoordinator?.fullScreenCoverCoordinator as? NativeCallIncomingScreenCoordinator)
            incoming.send(.accept)
            try await waitFor { clientProxy.roomForIdentifierReceivedInvocations.contains(answeredRoomID) }
        }
        if answer == .inAppOnScreen {
            _ = try await waitForCallScreen(roomID: answeredRoomID)
        }

        members.send(Self.dmMembers)
        try await Task.sleep(for: .milliseconds(200))
        #expect((tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)?.callRoomID != tapped.id, "nothing presented for the tap")

        if answer == .callKit {
            userSessionFlowCoordinator.handleAppRoute(.call(roomID: answeredRoomID, isVoiceCall: true), animated: false)
        }
        answeredLookup.open()
        let answered = try await waitForCallScreen(roomID: answeredRoomID)
        try await Task.sleep(for: .milliseconds(200))
        #expect(tabCoordinator?.overlayCoordinator === answered, "the answered call stays on screen")
        #expect(tapped.matrixRTCSessionCallsCount == 0, "no call session for the tap")
    }

    /// The tap gives way only to a call that came during its wait: one there before the tap is still replaced by the
    /// outgoing call, as a tap without a wait does, also when CallKit gets it only during the wait (an outgoing call
    /// is CallKit's once it rings; review of lane BH). Lane BZ: told by its CallKit call where it has one at the
    /// tap, by its room where it has none yet.
    @Test("A call from a screen still replaces a call there before the tap", arguments: [false, true], [false, true])
    mutating func aCallFromAScreenStillReplacesACallLiveBeforeTheTap(registeredDuringTheWait: Bool, withCallKitIDs: Bool) async throws {
        let calls = MockCallKitCalls()
        if withCallKitIDs {
            serveCallKitIDs(from: calls)
        }
        startWithOnboardingDone()
        let liveRoomID = "!bh-live:example.com"
        let ongoing = CurrentValueSubject<String?, Never>(registeredDuringTheWait ? nil : liveRoomID)
        callKitService.ongoingCallRoomIDPublisher = ongoing.asCurrentValuePublisher()
        if !registeredDuringTheWait {
            calls.byRoom[liveRoomID] = UUID()
        }
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: liveRoomID, isVoiceCall: true), animated: false)
        _ = try await waitForCallScreen(roomID: liveRoomID)
        let (tapped, members) = try Self.dmWithMembersLoading(id: "!bh-tapped:example.com")

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: tapped, voiceOnly: true)
        try await Task.sleep(for: .milliseconds(50))
        calls.byRoom[liveRoomID] = calls.byRoom[liveRoomID] ?? UUID()
        ongoing.send(liveRoomID)
        members.send(Self.dmMembers)

        _ = try await waitForCallScreen(roomID: tapped.id)
        #expect(tapped.matrixRTCSessionCallsCount == 1)
    }

    /// A call parked at the tap is one that was there before it: brought forward during the wait (a swap, or the
    /// active call ending), it is still replaced by the tapped room's call, as the call on screen would be.
    /// Lane BZ: the same call by its CallKit call too.
    @Test(arguments: [false, true])
    mutating func aParkedCallBroughtForwardDuringTheWaitDoesNotStopTheTap(withCallKitIDs: Bool) async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        if withCallKitIDs {
            let calls = MockCallKitCalls()
            calls.byRoom = ["!bh-parked:example.com": UUID(), "!bh-active:example.com": UUID()]
            serveCallKitIDs(from: calls)
        }
        startWithOnboardingDone()
        let parkedRoom = Self.callableRoom(id: "!bh-parked:example.com")
        let activeRoom = Self.callableRoom(id: "!bh-active:example.com")
        let joins = [LookupGate(), LookupGate()]
        try Self.holdJoin(of: parkedRoom, on: joins[0])
        try Self.holdJoin(of: activeRoom, on: joins[1])
        defer { joins.forEach { $0.open() } }
        let rooms = [parkedRoom, activeRoom]
        clientProxy.roomForIdentifierClosure = { roomID in rooms.first { $0.id == roomID }.map { .joined($0) } }
        let ongoing = CurrentValueSubject<String?, Never>(parkedRoom.id)
        let held = CurrentValueSubject<CallKitHeldCall?, Never>(nil)
        callKitService.ongoingCallRoomIDPublisher = ongoing.asCurrentValuePublisher()
        callKitService.heldCallPublisher = held.asCurrentValuePublisher()
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: parkedRoom.id, isVoiceCall: true), animated: false)
        let parkedScreen = try await waitForCallScreen(roomID: parkedRoom.id)
        // A second call answered: the first one parks behind it.
        held.send(CallKitHeldCall(roomID: parkedRoom.id, displayName: "Parked"))
        ongoing.send(activeRoom.id)
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: activeRoom.id, isVoiceCall: true), animated: false)
        _ = try await waitForCallScreen(roomID: activeRoom.id)
        #expect(parkedScreen.isParked, "precondition: a call is parked at the tap")
        let (tapped, members) = try Self.dmWithMembersLoading(id: "!bh-tapped:example.com")

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: tapped, voiceOnly: true)
        try await Task.sleep(for: .milliseconds(50))
        // The parked call comes forward during the wait.
        held.send(CallKitHeldCall(roomID: activeRoom.id, displayName: "Active"))
        ongoing.send(parkedRoom.id)
        ringActions.send(.activeCallChanged(roomID: parkedRoom.id))
        try await waitFor { tabCoordinator?.overlayCoordinator === parkedScreen }
        members.send(Self.dmMembers)

        _ = try await waitForCallScreen(roomID: tapped.id)
        #expect(tapped.matrixRTCSessionCallsCount == 1)
    }

    /// AGENT-PLATFORM (1.0.5, review N3): a parked call (held behind the live one) whose ring is refused can't show its
    /// alert without holding the live call, so it ends, as a minimised refused ring did before; the live call stays.
    @Test
    mutating func aParkedCallsRefusedRingEndsItBehindTheLiveCall() async throws {
        startWithOnboardingDone()
        let parkedRoom = Self.callableRoom(id: "!n3-parked:example.com")
        let activeRoom = Self.callableRoom(id: "!n3-active:example.com")
        let parkedSession = try #require(try parkedRoom.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        let refusal = NativeCallRingRefusal(userID: "@bob:matrix.org", insecureDevices: ["BOBPHONE"])
        let join = LookupGate()
        parkedSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            await join.wait()
            return .failure(.ringRefused(refusal))
        }
        defer { join.open() }
        let rooms = [parkedRoom, activeRoom]
        clientProxy.roomForIdentifierClosure = { roomID in rooms.first { $0.id == roomID }.map { .joined($0) } }
        let ongoing = CurrentValueSubject<String?, Never>(parkedRoom.id)
        let held = CurrentValueSubject<CallKitHeldCall?, Never>(nil)
        callKitService.ongoingCallRoomIDPublisher = ongoing.asCurrentValuePublisher()
        callKitService.heldCallPublisher = held.asCurrentValuePublisher()
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: parkedRoom.id, isVoiceCall: true), animated: false)
        let parkedScreen = try await waitForCallScreen(roomID: parkedRoom.id)
        held.send(CallKitHeldCall(roomID: parkedRoom.id, displayName: "Parked"))
        ongoing.send(activeRoom.id)
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: activeRoom.id, isVoiceCall: true), animated: false)
        let activeScreen = try await waitForCallScreen(roomID: activeRoom.id)
        try #require(parkedScreen.isParked, "precondition: the first call is parked")

        join.open()
        try await waitFor { !parkedScreen.isParked }
        try await waitFor { callKitService.tearDownCallSessionForRoomIDCallKitIDReceivedInvocations.contains { $0.roomID == parkedRoom.id } }

        #expect(parkedScreen.hasCallEnded, "the parked call ended")
        #expect(tabCoordinator?.overlayCoordinator === activeScreen, "the live call stays on screen")
        #expect(tabCoordinator?.overlayPresentationMode == .fullScreen)
        #expect(!callKitService.swapCallsCalled, "the live call isn't held for the alert")
    }

    /// The fact the guard reads, through the real service: CallKit's answer makes its call ongoing before its route
    /// reaches the flow (here it never does), so a tap whose wait ends in between presents nothing.
    @Test
    mutating func aCallKitAnswerDuringATapsMembersWaitKeepsTheTapFromPresenting() async throws {
        let answeredRoomID = "!bh-answered:example.com"
        let callProvider = CXProviderMock(.init())
        let service = CallKitService(callProvider: callProvider, callController: CallControllerStub(), roomRouting: recents.routing)
        service.observeSessions(.init([userSession]))
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        startCoordinator(callKitService: service)
        let (tapped, members) = try Self.dmWithMembersLoading(id: "!bh-tapped:example.com")

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: tapped, voiceOnly: true)
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30)
        push.dict[CallKitNotificationKey.receiverID.rawValue] = userSession.clientProxy.userID
        push.dict[CallKitNotificationKey.roomID.rawValue] = answeredRoomID
        await waitForConfirmation { confirmation in
            service.pushRegistry(PKPushRegistry(queue: nil), didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        let callKitID = try #require(callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last?.uuid)
        service.provider(CXProvider(configuration: CXProviderConfiguration()), perform: CXAnswerCallAction(call: callKitID))
        members.send(Self.dmMembers)
        try await Task.sleep(for: .milliseconds(200))

        #expect(tabCoordinator?.overlayCoordinator == nil, "nothing presented for the tap")
        #expect(tapped.matrixRTCSessionCallsCount == 0, "no call session for the tap")
        #expect(service.ongoingCallRoomIDPublisher.value == answeredRoomID, "the answered call stays")
    }

    /// The tapped room's own ring answered during the wait is the same call: the tap presents it once the members
    /// load, while the answer still looks its room up, and the answer returns to that screen. One screen, one session.
    @Test
    mutating func aTapsOwnRoomAnsweredDuringTheWaitGivesOneCallScreen() async throws {
        startWithOnboardingDone()
        let (tapped, members) = try Self.dmWithMembersLoading(id: "!bh-tapped:example.com")
        let join = LookupGate()
        try Self.holdJoin(of: tapped, on: join)
        defer { join.open() }
        let answerLookup = LookupGate()
        clientProxy.roomForIdentifierClosure = { _ in
            await answerLookup.wait()
            return .joined(tapped)
        }

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: tapped, voiceOnly: true)
        try await Task.sleep(for: .milliseconds(50))
        callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>(tapped.id).asCurrentValuePublisher()
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: tapped.id, isVoiceCall: true), animated: false)
        try await waitFor { clientProxy.roomForIdentifierReceivedInvocations.contains(tapped.id) }

        members.send(Self.dmMembers)
        let screen = try await waitForCallScreen(roomID: tapped.id)
        answerLookup.open()
        try await Task.sleep(for: .milliseconds(300))

        #expect(tabCoordinator?.overlayCoordinator === screen, "the answer returns to the tap's screen")
        #expect(tapped.matrixRTCSessionCallsCount == 1, "one call session")
    }

    /// How a call there at the tap ends and its room's new ring is answered, all inside one members wait.
    enum RedialAnsweredDuringTheWait: CaseIterable {
        /// From CallKit: the new call is live at once, its route not yet here when the wait ends.
        case callKit
        /// In the app, its screen already up when the wait ends.
        case inAppOnScreen
        /// In the app, its screen up when the wait ends but not CallKit's call yet (a refused ring, its registration
        /// not landed): the screen alone tells the tap.
        case inAppOnScreenNotRegistered
    }

    /// recheck of lane BH: the guard knew the calls there at the tap by room, so a call there that ended, whose
    /// room rang again and was answered within one wait (up to 5 s for an ambiguous DM), read as the call there before
    /// the tap, and the tap's outgoing call replaced the one just answered. Told by its CallKit call it is a new call:
    /// the tap gives way (lane BZ).
    @Test("A redial of a call there at the tap answered during the wait stays, and the tap presents nothing",
          arguments: RedialAnsweredDuringTheWait.allCases)
    mutating func aRedialAnsweredDuringATapsMembersWaitStays(answer: RedialAnsweredDuringTheWait) async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        callKitService.isAcceptedRingLiveForRoomIDReturnValue = true
        let calls = MockCallKitCalls()
        serveCallKitIDs(from: calls)
        startWithOnboardingDone()
        let redialedRoomID = "!bz-redialed:example.com"
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        let ongoing = CurrentValueSubject<String?, Never>(redialedRoomID)
        callKitService.ongoingCallRoomIDPublisher = ongoing.asCurrentValuePublisher()
        let firstCallKitID = UUID()
        calls.byRoom[redialedRoomID] = firstCallKitID
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: redialedRoomID, isVoiceCall: true), animated: false)
        let first = try await waitForCallScreen(roomID: redialedRoomID)
        #expect(first.callKitID == firstCallKitID, "precondition: the call there at the tap is CallKit's")
        let (tapped, members) = try Self.dmWithMembersLoading(id: "!bz-tapped:example.com")

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: tapped, voiceOnly: true)
        try await Task.sleep(for: .milliseconds(50))
        // The call there at the tap ends...
        ongoing.send(nil)
        calls.byRoom[redialedRoomID] = nil
        ringActions.send(.endCall(roomID: redialedRoomID))
        try await waitFor { tabCoordinator?.overlayCoordinator == nil }
        // ...and its room rings again and is answered.
        let redialCallKitID = UUID()
        calls.byRoom[redialedRoomID] = redialCallKitID
        switch answer {
        case .callKit:
            ongoing.send(redialedRoomID)
        case .inAppOnScreen, .inAppOnScreenNotRegistered:
            ringActions.send(.startInAppRinging(roomID: redialedRoomID, callerDisplayName: "Bob", callerAvatarData: nil,
                                                isVoiceCall: true, rtcNotificationID: nil, receiverID: nil))
            try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
            let incoming = try #require(tabCoordinator?.fullScreenCoverCoordinator as? NativeCallIncomingScreenCoordinator)
            incoming.send(.accept)
            let answered = try await waitForCallScreen(roomID: redialedRoomID)
            #expect(answered !== first && answered.callKitID == redialCallKitID, "precondition: the redial's own screen")
            if answer == .inAppOnScreen {
                ongoing.send(redialedRoomID)
            }
        }

        members.send(Self.dmMembers)
        try await Task.sleep(for: .milliseconds(200))
        #expect((tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)?.callRoomID != tapped.id, "nothing presented for the tap")

        if answer == .callKit {
            userSessionFlowCoordinator.handleAppRoute(.call(roomID: redialedRoomID, isVoiceCall: true), animated: false)
        }
        let answered = try await waitForCallScreen(roomID: redialedRoomID)
        try await Task.sleep(for: .milliseconds(200))
        #expect(tabCoordinator?.overlayCoordinator === answered, "the answered call stays on screen")
        #expect(answered.callKitID == redialCallKitID)
        #expect(tapped.matrixRTCSessionCallsCount == 0, "no call session for the tap")
    }

    /// Review of lane BZ: the screen there at the tap can take a new call of its room, an in-app ring of the room
    /// accepted into it during the wait (`returnToCallScreen` binds it to the ring's CallKit call). That is a new call,
    /// though the screen is the same: the tap gives way and the screen keeps its new call.
    @Test
    mutating func aRingAcceptedIntoTheScreenThereAtTheTapDuringTheWaitStays() async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        callKitService.isAcceptedRingLiveForRoomIDReturnValue = true
        let calls = MockCallKitCalls()
        serveCallKitIDs(from: calls)
        startWithOnboardingDone()
        let roomID = "!bz-rebound:example.com"
        // The screen's call stays connecting, so it hasn't ended when the ring comes back to it.
        let room = Self.callableRoom(id: roomID)
        let join = LookupGate()
        try Self.holdJoin(of: room, on: join)
        defer { join.open() }
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        let ongoing = CurrentValueSubject<String?, Never>(roomID)
        callKitService.ongoingCallRoomIDPublisher = ongoing.asCurrentValuePublisher()
        calls.byRoom[roomID] = UUID()
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: roomID, isVoiceCall: true), animated: false)
        let screen = try await waitForCallScreen(roomID: roomID)
        let (tapped, members) = try Self.dmWithMembersLoading(id: "!bz-tapped:example.com")

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: tapped, voiceOnly: true)
        try await Task.sleep(for: .milliseconds(50))
        // The room's call there at the tap is over in CallKit; its new ring, accepted in the app, is not CallKit's
        // call until it registers, and comes back to the screen still up.
        ongoing.send(nil)
        let ringCallKitID = UUID()
        calls.byRoom[roomID] = ringCallKitID
        ringActions.send(.startInAppRinging(roomID: roomID, callerDisplayName: "Bob", callerAvatarData: nil,
                                            isVoiceCall: true, rtcNotificationID: nil, receiverID: nil))
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        let incoming = try #require(tabCoordinator?.fullScreenCoverCoordinator as? NativeCallIncomingScreenCoordinator)
        incoming.send(.accept)
        try await waitFor { screen.callKitID == ringCallKitID }
        #expect(tabCoordinator?.overlayCoordinator === screen, "precondition: the ring came back to the screen there at the tap")

        members.send(Self.dmMembers)
        try await Task.sleep(for: .milliseconds(200))
        #expect(tabCoordinator?.overlayCoordinator === screen, "the accepted ring stays on screen")
        #expect(screen.callKitID == ringCallKitID)
        #expect(tapped.matrixRTCSessionCallsCount == 0, "no call session for the tap")
    }

    /// Review of lane BZ: a room whose calls at the tap were one with a CallKit ID (CallKit's) and one without (its
    /// screen, not registered yet) is told by room, as before lane BZ: a CallKit ID new since the tap there doesn't
    /// stop the tap, whose outgoing call replaces the room's call.
    @Test
    mutating func aRoomWithAndWithoutACallKitIDAtTheTapIsToldByRoom() async throws {
        let calls = MockCallKitCalls()
        serveCallKitIDs(from: calls)
        startWithOnboardingDone()
        let liveRoomID = "!bz-mixed:example.com"
        let ongoing = CurrentValueSubject<String?, Never>(nil)
        callKitService.ongoingCallRoomIDPublisher = ongoing.asCurrentValuePublisher()
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: liveRoomID, isVoiceCall: true), animated: false)
        let screen = try await waitForCallScreen(roomID: liveRoomID)
        calls.byRoom[liveRoomID] = UUID()
        ongoing.send(liveRoomID)
        #expect(screen.callKitID == nil, "precondition: the screen's call has no CallKit ID at the tap")
        let (tapped, members) = try Self.dmWithMembersLoading(id: "!bz-tapped:example.com")

        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: tapped, voiceOnly: true)
        try await Task.sleep(for: .milliseconds(50))
        calls.byRoom[liveRoomID] = UUID()
        members.send(Self.dmMembers)

        _ = try await waitForCallScreen(roomID: tapped.id)
        #expect(tapped.matrixRTCSessionCallsCount == 1)
    }

    /// The mock's CallKit calls by room: what `callKitID(forRoomID:)` reads, and so what a call screen is opened for.
    private func serveCallKitIDs(from calls: MockCallKitCalls) {
        callKitService.callKitIDForRoomIDClosure = { calls.byRoom[$0] }
        // A screen registers the call it was opened for.
        callKitService.setupCallSessionRoomIDRoomDisplayNameIsVoiceCallCallKitIDUserIDPersonIDClosure = { _, _, _, callKitID, _, _ in callKitID }
    }

    private static var dmMembers: [RoomMemberProxyProtocol] {
        [RoomMemberProxyMock.mockMe, RoomMemberProxyMock.mockAlice]
    }

    /// A callable DM of me and Alice whose members are still loading: the list is empty until the test sends it.
    private static func dmWithMembersLoading(id: String) throws -> (JoinedRoomProxyMock, CurrentValueSubject<[RoomMemberProxyProtocol], Never>) {
        let room = callableRoom(id: id)
        let roomInfo = try #require(room.infoPublisher.value as? RoomInfoProxyMock)
        roomInfo.isDirect = true
        roomInfo.isDM = true
        roomInfo.joinedMembersCount = 2
        roomInfo.activeMembersCount = 2
        roomInfo.invitedMembersCount = 0
        roomInfo.serviceMembers = []
        roomInfo.activeServiceMembersCount = 0
        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([])
        room.membersPublisher = members.asCurrentValuePublisher()
        return (room, members)
    }

    // MARK: - The chat behind the call screen or another tab (1.0.4, defect #30's remainder)

    /// A session with nothing to onboard: onboarding is a cover over the tabs, which would hide the chat.
    private mutating func startWithOnboardingDone(configureSettings: (AppSettings) -> Void = { _ in }) {
        userSession.userSettings.account.hasRunIdentityConfirmationOnboarding = true
        startCoordinator(callKitService: callKitService) { settings in
            settings.hasRunNotificationPermissionsOnboarding = true
            configureSettings(settings)
        }
    }

    /// A chat open in Chats isn't in front of you while another tab is: rows arriving keep "New" and wait for their
    /// receipt. `RoomScreenCoordinator.isChatOnTop` is the last thing the room's flow told its timeline.
    @Test
    mutating func aChatOpenInChatsIsCoveredWhileAnotherTabIsSelected() async throws {
        startWithOnboardingDone()
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let room = try #require(detailNavigationStack?.rootCoordinator as? RoomScreenCoordinator)
        try await waitFor { room.isChatOnTop }

        tabCoordinator?.selectedTab = .feed
        try await waitFor { !room.isChatOnTop }
        #expect(!room.isChatOnTop, "the Feed tab hides the chat")

        tabCoordinator?.selectedTab = .chats
        try await waitFor { room.isChatOnTop }
        #expect(room.isChatOnTop, "back in Chats, the chat is in front of you again")
    }

    /// The settings route chooses the Settings tab, which hides the chat as a tap on the tab does.
    @Test
    mutating func aRouteToAnotherTabCoversTheOpenChat() async throws {
        startWithOnboardingDone()
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let room = try #require(detailNavigationStack?.rootCoordinator as? RoomScreenCoordinator)

        try await process(route: .settings)
        #expect(tabCoordinator?.selectedTab == .settings)
        try await waitFor { !room.isChatOnTop }
        #expect(!room.isChatOnTop)
    }

    /// AGENT-PLATFORM (1.0.5): the call's minimise and its assistant-profile exit both ask for the floating window
    /// before the call steps aside (the window decides whether it can open; otherwise the bar).
    @Test
    mutating func minimiseAndTheProfileExitAskForTheFloatingWindow() async throws {
        startWithOnboardingDone()
        callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>("1").asCurrentValuePublisher()
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "1", isVoiceCall: false), animated: true)
        try await waitFor { tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator }
        let call = try #require(tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)

        call.sendForTesting(.minimize)
        #expect(call.pictureInPictureStartRequests == 1)
        #expect(tabCoordinator?.overlayPresentationMode == .minimized)

        tabCoordinator?.setOverlayPresentationMode(.fullScreen)
        call.sendForTesting(.showProfile(userID: "@agent:matrix.org"))
        #expect(call.pictureInPictureStartRequests == 2)
        #expect(tabCoordinator?.overlayPresentationMode == .minimized)
    }

    /// The call screen is drawn over the tabs, so the chat behind it isn't watched; its bar leaves the chat in front of you.
    @Test
    mutating func anOpenChatIsCoveredWhileTheCallScreenIsFullScreen() async throws {
        startWithOnboardingDone()
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let room = try #require(detailNavigationStack?.rootCoordinator as? RoomScreenCoordinator)
        try await waitFor { room.isChatOnTop }
        callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>("1").asCurrentValuePublisher()
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }

        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "1", isVoiceCall: true), animated: true)
        try await waitFor { tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator }
        #expect(tabCoordinator?.overlayPresentationMode == .fullScreen)
        try await waitFor { !room.isChatOnTop }
        #expect(!room.isChatOnTop, "the call screen covers the chat")

        tabCoordinator?.setOverlayPresentationMode(.minimized)
        try await waitFor { room.isChatOnTop }
        #expect(room.isChatOnTop, "the call's bar leaves the chat in front of you")

        tabCoordinator?.setOverlayPresentationMode(.fullScreen)
        try await waitFor { !room.isChatOnTop }
        #expect(!room.isChatOnTop, "back to the call screen")
    }

    /// The in-app ring is a cover over the tabs: the chat behind it isn't watched until the ring goes.
    @Test
    mutating func theInAppRingCoversTheOpenChat() async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        startWithOnboardingDone()
        try await process(route: .room(roomID: "1", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "1")))
        let room = try #require(detailNavigationStack?.rootCoordinator as? RoomScreenCoordinator)
        try await waitFor { room.isChatOnTop }
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }

        ringActions.send(.startInAppRinging(roomID: "2", callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true, rtcNotificationID: nil, receiverID: nil))
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        try await waitFor { !room.isChatOnTop }
        #expect(!room.isChatOnTop, "the ring covers the chat")

        ringActions.send(.stopInAppRinging(roomID: "2"))
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator == nil }
        try await waitFor { room.isChatOnTop }
        #expect(room.isChatOnTop, "the ring gone, the chat is in front of you again")
    }

    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): the switch for another account's answered call stops this flow
    /// without ending that call; a stop for any other call still ends whatever is live.
    @Test("Stopping for the account switched to keeps the call kept for it, and a stop naming another call ends the live one",
          arguments: [true, false])
    mutating func stoppingForASwitchKeepsOnlyTheNamedCall(namesTheLiveCall: Bool) async throws {
        let roomID = "!answered:example.com"
        let callProvider = CXProviderMock(.init())
        let service = CallKitService(callProvider: callProvider, callController: CallControllerStub(), roomRouting: recents.routing)
        service.observeSessions(.init([userSession]))
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        startCoordinator(callKitService: service)
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30)
        push.dict[CallKitNotificationKey.receiverID.rawValue] = "@another:example.com"
        push.dict[CallKitNotificationKey.roomID.rawValue] = roomID
        await waitForConfirmation { confirmation in
            service.pushRegistry(PKPushRegistry(queue: nil), didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        let callKitID = try #require(callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last?.uuid)
        service.provider(CXProvider(configuration: CXProviderConfiguration()), perform: CXAnswerCallAction(call: callKitID))
        #expect(service.ongoingCallRoomIDPublisher.value == roomID, "precondition: another account's answered call is live")

        userSessionFlowCoordinator.stop(keepingCallInRoomID: namesTheLiveCall ? roomID : "!other:example.com")

        #expect(service.ongoingCallRoomIDPublisher.value == (namesTheLiveCall ? roomID : nil))
    }

    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): as an outgoing call it would have ended the call kept for the switch.
    @Test("A call screen still opening when its flow stops for a switch doesn't show, and leaves the answered call alone")
    mutating func anOpeningCallScreenOfAStoppedFlowDoesNotShow() async throws {
        let outgoingRoomID = "!outgoing:example.com"
        let answeredRoomID = "!answered:example.com"
        let callProvider = CXProviderMock(.init())
        let service = CallKitService(callProvider: callProvider, callController: CallControllerStub(), roomRouting: recents.routing)
        service.observeSessions(.init([userSession]))
        let gate = LookupGate()
        clientProxy.roomForIdentifierClosure = { roomID in
            if roomID == outgoingRoomID {
                await gate.wait()
            }
            return .joined(Self.callableRoom(id: roomID))
        }
        startCoordinator(callKitService: service)
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: outgoingRoomID, isVoiceCall: true), animated: false)
        try await waitFor { clientProxy.roomForIdentifierReceivedInvocations.contains(outgoingRoomID) }

        // Another account's banner answered during the lookup, and the app switching to it.
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30)
        push.dict[CallKitNotificationKey.receiverID.rawValue] = "@another:example.com"
        push.dict[CallKitNotificationKey.roomID.rawValue] = answeredRoomID
        await waitForConfirmation { confirmation in
            service.pushRegistry(PKPushRegistry(queue: nil), didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        let answered = try #require(callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last?.uuid)
        service.provider(CXProvider(configuration: CXProviderConfiguration()), perform: CXAnswerCallAction(call: answered))
        userSessionFlowCoordinator.stop(keepingCallInRoomID: answeredRoomID)

        gate.open()
        // The opening screen has given up once nothing counts as a call screen any more.
        try await waitFor { !userSessionFlowCoordinator.hasCallScreen }

        #expect(tabCoordinator?.overlayCoordinator == nil, "no screen for the stopped flow")
        #expect(service.ongoingCallRoomIDPublisher.value == answeredRoomID)
    }

    @Test("A call screen whose flow stops while it waits for the DM's members doesn't show")
    mutating func aCallScreenWhoseFlowStopsDuringTheMembersWaitDoesNotShow() async throws {
        let roomID = "!dm:example.com"
        let room = Self.callableRoom(id: roomID)
        room.infoPublisher = CurrentValueSubject<RoomInfoProxyProtocol, Never>(RoomInfoProxyMock(.init(id: roomID,
                                                                                                       isDirect: true,
                                                                                                       members: [.mockMe, .mockAlice]))).asCurrentValuePublisher()
        final class Reads {
            var count = 0
        }
        let reads = Reads()
        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([])
        // Read first by the wait for the members, past the lookup and its check of the flow.
        room.membersPublisher = members.asCurrentValuePublisher().map { members in
            reads.count += 1
            return members
        }
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        startWithOnboardingDone()
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: roomID, isVoiceCall: true), animated: false)
        try await waitFor { reads.count > 0 }

        userSessionFlowCoordinator.stop(keepingCallInRoomID: nil)
        members.send([RoomMemberProxyMock.mockMe, RoomMemberProxyMock.mockAlice])

        try await waitFor { !userSessionFlowCoordinator.hasCallScreen }
        #expect(tabCoordinator?.overlayCoordinator == nil, "the stopped flow shows no call")
    }

    /// AGENT-PLATFORM (1.0.4): a Recents redial into a room this account hasn't joined places nothing and says why.
    @Test("A call into a room this account hasn't joined places nothing and says to open the chat")
    mutating func aCallIntoARoomNotJoinedSaysToOpenTheChat() async throws {
        clientProxy.roomForIdentifierClosure = { _ in nil }
        startWithOnboardingDone()
        
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "!not-joined:example.com", isVoiceCall: true), animated: false)
        try await waitFor { callKitService.tearDownCallSessionForRoomIDCalled }
        
        #expect(userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title).filter { $0 == "Open the chat to call back." }.count == 1)
        #expect(callKitService.tearDownCallSessionForRoomIDReceivedInvocations == ["!not-joined:example.com"])
        #expect(!userSessionFlowCoordinator.hasCallScreen, "no call placed")
    }
    
    @Test("Stopping for a switch that keeps a call gives up this account's accepted in-app ring")
    mutating func stoppingForASwitchGivesUpThisAccountsAcceptedRing() {
        callKitService.ongoingCallRoomIDPublisher = .init(.init("!answered:example.com"))
        startWithOnboardingDone()

        userSessionFlowCoordinator.stop(keepingCallInRoomID: "!answered:example.com")

        #expect(callKitService.declineAcceptedInAppRingOfAccountReceivedInvocations == [clientProxy.userID])
        #expect(!callKitService.tearDownCallSessionForRoomIDCalled)
    }

    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): accepting it here would join as this flow's account.
    @Test("Another account's in-app ring isn't shown in this account's flow; this account's is")
    mutating func anotherAccountsInAppRingIsNotShown() async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        startWithOnboardingDone()

        ringActions.send(.startInAppRinging(roomID: "2", callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true, rtcNotificationID: nil, receiverID: "@other:spiral.md"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(tabCoordinator?.fullScreenCoverCoordinator == nil)

        ringActions.send(.startInAppRinging(roomID: "3", callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true, rtcNotificationID: nil, receiverID: clientProxy.userID))
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        #expect(tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator)
        #expect(callKitService.inAppRingShownRoomIDReceivedInvocations == ["3"], "only the ring shown is a call in progress")
    }

    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): a flow stopped another way than a switch (a forced sign-out, a clear
    /// cache) left its ring counted as shown, and every switch refused for a ring nobody saw.
    @Test("A flow that stops takes its in-app ring down and says so; once stopped, it shows and reports no ring")
    mutating func aStoppedFlowShowsNoRing() async throws {
        let ringActions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.actions = ringActions.eraseToAnyPublisher()
        startWithOnboardingDone()
        ringActions.send(.startInAppRinging(roomID: "3", callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true, rtcNotificationID: nil, receiverID: clientProxy.userID))
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }

        userSessionFlowCoordinator.stop()

        #expect(callKitService.inAppRingHiddenRoomIDReceivedInvocations == ["3"])
        #expect(!(tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator), "its screen is down")

        ringActions.send(.startInAppRinging(roomID: "4", callerDisplayName: "Bob", callerAvatarData: nil, isVoiceCall: true, rtcNotificationID: nil, receiverID: clientProxy.userID))
        try await Task.sleep(for: .milliseconds(100))
        #expect(callKitService.inAppRingShownRoomIDReceivedInvocations == ["3"], "nothing reported by the stopped flow")
    }

    /// AGENT-PLATFORM (1.0.4, lane BU round 5): every way out of the account's flow (Add account, a switch, sign-out,
    /// clearing the cache) stops it, with or without the account still signed in; a sign-in flow run from its Settings
    /// is cancelled there and says nothing over what follows.
    @Test(arguments: [false, true])
    mutating func stoppingTheFlowSilencesItsSettingsSignInFlow(accountStaysSignedIn: Bool) async throws {
        startWithOnboardingDone()
        let flow = try #require(userSessionFlowCoordinator)
        let settings = try #require(Mirror(reflecting: flow).descendant("settingsFlowCoordinator") as? SettingsFlowCoordinator)
        let held = OSAllocatedUnfairLock(initialState: true)
        let sawCancel = OSAllocatedUnfairLock(initialState: false)
        let task = settings.runSignInFlow(account: settings.signInFlowAccount) {
            while held.withLock({ $0 }) {
                try? await Task.sleep(for: .milliseconds(10))
            }
            sawCancel.withLock { $0 = Task.isCancelled }
            return UserIndicator(title: "Sign-in phrase added")
        }
        
        if accountStaysSignedIn {
            userSessionFlowCoordinator.stopShowingAccount()
        } else {
            userSessionFlowCoordinator.stop()
        }
        held.withLock { $0 = false }
        await task.value
        
        #expect(sawCancel.withLock { $0 })
        #expect(!userIndicatorController.submitIndicatorDelayReceivedInvocations.contains { $0.indicator.title == "Sign-in phrase added" })
    }

    /// AGENT-PLATFORM (1.0.4, lane BU round 6): on the Mac, Settings opens in its own window with its own flow; the
    /// account's flow stopping stops that one too, not left to the window's teardown.
    @Test
    mutating func stoppingTheFlowSilencesItsMacSettingsWindowsSignInFlow() async throws {
        startWithOnboardingDone()
        let flow = try #require(userSessionFlowCoordinator)
        let flowParameters = try #require(Mirror(reflecting: flow).descendant("flowParameters") as? CommonFlowParameters)
        let windowManager = try #require(flowParameters.windowManager as? WindowManagerMock)
        windowManager.secondaryWindowsEnabled = true
        flow.isiOSAppOnMac = true
        flow.handleAppRoute(.settings, animated: false)
        let settings = try #require(windowManager.registerCoordinatorFlowCoordinatorForWindowTypeReceivedArguments?.flowCoordinator as? SettingsFlowCoordinator)
        let held = OSAllocatedUnfairLock(initialState: true)
        let sawCancel = OSAllocatedUnfairLock(initialState: false)
        let task = settings.runSignInFlow(account: settings.signInFlowAccount) {
            while held.withLock({ $0 }) {
                try? await Task.sleep(for: .milliseconds(10))
            }
            sawCancel.withLock { $0 = Task.isCancelled }
            return UserIndicator(title: "Sign-in phrase added")
        }
        
        flow.stop()
        held.withLock { $0 = false }
        await task.value
        
        #expect(sawCancel.withLock { $0 })
        #expect(!userIndicatorController.submitIndicatorDelayReceivedInvocations.contains { $0.indicator.title == "Sign-in phrase added" })
    }

    /// Every tab's split hears from its tab whether it's showing, so a tab added without that would fail here: a split in
    /// no tab counts as showing.
    @Test
    mutating func everyTabsSplitIsShowingOnlyWhileItsTabIs() throws {
        startWithOnboardingDone { $0.spacesEnabled = true }
        let tabCoordinator = try #require(tabCoordinator)
        let splits = zip(tabCoordinator.tabTags, tabCoordinator.tabCoordinators).compactMap { tag, coordinator in
            (coordinator as? NavigationSplitCoordinator).map { (tag, $0) }
        }
        #expect(splits.map(\.0) == [.chats, .feed, .spaces, .agents])

        for (tag, split) in splits {
            tabCoordinator.selectedTab = tag
            #expect(split.isShowing(), "\(tag) selected")
            tabCoordinator.selectedTab = .settings
            #expect(!split.isShowing(), "\(tag) behind Settings")
        }
    }

    // MARK: - The Calls tab (AGENT-PLATFORM, 1.0.5)

    private mutating func startWithCallsTab(_ rust: RustCallHistory, lock: UIWindow? = nil) throws -> NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab> {
        userSession.callHistory = rust.makeService()
        userSession.userSettings.account.hasRunIdentityConfirmationOnboarding = true
        startCoordinator(callKitService: callKitService, lock: lock) { $0.hasRunNotificationPermissionsOnboarding = true }
        return try #require(tabCoordinator)
    }

    @Test("Without a call history there is no Calls tab; with one it stands third, before Agents, with Rust's badge")
    mutating func callsTab() async throws {
        #expect(SpiralFeatures.callsTab, "turning the tab off goes through review")
        #expect(tabCoordinator?.tabTags.contains(.calls) == false)
        let rust = RustCallHistory()

        let tabCoordinator = try startWithCallsTab(rust)

        #expect(tabCoordinator.tabTags == [.chats, .feed, .calls, .agents, .settings])
        #expect(screens(of: .calls).first is CallsScreenCoordinator)
        #expect(rust.subscribed.isEmpty, "a tab nobody opened asks for no calls")
        let details = try #require(tabCoordinator.tabDetails(for: .calls))
        rust.missedListeners.first?.onUpdate(unseen: 2)
        try await waitFor { details.badgeCount == 2 }
        #expect(details.badgeAccessibilityValue == "Missed: 2")
    }

    /// On the screen, every missed call counts as seen on all the person's devices.
    @Test("The calls are on the screen only while their tab is in front of the person", arguments: [
        "another tab", "a sheet over the tabs", "a cover over the tabs", "a call full screen", "the background", "the app's lock",
        "a sheet on the root", "a cover on the root", "the root's logo"
    ])
    mutating func callsOnTheScreen(cover: String) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let lock = UIWindow(windowScene: scene)
        defer { lock.isHidden = true }
        let rust = RustCallHistory()
        let tabCoordinator = try startWithCallsTab(rust, lock: lock)
        tabCoordinator.selectedTab = .calls
        try await waitFor { rust.onScreen == ["0 true"] }

        switch cover {
        case "another tab": tabCoordinator.selectedTab = .chats
        case "a sheet over the tabs": tabCoordinator.setSheetCoordinator(BlankFormCoordinator())
        case "a cover over the tabs": tabCoordinator.setFullScreenCoverCoordinator(BlankFormCoordinator())
        case "a call full screen": tabCoordinator.setOverlayCoordinator(BlankFormCoordinator())
        case "the background": NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        case "a sheet on the root": rootCoordinator.setSheetCoordinator(BlankFormCoordinator())
        case "a cover on the root": rootCoordinator.setFullScreenCoverCoordinator(BlankFormCoordinator())
        case "the root's logo": rootCoordinator.setCoverCoordinator(BlankFormCoordinator())
        default: lock.isHidden = false
        }
        try await waitFor { rust.onScreen == ["0 true", "0 false"] }

        switch cover {
        case "another tab": tabCoordinator.selectedTab = .calls
        case "a sheet over the tabs": tabCoordinator.setSheetCoordinator(nil)
        case "a cover over the tabs": tabCoordinator.setFullScreenCoverCoordinator(nil)
        case "a call full screen": tabCoordinator.setOverlayPresentationMode(.minimized)
        case "the background": NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        case "a sheet on the root": rootCoordinator.setSheetCoordinator(nil)
        case "a cover on the root": rootCoordinator.setFullScreenCoverCoordinator(nil)
        case "the root's logo": rootCoordinator.setCoverCoordinator(nil)
        default: lock.isHidden = true
        }
        try await waitFor { rust.onScreen == ["0 true", "0 false", "0 true"] }
        #expect(rust.subscribed.count == 1)
    }

    @Test("A row calls back in its chat, and its chat opens at the call")
    mutating func callsTabActions() async throws {
        let rust = RustCallHistory()
        let tabCoordinator = try startWithCallsTab(rust)
        tabCoordinator.selectedTab = .calls
        let screen = try #require(screens(of: .calls).first as? CallsScreenCoordinator)
        try await waitFor { rust.listListeners.count == 1 }
        rust.listListeners[0].onUpdate(state: .mock(rows: [.mock("$call", roomID: "3", kind: .video)]))
        try await waitFor { !screen.context.viewState.rows.isEmpty }
        let room = Self.callableRoom(id: "3", hasOngoingCall: false)
        room.loadOrFetchEventDetailsForReturnValue = .success(TimelineEventSDKMock())
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }

        let opened = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "3")) }
        screen.context.send(viewAction: .openChat(rowID: "$call"))
        try await opened.fulfill()
        #expect(tabCoordinator.selectedTab == .chats)
        try await waitFor { // The chat looks the event up first.
            timelineControllerFactory.buildTimelineControllerRoomProxyInitialFocussedEventIDTimelineItemFactoryMediaProviderReceivedArguments?.initialFocussedEventID == "$call"
        }

        tabCoordinator.selectedTab = .calls
        try await Task.sleep(for: CallTapGuard.movedRows)
        screen.context.send(viewAction: .tap(rowID: "$call"))
        let callScreen = try await waitForCallScreen(roomID: "3")
        #expect(callScreen.callRoomID == "3")
        try await waitFor { rtcSession.joinEncryptMediaNotificationMediaLanguageCalled }
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.media == .video, "as the call was")
    }

    @Test("In a call, a row of another chat asks before it ends that call; a row of the call itself opens it")
    mutating func callsTabInACall() async throws {
        let rust = RustCallHistory()
        let tabCoordinator = try startWithCallsTab(rust)
        clientProxy.roomForIdentifierClosure = { .joined(Self.callableRoom(id: $0, joinHangs: true)) }
        let person = try personAskedBeforeCalls()
        let flow = try #require(userSessionFlowCoordinator)
        tabCoordinator.selectedTab = .calls
        let screen = try #require(screens(of: .calls).first as? CallsScreenCoordinator)
        try await waitFor { rust.listListeners.count == 1 }
        let running = SpiralCallOutcome.running(startedTsMillis: nil, isGroup: true, callerAlone: false, ownInCall: true, canJoin: true)
        rust.listListeners[0].onUpdate(state: .mock(rows: [.mock("$running", roomID: "3", outcome: running, isDM: false, canDelete: false),
                                                           .mock("$older", roomID: "3"),
                                                           .mock("$other", roomID: "2")]))
        try await waitFor { screen.context.viewState.rows.count == 3 }
        #expect(flow.liveCallRoomIDs.isEmpty)
        flow.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: true)
        let call = try await waitForCallScreen(roomID: "3")
        #expect(flow.liveCallRoomIDs == ["3"])
        tabCoordinator.setOverlayPresentationMode(.minimized)

        for row in ["$running", "$older"] {
            try await Task.sleep(for: CallTapGuard.secondTap)
            screen.context.send(viewAction: .tap(rowID: row))
            try await waitFor { tabCoordinator.overlayPresentationMode == .fullScreen }
            #expect(tabCoordinator.overlayCoordinator === call, "\(row): the call one is in, not a new one")
            #expect(tabCoordinator.selectedTab == .calls)
            tabCoordinator.setOverlayPresentationMode(.minimized)
        }
        #expect(person.asked.isEmpty)

        try await Task.sleep(for: CallTapGuard.secondTap)
        screen.context.send(viewAction: .tap(rowID: "$other"))
        try await waitFor { person.answer != nil }
        #expect(tabCoordinator.overlayCoordinator === call, "it goes on while the person thinks")
        person.give(true)
        _ = try await waitForCallScreen(roomID: "2")

        flow.stop()
        #expect(person.takenAwayCount == 1)
    }

    @Test("Contacts is the tab's second half: without the platform there is no switch")
    mutating func contactsHalf() throws {
        _ = try startWithCallsTab(RustCallHistory())
        #expect(try #require(screens(of: .calls).first as? CallsScreenCoordinator).contacts == nil)
        
        setUpContact(roomID: "2")
        _ = try startWithCallsTab(RustCallHistory())
        #expect(try #require(screens(of: .calls).first as? CallsScreenCoordinator).contacts != nil)
    }
    
    @Test("From Contacts a chat opens in Chats, a number is added in Settings, a profile and an invitation stay in the tab")
    mutating func contactsActions() async throws {
        setUpContact(roomID: "2")
        clientProxy.roomForIdentifierClosure = { _ in .joined(JoinedRoomProxyMock(.init(id: "2", members: []))) }
        let tabCoordinator = try startWithCallsTab(RustCallHistory())
        tabCoordinator.selectedTab = .calls
        let contacts = try #require((screens(of: .calls).first as? CallsScreenCoordinator)?.contacts)
        
        contacts.context.send(viewAction: .openProfile(userID: "@olena:spiral.md"))
        #expect(screens(of: .calls).last is UserProfileScreenCoordinator)
        #expect(tabCoordinator.selectedTab == .calls)
        contacts.context.send(viewAction: .invite)
        #expect(screens(of: .calls).last is InvitePeopleScreenCoordinator)
        
        let opened = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "2")) }
        userSessionFlowCoordinator.callsTabFlowCoordinator?.clearRoute(animated: false)
        try await callAContact()
        try await opened.fulfill()
        #expect(tabCoordinator.selectedTab == .chats, "somebody who isn't in the chat isn't rung")
        #expect(tabCoordinator.overlayCoordinator == nil)
        
        tabCoordinator.selectedTab = .calls
        contacts.context.send(viewAction: .useCard(.addNumber))
        #expect(tabCoordinator.selectedTab == .settings)
        #expect(screens(of: .settings).last is PhoneNumberScreenCoordinator)
    }
    
    @Test("Contacts stays on the left: a tap there replaces the right, a person of the invitation goes over it, a second tap adds nothing")
    mutating func pagesOfContactsOpenOnTheRight() throws {
        setUpContact(roomID: "2")
        let tabCoordinator = try startWithCallsTab(RustCallHistory())
        tabCoordinator.selectedTab = .calls
        let split = try #require(callsSplit)
        let contacts = try #require((screens(of: .calls).first as? CallsScreenCoordinator)?.contacts)
        #expect(split.detailCoordinator == nil)
        
        contacts.context.send(viewAction: .openProfile(userID: "@olena:spiral.md"))
        let olena = try #require(screens(of: .calls).last as? UserProfileScreenCoordinator)
        contacts.context.send(viewAction: .openProfile(userID: "@olena:spiral.md"))
        #expect(screens(of: .calls).last === olena)
        contacts.context.send(viewAction: .openProfile(userID: "@taras:spiral.md"))
        #expect(screens(of: .calls).count == 2)
        #expect(screens(of: .calls).last !== olena)
        
        contacts.context.send(viewAction: .invite)
        contacts.context.send(viewAction: .invite)
        #expect(screens(of: .calls).count == 2)
        let invite = try #require(screens(of: .calls).last as? InvitePeopleScreenCoordinator)
        invite.context.send(viewAction: .openUser(UserProfile(userID: "@olena:spiral.md")))
        #expect(screens(of: .calls).count == 3)
        #expect(screens(of: .calls).last is UserProfileScreenCoordinator)
        
        contacts.context.send(viewAction: .openProfile(userID: "@olena:spiral.md"))
        #expect(screens(of: .calls).count == 2, "a tap in the list takes everything on the right with it")
        #expect((split.sidebarCoordinator as? NavigationStackCoordinator)?.stackCoordinators.isEmpty == true)
        
        userSessionFlowCoordinator.callsTabFlowCoordinator?.clearRoute(animated: false)
        #expect(split.detailCoordinator == nil)
        #expect(screens(of: .calls).count == 1)
    }
    
    @Test("In one column the tab bar stays under a page of Feed and Calls", arguments: [UserSessionFlowCoordinator.HomeTab.feed, .calls])
    mutating func theTabBarStaysUnderAPage(tab: UserSessionFlowCoordinator.HomeTab) async throws {
        setUpContact(roomID: "2")
        setUpOwnAgent()
        userSession.feedStore = FeedStore.standalone(feedService: FeedServiceMock.empty(), currentUserID: clientProxy.userID)
        let tabCoordinator = try startWithCallsTab(RustCallHistory())
        tabCoordinator.selectedTab = tab
        if tab == .feed {
            try await waitFor { screens(of: .feed).first is FeedScreenCoordinator }
            userSessionFlowCoordinator.handleAppRoute(.feedNotices, animated: false)
            try await waitFor { screens(of: .feed).last is FeedNoticesScreenCoordinator }
        } else {
            _ = try openProfileFromContacts("@olena:spiral.md")
        }
        
        #expect(screens(of: tab).count == 2)
        #expect(try #require(tabCoordinator.tabDetails(for: tab)).barVisibility(in: .compact) == .automatic)
    }
    
    @Test("Missed calls are seen beside a page, and not under one")
    mutating func callsBesideAndUnderAPage() async throws {
        setUpContact(roomID: "2")
        let rust = RustCallHistory()
        let tabCoordinator = try startWithCallsTab(rust)
        tabCoordinator.selectedTab = .calls
        try await waitFor { rust.onScreen == ["0 true"] }
        tabCoordinator.setSplitsCompact(false)
        
        _ = try openProfileFromContacts("@olena:spiral.md")
        try await Task.sleep(for: .milliseconds(100))
        #expect(rust.onScreen == ["0 true"], "beside it")
        
        tabCoordinator.setSplitsCompact(true)
        try await waitFor { rust.onScreen == ["0 true", "0 false"] }
        tabCoordinator.setSplitsCompact(false)
        try await waitFor { rust.onScreen == ["0 true", "0 false", "0 true"] }
    }
    
    @Test("A list put away stays away in two columns, and is back after one")
    mutating func aListPutAwayIsBackAfterOneColumn() throws {
        let tabCoordinator = try startWithCallsTab(RustCallHistory())
        tabCoordinator.setSplitsCompact(false)
        let split = try #require(callsSplit)
        split.columnVisibility = .detailOnly
        tabCoordinator.setSplitsCompact(false)
        #expect(split.columnVisibility == .detailOnly)
        
        tabCoordinator.setSplitsCompact(true)
        #expect(split.columnVisibility == .all)
        // Element puts the old value back while the app is in the background: the next change brings the list.
        split.columnVisibility = .detailOnly
        tabCoordinator.setSplitsCompact(false)
        #expect(split.columnVisibility == .all)
    }
    
    @Test("Contacts marks whose profile it opened, until the right is empty")
    mutating func contactsMarkTheOpenProfile() async throws {
        setUpContact(roomID: "2")
        let tabCoordinator = try startWithCallsTab(RustCallHistory())
        tabCoordinator.setSplitsCompact(false)
        tabCoordinator.selectedTab = .calls
        let contacts = try #require((screens(of: .calls).first as? CallsScreenCoordinator)?.contacts)
        
        _ = try openProfileFromContacts("@olena:spiral.md")
        try await waitFor { contacts.context.viewState.openProfileUserID == "@olena:spiral.md" }
        _ = try openProfileFromContacts("@taras:spiral.md")
        try await waitFor { contacts.context.viewState.openProfileUserID == "@taras:spiral.md" }
        callsSplit?.setDetailCoordinator(nil)
        try await waitFor { contacts.context.viewState.openProfileUserID == nil }
    }
    
    @Test("A phone turned upright in another tab: back on Calls, under a page, missed calls aren't seen")
    mutating func callsUnderAPageAfterATurnElsewhere() async throws {
        setUpContact(roomID: "2")
        let rust = RustCallHistory()
        let tabCoordinator = try startWithCallsTab(rust)
        tabCoordinator.setSplitsCompact(false)
        tabCoordinator.selectedTab = .calls
        _ = try openProfileFromContacts("@olena:spiral.md")
        try await waitFor { rust.onScreen == ["0 true"] }
        
        tabCoordinator.selectedTab = .chats
        try await waitFor { rust.onScreen == ["0 true", "0 false"] }
        tabCoordinator.setSplitsCompact(true)
        tabCoordinator.selectedTab = .calls
        try await Task.sleep(for: .milliseconds(100))
        #expect(rust.onScreen == ["0 true", "0 false"])
    }
    
    @Test("A profile in the place of another keeps its «Loading»")
    mutating func theNextProfileKeepsItsLoader() throws {
        setUpContact(roomID: "2")
        try startWithCallsTab(RustCallHistory()).selectedTab = .calls
        _ = try openProfileFromContacts("@olena:spiral.md")
        var shown = Set<String>()
        userIndicatorController.submitIndicatorDelayClosure = { indicator, _ in shown.insert(indicator.id) }
        userIndicatorController.retractIndicatorWithIdClosure = { shown.remove($0) }
        
        _ = try openProfileFromContacts("@taras:spiral.md")
        
        #expect(shown == ["UserProfileScreenViewModel-Loading"])
    }
    
    @Test("A contact tapped while an agent's rows are open takes the place of them all")
    mutating func aContactReplacesAnAgentsRows() async throws {
        setUpContact(roomID: "2")
        setUpOwnAgent()
        try startWithCallsTab(RustCallHistory()).selectedTab = .calls
        let profile = try openProfileFromContacts(AgentProfileMock.assistant.matrixUserID)
        try await waitFor { profile.context.viewState.agentProfile?.ownCard != nil }
        profile.context.send(viewAction: .openAgentRow(.chats))
        try await waitFor { screens(of: .calls).last is AgentChatsScreenCoordinator }
        #expect(screens(of: .calls).count == 3)
        
        _ = try openProfileFromContacts("@olena:spiral.md")
        
        #expect(screens(of: .calls).count == 2)
        #expect(screens(of: .calls).last is UserProfileScreenCoordinator)
        #expect(userSessionFlowCoordinator.callsTabFlowCoordinator?.profiles.agentRowFlowCoordinator == nil)
    }
    
    // MARK: Who was invited (1.0.5)
    
    /// The three ways to «Invite to Spiral».
    enum InviteEntry: String, CaseIterable {
        case settings, startChat, contacts
    }
    
    /// Where a profile opened on the list of who was invited can lead.
    enum InvitedProfileExit: String, CaseIterable {
        case chat, call, agentsTab
    }
    
    @Test("From the list of who was invited a profile is pushed on the same stack, and back is the list", arguments: InviteEntry.allCases)
    mutating func aProfileOfTheInvitedGoesBackToTheList(entry: InviteEntry) async throws {
        let stack = try await openWhoWasInvited(from: entry)
        let selectedTab = tabCoordinator?.selectedTab
        let list = try #require(topScreen(of: stack) as? InvitedPeopleScreenCoordinator)
        
        list.context.send(viewAction: .openProfile(userID: "@olena:spiral.md"))
        #expect(topScreen(of: stack) is UserProfileScreenCoordinator)
        #expect(tabCoordinator?.selectedTab == selectedTab)
        stack.pop(animated: false)
        #expect(topScreen(of: stack) === list)
        stack.pop(animated: false)
        #expect(topScreen(of: stack) is InvitePeopleScreenCoordinator)
    }
    
    @Test("A chat, a call and an agent's rows of that profile lead where they do from Contacts, over no sheet", arguments: InviteEntry.allCases, InvitedProfileExit.allCases)
    mutating func aProfileOfTheInvitedLeadsOut(entry: InviteEntry, exit: InvitedProfileExit) async throws {
        let room = Self.callableRoom(id: "2", hasOngoingCall: false, joinHangs: true)
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        let stack = try await openWhoWasInvited(from: entry)
        let list = try #require(topScreen(of: stack) as? InvitedPeopleScreenCoordinator)
        list.context.send(viewAction: .openProfile(userID: exit == .agentsTab ? AgentProfileMock.assistant.matrixUserID : "@olena:spiral.md"))
        let screen = try #require(topScreen(of: stack) as? UserProfileScreenCoordinator)
        let profile = try #require(Mirror(reflecting: screen).descendant("viewModel") as? UserProfileScreenViewModel)
        
        switch exit {
        case .chat:
            try await waitFor { profile.context.viewState.userProfile != nil }
            let opened = deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == .roomList(detailState: .room(roomID: "2")) }
            profile.context.send(viewAction: .openDirectChat)
            try await opened.fulfill()
            #expect(tabCoordinator?.selectedTab == .chats)
            try await waitFor { detailNavigationStack?.rootCoordinator is RoomScreenCoordinator }
        case .call:
            userSession.agentPlatformService = nil // The call screens run without it, as in the other cases.
            profile.context.send(viewAction: .startCall(roomID: "2", isVoiceCall: true))
            _ = try await waitForCallScreen(roomID: "2")
        case .agentsTab:
            try await waitFor { profile.context.viewState.agentProfile?.ownCard != nil }
            profile.context.send(viewAction: .openAgentRow(.chats))
            try await waitFor { topScreen(of: stack) is AgentChatsScreenCoordinator }
            let flow = try #require(inviteFlow(of: entry))
            try #require(flow.profiles.agentRowFlowCoordinator).handle(.presentAgentsTab)
            #expect(tabCoordinator?.selectedTab == .agents)
        }
        #expect(chatsSplitCoordinator?.sheetCoordinator == nil)
    }
    
    @Test("A face of the invite screen opens as before: over the chats from Settings and Start chat, in the tab from Contacts", arguments: InviteEntry.allCases)
    mutating func aFaceOfTheInviteScreen(entry: InviteEntry) async throws {
        let stack = try await openWhoWasInvited(from: entry)
        stack.pop(animated: false)
        let invite = try #require(topScreen(of: stack) as? InvitePeopleScreenCoordinator)
        
        invite.context.send(viewAction: .openUser(UserProfile(userID: "@olena:spiral.md")))
        
        if entry == .contacts {
            #expect(topScreen(of: stack) is UserProfileScreenCoordinator)
            #expect(tabCoordinator?.selectedTab == .calls)
        } else {
            try await waitFor { (chatsSplitCoordinator?.sheetCoordinator as? NavigationStackCoordinator)?.rootCoordinator is UserProfileScreenCoordinator }
            #expect(tabCoordinator?.selectedTab == .chats)
        }
    }
    
    /// Opens «Invite to Spiral» of an account whose link has no limit, and from it everyone who came.
    private mutating func openWhoWasInvited(from entry: InviteEntry) async throws -> NavigationStackCoordinator {
        setUpContact(roomID: "2")
        let tabCoordinator = try startWithCallsTab(RustCallHistory())
        setUpOwnAgent()
        let service = try #require(userSession.agentPlatformService as? AgentPlatformServiceMock)
        service.fetchMyInviteReturnValue = .success(MyInvite(link: SpiralInviteLink(token: "Qz8Hf72Kd91")!, maxUses: 10, used: 0, expiresAt: nil, isUnlimited: true))
        service.fetchInvitedByReturnValue = .success(nil)
        service.fetchAIConsentReturnValue = .failure(.serverError(status: 503))
        service.fetchInviteJoinedPageAfterReturnValue = .success(.init(joined: [.init(userID: "@olena:spiral.md", joinedAt: .now)], total: 1, nextCursor: nil))
        
        let stack: NavigationStackCoordinator
        switch entry {
        case .settings:
            tabCoordinator.selectedTab = .settings
            stack = try #require(settingsStack)
            let settings = try #require(stack.rootCoordinator as? SettingsScreenCoordinator)
            try #require(Mirror(reflecting: settings).descendant("viewModel") as? SettingsScreenViewModel).context.send(viewAction: .invitePeople)
        case .startChat:
            tabCoordinator.selectedTab = .chats
            let home = try #require(screens(of: .chats).first as? HomeScreenCoordinator)
            try #require(Mirror(reflecting: home).descendant("viewModel") as? HomeScreenViewModel).context.send(viewAction: .startChat)
            try await waitFor { (chatsSplitCoordinator?.sheetCoordinator as? NavigationStackCoordinator)?.rootCoordinator is StartChatScreenCoordinator }
            stack = try #require(chatsSplitCoordinator?.sheetCoordinator as? NavigationStackCoordinator)
            let startChat = try #require(stack.rootCoordinator as? StartChatScreenCoordinator)
            try #require(Mirror(reflecting: startChat).descendant("viewModel") as? StartChatScreenViewModel).context.send(viewAction: .invitePeople)
        case .contacts:
            tabCoordinator.selectedTab = .calls
            let contacts = try #require((screens(of: .calls).first as? CallsScreenCoordinator)?.contacts)
            contacts.context.send(viewAction: .invite)
            stack = try #require(callsSplit?.detailCoordinator as? NavigationStackCoordinator)
        }
        let invite = try #require(topScreen(of: stack) as? InvitePeopleScreenCoordinator)
        try await waitFor { invite.context.viewState.everyone?.total == 1 }
        invite.context.send(viewAction: .showEveryone)
        try await waitFor { topScreen(of: stack) is InvitedPeopleScreenCoordinator }
        return stack
    }
    
    /// The first screen of a stack in the right column is its root; in Settings and Start chat the invitation is pushed.
    private func topScreen(of stack: NavigationStackCoordinator) -> CoordinatorProtocol? {
        stack.stackCoordinators.last ?? stack.rootCoordinator
    }
    
    private var callsSplit: NavigationSplitCoordinator? {
        tabCoordinator?.tabTags.firstIndex(of: .calls).flatMap { tabCoordinator?.tabCoordinators[$0] as? NavigationSplitCoordinator }
    }
    
    /// The flow that opened it, which its entry keeps.
    private func inviteFlow(of entry: InviteEntry) -> InvitePeopleFlow? {
        let session = Mirror(reflecting: userSessionFlowCoordinator as Any).descendant("some")
        let owner: Any? = switch entry {
        case .settings: session.flatMap { Mirror(reflecting: $0).descendant("settingsFlowCoordinator") }
        case .startChat: session.flatMap { Mirror(reflecting: $0).descendant("chatsTabFlowCoordinator", "startChatFlowCoordinator", "some") }
        case .contacts: userSessionFlowCoordinator.callsTabFlowCoordinator
        }
        return owner.flatMap { Mirror(reflecting: $0).descendant("invitePeopleFlow", "some") } as? InvitePeopleFlow
    }
    
    /// The account's contacts: Olena, with whom there is a chat.
    private func setUpContact(roomID: String) {
        userSession.contacts = .mock(number: .added(nil, canLookUp: true),
                                     lookup: .init(access: .full, isPrivacyNoteAccepted: true, matches: [ContactsFixture.match("olena")],
                                                   lastRoundEnd: .askedAboutAll, hasLooked: true),
                                     names: ContactsFixture.names)
        clientProxy.directRoomForUserIDClosure = { _ in .success(roomID) }
    }
    
    /// The person's own agents, whose pages have the owner's rows.
    private func setUpOwnAgent() {
        let service = AgentProfileMock.configure(userSession)
        service.feed = FeedServiceMock.empty()
        service.fetchNotificationsActivityCursorLimitReturnValue = .success(.init(needsAction: [], activity: [], nextActivityCursor: nil,
                                                                                  lastSeenAt: nil, unseenCount: 0))
        service.fetchAgentReadModelAgentIDReturnValue = .failure(.serverError(status: 503))
        service.fetchAgentRoomsAgentIDReturnValue = .success([])
        service.fetchAIConsentReturnValue = .failure(.serverError(status: 503))
    }
    
    /// Taps a row of Contacts. The profile is Element's screen, which keeps its view model to itself.
    private func openProfileFromContacts(_ userID: String) throws -> UserProfileScreenViewModel {
        let contacts = try #require((screens(of: .calls).first as? CallsScreenCoordinator)?.contacts)
        contacts.context.send(viewAction: .openProfile(userID: userID))
        let profile = try #require(screens(of: .calls).last as? UserProfileScreenCoordinator)
        return try #require(Mirror(reflecting: profile).descendant("viewModel") as? UserProfileScreenViewModel)
    }
    
    /// Taps the call button of the one person Contacts has, as soon as they are there.
    private func callAContact() async throws {
        let contacts = try #require((screens(of: .calls).first as? CallsScreenCoordinator)?.contacts)
        contacts.context.send(viewAction: .appeared)
        try await waitFor { contacts.context.viewState.sections?.found != .hidden && contacts.context.viewState.sections?.people.isEmpty == false }
        contacts.context.send(viewAction: .call(userID: "@olena:spiral.md", isVoiceCall: true, byFinger: false))
    }

    // MARK: - A call that would end another one asks first (AGENT-PLATFORM, 1.0.5)

    enum CallStart: String, CaseIterable {
        case chat = "a chat's button, or Join on its running call"
        case screen = "a profile, a member, an agent's page or «Call anyway»"
        case route = "the phone's Recents, its contact card or Siri"
        case historyRow = "a row of the history"
        case contact = "a call button in Contacts"
        case contactProfile = "a profile opened from Contacts"
        case contactAgentRow = "a chat of one's own agent, opened from its page in Contacts"
    }

    @Test("In a call, every start of another one asks; the person's no leaves the call as it is and nothing begun", arguments: CallStart.allCases, [true, false])
    mutating func aCallThatWouldEndAnotherAsks(start: CallStart, agrees: Bool) async throws {
        let rust = RustCallHistory()
        setUpContact(roomID: "2")
        let tabCoordinator = try startWithCallsTab(rust)
        let (live, other) = (Self.callableRoom(id: "3", joinHangs: true), Self.callableRoom(id: "2", hasOngoingCall: false))
        clientProxy.roomForIdentifierClosure = { .joined($0 == "3" ? live : other) }
        let liveSession = try #require(try live.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        let flow = try #require(userSessionFlowCoordinator)
        flow.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: true)
        let call = try await waitForCallScreen(roomID: "3")
        try await waitFor { liveSession.joinEncryptMediaNotificationMediaLanguageCalled }
        tabCoordinator.setOverlayPresentationMode(.minimized)
        let setUpCalls = callKitService.setupCallSessionRoomIDRoomDisplayNameIsVoiceCallCallKitIDUserIDPersonIDCallsCount
        let person = try personAskedBeforeCalls()

        switch start {
        case .chat:
            try await process(route: .room(roomID: "2", via: []), expectedChatsState: .roomList(detailState: .room(roomID: "2")))
            try #require(detailNavigationStack?.rootCoordinator as? RoomScreenCoordinator).startCallForTesting(isVoiceCall: true)
        case .screen:
            flow.presentCallScreenOnceMembersLoad(roomProxy: other, voiceOnly: true)
        case .route:
            flow.handleAppRoute(.call(roomID: "2", isVoiceCall: true), animated: true)
        case .historyRow:
            tabCoordinator.selectedTab = .calls
            try await waitFor { rust.listListeners.count == 1 }
            rust.listListeners[0].onUpdate(state: .mock(rows: [.mock("$other", roomID: "2")]))
            let screen = try #require(screens(of: .calls).first as? CallsScreenCoordinator)
            try await waitFor { screen.context.viewState.rows.count == 1 }
            screen.context.send(viewAction: .activate(rowID: "$other"))
        case .contact:
            other.getUpdatedMemberUserIDReturnValue = .success(RoomMemberProxyMock(with: .init(userID: "@olena:spiral.md", membership: .join)))
            other.getUpdatedMemberUserIDClosure = nil
            tabCoordinator.selectedTab = .calls
            try await callAContact()
        case .contactProfile:
            tabCoordinator.selectedTab = .calls
            try openProfileFromContacts("@olena:spiral.md").context.send(viewAction: .startCall(roomID: "2", isVoiceCall: true))
        case .contactAgentRow:
            tabCoordinator.selectedTab = .calls
            setUpOwnAgent()
            let profile = try openProfileFromContacts(AgentProfileMock.assistant.matrixUserID)
            try await waitFor { profile.context.viewState.agentProfile?.ownCard != nil }
            profile.context.send(viewAction: .openAgentRow(.chats))
            try await waitFor { screens(of: .calls).last is AgentChatsScreenCoordinator }
            userSession.agentPlatformService = nil // The call screens run without it, as in the other cases.
            // What a call in a chat of the page comes to.
            try #require(flow.callsTabFlowCoordinator?.profiles.agentRowFlowCoordinator).handle(.presentCallScreen(roomProxy: other, isVoiceCall: true))
        }
        try await waitFor { person.answer != nil }
        let sessionsAsked = other.matrixRTCSessionCallsCount
        person.give(agrees)

        if agrees {
            _ = try await waitForCallScreen(roomID: "2")
        } else {
            try await Task.sleep(for: .milliseconds(300))
            #expect(tabCoordinator.overlayCoordinator === call)
            #expect(tabCoordinator.overlayPresentationMode == .minimized)
            #expect(!liveSession.leaveCalled)
            #expect(!flow.isOpeningACallScreen)
            #expect(other.matrixRTCSessionCallsCount == sessionsAsked, "no session, so no ring and no membership")
            #expect(callKitService.setupCallSessionRoomIDRoomDisplayNameIsVoiceCallCallKitIDUserIDPersonIDCallsCount == setUpCalls)
        }
    }

    @Test("A ring answered in CallKit, the call one is in and the held one ask nothing")
    mutating func callsThatAskNothing() async throws {
        let ongoing = CurrentValueSubject<String?, Never>(nil)
        let held = CurrentValueSubject<CallKitHeldCall?, Never>(nil)
        callKitService.ongoingCallRoomIDPublisher = ongoing.asCurrentValuePublisher()
        callKitService.heldCallPublisher = held.asCurrentValuePublisher()
        startWithOnboardingDone()
        clientProxy.roomForIdentifierClosure = { .joined(Self.callableRoom(id: $0, joinHangs: true)) }
        let flow = try #require(userSessionFlowCoordinator)
        askBeforeCalls {
            Issue.record("nothing to ask")
            return false
        }
        flow.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: true)
        _ = try await waitForCallScreen(roomID: "3")
        ongoing.send("3")

        // Answered: CallKit parks the first call and has the second one before the app's screen comes.
        held.send(CallKitHeldCall(roomID: "3", displayName: "Bob"))
        ongoing.send("2")
        flow.handleAppRoute(.call(roomID: "2", isVoiceCall: true), animated: true)
        _ = try await waitForCallScreen(roomID: "2")
        #expect(flow.liveCallRoomIDs == ["2", "3"])

        flow.presentCallScreenOnceMembersLoad(roomProxy: Self.callableRoom(id: "2"), voiceOnly: true)
        #expect(callKitService.swapCallsCallsCount == 0)
        flow.presentCallScreenOnceMembersLoad(roomProxy: Self.callableRoom(id: "3"), voiceOnly: true)
        #expect(callKitService.swapCallsCallsCount == 1)
    }

    enum CallsChange: String, CaseIterable {
        case ended = "the other side hung up: the screen still shows the end"
        case dismissed = "the call was ended from the system's screen"
        case answered = "a ring was answered in CallKit"
        case heldEnded = "the held call ended"
    }

    @Test("The question goes with the calls it was asked about, and a yes that comes late starts nothing", arguments: CallsChange.allCases)
    mutating func theQuestionGoesWithItsCalls(change: CallsChange) async throws {
        let calls = try await callsInFlow(isOneHeld: change == .heldEnded)
        let person = try personAskedBeforeCalls()
        let other = Self.callableRoom(id: "2", hasOngoingCall: false)
        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: other, voiceOnly: true)
        try await waitFor { person.answer != nil }

        switch change {
        case .ended:
            calls.activeJoin.open() // Its media fails to connect: the call is over, its screen says so for three seconds.
        case .dismissed:
            calls.active.sendForTesting(.dismiss)
            calls.ongoing.send(nil)
        case .answered:
            calls.held.send(CallKitHeldCall(roomID: "3", displayName: "Bob"))
            calls.ongoing.send("4")
        case .heldEnded:
            calls.held.send(nil)
            try #require(calls.parked).sendForTesting(.dismiss)
        }
        try await waitFor { person.takenAwayCount == 1 }
        #expect((tabCoordinator?.overlayCoordinator === calls.active) == (change != .dismissed))

        person.give(true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!other.matrixRTCSessionCalled, "no session, so no ring and no membership")
        #expect(userSessionFlowCoordinator.isOpeningACallScreen == false)
        #expect(person.takenAwayCount == 1)
    }

    @Test("A swap of the two calls one is in leaves the question, and a yes counts")
    mutating func theQuestionStaysThroughASwap() async throws {
        let calls = try await callsInFlow(isOneHeld: true)
        let person = try personAskedBeforeCalls()
        userSessionFlowCoordinator.presentCallScreenOnceMembersLoad(roomProxy: Self.callableRoom(id: "2", hasOngoingCall: false, joinHangs: true), voiceOnly: true)
        try await waitFor { person.answer != nil }

        // As CallKit does it: the slots first, then the screens.
        calls.ongoing.send("3")
        calls.held.send(CallKitHeldCall(roomID: "4", displayName: "Carol"))
        calls.actions.send(.activeCallChanged(roomID: "3"))
        try await waitFor { tabCoordinator?.overlayCoordinator === calls.parked }
        try await Task.sleep(for: .milliseconds(200))
        #expect(person.takenAwayCount == 0)

        person.give(true)
        _ = try await waitForCallScreen(roomID: "2")
    }

    @Test("A call that only gets its screen, then CallKit's call, leaves the question")
    mutating func theQuestionStaysWhileItsCallComesUp() async throws {
        let ongoing = CurrentValueSubject<String?, Never>(nil)
        callKitService.ongoingCallRoomIDPublisher = ongoing.asCurrentValuePublisher()
        startWithOnboardingDone()
        let lookup = LookupGate()
        clientProxy.roomForIdentifierClosure = { roomID in
            await lookup.wait()
            return .joined(Self.callableRoom(id: roomID, joinHangs: true))
        }
        let person = try personAskedBeforeCalls()
        let flow = try #require(userSessionFlowCoordinator)
        flow.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: true)
        try await waitFor { flow.isOpeningACallScreen }
        flow.presentCallScreenOnceMembersLoad(roomProxy: Self.callableRoom(id: "2", hasOngoingCall: false), voiceOnly: true)
        try await waitFor { person.answer != nil }

        lookup.open()
        _ = try await waitForCallScreen(roomID: "3")
        ongoing.send("3")
        try await Task.sleep(for: .milliseconds(200))
        #expect(flow.liveCallRoomIDs == ["3"])
        #expect(person.takenAwayCount == 0)
        person.give(false)
    }

    /// A call in "3", or in "4" with "3" held behind it.
    private struct CallsInFlow {
        let ongoing: CurrentValueSubject<String?, Never>
        let held: CurrentValueSubject<CallKitHeldCall?, Never>
        let actions: PassthroughSubject<CallKitServiceAction, Never>
        let active: NativeCallScreenCoordinator
        let activeJoin: LookupGate
        let parked: NativeCallScreenCoordinator?
    }

    private mutating func callsInFlow(isOneHeld: Bool) async throws -> CallsInFlow {
        let ongoing = CurrentValueSubject<String?, Never>(nil)
        let held = CurrentValueSubject<CallKitHeldCall?, Never>(nil)
        let actions = PassthroughSubject<CallKitServiceAction, Never>()
        callKitService.ongoingCallRoomIDPublisher = ongoing.asCurrentValuePublisher()
        callKitService.heldCallPublisher = held.asCurrentValuePublisher()
        callKitService.actions = actions.eraseToAnyPublisher()
        startWithOnboardingDone()
        let first = Self.callableRoom(id: "3")
        let join = LookupGate()
        try Self.holdJoin(of: first, on: join)
        clientProxy.roomForIdentifierClosure = { .joined($0 == "3" ? first : Self.callableRoom(id: $0, joinHangs: true)) }
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: true)
        let screen = try await waitForCallScreen(roomID: "3")
        ongoing.send("3")
        guard isOneHeld else {
            return CallsInFlow(ongoing: ongoing, held: held, actions: actions, active: screen, activeJoin: join, parked: nil)
        }
        held.send(CallKitHeldCall(roomID: "3", displayName: "Bob"))
        ongoing.send("4")
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "4", isVoiceCall: true), animated: true)
        let second = try await waitForCallScreen(roomID: "4")
        #expect(userSessionFlowCoordinator.liveCallRoomIDs == ["3", "4"])
        return CallsInFlow(ongoing: ongoing, held: held, actions: actions, active: second, activeJoin: join, parked: screen)
    }

    /// The screens reach a call by their flows' actions, which end in this flow: a new one that goes around the question
    /// would end somebody's call without a word.
    @Test("No way into a call's screen goes around the question but a ring's answer")
    func everyStartAsks() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "ElementX/Sources/FlowCoordinators/UserSessionFlowCoordinator.swift")
        let calls = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            .filter { !$0.contains("func ") && !$0.contains("///") && $0.contains(#/present(Agreed|Native)?CallScreen(OnceMembersLoad)?\(/#) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        // By the room's ID: agreed to, or the in-app ring's Accept. By its proxy: agreed to. The rest is inside those.
        #expect(calls.filter { $0.contains("presentCallScreen(roomID:") }.count == 2)
        #expect(calls.filter { $0.contains("presentCallScreen(roomID:") && !$0.contains("isAnsweringInAppRing: true") }.count == 1)
        #expect(calls.filter { $0.contains("presentAgreedCallScreenOnceMembersLoad(") }.count == 1)
        #expect(calls.filter { $0.contains("presentCallScreen(roomProxy:") }.count == 3)
        #expect(calls.filter { $0.contains("presentNativeCallScreen(") }.count == 1)
    }

    @Test("Another account's screens take this account's list with them; the account keeps its history")
    mutating func callsTabReplaced() async throws {
        let rust = RustCallHistory()
        let tabCoordinator = try startWithCallsTab(rust)
        tabCoordinator.selectedTab = .calls
        try await waitFor { rust.aliveSubscriptions == 1 }
        let screen = screens(of: .calls).first // As an animation or a task may hold it for a while.

        userSessionFlowCoordinator.stopShowingAccount()

        #expect(rust.aliveSubscriptions == 0, "before another root replaces the tabs, which are still up")
        rootCoordinator.setRootCoordinator(BlankFormCoordinator())
        #expect(rust.isHistoryAlive)
        withExtendedLifetime(screen) { }
    }

    // MARK: - In-app ring answers (follow-up L1)
    
    /// The in-app fallback ring is not CallKit's ongoing call until its screen
    /// registers, so the re-check above never covered it: a caller who hung up
    /// while the room was being looked up still got a call screen — and, the
    /// room no longer showing the call, one that rang them back.
    @Test
    mutating func aCallerHangingUpDuringAnInAppAnswerGetsNoScreenAndNoRing() async throws {
        let ring = try await ringInApp(roomShowsTheCall: true)
        let gate = LookupGate()
        // The fresh proxy reads the room as it is after the hang-up.
        let room = Self.callableRoom(id: ring.roomID, hasOngoingCall: false)
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        clientProxy.roomForIdentifierClosure = { _ in
            await gate.wait()
            return .joined(room)
        }
        
        ring.screen.send(.accept)
        try await Task.sleep(for: .milliseconds(50))
        ring.roomInfo.send(RoomInfoProxyMock(.init(id: ring.roomID, hasOngoingCall: false)))
        try await Task.sleep(for: .milliseconds(50))
        gate.open()
        try await Task.sleep(for: .milliseconds(200))
        
        #expect(tabCoordinator?.overlayCoordinator == nil, "a call the caller ended during the lookup must not get a screen")
        #expect(!rtcSession.joinEncryptMediaNotificationMediaLanguageCalled, "nobody is called back")
    }
    
    /// Answering must never turn into calling: an in-app answer whose room
    /// does not show the call yet (the ring outran the sync) joins it without
    /// ringing anyone.
    @Test
    mutating func anInAppAnswerJoinsWithoutRinging() async throws {
        let ring = try await ringInApp(roomShowsTheCall: false)
        let room = Self.callableRoom(id: ring.roomID, hasOngoingCall: false)
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        
        ring.screen.send(.accept)
        try await waitFor { rtcSession.joinEncryptMediaNotificationMediaLanguageCalled }
        
        #expect(tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator, "a live ring is answered")
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageReceivedArguments?.notification == nil, "an answer sends no ring")
    }
    
    /// The caller hung up and redialled during the in-app answer's lookup,
    /// and the redial reached CallKit, where the user answered it. Giving up
    /// on the first ring used to tear its room's call down by the room —
    /// ending the redial the user was now in.
    @Test
    mutating func aRedialAnsweredFromCallKitDuringAnInAppAnswerStaysUp() async throws {
        let ring = try await ringInApp(roomShowsTheCall: true)
        let gate = LookupGate()
        let room = Self.callableRoom(id: ring.roomID)
        clientProxy.roomForIdentifierClosure = { _ in
            await gate.wait()
            return .joined(room)
        }
        
        ring.screen.send(.accept)
        try await Task.sleep(for: .milliseconds(50))
        ring.callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in completion(nil) }
        let redial = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30)
        redial.dict[CallKitNotificationKey.receiverID.rawValue] = clientProxy.userID // AGENT-PLATFORM (1.0.4): rings for this flow's account
        redial.dict[CallKitNotificationKey.roomID.rawValue] = ring.roomID
        redial.dict[CallKitNotificationKey.rtcNotifyEventID.rawValue] = "$redial"
        await waitForConfirmation { confirmation in
            ring.service.pushRegistry(PKPushRegistry(queue: nil), didReceiveIncomingPushWith: redial, for: .voIP) { confirmation() }
        }
        let redialID = try #require(ring.callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last?.uuid)
        ring.service.provider(CXProvider(configuration: CXProviderConfiguration()), perform: CXAnswerCallAction(call: redialID))
        #expect(ring.service.ongoingCallRoomIDPublisher.value == ring.roomID, "precondition: the redial is the live call")
        gate.open()
        try await Task.sleep(for: .milliseconds(200))
        
        #expect(ring.service.ongoingCallRoomIDPublisher.value == ring.roomID, "the answered redial stays up")
        let ends = ring.callController.requestedTransactions.flatMap(\.actions).compactMap { $0 as? CXEndCallAction }
        #expect(!ends.contains { $0.callUUID == redialID }, "nobody asks CallKit to end it")
    }
    
    /// N1 review: an outgoing call still connecting when its room rings in
    /// the app (CallKit refused it: Do Not Disturb). Accepting the ring
    /// returns to the outgoing screen, so the ring never got a screen of its
    /// own. The user hangs up before the outgoing call registers: the ring
    /// outlived the screen, and the room's next call adopted it, a call
    /// CallKit never had.
    @Test
    mutating func anInAppAnswerReturningToAnOutgoingScreenEndsWithIt() async throws {
        let roomID = "!room:example.com"
        let callProvider = CXProviderMock(.init())
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in
            completion(CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        let callController = CallControllerStub()
        let service = CallKitService(callProvider: callProvider, callController: callController, roomRouting: recents.routing)
        let room = Self.callableRoom(id: roomID, hasOngoingCall: false)
        room.subscribeToCallDeclineEventsRtcNotificationEventIDListenerReturnValue = .success(TaskHandleSDKMock())
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        let join = LookupGate()
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            await join.wait()
            return .success(())
        }
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        service.observeSessions(.init([userSession]))
        startCoordinator(callKitService: service)

        userSessionFlowCoordinator.handleAppRoute(.call(roomID: roomID, isVoiceCall: true), animated: true)
        try await waitFor { tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator }
        let outgoing = try #require(tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30)
        push.dict[CallKitNotificationKey.receiverID.rawValue] = clientProxy.userID // AGENT-PLATFORM (1.0.4): rings for this flow's account
        push.dict[CallKitNotificationKey.roomID.rawValue] = roomID
        await waitForConfirmation { confirmation in
            service.pushRegistry(PKPushRegistry(queue: nil), didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        let incoming = try #require(tabCoordinator?.fullScreenCoverCoordinator as? NativeCallIncomingScreenCoordinator)
        incoming.send(.accept)
        // The answer returned to the outgoing screen and bound it to the ring.
        try await waitFor { outgoing.callKitID != nil }
        #expect(tabCoordinator?.overlayCoordinator === outgoing)

        outgoing.stop()
        try await waitFor(attempts: 300) { service.callKitID(forRoomID: roomID) == nil }

        #expect(service.callKitID(forRoomID: roomID) == nil, "the accepted ring goes with the screen it landed on")
        #expect(rtcSession.leaveCalled)
        await service.setupCallSession(roomID: roomID, roomDisplayName: "Room", isVoiceCall: true)
        let starts = callController.requestedTransactions.flatMap(\.actions).compactMap { $0 as? CXStartCallAction }
        #expect(starts.count == 1, "the room's next call is a CallKit call")
        join.open()
    }
    
    /// Residual of the call follow-ups: a call route to a room whose screen
    /// still shows its call's end (it stays up 1.5 s, or 3 s after a failure)
    /// returned to that dead screen, so no call started.
    @Test
    func aCallRouteReplacesAnEndedCallScreen() async throws {
        let room = Self.callableRoom(id: "1")
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "1", isVoiceCall: true), animated: true)
        try await waitFor { tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator }
        let ended = try #require(tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)
        // The SFU refuses the session, so the call fails and its screen shows it.
        try await waitFor { rtcSession.leaveCalled }
        try await Task.sleep(for: .milliseconds(50))

        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "1", isVoiceCall: true), animated: true)

        try await waitFor { (tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator).map { $0 !== ended } ?? false }
        #expect(tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator)
        #expect(tabCoordinator?.overlayCoordinator !== ended, "a fresh screen, not the dead one")
    }

    /// Audit C6 still holds: a re-tap while the call connects returns to its
    /// live screen rather than racing a second join.
    @Test
    func aCallRouteReturnsToAConnectingCallScreen() async throws {
        let room = Self.callableRoom(id: "1")
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        let join = LookupGate()
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            await join.wait()
            return .success(())
        }
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "1", isVoiceCall: true), animated: true)
        try await waitFor { tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator }
        let connecting = try #require(tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)
        try await waitFor { rtcSession.joinEncryptMediaNotificationMediaLanguageCalled }
        // Behind its bar, so the re-tap's return to it shows.
        tabCoordinator?.setOverlayPresentationMode(.minimized)

        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "1", isVoiceCall: true), animated: true)
        try await waitFor { tabCoordinator?.overlayPresentationMode == .fullScreen }

        #expect(tabCoordinator?.overlayCoordinator === connecting)
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == 1, "no second join")
        join.open()
    }

    // MARK: - Replacing an ended screen while a call is parked (M1 review)

    /// A call route to B while B's screen shows its call's end and A is
    /// parked. B's late teardown brought A back over B's fresh screen, and
    /// the fresh call's registration ended A under it: A's screen stayed up
    /// with its session live and no CallKit call, B's fresh screen parked out
    /// of reach. B's call goes at the route now; A stays parked until the
    /// fresh call registers and replaces it.
    @Test
    mutating func aCallRouteOverAnEndedScreenKeepsTheParkedCallUntilTheNewCallRegisters() async throws {
        let parked = try await aCallParkedBehindAnEndedOne()
        let freshB = Self.callableRoom(id: parked.roomB.id)
        let bJoin = LookupGate()
        try Self.holdJoin(of: freshB, on: bJoin)
        let rooms = [parked.roomA, freshB]
        clientProxy.roomForIdentifierClosure = { roomID in rooms.first { $0.id == roomID }.map { .joined($0) } }

        userSessionFlowCoordinator.handleAppRoute(.call(roomID: freshB.id, isVoiceCall: true), animated: true)
        try await waitFor { (tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator).map { $0 !== parked.bScreen && $0.callRoomID == freshB.id } ?? false }
        let bScreen = try #require(tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)
        // B's call is ended once, whichever teardown takes it.
        try await waitFor { parked.endActions(for: parked.b) == 1 }
        #expect(parked.service.heldCallPublisher.value?.roomID == parked.roomA.id, "A stays parked")
        #expect(parked.aScreen.isParked)

        await parked.service.setupCallSession(roomID: freshB.id, roomDisplayName: "Room B", isVoiceCall: true)

        #expect(parked.endActions(for: parked.a) == 1, "B's fresh call replaces A")
        try await waitFor { parked.aSession.leaveCalled }
        #expect(tabCoordinator?.overlayCoordinator === bScreen)
        #expect(parked.service.ongoingCallRoomIDPublisher.value == freshB.id)
        parked.aJoin.open()
        bJoin.open()
    }

    /// The third-room variant: a call to C over B's ended screen. B's late
    /// teardown brought A back over C's screen, resumed, for the moments
    /// until C registered and ended it. B's call goes at the route now, as
    /// on a route to its own room, and A stays parked until C replaces it.
    @Test
    mutating func aCallToAThirdRoomOverAnEndedScreenKeepsTheParkedCallUntilItRegisters() async throws {
        let parked = try await aCallParkedBehindAnEndedOne()
        let roomC = Self.callableRoom(id: "!c:example.com")
        let cJoin = LookupGate()
        try Self.holdJoin(of: roomC, on: cJoin)
        let rooms = [parked.roomA, parked.roomB, roomC]
        clientProxy.roomForIdentifierClosure = { roomID in rooms.first { $0.id == roomID }.map { .joined($0) } }

        userSessionFlowCoordinator.handleAppRoute(.call(roomID: roomC.id, isVoiceCall: true), animated: true)
        let cScreen = try await waitForCallScreen(roomID: roomC.id)
        // B's call is ended once, whichever teardown takes it.
        try await waitFor { parked.endActions(for: parked.b) == 1 }
        #expect(parked.service.heldCallPublisher.value?.roomID == parked.roomA.id, "A stays parked")
        #expect(parked.aScreen.isParked)
        #expect(!parked.callController.requestedTransactions.flatMap(\.actions).contains { ($0 as? CXSetHeldCallAction).map { $0.callUUID == parked.a && !$0.isOnHold } ?? false },
                "A is not resumed")

        await parked.service.setupCallSession(roomID: roomC.id, roomDisplayName: "Room C", isVoiceCall: true)

        #expect(parked.endActions(for: parked.a) == 1, "C's call replaces A")
        try await waitFor { parked.aSession.leaveCalled }
        #expect(tabCoordinator?.overlayCoordinator === cScreen)
        #expect(parked.service.ongoingCallRoomIDPublisher.value == roomC.id)
        parked.aJoin.open()
        cJoin.open()
    }

    /// A route to the parked room over B's ended screen is still a swap: B's
    /// call is the one CallKit holds, A the one it resumes.
    @Test
    mutating func aRouteToTheParkedRoomOverAnEndedScreenStillSwaps() async throws {
        let parked = try await aCallParkedBehindAnEndedOne()
        let transactionsBefore = parked.callController.requestedTransactions.count

        userSessionFlowCoordinator.handleAppRoute(.call(roomID: parked.roomA.id, isVoiceCall: true), animated: true)

        try await waitFor { parked.callController.requestedTransactions.count > transactionsBefore }
        let swap = parked.callController.requestedTransactions.last?.actions.compactMap { $0 as? CXSetHeldCallAction } ?? []
        #expect(swap.contains { $0.callUUID == parked.b && $0.isOnHold })
        #expect(swap.contains { $0.callUUID == parked.a && !$0.isOnHold })
        #expect(parked.endActions(for: parked.b) == 0, "B's call is not taken down first")
        parked.aJoin.open()
    }

    /// Residual of the second-accept round: a second in-app accept, of a
    /// third room, gives up the first one's screen. With A parked behind that
    /// screen, its dismissal brought A's screen forward until the second
    /// answer's screen parked it again. A's screen stays parked now.
    @Test
    mutating func aScreenGivenUpByANewerAcceptLeavesTheParkedScreenParked() async throws {
        let parked = try await aCallParkedForAnInAppAccept()
        let lookup = LookupGate()

        try await acceptASecondInAppRing(over: parked, lookup: lookup)
        try await waitFor { tabCoordinator?.overlayCoordinator !== parked.b1Screen }

        #expect(tabCoordinator?.overlayCoordinator == nil, "A's screen is not brought forward")
        #expect(parked.aScreen.isParked)
        #expect(parked.service.heldCallPublisher.value?.roomID == parked.roomA.id, "A stays parked for the second answer")

        lookup.open()
        let b2Screen = try await waitForCallScreen(roomID: parked.roomB2.id)
        #expect(tabCoordinator?.overlayCoordinator === b2Screen)
        #expect(parked.aScreen.isParked, "A's screen waits behind the second answer's")
        parked.openJoins()
    }

    /// The second accept's ring ending while its room is looked up: the call
    /// parked for it comes back, and with it its screen.
    @Test
    mutating func theParkedScreenComesBackWhenTheNewerAcceptNeverStarts() async throws {
        let parked = try await aCallParkedForAnInAppAccept()
        let lookup = LookupGate()
        try await acceptASecondInAppRing(over: parked, lookup: lookup)
        try await waitFor { tabCoordinator?.overlayCoordinator !== parked.b1Screen }

        parked.b2Info.send(RoomInfoProxyMock(.init(id: parked.roomB2.id, hasOngoingCall: false)))
        try await waitFor { !parked.service.isAcceptedRingLive(forRoomID: parked.roomB2.id) }
        lookup.open()
        try await waitFor { parked.service.heldCallPublisher.value == nil }
        try await waitFor { tabCoordinator?.overlayCoordinator === parked.aScreen }

        #expect(tabCoordinator?.overlayCoordinator === parked.aScreen, "A's screen comes back")
        #expect(!parked.aScreen.isParked)
        #expect(parked.service.heldCallPublisher.value == nil)
        #expect(parked.service.ongoingCallRoomIDPublisher.value == parked.roomA.id)
        #expect(parked.callController.requestedTransactions.flatMap(\.actions).contains { ($0 as? CXSetHeldCallAction).map { $0.callUUID == parked.a && !$0.isOnHold } ?? false },
                "A is resumed")
        parked.openJoins()
    }

    /// A answered from the CallKit banner and on its screen, then a ring of B1
    /// in the app (CallKit refused it) accepted: B1's screen is up and still
    /// connecting, so unregistered, with A's screen parked behind it.
    private mutating func aCallParkedForAnInAppAccept() async throws -> ParkedForAnAccept {
        let callProvider = CXProviderMock(.init())
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in completion(nil) }
        let callController = CallControllerStub()
        let service = CallKitService(callProvider: callProvider, callController: callController, roomRouting: recents.routing)
        let joins = (a: LookupGate(), b1: LookupGate(), b2: LookupGate())
        let roomA = Self.callableRoom(id: "!a:example.com")
        try Self.holdJoin(of: roomA, on: joins.a)
        let roomB1 = Self.callableRoom(id: "!b1:example.com")
        try Self.holdJoin(of: roomB1, on: joins.b1)
        let roomB2 = Self.callableRoom(id: "!b2:example.com")
        try Self.holdJoin(of: roomB2, on: joins.b2)
        let b2Info = CurrentValueSubject<RoomInfoProxyProtocol, Never>(roomB2.infoPublisher.value)
        roomB2.infoPublisher = b2Info.asCurrentValuePublisher()
        let rooms = [roomA, roomB1, roomB2]
        clientProxy.roomForIdentifierClosure = { roomID in rooms.first { $0.id == roomID }.map { .joined($0) } }
        service.observeSessions(.init([userSession]))
        startCoordinator(callKitService: service)

        let a = try await answerFromCallKit(roomID: roomA.id, notification: "$a", service: service, callProvider: callProvider)
        let aScreen = try await waitForCallScreen(roomID: roomA.id)
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in
            completion(CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        try await ringInApp(roomID: roomB1.id, notification: "$b1", service: service).send(.accept)
        let b1Screen = try await waitForCallScreen(roomID: roomB1.id)
        #expect(aScreen.isParked, "precondition: A is parked behind B1's screen")
        return ParkedForAnAccept(service: service, callController: callController, roomA: roomA, roomB2: roomB2, b2Info: b2Info,
                                 a: a, aScreen: aScreen, b1Screen: b1Screen, joins: [joins.a, joins.b1, joins.b2])
    }

    /// A ring of B2 in the app, accepted while its room's lookup for the
    /// screen waits on `lookup`. The service's observer of B2 is in place
    /// first.
    private mutating func acceptASecondInAppRing(over parked: ParkedForAnAccept, lookup: LookupGate) async throws {
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator == nil }
        let incoming = try await ringInApp(roomID: parked.roomB2.id, notification: "$b2", service: parked.service)
        let rooms = [parked.roomA, parked.roomB2]
        clientProxy.roomForIdentifierClosure = { roomID in
            if roomID == parked.roomB2.id {
                await lookup.wait()
            }
            return rooms.first { $0.id == roomID }.map { .joined($0) }
        }
        incoming.send(.accept)
    }

    /// A ring of `roomID` that CallKit refused, ringing in the app.
    private func ringInApp(roomID: String, notification: String, service: CallKitService) async throws -> NativeCallIncomingScreenCoordinator {
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30)
        push.dict[CallKitNotificationKey.receiverID.rawValue] = clientProxy.userID // AGENT-PLATFORM (1.0.4): rings for this flow's account
        push.dict[CallKitNotificationKey.roomID.rawValue] = roomID
        push.dict[CallKitNotificationKey.rtcNotifyEventID.rawValue] = notification
        await waitForConfirmation { confirmation in
            service.pushRegistry(PKPushRegistry(queue: nil), didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        // The service's observer of the ringing room is in place.
        try await Task.sleep(for: .milliseconds(50))
        return try #require(tabCoordinator?.fullScreenCoverCoordinator as? NativeCallIncomingScreenCoordinator)
    }

    /// A real service with A parked behind B, both answered from the CallKit
    /// banner and on their screens, and B's screen showing its call's end
    /// (its SFU refused the session). A's join waits, so A stays connecting.
    private mutating func aCallParkedBehindAnEndedOne() async throws -> ParkedBehindEnded {
        let callProvider = CXProviderMock(.init())
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in completion(nil) }
        let callController = CallControllerStub()
        let service = CallKitService(callProvider: callProvider, callController: callController, roomRouting: recents.routing)
        let roomA = Self.callableRoom(id: "!a:example.com")
        let aJoin = LookupGate()
        try Self.holdJoin(of: roomA, on: aJoin)
        let roomB = Self.callableRoom(id: "!b:example.com")
        let rooms = [roomA, roomB]
        clientProxy.roomForIdentifierClosure = { roomID in rooms.first { $0.id == roomID }.map { .joined($0) } }
        service.observeSessions(.init([userSession]))
        startCoordinator(callKitService: service)

        let a = try await answerFromCallKit(roomID: roomA.id, notification: "$a", service: service, callProvider: callProvider)
        let aScreen = try await waitForCallScreen(roomID: roomA.id)
        let b = try await answerFromCallKit(roomID: roomB.id, notification: "$b", service: service, callProvider: callProvider)
        let bScreen = try await waitForCallScreen(roomID: roomB.id)
        #expect(aScreen.isParked, "precondition: A is parked behind B")
        try await waitFor { bScreen.hasCallEnded }
        return try ParkedBehindEnded(service: service,
                                     callController: callController,
                                     roomA: roomA,
                                     roomB: roomB,
                                     a: a,
                                     aScreen: aScreen,
                                     aSession: #require(try roomA.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock),
                                     aJoin: aJoin,
                                     b: b,
                                     bScreen: bScreen)
    }

    /// A ring of `roomID` reported to CallKit, answered from its banner, and
    /// routed to its screen.
    private func answerFromCallKit(roomID: String, notification: String, service: CallKitService, callProvider: CXProviderMock) async throws -> UUID {
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30)
        push.dict[CallKitNotificationKey.receiverID.rawValue] = clientProxy.userID // AGENT-PLATFORM (1.0.4): rings for this flow's account
        push.dict[CallKitNotificationKey.roomID.rawValue] = roomID
        push.dict[CallKitNotificationKey.rtcNotifyEventID.rawValue] = notification
        await waitForConfirmation { confirmation in
            service.pushRegistry(PKPushRegistry(queue: nil), didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        let callKitID = try #require(callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last?.uuid)
        service.provider(CXProvider(configuration: CXProviderConfiguration()), perform: CXAnswerCallAction(call: callKitID))
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: roomID, isVoiceCall: true), animated: true)
        return callKitID
    }

    /// The call screen of `roomID` once it is on screen.
    private func waitForCallScreen(roomID: String) async throws -> NativeCallScreenCoordinator {
        try await waitFor { (tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)?.callRoomID == roomID }
        return try #require(tabCoordinator?.overlayCoordinator as? NativeCallScreenCoordinator)
    }

    /// The room's next call session joins only once `gate` opens: its screen stays connecting.
    private static func holdJoin(of room: JoinedRoomProxyMock, on gate: LookupGate) throws {
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
            await gate.wait()
            return .success(())
        }
    }

    @Test("With the app off the screen a call that would end another one doesn't start, asks nothing and says so; alone, it starts")
    mutating func aSecondCallOffTheScreen() async throws {
        clientProxy.roomForIdentifierClosure = { .joined(Self.callableRoom(id: $0, hasOngoingCall: $0 == "3", joinHangs: true)) }
        let person = try personAskedBeforeCalls()
        let flow = try #require(userSessionFlowCoordinator)
        var said = [String]()
        flow.callStartQuestion.isOnScreen = { false }
        flow.callStartQuestion.sayNotStarted = { said.append("\($0) \($1)") }
        
        flow.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: false)
        let call = try await waitForCallScreen(roomID: "3")
        #expect(said.isEmpty)
        
        flow.handleAppRoute(.call(roomID: "2", isVoiceCall: true), animated: false)
        try await waitFor { !said.isEmpty }
        #expect(said.count == 1 && said[0].hasPrefix("2 "))
        flow.callStartQuestion.isOnScreen = { true } // Back in the app nothing is left waiting.
        try await Task.sleep(for: .milliseconds(100))
        #expect(person.asked.isEmpty)
        #expect(tabCoordinator?.overlayCoordinator === call)
        #expect(!call.hasCallEnded)
        #expect(flow.liveCallRoomIDs == ["3"])
    }
    
    @Test("A question can be seen unless the app is in the background: also on its way in, from Recents, and behind the lock",
          arguments: [(UIApplication.State.active, true), (.inactive, true), (.background, false)])
    func whenAQuestionCanBeSeen(appState: UIApplication.State, isOnScreen: Bool) throws {
        let question = try #require(userSessionFlowCoordinator).makeCallStartQuestion()
        appMediator.underlyingAppState = appState
        #expect(question.isOnScreen() == isOnScreen)
    }
    
    @Test("What it says names whom one called, opens their chat and calls nobody")
    func theNoticeOfACallNotStarted() async throws {
        let center = UserNotificationCenterMock()
        CallNotStartedNotification.post(roomID: "!room:example.com", name: "Олена", userID: "@alice:example.com", notificationCenter: center)
        try await waitFor { center.addCalled }
        let content = try #require(center.addReceivedRequest).content
        #expect(content.title == "Call not started")
        #expect(content.body == "You're already in a call. End it to call Олена.")
        #expect(content.roomID == "!room:example.com" && content.receiverID == "@alice:example.com")
        #expect(content.agentPlatformTap == nil, "it opens the chat, as a missed call's")
        #expect(content.eventID == nil)
    }
    
    @Test("A tap on a refused call's notice calls nobody by itself; its «Call anyway» does", arguments: [false, true])
    mutating func aRefusedCallsNoticeAsksFirst(agrees: Bool) async throws {
        let roomID = "!room:example.com"
        clientProxy.roomForIdentifierClosure = { .joined(Self.callableRoom(id: $0, hasOngoingCall: false)) }
        let notice = RefusedCallNotice(roomID: roomID, isVoiceCall: true, reason: .identity, name: "Olena")
        var asked = [RefusedCallNotice]()
        userSessionFlowCoordinator.callStartQuestion.asksAgain = {
            asked.append($0)
            return agrees
        }
        
        userSessionFlowCoordinator.handleAppRoute(.refusedCall(notice), animated: false)
        try await waitFor { !asked.isEmpty }
        #expect(asked == [notice])
        if agrees {
            _ = try await waitForCallScreen(roomID: roomID)
        } else {
            try await Task.sleep(for: .milliseconds(100))
            #expect(!userSessionFlowCoordinator.hasCallScreen)
        }
    }
    
    @Test("A tap on the notice while the refused call's own screen is still up brings that screen back, and asks and calls nobody")
    func aRefusedCallsNoticeReturnsToItsScreen() async throws {
        let room = Self.callableRoom(id: "3")
        let rtcSession = try #require(try room.matrixRTCSessionReturnValue.get() as? MatrixRTCSessionMock)
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .failure(.ringRefused(.init(userID: "@bob:matrix.org", insecureDevices: ["BOBPHONE"])))
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        var asked = 0
        userSessionFlowCoordinator.callStartQuestion.asksAgain = { _ in
            asked += 1
            return true
        }
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "3", isVoiceCall: true), animated: true)
        let refused = try await waitForCallScreen(roomID: "3")
        try await waitFor { refused.alertInfo?.primaryButton.title == UntranslatedL10n.screenNativeCallRingRefusedCallAnyway }
        #expect(refused.hasCallEnded)
        tabCoordinator?.setOverlayPresentationMode(.minimized)

        userSessionFlowCoordinator.handleAppRoute(.refusedCall(.init(roomID: "3", isVoiceCall: true, reason: .device, name: "Bob")), animated: true)
        try await Task.sleep(for: .milliseconds(100))

        #expect(tabCoordinator?.overlayPresentationMode == .fullScreen)
        #expect(tabCoordinator?.overlayCoordinator === refused)
        #expect(refused.alertInfo?.primaryButton.title == UntranslatedL10n.screenNativeCallRingRefusedCallAnyway, "with its alert")
        #expect(asked == 0)
        #expect(rtcSession.joinEncryptMediaNotificationMediaLanguageCallsCount == 1)
    }

    /// Answers for the person when a call would end the one they are in.
    private func askBeforeCalls(_ agrees: @escaping () async -> Bool) {
        let flow = userSessionFlowCoordinator
        flow?.callStartQuestion = CallStartQuestion(liveCallRoomIDs: { [weak flow] in flow?.liveCallRoomIDs ?? [] },
                                                    callKitChanges: flow?.callKitChanges ?? Empty().eraseToAnyPublisher(),
                                                    ask: { _, _, _ in await agrees() },
                                                    takeAway: { })
    }

    /// The person a call that would end another one asks, over the flow's own calls. Taking the question away only counts:
    /// their answer may still come after it.
    private func personAskedBeforeCalls() throws -> PersonAsked {
        let flow = try #require(userSessionFlowCoordinator)
        let person = PersonAsked()
        flow.callStartQuestion = CallStartQuestion(liveCallRoomIDs: { [weak flow] in flow?.liveCallRoomIDs ?? [] },
                                                   callKitChanges: flow.callKitChanges,
                                                   ask: { await person.ask($0, $1, $2) },
                                                   takeAway: { person.takenAwayCount += 1 })
        return person
    }

    /// A real `CallKitService` behind a fresh coordinator, ringing in the app
    /// because CallKit refused the ring.
    private mutating func ringInApp(roomShowsTheCall: Bool, withSheetsOpen: Bool = false) async throws -> InAppRing {
        let roomID = "!room:example.com"
        let callProvider = CXProviderMock(.init())
        callProvider.reportNewIncomingCallWithUpdateCompletionClosure = { _, _, completion in
            completion(CXErrorCodeIncomingCallError(.filteredByDoNotDisturb))
        }
        let callController = CallControllerStub()
        let service = CallKitService(callProvider: callProvider, callController: callController, roomRouting: recents.routing)
        
        let observedRoom = JoinedRoomProxyMock(.init(id: roomID, hasOngoingCall: roomShowsTheCall))
        let roomInfo = CurrentValueSubject<RoomInfoProxyProtocol, Never>(observedRoom.infoPublisher.value)
        observedRoom.infoPublisher = roomInfo.asCurrentValuePublisher()
        observedRoom.subscribeToCallDeclineEventsRtcNotificationEventIDListenerReturnValue = .success(TaskHandleSDKMock())
        Self.ringsWhileTheRoomShowsTheCall(observedRoom)
        clientProxy.roomForIdentifierClosure = { _ in .joined(observedRoom) }
        service.observeSessions(.init([userSession]))
        
        startCoordinator(callKitService: service)
        if withSheetsOpen {
            try openSheetsAboveTheTabs()
        }
        
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: 30)
        
        push.dict[CallKitNotificationKey.receiverID.rawValue] = clientProxy.userID // AGENT-PLATFORM (1.0.4): rings for this flow's account
        push.dict[CallKitNotificationKey.roomID.rawValue] = roomID
        await waitForConfirmation { confirmation in
            service.pushRegistry(PKPushRegistry(queue: nil), didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator is NativeCallIncomingScreenCoordinator }
        let screen = try #require(tabCoordinator?.fullScreenCoverCoordinator as? NativeCallIncomingScreenCoordinator)
        // The service's observer of the ringing room is in place.
        try await Task.sleep(for: .milliseconds(50))
        return InAppRing(roomID: roomID, roomInfo: roomInfo, screen: screen, service: service, callProvider: callProvider, callController: callController)
    }
    
    private static func callableRoom(id: String, hasOngoingCall: Bool = true, isEncryptionStateKnown: Bool = true, joinHangs: Bool = false) -> JoinedRoomProxyMock {
        let roomProxy = JoinedRoomProxyMock(.init(id: id, name: "Room \(id)", isEncryptionStateKnown: isEncryptionStateKnown, hasOngoingCall: hasOngoingCall))
        roomProxy.subscribeToCallDeclineEventsRtcNotificationEventIDListenerReturnValue = .success(TaskHandleSDKMock())
        let rtcSession = MatrixRTCSessionMock()
        rtcSession.underlyingOwnIdentity = "@alice:matrix.org:DEVICE"
        rtcSession.underlyingUpdates = Empty().eraseToAnyPublisher()
        rtcSession.joinEncryptMediaNotificationMediaLanguageReturnValue = .success(())
        if joinHangs {
            rtcSession.joinEncryptMediaNotificationMediaLanguageClosure = { _, _, _, _ in
                try? await Task.sleep(for: .seconds(30)) // Still joining: the call is live, not ended.
                return .success(())
            }
        }
        rtcSession.setMediaReturnValue = .success(())
        rtcSession.rtcNotificationEventIDReturnValue = "$ring:matrix.org"
        rtcSession.transportCredentialsReturnValue = .failure(.roomInvalid)
        rtcSession.leaveReturnValue = .success(())
        rtcSession.membershipsReturnValue = .success([.init(userID: "@bob:matrix.org", deviceID: "BOB", identity: "@bob:matrix.org:BOB")])
        roomProxy.matrixRTCSessionReturnValue = .success(rtcSession)
        ringsWhileTheRoomShowsTheCall(roomProxy)
        return roomProxy
    }
    
    /// What Rust says of a ring in `roomProxy`: its call is over once the room has shown it and does no more.
    private static func ringsWhileTheRoomShowsTheCall(_ roomProxy: JoinedRoomProxyMock) {
        var hasShownTheCall = false
        roomProxy.ringCallStateCallerIDRingTimestampRingEventIDClosure = { [weak roomProxy] _, _, _ in
            guard let roomProxy else { return .ended }
            guard !roomProxy.infoPublisher.value.hasRoomCall else {
                hasShownTheCall = true
                return .live
            }
            return hasShownTheCall ? .ended : .notSyncedYet
        }
    }
    
    // MARK: - Helpers
    
    private func process(route: AppRoute,
                         expectedUserSessionState: UserSessionFlowCoordinator.State? = nil,
                         expectedChatsState: ChatsTabFlowCoordinatorStateMachine.State? = nil) async throws {
        // Keep the previous root coordinator alive while waiting, otherwise a newly presented
        // coordinator could be allocated at the same address and be mistaken for it below.
        let previousDetailRootCoordinator = chatsSplitCoordinator?.detailRootCoordinator
        let previousDetailRootCoordinatorID = previousDetailRootCoordinator.map { ObjectIdentifier($0) }
        
        let deferredUserSession: DeferredFulfillment<UserSessionFlowCoordinator.State>? = if let expectedUserSessionState {
            deferFulfillment(stateMachineFactory.userSessionFlowStatePublisher) { $0 == expectedUserSessionState }
        } else {
            nil
        }
        
        let deferredChatsState: DeferredFulfillment<ChatsTabFlowCoordinatorStateMachine.State>? = if let expectedChatsState {
            deferFulfillment(stateMachineFactory.chatsTabFlowStatePublisher) { $0 == expectedChatsState }
        } else {
            nil
        }
        
        userSessionFlowCoordinator.handleAppRoute(route, animated: true)
        try await deferredUserSession?.fulfill()
        try await deferredChatsState?.fulfill()
        
        // The state machines' states change before the coordinators have updated their stacks,
        // so also wait for the navigation side effects implied by the expected states.
        switch expectedUserSessionState {
        case .tabBar:
            let tabCoordinator = try #require(tabCoordinator)
            let deferredSheet = deferFulfillment(tabCoordinator.observe(\.sheetCoordinatorID)) { $0 == nil }
            try await deferredSheet.fulfill()
        default:
            break
        }
        
        switch expectedChatsState {
        case .roomList(detailState: .some(.room)):
            let splitCoordinator = try #require(chatsSplitCoordinator)
            let deferredDetail = deferFulfillment(splitCoordinator.observe(\.detailRootCoordinatorID)) { $0 != nil && $0 != previousDetailRootCoordinatorID }
            try await deferredDetail.fulfill()
        default:
            break
        }
        
        withExtendedLifetime(previousDetailRootCoordinator) { }
    }
    
    // MARK: Session verification
    
    /// AGENT-PLATFORM (1.0.4, dev walk 2026-12-13): every security state value added another subscriber to the
    /// verification requests, so one request opened seven screens and six failed to acknowledge it.
    @Test
    mutating func oneVerificationRequestOpensOneScreenHoweverOftenTheSecurityStateChanges() async throws {
        let controller = SessionVerificationControllerProxyMock.configureMock()
        clientProxy.sessionVerificationController = controller
        let securityState = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .verified, recoveryState: .unknown))
        userSession.sessionSecurityStatePublisher = securityState.asCurrentValuePublisher()
        startCoordinator(callKitService: callKitService)
        
        for recoveryState in [SecureBackupRecoveryState.disabled, .enabled, .disabled, .unknown, .enabled] {
            securityState.send(.init(verificationState: .verified, recoveryState: recoveryState))
        }
        try await Task.sleep(for: .milliseconds(50)) // the security state's main-queue hops
        
        controller.actions.send(.receivedVerificationRequest(details: SessionVerificationRequestDetailsView_Previews.details))
        try await waitFor { controller.acknowledgeVerificationRequestDetailsCalled }
        try await Task.sleep(for: .milliseconds(100)) // room for any second screen to acknowledge too
        
        #expect(controller.acknowledgeVerificationRequestDetailsCallsCount == 1)
    }
    
    /// AGENT-PLATFORM (1.0.4): the controller can be missing on the first security state values; a later value
    /// subscribes, still once.
    @Test
    mutating func verificationRequestsAreObservedOnceTheControllerAppears() async throws {
        clientProxy.sessionVerificationController = nil
        let securityState = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .verified, recoveryState: .unknown))
        userSession.sessionSecurityStatePublisher = securityState.asCurrentValuePublisher()
        startCoordinator(callKitService: callKitService)
        securityState.send(.init(verificationState: .verified, recoveryState: .disabled))
        try await Task.sleep(for: .milliseconds(50)) // the security state's main-queue hops
        
        let controller = SessionVerificationControllerProxyMock.configureMock()
        clientProxy.sessionVerificationController = controller
        for recoveryState in [SecureBackupRecoveryState.enabled, .disabled, .enabled] {
            securityState.send(.init(verificationState: .verified, recoveryState: recoveryState))
        }
        try await Task.sleep(for: .milliseconds(50))
        
        controller.actions.send(.receivedVerificationRequest(details: SessionVerificationRequestDetailsView_Previews.details))
        try await waitFor { controller.acknowledgeVerificationRequestDetailsCalled }
        try await Task.sleep(for: .milliseconds(100)) // room for any second screen to acknowledge too
        
        #expect(controller.acknowledgeVerificationRequestDetailsCallsCount == 1)
    }
    
    /// AGENT-PLATFORM (1.0.4): an account that stays signed in while another is shown keeps its controller running;
    /// its stopped flow must not present (and acknowledge) a request on a screen nobody sees.
    @Test
    mutating func aStoppedFlowPresentsNoVerificationRequest() async throws {
        let controller = SessionVerificationControllerProxyMock.configureMock()
        clientProxy.sessionVerificationController = controller
        let securityState = CurrentValueSubject<SessionSecurityState, Never>(.init(verificationState: .verified, recoveryState: .disabled))
        userSession.sessionSecurityStatePublisher = securityState.asCurrentValuePublisher()
        startCoordinator(callKitService: callKitService)
        try await Task.sleep(for: .milliseconds(50)) // the security state's main-queue hop
        
        userSessionFlowCoordinator.stop()
        controller.actions.send(.receivedVerificationRequest(details: SessionVerificationRequestDetailsView_Previews.details))
        try await Task.sleep(for: .milliseconds(150))
        
        #expect(!controller.acknowledgeVerificationRequestDetailsCalled)
    }
    
    /// 1.0.5: an agent's request opens nothing, and a person's still does.
    @Test
    mutating func onlyAPersonsVerificationRequestOpensAScreen() async throws {
        let controller = SessionVerificationControllerProxyMock.configureMock()
        clientProxy.sessionVerificationController = controller
        startCoordinator(callKitService: callKitService)
        try await Task.sleep(for: .milliseconds(50)) // the security state's main-queue hop
        
        for agentID in ["@assistant-bob:matrix.org", "@agent-acme-sales:matrix.org"] {
            controller.actions.send(.receivedVerificationRequest(details: Self.verificationRequest(from: agentID)))
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(!controller.acknowledgeVerificationRequestDetailsCalled)
        
        controller.actions.send(.receivedVerificationRequest(details: Self.verificationRequest(from: "@bob:matrix.org")))
        try await waitFor { controller.acknowledgeVerificationRequestDetailsCalled }
        #expect(controller.acknowledgeVerificationRequestDetailsReceivedDetails?.senderProfile.id == "@bob:matrix.org")
    }
    
    /// 1.0.5: nor does the person start one with an agent, from whatever screen it is asked.
    @Test(arguments: [("@assistant-bob:matrix.org", false), ("@agent-acme-sales:matrix.org", false), ("@bob:matrix.org", true)])
    mutating func thePersonStartsAVerificationWithAPersonOnly(userID: String, opensAScreen: Bool) {
        clientProxy.sessionVerificationController = SessionVerificationControllerProxyMock.configureMock()
        startCoordinator(callKitService: callKitService)
        
        userSessionFlowCoordinator.presentSessionVerificationScreen(flow: .userInitiator(userID: userID))
        
        let sheet = tabCoordinator?.sheetCoordinator as? NavigationStackCoordinator
        #expect((sheet?.rootCoordinator is SessionVerificationScreenCoordinator) == opensAScreen)
    }
    
    private static func verificationRequest(from userID: String) -> Spiral.SessionVerificationRequestDetails {
        .init(senderProfile: UserProfile(userID: userID), flowID: "flow-id", deviceID: "device-id", deviceDisplayName: nil, firstSeenDate: .now)
    }
    
    private func waitFor(attempts: Int = 200, _ condition: () -> Bool) async throws {
        for _ in 0..<attempts {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for the expected state")
    }
}

private struct ParkedBehindEnded {
    let service: CallKitService
    let callController: CallControllerStub
    let roomA: JoinedRoomProxyMock
    let roomB: JoinedRoomProxyMock
    let a: UUID
    let aScreen: NativeCallScreenCoordinator
    let aSession: MatrixRTCSessionMock
    let aJoin: LookupGate
    let b: UUID
    let bScreen: NativeCallScreenCoordinator

    func endActions(for callKitID: UUID) -> Int {
        callController.requestedTransactions.flatMap(\.actions).compactMap { $0 as? CXEndCallAction }.count { $0.callUUID == callKitID }
    }
}

private struct ParkedForAnAccept {
    let service: CallKitService
    let callController: CallControllerStub
    let roomA: JoinedRoomProxyMock
    let roomB2: JoinedRoomProxyMock
    /// What the service's observer of B2's ring sees.
    let b2Info: CurrentValueSubject<RoomInfoProxyProtocol, Never>
    let a: UUID
    let aScreen: NativeCallScreenCoordinator
    let b1Screen: NativeCallScreenCoordinator
    let joins: [LookupGate]

    func openJoins() {
        joins.forEach { $0.open() }
    }
}

private struct InAppRing {
    let roomID: String
    /// What the service's observer of the ringing room sees.
    let roomInfo: CurrentValueSubject<RoomInfoProxyProtocol, Never>
    let screen: NativeCallIncomingScreenCoordinator
    let service: CallKitService
    let callProvider: CXProviderMock
    let callController: CallControllerStub
}

/// CallKit transactions that succeed without reaching the system.
private final class CallControllerStub: CXCallControllerProtocol {
    private(set) var requestedTransactions = [CXTransaction]()

    func request(_ transaction: CXTransaction) async throws {
        requestedTransactions.append(transaction)
    }

    func request(_ transaction: CXTransaction, completion: @escaping @Sendable (Error?) -> Void) {
        requestedTransactions.append(transaction)
        completion(nil)
    }
}

/// CallKit's calls in `CallKitServiceMock`, by room, as a test changes them (lane BZ).
private final class MockCallKitCalls: @unchecked Sendable {
    var byRoom: [String: UUID] = [:]
}

/// A manually-opened suspension point for scripting "the user acted while
/// this lookup was in flight".
private final class LookupGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if isOpen {
                    continuation.resume()
                } else {
                    continuations.append(continuation)
                }
            }
        }
    }

    func open() {
        let waiting: [CheckedContinuation<Void, Never>] = lock.withLock {
            isOpen = true
            defer { continuations.removeAll() }
            return continuations
        }
        waiting.forEach { $0.resume() }
    }
}

/// A window whose size class a test sets: a bare window has none.
private final class SizeClassWindow: UIWindow {
    var horizontalSizeClass = UIUserInterfaceSizeClass.compact
    
    override var traitCollection: UITraitCollection {
        UITraitCollection(horizontalSizeClass: horizontalSizeClass)
    }
}

// MARK: - The call screen on top (1.0.2)

// An extension, so the suite's body stays within SwiftLint's length; the tests run in the same suite.
extension UserSessionFlowCoordinatorTests {
    /// AGENT-PLATFORM (1.0.2, DEBT "a call under the sheet"): the call screen is the tab view's overlay, which every
    /// sheet and cover sits above: answered with Settings open, the call ran with its controls hidden. The sheets
    /// close, and the viewers over the app are told to.
    @Test
    func aCallClosesTheSheetsAboveItsScreen() async throws {
        callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>("1").asCurrentValuePublisher()
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        try openSheetsAboveTheTabs()
        let viewersTold = Mutex(0)
        let observer = NotificationCenter.default.addObserver(forName: .callScreenWillCoverTheApp, object: nil, queue: nil) { _ in
            viewersTold.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "1", isVoiceCall: true), animated: true)
        try await waitFor { tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator }
        
        try expectNoSheetAboveTheTabs()
        #expect(viewersTold.withLock { $0 } == 1, "the media and post viewers are told to close")
    }
    
    /// The in-app ring is a cover of the tab view, which can't present while a sheet is up there or in a tab.
    @Test
    mutating func theInAppRingClosesTheSheetsSoItCanShow() async throws {
        let ring = try await ringInApp(roomShowsTheCall: true, withSheetsOpen: true)
        
        #expect(tabCoordinator?.fullScreenCoverCoordinator === ring.screen)
        try expectNoSheetAboveTheTabs()
    }
    
    /// The ring is above an ongoing call on purpose (G15): a call screen coming up under it leaves it there.
    @Test
    mutating func aCallScreenComingUpLeavesTheInAppRingAboveIt() async throws {
        let ring = try await ringInApp(roomShowsTheCall: true)
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "!other:example.com", isVoiceCall: true), animated: true)
        _ = try await waitForCallScreen(roomID: "!other:example.com")
        
        #expect(tabCoordinator?.fullScreenCoverCoordinator === ring.screen, "the ring stays up")
    }
    
    /// review of 93d0663ef: closing onboarding's cover left its flow mid-step, so identity confirmation, AI
    /// consent and the invite welcome were skipped for the run. Onboarding stays; the call waits under it.
    @Test
    mutating func aCallLeavesOnboardingAboveItsScreen() async throws {
        startUnverified(gate: LookupGate())
        let onboarding = try #require(onboardingStack)
        #expect(tabCoordinator?.fullScreenCoverCoordinator === onboarding, "precondition: onboarding is up")
        
        try await routeACall()
        
        #expect(tabCoordinator?.fullScreenCoverCoordinator === onboarding)
    }
    
    /// The welcome is consumed as it shows: closing its cover lost it for good.
    @Test
    mutating func aCallLeavesTheInviteWelcomeAboveItsScreen() async throws {
        let gate = LookupGate()
        startWithAIConsentRead(needsDecision: false, gate: gate)
        userSessionFlowCoordinator.presentInviteWelcome(inviterUserID: "@inviter:spiral.md")
        gate.open()
        try await waitForCover { $0 is InviteWelcomeScreenCoordinator }
        
        try await routeACall()
        
        #expect(tabCoordinator?.fullScreenCoverCoordinator is InviteWelcomeScreenCoordinator)
    }
    
    /// review of 93d0663ef: the directory's cover had no dismissal callback, so a call closing it left the
    /// Chats state on the directory and no chat opened until a relaunch.
    @Test
    func aCallClosesTheRoomDirectoryAndTheChatsStateFollows() async throws {
        let flow = try #require(userSessionFlowCoordinator)
        let chatsState = try #require(Mirror(reflecting: flow).descendant("chatsTabFlowCoordinator", "stateMachine") as? ChatsTabFlowCoordinatorStateMachine)
        clientProxy.roomDirectorySearchProxyReturnValue = RoomDirectorySearchProxyMock(.init(results: []))
        chatsState.processEvent(.showRoomDirectorySearchScreen)
        try await waitFor { chatsSplitCoordinator?.fullScreenCoverCoordinator is RoomDirectorySearchScreenCoordinator }
        
        try await routeACall()
        
        #expect(chatsSplitCoordinator?.fullScreenCoverCoordinator == nil)
        guard case .roomList = chatsState.state else {
            Issue.record("the Chats state stayed on \(chatsState.state)")
            return
        }
    }
    
    /// review of 93d0663ef: a recovery key to note down, a PIN being set, a device-owner check holding a
    /// continuation. Their person can't swipe them away; a call doesn't either. The post catalogue refuses the swipe
    /// too, but only against a gesture clash (review of ee42fd8a4): a call closes it, so a ring can present.
    @Test
    func aCallLeavesTheSheetsTheirPersonCantSwipeAway() async throws {
        let keyStack = NavigationStackCoordinator()
        keyStack.setRootCoordinator(BlankFormCoordinator())
        keyStack.push(SwipeRefusingScreen())
        let catalogue = NavigationStackCoordinator()
        catalogue.isInteractiveDismissDisabled = true
        try #require(chatsSplitCoordinator).setSheetCoordinator(keyStack)
        try #require(settingsStack).setSheetCoordinator(catalogue)
        try #require(tabCoordinator).setSheetCoordinator(BlankFormCoordinator())
        
        try await routeACall()
        
        #expect(chatsSplitCoordinator?.sheetCoordinator === keyStack)
        #expect(settingsStack?.sheetCoordinator == nil, "the post catalogue refuses the swipe for a gesture clash, not to keep anything")
        #expect(tabCoordinator?.sheetCoordinator == nil, "a sheet that lets go still closes")
    }
    
    /// A route back to a call living behind its bar returns to its full screen, which a sheet would cover.
    @Test
    func aCallRouteBackToItsBarClosesTheSheets() async throws {
        let (screen, join) = try await aMinimizedCallUnderSheets()
        
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: screen.callRoomID, isVoiceCall: true), animated: true)
        try await waitFor { tabCoordinator?.overlayPresentationMode == .fullScreen }
        
        #expect(tabCoordinator?.overlayCoordinator === screen)
        try expectNoSheetAboveTheTabs()
        join.open()
    }
    
    /// The call bar's tap (and the PiP window's restore button) brings the full screen back over any sheet.
    @Test
    func expandingTheCallBarClosesTheSheets() async throws {
        let (screen, join) = try await aMinimizedCallUnderSheets()
        let viewModel = try #require(Mirror(reflecting: screen).descendant("viewModel") as? NativeCallScreenViewModelProtocol)
        
        viewModel.context.send(viewAction: .expand)
        try await waitFor { tabCoordinator?.overlayPresentationMode == .fullScreen }
        
        try expectNoSheetAboveTheTabs()
        join.open()
    }
    
    /// A parked call's screen coming back (the newer accept never started) closes the sheets opened meanwhile.
    @Test
    mutating func theParkedScreenComingBackClosesTheSheets() async throws {
        let parked = try await aCallParkedForAnInAppAccept()
        let lookup = LookupGate()
        try await acceptASecondInAppRing(over: parked, lookup: lookup)
        try await waitFor { tabCoordinator?.overlayCoordinator !== parked.b1Screen }
        try openSheetsAboveTheTabs()
        
        parked.b2Info.send(RoomInfoProxyMock(.init(id: parked.roomB2.id, hasOngoingCall: false)))
        try await waitFor { !parked.service.isAcceptedRingLive(forRoomID: parked.roomB2.id) }
        lookup.open()
        try await waitFor { tabCoordinator?.overlayCoordinator === parked.aScreen }
        
        #expect(tabCoordinator?.overlayCoordinator === parked.aScreen)
        try expectNoSheetAboveTheTabs()
        parked.openJoins()
    }
    
    /// A call answered from CallKit (still held), routed to its screen.
    private func routeACall() async throws {
        userSession.agentPlatformService = nil // The call screens run without the platform, as the other call tests do.
        callKitService.ongoingCallRoomIDPublisher = CurrentValueSubject<String?, Never>("1").asCurrentValuePublisher()
        clientProxy.roomForIdentifierClosure = { roomID in .joined(Self.callableRoom(id: roomID)) }
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "1", isVoiceCall: true), animated: true)
        try await waitFor { tabCoordinator?.overlayCoordinator is NativeCallScreenCoordinator }
    }
    
    /// A call behind its bar, connecting until `join` opens, with sheets opened over the tabs since.
    private func aMinimizedCallUnderSheets() async throws -> (screen: NativeCallScreenCoordinator, join: LookupGate) {
        let room = Self.callableRoom(id: "1")
        let join = LookupGate()
        try Self.holdJoin(of: room, on: join)
        clientProxy.roomForIdentifierClosure = { _ in .joined(room) }
        userSessionFlowCoordinator.handleAppRoute(.call(roomID: "1", isVoiceCall: true), animated: true)
        let screen = try await waitForCallScreen(roomID: "1")
        tabCoordinator?.setOverlayPresentationMode(.minimized)
        try openSheetsAboveTheTabs()
        return (screen, join)
    }
    
    /// A sheet over the tab view, and one in the Chats split and in the Settings stack.
    private func openSheetsAboveTheTabs() throws {
        try #require(tabCoordinator).setSheetCoordinator(BlankFormCoordinator())
        try #require(chatsSplitCoordinator).setSheetCoordinator(BlankFormCoordinator())
        try #require(settingsStack).setSheetCoordinator(BlankFormCoordinator())
    }
    
    private func expectNoSheetAboveTheTabs() throws {
        #expect(tabCoordinator?.sheetCoordinator == nil, "the tab view's sheet")
        #expect(chatsSplitCoordinator?.sheetCoordinator == nil, "the Chats split's sheet")
        #expect(settingsStack?.sheetCoordinator == nil, "the Settings stack's sheet")
    }
}

/// A screen its person can't swipe away, like the recovery key's.
private final class SwipeRefusingScreen: HoldsItsModalAboveACall { }

// MARK: - Sign-in cover (AGENT-PLATFORM, 1.0.3)

extension UserSessionFlowCoordinatorTests {
    /// Operator, 2026-11-23: Chats showed for a moment between the sign-in and onboarding's cover. The sign-in's
    /// logo stays over the tabs while onboarding's cover is on its way.
    @Test
    mutating func theSignInLogoStaysWhileOnboardingCoversTheTabs() async throws {
        let gate = LookupGate()
        startUnverified(gate: gate, signInCover: PlaceholderScreenCoordinator(hideBrandChrome: false))
        #expect(tabCoordinator?.fullScreenCoverCoordinator is NavigationStackCoordinator, "onboarding is presenting")
        #expect(rootCoordinator.coverCoordinator is PlaceholderScreenCoordinator, "the tabs stay hidden until it is on screen")
        
        // Onboarding ends before its cover ever appeared (no window here): the logo goes with it.
        gate.open()
        try await Task.sleep(for: .milliseconds(50)) // the consent read's task
        try await skipIdentityConfirmation()
        try await waitFor { tabCoordinator?.fullScreenCoverCoordinator == nil }
        try await waitFor { rootCoordinator.coverCoordinator == nil }
    }
    
    /// review (1.0.3 sign-up flashes): a cover that never appears (one doesn't show over a sheet a route opened
    /// meanwhile) left the logo over the app until relaunch. It goes after the timeout.
    @Test
    mutating func theSignInLogoGoesWhenOnboardingsCoverNeverAppears() async throws {
        startUnverified(gate: LookupGate(), signInCover: PlaceholderScreenCoordinator(hideBrandChrome: false), signInCoverTimeout: 0.2)
        #expect(rootCoordinator.coverCoordinator is PlaceholderScreenCoordinator)
        
        try await waitFor { rootCoordinator.coverCoordinator == nil }
        #expect(tabCoordinator?.fullScreenCoverCoordinator is NavigationStackCoordinator, "onboarding itself stays")
    }
    
    /// The timeout takes only the logo it was set for, not a later one.
    @Test
    mutating func theSignInLogosTimeoutLeavesALaterCover() async throws {
        startUnverified(gate: LookupGate(), signInCover: PlaceholderScreenCoordinator(hideBrandChrome: false), signInCoverTimeout: 0.2)
        let laterCover = PlaceholderScreenCoordinator(hideBrandChrome: false)
        rootCoordinator.setCoverCoordinator(laterCover)
        
        try await Task.sleep(for: .milliseconds(400))
        #expect(rootCoordinator.coverCoordinator === laterCover)
    }
    
    /// review: a session that ends (sign-out, soft logout, clear cache) takes its logo with it.
    @Test
    mutating func stoppingTheSessionTakesTheSignInLogoAway() {
        startUnverified(gate: LookupGate(), signInCover: PlaceholderScreenCoordinator(hideBrandChrome: false))
        #expect(rootCoordinator.coverCoordinator != nil)
        
        userSessionFlowCoordinator.stop()
        #expect(rootCoordinator.coverCoordinator == nil)
    }
    
    /// With nothing for onboarding to show yet, the tabs are what the person gets: the logo goes at once.
    @Test
    mutating func theSignInLogoGoesWhenOnboardingHasNothingToShow() {
        let gate = LookupGate()
        startWithAIConsentRead(needsDecision: false, gate: gate, signInCover: PlaceholderScreenCoordinator(hideBrandChrome: false))
        #expect(tabCoordinator?.fullScreenCoverCoordinator == nil)
        #expect(rootCoordinator.coverCoordinator == nil)
        gate.open()
    }
}

/// AGENT-PLATFORM (1.0.3, review of the sign-up flashes): the logo the OAuth sign-in puts up while the callback
/// is exchanged goes again whenever the sign-in doesn't go through.
@MainActor
struct AuthenticationFlowSignInCoverTests {
    @Test
    func aSignInThatDoesNotGoThroughTakesTheLogoAway() {
        let appSettings = AppSettings.volatile()
        let service = AuthenticationService(userSessionManager: UserSessionManagerMock(.init()),
                                            encryptionKeyProvider: EncryptionKeyProvider(),
                                            clientFactory: ClientFactoryMock(.init()),
                                            appSettings: appSettings,
                                            appHooks: AppHooks(),
                                            targetContext: .mock)
        let flow = AuthenticationFlowCoordinator(authenticationService: service,
                                                 isAddingAccount: false,
                                                 navigationStackCoordinator: NavigationStackCoordinator(),
                                                 bugReportService: BugReportServiceMock(.init()),
                                                 appMediator: AppMediatorMock(.init()),
                                                 appSettings: appSettings,
                                                 appHooks: AppHooks(),
                                                 userIndicatorController: UserIndicatorControllerMock())
        // The root that owns the cover hears it through the flow's actions (upstream 26.11's multi-account rework).
        var covers: [Bool] = []
        let cancellable = flow.actionsPublisher.sink { action in
            if case .setSignInCover(let isShown) = action { covers.append(isShown) }
        }
        defer { cancellable.cancel() }
        flow.start()
        
        flow.finishOAuthAuthentication(with: .failure(.oAuthError(.unknown)))
        #expect(covers == [false], "a failed exchange")
        
        flow.finishOAuthAuthentication(with: .success(UserSessionMock(.init())))
        #expect(covers == [false], "a sign-in keeps it for the session")
        
        flow.finishOAuthAuthentication(with: .success(UserSessionMock(.init())))
        #expect(covers == [false, false], "a sign-in the flow no longer takes")
    }
}

/// AGENT-PLATFORM (1.0.3, review): a cancel on the web page comes back as an OAuth error response; it gets no logo
/// (which only flashed before the start screen came back), a callback that can sign in does.
@MainActor
struct OAuthCallbackErrorResponseTests {
    @Test
    func aCancelOrErrorIsAnErrorResponse() throws {
        let cancelled = try #require(URL(string: "io.element:/callback?error=access_denied&state=abc"))
        let inFragment = try #require(URL(string: "io.element:/callback#error=server_error&state=abc"))
        #expect(OAuthAuthenticationPresenter.isErrorResponse(cancelled))
        #expect(OAuthAuthenticationPresenter.isErrorResponse(inFragment))
    }
    
    @Test
    func aCodeIsNotAnErrorResponse() throws {
        let code = try #require(URL(string: "io.element:/callback?code=xyz&state=abc"))
        let codeInFragment = try #require(URL(string: "io.element:/callback#code=xyz&state=abc"))
        #expect(!OAuthAuthenticationPresenter.isErrorResponse(code))
        #expect(!OAuthAuthenticationPresenter.isErrorResponse(codeInFragment))
    }
}

// MARK: - Signing out (AGENT-PLATFORM, 1.0.3)

extension UserSessionFlowCoordinatorTests {
    /// AGENT-PLATFORM (1.0.3): a deleted or signed out account kept polling
    /// presence with its dead token on every foreground (the operator's log,
    /// 2026-11-23). The session flow's stop, which every sign-out path runs,
    /// pauses the poll; 1.0.4: the manager's logout then ends it for good
    /// (`UserSessionManagerTests.logoutStopsThePresencePoll`), since a switch
    /// to another account stops the flow too and its session lives on.
    @Test("A stopped session flow polls no presence, not on a foreground nor for a screen still calling in")
    mutating func signOutStopsThePresencePoll() async throws {
        let notificationCenter = NotificationCenter()
        let asked = Asked()
        let presenceClient = ClientProxyMock(.init(userID: "hi@bob"))
        presenceClient.userPresenceForClosure = { userID in
            asked.count.withLock { $0 += 1 }
            return .success(UserPresence(userID: userID, state: .online, lastActiveAgo: 5, currentlyActive: true, receivedAt: Date()))
        }
        let service = PresenceObserverService(clientProxy: presenceClient,
                                              notificationCenter: notificationCenter,
                                              initialApplicationState: .active,
                                              tickInterval: 0.05,
                                              focusedInterval: 0.1,
                                              listInterval: 0.1)
        userSession.presenceObserverService = service
        startCoordinator(callKitService: callKitService)
        service.observe("@alice:spiral.md", by: ObjectIdentifier(userSession))
        for _ in 0..<300 where asked.count.withLock({ $0 }) == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(asked.count.withLock { $0 } > 0)
        
        userSessionFlowCoordinator.stop()
        try await Task.sleep(for: .milliseconds(100))
        let before = asked.count.withLock { $0 }
        notificationCenter.post(name: UIApplication.willResignActiveNotification, object: nil)
        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        service.observe("@alice:spiral.md", by: ObjectIdentifier(userSession))
        try await Task.sleep(for: .milliseconds(400))
        
        #expect(asked.count.withLock { $0 } == before, "the ended session kept polling presence")
    }
    
    fileprivate final class Asked: Sendable {
        let count = Mutex(0)
    }
}
