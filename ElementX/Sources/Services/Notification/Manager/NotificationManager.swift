//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import SwiftUI
import UserNotifications

/// Handles the app's notifications: the notification center, the APNs token, the permission and the app badge.
/// Each live account's ``NotificationService`` decides what concerns its account and asks for it through actions.
final class NotificationManager: NSObject, NotificationManagerProtocol {
    private let notificationCenter: UserNotificationCenterProtocol
    private let appSettings: AppSettings
    
    /// The APNs token, kept for the accounts added after it arrived.
    private var deviceToken: Data?
    private var services: [String: NotificationServiceProtocol] = [:]
    private var serviceCancellables: [String: Set<AnyCancellable>] = [:]
    private var cancellables = Set<AnyCancellable>()
    /// AGENT-PLATFORM (1.0.4): the last Spiral registration round queued; each waits for the one before.
    private var spiralPushRound: Task<Void, Never>?
    /// AGENT-PLATFORM (1.0.4): a round is queued and hasn't read the accounts yet, so it covers a later change too.
    private var isSpiralPushRoundQueued = false
    /// AGENT-PLATFORM (1.0.4): a round is registering the accounts.
    private var isSpiralPushRoundRunning = false
    /// AGENT-PLATFORM (1.0.4): the last round had a registration fail; the app's next activation runs one more.
    private var needsSpiralPushRetry = false
    /// AGENT-PLATFORM (1.0.4): the one retry after a pause has fired, until a round succeeds again.
    private var hasPausedSpiralPushRetry = false
    /// AGENT-PLATFORM (1.0.4): the pause the last failed round started; a newer one, or a success, cancels it.
    private var pausedSpiralPushRetry: Task<Void, Never>?
    private let spiralPushRetryPause: () async -> Void
    private let isApplicationActive: () -> Bool
    /// AGENT-PLATFORM (1.0.5): reads the Spiral push secret of an account signed in on the phone, without making one,
    /// for a taker not restored yet (`KeychainController.storedSpiralPushSecret(ofSignedInUserID:)`).
    private let storedSpiralPushSecret: (String) -> String?
    /// AGENT-PLATFORM (1.0.5): each registry's known taker's refreshes that failed or sent nothing in a row, in this
    /// launch. At `maxSpiralPushKeeperFailures` the phone forgets that taker and the round takes the key. Kept in
    /// memory only, so a relaunch gives a failing taker three more tries (an accepted trade-off: each try ends its pass
    /// without taking anybody's row, and is retried at the next activation).
    private var spiralPushKeeperFailures: [String: Int] = [:]
    private let maxSpiralPushKeeperFailures = 3
    
    /// AGENT-PLATFORM (1.0.4): whether a failed Spiral registration is waiting to be retried; for tests.
    var isSpiralPushRetryPending: Bool {
        needsSpiralPushRetry || pausedSpiralPushRetry != nil
    }
    
    /// AGENT-PLATFORM (1.0.4): whether a paused retry is waiting for its pause to end; for tests.
    var isSpiralPushRetryPaused: Bool {
        pausedSpiralPushRetry != nil
    }
    
    private var isAnyAccountEnabled: Bool {
        services.values.contains { $0.isEnabled }
    }
    
    /// AGENT-PLATFORM (1.0.4): `spiralPushRetryPause` (30 s), `didBecomeActive` and `isApplicationActive` pace the retry
    /// of a Spiral registration round that failed; tests set them.
    init(notificationCenter: UserNotificationCenterProtocol,
         appSettings: AppSettings,
         spiralPushRetryPause: @escaping () async -> Void = { try? await Task.sleep(for: .seconds(30)) },
         didBecomeActive: AnyPublisher<Void, Never> = NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
             .map { _ in }
             .eraseToAnyPublisher(),
         isApplicationActive: @escaping () -> Bool = { UIApplication.shared.applicationState == .active },
         storedSpiralPushSecret: @escaping (String) -> String? = { _ in nil }) { // AGENT-PLATFORM (1.0.5)
        self.notificationCenter = notificationCenter
        self.appSettings = appSettings
        self.spiralPushRetryPause = spiralPushRetryPause
        self.isApplicationActive = isApplicationActive
        self.storedSpiralPushSecret = storedSpiralPushSecret
        super.init()
        
        didBecomeActive
            .sink { [weak self] in
                guard let self else { return }
                registerIfAllowedInTheSystemSettings()
                guard needsSpiralPushRetry else { return }
                MXLog.info("Registering the accounts with Spiral again after a failed registration.")
                registerSpiralPushDevices()
            }
            .store(in: &cancellables)
    }
    
