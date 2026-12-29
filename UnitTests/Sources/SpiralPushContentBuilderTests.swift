//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM: Brief 0043 (ADR-0057) — pins the Spiral direct-push
// payload contract against backend `adapters/spiral_push.rs`.

import Foundation
@testable import Spiral
import Testing
import UserNotifications

struct SpiralPushContentBuilderTests {
    @Test
    func extractsSubjectFromBackendPayloadShape() {
        // Mirrors the `default_payload` merge sygnal performs.
        let userInfo: [AnyHashable: Any] = [
            "spiral": ["version": 1, "kind": "approval", "id": "abc-123"],
            "aps": ["mutable-content": 1]
        ]
        let subject = SpiralPushContentBuilder.extractSubject(from: userInfo)
        #expect(subject?.kind == "approval")
        #expect(subject?.id == "abc-123")
    }

    @Test
    func nonSpiralPayloadsAreIgnored() {
        #expect(SpiralPushContentBuilder.extractSubject(from: ["room_id": "!x:y"]) == nil)
        #expect(SpiralPushContentBuilder.extractSubject(from: ["spiral": ["kind": "approval", "id": ""]]) == nil)
    }

    @Test
    func buildsLocalizedContentForAnApproval() {
        let base = UNMutableNotificationContent()
        let content = SpiralPushContentBuilder.build(kind: "approval", subjectID: "id-1", baseContent: base)
        #expect(content?.categoryIdentifier == NotificationConstants.Category.approval)
        #expect(content?.userInfo[NotificationConstants.UserInfoKey.agentApprovalIdentifier] as? String == "id-1")
        #expect(content?.body.isEmpty == false)
    }

    /// Brief 0082 (decision 266): the feed's kinds carry ids only; the text
    /// is the device's, and every push of one post groups under it.
    @Test
    func feedPushesAreWordedOnTheDeviceAndGroupedByPost() throws {
        let base = UNMutableNotificationContent()
        let subject = try #require(SpiralPushContentBuilder.extractSubject(from: ["spiral": ["version": 1, "kind": "feed_comment", "id": "c1", "post": "p1"]]))
        #expect(subject.post == "p1")

        let comment = try #require(SpiralPushContentBuilder.build(kind: subject.kind, subjectID: subject.id, baseContent: base, post: subject.post))
        #expect(comment.body == UntranslatedL10n.notificationFeedCommentBody)
        #expect(comment.categoryIdentifier == NotificationConstants.Category.feedPost)
        #expect(comment.threadIdentifier == "feed:p1")
        #expect(comment.userInfo[NotificationConstants.UserInfoKey.feedPostIdentifier] as? String == "p1")

        // Lane I5: a like names its post as its id and its day as the group; a reply its post.
        let likeSubject = try #require(SpiralPushContentBuilder.extractSubject(from: ["spiral": ["version": 1, "kind": "feed_like", "id": "p1", "group": "2026-10-30"]]))
        #expect(likeSubject.group == "2026-10-30")
        let like = try #require(SpiralPushContentBuilder.build(kind: likeSubject.kind, subjectID: likeSubject.id, baseContent: base))
        #expect(like.body == UntranslatedL10n.notificationFeedLikeBody)
        #expect(like.categoryIdentifier == NotificationConstants.Category.feedPost)
        #expect(like.threadIdentifier == "feed:p1")
        #expect(like.userInfo[NotificationConstants.UserInfoKey.feedPostIdentifier] as? String == "p1")

        let reply = try #require(SpiralPushContentBuilder.build(kind: "feed_reply", subjectID: "c2", baseContent: base, post: "p1"))
        #expect(reply.body == UntranslatedL10n.notificationFeedReplyBody)
        #expect(reply.threadIdentifier == "feed:p1")
        #expect(reply.userInfo[NotificationConstants.UserInfoKey.feedPostIdentifier] as? String == "p1")

        // A reply without its post opens nothing and says to update.
        let lostReply = try #require(SpiralPushContentBuilder.build(kind: "feed_reply", subjectID: "c2", baseContent: base))
        #expect(lostReply.body == UntranslatedL10n.notificationSpiralNeedsUpdateBody)
        #expect(lostReply.categoryIdentifier.isEmpty)

        let notice = try #require(SpiralPushContentBuilder.build(kind: "feed_notice", subjectID: "n1", baseContent: base))
        #expect(notice.body == UntranslatedL10n.notificationFeedNoticeBody)
        #expect(notice.categoryIdentifier == NotificationConstants.Category.feedNotice)
        #expect(notice.threadIdentifier == "feed:notices")
        #expect(notice.userInfo[NotificationConstants.UserInfoKey.feedNoticeIdentifier] as? String == "n1")
    }

