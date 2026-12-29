//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066 § 5.87): what the resolve screen does with the
// user's answer, for a send that went through the send queue AND for one
// that did not.
//
// Encryption refuses to share a room key when a VERIFIED user — the sender
// included — has a device they never signed, or when a user this device had
// verified now has a new identity. Upstream offers to put that right only
// for an item in the send queue: the item wedges, the timeline shows it, a
// tap opens `ResolveVerifiedUserSendFailureScreen`. Interactive Posts send
// raw — the thread's root, a published post, a move in a game — because they
// need the event id back or are not timeline items at all, so the same
// refusal reached the user as «Sorry, an error occurred» with nothing to do
// about it (prod, 2026-10-02: one unsigned device of the user's own made
// every Interactive Post send fail).
//
// Two resolvers, one screen:
// - `sendQueue`: upstream's behaviour unchanged — every answer ignores or
//   withdraws for the WHOLE failure and asks the queue to resend.
// - `RawSendResolution`: every answer resolves THAT user only. The sheet
//   returns only the person's decision; the send is made again once the
//   sheet's view has left the screen (its dismissal over, not just begun), in
//   the caller's own task, and that attempt's own result is what the person
//   is told (agreed with Android, 1.0.4). A raw send has no queue item to
//   resend idempotently, and a sheet swiped away while a resend ran used to
//   answer «not sent» for a post that then went out.
//   A sheet that couldn't be shown (no host, the room's state refused it, or
//   it never appeared within `appearanceDeadline`) is a failure the person is
//   told about, never their «Not now». The accepted bound: a template's first
//   ask presented while the catalogue is still going away can be dropped by
//   SwiftUI, and then ends as «Something went wrong» after at most 5 s; the
//   person can publish again.
//

import Foundation

struct VerifiedUserSendFailureResolver: Hashable {
    /// AGENT-PLATFORM (1.0.5): drops what was refused, under `title`.
    struct Discard {
        let title: String
        let action: () async -> Result<Void, Error>
    }
    
    /// The room whose members the screen names.
    let roomProxy: JoinedRoomProxyProtocol
    /// The user agreed for `current` — one user's part of `failure`.
    /// `isLast`: nobody else in `failure` is still to be asked.
    let resolve: (_ current: TimelineItemSendFailure.VerifiedUser,
                  _ failure: TimelineItemSendFailure.VerifiedUser,
                  _ isLast: Bool) async -> Result<Void, Error>
    /// «Retry»: send again, changing nothing.
    let resend: () async -> Result<Void, Error>
    /// AGENT-PLATFORM (1.0.4, SDK spiral.28): what the sheet calls `resend`: «Retry», or «Done» where there is nothing
    /// to send again.
    let resendTitle: String
    /// The sheet went away, however it went.
    let finished: () -> Void
    /// AGENT-PLATFORM (1.0.5): a third way out, dropping what was refused, where there is one.
    let discard: Discard?
    /// AGENT-PLATFORM (1.0.4): the sheet could not be shown at all; for a raw send that is a failure, not «Not now».
    let notShown: () -> Void
    /// AGENT-PLATFORM (1.0.4): how to take the sheet down if the question gives up on it (it never appeared).
    let setTakeDown: (@escaping () -> Void) -> Void
    /// AGENT-PLATFORM (1.0.4): the sheet's view is on screen.
    let appeared: () -> Void
    /// AGENT-PLATFORM (1.0.4): the sheet's view has left the screen, its dismissal over: `finished` comes as the
    /// dismissal starts.
    let disappeared: () -> Void

    private let id = UUID()

