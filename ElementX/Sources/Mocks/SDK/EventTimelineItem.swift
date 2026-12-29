//
// Copyright 2025 Element Creations Ltd.
// Copyright 2024-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import LoremSwiftum
import MatrixRustSDK
import MatrixRustSDKMocks

nonisolated struct EventTimelineItemSDKMockConfiguration {
    var eventID: String = UUID().uuidString
    var sender = ""
    var senderProfile: ProfileDetails?
    var forwarder: String?
    var forwarderProfile: ProfileDetails?
    var isOwn = false
    var isEditable = false
    var canBeRepliedTo = false
    // AGENT-PLATFORM (Brief 0066): was a fixed `[:]`; the post tests need receipts.
    var readReceipts: [String: Receipt] = [:]
    // AGENT-PLATFORM (Brief 0066 § 5.89): was a fixed `nil`; the agent-tools
    // fallback is recognised by its raw JSON.
    var originalJSON: String?
    // AGENT-PLATFORM (Brief 0066): reactions moved off `MsgLikeContent` in the 26.10 SDK; the post tests set them.
    var reactions: [Reaction] = []
    // AGENT-PLATFORM (1.0.5, own ring): a ring's window runs from its timestamp; a local echo can have failed for good.
    var timestamp = UInt64(Date.mock.timeIntervalSince1970 * 1000)
    var localSendState: EventSendState?
    var content: TimelineItemContent = .msgLike(content: .init(kind: .redacted,
                                                               inReplyTo: nil,
                                                               threadRoot: nil,
                                                               threadSummary: nil))
}

