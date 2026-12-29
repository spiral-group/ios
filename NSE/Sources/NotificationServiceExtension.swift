//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
@preconcurrency import KeychainAccess // AGENT-PLATFORM (1.0.4): a push secret's read error carries its `OSStatus`
import MatrixRustSDK
import Synchronization
@preconcurrency import UserNotifications

// The lifecycle of the NSE looks something like the following:
//  1)  App receives notification
//  2)  System creates an instance of the extension class
//      and calls `didReceive` in the background
//  3)  Extension processes messages / displays whatever
//      notifications it needs to
//  4)  Extension notifies its work is complete by calling
//      the contentHandler
//  5)  If the extension takes too long to perform its work
//      (more than 30s), it will be notified and immediately
//      terminated
//
// Note that the NSE does *not* always spawn a new process to
// handle a new notification. `didReceive` could be called twice for
// the same process, and it may or may not be called on the same
// instance of `NotificationService` as a previous notification.

final nonisolated class NotificationServiceExtension: UNNotificationServiceExtension {
    let actor: NotificationServiceExtensionActor
    
    override init() {
        actor = NotificationServiceExtensionActor()
        super.init()
    }
    
    /// This wouldn't be allowed normally because we added `@Sendable` to the contentHandler which is not by default, however there's nothing we can do about it
    /// since the `UNNotificationServiceExtension` does not support swift 6 concurency yet, so we need to use the `@preconcurrency import` to suppress
    /// this error, and then we handle all the concurrency logic inside the actor that the NSE delegates all the logic to.
    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping @Sendable (UNNotificationContent) -> Void) {
        let actor = actor
        Task { await actor.handle(request, withContentHandler: contentHandler) }
    }
    
    override func serviceExtensionTimeWillExpire() {
        actor.serviceExtensionTimeWillExpire()
    }
}

