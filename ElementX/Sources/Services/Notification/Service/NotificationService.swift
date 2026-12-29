//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import MatrixRustSDK
import SwiftUI
import UserNotifications

/// Handles one account's notifications: its pusher, whether they're on, its unread count and which of its
/// delivered notifications to remove. The `NotificationManager` does the removing, through this service's actions.
final class NotificationService: NotificationServiceProtocol {
    private let clientProxy: ClientProxyProtocol
    private let userSettings: UserSettings
    // AGENT-PLATFORM (Brief 0043, ADR-0057): the Spiral push registry.
    private let agentPlatformService: AgentPlatformServiceProtocol?
    /// AGENT-PLATFORM (1.0.4): reads the account's `client_secret` in the registry, its pushes' `cs`, at each
    /// registration; nil when the keychain refuses it, and then the account isn't registered that time.
    private let spiralPushSecret: () -> String?
    
    /// The APNs token, unknown until the app registers for remote notifications.
    private var deviceToken: Data?
    /// AGENT-PLATFORM (1.0.4): the last pusher update queued. Each one waits for the one before, so quick
    /// toggles reach the homeserver and the Spiral registry in order and the last state wins.
    private var pusherUpdateTask: Task<Void, Never>?
    /// AGENT-PLATFORM (1.0.4): set by `tearDown()`. A token or a switch change that arrives later (sign-out awaits
    /// several steps, and resetting the account's settings publishes the switch) registers nothing again.
    private var isTornDown = false
    /// AGENT-PLATFORM (1.0.4): set once `tearDown()` stops waiting. Sign-out revokes the session next, so an update
    /// still running leaves the client alone.
    private var isSigningOut = false
    /// AGENT-PLATFORM (1.0.4): how long sign-out waits for the pushes to come off before it goes on without them.
    private let teardownTimeout: Duration
    private let isOnHold: () -> Bool // AGENT-PLATFORM (1.0.5)
    /// The account's joined rooms as last saved to its settings, so they're only read back once.
    private var joinedRoomIDs: Set<String>
    private var cancellables = Set<AnyCancellable>()
    
    private let actionsSubject = PassthroughSubject<NotificationServiceAction, Never>()
    var actionsPublisher: AnyPublisher<NotificationServiceAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    private let badgeCountSubject: CurrentValueSubject<Int, Never>
    var badgeCountPublisher: CurrentValuePublisher<Int, Never> {
        badgeCountSubject.asCurrentValuePublisher()
    }
    
    var userID: String {
        clientProxy.userID
    }
    
    var isEnabled: Bool {
        userSettings.account.enableNotifications && !isOnHold() // AGENT-PLATFORM (1.0.5)
    }
    
    // AGENT-PLATFORM (1.0.4): the platform the account's `AgentPlatformService` talks to (`UserSessionStore`).
    var spiralPushRegistryURL: URL {
        userSettings.app.agentPlatformBaseURL(forUserID: userID)
    }
    
    init(clientProxy: ClientProxyProtocol,
         userSettings: UserSettings,
         agentPlatformService: AgentPlatformServiceProtocol? = nil,
         spiralPushSecret: @escaping () -> String? = { nil }, // AGENT-PLATFORM (1.0.4)
         teardownTimeout: Duration = .seconds(10), // AGENT-PLATFORM (1.0.4)
         isOnHold: @escaping () -> Bool = { false }) { // AGENT-PLATFORM (1.0.5)
        self.clientProxy = clientProxy
        self.userSettings = userSettings
        self.agentPlatformService = agentPlatformService
        self.spiralPushSecret = spiralPushSecret
        self.teardownTimeout = teardownTimeout
        self.isOnHold = isOnHold
        // AGENT-PLATFORM: the badge counts the room list's own truth, see `attentionCount(in:)`.
        badgeCountSubject = .init(Self.attentionCount(in: clientProxy.staticRoomSummaryProvider.roomListPublisher.value,
                                                      accountSettings: userSettings.account))
        joinedRoomIDs = userSettings.account.nseJoinedRoomIDsSnapshot
        
        setupSubscriptions()
    }
    
