//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Compound
import Foundation
@testable import SpiralComponents
import SwiftUI
import Testing

/// 1.0.4: iOS 27 hyphenated Matrix IDs at the accessibility sizes («@dave:spi-ral.md»). An identifier is typeset in no
/// language, and the screens tell an ID from a name by its shape.
struct IdentifierTextTests {
    @Test
    func anIDHasASigilAndAServerPart() {
        #expect("@a:b".looksLikeMatrixIdentifier)
        #expect("#r:s".looksLikeMatrixIdentifier)
        #expect("!id:s".looksLikeMatrixIdentifier)
        #expect(!"@nocolon".looksLikeMatrixIdentifier)
        #expect(!"".looksLikeMatrixIdentifier)
        #expect(!"Dave: back soon".looksLikeMatrixIdentifier)
        #expect(!"5 members".looksLikeMatrixIdentifier)
    }

    /// The language goes on the run, so the hyphenation rules are gone and VoiceOver keeps the system's voice:
    /// `typesettingLanguage(_:)` set the speech language to `zxx` as well.
    @Test
    func anIdentifierRunIsInNoLanguageAndKeepsItsText() {
        let run = AttributedString(identifier: "@dave:spiral.md")
        #expect(String(run.characters) == "@dave:spiral.md")
        #expect(run.languageIdentifier == "zxx")
    }

    /// Compound's row description is an identifier only where a screen says so; every other row is laid out as before.
    @Test
    func aRowDescriptionIsNotAnIdentifierUnlessMarked() {
        #expect(EnvironmentValues().listRowDescriptionIsIdentifier == false)
    }

    /// The agent card's status line: only the address is a run in no language, after a status too.
    @Test
    func onlyTheAddressInTheStatusLineIsAnIdentifierRun() {
        let line = SpiralAgentStatusLine.text(statusTitle: "Online", details: "@x:server", separator: " · ")
        #expect(String(line.characters) == "Online\u{00A0}· @x:server")
        let runs = line.runs.map { (String(line[$0.range].characters), $0.languageIdentifier) }
        #expect(runs.count == 2)
        #expect(runs.first?.0 == "Online\u{00A0}· ")
        #expect(runs.first?.1 == nil)
        #expect(runs.last?.0 == "@x:server")
        #expect(runs.last?.1 == "zxx")

        let addressOnly = SpiralAgentStatusLine.text(statusTitle: nil, details: "@x:server", separator: " · ")
        #expect(addressOnly.runs.map(\.languageIdentifier) == ["zxx"])

        let facts = SpiralAgentStatusLine.text(statusTitle: "Online", details: "4 chats · 2 tools", separator: " · ")
        #expect(String(facts.characters) == "Online\u{00A0}· 4 chats\u{00A0}· 2 tools")
        #expect(facts.runs.allSatisfy { $0.languageIdentifier == nil })
    }
}
