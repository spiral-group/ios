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
        #expect(contrast(OwnBubbleStyle.criticalMark, disc, in: colorScheme) >= 3)
    }

    @Test("The white heart reads 3:1 on the like badge in both themes", arguments: [ColorScheme.light, .dark])
    func likeBadge(colorScheme: ColorScheme) {
        #expect(contrast(.compound.iconOnSolidPrimary, FeedActivityBadgeStyle.likeFill, in: colorScheme) >= 3)
    }

    // MARK: - Helpers

    /// WCAG's contrast ratio of two opaque colours, resolved in `colorScheme`.
    private func contrast(_ first: Color, _ second: Color, in colorScheme: ColorScheme) -> Double {
        var environment = EnvironmentValues()
        environment.colorScheme = colorScheme
        let lighter = max(luminance(first, in: environment), luminance(second, in: environment))
        let darker = min(luminance(first, in: environment), luminance(second, in: environment))
        return (lighter + 0.05) / (darker + 0.05)
    }
    
    /// Relative luminance, from `Color.Resolved`'s linear sRGB.
    private func luminance(_ color: Color, in environment: EnvironmentValues) -> Double {
        let resolved = color.resolve(in: environment)
        return 0.2126 * Double(resolved.linearRed) + 0.7152 * Double(resolved.linearGreen) + 0.0722 * Double(resolved.linearBlue)
    }
}
