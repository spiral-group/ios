//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Compound
import SwiftUI

extension View {
    func overlayRemoveItemButton(action: @escaping () -> Void) -> some View {
        modifier(RemoveItemButtonViewModifier(action: action))
    }
}

// AGENT-PLATFORM: internal, not private, so the glyph's contrast on the disc is tested.
struct RemoveItemButtonViewModifier: ViewModifier {
    // AGENT-PLATFORM: upstream inks the × with `iconOnSolidPrimary`, which its tokens alias to `theme.bg`. Spiral's
    // token fork pins on-solid to white in both themes, so on the inverse `iconPrimary` disc (white in dark) the ×
    // vanished. `bgCanvasDefault` IS `theme.bg`, as in `PillView`.
    static var glyphColor: Color { .compound.bgCanvasDefault }
    static var discColor: Color { .compound.iconPrimary }
    
    let action: () -> Void
    
    func body(content: Content) -> some View {
        content
            .inverseMask(alignment: .topTrailing) {
                closeButtonLabel
                    .hidden()
                    .padding(2)
                    .overlay { Circle() }
                    .offset(x: 2, y: -2)
            }
            .overlay(alignment: .topTrailing) {
                Button(action: action) {
                    closeButtonLabel
                }
            }
    }
    
    var closeButtonLabel: some View {
        CompoundIcon(\.close, size: .custom(12), relativeTo: .compound.bodySM)
            .foregroundStyle(Self.glyphColor) // AGENT-PLATFORM
            .padding(2)
            .background(Self.discColor, in: Circle()) // AGENT-PLATFORM
    }
}
