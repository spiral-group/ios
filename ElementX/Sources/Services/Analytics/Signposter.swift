//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import OSLog

// AGENT-PLATFORM (Brief 0078): upstream wraps Sentry performance transactions here. Spiral
// links no Sentry, so the same calls are OS signpost intervals: Instruments shows them, nothing
// is sent anywhere. Upstream's hashed homeserver tag went with Sentry.
/// A simple wrapper around `OSSignposter` for easy instrumentation
class Signposter {
    private let signposter = OSSignposter(subsystem: InfoPlistReader.main.baseBundleIdentifier, category: "Performance")
    private var transactions = [TransactionName: OSSignpostIntervalState]()

    enum TransactionName: Hashable {
        case cachedRoomList
        case upToDateRoomList
        case notificationToMessage
        case openRoom
        case sendMessage(uuid: String)

        var id: String {
            switch self {
            case .cachedRoomList:
                "Cached room list"
            case .upToDateRoomList:
                "Up-to-date room list"
            case .notificationToMessage:
                "Notification to message"
            case .openRoom:
                "Open a room"
            case .sendMessage:
                "Send a message"
            }
        }
    }

    enum SpanName: String {
        case timelineLoad = "Timeline load"
    }

    struct Span {
        fileprivate let signposter: OSSignposter
        fileprivate let state: OSSignpostIntervalState

        func finish() {
            signposter.endInterval("Span", state)
        }
    }

    // AGENT-PLATFORM (1.0.4 cold start): a cold launch's steps, measured from the app coordinator's `init`, before
    // this signposter exists, so they have one of their own in the same subsystem and category.
    enum LaunchStep: String {
        case appHooks = "App hooks"
        case platform = "Platform"
        case sessionsKeychain = "Sessions keychain"
        case callKit = "CallKit and PushKit"
        case notificationManager = "Notification manager"
        case userSessionManager = "User session manager"
        case appLock = "App lock keychain"
        case bugReportService = "Bug report service"
        case rootFlow = "Root flow"
        case migrations = "Migrations"
        case calls = "Calls"
        case restore = "Session restore"
        case tabs = "Tabs" // AGENT-PLATFORM (1.0.5)
        case firstRooms = "First rooms" // AGENT-PLATFORM (1.0.5)
    }
    
    /// AGENT-PLATFORM (1.0.5): the moments of a cold launch a person sees.
    enum LaunchMoment: String {
        /// The chats list has its rooms and the main thread draws on time again.
        case chatsShown = "Chats shown"
        /// The launch logo has handed off to the first root.
        case launchScreenGone = "Launch screen gone"
    }
    
    struct LaunchInterval {
        fileprivate let state: OSSignpostIntervalState
        
        func end() {
            Signposter.launchSignposter.endInterval("Launch", state)
        }
    }
    
    private static let launchSignposter = OSSignposter(subsystem: InfoPlistReader.main.baseBundleIdentifier, category: "Performance")
    
    /// AGENT-PLATFORM (1.0.4 cold start): starts measuring a step of a cold launch, until `end()`.
    static func beginLaunchStep(_ step: LaunchStep) -> LaunchInterval {
        LaunchInterval(state: launchSignposter.beginInterval("Launch", id: launchSignposter.makeSignpostID(), "\(step.rawValue, privacy: .public)"))
    }
    
    /// AGENT-PLATFORM (1.0.5): marks a moment of a cold launch.
    static func markLaunchMoment(_ moment: LaunchMoment) {
        launchSignposter.emitEvent("Launch moment", id: launchSignposter.makeSignpostID(), "\(moment.rawValue, privacy: .public)")
    }
    
    // MARK: - Transactions

    func startTransaction(_ transactionName: TransactionName) {
        transactions[transactionName] = signposter.beginInterval("Transaction",
                                                                 id: signposter.makeSignpostID(),
                                                                 "\(transactionName.id, privacy: .public)")
    }

    func finishTransaction(_ transactionName: TransactionName) {
        guard let state = transactions.removeValue(forKey: transactionName) else { return }
        signposter.endInterval("Transaction", state)
    }

    // MARK: - Spans

    func addSpan(_ spanName: SpanName, toTransaction transactionName: TransactionName) -> Span? {
        guard transactions[transactionName] != nil else {
            MXLog.error("Transaction not started or already finished")
            return nil
        }

        let state = signposter.beginInterval("Span",
                                             id: signposter.makeSignpostID(),
                                             "\(spanName.rawValue, privacy: .public)")
        return Span(signposter: signposter, state: state)
    }
}
