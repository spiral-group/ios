//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, lane AU): the «Not translated» marker, `com.spiral.tool.skipped`
// (`~/Projects/docs/DESIGNS/skipped-translation-marker.md`, its amendments agreed with iOS on 2026-12-04).
//

import Foundation
import MatrixRustSDK

/// The messages of a timeline that show «Not translated», read from the agents' `com.spiral.tool.skipped` markers.
///
/// A marker never has a row of its own. Its message shows one quiet line, whatever the number of markers or agents, when
/// all of these hold:
/// - the marker's sender is one of this server's agents (`SpiralAgentID.isLocalAgent`) and a joined member of the room;
/// - it references (`m.reference`) a message of this timeline, so of this room;
/// - its `kinds` names `translate`;
/// - the message isn't one of this server's agents' own, and isn't redacted;
/// - no agent's Tool output answers the message (amendment 6: one agent translates while another marks).
///
/// Anything else is ignored silently, unknown kinds and fields included.
nonisolated enum SpiralSkippedTranslation {
    static let eventType = "com.spiral.tool.skipped"
    static let translateKind = "translate"
    /// What every Tool output carries (backend `tool_trigger.rs`), a translation included.
    static let toolOutputKey = "com.matrixagent.automation_output"

    /// One agent's word that its Tools skipped a message.
    struct Marker: Equatable {
        let senderID: String
        let parentEventID: String
        let kinds: Set<String>

        /// Nil for anything but a marker that references one event. Kinds that aren't strings are left out.
        init?(senderID: String, content: [String: Any]) {
            guard let relation = content["m.relates_to"] as? [String: Any],
                  relation["rel_type"] as? String == "m.reference",
                  let parentEventID = relation["event_id"] as? String, !parentEventID.isEmpty else {
                return nil
            }
            let body = content[SpiralSkippedTranslation.eventType] as? [String: Any]
            let kinds = (body?["kinds"] as? [Any])?.compactMap { $0 as? String } ?? []

            self.senderID = senderID
            self.parentEventID = parentEventID
            self.kinds = Set(kinds)
        }
    }

    /// What the rule needs to know about a message a marker may point at.
    struct Message: Equatable {
        let senderID: String
        let isRedacted: Bool
    }

    /// The event IDs of the messages that show «Not translated».
    /// - Parameters:
    ///   - messages: This timeline's messages by event ID.
    ///   - answeredEventIDs: The messages an agent's Tool output replies to.
    ///   - joinedUserIDs: The room's joined members.
    static func notTranslatedEventIDs(markers: [Marker],
                                      messages: [String: Message],
                                      answeredEventIDs: Set<String>,
                                      joinedUserIDs: Set<String>,
                                      ownUserID: String) -> Set<String> {
        var eventIDs = Set<String>()
        for marker in markers where marker.kinds.contains(translateKind) {
            guard SpiralAgentID.isLocalAgent(marker.senderID, ownUserID: ownUserID),
                  joinedUserIDs.contains(marker.senderID),
                  let message = messages[marker.parentEventID],
                  !message.isRedacted,
                  !SpiralAgentID.isLocalAgent(message.senderID, ownUserID: ownUserID),
                  !answeredEventIDs.contains(marker.parentEventID) else {
                continue
            }
            eventIDs.insert(marker.parentEventID)
        }
        return eventIDs
    }
}

// MARK: - The timeline's events

