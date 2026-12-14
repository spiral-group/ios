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
         isApplicationActive: @escaping () -> Bool = { UIApplication.shared.applicationState == .active }) {
        self.notificationCenter = notificationCenter
        self.appSettings = appSettings
        self.spiralPushRetryPause = spiralPushRetryPause
        self.isApplicationActive = isApplicationActive
        super.init()
        
        didBecomeActive
            .sink { [weak self] in
                guard let self, needsSpiralPushRetry else { return }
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

        // AGENT-PLATFORM: Brief 0041 C6 — the verification family was the
        // only marker category NOT registered (tap-only by design — strict
        // SAS forbids inline decisions, DECISIONS S157.a — but the category
        // must still be known to the system so its default-tap routing and
        // future thread grouping behave like its two siblings).
        let verificationCategory = UNNotificationCategory(identifier: NotificationConstants.Category.verification,
                                                          actions: [],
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

        notificationCenter.setNotificationCategories([messageCategory, inviteCategory, approvalCategory, verificationCategory, blockRequestCategory,
                                                      approvalNoticeCategory])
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
    /// notifications are on, one after another, in the order of their user ids, so the same account goes first at
    /// every launch. The first registers without `append`, taking the key from everyone else (strangers and accounts
    /// signed out offline included); the others append beside it, with the taker's secret (decision of 2026-12-01).
    /// Runs at each token, and whenever the accounts on the key change: an account added, one removed, one's
    /// notifications turned on. It is the only path that registers with Spiral.
    private func registerSpiralPushDevices() {
        guard deviceToken != nil, !isSpiralPushRoundQueued else { return }
        isSpiralPushRoundQueued = true
        let previousRound = spiralPushRound
        spiralPushRound = Task { [weak self] in
            await previousRound?.value
            await self?.runSpiralPushRound()
        }
    }
    
    /// Each platform (`spiralPushRegistryURL`) has its own registry, so each has its own taker: the first of its
    /// accounts whose registration went through. One that failed, was refused or sent nothing leaves the key to the
    /// next; the retry puts the order back. Every `append` after the take carries the taker's `client_secret` as
    /// `taker_client_secret`, so a stranger who learned the key can't append to it.
    ///
    /// A 409 to an `append` (another owner holds its secret, the key has its ten owners, or its taker is no longer the
    /// one whose secret it carries) redoes the round once, which takes the key back first; then it stops whatever the
    /// answer. A failure worth retrying (`.failed`, `.secretUnreadable`) in the last attempt, or a 409 that ends it
    /// (the accounts after it are left without a row), is retried at the app's next activation, and once after
    /// `spiralPushRetryPause` while the app is active; never in a loop. A permanent refusal waits for the next launch.
    private func runSpiralPushRound() async {
        isSpiralPushRoundQueued = false
        isSpiralPushRoundRunning = true
        defer { isSpiralPushRoundRunning = false }
        var hasTransientFailure = false
        var endsRefused = false
        for attempt in 1...2 {
            let services = services.values.filter(\.isEnabled).sorted { $0.userID < $1.userID }
            var outcome = SpiralPushRegistrationOutcome.skipped
            // Each registry's taker in this attempt, by its `client_secret`.
            var takerClientSecrets = [URL: String]()
            // The last attempt decides: a failure the redo got past isn't retried.
            hasTransientFailure = false
            for service in services {
                let registry = service.spiralPushRegistryURL
                let takerClientSecret = takerClientSecrets[registry]
                outcome = await service.registerSpiralPushDevice(takerClientSecret: takerClientSecret)
                switch outcome {
                case .registered(let clientSecret):
                    if takerClientSecret == nil {
                        takerClientSecrets[registry] = clientSecret
                    }
                case .failed, .secretUnreadable: hasTransientFailure = true
                case .conflict, .refused, .skipped: break
                }
                if outcome == .conflict { break }
            }
            endsRefused = outcome == .conflict
            guard endsRefused else { break }
            MXLog.error(attempt == 1 ? "A Spiral push registration was refused, registering the accounts again." : "A Spiral push registration was refused again, stopping.")
        }
        // The last account signed out meanwhile: nothing is left to retry (`remove(userID:)` reset it).
        guard !services.isEmpty else { return }
        scheduleSpiralPushRetry(afterFailure: hasTransientFailure || endsRefused)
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
