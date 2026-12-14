//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: the record of a lock-screen Approve / Reject on its way
// (defect 8 a). `ApprovalActionRunner` writes it before the decide is sent and
// removes it on any answer, so one still here at a later launch is a tap whose
// launch was killed (or whose background time ran out) before an answer came.
// That launch only says the decision may not have gone; it never sends it.
//
// AD49 (operator, 2026-11-28): a lock-screen decision that failed is never sent
// later. This replaces `PendingApprovalActionStore`, the replay queue that sent
// such a decision at a later foreground (defects 8 b, e, f): it keeps no
// decision, only which card one account was deciding. The retired queue's
// entries are deleted, not migrated (no legacy, decision 95).
//
// Per account (multi-account, 1.0.4), and an account's attempts go with it at
// sign-out. App Group UserDefaults, where the retired queue lived.

import Foundation

/// One lock-screen decision sent but not yet answered.
nonisolated struct ApprovalAttempt: Codable, Equatable {
    let approvalID: String
    /// The account that made the decision.
    let userID: String
    let recordedAt: Date
}

final nonisolated class ApprovalAttemptStore: @unchecked Sendable {
    private let userDefaults: UserDefaults
    private let lock = NSLock()
    private static let storageKey = "agent_platform.approval_attempts"
    /// `PendingApprovalActionStore`'s queue until 1.0.4: deleted at first use, never read.
    private static let retiredQueueKey = "agent_platform.pending_approval_actions"

    init(userDefaults: UserDefaults) {
        self.userDefaults = userDefaults
        userDefaults.removeObject(forKey: Self.retiredQueueKey)
    }

    /// Records the decision about to be sent. A second tap on the same card by the same account is one attempt,
    /// recorded at the newer tap.
    func record(approvalID: String, userID: String, recordedAt: Date = .now) {
        mutate { attempts in
            attempts.removeAll { $0.approvalID == approvalID && $0.userID == userID }
            attempts.append(ApprovalAttempt(approvalID: approvalID, userID: userID, recordedAt: recordedAt))
        }
    }

    /// The decision was answered, or said to be unanswered: it is no longer on its way.
    func clear(approvalID: String, userID: String) {
        mutate { attempts in
            attempts.removeAll { $0.approvalID == approvalID && $0.userID == userID }
        }
    }

    /// Sign-out: nothing of this account's attempts is left for the next one.
    func removeAll(userID: String) {
        mutate { attempts in
            attempts.removeAll { $0.userID == userID }
        }
    }

    func attempts(userID: String) -> [ApprovalAttempt] {
        lock.withLock { read() }.filter { $0.userID == userID }
    }

    // MARK: - Private

    private func mutate(_ change: (inout [ApprovalAttempt]) -> Void) {
        lock.withLock {
            var attempts = read()
            change(&attempts)
            write(attempts)
        }
    }

    private func read() -> [ApprovalAttempt] {
        guard let data = userDefaults.data(forKey: Self.storageKey) else { return [] }
        return (try? JSONDecoder().decode([ApprovalAttempt].self, from: data)) ?? []
    }

    private func write(_ attempts: [ApprovalAttempt]) {
        if attempts.isEmpty {
            userDefaults.removeObject(forKey: Self.storageKey)
        } else if let data = try? JSONEncoder().encode(attempts) {
            userDefaults.set(data, forKey: Self.storageKey)
        }
    }
}
