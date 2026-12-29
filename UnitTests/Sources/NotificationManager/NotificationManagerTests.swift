//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import MatrixRustSDKMocks
import NotificationCenter
@testable import Spiral
import Testing

@MainActor
final class NotificationManagerTests {
    var notificationManager: NotificationManager!
    private var notificationCenter: UserNotificationCenterMock!
    private let appSettings: AppSettings
    private var authorizationStatusWasGranted = false
    private var shouldDisplayInAppNotificationReturnValue = false
    private var handleInlineReplyDelegateCalled = false
    private var notificationTappedDelegateCalled = false
    private var registerForRemoteNotificationsDelegateCalled: (() -> Void)?
    private var unregisterForRemoteNotificationsDelegateCalled = false
    
    init() {
        appSettings = AppSettings.volatile()
        notificationCenter = UserNotificationCenterMock()
        notificationCenter.requestAuthorizationOptionsReturnValue = true
        notificationCenter.authorizationStatusReturnValue = .authorized
        notificationCenter.deliveredNotificationsReturnValue = []
        notificationCenter.notificationSettingsClosure = { await UNUserNotificationCenter.current().notificationSettings() }
        
        notificationManager = NotificationManager(notificationCenter: notificationCenter, appSettings: appSettings)
        notificationManager.start()
    }
    
    isolated deinit {
        notificationCenter = nil
        notificationManager = nil
    }
    
    // MARK: - Device token
    
    @Test
    func registeringHandsTheTokenToEveryAccount() async {
        let alice = makeService("@alice:example.com")
        let bob = makeService("@bob:example.com")
        notificationManager.add(alice.service)
        notificationManager.add(bob.service)
        let deviceToken = Data("1234".utf8)
        
        await notificationManager.register(with: deviceToken)
        
        #expect(alice.service.registerDeviceTokenReceivedDeviceToken == deviceToken)
        #expect(bob.service.registerDeviceTokenReceivedDeviceToken == deviceToken)
    }
    
    @Test
    func anAccountAddedAfterwardsGetsTheSavedToken() async {
        let deviceToken = Data("1234".utf8)
        await notificationManager.register(with: deviceToken)
        let alice = makeService("@alice:example.com")
        
        await waitForConfirmation("The saved token should be registered", timeout: .seconds(10)) { confirm in
            alice.service.registerDeviceTokenClosure = { _ in confirm() }
            notificationManager.add(alice.service)
        }
        
        #expect(alice.service.registerDeviceTokenReceivedDeviceToken == deviceToken)
    }
    
    @Test
    func aReplacedServiceRegistersAgainAndTheOldOneIsIgnored() async {
        let oldBadgeCountSubject = CurrentValueSubject<Int, Never>(3)
        let oldAlice = makeService("@alice:example.com")
        oldAlice.service.badgeCountPublisher = oldBadgeCountSubject.asCurrentValuePublisher()
        notificationManager.add(oldAlice.service)
        await notificationManager.register(with: Data("1234".utf8))
        let newAlice = makeService("@alice:example.com", badgeCount: 1)
        
        await waitForConfirmation("The new service should register", timeout: .seconds(10)) { confirm in
            newAlice.service.registerDeviceTokenClosure = { _ in confirm() }
            notificationManager.add(newAlice.service)
        }
        oldBadgeCountSubject.send(5)
        
        #expect(oldAlice.service.registerDeviceTokenCallsCount == 1)
        #expect(appSettings.lastKnownBadgeCount == 1)
    }
    
    @Test
    func theTokenIsForgottenOnceTheLastAccountIsRemoved() async throws {
        notificationManager.add(makeService("@alice:example.com").service)
        await notificationManager.register(with: Data("1234".utf8))
        notificationManager.remove(userID: "@alice:example.com")
        let bob = makeService("@bob:example.com")
        
        // The app unregisters from APNs when signing out of the last account, so the old token is dead.
        notificationManager.add(bob.service)
        try await Task.sleep(for: .milliseconds(500))
        
        #expect(!bob.service.registerDeviceTokenCalled)
    }
    