    // MARK: NotificationManagerProtocol
    
    weak var delegate: NotificationManagerDelegate?
    
    func start() {
        let replyAction = UNTextInputNotificationAction(identifier: NotificationConstants.Action.inlineReply,
                                                        title: L10n.actionQuickReply,
                                                        options: [])
        let messageCategory = UNNotificationCategory(identifier: NotificationConstants.Category.message,
                                                     actions: [replyAction],
                                                     intentIdentifiers: [],
                                                     options: [])
        
        let inviteCategory = UNNotificationCategory(identifier: NotificationConstants.Category.invite,
                                                    actions: [],
                                                    intentIdentifiers: [],
                                                    options: [])

        // AGENT-PLATFORM: an approval's push. A tap opens the card;
        // the inline Approve / Reject run in the main app's
        // background-launched process (no NSE, no background
        // URLSession — see LEARNING.md L154-4 for the rationale).
        //
        // `.authenticationRequired`: device must be unlocked before
        // the action body runs, even if the user has actions
        // visible on the lock screen. The button itself shows up
        // pre-unlock; tapping it defers execution until Face ID /
        // passcode succeeds. Matches Element Classic's choice
        // (`PushNotificationService.m:54`) for write-mutating
        // actions.
        //
        // `.destructive`: red colour treatment for Reject only.
        let approveAction = UNNotificationAction(identifier: NotificationConstants.Action.approvalApprove,
                                                 title: UntranslatedL10n.actionApprovalApprove,
                                                 options: [.authenticationRequired])
        let rejectAction = UNNotificationAction(identifier: NotificationConstants.Action.approvalReject,
                                                title: UntranslatedL10n.actionApprovalReject,
                                                options: [.authenticationRequired, .destructive])
        let approvalCategory = UNNotificationCategory(identifier: NotificationConstants.Category.approval,
                                                      actions: [approveAction, rejectAction],
                                                      intentIdentifiers: [],
                                                      options: [])

        // AGENT-PLATFORM: operator question 88 — a request to block someone
        // is tap-to-review only: the card says whom it blocks before the
        // owner decides, so the lock screen offers no Approve or Reject.
        let blockRequestCategory = UNNotificationCategory(identifier: NotificationConstants.Category.blockRequest,
                                                          actions: [],
                                                          intentIdentifiers: [],
                                                          options: [])

        // AGENT-PLATFORM: defect 8 a, d (AD48, AD49) — the notice a lock-screen
        // decision leaves when it may not have gone or its message wasn't
        // sent. Tap-only: nothing sends a decision again.
        let approvalNoticeCategory = UNNotificationCategory(identifier: NotificationConstants.Category.approvalNotice,
                                                            actions: [],
                                                            intentIdentifiers: [],
                                                            options: [])

        notificationCenter.setNotificationCategories([messageCategory, inviteCategory, approvalCategory, blockRequestCategory, approvalNoticeCategory])
        notificationCenter.delegate = self
        
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.removeReceivedWhileOfflineNotification()
            }
            .store(in: &cancellables)
        
