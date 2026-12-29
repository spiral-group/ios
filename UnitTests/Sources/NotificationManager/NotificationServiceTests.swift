//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import SwiftUI
import Synchronization
import Testing
import UserNotifications

@MainActor
final class NotificationServiceTests {
    private let clientProxy = ClientProxyMock(.init(userID: "@alice:example.com"))
    private let appSettings = AppSettings.volatile()
    private let userSettings: UserSettings
    private var actions: [NotificationServiceAction] = []
    private var cancellables = Set<AnyCancellable>()
    private let platform = AgentPlatformServiceMock()
    private let registry = PushRegistryLog()
    
    init() {
        userSettings = appSettings.userSettings(for: "@alice:example.com")
    }
    
    // MARK: - Pushers
    
    @Test
    func registeringSetsThePusher() async throws {
        let service = makeService()
        let deviceToken = Data("1234".utf8)
        
        await service.register(deviceToken: deviceToken)
        
        let defaultPayload = APNSPayload(aps: APSInfo(mutableContent: 1,
                                                      alert: APSAlert(locKey: "Notification", locArgs: [])),
                                         pusherNotificationClientIdentifier: nil)
        let expectedConfiguration = try PusherConfiguration(identifiers: .init(pushkey: deviceToken.base64EncodedString(), appId: appSettings.pusherAppID),
                                                            kind: .http(data: .init(url: appSettings.pushGatewayNotifyEndpoint.absoluteString,
                                                                                    format: .eventIdOnly,
                                                                                    defaultPayload: defaultPayload.toJsonString())),
                                                            appDisplayName: "\(InfoPlistReader.main.bundleDisplayName) (iOS)",
                                                            deviceDisplayName: UIDevice.current.name,
                                                            profileTag: nil,
                                                            lang: Bundle.app.preferredLocalizations.first ?? "en",
                                                            append: true) // AGENT-PLATFORM (1.0.4, multi-account Q9): always appends.
        #expect(clientProxy.setPusherWithReceivedInvocations == [expectedConfiguration])
    }
    
    @Test
    func registeringWhileTurnedOffDeletesThePusher() async throws {
        let service = makeService(isEnabled: false)
        let deviceToken = Data("1234".utf8)
        
        await service.register(deviceToken: deviceToken)
        
        #expect(!clientProxy.setPusherWithCalled)
        let identifiers = try #require(clientProxy.deletePusherWithReceivedIdentifiers)
        #expect(identifiers.pushkey == deviceToken.base64EncodedString())
        #expect(identifiers.appId == appSettings.pusherAppID)
    }
    
    // MARK: - Switch
    
    @Test
    func turningOffDeletesThePusher() async {
        let service = makeService()
        await service.register(deviceToken: Data("1234".utf8))
        
        await waitForConfirmation("The pusher should be deleted", timeout: .seconds(10)) { confirm in
            clientProxy.deletePusherWithClosure = { _ in confirm() }
            userSettings.account.enableNotifications = false
        }
        
        #expect(!service.isEnabled)
    }
    
    @Test
    func turningOnSetsThePusherAndAsksForPermission() async {
        let service = makeService(isEnabled: false)
        await service.register(deviceToken: Data("1234".utf8))
        
        await waitForConfirmation("The pusher should be set", timeout: .seconds(10)) { confirm in
            clientProxy.setPusherWithClosure = { _ in confirm() }
            userSettings.account.enableNotifications = true
        }
        
        #expect(service.isEnabled)
        #expect(isRequestAuthorization(actions.last))
    }
    
    @Test
    func turningOnBeforeRegisteringOnlyAsksForPermission() {
        let service = makeService(isEnabled: false)
        
        userSettings.account.enableNotifications = true
        
        #expect(service.isEnabled)
        #expect(!clientProxy.setPusherWithCalled)
        #expect(isRequestAuthorization(actions.last))
    }
    
    @Test
    func requestingAuthorizationAsksTheManager() {
        let service = makeService()
        
        service.requestAuthorization()
        
        #expect(isRequestAuthorization(actions.last))
    }
    
    // MARK: - Badge
    
    // AGENT-PLATFORM (§ 5.83): the badge counts the rooms needing attention in the room
    // list (`attentionCount`), not the SDK's `totalUnreadNotifications`; see SpiralBadgeCountTests.
    