    // MARK: - Permission
    
    @Test
    func addingAnAccountRegistersWhenPermissionWasGiven() async {
        notificationManager.delegate = self
        
        await waitForConfirmation("registerForRemoteNotifications should be called", timeout: .seconds(10)) { confirm in
            registerForRemoteNotificationsDelegateCalled = { confirm() }
            notificationManager.add(makeService("@alice:example.com").service)
        }
        
        #expect(authorizationStatusWasGranted)
    }
    
    @Test
    func addingAnAccountRegistersEvenWhenItIsOff() async {
        notificationManager.delegate = self
        
        // So that accounts turned off delete any pusher left on their homeserver.
        await waitForConfirmation("registerForRemoteNotifications should be called", timeout: .seconds(10)) { confirm in
            registerForRemoteNotificationsDelegateCalled = { confirm() }
            notificationManager.add(makeService("@alice:example.com", isEnabled: false).service)
        }
        
        #expect(authorizationStatusWasGranted)
    }
    
    @Test
    func addingAnAccountNeverAsksForPermission() async throws {
        notificationCenter.authorizationStatusReturnValue = .notDetermined
        notificationManager.delegate = self
        
        notificationManager.add(makeService("@alice:example.com").service)
        try await Task.sleep(for: .seconds(1))
        
        #expect(!notificationCenter.requestAuthorizationOptionsCalled)
        #expect(!authorizationStatusWasGranted)
    }
    
    /// AGENT-PLATFORM (1.0.5): allowed in the system's settings, which tells the app nothing.
    @Test
    func comingBackWithThePermissionGivenRegistersWithoutAToken() async throws {
        let didBecomeActive = PassthroughSubject<Void, Never>()
        notificationCenter.authorizationStatusReturnValue = .denied
        notificationManager = NotificationManager(notificationCenter: notificationCenter,
                                                  appSettings: appSettings,
                                                  didBecomeActive: didBecomeActive.eraseToAnyPublisher())
        notificationManager.delegate = self
        notificationManager.add(makeService("@alice:example.com").service)
        try await Task.sleep(for: .seconds(1)) // The account's own look at the permission, denied still.
        #expect(!authorizationStatusWasGranted, "precondition: denied, nothing registered")
        
        await waitForConfirmation("registerForRemoteNotifications should be called", timeout: .seconds(10)) { confirm in
            registerForRemoteNotificationsDelegateCalled = { confirm() }
            notificationCenter.authorizationStatusReturnValue = .authorized
            didBecomeActive.send()
        }
    }
    
    /// AGENT-PLATFORM (1.0.5)
    @Test
    func comingBackWithATokenOrStillDeniedDoesNotRegister() async throws {
        let didBecomeActive = PassthroughSubject<Void, Never>()
        notificationCenter.authorizationStatusReturnValue = .denied
        notificationManager = NotificationManager(notificationCenter: notificationCenter,
                                                  appSettings: appSettings,
                                                  didBecomeActive: didBecomeActive.eraseToAnyPublisher())
        notificationManager.delegate = self
        notificationManager.add(makeService("@alice:example.com").service)
        
        didBecomeActive.send()
        try await Task.sleep(for: .seconds(1))
        #expect(!authorizationStatusWasGranted, "Still denied.")
        
        await notificationManager.register(with: Data("1234".utf8))
        notificationCenter.authorizationStatusReturnValue = .authorized
        didBecomeActive.send()
        try await Task.sleep(for: .seconds(1))
        #expect(!authorizationStatusWasGranted, "The token is here already.")
    }
    
    /// AGENT-PLATFORM (1.0.5)
    @Test
    func comingBackWithNobodySignedInDoesNotRegister() async throws {
        let didBecomeActive = PassthroughSubject<Void, Never>()
        notificationCenter.authorizationStatusReturnValue = .authorized
        notificationManager = NotificationManager(notificationCenter: notificationCenter,
                                                  appSettings: appSettings,
                                                  didBecomeActive: didBecomeActive.eraseToAnyPublisher())
        notificationManager.delegate = self
        
        didBecomeActive.send()
        try await Task.sleep(for: .milliseconds(500))
        #expect(!authorizationStatusWasGranted)
    }
    
