//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: where a tap on an approval, verification or feed push goes.
//

import UserNotifications

extension UNNotificationContent {
    /// AGENT-PLATFORM (1.0.3): what a tap on a Spiral push hands the root: its route and the account the NSE stamped
    /// (`receiverID`), which the root's account check uses to drop a push for an account no longer shown.
    var agentPlatformTap: (route: AppRoute, userID: String?)? {
        agentPlatformRoute.map { (route: $0, userID: receiverID) }
    }
    
    /// The decide screen a Spiral push names — the category and subject id
    /// `SpiralPushContentBuilder` stamped in the NSE. `nil` for any other
    /// notification, which keeps its own road.
    var agentPlatformRoute: AppRoute? {
        switch categoryIdentifier {
        case NotificationConstants.Category.approval, NotificationConstants.Category.blockRequest, NotificationConstants.Category.approvalNotice:
            agentApprovalID.map { .approvalDetail(approvalID: $0) }
        case NotificationConstants.Category.verification:
            agentVerificationID.map { .verificationDetail(verificationID: $0) }
        // Feed (Brief 0082): a post no longer there opens as "This post isn't available".
        case NotificationConstants.Category.feedNotice:
            .feedNotices
        case NotificationConstants.Category.feedPost:
            // A comment or reply push opens the post at its comment; a like push at none.
            (userInfo[NotificationConstants.UserInfoKey.feedPostIdentifier] as? String).map {
                .feedPost(postID: $0.lowercased(),
                          commentID: (userInfo[NotificationConstants.UserInfoKey.feedCommentIdentifier] as? String)?.lowercased())
            }
        default:
            nil
        }
    }
}
