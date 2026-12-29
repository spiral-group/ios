//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): which answers say «This is AI, not a person» under their text
// (`~/Projects/docs/DESIGNS/ai-notice-line-1.0.5.png`). The server decides when; the app has no rule of its own.
//

import Foundation
import Synchronization

/// The server's mark on an assistant's answer that asks for the line «This is AI, not a person».
nonisolated enum SpiralAINotice {
    private static let limit = 2000
    private static let knownEvents = Mutex<[String: Bool]>([:])
    
    /// Whether a text message shows the line: the server marked it, and one of this server's agents sent it.
    static func isShown(on item: EventTimelineItemProxy, ownUserID: String) -> Bool {
        guard SpiralAgentID.isLocalAgent(item.sender.id, ownUserID: ownUserID), let eventID = item.id.eventID else { return false }
        if let isMarked = knownEvents.withLock({ $0[eventID] }) {
            return isMarked
        }
        // The raw JSON is an FFI call that formats the whole item, and every build goes through every row. The original
        // event never changes, an edit has its own JSON, so one read is enough.
        guard let json = item.item.lazyProvider.debugInfo().originalJson else { return false }
        let isMarked = isMarked(originalJSON: json)
        knownEvents.withLock { events in
            if events.count >= limit {
                events.removeAll()
            }
            events[eventID] = isMarked
        }
        return isMarked
    }
    
    /// Whether an event's content carries the mark: the JSON value `true`, nothing that merely reads like it.
    static func isMarked(originalJSON: String) -> Bool {
        // `JSONSerialization` would take the number 1 for `true`.
        (try? JSONDecoder().decode(Event.self, from: Data(originalJSON.utf8)))?.content.isMarked == true
    }
    
    static func purge() {
        knownEvents.withLock { $0.removeAll() }
    }
    
    private struct Event: Decodable {
        let content: Content
        
        struct Content: Decodable {
            let isMarked: Bool
            
            enum CodingKeys: String, CodingKey {
                case isMarked = "com.spiral.ai_notice"
            }
        }
    }
}
