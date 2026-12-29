//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

@testable import Spiral
import SwiftUI
import Testing

/// AGENT-PLATFORM (1.0.5): once something reads the screen, SwiftUI names a tab's button after the tab's icon.
@MainActor
@Suite(AccessibilityTree())
struct TabBarLabelsTests {
    private enum Tab { case calls }
    
    @Test("A tab's Compound icon says the tab's title, chosen or not, never its own name", arguments: [true, false])
    func compoundIcon(isSelected: Bool) async throws {
        let details = NavigationTabCoordinator<Tab>.TabDetails(tag: .calls, title: "Calls of all chats", icon: \.voiceCallSolid, selectedIcon: \.voiceCallSolid)
        #expect(try await spokenLabels(of: details, isSelected: isSelected) == ["Calls of all chats"])
    }
    
    @Test("A tab's own symbol never says its asset's name", arguments: [true, false])
    func symbol(isSelected: Bool) async throws {
        let details = NavigationTabCoordinator<Tab>.TabDetails(tag: .calls, title: "Calls of all chats", symbol: SpiralTabSymbol.calls)
        #expect(try await spokenLabels(of: details, isSelected: isSelected).subtracting(["", "Calls of all chats"]).isEmpty)
    }
    
    private func spokenLabels(of details: NavigationTabCoordinator<Tab>.TabDetails, isSelected: Bool) async throws -> Set<String> {
        let icon = details.iconView(for: .init(isSelected: isSelected, colorScheme: .light, colorSchemeContrast: .standard, legibilityWeight: .regular, displayScale: 3))
        
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.rootViewController = UIHostingController(rootView: icon)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100)) // The tree is built on the next pass of the run loop.
        
        return labels(in: window)
    }
    
    private func labels(in object: NSObject) -> Set<String> {
        let count = object.accessibilityElementCount()
        let elements = count == NSNotFound ? [] : (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
        let views = (object as? UIView)?.subviews ?? []
        return (elements + views).reduce(into: Set([object.accessibilityLabel].compactMap(\.self))) { $0.formUnion(labels(in: $1)) }
    }
}