nonisolated extension SpiralSkippedTranslation {
    /// What a timeline's events say about skipped translations.
    struct Scan: Equatable {
        /// The messages that show «Not translated».
        var notTranslatedEventIDs = Set<String>()
        /// Every marker, valid or not: none has a row.
        var markerIDs = Set<TimelineItemIdentifier.UniqueID>()
        /// What this scan read from events' raw JSON, by event ID, for the next scan to take as known.
        var learnt = [String: KnownEvent]()
    }
    
    // AGENT-PLATFORM (1.0.4 hardening, lane AU's review): a raw JSON read is an FFI call that formats the whole item, and
    // every rebuild used to repeat it for each custom event; an event's type and content never change, so once is enough.
    /// What a scan read from an event's raw JSON: whether it is a marker, and which.
    enum KnownEvent: Equatable {
        case notMarker
        /// A marker; `nil` when its content names no message.
        case marker(Marker?)
    }

    /// Reads the markers and the messages they point at from a timeline's events.
    /// - Parameters:
    ///   - roomEvents: The room's live timeline, read for its markers and the agents' replies alone. A thread's or the
    ///     pinned list's messages are in their own timeline, while their markers, which name neither, are in the room's.
    ///   - known: What earlier scans read from events' raw JSON, by event ID. A marker redacted while the room is open
    ///     is redacted in place, with no raw JSON left to tell what it was.
    static func scan(_ itemProxies: [TimelineItemProxy],
                     roomEvents: [TimelineItemProxy] = [],
                     known: [String: KnownEvent] = [:],
                     joinedUserIDs: Set<String>,
                     ownUserID: String) -> Scan {
        var scan = Scan()
        // The raw JSON of an event no scan has read yet, noted for the next one when the SDK had it.
        func knownEvent(of item: EventTimelineItemProxy) -> KnownEvent? {
            if let eventID = item.id.eventID, let knownEvent = known[eventID] ?? scan.learnt[eventID] {
                return knownEvent
            }
            guard let event = rawEvent(of: item) else { return nil }
            let knownEvent: KnownEvent = event["type"] as? String == eventType
                ? .marker((event["content"] as? [String: Any]).flatMap { Marker(senderID: item.sender.id, content: $0) })
                : .notMarker
            if let eventID = item.id.eventID {
                scan.learnt[eventID] = knownEvent
            }
            return knownEvent
        }
        var markers = [Marker]()
        var messages = [String: Message]()
        // The agents' replies, by the event they reply to. Read only for a marked message.
        var agentReplies = [String: [EventTimelineItemProxy]]()
        // The agents' replies this device can't read: maybe a translation, so they count as one.
        var undecryptableAgentReplies = Set<String>()
        
        for case let .event(item) in itemProxies {
            guard case let .msgLike(content) = item.content else { continue }
            let isFromAgent = SpiralAgentID.isLocalAgent(item.sender.id, ownUserID: ownUserID)
            
            switch content.kind {
            case .other:
                guard case let .marker(marker) = knownEvent(of: item) else { continue }
                scan.markerIDs.insert(item.id.uniqueID)
                if let marker {
                    markers.append(marker)
                }
            case .message:
                guard let eventID = item.id.eventID else { continue }
                messages[eventID] = Message(senderID: item.sender.id, isRedacted: false)
                if isFromAgent, let repliedToID = content.inReplyTo?.eventId() {
                    agentReplies[repliedToID, default: []].append(item)
                }
            case .redacted:
                // The SDK's filter drops a redacted marker when it builds the timeline, but one redacted while the room
                // is open turns into a redacted item in place, its raw JSON gone.
                // A marker an earlier scan read is one whoever sent it; otherwise only an agent's raw type is asked.
                let isMarker = if let knownEvent = item.id.eventID.flatMap({ known[$0] }) {
                    knownEvent != .notMarker
                } else {
                    isFromAgent && knownEvent(of: item).map { $0 != .notMarker } == true
                }
                if isMarker {
                    scan.markerIDs.insert(item.id.uniqueID)
                    continue
                }
                guard let eventID = item.id.eventID else { continue }
                messages[eventID] = Message(senderID: item.sender.id, isRedacted: true)
            case .unableToDecrypt:
                if isFromAgent, let repliedToID = content.inReplyTo?.eventId() {
                    undecryptableAgentReplies.insert(repliedToID)
                }
            default:
                continue
            }
        }
        
        for case let .event(item) in roomEvents {
            guard case let .msgLike(content) = item.content else { continue }
            let isFromAgent = SpiralAgentID.isLocalAgent(item.sender.id, ownUserID: ownUserID)
            switch content.kind {
            case .other:
                if case let .marker(marker?) = knownEvent(of: item) {
                    markers.append(marker)
                }
            // A Tool's translation replies in the room, so it answers a pinned message from there.
            case .message:
                if isFromAgent, let repliedToID = content.inReplyTo?.eventId() {
                    agentReplies[repliedToID, default: []].append(item)
                }
            case .unableToDecrypt:
                if isFromAgent, let repliedToID = content.inReplyTo?.eventId() {
                    undecryptableAgentReplies.insert(repliedToID)
                }
            default:
                continue
            }
        }
        
        guard !markers.isEmpty else { return scan }
        
        // Only this timeline's messages can show a line, so only their replies are read (the room's markers name others).
        let markedEventIDs = Set(markers.map(\.parentEventID)).filter { messages[$0] != nil }
        let answeredEventIDs = markedEventIDs.filter { eventID in
            undecryptableAgentReplies.contains(eventID) || agentReplies[eventID]?.contains(where: isToolOutput) == true
        }
        scan.notTranslatedEventIDs = notTranslatedEventIDs(markers: markers,
                                                           messages: messages,
                                                           answeredEventIDs: answeredEventIDs,
                                                           joinedUserIDs: joinedUserIDs,
                                                           ownUserID: ownUserID)
        return scan
    }
    
    private static func isToolOutput(_ item: EventTimelineItemProxy) -> Bool {
        (rawEvent(of: item)?["content"] as? [String: Any])?[toolOutputKey] != nil
    }

    private static func rawEvent(of item: EventTimelineItemProxy) -> [String: Any]? {
        guard let json = item.item.lazyProvider.debugInfo().originalJson, let data = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
