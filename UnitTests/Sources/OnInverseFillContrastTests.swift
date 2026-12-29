//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (RELEASE-1.0.5, «White on white in dark»): Spiral's on-solid ink is white in both themes, for the blue
// brand fill. Upstream also draws it on inverse fills, which are white in dark; those draw with the canvas colour instead.
//

@testable import Spiral
import SwiftUI
import Testing

struct OnInverseFillContrastTests {
    @Test("The remove button's cross reads 3:1 on its disc in both themes", arguments: [ColorScheme.light, .dark])
    func removeItemButton(colorScheme: ColorScheme) {
        #expect(RemoveItemButtonViewModifier.glyphColor.contrast(with: RemoveItemButtonViewModifier.discColor, in: colorScheme) >= 3)
    }
}

extension Color {
    /// WCAG's contrast ratio of two opaque colours, resolved in `colorScheme`.
    func contrast(with other: Color, in colorScheme: ColorScheme) -> Double {
        var environment = EnvironmentValues()
        environment.colorScheme = colorScheme
        let first = luminance(in: environment)
        let second = other.luminance(in: environment)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }
    
    /// Relative luminance, from `Color.Resolved`'s linear sRGB.
    private func luminance(in environment: EnvironmentValues) -> Double {
        let resolved = resolve(in: environment)
        return 0.2126 * Double(resolved.linearRed) + 0.7152 * Double(resolved.linearGreen) + 0.0722 * Double(resolved.linearBlue)
    }
}
