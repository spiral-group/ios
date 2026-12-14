//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

// AGENT-PLATFORM: the record of a lock-screen decision on its way (defect 8 a).
// It replaces `PendingApprovalActionStore`, the replay queue AD49 retired: it
// keeps no decision to send again, only which card one account was deciding.
// In-memory UserDefaults, so tests don't touch the real App Group container.

import Foundation
@testable import Spiral
import Testing

struct ApprovalAttemptStoreTests {
    @Test
    func aRecordedAttemptIsFoundForItsAccount() throws {
        let store = try ApprovalAttemptStore(userDefaults: Self.inMemoryDefaults())

        store.record(approvalID: "appr-1", userID: Self.alice)

        #expect(store.attempts(userID: Self.alice).map(\.approvalID) == ["appr-1"])
        #expect(store.attempts(userID: Self.alice).first?.userID == Self.alice)
    }

    /// A second tap on the same card (another notification of it) is one attempt.
    @Test
    func aSecondAttemptOnTheSameCardIsOneAttempt() throws {
        let store = try ApprovalAttemptStore(userDefaults: Self.inMemoryDefaults())

        store.record(approvalID: "appr-1", userID: Self.alice)
        store.record(approvalID: "appr-1", userID: Self.alice)

        #expect(store.attempts(userID: Self.alice).map(\.approvalID) == ["appr-1"])
    }

    /// A new tap on a card whose attempt is still kept counts from the new tap.
    @Test
    func aNewTapOnTheSameCardRefreshesItsTime() throws {
        let store = try ApprovalAttemptStore(userDefaults: Self.inMemoryDefaults())
        let earlier = Date.now.addingTimeInterval(-25 * 60 * 60)
        let later = Date.now

        store.record(approvalID: "appr-1", userID: Self.alice, recordedAt: earlier)
        store.record(approvalID: "appr-1", userID: Self.alice, recordedAt: later)

        #expect(store.attempts(userID: Self.alice).map(\.recordedAt) == [later])
    }

    @Test
    func clearingAnAttemptLeavesTheOthers() throws {
        let store = try ApprovalAttemptStore(userDefaults: Self.inMemoryDefaults())
        store.record(approvalID: "appr-1", userID: Self.alice)
        store.record(approvalID: "appr-2", userID: Self.alice)

        store.clear(approvalID: "appr-1", userID: Self.alice)

        #expect(store.attempts(userID: Self.alice).map(\.approvalID) == ["appr-2"])
    }

    /// Multi-account (1.0.4): one account's attempts are not another's, even
    /// for the same card id.
    @Test
    func attemptsAreKeptPerAccount() throws {
        let store = try ApprovalAttemptStore(userDefaults: Self.inMemoryDefaults())
        store.record(approvalID: "appr-1", userID: Self.alice)
        store.record(approvalID: "appr-1", userID: Self.bob)

        store.clear(approvalID: "appr-1", userID: Self.bob)

        #expect(store.attempts(userID: Self.alice).map(\.approvalID) == ["appr-1"])
        #expect(store.attempts(userID: Self.bob).isEmpty)
    }

    /// Sign-out leaves nothing of the account's attempts for the next one, and
    /// takes nothing of another signed-in account's.
    @Test
    func signingOutForgetsOnlyThatAccountsAttempts() throws {
        let store = try ApprovalAttemptStore(userDefaults: Self.inMemoryDefaults())
        store.record(approvalID: "appr-1", userID: Self.alice)
        store.record(approvalID: "appr-2", userID: Self.alice)
        store.record(approvalID: "appr-3", userID: Self.bob)

        store.removeAll(userID: Self.alice)

        #expect(store.attempts(userID: Self.alice).isEmpty)
        #expect(store.attempts(userID: Self.bob).map(\.approvalID) == ["appr-3"])
    }

    /// The attempt survives the process: the launch after a kill reads it.
    @Test
    func anAttemptOutlivesTheLaunchThatRecordedIt() throws {
        let defaults = try Self.inMemoryDefaults()
        ApprovalAttemptStore(userDefaults: defaults).record(approvalID: "appr-1", userID: Self.alice)

        let nextLaunch = ApprovalAttemptStore(userDefaults: defaults)

        #expect(nextLaunch.attempts(userID: Self.alice).map(\.approvalID) == ["appr-1"])
    }

    /// AD49, no legacy: the retired replay queue's entries are deleted, not
    /// migrated, so no build ever sends them.
    @Test
    func theRetiredReplayQueueIsDeleted() throws {
        let defaults = try Self.inMemoryDefaults()
        defaults.set(Data("[{\"approvalID\":\"appr-1\",\"decisionKind\":\"approve\"}]".utf8), forKey: Self.retiredQueueKey)

        let store = ApprovalAttemptStore(userDefaults: defaults)

        #expect(defaults.object(forKey: Self.retiredQueueKey) == nil)
        #expect(store.attempts(userID: Self.alice).isEmpty)
    }

    // MARK: - Helpers

    static let alice = "@alice:spiral.md"
    static let bob = "@bob:spiral.md"
    /// `PendingApprovalActionStore`'s key until 1.0.4.
    static let retiredQueueKey = "agent_platform.pending_approval_actions"

    private static func inMemoryDefaults() throws -> UserDefaults {
        let suite = "test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
