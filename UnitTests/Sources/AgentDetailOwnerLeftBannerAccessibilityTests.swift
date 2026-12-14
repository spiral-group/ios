//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

@testable import Spiral
import SwiftUI
import Testing

/// AGENT-PLATFORM (1.0.4, operator 2026-11-29 «Як на Android»): the owner-left banner only explains and points at the
/// hero's Message above it; the page has one Message button.
@MainActor
@Suite(AccessibilityTree())
struct AgentDetailOwnerLeftBannerAccessibilityTests {
    @Test
    func theBannerHasNoButtonOfItsOwn() async throws {
        let viewModel = AgentDetailScreen_Previews.makeViewModel(ownerDMReachable: false)
        let host = try await Self.host(AgentDetailScreen(context: viewModel.context))
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.showsOwnerDMUnreachableBanner)) { $0 }
        try await loaded.fulfill()
        try await Task.sleep(for: .milliseconds(100)) // The tree follows the state on the next pass.

        let elements = AccessibilityElements.all(in: host.view)
        let banner = UntranslatedL10n.screenAgentDetailOwnerDmUnreachable(viewModel.context.viewState.displayName)
        #expect(elements.contains { $0.accessibilityLabel?.contains(banner) == true }, "the banner shows")
        let messageButtons = elements.filter { $0.accessibilityLabel == L10n.actionMessage && $0.accessibilityTraits.contains(.button) }
        let buttons = elements.filter { $0.accessibilityTraits.contains(.button) }.compactMap(\.accessibilityLabel)
        #expect(messageButtons.count == 1, "only the hero's Message; buttons: \(buttons)")
    }

    private static func host(_ view: some View) async throws -> UIViewController {
        let host = UIHostingController(rootView: ElementNavigationStack { view })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 900))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100)) // The tree is built on the next pass of the run loop.
        return host
    }
}

/// Every element of a hosted SwiftUI tree, as VoiceOver walks it.
@MainActor
enum AccessibilityElements {
    /// Each once: an element can be both a view's accessibility child and its subview.
    static func all(in object: NSObject) -> [NSObject] {
        var seen = Set<ObjectIdentifier>()
        var found: [NSObject] = []
        collect(object, seen: &seen, into: &found)
        return found
    }

    private static func collect(_ object: NSObject, seen: inout Set<ObjectIdentifier>, into found: inout [NSObject]) {
        guard seen.insert(ObjectIdentifier(object)).inserted else { return }
        found.append(object)
        let count = object.accessibilityElementCount()
        let elements = count == NSNotFound ? [] : (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
        let views = (object as? UIView)?.subviews ?? []
        for child in elements + views {
            collect(child, seen: &seen, into: &found)
        }
    }
}
