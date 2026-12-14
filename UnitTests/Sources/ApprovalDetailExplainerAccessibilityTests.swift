//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

@testable import Spiral
import SwiftUI
import Testing

/// AGENT-PLATFORM (1.0.4, Android's spec-refresh review 2026-11-29): «…with the message below if you approve» speaks of
/// a decision still to make, so a first-contact card says it only while it waits.
@MainActor
@Suite(AccessibilityTree())
struct ApprovalDetailExplainerAccessibilityTests {
    @Test(arguments: [ApprovalState.approved, .rejected, .expired, .edited(newBody: "Hi! How can I help?")])
    func aClosedCardDropsTheExplainer(state: ApprovalState) async throws {
        let detail = ApprovalDetailScreen_Previews.decided(state, from: ApprovalDetailScreen_Previews.firstContactFixture)

        let labels = try await Self.labels(of: detail, until: \.viewState.isClosed)

        #expect(labels.contains { $0.contains(UntranslatedL10n.screenApprovalDetailVisitorTitle) }, "the visitor's heading stays")
        #expect(!labels.contains { $0.contains(UntranslatedL10n.screenApprovalDetailVisitorExplainer) })
    }

    @Test
    func aPendingCardKeepsTheExplainer() async throws {
        let labels = try await Self.labels(of: ApprovalDetailScreen_Previews.firstContactFixture, until: \.viewState.hasLoaded)

        #expect(labels.contains { $0.contains(UntranslatedL10n.screenApprovalDetailVisitorExplainer) })
    }

    /// The labels of the card's screen once `isRead` says it shows the card.
    private static func labels(of detail: ApprovalDetail,
                               until isRead: KeyPath<ApprovalDetailScreenViewModel.Context, Bool>) async throws -> [String] {
        let viewModel = ApprovalDetailScreen_Previews.makeViewModel(state: .loaded(detail))
        let loaded = deferFulfillment(viewModel.context.observe(isRead)) { $0 }
        let host = UIHostingController(rootView: ElementNavigationStack { ApprovalDetailScreen(context: viewModel.context) })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 900))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try await loaded.fulfill()
        try await Task.sleep(for: .milliseconds(200)) // The tree follows the state on the next pass.
        return AccessibilityElements.all(in: host.view).compactMap(\.accessibilityLabel)
    }
}

private extension ApprovalDetailScreenViewState {
    var hasLoaded: Bool {
        if case .loaded = loadState { true } else { false }
    }
}
