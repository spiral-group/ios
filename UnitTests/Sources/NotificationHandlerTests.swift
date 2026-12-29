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
import Synchronization
import Testing
import UserNotifications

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
    func aCallSummaryIsPushed() {
        #expect(isPushed(#"{"kind":"call_summary","summary":"We agreed.","decisions":[],"action_items":[]}"#))
    }
    
    /// The operator, 2026-12-27: somebody's words the assistant passes on, and a change to the account.
    @Test(arguments: [#"{"kind":"relayed_to_owner","note":"Olena will be an hour late.","from_user_id":"@olena:spiral.md","room_id":"!dm:spiral.md"}"#,
                      #"{"kind":"phrase_changed","device_name":"iPhone"}"#,
                      #"{"kind":"apple_linked"}"#,
                      #"{"kind":"google_linked"}"#,
                      #"{"kind":"phone_number_moved"}"#])
    func aPassedOnNoteAndAChangeToTheAccountArePushed(facts: String) {
        #expect(isPushed(facts))
        #expect(!isPushed(facts, from: "@mallory:spiral.md"), "anybody can send the msgtype")
        #expect(!isPushed(facts, from: "@assistant-bob:other.org"), "nor is another server's agent ours")
    }
    
    @Test(arguments: [#"{"kind":"reply_failed"}"#,
                      #"{"kind":"action_done_reply_failed"}"#,
                      #"{"kind":"welcome","owner_display_name":"Olena","agent_display_name":"Peek"}"#,
                      #"{"kind":"message_passed_to_owner","owner_display_name":"Olena"}"#,
                      #"{"kind":"ai_consent_needed","agent_display_name":"Peek"}"#,
                      #"{"kind":"relayed_to_owner"}"#,
                      #"{"kind":"of_a_newer_server"}"#])
    func theOtherNoticesStayQuiet(facts: String) {
        #expect(!isPushed(facts))
    }
    
    private func isPushed(_ facts: String, from senderID: String = "@assistant-olena:spiral.md") -> Bool {
        NotificationHandler.isPushedAsAMessage(.other(msgtype: SpiralNotice.msgtype, body: "fallback", data: #"{"com.spiral.notice":\#(facts)}"#),
                                               senderID: senderID,
                                               ownUserID: "@olena:spiral.md")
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
    
    // MARK: - A call's push (1.0.5)

    /// The caller hung up and their assistant stayed in the call: the room still has a call by its flag, and nobody is behind the ring.
    @Test("A ring that Rust says is over is a missed call, whatever the room's call flag says")
    func aRingWhoseCallIsOverIsAMissedCall() async throws {
        let room = RoomSDKMock()
        room.hasActiveRoomCallReturnValue = true
        room.subscribeToRoomInfoUpdatesListenerReturnValue = TaskHandleSDKMock()
        room.spiralRingStateCallerUserIdRingTsRingEventIdReturnValue = .ended

        let body = try await body(ofARingIn: room)

        #expect(body == UntranslatedL10n.notificationMissedCall)
        let asked = try #require(room.spiralRingStateCallerUserIdRingTsRingEventIdReceivedArguments)
        #expect(asked.callerUserId == "@alice:spiral.md" && asked.ringTs == 1_765_000_000_000 && asked.ringEventId == "$ring")
    }

    /// What the extension shows for a ring of `room`, from its push on.
    private func body(ofARingIn room: RoomSDKMock) async throws -> String {
        let ring = TimelineEventSDKMock()
        ring.eventIdReturnValue = "$ring"
        ring.senderIdReturnValue = "@alice:spiral.md"
        ring.timestampReturnValue = 1_765_000_000_000
        ring.contentReturnValue = .messageLike(content: .rtcNotification(notificationType: .ring,
                                                                         expirationTs: 1_765_000_030_000,
                                                                         callIntent: .audio))
        let notificationClient = NotificationClientSDKMock()
        notificationClient.getRoomRoomIdReturnValue = room
        notificationClient.getNotificationRoomIdEventIdReturnValue = .event(item: .init(event: .timeline(event: ring),
                                                                                        rawEvent: "{}",
                                                                                        senderInfo: .init(displayName: "Alice", avatarUrl: nil, isNameAmbiguous: false),
                                                                                        roomInfo: .init(displayName: "Alice", avatarUrl: nil, canonicalAlias: nil, topic: nil,
                                                                                                        joinRule: .invite, joinedMembersCount: 2, activeServiceMembersCount: 0,
                                                                                                        serviceMembers: [], isEncrypted: true, isDirect: true, isSpace: false,
                                                                                                        isDm: true, canSendMessage: true),
                                                                                        isNoisy: true, hasMention: false, threadId: nil, actions: nil))
        let client = ClientSDKMock(.init(userID: "@bob:spiral.md"))
        client.notificationClientProcessSetupReturnValue = notificationClient
        let clientFactory = ClientFactoryMock()
        clientFactory.makeNSEClientCredentialsRoomIDClientSessionDelegateUserSettingsAppHooksLockHolderReturnValue = client
        let session = Session(accessToken: "", refreshToken: nil, userId: "@bob:spiral.md", deviceId: "BOB", homeserverUrl: "https://spiral.md",
                              oauthData: nil, slidingSyncVersion: .unstable)
        let userSession = try await NSEUserSession(credentials: .init(userID: "@bob:spiral.md",
                                                                      restorationToken: .init(session: session,
                                                                                              sessionDirectories: .init(),
                                                                                              passphrase: RestorationTokenFixtures.passphrase,
                                                                                              pusherNotificationClientIdentifier: nil)),
                                                   roomID: "!room:spiral.md",
                                                   clientSessionDelegate: NoKeychain(),
                                                   clientFactory: clientFactory,
                                                   appSettings: AppSettings.volatile(),
                                                   appHooks: AppHooks())
        let shown = Mutex<String?>(nil)
        let handler = NotificationHandler(userSession: userSession,
                                          contentHandler: { content in shown.withLock { $0 = content.body } },
                                          notificationContent: UNMutableNotificationContent(),
                                          isRoomJoinedByOtherAccounts: false,
                                          otherAccountNames: [],
                                          tag: "test")
        await handler.processEvent("$ring", roomID: "!room:spiral.md")
        return try #require(shown.withLock { $0 })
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

private final class NoKeychain: ClientSessionDelegate {
    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        throw ClientError.Generic(msg: "no session", details: nil)
    }

    func saveSessionInKeychain(session: Session) { }
}