    @Test
    func anAccountAskingForPermissionRequestsAuthorization() async {
        let alice = makeService("@alice:example.com")
        notificationManager.add(alice.service)
        
        await waitForConfirmation("requestAuthorization should be called", timeout: .seconds(10)) { confirm in
            notificationCenter.requestAuthorizationOptionsClosure = { _ in
                confirm()
                return true
            }
            alice.actions.send(.requestAuthorization)
        }
        
        #expect(notificationCenter.requestAuthorizationOptionsReceivedOptions == [.alert, .sound, .badge])
    }
    
    @Test
    func grantingPermissionRegistersForRemoteNotifications() async {
        notificationCenter.authorizationStatusReturnValue = .notDetermined
        notificationManager.delegate = self
        let alice = makeService("@alice:example.com")
        notificationManager.add(alice.service)
        
        await waitForConfirmation("registerForRemoteNotifications should be called", timeout: .seconds(10)) { confirm in
            registerForRemoteNotificationsDelegateCalled = { confirm() }
            alice.actions.send(.requestAuthorization)
        }
        
        #expect(notificationCenter.requestAuthorizationOptionsReceivedOptions == [.alert, .sound, .badge])
    }
    
    @Test
    func askingForPermissionWithEveryAccountOffDoesNothing() async throws {
        let alice = makeService("@alice:example.com", isEnabled: false)
        notificationManager.add(alice.service)
        
        alice.actions.send(.requestAuthorization)
        try await Task.sleep(for: .seconds(1))
        
        #expect(!notificationCenter.requestAuthorizationOptionsCalled)
    }
    
    // MARK: - Badge
    
    @Test
    func appBadgeSumsEveryAccount() {
        notificationManager.add(makeService("@alice:example.com", badgeCount: 3).service)
        notificationManager.add(makeService("@bob:example.com", badgeCount: 2).service)
        
        #expect(appSettings.lastKnownBadgeCount == 5)
    }
    
    @Test
    func appBadgeFollowsAnAccountsCount() {
        let badgeCountSubject = CurrentValueSubject<Int, Never>(3)
        let alice = makeService("@alice:example.com")
        alice.service.badgeCountPublisher = badgeCountSubject.asCurrentValuePublisher()
        notificationManager.add(alice.service)
        
        badgeCountSubject.send(7)
        
        #expect(appSettings.lastKnownBadgeCount == 7)
    }
    
    @Test
    func appBadgeDropsARemovedAccount() {
        notificationManager.add(makeService("@alice:example.com", badgeCount: 3).service)
        notificationManager.add(makeService("@bob:example.com", badgeCount: 2).service)
        
        notificationManager.remove(userID: "@bob:example.com")
        
        #expect(appSettings.lastKnownBadgeCount == 3)
    }
    
    @Test
    func appBadgeIsLeftAloneWithoutAnAccount() {
        appSettings.lastKnownBadgeCount = 4
        
        notificationManager.remove(userID: "@alice:example.com")
        
        #expect(appSettings.lastKnownBadgeCount == 4)
        #expect(!notificationCenter.setBadgeCountCalled)
    }
    
    @Test
    func updatingTheAppBadge() async {
        await waitForConfirmation("The app badge should be set", timeout: .seconds(10)) { confirm in
            notificationCenter.setBadgeCountClosure = { _ in confirm() }
            notificationManager.add(makeService("@alice:example.com", badgeCount: 7).service)
        }
        
        #expect(notificationCenter.setBadgeCountReceivedNewBadgeCount == 7)
    }
    
