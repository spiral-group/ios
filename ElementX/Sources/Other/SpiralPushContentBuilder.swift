//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0043, ADR-0057): builder for Spiral DIRECT
// pushes — the orchestrator POSTs sygnal itself with
// `{spiral: {kind, id}}` and NO Matrix event exists behind the
// notification. The NSE intercepts these before any SDK work and
// builds the visible content locally, in the DEVICE locale
// (multilingual contract: the wire never carries display text).
//
// Target-portable (ElementX/Other + pulled into NSE via target.yml)
// so UnitTests can pin the payload contract.

import Foundation
import UserNotifications

// `nonisolated`: the NSE calls this off the main actor; upstream's Swift 6.2
// default-MainActor isolation would otherwise capture the whole enum.
nonisolated enum SpiralPushContentBuilder {
    /// Top-level payload key sygnal merges from the per-device
    /// `default_payload` (see backend `adapters/spiral_push.rs`).
    static let payloadKey = "spiral"
    static let kindKey = "kind"
    static let idKey = "id"
    /// An approval's escalation tag (Brief 0078) — metadata, never display text.
    static let reasonKey = "reason"
    /// AGENT-PLATFORM: feed (Brief 0082): a `feed_comment`'s or `feed_reply`'s post, the thread it groups under.
    static let postKey = "post"
    /// AGENT-PLATFORM: feed (Brief 0082): a `feed_like`'s UTC day, naming its activity entry `like:<post>:<group>`.
    static let groupKey = "group"

    /// What a Spiral push points at.
    struct Subject {
        let kind: String
        let id: String
        /// Absent for approvals the platform escalated without a tag.
        let reason: String?
        /// A `feed_comment`'s or `feed_reply`'s post (Brief 0082); absent for every other kind.
        var post: String?
        /// A `feed_like`'s day (Brief 0082); absent for every other kind.
        var group: String?

        /// The post a feed engagement push is about: a like names it as its id.
        var feedPostID: String? {
            switch kind {
            case "feed_like": id
            case "feed_comment", "feed_reply": post?.isEmpty == false ? post : nil
            default: nil
            }
        }
    }

    /// AGENT-PLATFORM (1.0.4): the top-level key sygnal merges from the registration's `client_secret`: the account's
    /// Spiral push secret (backend `adapters/spiral_push.rs`).
    static let clientSecretKey = "cs"

    /// AGENT-PLATFORM (1.0.4 multi-account, option B of 2026-11-29): the signed-in account a Spiral push is for, the
    /// one whose push secret is the payload's `cs` (`accountForSecret`, the keychain's lookup). Nil drops the push:
    /// no `cs` (1.0.4 always registers one; AGENTS.md § No legacy support), one no account on this phone holds (a
    /// stranger who appended this phone's key), or one whose account is no longer signed in. Never a guess.
    static func receiverID(forPushWith userInfo: [AnyHashable: Any],
                           signedInUserIDs: [String],
                           accountForSecret: (String) throws -> String?) rethrows -> String? {
        guard let secret = userInfo[clientSecretKey] as? String, !secret.isEmpty,
              let userID = try accountForSecret(secret),
              signedInUserIDs.contains(userID) else {
            return nil
        }
        return userID
    }

    /// AGENT-PLATFORM (1.0.4): why the NSE drops a Spiral push unshown.
    enum DiscardReason: Equatable {
        /// No account is stored on the device.
        case nobodySignedIn
        /// Accounts are stored but none could be read from the keychain (1.0.4: or the push matched none of
        /// those read while others couldn't be, or the secrets couldn't be looked up), or the keychain couldn't
        /// even be counted: dropped all the same
        /// (whose it is can't be known), but logged apart, as it is a fault rather than a signed-out phone.
        case unreadableSessions
        /// Its `cs` matches no account signed in on the device, or it has none.
        case unknownAccount
        /// The account it is for has notifications off.
        case notificationsOff
        /// AGENT-PLATFORM (1.0.5): about something the app no longer has (`retiredKinds`).
        case retiredKind
    }

    /// AGENT-PLATFORM (1.0.5, operator 2026-12-22): kinds of what was taken out of the app, which a platform from
    /// before that still sends. Not newer than this build, so «update the app» would be untrue: nothing is shown.
    private static let retiredKinds: Set = ["verification"]

    /// AGENT-PLATFORM (1.0.4): what the NSE does with a Spiral push.
    enum Delivery: Equatable {
        /// Shown, as the account's.
        case show(receiverID: String)
        /// Handed to iOS empty, so nothing is shown.
        case discard(DiscardReason)
    }

    /// AGENT-PLATFORM (1.0.4): whether the NSE shows a Spiral push and as whose, matched by its `cs`
    /// (`receiverID(forPushWith:signedInUserIDs:accountForSecret:)`). It drops one for an account with notifications
    /// off, as the Matrix path drops a room's push (`NotificationHandler.processEvent`): the registration can outlive
    /// a failed removal. `storedSessionCount` is how many sessions the keychain holds, read or not; `nil` when it
    /// couldn't be counted.
    static func delivery(forPushWith userInfo: [AnyHashable: Any],
                         signedInUserIDs: [String],
                         storedSessionCount: Int?,
                         appSettings: AppSettings,
                         accountForSecret: (String) throws -> String?) -> Delivery {
        if let kind = extractSubject(from: userInfo)?.kind, retiredKinds.contains(kind) {
            return .discard(.retiredKind)
        }
        guard !signedInUserIDs.isEmpty else {
            return .discard(storedSessionCount == 0 ? .nobodySignedIn : .unreadableSessions)
        }
        let matchedReceiverID: String?
        do {
            matchedReceiverID = try receiverID(forPushWith: userInfo, signedInUserIDs: signedInUserIDs, accountForSecret: accountForSecret)
        } catch {
            // The keychain refused the secrets' lookup: whose push it is can't be known.
            return .discard(.unreadableSessions)
        }
        guard let receiverID = matchedReceiverID else {
            // A session that couldn't be read may be the push's: a keychain fault, not a stranger's push.
            let hasUnreadSessions = storedSessionCount.map { $0 > signedInUserIDs.count } ?? true
            return .discard(hasUnreadSessions ? .unreadableSessions : .unknownAccount)
        }
        guard appSettings.userSettings(for: receiverID).account.enableNotifications else {
            return .discard(.notificationsOff)
        }
        return .show(receiverID: receiverID)
    }

    /// AGENT-PLATFORM (1.0.3; 1.0.4): what the NSE hands the system for a Spiral push: the content for its subject,
    /// stamped with the account it is for. An approval keeps Approve / Reject whatever the number of accounts signed
    /// in: the app sends each with its push's account (multi-account iOS-2).
    static func build(subject: Subject, baseContent: UNNotificationContent, receiverID: String) -> UNNotificationContent? {
        build(kind: subject.kind,
              subjectID: subject.id,
              baseContent: baseContent,
              reason: subject.reason,
              post: subject.post,
              receiverID: receiverID)
    }

    /// Extract the subject from an APNs payload, or nil when this
    /// isn't a Spiral direct push.
    static func extractSubject(from userInfo: [AnyHashable: Any]) -> Subject? {
        guard let spiral = userInfo[payloadKey] as? [String: Any],
              let kind = spiral[kindKey] as? String,
              let id = spiral[idKey] as? String,
              !id.isEmpty else {
            return nil
        }
        return Subject(kind: kind, id: id, reason: spiral[reasonKey] as? String, post: spiral[postKey] as? String, group: spiral[groupKey] as? String)
    }

    /// Build the localized notification for a Spiral push. Sets the
    /// category and the deep-link userInfo key that tap and inline-action
    /// routing read. A kind this build does not know says to update the
    /// app (decision 96). nil only when the base content cannot be copied.
    ///
    /// `reason` words an approval by why it escalated, through the same mapping
    /// as the approval card (Brief 0078); without one, or with a tag this build
    /// does not know, the banner keeps a line true for any approval.
    ///
    /// `receiverID` (1.0.3; 1.0.4) names the account the push is for, matched by
    /// its `cs` (`receiverID(forPushWith:signedInUserIDs:accountForSecret:)`), so
    /// a tap after that account signed out doesn't open its card in another
    /// account's session.
    static func build(kind: String,
                      subjectID: String,
                      baseContent: UNNotificationContent,
                      reason: String? = nil,
                      post: String? = nil,
                      receiverID: String? = nil) -> UNNotificationContent? {
        guard let content = baseContent.mutableCopy() as? UNMutableNotificationContent else {
            return nil
        }
        if let receiverID {
            content.receiverID = receiverID
        }
        let feedPostID = Subject(kind: kind, id: subjectID, reason: nil, post: post).feedPostID
        switch kind {
        case "approval":
            let escalation = ApprovalEscalation(reason: reason, contextKind: nil, hasVisitor: false)
            content.body = escalation.pushBody
            // A block request is tap-to-review only (operator question 88).
            content.categoryIdentifier = escalation == .blockSender ? NotificationConstants.Category.blockRequest : NotificationConstants.Category.approval
            content.userInfo[NotificationConstants.UserInfoKey.agentApprovalIdentifier] = subjectID
        // AGENT-PLATFORM: feed (Brief 0082, decision 266): ids only on the wire; the text is the device's.
        case "feed_notice":
            content.body = UntranslatedL10n.notificationFeedNoticeBody
            content.categoryIdentifier = NotificationConstants.Category.feedNotice
            content.threadIdentifier = "feed:notices"
            content.userInfo[NotificationConstants.UserInfoKey.feedNoticeIdentifier] = subjectID
        // The generic words; the NSE puts the name and the text in when it can read them (`FeedPushActivityReader`).
        case "feed_like" where feedPostID != nil, "feed_comment" where feedPostID != nil, "feed_reply" where feedPostID != nil:
            let postID = feedPostID ?? subjectID
            content.body = switch kind {
            case "feed_like": UntranslatedL10n.notificationFeedLikeBody
            case "feed_reply": UntranslatedL10n.notificationFeedReplyBody
            default: UntranslatedL10n.notificationFeedCommentBody
            }
            content.categoryIdentifier = NotificationConstants.Category.feedPost
            content.threadIdentifier = "feed:\(postID)"
            content.userInfo[NotificationConstants.UserInfoKey.feedPostIdentifier] = postID
            // A comment or reply names its comment as its id (defects 2026-11-25 # 18); a like names the post.
            if kind != "feed_like" {
                content.userInfo[NotificationConstants.UserInfoKey.feedCommentIdentifier] = subjectID
            }
        default:
            // A newer platform's kind (or a comment push without its post): nothing to act on or open here.
            content.body = UntranslatedL10n.notificationSpiralNeedsUpdateBody
        }
        content.title = InfoPlistReader.main.bundleDisplayName
        content.sound = .default
        return content
    }

    // MARK: - Matrix pushes

    /// AGENT-PLATFORM (1.0.4, multi-account iOS-6): whose session a Matrix push is for, matched by its pusher's client
    /// identifier.
    enum MatrixPushSession {
        /// An account signed in on this device.
        case signedIn(KeychainCredentials)
        /// No account on this device: every session stored was read and none is the pusher's. A pusher outlives its
        /// account when the account goes without a server sign-out (a restore that failed), and with `append` no other
        /// account's pusher replaces it; its pushes are dropped, never shown as a bare «Notification».
        case notSignedIn
        /// None of the sessions read is the pusher's, but some couldn't be read: it may be one of those, so the push
        /// keeps the generic alert it came with, which shows nothing of the message.
        case unreadable
    }

    /// AGENT-PLATFORM (1.0.4, multi-account iOS-6): the session for a Matrix push from the pusher `clientID`, among
    /// `credentials` read from the keychain; `storedSessionCount` is how many it holds, read or not, `nil` when it
    /// couldn't be counted.
    static func matrixPushSession(clientID: String, credentials: [KeychainCredentials], storedSessionCount: Int?) -> MatrixPushSession {
        if let match = credentials.first(where: { $0.restorationToken.pusherNotificationClientIdentifier == clientID }) {
            return .signedIn(match)
        }
        return storedSessionCount == credentials.count ? .notSignedIn : .unreadable
    }
}
