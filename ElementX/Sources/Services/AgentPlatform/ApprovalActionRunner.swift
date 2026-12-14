//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: extracts the approve/reject notification-
// action plumbing out of AppCoordinator to keep that file under
// SwiftLint's `type_body_length` cap.
//
// Lifecycle:
//   1. User taps Approve or Reject on a notification.
//   2. Main app's UNUserNotificationCenterDelegate dispatches to
//      `AppCoordinator.handleApprovalAction(_:content:decision:)`.
//   3. AppCoordinator forwards to `ApprovalActionRunner.run(...)`
//      with the account the push was stamped with.
//   4. The runner records the attempt (`ApprovalAttemptStore`),
//      guards the POST with `beginBackgroundTask`, waits up to 5s
//      for that account's session (`UserSessionManager.session(for:)`,
//      shown or not), sends the decide only with it, and says what
//      came of it unless it plainly went. Whatever the answer, the
//      attempt is removed. An account no longer signed in sends
//      nothing (multi-account iOS-2).
//
// AD49 (operator, 2026-11-28): a decision that failed is never
// sent later — the owner may have changed their mind, decided on
// the card, or signed into another account meanwhile. A failure is
// said once; trying again is the owner's own new tap. An attempt
// that a killed launch left behind is reported by the next one
// (`reportUnansweredAttempts`) as a decision that may not have
// gone, and its tap opens the card (defect 8 a).
//
// Tested via injected dependencies — see ApprovalActionRunnerTests.

import Foundation
@preconcurrency import UIKit
import UserNotifications

@MainActor
final class ApprovalActionRunner {
    /// The platform service of an account's live session, whose token its decide carries, shown or not. Nil until
    /// that session has come up (a cold launch into the background) and for an account not signed in; the runner
    /// polls it for up to `sessionWaitBudget`.
    private let serviceForAccount: (_ userID: String) -> AgentPlatformServiceProtocol?
    /// Whether the account is signed in on this phone, live or still restoring.
    private let isSignedIn: (_ userID: String) -> Bool
    private let attemptStore: ApprovalAttemptStore
    private let notificationCenter: UserNotificationCenterProtocol
    private let strings: ApprovalActionRunnerStrings
    /// The decisions this launch is sending: on their way, not unanswered.
    private var inFlight: Set<AttemptKey> = []
    /// The unanswered attempts a report is checking now, so two reports at once say it once.
    private var reporting: Set<AttemptKey> = []

    /// Maximum time we wait for the user session to come up
    /// before giving up. 5s is well under the ~25s
    /// `beginBackgroundTask` budget so we leave headroom for the
    /// POST itself.
    static let sessionWaitBudget: TimeInterval = 5

    /// How long an unanswered attempt whose card can't be read is kept for a later report. An
    /// older one is dropped unsaid: the owner has long since opened the app and seen the card.
    /// A card that can be read is checked whatever its age (a cold-outreach card lives 7 days).
    static let attemptLifetime: TimeInterval = 24 * 60 * 60

    init(serviceForAccount: @escaping (_ userID: String) -> AgentPlatformServiceProtocol?,
         isSignedIn: @escaping (_ userID: String) -> Bool = { _ in true },
         attemptStore: ApprovalAttemptStore,
         notificationCenter: UserNotificationCenterProtocol = UNUserNotificationCenter.current(),
         strings: ApprovalActionRunnerStrings = .live) {
        self.serviceForAccount = serviceForAccount
        self.isSignedIn = isSignedIn
        self.attemptStore = attemptStore
        self.notificationCenter = notificationCenter
        self.strings = strings
    }

