//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import UserNotifications

/// What an account's service asks of the `NotificationManager`, which owns the notification center.
enum NotificationServiceAction {
    /// Removes the account's delivered notifications that match.
    case removeDeliveredNotifications(where: (UNNotification) -> Bool)
    case requestAuthorization
    /// AGENT-PLATFORM (1.0.4): the account's notifications came on, so every account registers with Spiral again.
    case registerSpiralPushDevices
}

/// AGENT-PLATFORM (1.0.4): how an account's Spiral push registration went, for the manager's round.
enum SpiralPushRegistrationOutcome: Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Registered with the account's `clientSecret`: when it took the key, the round's appends carry it.
    case registered(clientSecret: String)
    /// An `append` refused with a 409: the round is done again, once.
    case conflict
    /// A failure worth retrying (the network, a 5xx, a 429, a 401, a 404): the manager runs the round again at the
    /// app's next activation, and once after a pause.
    case failed
    /// The platform refused it for good (400, 403, 415, 422): no retry until the next launch.
    case refused
    /// The keychain couldn't read the account's secret, so nothing was sent; retried as `failed` is.
    case secretUnreadable
    /// Nothing sent: notifications off, no token yet, or signing out.
    case skipped
    
    /// The case's name only, never the secret.
    var description: String {
        switch self {
        case .registered: "registered"
        case .conflict: "conflict"
        case .failed: "failed"
        case .refused: "refused"
        case .secretUnreadable: "secretUnreadable"
        case .skipped: "skipped"
        }
    }
    
    /// The same, for `String(reflecting:)`.
    var debugDescription: String {
        description
    }
    
    /// No children, so `dump` and debuggers show the case's name and not the secret.
    var customMirror: Mirror {
        Mirror(self, children: [])
    }
}


// sourcery: AutoMockable
protocol NotificationServiceProtocol: AnyObject {
    var userID: String { get }
    var actionsPublisher: AnyPublisher<NotificationServiceAction, Never> { get }
    
    /// Whether this account's notifications are on, see `AccountSettings.enableNotifications`.
    var isEnabled: Bool { get }
    /// AGENT-PLATFORM (1.0.4): the platform whose Spiral push registry this account registers with.
    var spiralPushRegistryURL: URL { get }
    /// This account's unread notification count.
    var badgeCountPublisher: CurrentValuePublisher<Int, Never> { get }
    
    /// Sets the pusher when notifications are on, otherwise deletes it. The pusher follows the switch from then on.
    func register(deviceToken: Data) async
    /// AGENT-PLATFORM (1.0.4): registers the account in the Spiral push registry with its secret, behind its own
    /// pusher updates. Without `takerClientSecret` the key is taken from every other owner; with it (the round's
    /// taker's `client_secret`) the account appends beside them.
    func registerSpiralPushDevice(takerClientSecret: String?) async -> SpiralPushRegistrationOutcome
    /// AGENT-PLATFORM (1.0.5): registers the account as the key's taker refreshing its row: with `append` and its own
    /// secret as the taker's, so every other owner keeps the key. A `.conflict` when the account is no longer the key's
    /// taker (the key was taken since, or its row is gone).
    func registerSpiralPushDeviceAsTaker() async -> SpiralPushRegistrationOutcome
    func requestAuthorization()
    func removeDeliveredMessageNotifications(for roomID: String)
    /// Deletes the pusher and this account's delivered notifications, before signing out.
    func tearDown() async
}
