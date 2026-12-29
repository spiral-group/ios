//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, docs/DESIGNS/age-signal-check.md §§ 1, 10, 13): asks the App Store whether a law applies, then
// the person's age range only when the SDK's rule wants it, and keeps what the rule gives back. The rule is the SDK's
// (`spiralAgeCheck`), the same on Android. Not a line here is logged: not a question, an answer or a decision.

import Combine
import Foundation
import MatrixRustSDK

final class AgeCheckService {
    /// Raised by one with each release declared a significant change, so that a check made before it is due again.
    static let revision: UInt32 = 2 // 1.0.5 (operator, 2026-12-23)
    
    /// Apple's questions that show nothing.
    private static let lawTimeout = Duration.seconds(10)
    
    private let store: AgeStoreProtocol
    private let recordStore: AgeRecordStore
    private let ageTimeout: Duration
    private let now: () -> Date
    
    private var record: SpiralAgeRecord?
    private let closedReasonSubject: CurrentValueSubject<SpiralAgeClosedReason?, Never>
    /// Checks go one after the other: each starts from what the one before kept.
    private var lastCheck: Task<Void, Never>?
    private var hasCheckedAtLaunch = false
    
    /// Why the app is closed on this phone, `nil` while it is open. Sent on the main actor, before the check returns.
    var closedReasonPublisher: CurrentValuePublisher<SpiralAgeClosedReason?, Never> {
        closedReasonSubject.asCurrentValuePublisher()
    }
    
    var isClosed: Bool {
        closedReasonSubject.value != nil
    }
    
    /// `ageTimeout` is long: the system may ask the person first, on its own sheet.
    init(store: AgeStoreProtocol, recordStore: AgeRecordStore = .standard, ageTimeout: Duration = .seconds(120), now: @escaping () -> Date = { .now }) {
        self.store = store
        self.recordStore = recordStore
        self.ageTimeout = ageTimeout
        self.now = now
        record = recordStore.read()
        closedReasonSubject = .init(record?.closedReason)
    }
    
    /// Before an account is created or signed in to. `beforeAgeRequest` runs when the system's sheet may come up.
    func check(_ situation: SpiralAgeSituation, beforeAgeRequest: @escaping () -> Void = { }) async -> SpiralAgeDecision {
        await ask(situation, isCheckAgain: false, beforeAgeRequest: beforeAgeRequest).decision
    }
    
    /// «Check again». Whether the store answered: it opens the app, or keeps it closed, through `closedReasonPublisher`.
    func checkAgain() async -> Bool {
        await ask(.signedIn, isCheckAgain: true).isAnswered
    }
    
    /// Once per process, beside the accounts' restore. A phone with no account isn't asked, unless the app is closed.
    /// A process that a call started leaves it for the next time the app becomes active, so it never cuts a call.
    func checkAtLaunch(hasAccounts: Bool, isCallInProgress: Bool) async {
        guard !hasCheckedAtLaunch, !isCallInProgress else { return }
        hasCheckedAtLaunch = true
        guard hasAccounts || isClosed else { return }
        _ = await ask(.signedIn, isCheckAgain: false)
    }
    
    /// Closed, the accounts stop syncing and this phone comes off their pushes; open again, both come back. The store the
    /// sessions are made by holds them off meanwhile (`isOnHold`), so these two are only for the moment it changes.
    func pauseAccountsWhileClosed(userSessionManager: UserSessionManagerProtocol, notificationManager: NotificationManagerProtocol) -> AnyCancellable {
        closedReasonPublisher
            .map { $0 != nil }
            .removeDuplicates()
            .dropFirst() // At launch nothing runs yet.
            .sink { isClosed in
                Task {
                    if isClosed {
                        await userSessionManager.pauseServices()
                    } else {
                        await userSessionManager.resumeServices()
                    }
                }
                Task { await notificationManager.updateRegistrations() }
            }
    }
    
    // MARK: - Private
    
    private struct Asked {
        let decision: SpiralAgeDecision
        /// Whether the store said all that was asked of it.
        let isAnswered: Bool
    }
    
    private func ask(_ situation: SpiralAgeSituation, isCheckAgain: Bool, beforeAgeRequest: @escaping () -> Void = { }) async -> Asked {
        let previousCheck = lastCheck
        let check = Task {
            await previousCheck?.value
            
            let law = await Self.answer(within: Self.lawTimeout) { [store] in await store.law() } ?? .unknown
            let outcome = judge(law, .notAsked, situation, isCheckAgain)
            guard outcome.requestAge else { return Asked(decision: outcome.decision, isAnswered: law != .unknown) }
            
            beforeAgeRequest()
            let answer = await Self.answer(within: ageTimeout) { [store] in await store.age() } ?? .error
            // With the reading of the law that the age was asked for with.
            return Asked(decision: judge(law, answer, situation, isCheckAgain).decision, isAnswered: answer != .error)
        }
        lastCheck = Task { _ = await check.value }
        return await check.value
    }
    
    private func judge(_ law: SpiralAgeLaw, _ answer: SpiralAgeAnswer, _ situation: SpiralAgeSituation, _ isCheckAgain: Bool) -> SpiralAgeOutcome {
        let outcome = spiralAgeCheck(check: SpiralAgeCheck(law: law,
                                                           answer: answer,
                                                           situation: situation,
                                                           record: record,
                                                           nowMs: UInt64(max(0, now().timeIntervalSince1970 * 1000)),
                                                           revision: Self.revision,
                                                           isCheckAgain: isCheckAgain))
        if outcome.keep != record {
            record = outcome.keep
            recordStore.keep(outcome.keep)
        }
        if outcome.keep?.closedReason != closedReasonSubject.value {
            closedReasonSubject.send(outcome.keep?.closedReason)
        }
        return outcome
    }
    
    /// `nil` when the store doesn't answer in time.
    private static func answer<T: Sendable>(within timeout: Duration, _ question: @escaping @Sendable () async -> T) async -> T? {
        try? await ExpiringTaskRunner(question).run(timeout: timeout)
    }
}

private extension SpiralAgeRecord {
    var closedReason: SpiralAgeClosedReason? {
        guard case .closed(let reason) = self else { return nil }
        return reason
    }
}