    /// Run the approve/reject POST for the account `userID` (the push's
    /// `receiverID`). Returns when done — caller is expected to be the
    /// notification delegate which itself awaits and then signals iOS via
    /// the completion handler.
    func run(approvalID: String,
             decision: ApprovalDecision,
             userID: String?,
             userInfo: [AnyHashable: Any],
             threadIdentifier: String?) async {
        // The NSE stamps every push it shows with its account (`SpiralPushContentBuilder.delivery`). Should one
        // without come anyway, nothing is sent with some account's token on a guess, and the notice opens no card,
        // whose account isn't known.
        guard let userID else {
            MXLog.error("ApprovalActionRunner: \(approvalID) names no account — not sent")
            await postNotSentNotification(for: approvalID, userID: nil, threadIdentifier: threadIdentifier)
            return
        }

        // Recorded before anything else, so a launch killed on the way leaves it for the next one.
        let key = AttemptKey(approvalID: approvalID, userID: userID)
        attemptStore.record(approvalID: approvalID, userID: userID)
        inFlight.insert(key)

        // The work stops when the background time runs out (or the caller is cancelled): a session wait
        // or a request suspended with the app must not send the decision when it wakes, hours later (AD49).
        let work = Task {
            await decide(approvalID: approvalID,
                         decision: decision,
                         userID: userID,
                         userInfo: userInfo,
                         threadIdentifier: threadIdentifier)
        }
        let backgroundTask = ApprovalBackgroundTask(name: "agent-platform.approval.\(approvalID)") { work.cancel() }
        let isAnswered = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }

        inFlight.remove(key)
        // Every answer is final for this tap (AD49): nothing is left to send later. One that may have
        // gone without its answer stays, for the next report to check on the card.
        if isAnswered {
            attemptStore.clear(approvalID: approvalID, userID: userID)
        }
        backgroundTask.end()
    }

    /// Says, once, that each decision of `userID`'s a killed launch (or a
    /// request cut off when the background time ran out) left unanswered may
    /// not have gone, when its card is read and doesn't show it decided by
    /// this account; the tap opens the card. One it shows decided by this
    /// account whose message the platform says wasn't sent says that instead.
    /// A card that can't be read now (or without the account's session), or
    /// whose message is still sending, keeps its attempt for the next report,
    /// for at most `attemptLifetime`; one gone or not this account's ends it
    /// unsaid. Sends nothing (AD49).
    /// Called by `AppCoordinator` once the account's session is ready, and at
    /// every foreground entry.
    func reportUnansweredAttempts(userID: String, now: Date = .now) async {
        let attempts = attemptStore.attempts(userID: userID).filter { attempt in
            let key = AttemptKey(approvalID: attempt.approvalID, userID: userID)
            return !inFlight.contains(key) && !reporting.contains(key)
        }
        guard !attempts.isEmpty else { return }
        let recordedAt = Dictionary(attempts.map { ($0.approvalID, $0.recordedAt) }) { first, _ in first }
        let unanswered = attempts.map { AttemptKey(approvalID: $0.approvalID, userID: userID) }

        guard let service = serviceForAccount(userID) else {
            MXLog.info("ApprovalActionRunner: \(unanswered.count) unanswered decision(s) kept — \(userID) has no live session")
            for key in unanswered {
                keepOrDrop(key, recordedAt: recordedAt[key.approvalID], now: now)
            }
            return
        }

        reporting.formUnion(unanswered)
        defer { reporting.subtract(unanswered) }
        for key in unanswered {
            let card: ApprovalDetail
            switch await service.fetchApproval(id: key.approvalID) {
            case .success(let read):
                card = read
            case .failure(.approvalNotFound), .failure(.forbidden), .failure(.validation):
                // Final: the card is gone (its person erased, whatever was decided) or isn't this account's.
                // Nothing that is surely true can be said about it.
                MXLog.info("ApprovalActionRunner: unanswered \(key.approvalID) can never be read — dropped")
                if !inFlight.contains(key) {
                    attemptStore.clear(approvalID: key.approvalID, userID: userID)
                }
                continue
            case .failure:
                if !inFlight.contains(key) {
                    keepOrDrop(key, recordedAt: recordedAt[key.approvalID], now: now)
                }
                continue
            }
            // A new tap on the card meanwhile is on its way and says for itself what came of it.
            guard !inFlight.contains(key) else { continue }
            // Signed out meanwhile (its attempts went with it): nothing is said for an account no longer here.
            guard attemptStore.attempts(userID: userID).contains(where: { $0.approvalID == key.approvalID }) else { continue }

            let decidedByMe = card.state != .pending && card.decidedBy == userID
            if decidedByMe, card.messageDelivery == .sending {
                // The decision went and its message is still on its way (a lock-screen Approve cut off while the send
                // hangs): what came of it is said at a later report, once the platform knows.
                MXLog.info("ApprovalActionRunner: unanswered \(key.approvalID) is still sending")
                keepOrDrop(key, recordedAt: recordedAt[key.approvalID], now: now)
                continue
            }
            attemptStore.clear(approvalID: key.approvalID, userID: userID)
            if decidedByMe {
                MXLog.info("ApprovalActionRunner: unanswered \(key.approvalID) was decided by this account")
                // The decision went; its message didn't, as the platform says (`approval.delivery`). Sent, or nothing
                // said: silent.
                if card.messageDelivery == .notSent {
                    await postSendFailedNotification(for: key.approvalID, userID: userID, threadIdentifier: nil)
                }
                continue
            }
            MXLog.info("ApprovalActionRunner: \(key.approvalID) was left unanswered by an earlier launch")
            await postUnconfirmedNotification(for: key.approvalID, userID: userID, threadIdentifier: nil)
        }
    }

    // MARK: - Private

    /// An attempt not settled yet (its card couldn't be read, or its message is still sending) waits for the next
    /// report, unless it is older than `attemptLifetime`.
    private func keepOrDrop(_ key: AttemptKey, recordedAt: Date?, now: Date) {
        guard let recordedAt, now.timeIntervalSince(recordedAt) > Self.attemptLifetime else {
            MXLog.info("ApprovalActionRunner: \(key.approvalID) not settled yet — kept for the next report")
            return
        }
        MXLog.info("ApprovalActionRunner: unsettled \(key.approvalID) is older than a day — dropped")
        attemptStore.clear(approvalID: key.approvalID, userID: key.userID)
    }

    private struct AttemptKey: Hashable {
        let approvalID: String
        let userID: String
    }

    /// Sends the decide and says what came of it. Returns whether the tap is answered; `false` only when the
    /// work was stopped during the request, which may have gone without its answer.
    private func decide(approvalID: String,
                        decision: ApprovalDecision,
                        userID: String,
                        userInfo: [AnyHashable: Any],
                        threadIdentifier: String?) async -> Bool {
        // Wait briefly for the account's session — iOS may have cold-
        // launched us into the background.
        let service = await waitForService(userID: userID)
        guard !Task.isCancelled else {
            MXLog.warning("ApprovalActionRunner: \(approvalID) stopped before it was sent")
            await postFailureNotification(for: approvalID, userInfo: userInfo, threadIdentifier: threadIdentifier)
            return true
        }
        guard let service else {
            // Its account signed out since the push came (no wait for it then): no other account's token decides its card.
            guard isSignedIn(userID) else {
                MXLog.warning("ApprovalActionRunner: \(approvalID) is for \(userID), no longer signed in — not sent")
                await postNotSentNotification(for: approvalID, userID: userID, threadIdentifier: threadIdentifier)
                return true
            }
            MXLog.error("ApprovalActionRunner: no session for \(userID) after wait — not sent")
            await postFailureNotification(for: approvalID, userInfo: userInfo, threadIdentifier: threadIdentifier)
            return true
        }

        // The decide carries the token of the push's account, which needn't be the one shown.
        let answer = await service.decideApproval(id: approvalID, decision: decision)
        // Cut off with no answer from the platform: the request may have gone. Any answer that did come is final.
        if Task.isCancelled, case .failure(.transport) = answer {
            MXLog.warning("ApprovalActionRunner: \(approvalID) stopped during the request — kept for the next report")
            return false
        }

        switch answer {
        case .success(let result):
            notificationCenter.removeDeliveredNotifications(withIdentifiers: [Self.failureNotificationIdentifier(approvalID)])
            if case .sendFailed = result.delivery {
                // Recorded, but the message didn't go, and nothing resends it (AD48). Only an approve or edit
                // sends: a reject is always `not_sent`, an approved block request `applied`.
                MXLog.warning("ApprovalActionRunner: \(approvalID) decided, but its message wasn't sent")
                await postSendFailedNotification(for: approvalID, userID: userID, threadIdentifier: threadIdentifier)
            } else {
                MXLog.info("ApprovalActionRunner: succeeded for \(approvalID)")
            }
        case .failure(.conflict):
            return await handleConflict(approvalID: approvalID,
                                        decision: decision,
                                        userID: userID,
                                        service: service,
                                        threadIdentifier: threadIdentifier)
        case .failure(.targetBlocked):
            // Refused, not decided: the owner blocked the card's target, so
            // the platform closed the card. No retry can change that.
            MXLog.info("ApprovalActionRunner: \(approvalID) refused — target blocked, card closed")
            await postTargetBlockedNotification(for: approvalID, threadIdentifier: threadIdentifier)
        case .failure(.approvalNotFound):
            // The card is gone (its person was erased, so it was deleted and
            // nothing was sent): final, like a blocked target.
            MXLog.info("ApprovalActionRunner: \(approvalID) is gone (404) — nothing to decide")
            await postGoneNotification(for: approvalID, threadIdentifier: threadIdentifier)
        case .failure(.agentPaused):
            // Refused, not decided: the card stays pending, to decide after the resume.
            MXLog.info("ApprovalActionRunner: \(approvalID) refused — the agent is paused")
            await postAgentPausedNotification(for: approvalID, threadIdentifier: threadIdentifier)
        case .failure(.unauthorized):
            // Can't refresh interactively from a background launch
            // — surface a "sign in required" notification that
            // opens the app instead.
            MXLog.warning("ApprovalActionRunner: 401 for \(approvalID) — needs interactive auth")
            await postAuthRequiredNotification(for: approvalID, userInfo: userInfo, threadIdentifier: threadIdentifier)
        case .failure(let error):
            MXLog.error("ApprovalActionRunner: decide failed: \(error) — not sent")
            await postFailureNotification(for: approvalID, userInfo: userInfo, threadIdentifier: threadIdentifier)
        }
        return true
    }

    /// A 409: the card was decided already. The decide commits before its message is sent, so a request that
    /// failed after the commit makes this very tap's next answer a 409 (defect 8 c): when the card shows it
    /// decided by this account with the same verb, nothing is said. Otherwise it expired, the other verb
    /// was chosen, or another account answered it: this tap decided nothing, and the owner hears so.
    /// Returns whether the tap is answered: `false` when the card couldn't be read because the work was
    /// stopped, so the 409 may be this tap's own and the next report checks the card.
    private func handleConflict(approvalID: String,
                                decision: ApprovalDecision,
                                userID: String,
                                service: AgentPlatformServiceProtocol,
                                threadIdentifier: String?) async -> Bool {
        let card = await service.fetchApproval(id: approvalID)
        if case .success(let card) = card, card.shows(decision, by: userID) {
            MXLog.info("ApprovalActionRunner: 409 for \(approvalID) is this account's own decision")
            notificationCenter.removeDeliveredNotifications(withIdentifiers: [Self.failureNotificationIdentifier(approvalID)])
            return true
        }
        if case .failure = card, Task.isCancelled {
            MXLog.warning("ApprovalActionRunner: 409 for \(approvalID), card unread as the work stopped — kept for the next report")
            return false
        }
        MXLog.info("ApprovalActionRunner: 409 conflict for \(approvalID) — the card is already closed")
        await postClosedNotification(for: approvalID, threadIdentifier: threadIdentifier)
        return true
    }

    private func waitForService(userID: String) async -> AgentPlatformServiceProtocol? {
        if let service = serviceForAccount(userID) { return service }
        var waited: TimeInterval = 0
        let pollInterval: TimeInterval = 0.2
        while waited < Self.sessionWaitBudget, !Task.isCancelled, isSignedIn(userID) {
            try? await Task.sleep(for: .milliseconds(Int(pollInterval * 1000)))
            waited += pollInterval
            if let service = serviceForAccount(userID) { return service }
        }
        return nil
    }

    /// Keeps Approve / Reject for the owner's own new tap: trying again is theirs, never a replay (AD49).
    private func postFailureNotification(for approvalID: String,
                                         userInfo: [AnyHashable: Any],
                                         threadIdentifier: String?) async {
        let failure = UNMutableNotificationContent()
        failure.title = strings.failureTitle
        failure.body = strings.failureBody
        failure.userInfo = userInfo
        failure.categoryIdentifier = NotificationConstants.Category.approval
        if let threadIdentifier { failure.threadIdentifier = threadIdentifier }
        failure.interruptionLevel = .active
        await postNotification(failure, identifier: Self.failureNotificationIdentifier(approvalID))
    }

    /// The decision may not have gone (defect 8 a). Tap-only: a tap opens the card in that account, where the
    /// owner sees whether it is decided.
    private func postUnconfirmedNotification(for approvalID: String, userID: String, threadIdentifier: String?) async {
        let unconfirmed = UNMutableNotificationContent()
        unconfirmed.title = strings.unconfirmedTitle
        unconfirmed.body = strings.unconfirmedBody
        unconfirmed.userInfo = Self.cardUserInfo(approvalID: approvalID, userID: userID)
        unconfirmed.categoryIdentifier = NotificationConstants.Category.approvalNotice
        if let threadIdentifier { unconfirmed.threadIdentifier = threadIdentifier }
        unconfirmed.interruptionLevel = .active
        await postNotification(unconfirmed, identifier: "agent-platform.approval-unconfirmed.\(approvalID)")
    }

    /// Not sent, for want of the account's session: the push's account is no longer signed in, or it names none.
    /// Tap-only. With the account, the tap carries it, and the root drops it unless that account is signed in again,
    /// so the app never opens the card in another account; without, it opens no card.
    private func postNotSentNotification(for approvalID: String, userID: String?, threadIdentifier: String?) async {
        let notSent = UNMutableNotificationContent()
        notSent.title = strings.notSentTitle
        notSent.body = userID == nil ? strings.notSentNoAccountBody : strings.notSentSignedOutBody
        if let userID {
            notSent.userInfo = Self.cardUserInfo(approvalID: approvalID, userID: userID)
            notSent.categoryIdentifier = NotificationConstants.Category.approvalNotice
        }
        if let threadIdentifier { notSent.threadIdentifier = threadIdentifier }
        notSent.interruptionLevel = .active
        await postNotification(notSent, identifier: "agent-platform.approval-not-sent.\(approvalID)")
    }

    /// Defect 8 d, AD48: the operator's text, no Retry (nothing resends the message); a tap opens the card.
    private func postSendFailedNotification(for approvalID: String, userID: String, threadIdentifier: String?) async {
        let sendFailed = UNMutableNotificationContent()
        sendFailed.title = strings.sendFailedTitle
        sendFailed.userInfo = Self.cardUserInfo(approvalID: approvalID, userID: userID)
        sendFailed.categoryIdentifier = NotificationConstants.Category.approvalNotice
        if let threadIdentifier { sendFailed.threadIdentifier = threadIdentifier }
        sendFailed.interruptionLevel = .active
        await postNotification(sendFailed, identifier: "agent-platform.approval-send-failed.\(approvalID)")
    }

    /// Plain, without the approval category or its route: Approve would only
    /// be refused again, and the card it opens is closed. It replaces this
    /// card's "couldn't deliver", whose retry cannot succeed.
    private func postTargetBlockedNotification(for approvalID: String, threadIdentifier: String?) async {
        notificationCenter.removeDeliveredNotifications(withIdentifiers: [Self.failureNotificationIdentifier(approvalID)])
        let refused = UNMutableNotificationContent()
        refused.title = strings.targetBlockedTitle
        refused.body = strings.targetBlockedBody
        if let threadIdentifier { refused.threadIdentifier = threadIdentifier }
        refused.interruptionLevel = .active
        await postNotification(refused, identifier: "agent-platform.approval-refused.\(approvalID)")
    }

    /// Plain, like the blocked-target notice: there is no card left to open or
    /// decide. It replaces this card's "couldn't deliver".
    private func postGoneNotification(for approvalID: String, threadIdentifier: String?) async {
        notificationCenter.removeDeliveredNotifications(withIdentifiers: [Self.failureNotificationIdentifier(approvalID)])
        let gone = UNMutableNotificationContent()
        gone.title = strings.notFoundTitle
        gone.body = strings.notFoundBody
        if let threadIdentifier { gone.threadIdentifier = threadIdentifier }
        gone.interruptionLevel = .active
        await postNotification(gone, identifier: "agent-platform.approval-gone.\(approvalID)")
    }

    /// Plain, like the gone notice: the card was decided already (expired, or answered on another device), so there
    /// is nothing left to decide. It replaces this card's "couldn't deliver".
    private func postClosedNotification(for approvalID: String, threadIdentifier: String?) async {
        notificationCenter.removeDeliveredNotifications(withIdentifiers: [Self.failureNotificationIdentifier(approvalID)])
        let closed = UNMutableNotificationContent()
        closed.title = strings.closedTitle
        closed.body = strings.closedBody
        if let threadIdentifier { closed.threadIdentifier = threadIdentifier }
        closed.interruptionLevel = .active
        await postNotification(closed, identifier: "agent-platform.approval-closed.\(approvalID)")
    }

    /// Plain: Approve would only be refused again until the resume. The card
    /// stays in the hub, to decide then. It replaces this card's "couldn't deliver".
    private func postAgentPausedNotification(for approvalID: String, threadIdentifier: String?) async {
        notificationCenter.removeDeliveredNotifications(withIdentifiers: [Self.failureNotificationIdentifier(approvalID)])
        let paused = UNMutableNotificationContent()
        paused.title = strings.agentPausedTitle
        paused.body = strings.agentPausedBody
        if let threadIdentifier { paused.threadIdentifier = threadIdentifier }
        paused.interruptionLevel = .active
        await postNotification(paused, identifier: "agent-platform.approval-paused.\(approvalID)")
    }

    private static func failureNotificationIdentifier(_ approvalID: String) -> String {
        "agent-platform.approval-failed.\(approvalID)"
    }

    /// What a tap on a notice needs to open the card (`agentPlatformTap`): the card and its account.
    private static func cardUserInfo(approvalID: String, userID: String) -> [AnyHashable: Any] {
        [NotificationConstants.UserInfoKey.agentApprovalIdentifier: approvalID,
         NotificationConstants.UserInfoKey.receiverIdentifier: userID]
    }

    private func postAuthRequiredNotification(for approvalID: String,
                                              userInfo: [AnyHashable: Any],
                                              threadIdentifier: String?) async {
        let auth = UNMutableNotificationContent()
        auth.title = strings.authRequiredTitle
        auth.body = strings.authRequiredBody
        auth.userInfo = userInfo
        auth.categoryIdentifier = NotificationConstants.Category.approval
        if let threadIdentifier { auth.threadIdentifier = threadIdentifier }
        auth.interruptionLevel = .active
        await postNotification(auth, identifier: "agent-platform.approval-auth.\(approvalID)")
    }

    private func postNotification(_ content: UNNotificationContent, identifier: String) async {
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        try? await notificationCenter.add(request)
    }
}

