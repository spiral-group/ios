//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM: where a tap on a Spiral push goes, from the payload the
// orchestrator sends (`adapters/spiral_push.rs`) to the app route.

import Foundation
@testable import Spiral
import Testing
import UserNotifications

struct AgentPlatformNotificationRouteTests {
    /// A personal agent's first contact escalates to an approval, and the
    /// push names that approval (ADR-0087): the tap opens its card.
    @Test
    func aFirstContactApprovalPushOpensTheApprovalCard() throws {
        let content = try Self.builtContent(kind: "approval", id: "0199a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b")

        #expect(content.agentPlatformRoute == .approvalDetail(approvalID: "0199a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b"))
    }

    /// A block request's tap-only push opens its card (operator question 88).
    @Test
    func aBlockRequestPushOpensItsCard() {
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = NotificationConstants.Category.blockRequest
        content.agentApprovalID = "appr-block"

        #expect(content.agentPlatformRoute == .approvalDetail(approvalID: "appr-block"))
    }

    /// 1.0.5: one an earlier build left in Notification Centre, about an assistant's verification, opens the app and
    /// no more.
    @Test
    func aDeliveredPushOfACategoryThatIsGoneOpensNothing() {
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = "agent-platform.verification"
        content.userInfo = ["agent_verification_id": "verification-1"]

        #expect(content.agentPlatformRoute == nil)
        #expect(content.agentPlatformTap == nil)
    }

    @Test
    func aMessageKeepsItsOwnRoad() {
        let message = UNMutableNotificationContent()
        message.categoryIdentifier = NotificationConstants.Category.message
        message.roomID = "!room:spiral.md"
        message.agentApprovalID = "stray"

        #expect(message.agentPlatformRoute == nil)
    }

    // MARK: - Feed (Brief 0082, decision 266)

    /// A notice push carries the notice id only: the tap opens the notices.
    @Test
    func aFeedNoticePushOpensTheNotices() throws {
        let content = try Self.builtContent(kind: "feed_notice", id: "0199d0a1-0000-7000-8000-00000000a001")

        #expect(content.agentPlatformRoute == .feedNotices)
    }

    /// Defects 2026-11-25 # 18 (W12 § 12.5): a comment or reply push opens its post at that comment, the payload's
    /// `id`; a removed post then reads "This post isn't available".
    @Test(arguments: [("feed_comment", "0199D0A1-0000-7000-8000-00000000C001"),
                      ("feed_reply", "0199d0a1-0000-7000-8000-00000000c001")])
    func aCommentOrReplyPushOpensItsPostAtTheComment(kind: String, id: String) throws {
        let content = try Self.builtContent(kind: kind, id: id, post: "0199D0A1-0000-7000-8000-00000000B001")

        #expect(content.agentPlatformRoute == .feedPost(postID: "0199d0a1-0000-7000-8000-00000000b001",
                                                         commentID: "0199d0a1-0000-7000-8000-00000000c001"))
    }

    /// Lane I5: a like push names the post as its id, with or without its post: it opens the post, at no comment.
    @Test(arguments: [nil as String?, "0199D0A1-0000-7000-8000-00000000B001"])
    func aLikePushOpensItsPost(post: String?) throws {
        let content = try Self.builtContent(kind: "feed_like", id: "0199D0A1-0000-7000-8000-00000000B001", post: post)

        #expect(content.agentPlatformRoute == .feedPost(postID: "0199d0a1-0000-7000-8000-00000000b001", commentID: nil))
    }

    /// A comment push without its post opens nothing, and says to update.
    @Test
    func aFeedCommentPushWithoutAPostOpensNothing() throws {
        let content = try Self.builtContent(kind: "feed_comment", id: "0199d0a1-0000-7000-8000-00000000c001")

        #expect(content.agentPlatformRoute == nil)
        #expect(content.body == UntranslatedL10n.notificationSpiralNeedsUpdateBody)
    }

    // MARK: - The push's account (1.0.3)
    
    /// From the NSE to the tap: the push is stamped with its account (1.0.4: matched by `cs`), and the tap hands the
    /// root that account with the route, for its account check.
    @Test
    func aTappedPushHandsTheRootItsAccount() throws {
        let base = UNMutableNotificationContent()
        base.userInfo = ["spiral": ["version": 1, "kind": "approval", "id": "appr-1"], "aps": ["mutable-content": 1]]
        let subject = try #require(SpiralPushContentBuilder.extractSubject(from: base.userInfo))
        
        let content = try #require(SpiralPushContentBuilder.build(subject: subject, baseContent: base, receiverID: "@alice:spiral.md"))
        let tap = try #require(content.agentPlatformTap)
        #expect(tap.route == .approvalDetail(approvalID: "appr-1"))
        #expect(tap.userID == "@alice:spiral.md")
        
        #expect(content.categoryIdentifier == NotificationConstants.Category.approval)
        
        // With several accounts the tap carries the push's account too.
        let shared = try #require(SpiralPushContentBuilder.build(subject: subject, baseContent: base, receiverID: "@bob:spiral.md"))
        #expect(shared.agentPlatformTap?.userID == "@bob:spiral.md")
        #expect(shared.agentPlatformTap?.route == .approvalDetail(approvalID: "appr-1"))
        // Multi-account iOS-2: its Approve / Reject go to that account, so it keeps them
        // (`MultiAccountApprovalActionTests.anApprovalPushWithTwoAccountsOffersTheActions`).
        #expect(shared.categoryIdentifier == NotificationConstants.Category.approval)
    }
    
    /// A block request is tap-only already; with several accounts it stays one, routed as a block request.
    @Test
    func aBlockRequestWithoutAKnownAccountStaysABlockRequest() throws {
        let base = UNMutableNotificationContent()
        base.userInfo = ["spiral": ["version": 1, "kind": "approval", "id": "appr-1", "reason": "block_sender"], "aps": ["mutable-content": 1]]
        let subject = try #require(SpiralPushContentBuilder.extractSubject(from: base.userInfo))
        
        let shared = try #require(SpiralPushContentBuilder.build(subject: subject, baseContent: base, receiverID: "@alice:spiral.md"))
        #expect(shared.categoryIdentifier == NotificationConstants.Category.blockRequest)
        #expect(shared.agentPlatformTap?.route == .approvalDetail(approvalID: "appr-1"))
    }
    
    /// What the NSE hands the system for this payload.
    private static func builtContent(kind: String, id: String, post: String? = nil) throws -> UNNotificationContent {
        let base = UNMutableNotificationContent()
        var spiral: [String: Any] = ["version": 1, "kind": kind, "id": id]
        spiral["post"] = post
        base.userInfo = ["spiral": spiral, "aps": ["mutable-content": 1]]
        let subject = try #require(SpiralPushContentBuilder.extractSubject(from: base.userInfo))
        return try #require(SpiralPushContentBuilder.build(kind: subject.kind, subjectID: subject.id, baseContent: base, post: subject.post))
    }
}