    init(roomProxy: JoinedRoomProxyProtocol,
         resolve: @escaping (TimelineItemSendFailure.VerifiedUser, TimelineItemSendFailure.VerifiedUser, Bool) async -> Result<Void, Error>,
         resend: @escaping () async -> Result<Void, Error>,
         resendTitle: String = L10n.actionRetry,
         discard: Discard? = nil,
         finished: @escaping () -> Void = { },
         notShown: (() -> Void)? = nil,
         setTakeDown: @escaping (@escaping () -> Void) -> Void = { _ in },
         appeared: @escaping () -> Void = { },
         disappeared: @escaping () -> Void = { }) {
        self.roomProxy = roomProxy
        self.resolve = resolve
        self.resend = resend
        self.resendTitle = resendTitle
        self.discard = discard
        self.finished = finished
        self.notShown = notShown ?? finished
        self.setTakeDown = setTakeDown
        self.appeared = appeared
        self.disappeared = disappeared
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    /// A send-queue item: upstream's semantics, unchanged.
    static func sendQueue(sendHandle: SendHandleProxy, roomProxy: JoinedRoomProxyProtocol) -> Self {
        .init(roomProxy: roomProxy,
              resolve: { _, failure, _ in
                  let result = switch failure {
                  case .hasUnsignedDevice(let devices):
                      await roomProxy.ignoreDeviceTrustAndResend(devices: devices, sendHandle: sendHandle)
                  case .changedIdentity(let users):
                      await roomProxy.withdrawVerificationAndResend(userIDs: users, sendHandle: sendHandle)
                  }
                  return result.mapError { $0 }
              },
              resend: {
                  await sendHandle.resend().mapError { $0 }
              })
    }
    
    /// AGENT-PLATFORM (1.0.5): a sent message's edit, removal or reaction that encryption refused, which has no send
    /// handle. Each answer sets aside its own user's part, as a draft's does; the last answer sends it again with
    /// `retry`, and so does «Retry». Until it goes or is discarded, it blocks everything sent after it in the room, so
    /// the sheet also offers to discard it (`discardTitle`), for a person who won't lower anyone's trust.
    static func pendingSend(roomProxy: JoinedRoomProxyProtocol,
                            discardTitle: String,
                            retry: @escaping () async -> Result<Void, Error>,
                            discard: @escaping () async -> Result<Void, Error>) -> Self {
        .init(roomProxy: roomProxy,
              resolve: { current, _, isLast in
                  let result = switch current {
                  case .hasUnsignedDevice(let devices):
                      await roomProxy.ignoreDeviceTrust(devices: devices)
                  case .changedIdentity(let users):
                      await roomProxy.withdrawVerification(userIDs: users)
                  }
                  if case .failure(let error) = result { return .failure(error) }
                  return isLast ? await retry() : .success(())
              },
              resend: retry,
              discard: .init(title: discardTitle, action: discard))
    }
    
    /// AGENT-PLATFORM (1.0.4, SDK spiral.28; docs DESIGNS/posts-moves-simplified.md): «Review» on the banner for a
    /// post's refused move. Each part is set aside as a draft's is (`ignoreDeviceTrust`, `withdrawVerification`), and
    /// nothing is sent: the refused move was let go, and the person taps again. Its second button, with nothing to
    /// resend, says «Done» and closes the sheet.
    static func spiralMovesPaused(roomProxy: JoinedRoomProxyProtocol, finished: @escaping () -> Void) -> Self {
        .init(roomProxy: roomProxy,
              resolve: { current, _, _ in
                  let result = switch current {
                  case .hasUnsignedDevice(let devices):
                      await roomProxy.ignoreDeviceTrust(devices: devices)
                  case .changedIdentity(let users):
                      await roomProxy.withdrawVerification(userIDs: users)
                  }
                  return result.mapError { $0 }
              },
              resend: { .success(()) },
              resendTitle: L10n.actionDone,
              finished: finished)
    }
}

/// AGENT-PLATFORM (1.0.4): what a raw send came to, once the person answered the resolve sheet it needed, if any.
enum RawSendOutcome<Value> {
    case sent(Value)
    /// «Not now», or the person sent the sheet away before deciding: nothing more was sent.
    case notNow
    /// The attempt's own failure: the first one, the one made after the person's decision, or the refusal itself
    /// when the sheet couldn't be shown (the person decided nothing, so they are told).
    case failed(RoomProxyError)

    /// A send with no sheet to ask: its result as it was.
    init(_ result: Result<Value, RoomProxyError>) {
        switch result {
        case .success(let value): self = .sent(value)
        case .failure(let error): self = .failed(error)
        }
    }
}

/// A raw send that encryption refused for a verified user: the person's
/// decision on the resolve sheet. The sheet sends nothing itself; the caller
/// sends again once it has gone.
final class RawSendResolution {
    /// What the person decided.
    enum Decision: Equatable {
        /// «Send anyway» for everyone named, or «Retry»: send again.
        case sendAgain
        /// «Not now», or a swipe.
        case notNow
        /// The sheet couldn't be shown: nobody decided anything.
        case notShown
    }

    /// How many times one send asks before a refusal is its failure, as on Android: a new device each time would
    /// otherwise ask for ever.
    static let maxAsks = 3
    /// How long a sheet is given to appear. One that never does (a presentation SwiftUI dropped) is taken down and
    /// the refusal is the send's failure: the send must not wait for an answer nobody can give. The one deadline:
    /// the presenter only supplies the take-down.
    static let appearanceDeadline: Duration = .seconds(5)
    /// How long a sheet that appeared is given to leave the screen once it was told to go, before the send goes on
    /// regardless: the next sheet waits for this one's dismissal to end, never for ever.
    static let disappearanceDeadline: Duration = .seconds(2)

    private let roomProxy: JoinedRoomProxyProtocol
    private var decided: Decision?
    private var outcome: Decision?
    private var isFinished: Bool {
        outcome != nil
    }
    private var takeDown: (() -> Void)?
    private var waiting: [CheckedContinuation<Decision, Never>] = []
    private var hasAppeared = false
    private var hasDisappeared = false
    private var waitingToBeGone: [CheckedContinuation<Void, Never>] = []

    init(roomProxy: JoinedRoomProxyProtocol) {
        self.roomProxy = roomProxy
    }