    @Test
    func badgeCountStartsFromTheRoomList() {
        clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded(Self.unreadRooms(3))))
        
        let service = makeService()
        
        #expect(service.badgeCountPublisher.value == 3)
    }
    
    @Test
    func roomListChangesUpdateTheBadgeCount() async throws {
        let roomListSubject = CurrentValueSubject<[RoomSummary], Never>([])
        let roomSummaryProvider = RoomSummaryProviderMock(.init())
        roomSummaryProvider.roomListPublisher = roomListSubject.asCurrentValuePublisher()
        clientProxy.staticRoomSummaryProvider = roomSummaryProvider
        let service = makeService()
        
        let deferred = deferFulfillment(service.badgeCountPublisher) { $0 == 7 }
        roomListSubject.send(Self.unreadRooms(7))
        try await deferred.fulfill()
    }
    
    @Test
    func roomListChangesRepublishAnUnchangedBadgeCount() async throws {
        let roomListSubject = CurrentValueSubject<[RoomSummary], Never>(Self.unreadRooms(3))
        let roomSummaryProvider = RoomSummaryProviderMock(.init())
        roomSummaryProvider.roomListPublisher = roomListSubject.asCurrentValuePublisher()
        clientProxy.staticRoomSummaryProvider = roomSummaryProvider
        let service = makeService()
        
        // The extension bumps the app badge without the app knowing, so it needs resetting even when the count is the same.
        let deferred = deferFulfillment(service.badgeCountPublisher.dropFirst()) { $0 == 3 }
        roomListSubject.send(Self.unreadRooms(3))
        try await deferred.fulfill()
    }
    
    private static func unreadRooms(_ count: Int) -> [RoomSummary] {
        (0..<count).map { .mock(id: "!room\($0):example.com", name: "Room \($0)", unreadNotificationsCount: 1) }
    }
    
    // MARK: - Joined rooms
    
    @Test("Room list changes save the rooms the account has joined")
    func joinedRoomsUpdates() async throws {
        let roomListSubject = CurrentValueSubject<[RoomSummary], Never>([])
        let roomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([])))
        roomSummaryProvider.roomListPublisher = roomListSubject.asCurrentValuePublisher()
        clientProxy.staticRoomSummaryProvider = roomSummaryProvider
        let service = makeService()
        #expect(userSettings.account.nseJoinedRoomIDsSnapshot.isEmpty)
        
        let deferred = deferFulfillment(userSettings.account.nseJoinedRoomIDsSnapshotPublisher) { $0 == ["!joined:example.com"] }
        roomListSubject.send([.mock(id: "!joined:example.com", name: "Joined"),
                              .mock(id: "!invited:example.com", name: "Invited", isJoined: false)])
        try await deferred.fulfill()
        
        withExtendedLifetime(service) { }
    }
    
    @Test("An empty room list doesn't clear the saved rooms until the list has loaded")
    func emptyRoomListWhileLoading() async throws {
        userSettings.account.nseJoinedRoomIDsSnapshot = ["!joined:example.com"]
        clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loading))
        
        let deferred = deferFailure(userSettings.account.nseJoinedRoomIDsSnapshotPublisher, timeout: .milliseconds(300)) { $0.isEmpty }
        let service = makeService()
        try await deferred.fulfill()
        
        withExtendedLifetime(service) { }
    }
    
    /// AGENT-PLATFORM (Element X 26.12.3 sync): the rooms of an account signed out stay out of the shared defaults.
    @Test("A room list that emits after sign-out doesn't save the signed-out account's rooms")
    func joinedRoomsAfterSignOut() async throws {
        let roomListSubject = CurrentValueSubject<[RoomSummary], Never>([])
        let roomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([])))
        roomSummaryProvider.roomListPublisher = roomListSubject.asCurrentValuePublisher()
        clientProxy.staticRoomSummaryProvider = roomSummaryProvider
        let service = makeService()
        
        await service.tearDown()
        userSettings.account.reset() // As sign-out does, after the teardown.
        let deferred = deferFailure(userSettings.account.nseJoinedRoomIDsSnapshotPublisher, timeout: .milliseconds(300)) { !$0.isEmpty }
        roomListSubject.send([.mock(id: "!joined:example.com", name: "Joined")])
        try await deferred.fulfill()
        
        #expect(userSettings.account.nseJoinedRoomIDsSnapshot.isEmpty)
        withExtendedLifetime(service) { }
    }
    
    /// AGENT-PLATFORM (Element X 26.12.3 sync): sign-out resets the account through another settings instance.
    @Test("A room list that emits after another instance reset the account doesn't save its rooms")
    func joinedRoomsAfterAReset() async throws {
        let roomListSubject = CurrentValueSubject<[RoomSummary], Never>([])
        let roomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded([])))
        roomSummaryProvider.roomListPublisher = roomListSubject.asCurrentValuePublisher()
        clientProxy.staticRoomSummaryProvider = roomSummaryProvider
        let service = makeService()
        
        appSettings.userSettings(for: "@alice:example.com").account.reset()
        let deferred = deferFailure(userSettings.account.nseJoinedRoomIDsSnapshotPublisher, timeout: .milliseconds(300)) { !$0.isEmpty }
        roomListSubject.send([.mock(id: "!joined:example.com", name: "Joined")])
        try await deferred.fulfill()
        
        withExtendedLifetime(service) { }
    }
    
    // MARK: - Display name for the extension
    
    /// AGENT-PLATFORM (1.0.5, Q11): the two-account prefix names the account by its display name, «(Olena)».
    @Test("The account's display name is saved for the extension and follows the profile")
    func displayNameSavedForTheExtension() {
        let profileSubject = CurrentValueSubject<Spiral.UserProfile, Never>(Spiral.UserProfile(userID: "@alice:example.com", displayName: "Alice"))
        clientProxy.userProfilePublisher = profileSubject.asCurrentValuePublisher()
        let service = makeService()
        #expect(userSettings.account.nseDisplayNameSnapshot == "Alice")
        
        profileSubject.send(Spiral.UserProfile(userID: "@alice:example.com", displayName: "Olena"))
        #expect(userSettings.account.nseDisplayNameSnapshot == "Olena")
        
        withExtendedLifetime(service) { }
    }
    
    /// AGENT-PLATFORM (1.0.5, Q11): a launch whose profile hasn't loaded yet doesn't forget the name.
    @Test("A profile not loaded yet keeps the saved name")
    func profileNotLoadedKeepsTheSavedName() {
        userSettings.account.nseDisplayNameSnapshot = "Olena"
        clientProxy.hasLoadedUserProfile = false
        clientProxy.userProfilePublisher = .init(Spiral.UserProfile(userID: "@alice:example.com"))
        let service = makeService()
        
        #expect(userSettings.account.nseDisplayNameSnapshot == "Olena")
        withExtendedLifetime(service) { }
    }
    
    /// AGENT-PLATFORM (1.0.5, Q11, review): a display name removed stops naming the account.
    @Test("A loaded profile without a display name clears the saved one")
    func loadedProfileWithoutDisplayNameClearsTheSavedOne() {
        let profileSubject = CurrentValueSubject<Spiral.UserProfile, Never>(Spiral.UserProfile(userID: "@alice:example.com", displayName: "Olena"))
        clientProxy.userProfilePublisher = profileSubject.asCurrentValuePublisher()
        let service = makeService()
        #expect(userSettings.account.nseDisplayNameSnapshot == "Olena")
        
        profileSubject.send(Spiral.UserProfile(userID: "@alice:example.com"))
        #expect(userSettings.account.nseDisplayNameSnapshot == nil)
        
        withExtendedLifetime(service) { }
    }
    
    /// AGENT-PLATFORM (1.0.5, Q11): a signed-out account's name stays out of the shared defaults.
    @Test("A profile that emits after sign-out doesn't save the signed-out account's name")
    func displayNameAfterSignOut() async {
        let profileSubject = CurrentValueSubject<Spiral.UserProfile, Never>(Spiral.UserProfile(userID: "@alice:example.com"))
        clientProxy.userProfilePublisher = profileSubject.asCurrentValuePublisher()
        let service = makeService()
        
        await service.tearDown()
        userSettings.account.reset() // As sign-out does, after the teardown.
        profileSubject.send(Spiral.UserProfile(userID: "@alice:example.com", displayName: "Olena"))
        
        #expect(userSettings.account.nseDisplayNameSnapshot == nil)
        withExtendedLifetime(service) { }
    }
    
    // MARK: - Delivered notifications
    
    @Test
    func clearingARoomOnlyMatchesThatRoom() throws {
        let service = makeService()
        
        service.removeDeliveredMessageNotifications(for: "!room:example.com")
        
        let rule = try #require(removalRules.last)
        #expect(try rule(notification(roomID: "!room:example.com")))
        #expect(try !rule(notification(roomID: "!other:example.com")))
    }
    
    @Test
    func clearingFullyReadRoomsOnlyMatchesReadNotifications() throws {
        let room = RoomSummary(room: RoomSDKMock(), id: "!room:matrix.org", settingsMode: .allMessages,
                               hasUnreadMessages: false, hasUnreadMentions: false, hasUnreadNotifications: false)
        let lastMessageDate = try #require(room.lastMessageDate)
        let service = makeService()
        
        service.removeDeliveredNotificationsForFullyReadRooms([room])
        
        let rule = try #require(removalRules.last)
        // Delivered after the last message was sent, which is always the case for the last message's notification.
        let readNotification = try UNNotification.with(userInfo: [NotificationConstants.UserInfoKey.roomIdentifier: room.id,
                                                                  NotificationConstants.UserInfoKey.eventDate: lastMessageDate.addingTimeInterval(0.5)],
                                                       date: lastMessageDate.addingTimeInterval(5))
        let newerNotification = try UNNotification.with(userInfo: [NotificationConstants.UserInfoKey.roomIdentifier: room.id,
                                                                   NotificationConstants.UserInfoKey.eventDate: lastMessageDate.addingTimeInterval(1)],
                                                        date: lastMessageDate.addingTimeInterval(5))
        #expect(rule(readNotification))
        #expect(!rule(newerNotification))
        #expect(try !rule(notification(roomID: "!other:example.com")))
    }
    
    @Test
    func clearingWithoutFullyReadRoomsAsksNothing() {
        let room = RoomSummary(room: RoomSDKMock(), id: "!room:matrix.org", settingsMode: .allMessages,
                               hasUnreadMessages: true, hasUnreadMentions: false, hasUnreadNotifications: true)
        let service = makeService()
        
        service.removeDeliveredNotificationsForFullyReadRooms([room])
        
        #expect(removalRules.isEmpty)
    }
    
    @Test
    func tearingDownDeletesThePusherAndRemovesEveryNotification() async throws {
        let service = makeService()
        await service.register(deviceToken: Data())
        
        await service.tearDown()
        
        #expect(clientProxy.deletePusherWithCalled)
        let rule = try #require(removalRules.last)
        #expect(try rule(notification(roomID: "!any:example.com")))
    }
    
    // MARK: - Spiral push registry (1.0.4, ios-defects-verified-2026-11-25 § 6–7)
    
    // AGENT-PLATFORM: the platform's own pushes (approvals, the feed) ride on
    // `POST /me/push-devices` and come off with `POST /me/push-devices/remove`. The switch and
    // sign-out deleted only the Matrix pusher, so the phone kept getting them.
    
    @Test
    func turningOffTakesTheDeviceOffSpiralsPushes() async {
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        
        await waitForConfirmation("Spiral's registration should be removed", timeout: .seconds(5)) { confirm in
            platform.removePushDevicePushkeyClosure = { _ in
                confirm()
                return .success(())
            }
            userSettings.account.enableNotifications = false
        }
        
        #expect(platform.removePushDevicePushkeyReceivedInvocations == [Self.deviceToken.base64EncodedString()])
        #expect(!service.isEnabled)
    }
    
    @Test
    func turningOnPutsTheDeviceBackOnSpiralsPushes() async throws {
        let service = makeSpiralService(isEnabled: false)
        await service.register(deviceToken: Self.deviceToken)
        let registrationsBefore = platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCallsCount
        
        await waitForConfirmation("Spiral's registration should be made again", timeout: .seconds(5)) { confirm in
            platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretClosure = { _, _, _, _ in
                confirm()
                return .success(())
            }
            userSettings.account.enableNotifications = true
        }
        
        #expect(platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCallsCount == registrationsBefore + 1)
        let arguments = try #require(platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretReceivedArguments)
        #expect(arguments.pushkey == Self.deviceToken.base64EncodedString())
        #expect(arguments.appID == appSettings.pusherAppID)
        #expect(arguments.clientSecret == Self.spiralPushSecret)
    }
    
    /// AGENT-PLATFORM (1.0.4): the account's notifications coming on change who is on the key, so the service asks the
    /// manager for a round (`SpiralPushRegistrationRoundTests`) rather than registering on its own.
    @Test
    func turningOnAsksTheManagerToRegisterTheAccounts() async {
        let service = makeSpiralService(isEnabled: false)
        await service.register(deviceToken: Self.deviceToken)
        
        userSettings.account.enableNotifications = true
        
        #expect(actions.contains { isRegisterSpiralPushDevices($0) })
    }
    
    /// A round's registration carries the account's secret, and appends with the taker's secret when the manager
    /// hands it one.
    @Test
    func aSpiralRegistrationCarriesTheSecretAndTheAppend() async throws {
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        
        let outcome = await service.registerSpiralPushDevice(takerClientSecret: Self.takerClientSecret)
        
        #expect(outcome == .registered(clientSecret: Self.spiralPushSecret))
        let arguments = try #require(platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretReceivedArguments)
        #expect(arguments.clientSecret == Self.spiralPushSecret)
        #expect(arguments.takerClientSecret == Self.takerClientSecret)
    }
    
    /// AGENT-PLATFORM (1.0.5): the key's taker refreshes its row with `append` and its own secret as the taker's, so
    /// the key's other owners keep theirs; a 409 says it no longer holds the key.
    @Test
    func theTakersRefreshAppendsWithItsOwnSecret() async throws {
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        
        #expect(await service.registerSpiralPushDeviceAsTaker() == .registered(clientSecret: Self.spiralPushSecret))
        let arguments = try #require(platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretReceivedArguments)
        #expect(arguments.pushkey == Self.deviceToken.base64EncodedString())
        #expect(arguments.clientSecret == Self.spiralPushSecret)
        #expect(arguments.takerClientSecret == Self.spiralPushSecret, "the refresh took the key from the other owners")
        
        platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretClosure = { _, _, _, _ in .failure(.pushKeyConflict(type: "/errors/push-append-taker-mismatch")) }
        #expect(await service.registerSpiralPushDeviceAsTaker() == .conflict)
    }
    
    /// Turned off, the account isn't registered by a round.
    @Test
    func aSpiralRegistrationIsSkippedWhenTurnedOff() async {
        let service = makeSpiralService(isEnabled: false)
        await service.register(deviceToken: Self.deviceToken)
        
        #expect(await service.registerSpiralPushDevice(takerClientSecret: nil) == .skipped)
        #expect(!platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCalled)
    }
    
    @Test
    func aSpiralRegistrationIsSkippedWithoutAToken() async {
        let service = makeSpiralService()
        
        #expect(await service.registerSpiralPushDevice(takerClientSecret: nil) == .skipped)
        #expect(!platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCalled)
    }
    
    /// The keychain refused the secret: no registration the extension couldn't match, and a failure the manager
    /// retries (review, round 2).
    @Test
    func aSpiralRegistrationWithoutASecretIsAnUnreadableSecret() async {
        userSettings.account.enableNotifications = true
        let service = NotificationService(clientProxy: clientProxy, userSettings: userSettings, agentPlatformService: platform)
        await service.register(deviceToken: Self.deviceToken)
        
        #expect(await service.registerSpiralPushDevice(takerClientSecret: nil) == .secretUnreadable)
        #expect(!platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCalled)
    }
    
    /// The secret is read from the keychain at each registration, not once at sign-in: a read that failed at launch
    /// (the keychain still locked) doesn't keep the account off for the whole run (review, 2026-11-29).
    @Test
    func theSecretIsReadAtEachRegistration() async throws {
        userSettings.account.enableNotifications = true
        let reads = Mutex(0)
        let service = NotificationService(clientProxy: clientProxy,
                                          userSettings: userSettings,
                                          agentPlatformService: platform,
                                          spiralPushSecret: {
                                              reads.withLock { $0 += 1 }
                                              return reads.withLock { $0 } == 1 ? nil : Self.spiralPushSecret
                                          })
        platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretClosure = { _, _, _, _ in .success(()) }
        await service.register(deviceToken: Self.deviceToken)
        
        #expect(await service.registerSpiralPushDevice(takerClientSecret: nil) == .secretUnreadable)
        #expect(await service.registerSpiralPushDevice(takerClientSecret: nil) == .registered(clientSecret: Self.spiralPushSecret))
        
        let arguments = try #require(platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretReceivedArguments)
        #expect(arguments.clientSecret == Self.spiralPushSecret)
    }
    
    /// The outcome never prints the secret it carries, in a log, a `dump` or a debug description (review, 2026-12-01).
    @Test
    func anOutcomeNeverPrintsItsSecret() {
        let outcome = SpiralPushRegistrationOutcome.registered(clientSecret: Self.spiralPushSecret)
        var dumped = ""
        dump(outcome, to: &dumped)
        
        for text in ["\(outcome)", String(describing: outcome), String(reflecting: outcome), dumped] {
            #expect(!text.contains(Self.spiralPushSecret), "printed \(text)")
        }
    }
    
    /// A registration on a new key takes the account's row on the old one off first (review, 2026-12-01, Low 3).
    @Test
    func aRegistrationOnANewKeyRemovesTheOldOne() async {
        userSettings.account.spiralRegisteredPushkey = "earlier-pushkey"
        let service = makeSpiralService()
        platform.removePushDevicePushkeyClosure = { _ in .success(()) }
        
        await registerAsTheOnlyAccount(service)
        
        #expect(platform.removePushDevicePushkeyReceivedInvocations == ["earlier-pushkey"])
        #expect(platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCallsCount == 1)
        #expect(userSettings.account.spiralRegisteredPushkey == Self.deviceToken.base64EncodedString())
    }

    /// The old key's removal is best-effort: when it fails, the account still registers on the new key (review, 2026-12-01).
    @Test("A failed removal of the old key still registers on the new one")
    func aFailedOldKeyRemovalStillRegisters() async {
        userSettings.account.spiralRegisteredPushkey = "earlier-pushkey"
        let service = makeSpiralService()
        platform.removePushDevicePushkeyClosure = { _ in .failure(.serverError(status: 503)) }
        await service.register(deviceToken: Self.deviceToken)

        let outcome = await service.registerSpiralPushDevice(takerClientSecret: nil)

        #expect(outcome == .registered(clientSecret: Self.spiralPushSecret))
        #expect(platform.removePushDevicePushkeyReceivedInvocations == ["earlier-pushkey"])
        #expect(platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretReceivedArguments?.pushkey == Self.deviceToken.base64EncodedString())
        #expect(userSettings.account.spiralRegisteredPushkey == Self.deviceToken.base64EncodedString())
    }

    /// A sign-out or the switch turned off while the old key comes off: no registration, and the new key isn't
    /// stored in the account's settings (review, 2026-12-01).
    @Test("Signing out or turning off during the old key's removal registers and stores nothing",
          arguments: RegistrationInterruption.allCases)
    func anInterruptedOldKeyRemovalIsSkipped(interruption: RegistrationInterruption) async throws {
        userSettings.account.spiralRegisteredPushkey = "earlier-pushkey"
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        registry.reset()
        let (released, release) = AsyncStream<Void>.makeStream()
        platform.removePushDevicePushkeyClosure = { [registry] _ in
            registry.append(.removeStarted)
            for await _ in released { }
            return .success(())
        }

        let registration = Task { await service.registerSpiralPushDevice(takerClientSecret: nil) }
        try await deferFulfillment(registry.publisher) { $0.contains(.removeStarted) }.fulfill()
        var teardown: Task<Void, Never>?
        switch interruption {
        case .signOut:
            teardown = Task { await service.tearDown() }
            try await Task.sleep(for: .milliseconds(100)) // Room for the teardown to start before the removal ends.
        case .notificationsOff:
            userSettings.account.enableNotifications = false
        }
        release.finish()

        #expect(await registration.value == .skipped)
        #expect(!platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCalled)
        #expect(userSettings.account.spiralRegisteredPushkey != Self.deviceToken.base64EncodedString())
        await teardown?.value
    }

    /// A registration on the key already stored removes nothing first.
    @Test("A registration on the stored key removes nothing")
    func aRegistrationOnTheStoredKeyRemovesNothing() async {
        userSettings.account.spiralRegisteredPushkey = Self.deviceToken.base64EncodedString()
        let service = makeSpiralService()

        await registerAsTheOnlyAccount(service)

        #expect(!platform.removePushDevicePushkeyCalled)
        #expect(platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCallsCount == 1)
        #expect(userSettings.account.spiralRegisteredPushkey == Self.deviceToken.base64EncodedString())
    }

    /// The platform's 409 to an append is told apart from other failures, so the manager can redo the round.
    @Test
    func aRefusedAppendIsAConflict() async {
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        
        platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretClosure = { _, _, _, _ in .failure(.pushKeyConflict(type: "/errors/push-client-secret-taken")) }
        #expect(await service.registerSpiralPushDevice(takerClientSecret: Self.takerClientSecret) == .conflict)
        
        platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretClosure = { _, _, _, _ in .failure(.serverError(status: 503)) }
        #expect(await service.registerSpiralPushDevice(takerClientSecret: Self.takerClientSecret) == .failed)
        
        platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretClosure = { _, _, _, _ in .failure(.transport(underlying: URLError(.notConnectedToInternet))) }
        #expect(await service.registerSpiralPushDevice(takerClientSecret: Self.takerClientSecret) == .failed)
    }
    
    /// A 401 can outlast the token's refresh and a 404 is what a deploy answers: failures worth retrying.
    @Test(arguments: [AgentPlatformError.unauthorized, .notFound])
    func aTransientRefusalIsAFailure(error: AgentPlatformError) async {
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretClosure = { _, _, _, _ in .failure(error) }
        
        #expect(await service.registerSpiralPushDevice(takerClientSecret: nil) == .failed)
    }
    
    /// A refusal a retry can't change (400, 403, 422) is told apart from a failure worth retrying.
    @Test(arguments: [AgentPlatformError.validation(detail: "x"), .forbidden])
    func aPermanentRefusalIsRefused(error: AgentPlatformError) async {
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretClosure = { _, _, _, _ in .failure(error) }
        
        #expect(await service.registerSpiralPushDevice(takerClientSecret: nil) == .refused)
    }
    
    /// A launch with notifications off takes the device off again, as it deletes the Matrix pusher again:
    /// a removal that failed when the switch was turned off is retried on the next launch.
    @Test
    func registeringWhileTurnedOffTakesTheDeviceOffSpiralsPushes() async {
        let service = makeSpiralService(isEnabled: false)
        
        await service.register(deviceToken: Self.deviceToken)
        
        #expect(!platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCalled)
        #expect(platform.removePushDevicePushkeyReceivedInvocations == [Self.deviceToken.base64EncodedString()])
    }
    
    /// Off then on before the off reached the platform: the phone ends on. Each toggle started its own
    /// `Task`, so a slow removal could finish after the registration and leave the phone off.
    @Test
    func aQuickOffThenOnEndsRegistered() async throws {
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        registry.reset()
        let (released, release) = AsyncStream<Void>.makeStream()
        platform.removePushDevicePushkeyClosure = { [registry] _ in
            registry.append(.removeStarted)
            for await _ in released { }
            registry.append(.removed)
            return .success(())
        }
        
        userSettings.account.enableNotifications = false
        try await deferFulfillment(registry.publisher) { $0.contains(.removeStarted) }.fulfill()
        userSettings.account.enableNotifications = true
        try await Task.sleep(for: .milliseconds(200)) // Room for an unserialised registration to overtake the removal.
        release.finish()
        try await deferFulfillment(registry.publisher) { $0.spiral.count == 3 }.fulfill()
        
        #expect(registry.events.spiral == [.removeStarted, .removed, .registered])
        #expect(registry.events.matrix.last == .matrixSet)
        #expect(service.isEnabled)
    }
    
    /// Off, on, off with the registration still on its way: the phone ends off (the brief's case).
    @Test
    func aQuickOffOnOffEndsRemoved() async throws {
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        registry.reset()
        let (released, release) = AsyncStream<Void>.makeStream()
        platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretClosure = { [registry] _, _, _, _ in
            registry.append(.registerStarted)
            for await _ in released { }
            registry.append(.registered)
            return .success(())
        }
        
        userSettings.account.enableNotifications = false
        try await deferFulfillment(registry.publisher) { $0.contains(.removed) }.fulfill()
        userSettings.account.enableNotifications = true
        try await deferFulfillment(registry.publisher) { $0.contains(.registerStarted) }.fulfill()
        userSettings.account.enableNotifications = false
        try await Task.sleep(for: .milliseconds(200)) // Room for an unserialised removal to overtake the registration.
        release.finish()
        // The last removal's Matrix deletion follows its Spiral one.
        try await deferFulfillment(registry.publisher) { $0.spiral.count == 4 && $0.matrix.count == 3 }.fulfill()
        
        #expect(registry.events.spiral == [.removed, .registerStarted, .registered, .removed])
        #expect(registry.events.matrix.last == .matrixDeleted)
        #expect(!service.isEnabled)
    }
    
    /// Sign-out takes the device off while the session's token still works: the removal has finished
    /// by the time `tearDown()` returns, which the user session manager awaits before the logout.
    @Test
    func tearingDownTakesTheDeviceOffSpiralsPushesBeforeReturning() async {
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        registry.reset()
        platform.removePushDevicePushkeyClosure = { [registry] _ in
            try? await Task.sleep(for: .milliseconds(100))
            registry.append(.removed)
            return .success(())
        }
        
        await service.tearDown()
        
        #expect(registry.events.spiral == [.removed])
        #expect(platform.removePushDevicePushkeyReceivedInvocations == [Self.deviceToken.base64EncodedString()])
        #expect(clientProxy.deletePusherWithCalled)
    }
    
    /// The homeserver refusing the pusher's deletion (a network drop) doesn't keep Spiral's pushes coming.
    @Test
    func tearingDownTakesTheDeviceOffSpiralsPushesWhenTheMatrixPusherCannotBeDeleted() async {
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        clientProxy.deletePusherWithThrowableError = SpiralRegistryTestError.offline
        
        await service.tearDown()
        
        #expect(platform.removePushDevicePushkeyReceivedInvocations == [Self.deviceToken.base64EncodedString()])
    }
    
    /// Already off at sign-out: the removal runs again, as one that failed when the switch went off is retried here.
    @Test
    func tearingDownWithNotificationsAlreadyOffStillTakesTheDeviceOff() async {
        let service = makeSpiralService(isEnabled: false)
        await service.register(deviceToken: Self.deviceToken)
        
        await service.tearDown()
        
        let pushkey = Self.deviceToken.base64EncodedString()
        #expect(platform.removePushDevicePushkeyReceivedInvocations == [pushkey, pushkey])
    }
    
    /// Turned off in iOS Settings since, so this launch got no token: sign-out still removes the key the platform
    /// was given, stored with the account at the last registration, and forgets it once removed.
    @Test
    func tearingDownWithoutATokenThisLaunchRemovesTheStoredPushkey() async {
        userSettings.account.spiralRegisteredPushkey = "earlier-pushkey"
        let service = makeSpiralService()
        
        await service.tearDown()
        
        #expect(platform.removePushDevicePushkeyReceivedInvocations == ["earlier-pushkey"])
        #expect(!clientProxy.deletePusherWithCalled)
        #expect(userSettings.account.spiralRegisteredPushkey == nil)
    }
    
    /// The same without a token for the switch: turning off removes the stored key.
    @Test
    func turningOffWithoutATokenThisLaunchRemovesTheStoredPushkey() async {
        userSettings.account.spiralRegisteredPushkey = "earlier-pushkey"
        let service = makeSpiralService()
        
        await waitForConfirmation("The stored key should be removed", timeout: .seconds(5)) { confirm in
            platform.removePushDevicePushkeyClosure = { _ in
                confirm()
                return .success(())
            }
            userSettings.account.enableNotifications = false
        }
        
        #expect(platform.removePushDevicePushkeyReceivedInvocations == ["earlier-pushkey"])
        #expect(!service.isEnabled)
    }
    
    /// The key is stored when it is registered, and kept while its removal fails, so the next try still has it.
    @Test
    func theRegisteredPushkeyIsStoredUntilItsRemovalSucceeds() async {
        let service = makeSpiralService()
        await registerAsTheOnlyAccount(service)
        #expect(userSettings.account.spiralRegisteredPushkey == Self.deviceToken.base64EncodedString())
        
        platform.removePushDevicePushkeyClosure = { _ in .failure(.serverError(status: 503)) }
        await service.tearDown()
        
        #expect(userSettings.account.spiralRegisteredPushkey == Self.deviceToken.base64EncodedString())
    }
    
    /// A stalled platform doesn't hold sign-out (and «forgot PIN», which signs every account out) for minutes:
    /// the teardown waits a bounded time, then goes on; the removal carries on behind it.
    @Test
    func tearingDownGoesOnWhenTheRemovalStalls() async throws {
        let service = makeSpiralService(teardownTimeout: .milliseconds(200))
        await service.register(deviceToken: Self.deviceToken)
        let (released, release) = AsyncStream<Void>.makeStream()
        platform.removePushDevicePushkeyClosure = { _ in
            for await _ in released { }
            return .success(())
        }
        
        await service.tearDown()
        
        let rule = try #require(removalRules.last)
        #expect(try rule(notification(roomID: "!any:example.com")))
        release.finish()
    }
    
    /// A token that arrives after sign-out started (it awaits several steps before the token goes), or the switch
    /// the account's settings reset publishes, registers nothing again.
    @Test
    func aTokenOrASwitchAfterTearingDownRegistersNothing() async throws {
        let service = makeSpiralService()
        
        await service.tearDown()
        await service.register(deviceToken: Self.deviceToken)
        userSettings.account.enableNotifications = false
        userSettings.account.enableNotifications = true
        try await Task.sleep(for: .milliseconds(200))
        
        #expect(!clientProxy.setPusherWithCalled)
        #expect(!platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCalled)
        #expect(!clientProxy.deletePusherWithCalled)
        #expect(userSettings.account.spiralRegisteredPushkey == nil)
        #expect(!actions.contains { isRequestAuthorization($0) })
    }
    
    /// A token whose pusher is still being set when sign-out starts: once it is set, nothing is registered with
    /// Spiral and no key is written back into the signed-out account's settings (round 2, M-b).
    @Test
    func aPusherSetAcrossTearingDownStoresAndRegistersNothing() async throws {
        let service = makeSpiralService(teardownTimeout: .milliseconds(200))
        let (released, release) = AsyncStream<Void>.makeStream()
        clientProxy.setPusherWithClosure = { [registry] _ in
            registry.append(.matrixSetStarted)
            for await _ in released { }
            registry.append(.matrixSet)
        }
        let registration = Task { await service.register(deviceToken: Self.deviceToken) }
        try await deferFulfillment(registry.publisher) { $0.contains(.matrixSetStarted) }.fulfill()
        // AGENT-PLATFORM (1.0.4): the manager's round queues the account's Spiral registration behind the pusher.
        let spiralRegistration = Task { await service.registerSpiralPushDevice(takerClientSecret: nil) }
        try await Task.sleep(for: .milliseconds(50))
        
        await service.tearDown() // The removal waits behind the pusher being set, so sign-out goes on without it.
        appSettings.userSettings(for: "@alice:example.com").account.reset() // As `UserSessionStore.logout(userID:)`.
        release.finish()
        await registration.value
        #expect(await spiralRegistration.value == .skipped)
        try await deferFulfillment(registry.publisher) { $0.contains(.removed) }.fulfill()
        try await Task.sleep(for: .milliseconds(100)) // Room for a late pusher deletion.
        
        #expect(!platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCalled)
        #expect(appSettings.userSettings(for: "@alice:example.com").account.spiralRegisteredPushkey == nil)
        // Sign-out went on, so the client is left alone.
        #expect(!clientProxy.deletePusherWithCalled)
    }
    
    /// A removal still queued behind a stalled pusher when sign-out stops waiting and the service goes away runs
    /// anyway, with the keys known when it was queued (review round 3, Low 1).
    @Test
    func aRemovalQueuedWhenTheServiceGoesStillRuns() async throws {
        var service: NotificationService? = makeSpiralService(isEnabled: false, teardownTimeout: .milliseconds(200))
        await service?.register(deviceToken: Self.deviceToken)
        // An earlier launch registered this key.
        userSettings.account.spiralRegisteredPushkey = "earlier-key"
        let (released, release) = AsyncStream<Void>.makeStream()
        clientProxy.setPusherWithClosure = { [registry] _ in
            registry.append(.matrixSetStarted)
            for await _ in released { }
        }
        registry.reset()
        
        userSettings.account.enableNotifications = true // Queued; it stalls on the pusher.
        try await deferFulfillment(registry.publisher) { $0.contains(.matrixSetStarted) }.fulfill()
        await service?.tearDown() // The removal waits behind it; after 200 ms sign-out goes on.
        service = nil
        release.finish()
        for _ in 0..<100 where !platform.removePushDevicePushkeyReceivedInvocations.contains("earlier-key") {
            try await Task.sleep(for: .milliseconds(20))
        }
        
        #expect(platform.removePushDevicePushkeyReceivedInvocations.contains("earlier-key"))
        #expect(platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCallsCount == 0)
    }
    
    /// Sign-out's reset of the account's settings takes the stored key with it.
    @Test
    func resettingTheAccountClearsTheStoredPushkey() async {
        let service = makeSpiralService()
        await registerAsTheOnlyAccount(service)
        #expect(userSettings.account.spiralRegisteredPushkey == Self.deviceToken.base64EncodedString())
        
        appSettings.userSettings(for: "@alice:example.com").account.reset()
        
        #expect(userSettings.account.spiralRegisteredPushkey == nil)
        _ = service
    }
    
    /// The Spiral registry comes off before the Matrix pusher: the logout deletes the device's pushers, not the
    /// registration, so a stalled homeserver mustn't use up the time sign-out waits (round 2, L-a).
    @Test
    func tearingDownTakesTheDeviceOffSpiralsPushesBeforeDeletingTheMatrixPusher() async {
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        registry.reset()
        
        await service.tearDown()
        
        #expect(registry.events == [.removed, .matrixDeleted])
    }
    
    @Test
    func turningOffTakesTheDeviceOffSpiralsPushesBeforeDeletingTheMatrixPusher() async throws {
        let service = makeSpiralService()
        await service.register(deviceToken: Self.deviceToken)
        registry.reset()
        
        userSettings.account.enableNotifications = false
        try await deferFulfillment(registry.publisher) { $0.count == 2 }.fulfill()
        
        #expect(registry.events == [.removed, .matrixDeleted])
        #expect(!service.isEnabled)
    }
    
    /// A homeserver that stalls the pusher's deletion past the bound: sign-out goes on with Spiral's removal done.
    @Test
    func tearingDownWithAStalledHomeserverStillTakesTheDeviceOffSpiralsPushes() async {
        let service = makeSpiralService(teardownTimeout: .milliseconds(200))
        await service.register(deviceToken: Self.deviceToken)
        let (released, release) = AsyncStream<Void>.makeStream()
        clientProxy.deletePusherWithClosure = { _ in
            for await _ in released { }
        }
        
        await service.tearDown()
        
        #expect(platform.removePushDevicePushkeyReceivedInvocations == [Self.deviceToken.base64EncodedString()])
        #expect(userSettings.account.spiralRegisteredPushkey == nil)
        release.finish()
    }
    
    /// The removal sign-out stopped waiting for doesn't keep the service, and with it the session, alive (round 2, L-b).
    @Test
    func anUpdateSignOutStoppedWaitingForDoesNotKeepTheServiceAlive() async {
        let (released, release) = AsyncStream<Void>.makeStream()
        weak var weakService: NotificationService?
        do {
            let service = makeSpiralService(teardownTimeout: .milliseconds(200))
            await service.register(deviceToken: Self.deviceToken)
            platform.removePushDevicePushkeyClosure = { [registry] _ in
                registry.append(.removeStarted)
                for await _ in released { }
                return .success(())
            }
            weakService = service
            await service.tearDown()
        }
        
        #expect(registry.events.contains(.removeStarted))
        #expect(weakService == nil)
        release.finish()
    }
    
    // MARK: - Helpers
    
    private func makeService(isEnabled: Bool = true) -> NotificationService {
        userSettings.account.enableNotifications = isEnabled
        let service = NotificationService(clientProxy: clientProxy, userSettings: userSettings)
        service.actionsPublisher
            .sink { [weak self] action in
                self?.actions.append(action)
            }
            .store(in: &cancellables)
        return service
    }
    
    private static let deviceToken = Data("1234".utf8)
    private static let spiralPushSecret = "alice-spiral-push-secret-aaaaaaaaaaaaaaaaaaaa"
    /// AGENT-PLATFORM (1.0.4): the secret of the account that took the key in the round.
    private static let takerClientSecret = "bob-spiral-push-secret-bbbbbbbbbbbbbbbbbbbbbbbb"
    
    /// AGENT-PLATFORM (1.0.4): the token, then the round the manager runs with one account: it takes the key.
    private func registerAsTheOnlyAccount(_ service: NotificationService) async {
        await service.register(deviceToken: Self.deviceToken)
        _ = await service.registerSpiralPushDevice(takerClientSecret: nil)
    }
    
    /// A service wired to the platform mock, recording the pusher and registry calls in the order they finish. It
    /// answers the service's `.registerSpiralPushDevices` as the manager does with one account.
    private func makeSpiralService(isEnabled: Bool = true, teardownTimeout: Duration = .seconds(10)) -> NotificationService {
        userSettings.account.enableNotifications = isEnabled
        let registry = registry
        clientProxy.setPusherWithClosure = { _ in registry.append(.matrixSet) }
        clientProxy.deletePusherWithClosure = { _ in registry.append(.matrixDeleted) }
        platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretClosure = { _, _, _, _ in
            registry.append(.registered)
            return .success(())
        }
        platform.removePushDevicePushkeyClosure = { _ in
            registry.append(.removed)
            return .success(())
        }
        let service = NotificationService(clientProxy: clientProxy,
                                          userSettings: userSettings,
                                          agentPlatformService: platform,
                                          spiralPushSecret: { Self.spiralPushSecret },
                                          teardownTimeout: teardownTimeout)
        service.actionsPublisher
            .sink { [weak self, weak service] action in
                self?.actions.append(action)
                if case .registerSpiralPushDevices = action {
                    Task { _ = await service?.registerSpiralPushDevice(takerClientSecret: nil) }
                }
            }
            .store(in: &cancellables)
        return service
    }
    
    private func notification(roomID: String) throws -> UNNotification {
        try UNNotification.with(userInfo: [NotificationConstants.UserInfoKey.roomIdentifier: roomID])
    }
    
    private var removalRules: [(UNNotification) -> Bool] {
        actions.compactMap { action in
            guard case let .removeDeliveredNotifications(rule) = action else { return nil }
            return rule
        }
    }
    
    private func isRequestAuthorization(_ action: NotificationServiceAction?) -> Bool {
        guard case .requestAuthorization = action else { return false }
        return true
    }
    
    private func isRegisterSpiralPushDevices(_ action: NotificationServiceAction?) -> Bool {
        guard case .registerSpiralPushDevices = action else { return false }
        return true
    }
}