    @Test
    func resettingStopsReceivingNotifications() async {
        notificationManager.delegate = self
        appSettings.lastKnownBadgeCount = 4
        
        await waitForConfirmation("The app badge should be reset", timeout: .seconds(10)) { confirm in
            notificationCenter.setBadgeCountClosure = { _ in confirm() }
            notificationManager.reset()
        }
        
        #expect(notificationCenter.setBadgeCountReceivedNewBadgeCount == 0)
        #expect(appSettings.lastKnownBadgeCount == 0)
        #expect(unregisterForRemoteNotificationsDelegateCalled)
    }
    
    // MARK: - Delivered notifications
    
    @Test
    func removingNotificationsOnlyTouchesThatAccount() async throws {
        notificationCenter.deliveredNotificationsReturnValue = try [notification("alice room", roomID: "!room:example.com", receiverID: "@alice:example.com"),
                                                                    notification("bob room", roomID: "!room:example.com", receiverID: "@bob:example.com"),
                                                                    notification("alice other", roomID: "!other:example.com", receiverID: "@alice:example.com"),
                                                                    notification("legacy room", roomID: "!room:example.com", receiverID: nil)]
        let alice = makeService("@alice:example.com")
        notificationManager.add(alice.service)
        
        await waitForConfirmation("Notifications should be removed", timeout: .seconds(10)) { confirm in
            notificationCenter.removeDeliveredNotificationsWithIdentifiersClosure = { _ in confirm() }
            alice.actions.send(.removeDeliveredNotifications { $0.request.content.roomID == "!room:example.com" })
        }
        
        // Notifications without a receiver weren't processed by the extension, so any account may clear them.
        #expect(notificationCenter.removeDeliveredNotificationsWithIdentifiersReceivedIdentifiers == ["alice room", "legacy room"])
    }
    
    // MARK: - System
    
    @Test
    func whenShowLocalNotification_notificationRequestGetsAdded() async throws {
        await notificationManager.showLocalNotification(with: "Title", subtitle: "Subtitle")
        let request = try #require(notificationCenter.addReceivedRequest)
        #expect(request.content.title == "Title")
        #expect(request.content.subtitle == "Subtitle")
    }
    
