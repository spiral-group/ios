//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import SwiftUI

/// Whether the person scrolled to the end of the list: once a scroll, and only one that goes towards the end. Each asking
/// has Rust read about a hundred more calls of the server, so the list opening with its end in sight, rows that come, and
/// the way back up are none; a list too short to scroll goes on by itself.
struct CallsEndOfList {
    private var isScrolling = false
    private var hasAsked = false
    private var lastOffset: CGFloat?
    
    mutating func setScrolling(_ isScrolling: Bool) {
        if isScrolling, !self.isScrolling { hasAsked = false }
        self.isScrolling = isScrolling
    }
    
    /// True at the one moment of a scroll to ask at.
    mutating func reached(offset: CGFloat, isNearEnd: Bool) -> Bool {
        defer { lastOffset = offset }
        guard isScrolling, !hasAsked, isNearEnd, let lastOffset, offset > lastOffset else { return false }
        hasAsked = true
        return true
    }
}

extension View {
    /// Runs `action` once each time the person scrolls to the end of this list.
    func onScrollToEnd(_ action: @escaping () -> Void) -> some View {
        modifier(ScrollToEndModifier(action: action))
    }
}

private struct ScrollToEndModifier: ViewModifier {
    /// About three rows and the loader under them.
    private static let nearEnd: CGFloat = 400
    
    private struct Spot: Equatable {
        /// From the top at rest; pulled further up it is still the top, so its way back isn't one towards the end.
        let offset: CGFloat
        let isNearEnd: Bool
    }
    
    let action: () -> Void
    
    @State private var end = CallsEndOfList()
    
    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase in end.setScrolling(phase.isScrolling) }
            .onScrollGeometryChange(for: Spot.self) { geometry in
                Spot(offset: max(0, geometry.contentOffset.y + geometry.contentInsets.top),
                     isNearEnd: geometry.contentSize.height - geometry.visibleRect.maxY < Self.nearEnd)
            } action: { _, spot in
                if end.reached(offset: spot.offset, isNearEnd: spot.isNearEnd) { action() }
            }
    }
}
