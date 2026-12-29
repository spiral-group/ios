//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import MatrixRustSDK
@testable import Spiral
import SpiralComponents
import SwiftUI
import Testing

/// The assistant's page shows its name on one line and its role under it, instead of the whole display name in two
/// heavy lines.
struct NativeCallAssistantTitleTests {
    @Test
    func theRoleAfterTheDotGoesUnderTheName() {
        let title = NativeCallAssistantTitle(displayName: "Alex Sample · assistant")
        #expect(title.name == "Alex Sample")
        #expect(title.role == "assistant")

        let russian = NativeCallAssistantTitle(displayName: "Мира Тестова · ассистент")
        #expect(russian.name == "Мира Тестова")
        #expect(russian.role == "ассистент")
    }

    @Test
    func aNameWithADotOfItsOwnSplitsAtTheLastOne() {
        let title = NativeCallAssistantTitle(displayName: "Studio · North · assistant")
        #expect(title.name == "Studio · North")
        #expect(title.role == "assistant")
    }

    @Test
    func aNameWithoutARoleStaysWhole() {
        #expect(NativeCallAssistantTitle(displayName: "Anna") == NativeCallAssistantTitle(name: "Anna", role: nil))
        #expect(NativeCallAssistantTitle(displayName: " · assistant").role == nil)
        #expect(NativeCallAssistantTitle(displayName: "Anna ·").name == "Anna ·")
        #expect(NativeCallAssistantTitle(displayName: "").name.isEmpty)
    }

    /// A row, a header or a sender line gives way in the owner's part and keeps the role whole («Andrii · assistan» was a
    /// role cut mid-word, dev walk 2026-12-07).
    @Test
    func aNameLineSplitsTheRoleOffAtTheLastDot() {
        #expect(SpiralAgentNameLine.parts(of: "Andrii · assistant").map { [$0.owner, $0.role] } == ["Andrii", "assistant"])
        #expect(SpiralAgentNameLine.parts(of: "Studio · North · assistant").map { [$0.owner, $0.role] } == ["Studio · North", "assistant"])
        #expect(SpiralAgentNameLine.parts(of: "Andrii\u{00A0}· assistant").map { [$0.owner, $0.role] } == ["Andrii", "assistant"])
        #expect(SpiralAgentNameLine.parts(of: "Andrii") == nil)
        #expect(SpiralAgentNameLine.parts(of: " · assistant") == nil)
        #expect(SpiralAgentNameLine.parts(of: "Andrii · ") == nil)
    }

    /// The two parts follow the name's direction, not the screen's: a Latin name in an Arabic screen read «· assistantApp
    /// Review» when they followed the screen.
    @Test
    func aNameLineReadsInTheNamesOwnDirection() {
        #expect(SpiralAgentNameLine.layoutDirection(of: "App Review · assistant") == .leftToRight)
        #expect(SpiralAgentNameLine.layoutDirection(of: "Мира Тестова · ассистент") == .leftToRight)
        #expect(SpiralAgentNameLine.layoutDirection(of: "سارة أحمد · مساعد") == .rightToLeft)
        #expect(SpiralAgentNameLine.layoutDirection(of: "דנה כהן · assistant") == .rightToLeft)
        // The first letter decides; digits and marks before it don't.
        #expect(SpiralAgentNameLine.layoutDirection(of: "«1» سارة · assistant") == .rightToLeft)
        #expect(SpiralAgentNameLine.layoutDirection(of: "1 Sara · مساعد") == .leftToRight)
        #expect(SpiralAgentNameLine.layoutDirection(of: "123 · 456") == .leftToRight)
    }

    /// A long name in a long language at large text: the role stays whole and the owner's name gives way down to a few
    /// letters and «…», never less (it showed a sliver of its first letter); where even that doesn't fit, the whole line is
    /// cut at its end.
    @Test
    func theOwnersNameNeverGetsLessThanAFewLetters() {
        func arrangement(_ width: CGFloat?) -> SpiralAgentNameLine.Arrangement {
            SpiralAgentNameLine.arrangement(width: width, ownerWidth: 120, leastOwnerWidth: 40, dotWidth: 10, roleWidth: 70)
        }
        #expect(arrangement(nil) == .split(ownerWidth: 120))
        #expect(arrangement(400) == .split(ownerWidth: 120), "With room the name is whole")
        #expect(arrangement(150) == .split(ownerWidth: 70), "The owner's name gives way, the role doesn't")
        #expect(arrangement(120) == .split(ownerWidth: 40), "Down to a few letters and «…»")
        #expect(arrangement(115) == .whole, "Less than that is a sliver: the whole line is cut instead")
        #expect(arrangement(30) == .whole)
        for width in stride(from: CGFloat(0), through: 300, by: 1) {
            if case .split(let ownerWidth) = arrangement(width) {
                #expect(ownerWidth >= 40, "At \(width) pt the owner's name had \(ownerWidth) pt")
            }
        }
        // A short name needs no more than itself.
        #expect(SpiralAgentNameLine.arrangement(width: 110, ownerWidth: 25, leastOwnerWidth: 25, dotWidth: 10, roleWidth: 70)
            == .split(ownerWidth: 25))