    /// Decision 96: a kind this build does not know (a newer platform's)
    /// still says something, and says to update the app. It showed the
    /// push's bare "Spiral" title. No category and no deep link: there is
    /// nothing here to act on or open.
    @Test
    func anUnknownKindSaysToUpdateTheApp() throws {
        let base = UNMutableNotificationContent()

        let content = try #require(SpiralPushContentBuilder.build(kind: "future-kind", subjectID: "x", baseContent: base))

        #expect(content.body == UntranslatedL10n.notificationSpiralNeedsUpdateBody)
        #expect(content.title == InfoPlistReader.main.bundleDisplayName)
        #expect(content.categoryIdentifier.isEmpty)
        #expect(content.userInfo[NotificationConstants.UserInfoKey.agentApprovalIdentifier] == nil)
    }

    /// Operator question 88: a block request's push is tap-to-review only. It
    /// carried the approval category, so the lock screen offered Approve for
    /// a block the owner had not seen.
    @Test
    func aBlockRequestPushIsTapOnly() {
        let base = UNMutableNotificationContent()

        let block = SpiralPushContentBuilder.build(kind: "approval", subjectID: "id-1", baseContent: base, reason: "block_sender")
        let other = SpiralPushContentBuilder.build(kind: "approval", subjectID: "id-2", baseContent: base, reason: "personal_agent_first_contact")

        #expect(block?.categoryIdentifier == NotificationConstants.Category.blockRequest)
        #expect(block?.userInfo[NotificationConstants.UserInfoKey.agentApprovalIdentifier] as? String == "id-1")
        #expect(other?.categoryIdentifier == NotificationConstants.Category.approval)
    }

