//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 5.12): the small values around a
// post's artifact: where it was made and where it is published.
//
// AGENT-PLATFORM (1.0.5, `fix/1.0.5-post-reader-in-rust`): the container itself
// (`SPIRALv1`, a manifest and one module, addressed by the SHA-256 of the packed
// bytes) is packed and opened by Rust alone, as on Android: `spiralPostPackTemplate`
// for a template or a draft, `spiralPostOpen` for every reader. This file kept
// Swift's packer, reader and manifest until then.
//

import Foundation
import MatrixRustSDK

/// Where a generated post was made: a thread in the owner's DM with the agent.
nonisolated struct SpiralAppOrigin: Equatable {
    let roomID: String
    let threadRootEventID: String
}

/// The post a generation thread now edits — written into the thread by the
/// client as `com.spiral.live_post` when it publishes, replaces or reopens
/// one (§ 5.55). Its drafts then offer to update THAT post in place.
nonisolated struct SpiralLivePost: Equatable {
    let roomID: String
    let eventID: String
    let roomName: String

    static let contentKey = "com.spiral.live_post"
    /// A marker's body starts with this.
    static let bodyPrefix = "📌 "

    init(roomID: String, eventID: String, roomName: String) {
        self.roomID = roomID
        self.eventID = eventID
        self.roomName = roomName
    }

    /// AGENT-PLATFORM (1.0.4, spiral.21): the marker Rust read from the server (`Room.spiralPostLivePost`).
    init(_ marker: SpiralLivePostMarker) {
        self.init(roomID: marker.roomId, eventID: marker.eventId, roomName: marker.roomName)
    }

    /// The `m.text` that says so, in the thread `threadRootEventID`.
    func markerContent(action: String, body: String, threadRootEventID: String) -> String? {
        let content: [String: Any] = [
            "msgtype": "m.text",
            "body": Self.bodyPrefix + body,
            "m.relates_to": ["rel_type": "m.thread",
                             "event_id": threadRootEventID,
                             "is_falling_back": true,
                             "m.in_reply_to": ["event_id": threadRootEventID]],
            Self.contentKey: ["room_id": roomID, "event_id": eventID, "room_name": roomName, "action": action]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: content) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Where a thread opened from the catalogue publishes: the room «+» was
/// pressed in, which need not be the room the thread was made for (§ 5.56).
nonisolated struct SpiralPublishRoom: Equatable {
    let id: String
    let name: String
}
