//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM (1.0.4, multi-account iOS-5, DECISIONS 2026-11-30 «The account switcher moves to the Settings tab»,
// and the operator's addition of the same day): a long press on the Settings tab opens the accounts sheet, whose picks
// go up the same way as Settings' list (a live call refuses them with its toast), and the tab counts the other
// accounts' unread messages, as each one's Chats tab counts them. Multi-account is the only path (Q9).

import Combine
@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct SettingsTabAccountsTests {
    private static let alice = "@alice:spiral.md"
    private static let bob = "@bob:spiral.md"
    private static let endCallToast = "End the call to switch accounts."

    private let navigationRootCoordinator = NavigationRootCoordinator()
    private let userSessionManager: UserSessionManagerMock
    private let userSessionManagerCallbacks = PassthroughSubject<UserSessionManagerCallback, Never>()
    private let callKitService = CallKitServiceMock(.init())
    private let userIndicatorController = UserIndicatorControllerMock()
    private let aliceSettings = UserSettings.mock(userID: Self.alice)
    private let bobSettings = UserSettings.mock(userID: Self.bob)
    /// Each account's unread count, as its Chats tab shows it.
    private let aliceBadge = CurrentValueSubject<Int, Never>(4)
    private let bobBadge = CurrentValueSubject<Int, Never>(3)
    private let sessions: CurrentValueSubject<[UserSessionProtocol], Never>
    private let rootFlowCoordinator: RootFlowCoordinator

    init() {
        let aliceNotifications = NotificationServiceMock(.init(userID: Self.alice))
        aliceNotifications.badgeCountPublisher = aliceBadge.asCurrentValuePublisher()
        let bobNotifications = NotificationServiceMock(.init(userID: Self.bob))
        bobNotifications.badgeCountPublisher = bobBadge.asCurrentValuePublisher()
        let alice = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: Self.alice)),
                                          userSettings: aliceSettings,
                                          notificationService: aliceNotifications))
        let bob = UserSessionMock(.init(clientProxy: ClientProxyMock(.init(userID: Self.bob)),
                                        userSettings: bobSettings,
                                        notificationService: bobNotifications))
        let byID = [Self.alice: alice, Self.bob: bob]
        sessions = CurrentValueSubject([alice, bob])

        // Alice is shown, Bob is signed in and live behind her.
        let userSessionManager = UserSessionManagerMock(.init(sessions: [alice, bob],
                                                              callbacksPublisher: userSessionManagerCallbacks.eraseToAnyPublisher()))
        userSessionManager.sessionsPublisher = sessions.asCurrentValuePublisher()
        userSessionManager.userIDs = [Self.alice, Self.bob]
        userSessionManager.sessionForClosure = { byID[$0] }
        userSessionManager.selectAccountUserIDAnimatedClosure = { [userSessionManagerCallbacks] userID, _ in
            guard let selected = byID[userID] else { return }
            userSessionManager.activeSession = selected
            userSessionManagerCallbacks.send(.didSelectAccount(userID: userID, animated: false))
        }
        self.userSessionManager = userSessionManager

        let appMediator = AppMediatorMock(.init())
        (appMediator.windowManager as? WindowManagerMock)?.mainWindow = UIWindow()

        rootFlowCoordinator = RootFlowCoordinator(navigationRootCoordinator: navigationRootCoordinator,
                                                  userSessionManager: userSessionManager,
                                                  callKitService: callKitService,
                                                  appLockService: AppLockServiceMock(),
                                                  bugReportService: BugReportServiceMock(.init()),
                                                  appMediator: appMediator,
                                                  appSettings: .volatile(),
                                                  appHooks: AppHooks(),
                                                  analyticsService: AnalyticsServiceMock(.init()),
                                                  userIndicatorController: userIndicatorController,
                                                  targetContext: .mock)
    }

    // MARK: - The long press

    @Test("A long press on the Settings tab opens the accounts sheet, the shown account marked")
    func longPressOpensTheSheet() throws {
        showAlice()
        let longPress = try #require(tabs.tabLongPress)
        #expect(longPress.tag == .settings)

        tabs.tabLongPressBegan()

        let sheet = try #require(tabs.sheetCoordinator as? AccountSwitcherScreenCoordinator)
        #expect(sheet.context.viewState.accounts.map(\.userID) == [Self.alice, Self.bob])
        #expect(sheet.context.viewState.shownProfile.id == Self.alice)
    }

    // AGENT-PLATFORM (1.0.5, Q9 group 5)
    @Test("The long press is the gesture Chats' banner teaches, so using it dismisses the banner")
    func longPressDismissesTheGestureBanner() {
        aliceSettings.app.hasSeenMultiAccountGestureBanner = false
        showAlice()

        tabs.tabLongPressBegan()

        #expect(tabs.sheetCoordinator is AccountSwitcherScreenCoordinator)
        #expect(aliceSettings.app.hasSeenMultiAccountGestureBanner)
    }

    @Test("A long press refused because another sheet is up leaves the gesture banner")
    func refusedLongPressKeepsTheGestureBanner() {
        aliceSettings.app.hasSeenMultiAccountGestureBanner = false
        showAlice()
        let otherSheet = StandInSheetCoordinator()
        tabs.setSheetCoordinator(otherSheet, animated: false)

        tabs.tabLongPressBegan()

        #expect(tabs.sheetCoordinator === otherSheet, "the accounts sheet didn't open")
        #expect(!aliceSettings.app.hasSeenMultiAccountGestureBanner)
    }

    // AGENT-PLATFORM (1.0.4, multi-account iOS-6)
    @Test("With one account the long press opens the sheet with that account, and the badge stays hidden")
    func oneAccount() throws {
        sessions.send([sessions.value[0]]) // Alice alone.
        userSessionManager.userIDs = [Self.alice]
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
        
        #expect(tabs.tabLongPress?.tag == .settings)
        #expect(tabs.tabDetails(for: .settings)?.badgeCount == 0)
        
        tabs.tabLongPressBegan()
        let sheet = try #require(tabs.sheetCoordinator as? AccountSwitcherScreenCoordinator)
        #expect(sheet.context.viewState.accounts.map(\.userID) == [Self.alice])
    }
    
    // MARK: - The sheet's picks

    @Test("Picking another account in the sheet closes it and switches to that account")
    func pickingAnotherAccountSwitches() throws {
        showAlice()
        tabs.tabLongPressBegan()
        let sheet = try #require(tabs.sheetCoordinator as? AccountSwitcherScreenCoordinator)
        let aliceTabs = tabs

        sheet.context.send(viewAction: .select(userID: Self.bob))

        #expect(aliceTabs.sheetCoordinator == nil)
        #expect(userSessionManager.selectAccountUserIDAnimatedReceivedInvocations.map(\.userID) == [Self.bob])
        #expect(rootFlowCoordinator.shownUserID == Self.bob)
    }

    @Test("Picking the shown account in the sheet closes it and switches nothing")
    func pickingTheShownAccountDoesNotSwitch() throws {
        showAlice()
        tabs.tabLongPressBegan()
        let sheet = try #require(tabs.sheetCoordinator as? AccountSwitcherScreenCoordinator)

        sheet.context.send(viewAction: .select(userID: Self.alice))

        #expect(tabs.sheetCoordinator == nil)
        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled)
        #expect(rootFlowCoordinator.shownUserID == Self.alice)
    }

    @Test("Add account in the sheet starts the add flow")
    func addAccountStartsTheFlow() throws {
        showAlice()
        tabs.tabLongPressBegan()
        let sheet = try #require(tabs.sheetCoordinator as? AccountSwitcherScreenCoordinator)

        sheet.context.send(viewAction: .addAccount)

        let stack = navigationRootCoordinator.rootCoordinator as? NavigationStackCoordinator
        #expect(stack?.rootCoordinator is AuthenticationStartScreenCoordinator)
    }

    @Test("During a call, a pick in the sheet is refused and says to end the call first")
    func pickDuringACallIsRefused() throws {
        showAlice()
        callKitService.hasCallInProgress = true
        let shownRoot = navigationRootCoordinator.rootCoordinator
        tabs.tabLongPressBegan()
        let sheet = try #require(tabs.sheetCoordinator as? AccountSwitcherScreenCoordinator)

        sheet.context.send(viewAction: .select(userID: Self.bob))

        #expect(!userSessionManager.selectAccountUserIDAnimatedCalled, "a switch would end the call")
        #expect(navigationRootCoordinator.rootCoordinator === shownRoot)
        #expect(tabs.sheetCoordinator == nil, "the sheet goes, so the toast isn't under it")
        #expect(toastTitles.filter { $0 == Self.endCallToast }.count == 1)
    }

    // MARK: - The badge

    @Test("The Settings tab counts the other accounts' unread messages, not the shown one's, and VoiceOver says so")
    func badgeCountsOtherAccounts() throws {
        showAlice()
        let settings = try #require(tabs.tabDetails(for: .settings))

        #expect(settings.badgeCount == 3)
        #expect(settings.badgeAccessibilityValue == "3 unread in other accounts")
        #expect(tabs.tabDetails(for: .chats)?.badgeAccessibilityValue == "4 waiting", "the Chats tab still says its own")
    }

    @Test("No badge while the other accounts have nothing unread")
    func noBadgeAtZero() throws {
        bobBadge.send(0)
        showAlice()

        let settings = try #require(tabs.tabDetails(for: .settings))
        #expect(settings.badgeCount == 0)
        #expect(settings.badgeAccessibilityValue == nil)
    }

    @Test("The badge follows the other accounts' counts")
    func badgeUpdatesLive() async throws {
        showAlice()
        let settings = try #require(tabs.tabDetails(for: .settings))

        let updated = deferFulfillment(settings.observe(\.badgeCount)) { $0 == 5 }
        bobBadge.send(5)
        sessions.send(sessions.value) // As the manager republishes on a badge change.
        try await updated.fulfill()
    }

    @Test("After a switch the badge counts the new set of other accounts")
    func badgeAfterASwitch() {
        showAlice()
        rootFlowCoordinator.handleUserSessionFlowAction(.switchAccount(userID: Self.bob))
        #expect(rootFlowCoordinator.shownUserID == Self.bob)

        #expect(tabs.tabDetails(for: .settings)?.badgeCount == 4, "Alice's, not Bob's own")
    }

    // MARK: - Helpers

    private func showAlice() {
        rootFlowCoordinator.handleAppRoute(.roomList, animated: false)
    }

    private var tabs: NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab> {
        guard let tabs = navigationRootCoordinator.rootCoordinator as? NavigationTabCoordinator<UserSessionFlowCoordinator.HomeTab> else {
            Issue.record("The session's tabs aren't shown")
            return NavigationTabCoordinator()
        }
        return tabs
    }

    private var toastTitles: [String] {
        userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
    }
}

/// A sheet that isn't the accounts sheet, already up when the long press comes.
private final class StandInSheetCoordinator: CoordinatorProtocol { }