nonisolated extension EventTimelineItem {
    init(configuration: EventTimelineItemSDKMockConfiguration) {
        let lazyProvider = LazyTimelineItemProviderSDKMock()
        lazyProvider.containsOnlyEmojisReturnValue = false
        lazyProvider.getShieldsStrictReturnValue = ShieldState.none
        lazyProvider.cameInClearReturnValue = false // AGENT-PLATFORM (1.0.5, posts sent in clear)
        lazyProvider.debugInfoReturnValue = .init(model: "", originalJson: configuration.originalJSON, latestEditJson: nil)
        self.init(isRemote: true,
                  eventOrTransactionId: .eventId(eventId: configuration.eventID),
                  sender: configuration.sender,
                  senderProfile: configuration.senderProfile ?? .pending,
                  forwarder: configuration.forwarder,
                  forwarderProfile: configuration.forwarderProfile,
                  isOwn: configuration.isOwn,
                  isEditable: configuration.isEditable,
                  content: configuration.content,
                  reactions: configuration.reactions,
                  eventTypeRaw: nil,
                  timestamp: configuration.timestamp,
                  localSendState: configuration.localSendState,
                  editSendState: nil,
                  redactionSendState: nil,
                  redactionReason: nil,
                  localCreatedAt: nil,
                  readReceipts: configuration.readReceipts,
                  origin: nil,
                  canBeRepliedTo: configuration.canBeRepliedTo,
                  lazyProvider: lazyProvider)
    }
    
    static var mockMessage: EventTimelineItem {
        let body = Lorem.sentences(Int.random(in: 1...5))
        let messageType = MessageType.text(content: .init(body: body, formatted: nil))
        
        let content = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: messageType,
                                                                                               body: body,
                                                                                               isEdited: false,
                                                                                               mentions: nil)),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        
        return .init(configuration: .init(content: content))
    }
    
    static func mockCallInvite(sender: String) -> EventTimelineItem {
        .init(configuration: .init(sender: sender, content: .callInvite))
    }
    
    // AGENT-PLATFORM (calls-in-app walk F7; decisions 171/172): a call tile
    // as the SDK hands it over, its `RtcCallOutcome` field by field.
    static func mockRtcNotification(sender: String,
                                    notificationType: String = "notification",
                                    declinedBy: [String] = [],
                                    activeMembers: [String] = [],
                                    callStartTsMillis: UInt64? = nil,
                                    isJoined: Bool = false,
                                    answeredBy: [String] = [],
                                    answeredTsMillis: UInt64? = nil,
                                    joinedBy: [String] = [],
                                    firstJoinedTsMillis: UInt64? = nil,
                                    ownUserJoined: Bool = false,
                                    endedTsMillis: UInt64? = nil,
                                    agentsAnswer: Bool = false,
                                    timestamp: Date = .mock) -> EventTimelineItem {
        .init(configuration: .init(sender: sender,
                                   timestamp: UInt64(timestamp.timeIntervalSince1970 * 1000),
                                   content: .rtcNotification(callIntent: "audio",
                                                             declinedBy: declinedBy,
                                                             activeMembers: activeMembers,
                                                             callStartTsMillis: callStartTsMillis,
                                                             isJoined: isJoined,
                                                             notificationType: notificationType,
                                                             lifetimeMs: 30000,
                                                             outcome: .init(answeredBy: answeredBy,
                                                                            answeredTsMillis: answeredTsMillis,
                                                                            joinedBy: joinedBy,
                                                                            firstJoinedTsMillis: firstJoinedTsMillis,
                                                                            ownUserJoined: ownUserJoined,
                                                                            endedTsMillis: endedTsMillis,
                                                                            agentsAnswer: agentsAnswer))))
    }
    
    // AGENT-PLATFORM (Brief 0066)
    /// An Interactive Post, optionally carrying the things every other message
    /// carries — so a test can prove a post keeps them rather than assume it.
    static func mockInteractivePost(sender: String,
                                    title: String = "a counter",
                                    reactions: [Reaction] = [],
                                    readReceipts: [String: Receipt] = [:],
                                    isEdited: Bool = false) -> EventTimelineItem {
        let messageType = MessageType.interactivePost(content: .init(body: title,
                                                                     appId: "counter",
                                                                     runtime: "1",
                                                                     title: title,
                                                                     aspect: "4:3",
                                                                     stateChannel: "matrix",
                                                                     sha256: String(repeating: "a", count: 64),
                                                                     url: "mxc://spiral.md/abc",
                                                                     fileJson: nil))
        
        let content = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: messageType,
                                                                                               body: title,
                                                                                               isEdited: isEdited,
                                                                                               mentions: nil)),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        
        return .init(configuration: .init(sender: sender,
                                          isEditable: false,
                                          canBeRepliedTo: true,
                                          readReceipts: readReceipts,
                                          reactions: reactions,
                                          content: content))
    }
    
    // AGENT-PLATFORM (Brief 0073)
    /// A `com.spiral.notice` as the SDK fork hands it over: `.other(msgtype,
    /// body, data)`.
    static func mockSpiralNotice(sender: String, kind: String = "phrase_changed", body: String = "fallback") -> EventTimelineItem {
        let messageType = MessageType.other(msgtype: SpiralNotice.msgtype,
                                            body: body,
                                            data: #"{"com.spiral.notice":{"kind":"\#(kind)","device_name":"iPhone"}}"#)
        let content = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: messageType,
                                                                                               body: body,
                                                                                               isEdited: false,
                                                                                               mentions: nil)),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        return .init(configuration: .init(sender: sender, content: content))
    }
    
    // AGENT-PLATFORM (decision 371)
    /// A call's summary as the SDK fork hands it over, its facts as written in `facts`.
    static func mockCallSummary(sender: String, facts: String, body: String = "The whole summary") -> EventTimelineItem {
        let messageType = MessageType.other(msgtype: SpiralNotice.msgtype,
                                            body: body,
                                            data: #"{"com.spiral.notice":\#(facts)}"#)
        let content = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: messageType,
                                                                                               body: body,
                                                                                               isEdited: false,
                                                                                               mentions: nil)),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        return .init(configuration: .init(sender: sender, content: content))
    }
    
    // AGENT-PLATFORM (security pass 2, M1): a generated post's draft, as any
    // sender may write it.
    static func mockInteractiveDraft(sender: String, body: String = "Draft: Poll") -> EventTimelineItem {
        let draft = InteractiveDraftContent(body: body, title: "Poll", aspect: "1:1",
                                            source: .inline(manifestJson: "{}", source: "", sha256: String(repeating: "0", count: 64)),
                                            version: 1, generatedByAgentId: nil, targetRoomId: "!elsewhere:spiral.md")
        let content = TimelineItemContent.msgLike(content: .init(kind: .message(content: .init(msgType: .interactiveDraft(content: draft),
                                                                                               body: body,
                                                                                               isEdited: false,
                                                                                               mentions: nil)),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        return .init(configuration: .init(sender: sender, content: content))
    }
    
    // AGENT-PLATFORM (Brief 0066 § 5.89)
    /// A custom message-like event as the SDK hands it over: `.other`, with
    /// the raw event beside it. The SDK's custom event type cannot be built
    /// here (its payload is a Rust handle), so the kind carries a stand-in and
    /// the raw JSON says what the event is — which is what the factory reads.
    static func mockOtherMessageLike(sender: String, originalJSON: String) -> EventTimelineItem {
        let content = TimelineItemContent.msgLike(content: .init(kind: .other(eventType: .roomMessage),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        return .init(configuration: .init(sender: sender, originalJSON: originalJSON, content: content))
    }
}