        #expect(SpiralAgentNameLine.leastOwner("Olena Kovalenko") == "Ole…")
        #expect(SpiralAgentNameLine.leastOwner("سارة أحمد") == "سار…")
        #expect(SpiralAgentNameLine.leastOwner("Ann") == "Ann")
    }

    /// The width the line measured itself at, arranged again: the same arrangement. Widths in thirds of a point add up
    /// differently in another order; the old two sums cut a name that fits and turned the narrowest name into the whole line.
    @Test
    func aLinesOwnWidthKeepsItsArrangement() {
        let dot: CGFloat = 14 / 3
        let role: CGFloat = 200 / 3
        for thirds in 30...450 {
            let owner = CGFloat(thirds) / 3
            let fits = SpiralAgentNameLine.lineWidth(ownerWidth: owner, dotWidth: dot, roleWidth: role)
            #expect(SpiralAgentNameLine.arrangement(width: fits, ownerWidth: owner, leastOwnerWidth: owner / 2, dotWidth: dot,
                                                    roleWidth: role) == .split(ownerWidth: owner),
                    "A name that fits exactly is whole, at \(thirds)/3")
            #expect(SpiralAgentNameLine.arrangement(width: fits - 0.25, ownerWidth: owner, leastOwnerWidth: owner / 2,
                                                    dotWidth: dot, roleWidth: role) == .split(ownerWidth: owner),
                    "A hair less is the same width, at \(thirds)/3")

            // The edge: the least of the name, a few letters and «…», and the role, exactly.
            let least = owner
            let edge = SpiralAgentNameLine.lineWidth(ownerWidth: least, dotWidth: dot, roleWidth: role)
            let atTheEdge = SpiralAgentNameLine.arrangement(width: edge, ownerWidth: least + 40, leastOwnerWidth: least,
                                                            dotWidth: dot, roleWidth: role)
            guard case .split(let ownerWidth) = atTheEdge else {
                Issue.record("The least of the name and the role fit, at \(thirds)/3: \(atTheEdge)")
                continue
            }
            #expect(ownerWidth >= least && ownerWidth < least + 0.01, "Never less than the least of the name, at \(thirds)/3")
        }
    }

    /// The dot is drawn as it is: as a key to translate, a doubled language drew it twice, «App Revi… ·  · assistant».
    @Test
    func theDotIsNeverTranslated() {
        let dot = "\u{00A0}·\u{00A0}"
        #expect(Text(verbatim: dot) != Text(LocalizedStringKey(dot)), "A text as it is and a text to translate differ")
        #expect(SpiralAgentNameLine.dot == Text(verbatim: dot))
    }

    /// The assistant's page says only what its Aura can't: an error, a recording. Speaking, listening, waiting and the
    /// like are the ring's to show (operator, 2026-11-08); the interpreter's language is the avatar's badge (L12).
    @Test
    func thePageLineSaysOnlyWhatTheRingCant() {
        #expect(NativeCallAgentStatusCopy.assistantPageLine(.airing(airing: .conversation)) == nil)
        #expect(NativeCallAgentStatusCopy.assistantPageLine(.idle(role: .conversation, languages: [])) == nil)
        #expect(NativeCallAgentStatusCopy.assistantPageLine(.idle(role: .waiting, languages: [])) == nil)
        #expect(NativeCallAgentStatusCopy.assistantPageLine(.idle(role: nil, languages: [])) == nil)

        #expect(NativeCallAgentStatusCopy.assistantPageLine(.failure) == UntranslatedL10n.screenNativeCallAgentBlockNotDelivered)
        #expect(NativeCallAgentStatusCopy.assistantPageLine(.idle(role: .recording, languages: []))
            == UntranslatedL10n.screenNativeCallAgentBlockRecording)

        // L12: no "my · neighbour" pair under the timer.
        #expect(NativeCallAgentStatusCopy.assistantPageLine(.airing(airing: .translation(languages: ["uk", "es"]))) == nil)
        #expect(NativeCallAgentStatusCopy.assistantPageLine(.idle(role: nil, languages: ["uk", "es"])) == nil)
    }
}

extension NativeCallAssistantTitle {
    init(name: String, role: String?) {
        self.init(displayName: role.map { "\(name) · \($0)" } ?? name)
    }
}