    /// 1.0.5: verifying an assistant went from the app. A platform from before that still sends its push, which is
    /// dropped as what it is, whoever it is for: «update the app» would be untrue.
    @Test
    func aPushOfAKindThatIsGoneIsDiscarded() {
        let notificationsOff = AppSettings.volatile()
        notificationsOff.userSettings(for: Self.alice).account.enableNotifications = false

        #expect(Self.delivery(kind: "verification", cs: Self.alicesSecret, signedIn: [Self.alice]) == .discard(.retiredKind))
        #expect(Self.delivery(kind: "verification", cs: Self.alicesSecret, signedIn: [], storedSessionCount: 0) == .discard(.retiredKind))
        #expect(Self.delivery(kind: "verification", cs: Self.alicesSecret, signedIn: [Self.alice], appSettings: notificationsOff) == .discard(.retiredKind))
        #expect(Self.delivery(kind: "future-kind", cs: Self.alicesSecret, signedIn: [Self.alice]) == .show(receiverID: Self.alice),
                "a newer kind still says to update the app")
    }

    // MARK: - Notifications off (1.0.4, ios-defects-verified-2026-11-25 § 6)

    /// The person turned notifications off in Spiral: an approval
    /// or a feed push the platform still sends is dropped by the
    /// extension before it is built, as the Matrix path drops a room's push
    /// (`NotificationHandler.processEvent`). It was shown, with sound and the
    /// lock screen's Approve and Reject.
    @Test
    func aSpiralPushForTheOneAccountWithNotificationsOffIsDiscarded() {
        let appSettings = AppSettings.volatile()
        appSettings.userSettings(for: Self.alice).account.enableNotifications = false

        #expect(Self.delivery(cs: Self.alicesSecret, signedIn: [Self.alice], appSettings: appSettings) == .discard(.notificationsOff))
    }

    @Test
    func aSpiralPushForTheOneAccountWithNotificationsOnIsShown() {
        let appSettings = AppSettings.volatile()
        appSettings.userSettings(for: Self.alice).account.enableNotifications = true

        #expect(Self.delivery(cs: Self.alicesSecret, signedIn: [Self.alice], appSettings: appSettings) == .show(receiverID: Self.alice))
    }

    /// AGENT-PLATFORM (1.0.4 multi-account): the push names its account by `cs`, so with two signed in the switch
    /// read is the one of the account it is for: off drops it, while the other account's pushes still show.
    @Test
    func aSpiralPushForAnAccountWithNotificationsOffIsDiscardedBesideAnother() {
        let appSettings = AppSettings.volatile()
        appSettings.userSettings(for: Self.alice).account.enableNotifications = false
        appSettings.userSettings(for: Self.bob).account.enableNotifications = true

        #expect(Self.delivery(cs: Self.alicesSecret, signedIn: [Self.alice, Self.bob], appSettings: appSettings) == .discard(.notificationsOff))
        #expect(Self.delivery(cs: Self.bobsSecret, signedIn: [Self.alice, Self.bob], appSettings: appSettings) == .show(receiverID: Self.bob))
    }

    /// The switch read is that account's, not another one's left in the store.
    @Test
    func anotherAccountsSwitchDoesNotDiscardThePush() {
        let appSettings = AppSettings.volatile()
        appSettings.userSettings(for: Self.bob).account.enableNotifications = false

        #expect(Self.delivery(cs: Self.alicesSecret, signedIn: [Self.alice], appSettings: appSettings) == .show(receiverID: Self.alice))
    }

    /// A `cs` no account signed in here holds, or none, is shown to nobody.
    @Test
    func aSpiralPushForNoAccountHereIsDiscarded() {
        let appSettings = AppSettings.volatile()

        #expect(Self.delivery(cs: "a-stranger's-secret-of-forty-two-characters", signedIn: [Self.alice], appSettings: appSettings) == .discard(.unknownAccount))
        #expect(Self.delivery(cs: nil, signedIn: [Self.alice], appSettings: appSettings) == .discard(.unknownAccount))
    }

    /// One account is read, another stored one isn't: a push matching nobody read may be the unread account's, so it is
    /// dropped as a keychain fault, not as a stranger's (review, 2026-11-29).
    @Test
    func aSpiralPushWithSomeSessionsUnreadableIsDiscardedAsAFault() {
        #expect(Self.delivery(cs: Self.bobsSecret, signedIn: [Self.alice], storedSessionCount: 2) == .discard(.unreadableSessions))
        #expect(Self.delivery(cs: Self.bobsSecret, signedIn: [Self.alice], storedSessionCount: nil) == .discard(.unreadableSessions))
        #expect(Self.delivery(cs: Self.bobsSecret, signedIn: [Self.alice], storedSessionCount: 1) == .discard(.unknownAccount))
    }

    /// The keychain refused the lookup of the push's secret: a fault, logged as unreadable sessions.
    @Test
    func aSpiralPushWhoseLookupFailsIsDiscardedAsAFault() {
        let userInfo: [AnyHashable: Any] = ["spiral": ["kind": "approval", "id": "id-1"], "cs": Self.alicesSecret]

        let delivery = SpiralPushContentBuilder.delivery(forPushWith: userInfo,
                                                         signedInUserIDs: [Self.alice],
                                                         storedSessionCount: 1,
                                                         appSettings: .volatile()) { _ in throw LookupError.locked }

        #expect(delivery == .discard(.unreadableSessions))
    }

    private enum LookupError: Error {
        case locked
    }

    /// Nobody signed in on the phone: a push the registry still sends (a removal that missed) is shown to nobody.
    @Test
    func aSpiralPushWithNobodySignedInIsDiscarded() {
        #expect(Self.delivery(cs: Self.alicesSecret, signedIn: [], storedSessionCount: 0) == .discard(.nobodySignedIn))
    }

    /// Sessions stored but none readable: still dropped, as whose it is can't be known, but told apart in the log.
    @Test
    func aSpiralPushWithUnreadableSessionsIsDiscardedAsAFault() {
        #expect(Self.delivery(cs: Self.alicesSecret, signedIn: [], storedSessionCount: 1) == .discard(.unreadableSessions))
    }

    /// A keychain that couldn't even be counted (locked before the first unlock) is a fault too, not a signed-out phone.
    @Test
    func aSpiralPushWithAnUncountableKeychainIsDiscardedAsAFault() {
        #expect(Self.delivery(cs: Self.alicesSecret, signedIn: [], storedSessionCount: nil) == .discard(.unreadableSessions))
    }

    // MARK: - Helpers

    private static let alice = "@alice:example.com"
    private static let bob = "@bob:example.com"
    private static let alicesSecret = "alice-push-secret-aaaaaaaaaaaaaaaaaaaaaaaaa"
    private static let bobsSecret = "bob-push-secret-bbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

    private static func delivery(kind: String = "approval",
                                 cs: String?,
                                 signedIn: [String],
                                 storedSessionCount: Int? = 1,
                                 appSettings: AppSettings = .volatile()) -> SpiralPushContentBuilder.Delivery {
        var userInfo: [AnyHashable: Any] = ["spiral": ["kind": kind, "id": "id-1"]]
        userInfo["cs"] = cs
        return SpiralPushContentBuilder.delivery(forPushWith: userInfo,
                                                 signedInUserIDs: signedIn,
                                                 storedSessionCount: storedSessionCount,
                                                 appSettings: appSettings) { [alicesSecret: alice, bobsSecret: bob][$0] }
    }
}