    func register(deviceToken: Data) async {
        guard !isTornDown else { return } // AGENT-PLATFORM (1.0.4)
        self.deviceToken = deviceToken
        // A failure is retried on the next launch, which registers the token again.
        await enqueuePusherUpdate(isEnabled: isEnabled).value
    }
    
    func registerSpiralPushDevice(takerClientSecret: String?) async -> SpiralPushRegistrationOutcome {
        await enqueueSpiralPushRegistration(takerClientSecret.map { .append(takerClientSecret: $0) } ?? .take)
    }
    
    // AGENT-PLATFORM (1.0.5)
    func registerSpiralPushDeviceAsTaker() async -> SpiralPushRegistrationOutcome {
        await enqueueSpiralPushRegistration(.refreshAsTaker)
    }
    
    func requestAuthorization() {
        actionsSubject.send(.requestAuthorization)
    }
    
    func removeDeliveredMessageNotifications(for roomID: String) {
        actionsSubject.send(.removeDeliveredNotifications { $0.request.content.roomID == roomID })
    }
    
    func removeDeliveredNotificationsForFullyReadRooms(_ rooms: [RoomSummary]) {
        let roomsToLastMessageDates = rooms
            .filter { $0.hasUnreadMessages == false }
            .reduce(into: [:]) { partialResult, roomSummary in
                partialResult[roomSummary.id] = roomSummary.lastMessageDate
            }
        guard !roomsToLastMessageDates.isEmpty else { return }
        
        actionsSubject.send(.removeDeliveredNotifications { notification in
            guard let roomID = notification.request.content.roomID,
                  let lastMessageDate = roomsToLastMessageDates[roomID] else {
                return false
            }
            
            // The delivery date is later than the event's so only use it for notifications without an event date.
            let notificationDate = notification.request.content.eventDate ?? notification.date
            // Truncated to seconds to match `RoomSummary.lastMessageDate`.
            return notificationDate.timeIntervalSince1970.rounded(.down) <= lastMessageDate.timeIntervalSince1970
        })
    }
    
    func tearDown() async {
        // AGENT-PLATFORM (1.0.4): also when already off, as a removal that failed then is retried here. Bounded, so a
        // stalled platform doesn't hold sign-out for minutes; the extension drops Spiral pushes with nobody signed in.
        isTornDown = true
        if await !Self.wait(for: enqueuePusherUpdate(isEnabled: false), atMost: teardownTimeout) {
            MXLog.error("Taking the device off the pushes is taking too long, signing out without waiting.")
        }
        isSigningOut = true
        actionsSubject.send(.removeDeliveredNotifications { _ in true })
    }
    
    // MARK: - Private
    
    /// AGENT-PLATFORM (1.0.4): the registration, behind the account's own updates, so a switch turned off before it
    /// still wins.
    private func enqueueSpiralPushRegistration(_ keyUse: SpiralPushKeyUse) async -> SpiralPushRegistrationOutcome {
        guard !isTornDown else { return .skipped }
        let previousTask = pusherUpdateTask
        let registration = Task { [weak self] () -> SpiralPushRegistrationOutcome in
            await previousTask?.value
            return await self?.runSpiralPushRegistration(keyUse) ?? .skipped
        }
        pusherUpdateTask = Task { _ = await registration.value }
        return await registration.value
    }
    
    private func setupSubscriptions() {
        let roomListPublisher = clientProxy.staticRoomSummaryProvider.roomListPublisher
        
        Task { [weak self] in
            for await roomSummaries in roomListPublisher.values {
                guard let self else { return }
                
                // The summaries are published after the list reports that it has loaded, so an empty list is only real for an account without rooms.
                if roomSummaries.isEmpty, clientProxy.staticRoomSummaryProvider.statePublisher.value.totalNumberOfRooms != 0 {
                    continue
                }
                
                // Sent even when unchanged as the extension may have moved the app badge since.
                // AGENT-PLATFORM: from the room list, not `totalUnreadNotifications` (see `attentionCount(in:)`).
                badgeCountSubject.send(Self.attentionCount(in: roomSummaries, accountSettings: userSettings.account))
                removeDeliveredNotificationsForFullyReadRooms(roomSummaries)
                updateJoinedRoomIDs(with: roomSummaries)
            }
        }
        .store(in: &cancellables)
        
        // AGENT-PLATFORM: opening an invite marks it seen without the room list emitting, so the count is redone.
        userSettings.account.seenInvitesPublisher
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self else { return }
                badgeCountSubject.send(Self.attentionCount(in: clientProxy.staticRoomSummaryProvider.roomListPublisher.value,
                                                           accountSettings: userSettings.account))
            }
            .store(in: &cancellables)
        