// MARK: - Spiral push registry helpers

private enum SpiralRegistryTestError: Error {
    case offline
}

/// What stops a registration while the account's row on its old key comes off.
nonisolated enum RegistrationInterruption: CaseIterable {
    case signOut, notificationsOff
}

/// The Matrix pusher and Spiral registry calls, in the order they happened, from whichever thread the mocks run on.
private final nonisolated class PushRegistryLog: @unchecked Sendable {
    nonisolated enum Event: Equatable {
        case matrixSetStarted, matrixSet, matrixDeleted
        case registerStarted, registered
        case removeStarted, removed
        
        var isMatrix: Bool {
            self == .matrixSetStarted || self == .matrixSet || self == .matrixDeleted
        }
    }
    
    private let subject = CurrentValueSubject<[Event], Never>([])
    private let lock = Mutex(())
    
    var events: [Event] {
        lock.withLock { _ in subject.value }
    }
    
    var publisher: AnyPublisher<[Event], Never> {
        subject.eraseToAnyPublisher()
    }
    
    func append(_ event: Event) {
        lock.withLock { _ in subject.send(subject.value + [event]) }
    }
    
    func reset() {
        lock.withLock { _ in subject.send([]) }
    }
}

private nonisolated extension [PushRegistryLog.Event] {
    var spiral: [PushRegistryLog.Event] {
        filter { !$0.isMatrix }
    }
    
    var matrix: [PushRegistryLog.Event] {
        filter(\.isMatrix)
    }
}
