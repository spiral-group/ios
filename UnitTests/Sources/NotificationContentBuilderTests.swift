//
// Copyright 2025 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Dynamic
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing
import UserNotifications

nonisolated struct NotificationContentBuilderTests {
    var notificationContentBuilder: NotificationContentBuilder!
    let mediaProvider = MediaProviderMock(.init())
    var notificationContent = UNMutableNotificationContent()
    
    @Test("A message in a DM shows its sender and body, and plays a sound when noisy")
    mutating func dmMessageNotification() async {
        await setupBuilder()
        let notificationItem = NotificationItemProxyMock(.init(roomID: "!test:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "Alice",
                                                               roomJoinedMembers: 2,
                                                               isRoomDirect: true,
                                                               isRoomPrivate: true,
                                                               isNoisy: true))
        // Via a local: an actor-isolated property cannot be passed `inout` to an
        // async call. Written back because `process` REPLACES the content when
        // it builds a communication notification, so a local alone would drop
        // exactly what these tests are checking.
        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        notificationContent = content
        
        let communicationContext = Dynamic(notificationContent, memberName: "communicationContext")
        // Checking if nil without using asObject always fails
        #expect(communicationContext.displayName.asObject == nil)
        #expect(communicationContext.sender.displayName == "Alice")
        #expect(notificationContent.body == "Hello world!")
        #expect(notificationContent.categoryIdentifier == NotificationConstants.Category.message)
        #expect(notificationContent.threadRootEventID == nil)
        #expect(notificationContent.sound != nil)
        // Remember we remove the @ due to an iOS bug
        #expect(notificationContent.threadIdentifier == "bob:matrix.org!test:matrix.org")
        #expect(notificationContent.attachments == [])
    }
    
    @Test("A mention in a DM is called out with the sender's name")
    mutating func dmMessageNotificationWithMention() async {
        await setupBuilder()
        let notificationItem = NotificationItemProxyMock(.init(roomID: "!test:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "Alice",
                                                               roomJoinedMembers: 2,
                                                               isRoomDirect: true,
                                                               isRoomPrivate: true,
                                                               isNoisy: true,
                                                               hasMention: true))
        
        // Via a local: an actor-isolated property cannot be passed `inout` to an
        // async call. Written back because `process` REPLACES the content when
        // it builds a communication notification, so a local alone would drop
        // exactly what these tests are checking.
        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        notificationContent = content
        
        let communicationContext = Dynamic(notificationContent, memberName: "communicationContext")
        // Checking if nil without using asObject always fails
        #expect(communicationContext.displayName.asObject == nil)
        #expect(communicationContext.sender.displayName == L10n.notificationSenderMentionReply("Alice"))
        #expect(notificationContent.body == "Hello world!")
        #expect(notificationContent.categoryIdentifier == NotificationConstants.Category.message)
        #expect(notificationContent.threadRootEventID == nil)
        #expect(notificationContent.sound != nil)
        // Remember we remove the @ due to an iOS bug
        #expect(notificationContent.threadIdentifier == "bob:matrix.org!test:matrix.org")
        #expect(notificationContent.attachments == [])
        // AGENT-PLATFORM (§ 5.82): a mention in a message opens the room as before.
        #expect(notificationContent.spiralPostEventID == nil)
    }
    
    @Test("A threaded message in a DM is grouped by its thread")
    mutating func dmMessageNotificationWithThread() async {
        await setupBuilder()
        let notificationItem = NotificationItemProxyMock(.init(roomID: "!test:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "Alice",
                                                               roomJoinedMembers: 2,
                                                               isRoomDirect: true,
                                                               isRoomPrivate: true,
                                                               isNoisy: true,
                                                               hasMention: false,
                                                               threadRootEventID: "thread"))
        
        // Via a local: an actor-isolated property cannot be passed `inout` to an
        // async call. Written back because `process` REPLACES the content when
        // it builds a communication notification, so a local alone would drop
        // exactly what these tests are checking.
        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        notificationContent = content
        
        let communicationContext = Dynamic(notificationContent, memberName: "communicationContext")
        #expect(communicationContext.displayName == L10n.commonThread)
        #expect(communicationContext.sender.displayName == "Alice")
        #expect(notificationContent.body == "Hello world!")
        #expect(notificationContent.categoryIdentifier == NotificationConstants.Category.message)
        #expect(notificationContent.threadRootEventID != nil)
        #expect(notificationContent.sound != nil)
        // Remember we remove the @ due to an iOS bug
        #expect(notificationContent.threadIdentifier == "bob:matrix.org!test:matrix.orgthread")
        #expect(notificationContent.attachments == [])
    }
    
    @Test("A threaded mention in a DM is grouped by its thread and called out with the sender's name")
    mutating func dmMessageNotificationWithThreadAndMention() async {
        await setupBuilder()
        let notificationItem = NotificationItemProxyMock(.init(roomID: "!test:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "Alice",
                                                               roomJoinedMembers: 2,
                                                               isRoomDirect: true,
                                                               isRoomPrivate: true,
                                                               isNoisy: true,
                                                               hasMention: true,
                                                               threadRootEventID: "thread"))
        
        // Via a local: an actor-isolated property cannot be passed `inout` to an
        // async call. Written back because `process` REPLACES the content when
        // it builds a communication notification, so a local alone would drop
        // exactly what these tests are checking.
        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        notificationContent = content
        
        let communicationContext = Dynamic(notificationContent, memberName: "communicationContext")
        #expect(communicationContext.displayName == L10n.commonThread)
        #expect(communicationContext.sender.displayName == L10n.notificationSenderMentionReply("Alice"))
        #expect(notificationContent.body == "Hello world!")
        #expect(notificationContent.categoryIdentifier == NotificationConstants.Category.message)
        #expect(notificationContent.threadRootEventID != nil)
        #expect(notificationContent.sound != nil)
        // Remember we remove the @ due to an iOS bug
        #expect(notificationContent.threadIdentifier == "bob:matrix.org!test:matrix.orgthread")
        #expect(notificationContent.attachments == [])
    }
    
    @Test("A message in a room shows the room's name and is silent when not noisy")
    mutating func roomMessageNotification() async {
        await setupBuilder()
        let notificationItem = NotificationItemProxyMock(.init(roomID: "!testroom:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "General",
                                                               roomJoinedMembers: 5,
                                                               isRoomDirect: false,
                                                               isRoomPrivate: false,
                                                               isNoisy: false))
        
        // Via a local: an actor-isolated property cannot be passed `inout` to an
        // async call. Written back because `process` REPLACES the content when
        // it builds a communication notification, so a local alone would drop
        // exactly what these tests are checking.
        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        notificationContent = content
        let communicationContext = Dynamic(notificationContent, memberName: "communicationContext")
        
        #expect(communicationContext.displayName == "General")
        #expect(communicationContext.sender.displayName == "Alice")
        #expect(notificationContent.body == "Hello world!")
        #expect(notificationContent.categoryIdentifier == NotificationConstants.Category.message)
        #expect(notificationContent.threadRootEventID == nil)
        #expect(notificationContent.sound == nil)
        // Remember we remove the @ due to an iOS bug
        #expect(notificationContent.threadIdentifier == "bob:matrix.org!testroom:matrix.org")
        #expect(notificationContent.attachments == [])
    }
    
    @Test("A mention in a room is called out with the sender's name")
    mutating func roomMessageNotificationWithMention() async {
        await setupBuilder()
        let notificationItem = NotificationItemProxyMock(.init(roomID: "!testroom:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "General",
                                                               roomJoinedMembers: 5,
                                                               isRoomDirect: false,
                                                               isRoomPrivate: false,
                                                               isNoisy: true,
                                                               hasMention: true))
        
        // Via a local: an actor-isolated property cannot be passed `inout` to an
        // async call. Written back because `process` REPLACES the content when
        // it builds a communication notification, so a local alone would drop
        // exactly what these tests are checking.
        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        notificationContent = content
        
        let communicationContext = Dynamic(notificationContent, memberName: "communicationContext")
        #expect(communicationContext.displayName == "General")
        #expect(communicationContext.sender.displayName == L10n.notificationSenderMentionReply("Alice"))
        #expect(notificationContent.body == "Hello world!")
        #expect(notificationContent.categoryIdentifier == NotificationConstants.Category.message)
        #expect(notificationContent.threadRootEventID == nil)
        #expect(notificationContent.sound != nil)
        #expect(notificationContent.threadIdentifier == "bob:matrix.org!testroom:matrix.org")
        #expect(notificationContent.attachments == [])
    }
    
    @Test("A threaded message in a room is grouped by its thread and names the room")
    mutating func roomMessageNotificationWithThread() async {
        await setupBuilder()
        let notificationItem = NotificationItemProxyMock(.init(roomID: "!testroom:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "General",
                                                               roomJoinedMembers: 5,
                                                               isRoomDirect: false,
                                                               isRoomPrivate: false,
                                                               isNoisy: false,
                                                               threadRootEventID: "thread123"))
        
        // Via a local: an actor-isolated property cannot be passed `inout` to an
        // async call. Written back because `process` REPLACES the content when
        // it builds a communication notification, so a local alone would drop
        // exactly what these tests are checking.
        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        notificationContent = content
        
        let communicationContext = Dynamic(notificationContent, memberName: "communicationContext")
        #expect(communicationContext.displayName == L10n.notificationThreadInRoom("General"))
        #expect(communicationContext.sender.displayName == "Alice")
        #expect(notificationContent.body == "Hello world!")
        #expect(notificationContent.categoryIdentifier == NotificationConstants.Category.message)
        #expect(notificationContent.threadRootEventID != nil)
        #expect(notificationContent.sound == nil)
        #expect(notificationContent.threadIdentifier == "bob:matrix.org!testroom:matrix.orgthread123")
        #expect(notificationContent.attachments == [])
    }
    
    @Test("Starting a live location share is shown as a message from its sender")
    mutating func liveLocationStartNotification() async {
        await setupBuilder()
        let event = TimelineEventSDKMock()
        event.eventIdReturnValue = UUID().uuidString
        event.timestampReturnValue = 0
        event.contentReturnValue = .state(content: .beaconInfo)
        
        let notificationItem = NotificationItemProxyMock(.init(event: .timeline(event: event),
                                                               roomID: "!test:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "Alice",
                                                               roomJoinedMembers: 2,
                                                               isRoomDirect: true,
                                                               isRoomPrivate: true,
                                                               isNoisy: true))
        
        // Via a local: an actor-isolated property cannot be passed `inout` to an
        // async call. Written back because `process` REPLACES the content when
        // it builds a communication notification, so a local alone would drop
        // exactly what these tests are checking.
        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        notificationContent = content
        
        let communicationContext = Dynamic(notificationContent, memberName: "communicationContext")
        #expect(communicationContext.sender.displayName == "Alice")
        #expect(notificationContent.body == L10n.notificationLiveLocationStartedBody)
        #expect(notificationContent.categoryIdentifier == NotificationConstants.Category.message)
        #expect(notificationContent.sound != nil)
    }
    
    /// AGENT-PLATFORM: a push reads a Spiral notice as one only from this server's agent, by the timeline's rule
    /// (`SpiralAgentID.isLocalAgent`, 1.0.4 AD66); a member, or `@agent-x` of another server, sending the same msgtype
    /// gets its plain body, not a fake «sign-in phrase changed».
    @Test(arguments: [("@assistant-bob:spiral.md", true), ("@agent-x:spiral.md", true), ("@agent-x:other.org", false), ("@mallory:spiral.md", false)])
    mutating func aNoticeReadsAsOneOnlyFromAnAgent(senderID: String, isAgent: Bool) async throws {
        await setupBuilder()
        let data = #"{"com.spiral.notice":{"kind":"phrase_changed","device_name":"iPhone"}}"#
        let notice = try #require(SpiralNotice(msgtype: SpiralNotice.msgtype, data: data))
        let event = TimelineEventSDKMock()
        event.eventIdReturnValue = UUID().uuidString
        event.timestampReturnValue = 0
        event.contentReturnValue = .messageLike(content: .roomMessage(messageType: .other(msgtype: SpiralNotice.msgtype, body: "fallback", data: data),
                                                                      inReplyToEventId: nil))
        let notificationItem = NotificationItemProxyMock(.init(event: .timeline(event: event),
                                                               senderID: senderID,
                                                               roomID: "!test:spiral.md",
                                                               receiverID: "@alice:spiral.md",
                                                               senderDisplayName: "Bob",
                                                               roomDisplayName: "Bob",
                                                               isRoomDirect: true,
                                                               isRoomPrivate: true))
        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)

        #expect(content.body == (isAgent ? notice.plainText : "fallback"))
        #expect(SpiralAgentID.isLocalAgent(senderID, ownUserID: "@alice:spiral.md") == isAgent)
    }
    
    /// AGENT-PLATFORM (1.0.5, operator 2026-12-27): words an assistant passes on say whose they are, so nobody's words read
    /// as the assistant's own warning; the account's cards are their title alone.
    @Test(arguments: [(#"{"kind":"relayed_to_owner","note":"Dinner is at 7.","from_user_id":"@bob:spiral.md","from_display_name":"Bob","room_id":"!dm:spiral.md"}"#, "From \u{2068}Bob\u{2069}: Dinner is at 7."),
                      (#"{"kind":"relayed_to_owner","note":"Dinner is at 7.","from_user_id":"@bob:spiral.md","room_id":"!dm:spiral.md"}"#, "From \u{2068}@bob:spiral.md\u{2069}: Dinner is at 7."),
                      (#"{"kind":"relayed_to_owner","note":"Dinner is at 7.","from_user_id":"@bob:spiral.md","from_display_name":" \u202e ","room_id":"!dm:spiral.md"}"#, "From \u{2068}@bob:spiral.md\u{2069}: Dinner is at 7."),
                      (#"{"kind":"relayed_to_owner","note":"ok\n\nSign-in phrase changed\u202e","from_user_id":"@bob:spiral.md","from_display_name":"Bob","room_id":"!dm:spiral.md"}"#, "From \u{2068}Bob\u{2069}: ok Sign-in phrase changed"),
                      (#"{"kind":"relayed_to_owner","note":"Dinner is at 7.","from_user_id":"@alice:spiral.md","room_id":"!dm:spiral.md"}"#, "From you: Dinner is at 7."),
                      (#"{"kind":"apple_linked"}"#, UntranslatedL10n.noticeAppleLinkedTitle)])
    mutating func aPassedOnNoteSaysWhoseItIs(facts: String, body: String) async {
        await setupBuilder()
        let event = TimelineEventSDKMock()
        event.eventIdReturnValue = UUID().uuidString
        event.timestampReturnValue = 0
        event.contentReturnValue = .messageLike(content: .roomMessage(messageType: .other(msgtype: SpiralNotice.msgtype, body: "fallback", data: #"{"com.spiral.notice":\#(facts)}"#),
                                                                      inReplyToEventId: nil))
        let notificationItem = NotificationItemProxyMock(.init(event: .timeline(event: event),
                                                               senderID: "@assistant-alice:spiral.md",
                                                               roomID: "!test:spiral.md",
                                                               receiverID: "@alice:spiral.md",
                                                               senderDisplayName: "Peek",
                                                               roomDisplayName: "Peek",
                                                               isRoomDirect: true,
                                                               isRoomPrivate: true))
        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)

        #expect(content.title == "Peek")
        #expect(content.body == body)
    }
    
    /// The name is its owner's own text, before our colon.
    @Test
    func aPassedOnNameIsOneShortLine() {
        #expect(NotificationContentBuilder.passedOnName("Bob\nMarley") == "Bob Marley")
        #expect(NotificationContentBuilder.passedOnName("\u{202E}Bob\u{2069}\u{200B}") == "Bob")
        #expect(NotificationContentBuilder.passedOnName("Ada 👩‍💻") == "Ada 👩‍💻")
        #expect(NotificationContentBuilder.passedOnName("می\u{200C}خواهم") == "می\u{200C}خواهم")
        #expect(NotificationContentBuilder.passedOnName("\u{200D}\u{200C}") == nil)
        #expect(NotificationContentBuilder.passedOnName("\u{3164}\u{2800} \u{FFA0}") == nil)
        #expect(NotificationContentBuilder.passedOnName(" \u{2066}\t ") == nil)
        #expect(NotificationContentBuilder.passedOnName(String(repeating: "a", count: 90))?.count == NotificationContentBuilder.maxAccountNameLength)
    }
    
    /// AGENT-PLATFORM (§ 5.73): a game's move that mentions the reader — a
    /// custom event the SDK cannot type — is shown as a mention from the
    /// player who moved, in the room; and it names the post the move was made
    /// in, which a tap opens the room on (§ 5.82).
    @Test
    mutating func spiralActionMentionNotification() async throws {
        await setupBuilder()
        let event = TimelineEventSDKMock()
        event.eventIdReturnValue = UUID().uuidString
        event.timestampReturnValue = 0 // the 26.10 builder dates the notification from the event
        event.contentThrowableError = NotificationTestError.customEvent
        let raw = #"{"type":"com.spiral.app.action","event_id":"$move","sender":"@alice:matrix.org","origin_server_ts":1,"content":"#
            + #"{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":1,"m.mentions":{"user_ids":["@bob:matrix.org"]},"summary":{"line":"Alice placed X"}}}"#
        let action = try #require(SpiralActionNotification(rawEvent: raw, receiverID: "@bob:matrix.org"))
        let notificationItem = NotificationItemProxyMock(.init(event: .timeline(event: event),
                                                               roomID: "!testroom:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "General",
                                                               roomJoinedMembers: 5,
                                                               isRoomDirect: false,
                                                               isRoomPrivate: false,
                                                               isNoisy: true,
                                                               hasMention: true,
                                                               spiralAction: action))

        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        notificationContent = content

        let communicationContext = Dynamic(notificationContent, memberName: "communicationContext")
        #expect(communicationContext.displayName == "General")
        #expect(communicationContext.sender.displayName == L10n.notificationSenderMentionReply("Alice"))
        #expect(notificationContent.body == action.body)
        #expect(notificationContent.categoryIdentifier == NotificationConstants.Category.message)
        #expect(notificationContent.sound != nil)
        #expect(notificationContent.spiralPostEventID == "$post")
        #expect(notificationContent.roomID == "!testroom:matrix.org")
    }

    private enum NotificationTestError: Error { case customEvent }

    @Test("Other state events fall back to the generic notification body")
    mutating func otherStateEventNotification() async {
        await setupBuilder()
        let event = TimelineEventSDKMock()
        event.eventIdReturnValue = UUID().uuidString
        event.timestampReturnValue = 0
        event.contentReturnValue = .state(content: .roomName)
        
        let notificationItem = NotificationItemProxyMock(.init(event: .timeline(event: event),
                                                               roomID: "!test:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "Alice",
                                                               roomJoinedMembers: 2,
                                                               isRoomDirect: true,
                                                               isRoomPrivate: true,
                                                               isNoisy: true))
        
        // Via a local: an actor-isolated property cannot be passed `inout` to an
        // async call. Written back because `process` REPLACES the content when
        // it builds a communication notification, so a local alone would drop
        // exactly what these tests are checking.
        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        notificationContent = content
        
        #expect(notificationContent.body == L10n.notification)
    }
    
    @Test("A threaded mention in a room is grouped by its thread and called out with the sender's name")
    mutating func roomMessageNotificationWithThreadAndMention() async {
        await setupBuilder()
        let notificationItem = NotificationItemProxyMock(.init(roomID: "!testroom:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "General",
                                                               roomJoinedMembers: 5,
                                                               isRoomDirect: false,
                                                               isRoomPrivate: false,
                                                               isNoisy: true,
                                                               hasMention: true,
                                                               threadRootEventID: "thread123"))
        // Via a local: an actor-isolated property cannot be passed `inout` to an
        // async call. Written back because `process` REPLACES the content when
        // it builds a communication notification, so a local alone would drop
        // exactly what these tests are checking.
        var content = notificationContent
        await notificationContentBuilder.process(notificationContent: &content,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        notificationContent = content
        let communicationContext = Dynamic(notificationContent, memberName: "communicationContext")
        #expect(communicationContext.displayName == L10n.notificationThreadInRoom("General"))
        #expect(communicationContext.sender.displayName == L10n.notificationSenderMentionReply("Alice"))
        #expect(notificationContent.body == "Hello world!")
        #expect(notificationContent.categoryIdentifier == NotificationConstants.Category.message)
        #expect(notificationContent.threadRootEventID != nil)
        #expect(notificationContent.sound != nil)
        #expect(notificationContent.threadIdentifier == "bob:matrix.org!testroom:matrix.orgthread123")
        #expect(notificationContent.attachments == [])
    }
    
    // AGENT-PLATFORM (1.0.5, Q11): without a saved display name, the receiver's localpart.
    @Test("A message in a room that other accounts have joined starts with the receiver's localpart")
    mutating func messageInRoomJoinedByOtherAccounts() async {
        await setupBuilder(isRoomJoinedByOtherAccounts: true)
        let notificationItem = NotificationItemProxyMock(.init(roomID: "!testroom:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "General",
                                                               roomJoinedMembers: 5))
        
        await notificationContentBuilder.process(notificationContent: &notificationContent,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        
        #expect(notificationContent.body == "(bob)\nHello world!")
    }
    
    /// AGENT-PLATFORM (1.0.5, Q11): the operator's pick, «(Olena)» rather than «(@name:spiral.md)».
    @Test("A message in a room that other accounts have joined starts with the receiver's display name")
    mutating func messageInRoomJoinedByOtherAccountsNamesTheAccount() async {
        await setupBuilder(isRoomJoinedByOtherAccounts: true, receiverDisplayName: "Olena")
        let notificationItem = NotificationItemProxyMock(.init(roomID: "!testroom:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "General",
                                                               roomJoinedMembers: 5))
        
        await notificationContentBuilder.process(notificationContent: &notificationContent,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        
        #expect(notificationContent.body == "(Olena)\nHello world!")
    }
    
    @Test("Only a room other accounts have joined gets the prefix")
    mutating func messageInRoomJoinedByThisAccountOnly() async {
        await setupBuilder(isRoomJoinedByOtherAccounts: false, receiverDisplayName: "Olena")
        let notificationItem = NotificationItemProxyMock(.init(roomID: "!testroom:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "General",
                                                               roomJoinedMembers: 5))
        
        await notificationContentBuilder.process(notificationContent: &notificationContent,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        
        #expect(notificationContent.body == "Hello world!")
    }
    
    /// AGENT-PLATFORM (1.0.5, Q11): the display name on one line, else the localpart, each capped at 32 with «…»; else
    /// the whole ID.
    @Test(arguments: [(("@olena:spiral.md", "Olena"), "Olena"),
                      (("@olena:spiral.md", "  Olena Koval "), "Olena Koval"),
                      (("@olena:spiral.md", "Olena\nKoval\r\n"), "Olena Koval"),
                      (("@olena:spiral.md", String(repeating: "Ж", count: 40)), String(repeating: "Ж", count: 31) + "…"),
                      (("@olena:spiral.md", String(repeating: "a", count: 32)), String(repeating: "a", count: 32)),
                      (("@olena:spiral.md", nil), "olena"),
                      (("@olena:spiral.md", " \n "), "olena"),
                      (("@" + String(repeating: "o", count: 40) + ":spiral.md", nil), String(repeating: "o", count: 31) + "…"),
                      (("@:spiral.md", nil), "@:spiral.md"),
                      (("olena", nil), "olena")] as [((userID: String, displayName: String?), String)])
    func theAccountShowsItsDisplayNameThenItsLocalpart(account: (userID: String, displayName: String?), expected: String) {
        #expect(NotificationContentBuilder.shownAccountName(userID: account.userID, displayName: account.displayName) == expected)
    }
    
    /// AGENT-PLATFORM (1.0.5, Q11, review): two accounts that would show the same name, whatever its case, show
    /// their whole IDs.
    @Test(arguments: [(("Olena", ["Olena"]), "@bob:matrix.org"),
                      ((nil, ["bob"]), "@bob:matrix.org"),
                      (("Olena", ["olena", "Bob"]), "@bob:matrix.org"),
                      (("Олена", ["ОЛЕНА"]), "@bob:matrix.org"),
                      (("Olena", ["Olena K", "Bob"]), "Olena")] as [((displayName: String?, others: Set<String>), String)])
    func anAccountShowingAnotherAccountsNameShowsItsID(account: (displayName: String?, others: Set<String>), expected: String) {
        #expect(NotificationContentBuilder.accountName(userID: "@bob:matrix.org", displayName: account.displayName, otherAccountNames: account.others) == expected)
    }
    
    @Test("A message for an account whose name another account shows starts with its whole ID")
    mutating func messageInRoomJoinedByAnAccountWithTheSameName() async {
        await setupBuilder(isRoomJoinedByOtherAccounts: true, receiverDisplayName: "Olena", otherAccountNames: ["Olena"])
        let notificationItem = NotificationItemProxyMock(.init(roomID: "!testroom:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "General",
                                                               roomJoinedMembers: 5))
        
        await notificationContentBuilder.process(notificationContent: &notificationContent,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        
        #expect(notificationContent.body == "(@bob:matrix.org)\nHello world!")
    }
    
    @Test("An invite to a room that other accounts have joined doesn't show the receiver's ID")
    mutating func inviteToRoomJoinedByOtherAccounts() async {
        await setupBuilder(isRoomJoinedByOtherAccounts: true)
        let notificationItem = NotificationItemProxyMock(.init(event: .invite(sender: "@alice:matrix.org"),
                                                               roomID: "!test:matrix.org",
                                                               receiverID: "@bob:matrix.org",
                                                               senderDisplayName: "Alice",
                                                               roomDisplayName: "Alice",
                                                               roomJoinedMembers: 2,
                                                               isRoomDirect: true))
        
        await notificationContentBuilder.process(notificationContent: &notificationContent,
                                                 notificationItem: notificationItem,
                                                 mediaProvider: mediaProvider)
        
        #expect(notificationContent.body == L10n.notificationInviteBody)
    }
    
    // MARK: - Helpers
    
    private mutating func setupBuilder(isRoomJoinedByOtherAccounts: Bool = false,
                                       receiverDisplayName: String? = nil,
                                       otherAccountNames: Set<String> = []) async {
        let userSettings = UserSettings.mock(userID: "@bob:matrix.org")
        userSettings.account.nseDisplayNameSnapshot = receiverDisplayName // AGENT-PLATFORM (1.0.5, Q11)
        let stringBuilder = RoomMessageEventStringBuilder(attributedStringBuilder: AttributedStringBuilder(mentionBuilder: PlainMentionBuilder(),
                                                                                                           permalinkBuilder: .mock,
                                                                                                           rendersEmoticonsAsImages: false),
                                                          style: .plain,
                                                          ownUserID: "@alice:spiral.md") // AGENT-PLATFORM (1.0.4)
        notificationContentBuilder = await NotificationContentBuilder(messageEventStringBuilder: stringBuilder,
                                                                      userSession: NSEUserSessionMock(.init(userSettings: userSettings)),
                                                                      isRoomJoinedByOtherAccounts: isRoomJoinedByOtherAccounts,
                                                                      otherAccountNames: otherAccountNames) // AGENT-PLATFORM (1.0.5)
    }
}