        // AGENT-PLATFORM (1.0.5, Q11): only a profile read says the name, or that there is none; the placeholder before
        // the read keeps the one saved.
        clientProxy.userProfilePublisher
            .filter { [weak self] _ in self?.clientProxy.hasLoadedUserProfile == true }
            .map(\.displayName)
            .removeDuplicates()
            .sink { [weak self] displayName in
                self?.updateDisplayName(displayName)
            }
            .store(in: &cancellables)
        
        // The settings screen turns notifications on and off through `AccountSettings.enableNotifications`.
        userSettings.account.enableNotificationsPublisher
            .dropFirst()
            .sink { [weak self] isEnabled in
                self?.enableNotificationsChanged(to: isEnabled)
            }
            .store(in: &cancellables)
    }
    
    /// Saves the rooms the account has joined for the notification extension, which only loads the room a notification is for.
    private func updateJoinedRoomIDs(with roomSummaries: [RoomSummary]) {
        // AGENT-PLATFORM (Element X 26.12.3 sync): a list that emits after sign-out doesn't write the signed-out
        // account's rooms back into the shared defaults its reset cleared.
        guard !isTornDown, !userSettings.account.isReset else { return }
        let updatedRoomIDs = Set(roomSummaries.filter(\.isJoined).map(\.id))
        guard updatedRoomIDs != joinedRoomIDs else { return }
        
        joinedRoomIDs = updatedRoomIDs
        userSettings.account.nseJoinedRoomIDsSnapshot = updatedRoomIDs
    }
    
    /// AGENT-PLATFORM (1.0.5, Q11): saves the account's display name for the extension, which names the account by it
    /// when another account shares the notification's room; nil once the name is removed.
    private func updateDisplayName(_ displayName: String?) {
        guard !isTornDown, !userSettings.account.isReset, userSettings.account.nseDisplayNameSnapshot != displayName else { return }
        userSettings.account.nseDisplayNameSnapshot = displayName
    }
    
    private func enableNotificationsChanged(to isEnabled: Bool) {
        guard !isTornDown else { return } // AGENT-PLATFORM (1.0.4)
        MXLog.info("Notifications turned \(isEnabled ? "on" : "off") for \(userID)")
        // AGENT-PLATFORM (1.0.4): a failed update is retried on the next launch. Meanwhile the extension drops
        // Matrix and Spiral pushes for an account turned off.
        enqueuePusherUpdate(isEnabled: isEnabled)
        
        if isEnabled {
            // AGENT-PLATFORM (1.0.4): the accounts on the Spiral registry changed, so the manager registers them all.
            actionsSubject.send(.registerSpiralPushDevices)
            requestAuthorization()
        }
    }
    
    /// AGENT-PLATFORM (1.0.4): queues a `PusherUpdate` behind the update before it. The queue holds the service
    /// weakly, so an update sign-out stopped waiting for doesn't keep the session alive.
    @discardableResult
    private func enqueuePusherUpdate(isEnabled: Bool) -> Task<Void, Never> {
        let previousTask = pusherUpdateTask
        // AGENT-PLATFORM (1.0.4): a removal still queued when the service goes (sign-out stopped waiting for a stalled
        // update ahead of it) runs anyway, with the keys known when it was queued.
        var orphanedRemoval: (() async -> Void)?
        if !isEnabled, let agentPlatformService {
            var pushkeys = [String]()
            for pushkey in [deviceToken?.base64EncodedString(), userSettings.account.spiralRegisteredPushkey].compactMap(\.self)
                where !pushkeys.contains(pushkey) {
                pushkeys.append(pushkey)
            }
            orphanedRemoval = {
                for pushkey in pushkeys {
                    _ = await agentPlatformService.removePushDevice(pushkey: pushkey)
                }
            }
        }
        let task = Task { [weak self] in
            await previousTask?.value
            // Made when it runs, so it sees the token and the stored key of that moment.
            if let update = self?.makePusherUpdate(isEnabled: isEnabled) {
                await update.run()
            } else {
                await orphanedRemoval?()
            }
        }
        pusherUpdateTask = task
        return task
    }
    
    /// AGENT-PLATFORM (1.0.4): waits for `task` for at most `timeout`, returning whether it finished. The task carries on.
    private static func wait(for task: Task<Void, Never>, atMost timeout: Duration) async -> Bool {
        let (outcomes, continuation) = AsyncStream<Bool>.makeStream()
        Task {
            await task.value
            continuation.yield(true)
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            continuation.yield(false)
        }
        var didFinish = false
        for await outcome in outcomes {
            didFinish = outcome
            break
        }
        continuation.finish()
        timer.cancel()
        return didFinish
    }
    
    /// AGENT-PLATFORM (1.0.4): the Spiral registration for the token, the switch and the teardown as they are now,
    /// with the secret read from the keychain now.
    private func runSpiralPushRegistration(_ keyUse: SpiralPushKeyUse) async -> SpiralPushRegistrationOutcome {
        guard !isTornDown, isEnabled, let deviceToken, let agentPlatformService else { return .skipped }
        guard let secret = spiralPushSecret() else {
            MXLog.error("Not registering \(userID) for Spiral pushes: its push secret couldn't be read.")
            return .secretUnreadable
        }
        return await SpiralPushRegistration(pushkey: deviceToken.base64EncodedString(),
                                            appID: userSettings.app.pusherAppID,
                                            clientSecret: secret,
                                            keyUse: keyUse,
                                            accountSettings: userSettings.account,
                                            agentPlatformService: agentPlatformService,
                                            service: self).run()
    }
    
    /// AGENT-PLATFORM (1.0.4): the update for the token and the switch as they are now.
    private func makePusherUpdate(isEnabled: Bool) -> PusherUpdate {
        let identifiers = deviceToken.map { PusherIdentifiers(pushkey: $0.base64EncodedString(), appId: userSettings.app.pusherAppID) }
        var configuration: PusherConfiguration?
        if isEnabled, let identifiers {
            do {
                configuration = try pusherConfiguration(for: identifiers)
            } catch {
                MXLog.error("Setting the pusher failed: \(error)")
            }
        }
        return PusherUpdate(isEnabled: isEnabled,
                            identifiers: identifiers,
                            configuration: configuration,
                            accountSettings: userSettings.account,
                            clientProxy: clientProxy,
                            agentPlatformService: agentPlatformService,
                            service: self)
    }
    
    /// Sets the pusher when enabled and deletes it otherwise. Nothing to update until the device token is known.
    ///
    /// AGENT-PLATFORM (1.0.4): turned off, the Spiral registry follows; turned on, the manager's round registers it. It
    /// holds the service, the client and the platform only weakly: sign-out waits a bounded time, and an update it stopped waiting for must neither keep the session
    /// alive nor use its client afterwards.
    private struct PusherUpdate {
        let isEnabled: Bool
        let identifiers: PusherIdentifiers?
        let configuration: PusherConfiguration?
        let accountSettings: AccountSettings
        weak var clientProxy: ClientProxyProtocol?
        weak var agentPlatformService: AgentPlatformServiceProtocol?
        weak var service: NotificationService?
        
        /// Sign-out started: register nothing.
        private var isTornDown: Bool {
            service?.isTornDown ?? true
        }
        
        /// Sign-out went on without this update: leave the client alone.
        private var isSigningOut: Bool {
            service?.isSigningOut ?? true
        }
        
        func run() async {
            if isEnabled {
                // An update queued before the teardown that runs after it registers nothing. The Spiral registry is
                // registered by the manager's round, which knows the other accounts on the key (`SpiralPushRegistration`).
                guard let configuration, !isTornDown, let clientProxy else { return }
                do {
                    try await clientProxy.setPusher(with: configuration)
                    MXLog.info("Set pusher succeeded")
                } catch {
                    MXLog.error("Setting the pusher failed: \(error)")
                }
            } else {
                // The Spiral registry first: the logout deletes the device's Matrix pushers but not this registration,
                // so a stalled homeserver doesn't use up the time sign-out waits. Its removal needs no token from this
                // launch, as the key registered before is stored with the account; it is left when the pusher's
                // deletion fails too.
                await removeSpiralPushDevices(currentPushkey: identifiers?.pushkey)
                guard let identifiers, !isSigningOut, let clientProxy else { return }
                do {
                    try await clientProxy.deletePusher(with: identifiers)
                    MXLog.info("Delete pusher succeeded")
                } catch {
                    MXLog.error("Deleting the pusher failed: \(error)")
                }
            }
        }
        
        /// AGENT-PLATFORM (1.0.4): take the device off the Spiral push registry, with notifications turned off and at
        /// sign-out (before the token is revoked): this launch's key and the one stored at the last registration, which
        /// is all there is when iOS gave no token this launch. A failure is retried on the next launch with them off.
        private func removeSpiralPushDevices(currentPushkey: String?) async {
            guard let agentPlatformService else { return }
            var pushkeys = [String]()
            for pushkey in [currentPushkey, accountSettings.spiralRegisteredPushkey].compactMap(\.self) where !pushkeys.contains(pushkey) {
                pushkeys.append(pushkey)
            }
            
            for pushkey in pushkeys {
                switch await agentPlatformService.removePushDevice(pushkey: pushkey) {
                case .success:
                    MXLog.info("Spiral push device removed")
                    // Not after sign-out went on: its reset cleared the key, and the same account signed in again may
                    // have stored it since.
                    if !isSigningOut, accountSettings.spiralRegisteredPushkey == pushkey {
                        accountSettings.spiralRegisteredPushkey = nil
                    }
                case .failure(let error):
                    MXLog.error("Spiral push device removal failed: \(error)")
                }
            }
        }
    }
    
    /// AGENT-PLATFORM (1.0.4, 1.0.5): how a Spiral registration treats the push key's other owners.
    private enum SpiralPushKeyUse {
        /// Without `append`: the key is taken from every other owner, and the account becomes its taker.
        case take
        /// With `append` and the account's own secret as the taker's: the key's taker refreshes its row, and the other
        /// owners keep theirs. The backend refuses it (409) when the account is no longer the taker.
        case refreshAsTaker
        /// With `append` and the round's taker's `client_secret`: beside the key's other owners.
        case append(takerClientSecret: String)
    }
    
    /// AGENT-PLATFORM (Brief 0043, ADR-0057; 1.0.4): mirror the device into the Spiral push registry so the
    /// orchestrator can notify this device directly (no Matrix carrier event), with the account's secret, which its
    /// pushes carry back as `cs`. Best-effort — the hub/SSE reconciles when a push is lost. Like `PusherUpdate` it
    /// holds the service and the platform weakly.
    private struct SpiralPushRegistration {
        let pushkey: String
        let appID: String
        let clientSecret: String
        let keyUse: SpiralPushKeyUse
        let accountSettings: AccountSettings
        weak var agentPlatformService: AgentPlatformServiceProtocol?
        weak var service: NotificationService?
        
        func run() async -> SpiralPushRegistrationOutcome {
            // A sign-out that started meanwhile gets no registration, and no key written back into the signed-out
            // account's settings.
            guard let service, !service.isTornDown, service.isEnabled, let agentPlatformService else { return .skipped }
            // A new key (iOS gave a new token): the account's row on the old one comes off first, an append that landed
            // there while the token changed included. Best-effort: a failure leaves it on a key no phone has.
            if let previousPushkey = accountSettings.spiralRegisteredPushkey, previousPushkey != pushkey {
                switch await agentPlatformService.removePushDevice(pushkey: previousPushkey) {
                case .success:
                    MXLog.info("Spiral push device on the previous key removed")
                case .failure(let error):
                    MXLog.error("Spiral push device removal on the previous key failed: \(error)")
                }
                guard !service.isTornDown, service.isEnabled else { return .skipped }
            }
            // Stored before the call, so a registration whose answer is lost is still removed.
            accountSettings.spiralRegisteredPushkey = pushkey
            // The taker's secret makes it an `append`, which keeps the key's other owners.
            let takerClientSecret: String? = switch keyUse {
            case .take: nil
            case .refreshAsTaker: clientSecret
            case .append(let takerClientSecret): takerClientSecret
            }
            switch await agentPlatformService.registerPushDevice(pushkey: pushkey, appID: appID, clientSecret: clientSecret, takerClientSecret: takerClientSecret) {
            case .success:
                switch keyUse {
                case .take: MXLog.info("Spiral push device registered, taking the key")
                case .refreshAsTaker: MXLog.info("Spiral push device registered as the key's taker, beside the other accounts")
                case .append: MXLog.info("Spiral push device registered beside the other accounts")
                }
                return .registered(clientSecret: clientSecret)
            case .failure(.pushKeyConflict(let type)):
                MXLog.error("Spiral push device registration refused: \(type)")
                return .conflict
            case .failure(let error) where Self.isPermanent(error):
                MXLog.error("Spiral push device registration refused for good: \(error)")
                return .refused
            case .failure(let error):
                MXLog.error("Spiral push device registration failed: \(error)")
                return .failed
            }
        }
        
        /// A 4xx that a retry can't change (400, 403, 415, 422). Not a 429 (`serverError(429)`, undocumented here), a 401,
        /// which can outlast the token's refresh, or a 404, which is also what a deploy answers.
        private static func isPermanent(_ error: AgentPlatformError) -> Bool {
            switch error {
            case .validation, .forbidden: true
            default: false
            }
        }
    }
    
    /// Recompute the app icon badge from what the user would actually see in
    /// the room list.
    ///
    /// AGENT-PLATFORM. The badge had exactly two writers — the NSE, which
    /// copied the homeserver's push count on every notification, and logout,
    /// which zeroed it. Nothing recomputed it when the truth changed: reading
    /// every room left the number sitting there until the *next* push
    /// happened to carry a different one. Verified on a device: the server's
    /// count for the account was 0 while the icon showed 1, and minutes
    /// earlier it had been the reverse.
    ///
    /// The server's number is also not the same quantity the UI shows. In an
    /// encrypted room the homeserver can only match the blanket "encrypted
    /// event" push rule, so it counts events the client deliberately hides —
    /// call notices, agent control flips, reactions — while the room list
    /// counts only what it renders. Deriving from `RoomSummary` here means
    /// the badge reads the same counters as the dots, though it counts only
    /// rooms that matter (`countsTowardsBadge`, decision 256). (Upstream 26.10
    /// publishes the SDK's `totalUnreadNotifications`, the server's number.)
    private static func attentionCount(in rooms: [RoomSummary], accountSettings: AccountSettings) -> Int {
        let seenInvites = accountSettings.seenInvites
        return rooms.filter { $0.countsTowardsBadge(seenInvites: seenInvites) }.count // AGENT-PLATFORM: badge (decision 256)
    }
    
    private func pusherConfiguration(for identifiers: PusherIdentifiers) throws -> PusherConfiguration {
        let defaultPayload = APNSPayload(aps: APSInfo(mutableContent: 1,
                                                      alert: APSAlert(locKey: "Notification",
                                                                      locArgs: [])),
                                         pusherNotificationClientIdentifier: clientProxy.pusherNotificationClientIdentifier)
        
        return try PusherConfiguration(identifiers: identifiers,
                                       kind: .http(data: .init(url: userSettings.app.pushGatewayNotifyEndpoint.absoluteString,
                                                               format: .eventIdOnly,
                                                               defaultPayload: defaultPayload.toJsonString())),
                                       appDisplayName: "\(InfoPlistReader.main.bundleDisplayName) (iOS)",
                                       deviceDisplayName: UIDevice.current.name,
                                       profileTag: nil,
                                       lang: Bundle.app.preferredLocalizations.first ?? "en",
                                       // Otherwise accounts on the same homeserver delete each other's pusher.
                                       // AGENT-PLATFORM (1.0.4, multi-account Q9): always, multi-account is the only path.
                                       append: true)
    }
}
