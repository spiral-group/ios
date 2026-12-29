//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: invite links (Brief 0073 / ADR-0008).
//

import Foundation

/// The invitation a person opened the app with, remembered in
/// `AppSettings.pendingInvite` until the first session uses it.
nonisolated struct PendingInvite: Codable, Hashable {
    let token: String
    /// Known when the public landing endpoint answered before the
    /// person reached the start screen; a campaign token has none.
    var inviterDisplayName: String?
    var inviterUserID: String?
    
    var link: SpiralInviteLink? {
        SpiralInviteLink(token: token)
    }
}

/// AGENT-PLATFORM (1.0.5): an invitation the server answered can't be used. Only its own answer makes one: no network, or an
/// answer the app can't read, never does. Kept in memory alone (`AppSettings.deadInvitation`), so a later start isn't told of it.
nonisolated struct DeadInvitation: Codable, Hashable {
    enum Reason: String, Codable, CaseIterable {
        case expired
        /// Everybody it allowed has joined.
        case usedUp
        /// The server knows no such invitation, or it was taken back.
        case unknown
    }
    
    let token: String
    let reason: Reason
}