    @Test
    func whenStart_notificationCategoriesAreSet() {
        // AGENT-PLATFORM: assert by identifier set, not by full struct
        // equality — the OS routes notification taps by
        // `categoryIdentifier`, not by the full struct.
        let identifiers = notificationCenter.setNotificationCategoriesReceivedCategories?
            .map(\.identifier)
            .sorted() ?? []
        #expect(identifiers == [
            NotificationConstants.Category.approval,
            // Operator question 88: a block request is tap-only.
            NotificationConstants.Category.blockRequest,
            // Defect 8 a, d (AD48, AD49): what a lock-screen decision left behind — tap-only, no Retry.
            NotificationConstants.Category.approvalNotice,
            NotificationConstants.Category.invite,
            NotificationConstants.Category.message
        ].sorted())
        let blockRequest = notificationCenter.setNotificationCategoriesReceivedCategories?
            .first { $0.identifier == NotificationConstants.Category.blockRequest }
        #expect(blockRequest?.actions.isEmpty == true, "no Approve or Reject on the lock screen")
        let approvalNotice = notificationCenter.setNotificationCategoriesReceivedCategories?
            .first { $0.identifier == NotificationConstants.Category.approvalNotice }
        #expect(approvalNotice?.actions.isEmpty == true, "a notice about a decision offers no Approve, Reject or Retry")
    }
    
    @Test
    func whenStart_delegateIsSet() throws {
        let delegate = try #require(notificationCenter.delegate)
        #expect(delegate.isEqual(notificationManager))
    }
    
    @Test
    func whenWillPresentNotificationsDelegateNotSet_CorrectPresentationOptionsReturned() async throws {
        let archiver = MockCoder(requiringSecureCoding: false)
        let notification = try #require(UNNotification(coder: archiver))
        let options = await notificationManager.userNotificationCenter(UNUserNotificationCenter.current(), willPresent: notification)
        #expect(options == [.badge, .sound, .list, .banner])
    }
    
    @Test
    func whenWillPresentNotificationsDelegateSetAndNotificationsShoudNotBeDisplayed_CorrectPresentationOptionsReturned() async throws {
        shouldDisplayInAppNotificationReturnValue = false
        notificationManager.delegate = self
        
        let notification = try UNNotification.with(userInfo: [AnyHashable: Any]())
        let options = await notificationManager.userNotificationCenter(UNUserNotificationCenter.current(), willPresent: notification)
        #expect(options == [])
    }
    
    @Test
    func whenWillPresentNotificationsDelegateSetAndNotificationsShoudBeDisplayed_CorrectPresentationOptionsReturned() async throws {
        shouldDisplayInAppNotificationReturnValue = true
        notificationManager.delegate = self
        
        let notification = try UNNotification.with(userInfo: [AnyHashable: Any]())
        let options = await notificationManager.userNotificationCenter(UNUserNotificationCenter.current(), willPresent: notification)
        #expect(options == [.badge, .sound, .list, .banner])
    }
    
    @Test
    func whenNotificationCenterReceivedResponseInLineReply_delegateIsCalled() async throws {
        handleInlineReplyDelegateCalled = false
        notificationManager.delegate = self
        let response = try UNTextInputNotificationResponse.with(userInfo: [AnyHashable: Any](), actionIdentifier: NotificationConstants.Action.inlineReply)
        await notificationManager.userNotificationCenter(UNUserNotificationCenter.current(), didReceive: response)
        #expect(handleInlineReplyDelegateCalled)
    }
    
    @Test
    func whenNotificationCenterReceivedResponseWithActionIdentifier_delegateIsCalled() async throws {
        notificationTappedDelegateCalled = false
        notificationManager.delegate = self
        let response = try UNTextInputNotificationResponse.with(userInfo: [AnyHashable: Any](), actionIdentifier: UNNotificationDefaultActionIdentifier)
        await notificationManager.userNotificationCenter(UNUserNotificationCenter.current(), didReceive: response)
        #expect(notificationTappedDelegateCalled)
    }
    
    // MARK: - Helpers
    
    private func makeService(_ userID: String, isEnabled: Bool = true, badgeCount: Int = 0) -> (service: NotificationServiceMock, actions: PassthroughSubject<NotificationServiceAction, Never>) {
        let actions = PassthroughSubject<NotificationServiceAction, Never>()
        let service = NotificationServiceMock(.init(userID: userID, isEnabled: isEnabled, badgeCount: badgeCount))
        service.actionsPublisher = actions.eraseToAnyPublisher()
        return (service, actions)
    }
    
    private func notification(_ identifier: String, roomID: String, receiverID: String?) throws -> UNNotification {
        var userInfo: [AnyHashable: Any] = [NotificationConstants.UserInfoKey.roomIdentifier: roomID]
        userInfo[NotificationConstants.UserInfoKey.receiverIdentifier] = receiverID
        return try UNNotification.with(userInfo: userInfo, identifier: identifier)
    }
}

extension NotificationManagerTests: @MainActor NotificationManagerDelegate {
    func registerForRemoteNotifications() {
        authorizationStatusWasGranted = true
        registerForRemoteNotificationsDelegateCalled?()
    }
    
    func unregisterForRemoteNotifications() {
        unregisterForRemoteNotificationsDelegateCalled = true
    }
    
    func shouldDisplayInAppNotification(content: UNNotificationContent) -> Bool {
        shouldDisplayInAppNotificationReturnValue
    }
    
    func notificationTapped(content: UNNotificationContent) async {
        notificationTappedDelegateCalled = true
    }
    
    func handleInlineReply(_ service: Spiral.NotificationManagerProtocol, content: UNNotificationContent, replyText: String) async {
        handleInlineReplyDelegateCalled = true
    }

    // AGENT-PLATFORM: protocol conformance stub for the new
    // approval-action delegate method. Not exercised by existing
    // tests; covered separately in ApprovalActionRunnerTests.
    func handleApprovalAction(_ service: NotificationManagerProtocol,
                              content: UNNotificationContent,
                              decision: ApprovalDecision) async { }
}
