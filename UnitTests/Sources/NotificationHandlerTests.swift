//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM (Brief 0066, § 5.83): what the notification extension
// decides before it shows anything — the badge, and whether there is
// anything to show.
//

import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

struct NotificationHandlerTests {
    /// The badge is the rooms this phone has a notification for, this one
    /// included — never the server's `unread_count`, which counted rooms
    /// whose only «unread» was a hidden action no receipt had reached.
    @Test
    func theBadgeCountsRoomsWithANotificationOnThisPhone() {
        #expect(NotificationHandler.badge(roomsWithDeliveredNotifications: [], roomID: "!a") == 1, "the first notification is one")
        #expect(NotificationHandler.badge(roomsWithDeliveredNotifications: ["!a"], roomID: "!a") == 1, "a second one in the same room is still one room")
        #expect(NotificationHandler.badge(roomsWithDeliveredNotifications: ["!a", "!b"], roomID: "!c") == 3)
        #expect(NotificationHandler.badge(roomsWithDeliveredNotifications: ["!a", "!b"], roomID: "!b") == 2)
    }

    /// An event the SDK could not decrypt has no words for a notification;
    /// upstream showed the app's name over «Notification».
    @Test
    func anUndecryptableEventHasNothingToShow() {
        let encrypted = TimelineEventSDKMock()
        encrypted.contentReturnValue = .messageLike(content: .roomEncrypted)
        #expect(NotificationHandler.hasNothingToShow(proxy(.timeline(event: encrypted))))

        let message = TimelineEventSDKMock()
        message.contentReturnValue = .messageLike(content: .roomMessage(messageType: .text(content: .init(body: "hi", formatted: nil)), inReplyToEventId: nil))
        #expect(!NotificationHandler.hasNothingToShow(proxy(.timeline(event: message))))

        // A custom event the SDK cannot type — a game's move — is the
        // builder's to read (§ 5.73), not nothing.
        let custom = TimelineEventSDKMock()
        custom.contentThrowableError = NotificationTestError.customEvent
        #expect(!NotificationHandler.hasNothingToShow(proxy(.timeline(event: custom))))

        #expect(!NotificationHandler.hasNothingToShow(proxy(.invite(sender: "@alice:spiral.md"))), "an invite has no timeline event and is shown")
    }

    /// Decision 371: the summary was an `m.text` with a push of its own, and its card's msgtype must not take that away.
    @Test
    func aCallSummaryIsPushedAndANoticeIsNot() {
        let summary = #"{"com.spiral.notice":{"kind":"call_summary","summary":"We agreed.","decisions":[],"action_items":[]}}"#
        #expect(NotificationHandler.isPushedAsAMessage(.other(msgtype: "com.spiral.notice", body: "We agreed.", data: summary)))
        
        let notice = #"{"com.spiral.notice":{"kind":"reply_failed"}}"#
        #expect(!NotificationHandler.isPushedAsAMessage(.other(msgtype: "com.spiral.notice", body: "Failed", data: notice)))
    }

    /// AGENT-PLATFORM (1.0.4, lane AU): the «Not translated» marker is silent on the NSE's client
    /// (`ClientFactory.silentEventTypes`), so its notification client filters it out. Should one reach the handler anyway,
    /// it's a custom event, which shows only as a game's move naming the receiver.
    @Test
    func theNotTranslatedMarkerIsNoMove() {
        let marker = #"{"type":"com.spiral.tool.skipped","sender":"@agent-translator-1:spiral.md","event_id":"$m","origin_server_ts":1,"#
            + #""content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$hi"},"com.spiral.tool.skipped":{"kinds":["translate"]}}}"#
        #expect(SpiralActionNotification(rawEvent: marker, receiverID: "@bob:spiral.md") == nil)
    }
    
    private enum NotificationTestError: Error { case customEvent }

    private func proxy(_ event: NotificationEvent) -> NotificationItemProxyMock {
        NotificationItemProxyMock(.init(event: event,
                                        roomID: "!room:spiral.md",
                                        receiverID: "@bob:spiral.md",
                                        senderDisplayName: "Alice",
                                        roomDisplayName: "Alice",
                                        roomJoinedMembers: 2,
                                        isRoomDirect: true,
                                        isRoomPrivate: true,
                                        isNoisy: true))
    }
}