        Task {
            let settings = await notificationCenter.notificationSettings()
            MXLog.info("Notification sound enabled: \(settings.soundSetting == .enabled)")
        }
    }
    
    func register(with deviceToken: Data) async {
        self.deviceToken = deviceToken
        for service in services.values {
            await service.register(deviceToken: deviceToken)
        }
        registerSpiralPushDevices() // AGENT-PLATFORM (1.0.4)
    }
    
    // AGENT-PLATFORM (1.0.5)
    func updateRegistrations() async {
        guard let deviceToken else { return } // A token that comes later registers, or takes off, by itself.
        await register(with: deviceToken)
    }
    
    func registrationFailed(with error: Error) {
        MXLog.error("Device token registration failed with error: \(error)")
    }
    
    func showLocalNotification(with title: String, subtitle: String?) async {
        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle {
            content.subtitle = subtitle
        }
        let request = UNNotificationRequest(identifier: ProcessInfo.processInfo.globallyUniqueString,
                                            content: content,
                                            trigger: nil)
        do {
            try await notificationCenter.add(request)
            MXLog.info("Show local notification succeeded")
        } catch {
            MXLog.error("Show local notification failed: \(error)")
        }
    }
    
    func add(_ service: NotificationServiceProtocol) {
        let userID = service.userID
        services[userID] = service
        serviceCancellables[userID] = [
            service.actionsPublisher.sink { [weak self] action in
                self?.process(action, from: userID)
            },
            service.badgeCountPublisher.sink { [weak self] _ in
                self?.updateAppBadgeCount()
            }
        ]
        
        if let deviceToken {
            Task {
                await service.register(deviceToken: deviceToken)
                registerSpiralPushDevices() // AGENT-PLATFORM (1.0.4): one more account on the key.
            }
        } else {
            registerForRemoteNotificationsIfAuthorized()
        }
    }
    
    func remove(userID: String) {
        serviceCancellables[userID] = nil
        // AGENT-PLATFORM (1.0.5): the phone keeps no taker that isn't one of its accounts, also one whose restore
        // failed before it was added.
        appSettings.spiralPushTakers = appSettings.spiralPushTakers.filter { $0.value.userID != userID }
        spiralPushKeeperFailures = spiralPushKeeperFailures.filter { appSettings.spiralPushTakers[$0.key] != nil }
        guard services.removeValue(forKey: userID) != nil else { return }
        
        if services.isEmpty {
            // Signing out of the last account unregisters from APNs, so the next account registers again.
            deviceToken = nil
            // AGENT-PLATFORM (1.0.4): nothing left to retry; the next account starts afresh.
            resetSpiralPushRetry()
        } else {
            updateAppBadgeCount()
            // AGENT-PLATFORM (1.0.4): the account that took the key may be the one gone; the next one takes it now.
            registerSpiralPushDevices()
        }
    }
    
    func reset() {
        appSettings.lastKnownBadgeCount = 0
        Task {
            do {
                try await notificationCenter.setBadgeCount(0)
            } catch {
                MXLog.error("Failed resetting the app badge count with error: \(error)")
            }
        }
        delegate?.unregisterForRemoteNotifications()
    }
    
    // MARK: - Private
    
    private func process(_ action: NotificationServiceAction, from userID: String) {
        switch action {
        case .removeDeliveredNotifications(let isIncluded):
            Task { await removeDeliveredNotifications(of: userID, where: isIncluded) }
        case .requestAuthorization:
            requestAuthorization()
        case .registerSpiralPushDevices:
            registerSpiralPushDevices()
        }
    }
    
    /// AGENT-PLATFORM (1.0.4 multi-account, option B of 2026-11-29; backend `docs/API.md` § "Push devices: `append`"):
    /// the accounts share the APNs key in the Spiral push registry. Each round registers every account whose
    /// notifications are on, one after another. The key's taker (the account whose registration last went through
    /// without `append`) holds the secret every `append` to the key carries as `taker_client_secret` (decision of
    /// 2026-12-01). Since 1.0.5 a round keeps the key: its known taker refreshes it with `append`, and only a 409 takes
    /// it, so a round cut short leaves every account's row where it was. Runs at each token, and whenever the accounts
    /// on the key change: an account added, one removed, one's notifications turned on. It is the only path that
    /// registers with Spiral.
    private func registerSpiralPushDevices() {
        guard deviceToken != nil, !isSpiralPushRoundQueued else { return }
        isSpiralPushRoundQueued = true
        let previousRound = spiralPushRound
        spiralPushRound = Task { [weak self] in
            await previousRound?.value
            await self?.runSpiralPushRound()
        }
    }
    
    /// Each platform (`spiralPushRegistryURL`) has its own registry, so its accounts are registered on their own, one
    /// registry after another. A failure worth retrying (`.failed`, `.secretUnreadable`) in a registry's last pass, or a
    /// 409 that ends it (the accounts after it are left without a row), is retried at the app's next activation, and
    /// once after `spiralPushRetryPause` while the app is active; never in a loop. A permanent refusal waits for the
    /// next launch.
    private func runSpiralPushRound() async {
        isSpiralPushRoundQueued = false
        isSpiralPushRoundRunning = true
        defer { isSpiralPushRoundRunning = false }
        let pushkey = deviceToken?.base64EncodedString()
        let services = services.values.filter(\.isEnabled).sorted { $0.userID < $1.userID }
        var registries = [URL]()
        for service in services where !registries.contains(service.spiralPushRegistryURL) {
            registries.append(service.spiralPushRegistryURL)
        }
        var needsRetry = false
        for registry in registries {
            let registryServices = services.filter { $0.spiralPushRegistryURL == registry }
            if await !registerSpiralPushDevices(of: registryServices, on: registry, pushkey: pushkey) {
                needsRetry = true
            }
        }
        // The last account signed out meanwhile: nothing is left to retry (`remove(userID:)` reset it).
        guard !self.services.isEmpty else { return }
        scheduleSpiralPushRetry(afterFailure: needsRetry)
    }
    
    /// One registry's accounts, in the order of their user ids after the known taker. The first pass keeps the key
    /// when the phone knows its taker; a 409 (another owner holds a secret, the key has its ten owners, or its taker
    /// is no longer the one whose secret it carries) redoes the registry once, taking the key first: that take makes
    /// it the taker again, clearing strangers' and signed-out accounts' rows. Then it stops whatever the answer.
    /// Returns whether every account registered as well as it could, so nothing needs retrying.
    private func registerSpiralPushDevices(of services: [NotificationServiceProtocol], on registry: URL, pushkey: String?) async -> Bool {
        let start = spiralPushPassStart(of: services, on: registry, pushkey: pushkey)
        for attempt in 1...2 {
            switch await runSpiralPushPass(services, from: attempt == 1 ? start : .take, on: registry, pushkey: pushkey) {
            case .done(let hasTransientFailure):
                // The last pass decides: a failure the redo got past isn't retried.
                return !hasTransientFailure
            case .conflict:
                MXLog.error(attempt == 1 ? "A Spiral push registration was refused, taking the key and registering the accounts again." : "A Spiral push registration was refused again, stopping.")
            }
        }
        return false
    }
    
    /// How a registry's first pass starts.
    private enum SpiralPushPassStart {
        /// Nobody known holds the key: the first account whose registration goes through takes it.
        case take
        /// The known taker refreshes the key first, the others append beside it.
        case keptBy(NotificationServiceProtocol)
        /// The known taker is signed in but not restored yet (accounts are restored one at a time): the others append
        /// with its secret, read from the keychain, and its own round follows when it is added.
        case besideTakerNotRestored(takerClientSecret: String)
        
        var isBesideTakerNotRestored: Bool {
            if case .besideTakerNotRestored = self { true } else { false }
        }
    }
    
    /// The take is kept for a taker that signed out (`remove(userID:)` forgets it), turned its notifications off (its
    /// row came off with them), or whose refreshes kept failing; a 409 to the pass forgets it too.
    ///
    /// The record names the key of the round that wrote it. A token that changes while a round runs can leave it
    /// naming the other key: the next round then meets one 409 and takes the key, as for any stale record.
    private func spiralPushPassStart(of services: [NotificationServiceProtocol], on registry: URL, pushkey: String?) -> SpiralPushPassStart {
        guard let pushkey, let taker = appSettings.spiralPushTakers[registry.absoluteString], taker.pushkey == pushkey else {
            return .take
        }
        if let keeper = services.first(where: { $0.userID == taker.userID }) {
            return .keptBy(keeper)
        }
        // On the phone, but with its notifications off.
        guard self.services[taker.userID] == nil else { return .take }
        // Not restored yet: only while it is still signed in on the phone (its restoration token is there).
        guard let takerClientSecret = storedSpiralPushSecret(taker.userID) else { return .take }
        MXLog.info("The Spiral push key's taker isn't restored yet, appending beside it.")
        return .besideTakerNotRestored(takerClientSecret: takerClientSecret)
    }
    
    private enum SpiralPushPassResult {
        case done(hasTransientFailure: Bool)
        /// A registration was refused with a 409; the accounts after it weren't registered.
        case conflict
    }
    
    /// Registers `services` once. With a keeper, the known taker, it goes first and refreshes the key with `append`,
    /// and the others append beside it with its secret: nobody's row comes off. Beside a taker not restored yet, they
    /// all append with its secret. Otherwise, or when the keeper was refused for good or its secret can't be read, the
    /// first account whose registration goes through takes the key, and the ones after it append. A keeper whose
    /// refresh failed or sent nothing (the network, a 5xx, its token not there yet) ends the pass, to be retried: its
    /// row is still on the key, so no other account takes the key from it and from the others meanwhile. After
    /// `maxSpiralPushKeeperFailures` such passes in a row it is forgotten, and the next account takes the key.
    private func runSpiralPushPass(_ services: [NotificationServiceProtocol],
                                   from start: SpiralPushPassStart,
                                   on registry: URL,
                                   pushkey: String?) async -> SpiralPushPassResult {
        var ordered = services
        var keeper: NotificationServiceProtocol?
        var takerClientSecret: String?
        switch start {
        case .take:
            break
        case .keptBy(let knownTaker):
            keeper = knownTaker
            ordered.removeAll { $0.userID == knownTaker.userID }
            ordered.insert(knownTaker, at: 0)
        case .besideTakerNotRestored(let secret):
            takerClientSecret = secret
        }
        var hasTransientFailure = false
        for (index, service) in ordered.enumerated() {
            let isKeeping = index == 0 && keeper != nil
            let outcome: SpiralPushRegistrationOutcome
            if let takerClientSecret {
                outcome = await service.registerSpiralPushDevice(takerClientSecret: takerClientSecret)
            } else if isKeeping {
                outcome = await service.registerSpiralPushDeviceAsTaker()
            } else {
                outcome = await service.registerSpiralPushDevice(takerClientSecret: nil)
            }
            switch outcome {
            case .registered(let clientSecret):
                if takerClientSecret == nil {
                    takerClientSecret = clientSecret
                    // Not for an account signed out meanwhile (`remove(userID:)`).
                    if let pushkey, self.services[service.userID] != nil {
                        rememberSpiralPushTaker(SpiralPushTaker(userID: service.userID, pushkey: pushkey), on: registry)
                    }
                }
            case .conflict:
                if keeper != nil || start.isBesideTakerNotRestored {
                    MXLog.info("The phone's taker of the Spiral push key no longer holds it.")
                    forgetSpiralPushTaker(on: registry)
                }
                return .conflict
            case .failed where isKeeping, .skipped where isKeeping:
                hasTransientFailure = true
                let failures = spiralPushKeeperFailures[registry.absoluteString, default: 0] + 1
                guard failures >= maxSpiralPushKeeperFailures else {
                    spiralPushKeeperFailures[registry.absoluteString] = failures
                    return .done(hasTransientFailure: true)
                }
                // An accepted trade-off: the take removes the failing taker's row too, until the retry at the next
                // activation appends it beside the new taker.
                MXLog.error("The Spiral push key's taker failed \(failures) times in a row, the next account takes the key.")
                forgetSpiralPushTaker(on: registry)
            case .secretUnreadable where isKeeping:
                // It can't prove it holds the key: the next account takes it, as when no taker is known.
                hasTransientFailure = true
                forgetSpiralPushTaker(on: registry)
            case .failed, .secretUnreadable:
                hasTransientFailure = true
            case .refused, .skipped:
                break
            }
        }
        return .done(hasTransientFailure: hasTransientFailure)
    }
    
    private func rememberSpiralPushTaker(_ taker: SpiralPushTaker, on registry: URL) {
        appSettings.spiralPushTakers[registry.absoluteString] = taker
        spiralPushKeeperFailures[registry.absoluteString] = nil
    }
    
    private func forgetSpiralPushTaker(on registry: URL) {
        appSettings.spiralPushTakers[registry.absoluteString] = nil
        spiralPushKeeperFailures[registry.absoluteString] = nil
    }
    
    /// The paused retry is spent only when its round starts: a wake in the background, or one while another round is
    /// queued or on its way, leaves it for that round's end to arm again.
    private func scheduleSpiralPushRetry(afterFailure hasFailure: Bool) {
        pausedSpiralPushRetry?.cancel()
        pausedSpiralPushRetry = nil
        needsSpiralPushRetry = hasFailure
        guard hasFailure else {
            hasPausedSpiralPushRetry = false
            return
        }
        guard !hasPausedSpiralPushRetry else { return }
        pausedSpiralPushRetry = Task { [weak self, spiralPushRetryPause] in
            await spiralPushRetryPause()
            guard !Task.isCancelled, let self else { return }
            pausedSpiralPushRetry = nil
            guard needsSpiralPushRetry, isApplicationActive(), !isSpiralPushRoundQueued, !isSpiralPushRoundRunning else { return }
            hasPausedSpiralPushRetry = true
            MXLog.info("Registering the accounts with Spiral again after a pause.")
            registerSpiralPushDevices()
        }
    }
    
    private func resetSpiralPushRetry() {
        pausedSpiralPushRetry?.cancel()
        pausedSpiralPushRetry = nil
        needsSpiralPushRetry = false
        hasPausedSpiralPushRetry = false
    }
    
    private func requestAuthorization() {
        guard isAnyAccountEnabled else { return }
        Task {
            do {
                let permissionGranted = try await notificationCenter.requestAuthorization(options: [.alert, .sound, .badge])
                MXLog.info("Permission granted: \(permissionGranted)")
                if permissionGranted {
                    delegate?.registerForRemoteNotifications()
                }
            } catch {
                MXLog.error("Request authorization failed: \(error)")
            }
        }
    }
    
    /// Registers again when permission was given before, otherwise the onboarding flow asks for it.
    /// Accounts that are turned off need the token too, to delete any pusher left on their homeserver.
    private func registerForRemoteNotificationsIfAuthorized() {
        Task {
            guard await notificationCenter.authorizationStatus() == .authorized else { return }
            delegate?.registerForRemoteNotifications()
        }
    }
    
    /// AGENT-PLATFORM (1.0.5): registers when the person comes back having allowed notifications in the system's settings,
    /// which tells the app nothing: the switch said on, and no push came until the next launch.
    private func registerIfAllowedInTheSystemSettings() {
        guard deviceToken == nil, !services.isEmpty else { return }
        registerForRemoteNotificationsIfAuthorized()
    }
    
    // AGENT-PLATFORM: not private — the app re-applies it on becoming active (`AppCoordinator`).
    func updateAppBadgeCount() {
        // Signing out of the last account resets the badge.
        guard !services.isEmpty else { return }
        
        let badgeCount = services.values.map(\.badgeCountPublisher.value).reduce(0, +)
        appSettings.lastKnownBadgeCount = badgeCount
        MXLog.debug("Updating app badge count to \(badgeCount)")
        
        Task {
            do {
                try await notificationCenter.setBadgeCount(badgeCount)
            } catch {
                MXLog.error("Failed updating the app badge count with error: \(error)")
            }
        }
    }
    
    private func removeDeliveredNotifications(of userID: String, where isIncluded: (UNNotification) -> Bool) async {
        let identifiers = await notificationCenter.deliveredNotifications()
            // A room can be shared by several accounts. Notifications without a receiver weren't processed by the extension, so any account may clear them.
            .filter { ($0.request.content.receiverID ?? userID) == userID }
            .filter(isIncluded)
            .map(\.request.identifier)
        guard !identifiers.isEmpty else { return }
        
        notificationCenter.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
    
    private func removeReceivedWhileOfflineNotification() {
        notificationCenter.removeDeliveredNotifications(withIdentifiers: [NotificationServiceExtensionActor.receivedWhileOfflineNotificationID])
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension NotificationManager: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        guard let delegate else {
            return [.badge, .sound, .list, .banner]
        }
        
        guard delegate.shouldDisplayInAppNotification(content: notification.request.content) else {
            return []
        }
        
        return [.badge, .sound, .list, .banner]
    }
    
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        switch response.actionIdentifier {
        case NotificationConstants.Action.inlineReply:
            guard let response = response as? UNTextInputNotificationResponse else {
                return
            }
            await delegate?.handleInlineReply(self,
                                              content: response.notification.request.content,
                                              replyText: response.userText)
        // AGENT-PLATFORM: approval action taps land here, in the
        // main app's UNUserNotificationCenterDelegate. The handler
        // runs in the main process even when the app was suspended
        // or not running (iOS background-launches us). See
        // LEARNING.md L154-4 for why we don't need NSE for this.
        case NotificationConstants.Action.approvalApprove:
            await delegate?.handleApprovalAction(self,
                                                 content: response.notification.request.content,
                                                 decision: .approve)
        case NotificationConstants.Action.approvalReject:
            await delegate?.handleApprovalAction(self,
                                                 content: response.notification.request.content,
                                                 decision: .reject)
        case UNNotificationDefaultActionIdentifier:
            await delegate?.notificationTapped(content: response.notification.request.content)
        default:
            break
        }
    }
}

extension UNUserNotificationCenter: UserNotificationCenterProtocol { }