actor NotificationServiceExtensionActor {
    // AGENT-PLATFORM: derive notification ID from the base bundle identifier
    // (read at runtime from Info.plist) instead of hard-coding the upstream
    // io.element.elementx domain. Marker preserved so an upstream sync that
    // touches this line surfaces immediately.
    static let receivedWhileOfflineNotificationID = "\(InfoPlistReader.main.baseBundleIdentifier).receivedWhileOfflineNotification"
    
    /// Process-wide target configuration, `Mutex`-protected so it can be read/written from any
    /// thread (in particular, from the actor's synchronous `init` without spawning a Task).
    private static let targetConfiguration = Mutex<Target.ConfigurationResult?>(nil)
    
    @MainActor
    private static var hasHandledFirstNotificationSinceBoot = false
    
    private static let firstNotificationThreshold: TimeInterval = 15 * 60
    
    private let appSettings: AppSettings
    private let appHooks: AppHooks
    
    /// This is nonisolated just because the expire function needs to be served ASAP so we should not call it from  a Task, however this is
    /// always written and read in the actor isolated context, and only read nonisolated in `serviceExtensionTimeWillExpire` function
    /// which is an acceptable compromise since it's a failure state, and the race condition will not make it worse and present a partial notification regardless.
    private nonisolated(unsafe) var notificationHandler: NotificationHandler?
    /// AGENT-PLATFORM: feed (Brief 0082): the Spiral pushes still being named, answered on expiry.
    private let spiralPushDeliveries = Mutex<[SpiralPushDelivery]>([])
    private let keychainController = KeychainController(service: .sessions,
                                                        accessGroup: InfoPlistReader.main.keychainAccessGroupIdentifier)
    
    deinit {
        ExtensionLogger.logMemory(with: tag)
        MXLog.info("\(tag) deinit")
    }
    
    init() {
        guard let userDefaults = TrackedUserDefaults(suiteName: AppSettings.suiteName) else {
            fatalError("Catastrophic error retrieving user defaults for \(AppSettings.suiteName)")
        }
        appSettings = AppSettings(store: userDefaults)
        
        appHooks = AppHooks()
        appHooks.setUp()
        
        // If the device is still locked then we can't write to the app group container and
        // the target configuration will fail. We could call exit(0) here, however with the
        // notification filtering entitlement that results in the notification being discarded
        // so we need to wait for the delegate method to be called and bail out there instead.
        // The `Mutex` guarantees `Target.nse.configure(...)` runs at most once per process even
        // under concurrent NSE instance creation.
        if !BootDetectionManager.isDeviceLockedAfterReboot(containerURL: URL.appGroupContainerDirectory) {
            Self.targetConfiguration.withLock { state in
                guard state == nil else { return }
                state = Target.nse.configure(logLevel: appSettings.logLevel,
                                             traceLogPacks: appSettings.traceLogPacks,
                                             sentryURL: nil,
                                             keychainController: keychainController,
                                             appHooks: appHooks)
            }
        }
    }
    
    func handle(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping @Sendable (UNNotificationContent) -> Void) async { // AGENT-PLATFORM: feed (Brief 0082)
        let pushStart = ContinuousClock.now // AGENT-PLATFORM: feed (Brief 0082)
        // If we skipped configuring the target it means we can't write to the app group, so we're unlikely to
        // be able to create a session (and even if we could, we would be missing the lightweightTokioRuntime).
        // Additionally, APNs servers only store the most recent notification when the device is powered off.
        // So lets a) skip processing the notification and b) deliver a special "offline" notification as a workaround.
        guard Self.targetConfiguration.withLock({ $0 != nil }) else {
            // MXLog isn't configured:
            // swiftlint:disable:next print_deprecation
            print("Device is locked after reboot.")
            
            // AGENT-PLATFORM (1.0.4): before the first unlock the keychain is locked too, so a Spiral push here can't
            // be matched to an account by its `cs`, nor dropped as a stranger's. It shows as upstream's fallback does:
            // the first as the "received while offline" notice, later ones with the generic alert they came with,
            // never with their content.
            if await Self.hasHandledFirstNotificationSinceBoot {
                return contentHandler(request.content)
            } else {
                await MainActor.run { Self.hasHandledFirstNotificationSinceBoot = true }
                deliverReceivedWhileOfflineNotification()
                return contentHandler(.init())
            }
        }
        
        // Make sure the target's configuration is kept up-to-date across runs.
        Self.targetConfiguration.withLock { $0?.context.update() }
        
        guard await !shouldDeliverReceivedWhileOfflineNotification() else {
            MXLog.info("Device is unlocked but may have missed notifications while offline.")
            deliverReceivedWhileOfflineNotification()
            return contentHandler(.init())
        }
        
        // AGENT-PLATFORM (Brief 0043, ADR-0057): Spiral direct pushes
        // carry NO Matrix event — the orchestrator POSTed sygnal with
        // {spiral: {kind, id}}. Build the localized content right here
        // (device locale) and skip the whole SDK path; tap / inline
        // actions route via the userInfo keys and categories
        // `SpiralPushContentBuilder` sets.
        if let subject = SpiralPushContentBuilder.extractSubject(from: request.content.userInfo) {
            let signedInUserIDs = keychainController.restorationTokens().map(\.userID)
            // AGENT-PLATFORM (1.0.4): the push is for the account whose secret is its `cs`; anyone else's, or one with
            // notifications off, is shown to nobody.
            let receiverID: String
            switch SpiralPushContentBuilder.delivery(forPushWith: request.content.userInfo,
                                                     signedInUserIDs: signedInUserIDs,
                                                     storedSessionCount: keychainController.storedRestorationTokenCount(),
                                                     appSettings: appSettings,
                                                     accountForSecret: lookUpSpiralPushSecret) {
            case .show(let matchedUserID):
                receiverID = matchedUserID
            case .discard(let reason):
                logDiscardedSpiralPush(reason)
                return discard(contentHandler: contentHandler)
            }
            // Brief 0078: an approval's push names its escalation tag.
            // AGENT-PLATFORM: feed (Brief 0082), the post; 1.0.4, the account it is for.
            if let content = SpiralPushContentBuilder.build(subject: subject,
                                                            baseContent: request.content,
                                                            receiverID: receiverID) {
                return await deliver(content, for: subject, receiverID: receiverID, startedAt: pushStart, contentHandler: contentHandler) // AGENT-PLATFORM: feed (Brief 0082)
            }
            // The content could not be copied: show it as it came rather
            // than a broken SDK lookup.
            return contentHandler(request.content)
        }

        guard let roomID = request.content.roomID else {
            MXLog.error("Missing roomID, bailing out.")
            return contentHandler(request.content)
        }
        
        guard let eventID = request.content.eventID else {
            MXLog.error("Missing eventID, bailing out.")
            return contentHandler(request.content)
        }
        
        guard let clientID = request.content.pusherNotificationClientIdentifier else {
            MXLog.error("Missing clientID, bailing out.")
            return contentHandler(request.content)
        }
        
        // AGENT-PLATFORM (1.0.4, multi-account iOS-6): a push for an account not signed in here is dropped.
        let allCredentials = keychainController.restorationTokens()
        let credentials: KeychainCredentials
        switch SpiralPushContentBuilder.matrixPushSession(clientID: clientID,
                                                          credentials: allCredentials,
                                                          storedSessionCount: keychainController.storedRestorationTokenCount()) {
        case .signedIn(let matched):
            credentials = matched
        case .notSignedIn:
            MXLog.info("\(tag) Discarding a push: its pusher belongs to no account signed in here.")
            return discard(contentHandler: contentHandler)
        case .unreadable:
            MXLog.error("\(tag) Credentials not found among those read, some couldn't be read: showing the push as it came.")
            return contentHandler(request.content)
        }
        
        // AGENT-PLATFORM (Brief 0083 L1b): no remoteSettingsHook cache to load.
        
        guard let mutableContent = request.content.mutableCopy() as? UNMutableNotificationContent else {
            return contentHandler(request.content)
        }
        
        MXLog.info("\(tag) #########################################")
        
        ExtensionLogger.logMemory(with: tag)
        
        // AGENT-PLATFORM (1.0.5): the log can be mailed to support, so the payload's keys and codes, never its values (the pusher's client secret).
        let payloadKeys = request.content.userInfo.keys.map { "\($0)" }.sorted().joined(separator: ", ")
        MXLog.info("\(tag) Received payload for \(eventID) in \(roomID), keys: \(payloadKeys)")
        
        #warning("We shouldn't call appSettings.userSettings(for:), they must only come from a user session.")
        // Only the receiver's session is restored, so the other accounts' rooms come from what the app saved for them.
        let isRoomJoinedByOtherAccounts = allCredentials.contains { otherCredentials in
            otherCredentials.userID != credentials.userID && appSettings.userSettings(for: otherCredentials.userID).account.nseJoinedRoomIDsSnapshot.contains(roomID)
        }
        MXLog.info("\(tag) Room joined by other accounts: \(isRoomJoinedByOtherAccounts)")
        // AGENT-PLATFORM (1.0.5, Q11): what the other accounts would show, so the prefix never reads the same for two.
        let otherAccountNames = Set(allCredentials.filter { $0.userID != credentials.userID }.map { otherCredentials in
            NotificationContentBuilder.shownAccountName(userID: otherCredentials.userID,
                                                        displayName: appSettings.userSettings(for: otherCredentials.userID).account.nseDisplayNameSnapshot)
        })
        
        do {
            let userSession = try await NSEUserSession(credentials: credentials,
                                                       roomID: roomID,
                                                       clientSessionDelegate: keychainController,
                                                       appSettings: appSettings,
                                                       appHooks: appHooks)
            
            notificationHandler = NotificationHandler(userSession: userSession,
                                                      contentHandler: contentHandler,
                                                      notificationContent: mutableContent,
                                                      isRoomJoinedByOtherAccounts: isRoomJoinedByOtherAccounts,
                                                      otherAccountNames: otherAccountNames,
                                                      tag: tag)
            
            ExtensionLogger.logMemory(with: tag)
            MXLog.info("\(tag) Configured user session")
            
            await notificationHandler?.processEvent(eventID, roomID: roomID)
        } catch {
            // AGENT-PLATFORM (Brief 0066, § 5.83): nothing to show without a
            // session; say so rather than leave iOS to time out. Seen on a
            // simulator with an unreadable store: iOS discarded the unanswered
            // push on its own, but that is iOS's choice, not ours.
            MXLog.error("Failed creating user session with error: \(error), discarding")
            contentHandler(.init())
        }
    }
    
    // AGENT-PLATFORM (1.0.4): a Spiral push nobody here should see (iOS-6: or a Matrix push for an account not signed in
    // here). The NSE carries Apple's filtering entitlement (`com.apple.developer.usernotifications.filtering`,
    // NSE.entitlements), with which iOS shows nothing for empty content: no alert, no sound.
    private func discard(contentHandler: @escaping @Sendable (UNNotificationContent) -> Void) {
        contentHandler(UNNotificationContent())
    }
    
    /// The keychain's lookup of a push's `cs`, logging the error it throws (an `OSStatus`) before the push is dropped.
    private func lookUpSpiralPushSecret(_ secret: String) throws -> String? {
        do {
            return try keychainController.userID(forSpiralPushSecret: secret)
        } catch {
            let status = (error as? KeychainAccess.Status).map { " (OSStatus \($0.rawValue))" } ?? ""
            MXLog.error("\(tag) Couldn't look up a Spiral push's secret: \(error)\(status)")
            throw error
        }
    }
    
    private func logDiscardedSpiralPush(_ reason: SpiralPushContentBuilder.DiscardReason) {
        switch reason {
        case .nobodySignedIn:
            MXLog.info("\(tag) Discarding a Spiral push: no account is signed in.")
        case .unreadableSessions:
            MXLog.error("\(tag) Discarding a Spiral push: sessions or push secrets couldn't be read from the keychain.")
        case .unknownAccount:
            MXLog.info("\(tag) Discarding a Spiral push: its secret belongs to no account signed in here.")
        case .notificationsOff:
            MXLog.info("\(tag) Discarding a Spiral push: its account's notifications are off.")
        case .retiredKind:
            MXLog.info("\(tag) Discarding a Spiral push: what it is about is no longer in the app.")
        }
    }
    
    // AGENT-PLATFORM: feed (Brief 0082): a Spiral push is answered once — with
    // its words, or with the generic ones when iOS ends the extension first.
    private func deliver(_ content: UNNotificationContent,
                         for subject: SpiralPushContentBuilder.Subject,
                         receiverID: String,
                         startedAt pushStart: ContinuousClock.Instant,
                         contentHandler: @escaping @Sendable (UNNotificationContent) -> Void) async {
        let delivery = SpiralPushDelivery(generic: content, contentHandler: contentHandler)
        spiralPushDeliveries.withLock { $0.append(delivery) }
        await delivery.deliver(feedPushContent(content, for: subject, receiverID: receiverID, startedAt: pushStart))
        spiralPushDeliveries.withLock { $0.removeAll { $0 === delivery } }
    }
    
    // AGENT-PLATFORM: feed (Brief 0082): a like, comment or reply push names
    // who and what when the activity entry can be read with the push's account's
    // session token (1.0.4: matched by `cs`), refreshed by the SDK after a `401`;
    // anything else keeps the generic words the builder wrote. The reads end by
    // the push's deadline; a refresh that started is awaited to its end (`FeedPushBudget`).
    private func feedPushContent(_ content: UNNotificationContent,
                                 for subject: SpiralPushContentBuilder.Subject,
                                 receiverID: String,
                                 startedAt pushStart: ContinuousClock.Instant) async -> UNNotificationContent {
        guard subject.feedPostID != nil,
              let credentials = FeedPushActivityReader.credentials(forReceiver: receiverID, among: keychainController.restorationTokens()) else {
            return content
        }
        let session = credentials.restorationToken.session
        let refresher = FeedPushTokenRefresher(credentials: credentials,
                                               clientSessionDelegate: keychainController,
                                               userSettings: appHooks.userSessionHook.configure(appSettings.userSettings(for: credentials.userID),
                                                                                                forHomeserver: session.homeserverUrl),
                                               appHooks: appHooks)
        let reader = FeedPushActivityReader(baseURL: appSettings.agentPlatformBaseURL(forUserID: credentials.userID),
                                            accessToken: session.accessToken,
                                            budget: FeedPushBudget(start: pushStart)) { await refresher.refreshedAccessToken(replacing: $0) }
        return await FeedPushActivityReader.applying(reader.words(for: subject), to: content)
    }
    
    nonisolated func serviceExtensionTimeWillExpire() {
        spiralPushDeliveries.withLock { $0 }.forEach { $0.expire() } // AGENT-PLATFORM: feed (Brief 0082)
        notificationHandler?.handleTimeExpiration()
    }
    
    // MARK: - Boot handling
    
    /// The APNs servers only store the most recent notification when delivery fails. So when the user first boots
    /// their phone we need to use some approximations to decide whether or not the first notification may potentially
    /// represent more than one message. When that appears possible we replace the notification's content with the special
    /// "received while offline" notification as a more prominent prompt for to the user to open the app and check all their chats.
    ///
    /// Note that this only handles the first-boot case. When the SDK is able to compute the unread count, we should start to use the NSE,
    /// remote-notifications (content-available) and background app refreshes to fetch and deliver our notifications as a more robust solution.
    private func shouldDeliverReceivedWhileOfflineNotification() async -> Bool {
        if await Self.hasHandledFirstNotificationSinceBoot {
            // If we've already handled the first notification in this process there's no need to continue.
            return false
        }
        
        await MainActor.run { Self.hasHandledFirstNotificationSinceBoot = true }
        
        guard let currentBootTime = BootDetectionManager.systemBootTime() else {
            // There's not much we can do if the boot time is unknown, so don't show the offline notification.
            return false
        }
        
        guard let lastKnownBootTime = appSettings.lastNotificationBootTime else {
            // Assume a missing boot time indicates a fresh installation…
            // So store the current boot time but let the notification through.
            appSettings.lastNotificationBootTime = currentBootTime
            return false
        }
        
        if abs(lastKnownBootTime - currentBootTime) < 1 {
            return false
        }
        
        // This is the first notification since boot, store the boot time.
        appSettings.lastNotificationBootTime = currentBootTime
        
        // At this point it becomes a trade-off. Once the device has been powered on for a long enough amount
        // of time it is a reasonable assumption that the device has now connected to a network and that any
        // notification is actually new rather than having been sent whilst the device was powered off.
        //
        // Note: We could actually solve this by having Sygnal add a timestamp to the notification payload 🤔
        if Date.now.timeIntervalSince(Date(timeIntervalSince1970: currentBootTime)) > Self.firstNotificationThreshold {
            return false
        } else {
            return true
        }
    }
    
    /// Delivers a generic notification informing the user that they have one or more new messages.
    ///
    /// Note: it is safe to call this method multiple times as it simply replaces any existing instance of the notification
    /// with a fresh copy, meaning it won't queue multiple copies but will still re-play the notification sound.
    private func deliverReceivedWhileOfflineNotification() {
        // This can be called before the target has been configured, so don't log:
        // swiftlint:disable:next print_deprecation
        print("Delivering the 'received while offline' notification.")
        
        let content = UNMutableNotificationContent()
        content.body = L10n.notificationReceivedWhileOfflineIos
        content.sound = NotificationTone.default.notificationSound // Use the default sound as missed notifications could be for any account.
        
        let request = UNNotificationRequest(identifier: Self.receivedWhileOfflineNotificationID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
    
    // MARK: - Logging
    
    private nonisolated var tag: String {
        "[NSE][\(Unmanaged.passUnretained(self).toOpaque())][\(Unmanaged.passUnretained(Thread.current).toOpaque())][\(ProcessInfo.processInfo.processIdentifier)]"
    }
}