private extension ApprovalDetail {
    /// Whether the card shows `decision` made by the account `userID`.
    func shows(_ decision: ApprovalDecision, by userID: String) -> Bool {
        guard decidedBy == userID else { return false }
        return switch (decision, state) {
        case (.approve, .approved), (.reject, .rejected), (.edit, .edited): true
        default: false
        }
    }
}

/// The background time a lock-screen decision runs in. When it runs out before an answer, the
/// work is stopped (`onExpiry`) and the task ends there (iOS would kill the app otherwise); a
/// request already sent keeps its attempt, so the next report checks the card.
@MainActor
private final class ApprovalBackgroundTask {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    init(name: String, onExpiry: @escaping @MainActor () -> Void) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                MXLog.warning("ApprovalActionRunner: background time ran out before an answer for \(name)")
                onExpiry()
                self?.end()
            }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

/// Externalises the localised strings the runner uses so
/// tests don't depend on the SwiftGen-generated L10n constants.
nonisolated struct ApprovalActionRunnerStrings {
    let failureTitle: String
    let failureBody: String
    let authRequiredTitle: String
    let authRequiredBody: String
    let targetBlockedTitle: String
    let targetBlockedBody: String
    let notFoundTitle: String
    let notFoundBody: String
    let agentPausedTitle: String
    let agentPausedBody: String
    let closedTitle: String
    let closedBody: String
    let unconfirmedTitle: String
    let unconfirmedBody: String
    let sendFailedTitle: String
    let notSentTitle: String
    let notSentSignedOutBody: String
    let notSentNoAccountBody: String

    static let live = ApprovalActionRunnerStrings(failureTitle: UntranslatedL10n.notificationApprovalActionFailedTitle,
                                                  failureBody: UntranslatedL10n.notificationApprovalActionFailedBody,
                                                  authRequiredTitle: UntranslatedL10n.notificationApprovalActionAuthRequiredTitle,
                                                  authRequiredBody: UntranslatedL10n.notificationApprovalActionAuthRequiredBody,
                                                  targetBlockedTitle: UntranslatedL10n.notificationApprovalActionTargetBlockedTitle,
                                                  targetBlockedBody: UntranslatedL10n.notificationApprovalActionTargetBlockedBody,
                                                  notFoundTitle: UntranslatedL10n.notificationApprovalActionNotFoundTitle,
                                                  notFoundBody: UntranslatedL10n.notificationApprovalActionNotFoundBody,
                                                  agentPausedTitle: UntranslatedL10n.notificationApprovalActionAgentPausedTitle,
                                                  agentPausedBody: UntranslatedL10n.notificationApprovalActionAgentPausedBody,
                                                  closedTitle: UntranslatedL10n.screenApprovalDetailAlreadyClosedTitle,
                                                  closedBody: UntranslatedL10n.screenApprovalDetailAlreadyClosedMessage,
                                                  unconfirmedTitle: UntranslatedL10n.notificationApprovalActionUnconfirmedTitle,
                                                  unconfirmedBody: UntranslatedL10n.notificationApprovalActionUnconfirmedBody,
                                                  sendFailedTitle: UntranslatedL10n.notificationApprovalActionSendFailedTitle,
                                                  notSentTitle: UntranslatedL10n.notificationApprovalActionNotSentTitle,
                                                  notSentSignedOutBody: UntranslatedL10n.notificationApprovalActionNotSentSignedOutBody,
                                                  notSentNoAccountBody: UntranslatedL10n.notificationApprovalActionNotSentNoAccountBody)
}
