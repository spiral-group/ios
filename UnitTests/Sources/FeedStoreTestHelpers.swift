//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: feed (decision 289). The session's store and engagement
// controller as the feed suites build them.
//

import Foundation
@testable import Spiral
import Testing

extension FeedEngagementController {
    /// A fresh store over `service`, for the person `@me:spiral.md`.
    static func make(_ service: FeedServiceProtocol,
                     userIndicatorController: UserIndicatorControllerProtocol = UserIndicatorControllerMock(),
                     currentUserID: String = "@me:spiral.md") -> FeedEngagementController {
        FeedEngagementController(store: FeedStore.standalone(feedService: service, currentUserID: currentUserID),
                                 userIndicatorController: userIndicatorController)
    }
}

extension FeedStore {
    /// Waits until the store has no work on its way (`hasWorkOnItsWay`: reads and sends running, a mirror sync
    /// scheduled, the core's effects and notices not yet on the main queue). What the core decided and its driver
    /// hasn't handed over is not seen through the FFI (no flush, no `is_reading` on the feed core), so it must also stay
    /// so for one more round. Fails the test after 10 s.
    func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var quietRounds = 0
        while quietRounds < 2 {
            guard ContinuousClock.now < deadline else {
                Issue.record("FeedStore.settle: work still on its way after 10 s (\(rereadTasks.count) reads or sends running)",
                             sourceLocation: sourceLocation)
                return
            }
            if let task = rereadTasks.values.first {
                quietRounds = 0
                await task.value
                // Let the finished task take itself out before looking again.
                await Task.yield()
            } else if hasWorkOnItsWay {
                quietRounds = 0
                try? await Task.sleep(for: .milliseconds(2))
            } else {
                quietRounds += 1
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }
}

/// Holds a feed read until the test opens it, so the test can say what lands
/// while a page is on its way (defects 2026-11-25 § 11).
@MainActor
final class FeedReadGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    /// The reads it let through: a test waits for its read to have answered rather than for a fixed time.
    private(set) var passedCount = 0

    func wait() async {
        defer { passedCount += 1 }
        guard !isOpen else { return }
        await withCheckedContinuation { continuations.append($0) }
    }

    func open() {
        isOpen = true
        let waiting = continuations
        continuations = []
        waiting.forEach { $0.resume() }
    }
}

/// Waits up to `seconds` for `condition`; records `comment` as the failure when it never holds.
@MainActor
func feedEventually(_ comment: Comment,
                    seconds: Double = 3,
                    sourceLocation: SourceLocation = #_sourceLocation,
                    _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
    if !condition() {
        Issue.record(comment, sourceLocation: sourceLocation)
    }
}

extension LoadMoreState {
    /// The bottom row reads on when it scrolls in: not a spinner, not the end.
    var isReadyToLoadMore: Bool {
        if case .idle = self { true } else { false }
    }
}

extension FeedServiceMock {
    /// The one draft slot as the service keeps it: saved, read and deleted (defects 2026-11-25 § 3).
    func keepsOneDraft(_ initial: FeedDraft? = nil) {
        draftReturnValue = initial
        saveDraftClosure = { [weak self] in self?.draftReturnValue = $0 }
        deleteDraftClosure = { [weak self] in self?.draftReturnValue = nil }
    }
}