    /// Built on demand rather than stored: the resolver holds this object,
    /// and holding the resolver back would keep both alive for ever.
    var resolver: VerifiedUserSendFailureResolver {
        .init(roomProxy: roomProxy,
              resolve: { current, _, isLast in await self.resolve(current, isLast: isLast) },
              resend: { self.decide(.sendAgain) },
              finished: { self.finish() },
              notShown: { self.finish(notShown: true) },
              setTakeDown: { self.takeDown = $0 },
              appeared: { if !self.isFinished { self.hasAppeared = true } },
              disappeared: { self.disappear() })
    }

    /// The person's decision, once the sheet is gone: `.notNow` unless they decided to send again before it went,
    /// `.notShown` when the sheet couldn't be shown.
    func decision() async -> Decision {
        if let outcome { return outcome }
        return await withCheckedContinuation { waiting.append($0) }
    }

    /// Send with `attempt`; when encryption refuses a verified user's devices or identity, `present` the resolve
    /// screen, wait until it has left the screen, and on the person's «send anyway» or «Retry» call `resending` and
    /// `attempt` again. The outcome is the last attempt's own, never the sheet's.
    static func send<Value>(roomProxy: JoinedRoomProxyProtocol,
                            present: (TimelineItemSendFailure.VerifiedUser, VerifiedUserSendFailureResolver) -> Void,
                            resending: () -> Void = { },
                            appearanceDeadline: Duration = appearanceDeadline,
                            disappearanceDeadline: Duration = disappearanceDeadline,
                            attempt: () async -> Result<Value, RoomProxyError>) async -> RawSendOutcome<Value> {
        var asks = 0
        while true {
            let result = await attempt()
            guard case .failure(.verifiedUser(let failure)) = result, asks < maxAsks else { return RawSendOutcome(result) }
            // A refusal that names no one has no one to ask about: Element's resolve screen can't be built for it
            // (it stops the app), so it is the send's failure and the person is told so, as on Android.
            guard !failure.affectedUserIDs.isEmpty else {
                MXLog.error("[SpiralApp] a raw send was refused for a verified user, naming no one")
                return RawSendOutcome(result)
            }
            asks += 1

            MXLog.info("[SpiralApp] a raw send was refused for \(failure.logDescription); asking the user")
            let resolution = RawSendResolution(roomProxy: roomProxy)
            present(failure, resolution.resolver)
            resolution.giveUpUnlessShown(within: appearanceDeadline)
            switch await resolution.decision() {
            case .sendAgain: break
            case .notNow: return .notNow
            case .notShown: return RawSendOutcome(result) // the refusal: the person is told it failed
            }
            // The next sheet, if this send is refused again, is shown only once this one's dismissal is over: one
            // presented while the last animates out can be dropped (Element waits the same way before a new sheet).
            await resolution.gone(within: disappearanceDeadline)
            resending()
        }
    }

    // MARK: - Private

    private func resolve(_ current: TimelineItemSendFailure.VerifiedUser, isLast: Bool) async -> Result<Void, Error> {
        let result = switch current {
        case .hasUnsignedDevice(let devices):
            await roomProxy.ignoreDeviceTrust(devices: devices)
        case .changedIdentity(let users):
            await roomProxy.withdrawVerification(userIDs: users)
        }
        if case .failure(let error) = result { return .failure(error) }
        return isLast ? decide(.sendAgain) : .success(())
    }

    /// The person decided; the sheet then closes, and the send waits for it to be gone.
    private func decide(_ decision: Decision) -> Result<Void, Error> {
        if !isFinished {
            decided = decision
        }
        return .success(())
    }

    private func finish(notShown: Bool = false) {
        guard !isFinished else { return }
        let decision = notShown ? .notShown : decided ?? .notNow
        outcome = decision
        let waiting = waiting
        self.waiting = []
        waiting.forEach { $0.resume(returning: decision) }
    }

    /// A sheet still not on screen after `deadline`, and not answered, was dropped: it couldn't be shown, and the
    /// presenter's take-down removes it.
    private func giveUpUnlessShown(within deadline: Duration) {
        Task { [weak self] in
            try? await Task.sleep(for: deadline)
            guard let self, !hasAppeared, !isFinished else { return }
            MXLog.error("[SpiralApp] the resolve sheet never appeared; the send failed")
            finish(notShown: true)
            takeDown?()
        }
    }

    /// Returns once the sheet's view has left the screen: at once when it never appeared, else when it disappears,
    /// or after `deadline`.
    private func gone(within deadline: Duration) async {
        guard hasAppeared, !hasDisappeared else { return }
        await withCheckedContinuation { continuation in
            waitingToBeGone.append(continuation)
            Task { [weak self] in
                try? await Task.sleep(for: deadline)
                self?.resumeGone()
            }
        }
    }

    private func disappear() {
        hasDisappeared = true
        resumeGone()
    }

    private func resumeGone() {
        let waiting = waitingToBeGone
        waitingToBeGone = []
        waiting.forEach { $0.resume() }
    }
}
