//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import SwiftUI

// An identifier — a Matrix ID, a room alias, a server name, a device ID — is laid out as text in no language, so it
// still wraps where the line runs out, at a character, but never with an inserted hyphen.
//
// From iOS 27 the system hyphenates `Text` at the accessibility sizes, and a hyphen is a legal character in a Matrix
// ID: «@dave:spi-ral.md» named somebody else (1.0.4 plan, «iOS 27.2 hyphenates Matrix IDs»). SwiftUI has no public
// switch for hyphenation, but it follows the text's language, and `zxx` (BCP 47: no linguistic content) has no
// hyphenation rules. The language is set on the run (`languageIdentifier`), not with `typesettingLanguage(_:)`: that
// modifier also sets the VoiceOver speech language to `zxx`, while the run's language leaves speech to the system.

public extension AttributedString {
    /// An identifier run, which never hyphenates; append it to a longer line («Online · @x:server»).
    init(identifier: String) {
        self.init(identifier)
        self.languageIdentifier = Self.identifierLanguage
    }

    /// BCP 47's «no linguistic content». Compound's `ListRowLabel.descriptionText` repeats it for a row description
    /// marked `listRowDescriptionIsIdentifier`, as Compound can't import this package: change both together.
    static let identifierLanguage = "zxx"
}

public extension Text {
    /// An identifier, which never hyphenates.
    ///
    /// - Parameter isEnabled: `false` shows `identifier` as plain verbatim text, for a line that is an identifier
    ///   only sometimes (a name that falls back to an ID).
    init(identifier: String, isEnabled: Bool = true) {
        if isEnabled {
            self.init(AttributedString(identifier: identifier))
        } else {
            self.init(verbatim: identifier)
        }
    }
}

public extension String {
    /// Whether this reads as a Matrix identifier: a sigil (`@`, `#`, `!`) and a server part.
    var looksLikeMatrixIdentifier: Bool {
        guard let sigil = first else { return false }
        return "@#!".contains(sigil) && contains(":")
    }
}
