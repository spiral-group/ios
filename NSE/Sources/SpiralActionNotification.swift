//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, § 5.73): «your move», as the NSE shows it.
// AGENT-PLATFORM (1.0.4, I2 on iOS, W9 § 4.9 and § 7): read by the shared Rust
// crate (`spiralActionNotification`): only an action every reader takes as one
// of the post it names pushes, its mentions within the bounds (D16), the line
// for the empty language first.
//
// A move is a `com.spiral.app.action`. When the app names the next player,
// the action carries `m.mentions`, and the mention rule pushes it to that
// person alone. The SDK has no content type for a custom event, so the NSE
// reads the event's own JSON — the notification item carries it, decrypted —
// through this. Compiled into the app as well, for its tests.
//

import Foundation
import MatrixRustSDK

nonisolated struct SpiralActionNotification: Equatable {
    /// Why the app pinged — `summary.notify_kind` (§ 5.74). What the push
    /// says before the line; a post that names no kind, or one this app
    /// doesn't know, is «your move».
    let kind: SpiralNotifyKind

    /// The action's `summary.line` for the reader (W9 § 4.9): a line written
    /// for the empty language first, then the reader's, English, the smallest
    /// key; cleaned, cut and trimmed. Nil when blank.
    let line: String?

    /// The post the move was made in — its `m.reference`. A tap opens the room
    /// on it (§ 5.82): the move itself is hidden, the post is what to answer.
    let postEventID: String

    /// Nil unless `rawEvent` is an action that mentions `receiverID`: an
    /// action naming someone else is nobody's notification on this phone.
    init?(rawEvent: String, receiverID: String, language: String = Self.readerLanguage) {
        guard let notification = spiralActionNotification(rawEvent: rawEvent, receiverId: receiverID, language: language) else {
            return nil
        }
        kind = notification.kind
        line = notification.line
        postEventID = notification.postEventId
    }

    /// «Your move · emm2 placed O»; the kind alone when the move wrote no
    /// line; a plain mention is its line — the title already says who.
    var body: String {
        guard let prefix = kind.prefix else {
            return line ?? UntranslatedL10n.notificationInteractivePostMention
        }
        return line.map { [prefix, $0].joined(separator: .listSeparator) } ?? prefix
    }

    /// The first of the app's own languages as a primary subtag — the one
    /// `UntranslatedL10n` answers in, so the two halves of the body agree.
    static var readerLanguage: String {
        let preferred = Bundle.overrideLocalizations?.first ?? Bundle.app.preferredLocalizations.first ?? "en"
        return preferred.split(separator: "-").first.map { $0.lowercased() } ?? "en"
    }
}

private nonisolated extension SpiralNotifyKind {
    var prefix: String? {
        switch self {
        case .turn: UntranslatedL10n.notificationInteractivePostYourMove
        case .challenge: UntranslatedL10n.notificationInteractivePostChallenge
        case .record: UntranslatedL10n.notificationInteractivePostRecord
        case .result: UntranslatedL10n.notificationInteractivePostResult
        case .mention: nil
        }
    }
}
