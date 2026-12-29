//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007): an Interactive Post as a timeline
// row.
//
// Deliberately carries only what the event said. The artifact's bytes, the
// running app and its shared state all live elsewhere — the row is recycled
// whenever it leaves the screen, and anything expensive kept here would be
// built and thrown away with it.
//

import Foundation
import MatrixRustSDK

nonisolated struct InteractivePostRoomTimelineItem: EventBasedTimelineItemProtocol, Equatable {
    let id: TimelineItemIdentifier
    /// What a client shows when it cannot run the app: the post's title, or
    /// the newest action's `summary.line` once there is one.
    let body: String
    let timestamp: Date
    let isOutgoing: Bool
    let isEditable: Bool
    let canBeRepliedTo: Bool

    let sender: TimelineItemSender

    /// Where the artifact is and what shape it is, from the event itself.
    let post: SpiralAppPost
    /// Whether the event came unencrypted: with the room's encryption, Rust says whether it runs (1.0.5).
    var cameInClear = false

    var properties = RoomTimelineItemProperties()
}

extension TimelineViewState {
    /// AGENT-PLATFORM (1.0.5, posts in clear): whether a post or a draft of this room runs, by how it came
    /// (`cameInClear`) and the room's encryption now. Rust's rule, asked again whenever either changes.
    func postOpening(cameInClear: Bool) -> SpiralPostOpening {
        spiralPostOpening(cameInClear: cameInClear, encryption: roomEncryption)
    }
}

nonisolated extension EventBasedTimelineItemProtocol {
    /// AGENT-PLATFORM (1.0.5, posts in clear): true unless the item is a post or a draft that doesn't open in a room of
    /// this encryption. A refused one isn't forwarded (forwarded, it would arrive encrypted, as genuine) nor changed;
    /// `isForwardable(roomEncryption:)` asks it for the menu, the selection, its payload and VoiceOver alike.
    func opensIfAPost(roomEncryption: EncryptionState) -> Bool {
        let cameInClear: Bool
        switch self {
        case let post as InteractivePostRoomTimelineItem:
            cameInClear = post.cameInClear
        case let draft as InteractiveDraftRoomTimelineItem:
            cameInClear = draft.cameInClear
        default:
            return true
        }
        return spiralPostOpening(cameInClear: cameInClear, encryption: roomEncryption) == .opens
    }
}
