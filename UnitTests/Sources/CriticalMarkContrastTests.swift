//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (DECISIONS 2026-11-29, «Інший червоний на кружечку», «Кружечок #D14545»): a red mark drawn with
// white reads 3:1 in both themes, the floor for an icon.
//

@testable import Spiral
import SwiftUI
import Testing

struct CriticalMarkContrastTests {
    @Test("The red mark on the own bubble's white disc reads 3:1 in both themes", arguments: [ColorScheme.light, .dark])
    func ownBubbleDiscMark(colorScheme: ColorScheme) throws {
        let disc = try #require(OwnBubbleInk.solid.criticalMarkDisc)
        #expect(OwnBubbleStyle.criticalMark.contrast(with: disc, in: colorScheme) >= 3)
    }

    @Test("The white heart reads 3:1 on the like badge in both themes", arguments: [ColorScheme.light, .dark])
    func likeBadge(colorScheme: ColorScheme) {
        #expect(Color.compound.iconOnSolidPrimary.contrast(with: FeedActivityBadgeStyle.likeFill, in: colorScheme) >= 3)
    }
}
