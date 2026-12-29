//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.3; 1.0.5, SDK spiral.5): who an account is, by its
// Matrix ID: Rust's `spiral_account_kind` (`spiral-platform`), one rule for
// both apps (2026-12-20, shared rules are decided once in Rust). People
// search shows only people (operator, 2026-11-19: «сервісних користувачів не
// шукаєм в пошуку тільки людей»); presence and feed sharing leave out the
// bridges' puppets and bots.
//

import Foundation
import MatrixRustSDK

nonisolated enum SpiralServiceAccount {
    /// Whether `userID` is not a person on `ownServerName`, the server this
    /// session lives on: an assistant, an agent, a bridge's puppet or bot, or
    /// a service. Another server's ID is a person: the namespaces are our own
    /// registrations, and a foreign `@telegrambot` may be a person there.
    static func isService(_ userID: String, ownServerName: String) -> Bool {
        spiralAccountKind(userId: userID, ownServerName: ownServerName) != .person
    }

    /// Whether `userID` is a puppet or bot of one of our bridges (Telegram,
    /// WhatsApp, Instagram), on `ownServerName`.
    static func isBridge(_ userID: String, ownServerName: String) -> Bool {
        spiralAccountKind(userId: userID, ownServerName: ownServerName) == .bridge
    }

    /// The server name of a Matrix ID, `nil` when it has none.
    static func serverName(of userID: String) -> String? {
        guard let colon = userID.firstIndex(of: ":") else { return nil }
        let serverName = userID[userID.index(after: colon)...]
        return serverName.isEmpty ? nil : String(serverName)
    }
}
