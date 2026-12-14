//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0044 / ADR-0058; W6 § 6, § 8): the loaded timeline's word on tools. What an event says, the
// banner it makes with the room's read and which re-joins need that read again are Rust's
// (`spiral-platform::tools`); the app hands it each event once and keeps it while the event stays in the window.
//

import Foundation
import MatrixRustSDK

nonisolated enum SpiralToolsTimeline {
    /// The agent's tools state event. Only the factory's routing reads the type: what the event says is Rust's.
    static let stateEventType = "com.spiral.tools"
}

/// The window's events as Rust reads them for the tools, one per event, made when the event enters the window or its
/// item changes (an edit, a redaction), and let go once it leaves.
@MainActor
final class SpiralToolsTimelineWindow {
    /// Reads a membership item the timeline redacted live, with no original JSON left: `(eventID, userID,
    /// originServerTimestamp)`. The room's `spiralToolsRedactedMembership`, which fails only when the room's store
    /// couldn't be read twice in a row.
    typealias RedactedMembershipReader = @Sendable (String, String, Int64) async -> Result<SpiralToolsTimelineEvent, SpiralToolsRedactedMembershipError>

    private struct Entry {
        let item: EventTimelineItemProxy
        let event: Reading
    }

    /// A redacted membership's read by the room, and what the window says of it until the room has answered.
    private struct RoomRead {
        let task: Task<Result<SpiralToolsTimelineEvent, SpiralToolsRedactedMembershipError>, Never>
        /// The membership not settled: the banner reads it by the member's next membership in the window, as for
        /// a member state that doesn't name this event. Stands in for a read that failed.
        let unsettled: SpiralToolsTimelineEvent
    }

    /// An event read from its JSON, or a redacted membership the room is reading; its answer is kept with the entry.
    private enum Reading {
        case read(SpiralToolsTimelineEvent)
        case byRoom(RoomRead)
    }

    private let ownUserID: String
    private let readRedactedMembership: RedactedMembershipReader
    private var entries: [String: Entry] = [:]

    init(ownUserID: String, readRedactedMembership: @escaping RedactedMembershipReader) {
        self.ownUserID = ownUserID
        self.readRedactedMembership = readRedactedMembership
    }

    /// The window's events in timeline order. The timeline keeps an item's proxy while the item is unchanged, so an
    /// event is read again only for a new proxy. A local echo, with no event id or JSON yet, waits for the server's.
    /// A membership with no JSON, redacted live, is read by the room; every membership counts, whoever's.
    func events(of timelineItems: [TimelineItemProxy]) async -> [SpiralToolsTimelineEvent] {
        var kept: [String: Entry] = [:]
        var readings: [Reading] = []
        for timelineItem in timelineItems {
            guard case .event(let item) = timelineItem, let eventID = item.id.eventID, kept[eventID] == nil else { continue }
            let entry: Entry
            if let held = entries[eventID], held.item === item {
                entry = held
            } else {
                guard let reading = read(item, eventID: eventID) else { continue }
                entry = Entry(item: item, event: reading)
            }
            kept[eventID] = entry
            readings.append(entry.event)
        }
        // Kept before any wait, so a later call sees this window's readings whichever call finishes first.
        entries = kept
        var events: [SpiralToolsTimelineEvent] = []
        for reading in readings {
            switch reading {
            case .read(let event):
                events.append(event)
            case .byRoom(let roomRead):
                switch await roomRead.task.value {
                case .success(let event):
                    events.append(event)
                case .failure:
                    // AGENT-PLATFORM (1.0.4, SDK spiral.23): the store couldn't be read. That says neither «no
                    // membership» nor «still here»: the membership stays unsettled for this banner and isn't kept,
                    // so the timeline's next diff asks the room again.
                    forget(roomRead)
                    events.append(roomRead.unsettled)
                }
            }
        }
        return events
    }

    /// Lets go of a failed room read, unless a later window has already put another reading in its place.
    private func forget(_ roomRead: RoomRead) {
        let held = entries.first { _, entry in
            if case .byRoom(let held) = entry.event { held.task == roomRead.task } else { false }
        }
        if let eventID = held?.key {
            entries[eventID] = nil
        }
    }

    private func read(_ item: EventTimelineItemProxy, eventID: String) -> Reading? {
        if let rawJSON = item.item.lazyProvider.debugInfo().originalJson {
            return .read(spiralToolsTimelineEvent(rawJson: rawJSON, ownUserId: ownUserID))
        }
        guard case .roomMembership(let userID, _, _, _) = item.content else { return nil }
        let timestamp = Int64(item.item.timestamp)
        let read = readRedactedMembership
        let unsettled = spiralToolsRedactedMembershipEvent(eventId: eventID, userId: userID, originServerTsMs: timestamp,
                                                           memberStateJson: nil, ownUserId: ownUserID)
        return .byRoom(RoomRead(task: Task { await read(eventID, userID, timestamp) }, unsettled: unsettled))
    }
}
