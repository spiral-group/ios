//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): a chat nobody else is in, in the reader's language. Which chat that is says Rust, by the very name
// the SDK gives it: its own words, «Empty Room (was …)», are English whatever the language, and nothing here reads them.
//
// The app takes a room's name out of a `RoomInfo` in two places, `RoomInfoProxy` and `RoomSummaryProvider`; both ask here, so
// every screen has the same one. A notification has no raw name to ask with (`spiral_empty_chat.rs`) and keeps the SDK's.
//

import MatrixRustSDK

nonisolated extension RoomInfo {
    /// «Olena (not in chat)», or «Empty chat» with nobody known; nil for a chat with somebody in it or with a name of its own.
    var spiralEmptyTitle: String? {
        guard let displayName else { return nil }
        return switch spiralEmptyChat(displayName: displayName, rawName: rawName, canonicalAlias: canonicalAlias) {
        case .was(let names): UntranslatedL10n.commonEmptyChatWas(names)
        case .nobodyKnown: UntranslatedL10n.commonEmptyChat
        case nil: nil
        }
    }
    
    /// The room's name to show.
    var spiralDisplayName: String? {
        spiralEmptyTitle ?? displayName
    }
    
    /// The name an editor begins from. An emptied chat has the raw one, none, or the app's words would be saved as its name;
    /// any other has the shown one, also where it is made of the chat's people.
    var spiralEditableName: String? {
        spiralEmptyTitle == nil ? displayName : rawName
    }
}
