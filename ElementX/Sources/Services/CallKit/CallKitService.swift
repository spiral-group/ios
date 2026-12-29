//
// Copyright 2025 Element Creations Ltd.
// Copyright 2024-2025 New Vector Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import AVFoundation
import CallKit
import Combine
import Foundation
import Intents
import MatrixRustSDK
import PushKit
import UIKit
import UserNotifications

/// Keep this class testable
struct TimeProvider {
    var clock: any Clock<Duration>
    /// Upstream 26.10's addition, for `LiveLocationService`.
    var now: () -> Date = Date.init
}

protocol CXCallControllerProtocol {
    func request(_ transaction: CXTransaction) async throws
    func request(_ transaction: CXTransaction, completion: @escaping @Sendable (Error?) -> Void)
}

extension CXCallController: CXCallControllerProtocol { }

// AGENT-PLATFORM (Brief 0067): upstream's `ElementCallService`, renamed — it is
// the PushKit/CallKit/Recents/decline layer, and it outlived the web view it
// was named after (ADR-0079).
class CallKitService: NSObject, CallKitServiceProtocol, PKPushRegistryDelegate, CXProviderDelegate {
    private struct CallID: Equatable {
        let callKitID: UUID
        let roomID: String
        let rtcNotificationID: String?
        let isVoiceCall: Bool
        /// What the ring called this call ("Group — Person" for a group
        /// ring, the person for a DM). Kept on the ID because two of the
        /// ways a ring dies unanswered — the caller giving up, a second
        /// ring replacing it — happen long after the push that knew the
        /// name has left scope, and the missed-call notification must say
        /// WHO was missed. Outgoing calls carry the plain room name; only
        /// `incomingCallID` ever feeds the missed-call notification.
        var ringDisplayName: String?
        /// The account a ring was for, which its decline is sent as.
        /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): or the account that
        /// placed a call here; `nil` when the screen didn't say.
        var receiverID: String?
        /// AGENT-PLATFORM (1.0.5, ring end): who rang and when; `nil` for a call placed here.
        var ringOrigin: RingOrigin?
        /// AGENT-PLATFORM (1.0.5): whom it is with, found at its first report and carried.
        let person: CallKitPerson

        /// Whether this call is of another account than `userID`. An account
        /// not known is taken for the same one, as before 1.0.4.
        func isOfAnotherAccount(than userID: String?) -> Bool {
            guard let receiverID, let userID else { return false }
            return receiverID != userID
        }
    }

    private let pushRegistry: PKPushRegistry
    private let callController: CXCallControllerProtocol
    private let callProvider: CXProviderProtocol

    /// How long the media stack gets to answer a CallKit action before we stop
    /// waiting. A mute is a local publication toggle (milliseconds); anything
    /// slower is a wedge, and CallKit times the action out on its own soon
    /// after.
    private static let actionReplyTimeout = Duration.seconds(2)
    private let timeProvider: TimeProvider
    private let audio: NativeCallAudioControlling
    /// AGENT-PLATFORM (1.0.4): where a ring's Recents entry is recorded, for its account.
    private let roomRouting: CallKitRoomRouting
    /// AGENT-PLATFORM (1.0.5): who of the phone book a call is with, while they are in it.
    private let people: CallKitPeople
    /// Where the missed-call notification goes. `nil` only in a test process
    /// that did not inject one — a real center would post actual banners from
    /// unit tests, and an un-configured mock crashes by design.
    private let notificationCenter: UserNotificationCenterProtocol?

    /// The claim on the process-wide call audio taken when a CallKit action for
    /// a native call fulfils, held until the call ends.
    ///
    /// CallKit activates whatever category is configured at fulfil time, which
    /// is before any `NativeCallSession` exists — and a call can end without
    /// one ever existing: the user hangs up while routing, the room lookup
    /// fails, the app is suspended between `fulfill()` and the screen. Doing
    /// that configuration with nothing to release left LiveKit's automatic
    /// configuration disabled for the rest of the process.
    private var callKitActivationAudioOwner: NativeCallAudioOwner?

    /// Whether a CallKit audio session is in flight for one of our calls.
    ///
    /// The live call cannot answer that when the deactivation arrives:
    /// `tearDownCallSession` clears `ongoingCallID` synchronously while CallKit
    /// delivers `provider(_:didDeactivate:)` only after the end action has
    /// settled, so by then the call that held the audio is already gone from
    /// this service. This outlives that gap.
    private var isHoldingCallKitAudio = false

    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): every live account's session, where upstream kept one weak client,
    /// the shown account's. A ring is watched, declined and reported missed in the account it rang for.
    private var sessionsPublisher: CurrentValuePublisher<[UserSessionProtocol], Never>?
    private var sessionsCancellable: AnyCancellable?
    private var signedInUserIDs: (() -> [String])?
    /// The accounts with a live session at the last update, so an arrival can be told.
    private var liveUserIDs = Set<String>()
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): the ring whose in-app ring a flow showed.
    private var shownInAppRing: UUID?
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): the live calls reported as not holdable while a ring of another
    /// account is up, so iOS doesn't offer to hold them for it.
    private var callsNotHoldableForRing = Set<UUID>()

    private var incomingCallRoomInfoCancellable: AnyCancellable?
    private var incomingCallID: CallID? {
        didSet {
            Task { await observeIncomingCall() }
        }
    }

    private var endUnansweredCallTask: Task<Void, Never>?

    /// The in-app ring the user accepted, from the tap until its screen
    /// registers in `setupCallSession` or a teardown gives its call up. It
    /// outlives the ring slot: the ring's watcher can retire the ring first
    /// — its caller hung up, a newer ring replaced it, our own join echoed
    /// back as "answered elsewhere" — and the call parked for it at the tap
    /// still has to be resolved (follow-up L1).
    private var acceptedInAppRing: CallID? {
        // Its record goes with it, taken or given up.
        didSet {
            if acceptedInAppRing == nil { callsLiveAtAccept = [] }
        }
    }

    /// The calls in the slots when the user accepted `acceptedInAppRing`.
    /// A screen of one of them is older than the ring's (L2 review).
    private var callsLiveAtAccept = Set<UUID>()

    /// The accepted ring a registration took but did not adopt (it found the
    /// room's live call, or a newer ring of the room in the slot) leaves the
    /// refused-ring record with it.
    private func forgetRefusal(ofUnadopted acceptedRing: CallID?) {
        guard let acceptedRing, ongoingCallID?.callKitID != acceptedRing.callKitID else { return }
        ringsCallKitRefused.remove(acceptedRing.callKitID)
    }

    /// An accepted ring given up: out of the ring slot if it is still there,
    /// and out of the refused-ring record.
    private func forget(acceptedRing: CallID) {
        ringsCallKitRefused.remove(acceptedRing.callKitID)
        guard incomingCallID?.callKitID == acceptedRing.callKitID else { return }
        clearIncomingCallState()
    }

    /// Hands the accepted in-app ring of `roomID` to whatever registers or
    /// gives up its call; an unscoped teardown (`nil`) drops it.
    private func takeAcceptedInAppRing(forRoomID roomID: String?) -> CallID? {
        guard let ring = acceptedInAppRing, roomID == nil || ring.roomID == roomID else { return nil }
        acceptedInAppRing = nil
        return ring
    }

    /// Rings CallKit refused to present (Do Not Disturb, a Focus): they rang
    /// in the app only, so CallKit has no call under their UUIDs, and the
    /// screen that registers one starts it (earlier follow-up 6a).
    private(set) var ringsCallKitRefused = Set<UUID>()

    /// Declines of rings answered here before the user session was restored,
    /// sent the moment it arrives (as the missed calls above).
    private var pendingDeclines = [PendingDecline]()

    /// The declines sent and not answered yet, so a sign-out can wait for
    /// them before the session's token is revoked.
    private var declinesInFlight = [UUID: Task<Void, Never>]()
    /// AGENT-PLATFORM (1.0.5, direct decline): how long the ring in the slot still rings, for its decline's tries.
    private var incomingRingWindow: (callKitID: UUID, remaining: () -> Duration)?
    /// AGENT-PLATFORM (1.0.5, direct decline): the newest ring's server time per room, rooms in the order they rang.
    private var newestRingTimes = [String: UInt64]()
    private var ringTimeRooms = [String]()

    /// Counts the sign-outs: a kept ring's offer that suspended across one is
    /// over.
    private var signOuts = 0

    private var ongoingCallID: CallID? {
        didSet {
            if oldValue?.callKitID != ongoingCallID?.callKitID {
                rememberRingIfOutOfTheSlots(oldValue)
            }
            publishOngoingCallRoom()
        }
    }

    // MARK: - Ring records (1.0.4, Android K2a follow-up and K2 re-offer)

    /// The ring events of the calls taken out of their slot before their
    /// screen's teardown — ended by a third answer, by an answer during their
    /// stop, from the system UI — by CallKit ID, the newest last: a
    /// redelivered push of one (an APNs retry, the NSE run again) is no new
    /// ring. Kept until that teardown, and never more than
    /// `maxRingRecords`: an answer given up before its screen came has no
    /// teardown to wait for (Android `main` 9fa8dc00c8, vectors S40–S42). A
    /// call moving between the slots may be recorded on its way; the slots
    /// answer for it while it is live.
    private var stoppedCallRings = [(callKitID: UUID, rtcNotificationID: String)]()

    /// The events of rings over — every ring that left the slot and every kept
    /// one, whatever its end — the newest last: a redelivered push of one is
    /// nothing (Android `feature/call-ring-reoffer`, S50, S57, S60; the
    /// ring-spend rule, 2026-12-09).
    private var spentRings = [String]()

    /// At most one per room, the newest. A kept ring is never declined: the
    /// person never saw it. Signing out spends them.
    private var keptRings = [KeptRing]()

    /// Calls answered from the CallKit banner whose screen has not registered
    /// them yet. Consulted only with the slots, so an entry of a call that is
    /// over is harmless.
    private var answersAwaitingScreen = Set<UUID>()

    /// Calls whose screen has stopped and whose teardown has not landed yet
    /// (`markCallEnding`): over for the app, still CallKit's (review item 8).
    private var endingCallKitIDs = Set<UUID>()

    /// `callID` unless its screen is stopping.
    private func notEnding(_ callID: CallID?) -> CallID? {
        callID.flatMap { endingCallKitIDs.contains($0.callKitID) ? nil : $0 }
    }

    private func publishOngoingCallRoom() {
        ongoingCallRoomIDSubject.send(notEnding(ongoingCallID)?.roomID)
    }

    private var ongoingCallDisplayName: String?

    /// The outgoing CallKit call that is still ringing and has not been
    /// reported as connected yet.
    private var pendingOutgoingConnectionCallKitID: UUID?
    /// AGENT-PLATFORM (Brief 0067, call audit 2026-09-05, P2): the peer
    /// answered while `setupCallSession` was still inside
    /// `callController.request` — `pendingOutgoingConnectionCallKitID` is
    /// assigned only after that returns, so the `.connected` report used to
    /// fail its guard and be dropped, and nothing retried it: the app showed
    /// a live call while CallKit stayed at "connecting". The early report is
    /// remembered here and honoured the moment the setup catches up.
    private var connectedBeforeSetupCallKitID: UUID?

    let ongoingCallRoomIDSubject = CurrentValueSubject<String?, Never>(nil)
    var ongoingCallRoomIDPublisher: CurrentValuePublisher<String?, Never> {
        ongoingCallRoomIDSubject.asCurrentValuePublisher()
    }

    // MARK: - Call waiting between Spiral calls (Brief 0068 Slice 2)

    /// The second live call, parked. Answering a second Spiral call used to
    /// END the first ("one call screen"); it holds it now, and the two
    /// swap through CallKit so the system UI, Recents and the audio
    /// session agree on which one is active. Written only through
    /// `setHeld(_:name:)` so the id and the name publish together.
    private var heldCallID: CallID?
    private var heldCallDisplayName: String?
    private let heldCallSubject = CurrentValueSubject<CallKitHeldCall?, Never>(nil)
    var heldCallPublisher: CurrentValuePublisher<CallKitHeldCall?, Never> {
        heldCallSubject.asCurrentValuePublisher()
    }

    private func setHeld(_ callID: CallID?, name: String?) {
        let previous = heldCallID
        heldCallID = callID
        heldCallDisplayName = name
        heldCallSubject.send(callID.map { CallKitHeldCall(roomID: $0.roomID, displayName: name ?? $0.ringDisplayName ?? $0.roomID) })
        if previous?.callKitID != callID?.callKitID {
            rememberRingIfOutOfTheSlots(previous)
        }
    }

    func swapCalls() {
        guard let ongoingCallID, let heldCallID else { return }
        MXLog.info("Swapping calls: holding \(ongoingCallID.roomID), resuming \(heldCallID.roomID)")
        let transaction = CXTransaction()
        transaction.addAction(CXSetHeldCallAction(call: ongoingCallID.callKitID, onHold: true))
        transaction.addAction(CXSetHeldCallAction(call: heldCallID.callKitID, onHold: false))
        callController.request(transaction) { error in
            if let error {
                MXLog.error("Swapping calls failed: \(error)")
            }
        }
    }

    /// The previous call is HELD, not ended, when an incoming one is
    /// answered — from the CallKit banner ("Hold & Accept") or the in-app
    /// fallback ring. With a held call already there, that one is over: two
    /// parked calls is not a UI this app has.
    private func parkOngoingCall(_ previous: CallID, answering incoming: CallID) {
        guard notEnding(previous) != nil else {
            endStoppingCall(previous)
            return
        }
        // A call parked for an earlier in-app ring still fills both slots
        // until that ring is resolved; it is not a third call.
        if let twoAgo = heldCallID, twoAgo.callKitID != previous.callKitID {
            MXLog.info("A third call; ending the held one in \(twoAgo.roomID)")
            endHeldCall(twoAgo, reason: .remoteEnded)
        }
        MXLog.info("Answering a call in \(incoming.roomID) while \(previous.roomID) is live; holding the previous one")
        setHeld(previous, name: ongoingCallDisplayName)
        // "Hold & Accept" from the system UI has already sent the hold
        // action; the in-app fallback ring has not. Requesting it again is
        // idempotent on the session side.
        let hold = CXTransaction(action: CXSetHeldCallAction(call: previous.callKitID, onHold: true))
        callController.request(hold) { [weak self] error in
            guard let error else { return }
            MXLog.error("Holding the previous call failed: \(error); holding the session directly")
            // CallKit may refuse to hold a call it knows only as connecting
            // (an outgoing call parked as it goes live). The slot says held,
            // so the session must be too: a live microphone or a ringback
            // under the answer otherwise. Only while it still says so: a late
            // error must not hold a call that is active again.
            Task { @MainActor [weak self] in
                guard let self, heldCallID?.callKitID == previous.callKitID else { return }
                actionsSubject.send(.setCallHeld(true, roomID: previous.roomID))
            }
        }
    }

    /// A call whose screen is stopping is over: an answer or a promotion that
    /// would park or resume it ends it in CallKit instead, and it leaves the
    /// slots, so its screen's teardown finds it gone (review of item 8). The
    /// activation audio is left alone: it may be the answer's already.
    private func endStoppingCall(_ callID: CallID) {
        MXLog.info("The call in \(callID.roomID) is ending; ending it in CallKit rather than parking or resuming it")
        endInCallKitAndLeaveTheSlots(callID)
    }

    /// End the parked call: its screen is told, CallKit is told, the slot
    /// is cleared. The active call is untouched.
    private func endHeldCall(_ held: CallID, reason: CXCallEndedReason) {
        actionsSubject.send(.endCall(roomID: held.roomID))
        callProvider.reportCall(with: held.callKitID, endedAt: nil, reason: reason)
        setHeld(nil, name: nil)
    }

    /// The held call becomes the active one — after a swap, or because the
    /// active one ended with this one waiting behind it.
    private func promoteHeldCall(resumeThroughCallKit: Bool) {
        guard let held = heldCallID else { return }
        guard notEnding(held) != nil else {
            endStoppingCall(held)
            return
        }
        let heldName = heldCallDisplayName ?? held.ringDisplayName ?? held.roomID
        let previousActive = ongoingCallID
        let previousActiveName = ongoingCallDisplayName
        ongoingCallID = held
        ongoingCallDisplayName = heldName
        setHeld(previousActive, name: previousActiveName)
        // A swap does not park a call whose screen is stopping.
        if let previousActive, notEnding(previousActive) == nil {
            endStoppingCall(previousActive)
        }
        if resumeThroughCallKit {
            // The active call ended on its own; CallKit does not resume the
            // held one for us. Idempotent on the session side.
            let transaction = CXTransaction(action: CXSetHeldCallAction(call: held.callKitID, onHold: false))
            callController.request(transaction) { [weak self] error in
                guard let error else { return }
                MXLog.error("Resuming the held call failed: \(error); resuming the session directly")
                // CallKit refused; the session must not stay parked with no
                // control left to lift it. Only while it is still the active
                // call: a late error must not resume one parked again.
                Task { @MainActor [weak self] in
                    guard let self, ongoingCallID?.callKitID == held.callKitID, heldCallID?.callKitID != held.callKitID else { return }
                    actionsSubject.send(.setCallHeld(false, roomID: held.roomID))
                }
            }
        }
        actionsSubject.send(.activeCallChanged(roomID: held.roomID))
    }

    private let actionsSubject: PassthroughSubject<CallKitServiceAction, Never> = .init()
    var actions: AnyPublisher<CallKitServiceAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }

    private var declineListenerHandle: TaskHandle?

    init(callProvider: CXProviderProtocol? = nil,
         callController: CXCallControllerProtocol = CXCallController(),
         timeProvider: TimeProvider? = nil,
         audio: NativeCallAudioControlling? = nil,
         notificationCenter: UserNotificationCenterProtocol? = nil,
         roomRouting: CallKitRoomRouting = .standard,
         phoneBookCallers: PhoneBookCallers = .system) { // AGENT-PLATFORM (1.0.5)
        pushRegistry = PKPushRegistry(queue: nil)
        self.roomRouting = roomRouting
        self.callController = callController
        self.notificationCenter = notificationCenter ?? (ProcessInfo.isRunningTests ? nil : UNUserNotificationCenter.current())

        self.timeProvider = timeProvider ?? TimeProvider(clock: ContinuousClock())
        // LiveKit's `AudioManager` and `AVAudioSession` are process-wide and
        // unusable in a unit-test process, so tokens there are minted against
        // nothing at all.
        self.audio = audio ?? (ProcessInfo.isRunningTests ? InertNativeCallAudioControl() : NativeCallAudioControl())

        if let callProvider {
            self.callProvider = callProvider
        } else {
            self.callProvider = CXProvider(configuration: Self.makeProviderConfiguration(takesPhoneNumbers: roomRouting.matchedCalls.takesPhoneNumbers))
        }
        people = CallKitPeople(callers: phoneBookCallers, matchedCalls: roomRouting.matchedCalls, provider: self.callProvider) // AGENT-PLATFORM (1.0.5)

        super.init()
        people.numberTakenBack = { [weak self] in self?.reportNumberTakenBack(from: $0) } // AGENT-PLATFORM (1.0.5)

        pushRegistry.delegate = self
        pushRegistry.desiredPushTypes = [.voIP]

        self.callProvider.setDelegate(self, queue: nil)
    }

    /// AGENT-PLATFORM (1.0.5): `takesPhoneNumbers` offers Spiral on the card of every contact with a number, whoever they are, so
    /// only while the phone book found somebody (`CallKitPeople`).
    static func makeProviderConfiguration(takesPhoneNumbers: Bool = false) -> CXProviderConfiguration {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = true
        configuration.includesCallsInRecents = true
        // CallKit reads only the alpha, so this can't be `app-logo`, an opaque tile.
        configuration.iconTemplateImageData = Asset.Images.callkitLogo.image.pngData()

        // https://stackoverflow.com/a/46077628/730924
        configuration.supportedHandleTypes = takesPhoneNumbers ? [.generic, .phoneNumber] : [.generic] // AGENT-PLATFORM (1.0.5)

        return configuration
    }

    @discardableResult
    func setupCallSession(roomID: String,
                          roomDisplayName: String,
                          isVoiceCall: Bool,
                          callKitID screenCallKitID: UUID? = nil,
                          userID: String? = nil,
                          personID: String? = nil) async -> UUID? {
        // The accepted in-app ring's screen registering; its watcher may
        // have retired the ring already (follow-up L1).
        let acceptedRing = takeAcceptedInAppRing(forRoomID: roomID)
        defer {
            forgetRefusal(ofUnadopted: acceptedRing)
            // The calls an outgoing registration replaced are over.
            offerKeptRings()
        }
        // A call whose screen is stopping is not this screen's: the outgoing
        // path below replaces it.
        if let ongoingCallID = notEnding(ongoingCallID), ongoingCallID.roomID == roomID {
            ongoingCallDisplayName = roomDisplayName
            registerAnswer(ongoingCallID)
            return ongoingCallID.callKitID
        }
        if let heldCallID = notEnding(heldCallID), heldCallID.roomID == roomID {
            setHeld(heldCallID, name: roomDisplayName)
            registerAnswer(heldCallID)
            return heldCallID.callKitID
        }

        // If this starting from a ring reuse those identifiers
        // Make sure the roomID matches
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): and the account: a ring of another account in the room is no
        // call of this screen's account. It ends as the screen's call goes out, as any ring does.
        let matchingIncomingCallID: CallID? = if let incomingCallID, incomingCallID.roomID == roomID,
                                                 !incomingCallID.isOfAnotherAccount(than: userID) {
            incomingCallID
        } else {
            acceptedRing
        }
        // A screen opened for a call that is gone (an accept a newer one gave
        // up, question 93) registers nothing: as an outgoing call it would
        // replace the calls that are live.
        guard screenCallKitID == nil || matchingIncomingCallID != nil else {
            MXLog.info("The call the screen in \(roomID) was opened for is gone; registering nothing")
            return nil
        }

        makeRoom(for: matchingIncomingCallID, roomID: roomID)
        let callID = matchingIncomingCallID ?? CallID(callKitID: UUID(),
                                                      roomID: roomID,
                                                      rtcNotificationID: nil,
                                                      isVoiceCall: isVoiceCall,
                                                      ringDisplayName: roomDisplayName,
                                                      receiverID: userID,
                                                      person: people.person(personID, of: userID)) // AGENT-PLATFORM (1.0.5)

        // Read before the ring leaves its slot, which drops the record.
        let callKitRefusedTheRing = matchingIncomingCallID.map { ringsCallKitRefused.remove($0.callKitID) != nil } ?? false
        clearIncomingCallState(registering: matchingIncomingCallID)
        ongoingCallDisplayName = roomDisplayName
        ongoingCallID = callID

        // AGENT-PLATFORM (Brief 0063): media runs in this process, so the call
        // is a real CallKit call for its whole life. A real CallKit call is
        // also the only thing that activates the audio session, without which
        // the call connects but stays silent.
        // An answered incoming call already owns this UUID in CallKit, unless
        // CallKit refused its ring: that one is started like an outgoing call.
        guard matchingIncomingCallID == nil || callKitRefusedTheRing else {
            renameAnsweredCall(callID, roomID: roomID, roomDisplayName: roomDisplayName)
            return callID.callKitID
        }

        await startInCallKit(callID, roomID: roomID, roomDisplayName: roomDisplayName, isAnswer: matchingIncomingCallID != nil)
        parkForAcceptedRing(callID, isAnswer: matchingIncomingCallID != nil)
        return callID.callKitID
    }

    /// An outgoing call that goes live while an in-app ring of another room
    /// the user accepted still rings waits behind it, as a call live at the
    /// tap does: the accept is the user's latest tap, and the ring's screen
    /// takes over (review of 6b). The flow coordinator parks this call's
    /// screen when it presents the ring's.
    private func parkForAcceptedRing(_ callID: CallID, isAnswer: Bool) {
        guard !isAnswer, let accepted = acceptedInAppRing, accepted.roomID != callID.roomID,
              isAcceptedRingLive(forRoomID: accepted.roomID), ongoingCallID?.callKitID == callID.callKitID else { return }
        parkOngoingCall(callID, answering: accepted)
    }

    /// The slots before a registration: an answered ring parks the live call
    /// (the in-app fallback ring's was parked at the tap, Brief 0068 Slice
    /// 2, and still sits in the active slot until this registration takes it
    /// over; a ring that skipped that path is parked here), and an OUTGOING
    /// call replaces the calls that are live — the app has one active and one
    /// parked call, never a third. A ring the user accepted is not a call
    /// yet: its screen decides (review of 6b).
    private func makeRoom(for answeredRing: CallID?, roomID: String) {
        if let previous = ongoingCallID {
            if let answeredRing {
                if heldCallID?.callKitID != previous.callKitID {
                    parkOngoingCall(previous, answering: answeredRing)
                }
            } else {
                tearDownCallSession(sendEndCallAction: true, forRoomID: nil, promoteHeld: false, givingUpAcceptedRing: false)
                // Its screen comes down wherever it sits: a promotion can have
                // brought it over this one's (M1 review). This room's screen
                // is the one registering.
                if previous.roomID != roomID {
                    actionsSubject.send(.endCall(roomID: previous.roomID))
                }
            }
        } else if heldCallID != nil, answeredRing == nil {
            tearDownCallSession(sendEndCallAction: true, forRoomID: nil, promoteHeld: false, givingUpAcceptedRing: false)
        }
    }

    /// The registration's CallKit call, started: an outgoing call, or a ring
    /// CallKit refused (`isAnswer`), which rang as incoming already.
    private func startInCallKit(_ callID: CallID, roomID: String, roomDisplayName: String, isAnswer: Bool) async {
        let handle = callHandle(of: callID) // AGENT-PLATFORM (1.0.5): as the contact's, if they are one.
        let startCallAction = CXStartCallAction(call: callID.callKitID, handle: handle)
        startCallAction.contactIdentifier = callID.person.caller?.contactID // AGENT-PLATFORM (1.0.5)
        // Slice 5: a video call is declared as one, so the system UI,
        // Recents and the lock screen agree with what the call is.
        startCallAction.isVideo = !callID.isVoiceCall

        do {
            try await callController.request(CXTransaction(action: startCallAction))
            let update = CXCallUpdate()
            update.hasVideo = !callID.isVoiceCall
            // A held call keeps its transport and parks the audio —
            // declaring support lets iOS drive hold for call waiting
            // instead of tearing the call down.
            update.supportsHolding = holdingOffered(for: callID) // AGENT-PLATFORM (1.0.4)
            update.localizedCallerName = callID.person.caller?.name ?? roomDisplayName
            update.remoteHandle = handle
            callProvider.reportCall(with: callID.callKitID, updated: update)
            // The transport is up but the peer has not answered: report the
            // call as still connecting so the system timer starts on
            // `reportOutgoingCallConnected`, not now.
            callProvider.reportOutgoingCall(with: callID.callKitID, startedConnectingAt: .now)
            pendingOutgoingConnectionCallKitID = callID.callKitID
            if connectedBeforeSetupCallKitID == callID.callKitID {
                MXLog.info("The call connected while CallKit was still being set up; reporting it connected now")
                connectedBeforeSetupCallKitID = nil
                reportOutgoingCallConnected(roomID: roomID)
            }
            // An answered ring was donated as incoming when it rang.
            if !isAnswer {
                await donateCallInteraction(roomID: roomID,
                                            roomDisplayName: roomDisplayName,
                                            isVoiceCall: callID.isVoiceCall,
                                            receiverID: callID.receiverID,
                                            person: callID.person,
                                            direction: .outgoing)
            }
        } catch {
            MXLog.error("Failed requesting start call action with error: \(error)")
        }
    }

    /// The ring introduced itself as "Group — Person"; once answered the call
    /// belongs to the ROOM (the person who started it may leave while others
    /// talk). Without this the system UI kept the ring name until the first
    /// camera toggle rewrote it mid-call (critic A5).
    private func renameAnsweredCall(_ callID: CallID, roomID: String, roomDisplayName: String) {
        let update = CXCallUpdate()
        update.hasVideo = !callID.isVoiceCall
        update.supportsHolding = holdingOffered(for: callID) // AGENT-PLATFORM (1.0.4)
        update.localizedCallerName = callID.person.caller?.name ?? roomDisplayName
        update.remoteHandle = callHandle(of: callID) // AGENT-PLATFORM (1.0.5): as the contact's, if they are one.
        callProvider.reportCall(with: callID.callKitID, updated: update)
    }

    func callKitID(forRoomID roomID: String) -> UUID? {
        [notEnding(ongoingCallID), notEnding(heldCallID), acceptedInAppRing].compactMap { $0 }.first { $0.roomID == roomID }?.callKitID
    }

    func markCallEnding(callKitID: UUID) {
        endingCallKitIDs.insert(callKitID)
        publishOngoingCallRoom()
        offerKeptRings()
    }

    func tearDownCallSession(forRoomID roomID: String?) {
        // Signing out: a kept ring doesn't ring after it, and the caller of a
        // call answered here that never got a screen stops ringing.
        if roomID == nil {
            spendKeptRings()
            declineUnscreenedAnswers(inRoomID: nil)
        }
        tearDownCallSession(sendEndCallAction: true, forRoomID: roomID)
        offerKeptRings()
    }

    func declineCallSession(forRoomID roomID: String) {
        declineUnscreenedAnswers(inRoomID: roomID)
        tearDownCallSession(forRoomID: roomID)
    }

    /// Declines the rings of the calls answered here that never got a screen
    /// — in `roomID`, or anywhere for `nil` — since their caller still rings
    /// for them. One that registered is hung up, not declined, and an
    /// outgoing one had no ring.
    private func declineUnscreenedAnswers(inRoomID roomID: String?) {
        let answers = [ongoingCallID, heldCallID].compactMap { $0 }.filter { answersAwaitingScreen.contains($0.callKitID) }
            + [acceptedInAppRing].compactMap { $0 }
        var declined = Set<UUID>()
        for ring in answers where (roomID == nil || ring.roomID == roomID) && declined.insert(ring.callKitID).inserted {
            MXLog.info("Dropping the answered call in \(ring.roomID) before it got a screen; declining its ring")
            decline(ring)
        }
    }

    func tearDownCallSession(forRoomID roomID: String, callKitID: UUID?) {
        tearDownScreensCall(forRoomID: roomID, callKitID: callKitID, promoteHeld: true)
    }

    func tearDownReplacedCallSession(forRoomID roomID: String, callKitID: UUID?) {
        tearDownScreensCall(forRoomID: roomID, callKitID: callKitID, promoteHeld: false)
    }

    private func tearDownScreensCall(forRoomID roomID: String, callKitID: UUID?, promoteHeld: Bool) {
        defer {
            if let callKitID {
                endingCallKitIDs.remove(callKitID)
                // The screen's teardown: its call's ring is over with it, and a
                // redelivered push of it is still nothing.
                for stopped in stoppedCallRings where stopped.callKitID == callKitID {
                    spend(stopped.rtcNotificationID)
                }
                stoppedCallRings.removeAll { $0.callKitID == callKitID }
                answersAwaitingScreen.remove(callKitID)
            }
            offerKeptRings()
        }
        guard let callKitID else {
            // A call the screen started and never registered: at most a
            // registration in flight. The room's accepted ring is another
            // screen's.
            tearDownCallSession(sendEndCallAction: true, forRoomID: roomID, promoteHeld: promoteHeld, givingUpAcceptedRing: false)
            return
        }
        if acceptedInAppRing?.callKitID == callKitID {
            // The in-app answer's screen ending before it registered.
            tearDownCallSession(sendEndCallAction: true, forRoomID: roomID, promoteHeld: promoteHeld)
        } else if ongoingCallID?.callKitID == callKitID || heldCallID?.callKitID == callKitID {
            // The room's accepted ring is given up only by the screen it
            // landed on: one bound to a call that came after the accept (a
            // redial answered into the ring's screen, review of N1), once the
            // ring no longer rings. A call that was live at the accept is an
            // older screen's, whatever took the ring's slot since (a third
            // room's ring, L2 review): the ring's own screen resolves it.
            let isTheRingsScreen = !callsLiveAtAccept.contains(callKitID)
            tearDownCallSession(sendEndCallAction: true,
                                forRoomID: roomID,
                                promoteHeld: promoteHeld,
                                givingUpAcceptedRing: isTheRingsScreen && !isAcceptedRingLive(forRoomID: roomID))
        } else {
            MXLog.info("Ignoring a teardown in \(roomID): the screen's call \(callKitID) is already over")
        }
    }

    func handleInAppRingDecision(roomID: String, accepted: Bool) {
        guard let incomingCallID, incomingCallID.roomID == roomID else { return }
        // An accept can end a third call.
        defer { offerKeptRings() }

        if accepted {
            if let first = acceptedInAppRing, first.roomID != roomID {
                giveUpEarlierAccept(first)
            }
            // The ring stays tracked so `setupCallSession` can adopt it —
            // only the missed-call consequence is retired here.
            endUnansweredCallTask?.cancel()
            endUnansweredCallTask = nil
            // Brief 0068 Slice 2: the live call is parked NOW, synchronously
            // with the tap, so the flow coordinator finds the held slot set
            // when it presents the new screen — `setupCallSession` runs
            // seconds later, from that screen.
            callsLiveAtAccept = Set([ongoingCallID, heldCallID].compactMap { $0?.callKitID })
            if let previous = ongoingCallID, previous.roomID != roomID {
                parkOngoingCall(previous, answering: incomingCallID)
            }
            acceptedInAppRing = incomingCallID
        } else {
            // `.declinedElsewhere` is the closest CallKit vocabulary for a
            // local decline on a ring CallKit never presented; the report is
            // bookkeeping for the (failed) CallKit call, not UI.
            callProvider.reportCall(with: incomingCallID.callKitID, endedAt: nil, reason: .declinedElsewhere)
            clearIncomingCallState()
        }
    }

    /// Operator question 93: a second in-app accept, of another room, before
    /// the first one's screen registered gives the first up; the user's
    /// latest tap wins. The first ring was retired when the second replaced
    /// it, as any replaced ring is (CallKit told, its in-app ring down, no
    /// decline). What is left is its screen: it comes down, unless its room
    /// has a call of its own whose screen that would be, and its
    /// registration, should it still come, finds its call gone. A call
    /// parked at the first tap stays parked, now for the second.
    private func giveUpEarlierAccept(_ first: CallID) {
        MXLog.info("A second in-app accept gives up the first one in \(first.roomID)")
        acceptedInAppRing = nil
        ringsCallKitRefused.remove(first.callKitID)
        // A call of the room that is merely stopping has no screen to spare (L4 review).
        guard notEnding(ongoingCallID)?.roomID != first.roomID, notEnding(heldCallID)?.roomID != first.roomID else { return }
        actionsSubject.send(.endCall(roomID: first.roomID))
    }

    func isAcceptedRingLive(forRoomID roomID: String) -> Bool {
        guard let acceptedInAppRing, acceptedInAppRing.roomID == roomID else { return false }
        return incomingCallID?.callKitID == acceptedInAppRing.callKitID
    }

    func reportOutgoingCallConnected(roomID: String) {
        guard let ongoingCallID, ongoingCallID.roomID == roomID else { return }
        guard let pendingCallKitID = pendingOutgoingConnectionCallKitID,
              pendingCallKitID == ongoingCallID.callKitID else {
            // Not yet reported as connecting — the setup is still in flight
            // (or already finished and reported connected, in which case the
            // remembered id is stale and harmless: it is cleared on setup).
            connectedBeforeSetupCallKitID = ongoingCallID.callKitID
            return
        }
        connectedBeforeSetupCallKitID = nil

        callProvider.reportOutgoingCall(with: pendingCallKitID, connectedAt: .now)
        pendingOutgoingConnectionCallKitID = nil
    }

    func updateCallVideoState(hasVideo: Bool, callKitID: UUID?) {
        guard let ongoingCallID, ongoingCallID.callKitID == callKitID else { return }

        let update = CXCallUpdate()
        update.hasVideo = hasVideo
        update.supportsHolding = holdingOffered(for: ongoingCallID) // AGENT-PLATFORM (1.0.4)
        update.localizedCallerName = ongoingCallID.person.caller?.name ?? ongoingCallDisplayName
        update.remoteHandle = callHandle(of: ongoingCallID) // AGENT-PLATFORM (1.0.5): as the contact's, if they are one.
        callProvider.reportCall(with: ongoingCallID.callKitID, updated: update)
    }

    func requestAudioEnabled(_ enabled: Bool, roomID: String) async -> Bool {
        guard let ongoingCallID, ongoingCallID.roomID == roomID else {
            MXLog.info("No live CallKit call for \(roomID); the microphone change is the screen's to apply")
            return false
        }

        #if targetEnvironment(simulator)
        // The simulator's `CXSetMutedCallAction` delegate fulfils without
        // touching the media (see `provider(_:perform: CXSetMutedCallAction)`),
        // so routing through it would mute nothing.
        return false
        #else
        let transaction = CXTransaction(action: CXSetMutedCallAction(call: ongoingCallID.callKitID, muted: !enabled))
        return await withCheckedContinuation { continuation in
            callController.request(transaction) { error in
                if let error {
                    MXLog.error("CallKit refused the microphone change: \(error); applying it directly")
                }
                continuation.resume(returning: error == nil)
            }
        }
        #endif
    }

    // MARK: - PKPushRegistryDelegate

    func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) { }

    /// A VoIP push, validated.
    ///
    /// Extracted because `pushRegistry(_:didReceiveIncomingPushWith:for:)` grew
    /// past the point where its shape was readable: four required-field guards,
    /// four optional lookups and a routing side-effect all ran before the first
    /// decision about whether this push was even going to ring. Separating "what
    /// did we receive" from "what do we do about it" is what makes the ORDER of
    /// those decisions visible — and the order was wrong in two places.
    ///
    /// Returns `nil` when a required field is absent, logging which one.
    private struct IncomingCallPush {
        let roomID: String
        let rtcNotificationID: String
        let roomDisplayName: String?
        let isDM: Bool
        let callerID: String
        let callerDisplayName: String
        let callerAvatarData: Data?
        /// The account the NSE received the call's notification for.
        let receiverID: String
        let isVoiceCall: Bool
        /// AGENT-PLATFORM (1.0.5, ring end): when the ring's notification was sent, by the server's clock, in ms.
        let rtcNotifyTimestamp: UInt64

        /// What the ring is called everywhere the user sees it: the person
        /// for a DM (the room name IS their name there), "Group — Person"
        /// for a group, so a group ring is recognisable as the group's
        /// before deciding whether this particular person warrants
        /// answering. The guard also swallows the no-sender-name case,
        /// where `callerDisplayName` already fell back to the room name —
        /// "Group — Group" helps nobody.
        var ringDisplayName: String {
            guard !isDM, let roomDisplayName, roomDisplayName != callerDisplayName else {
                return callerDisplayName
            }
            return "\(roomDisplayName) — \(callerDisplayName)"
        }

        /// Seconds of ring left, computed by the NSE from two SERVER timestamps
        /// so the device clock never enters it (audit W6-5-3).
        let remainingRingSeconds: Int

        init?(payload: PKPushPayload) {
            let dictionary = payload.dictionaryPayload

            // AGENT-PLATFORM (1.0.5): one rule for what a ring's push must carry, so a test can hold it.
            if let missing = CallKitService.missingRingKey(in: dictionary) {
                // The missing key only: the payload carries the caller's and the room's names, and the log can be mailed to support.
                MXLog.error("Something went wrong, an incoming voip push is missing \(missing.rawValue)")
                assertionFailure("Incoming voip push is missing \(missing.rawValue)")
                return nil
            }
            guard let roomID = dictionary[CallKitNotificationKey.roomID.rawValue] as? String,
                  let rtcNotificationID = dictionary[CallKitNotificationKey.rtcNotifyEventID.rawValue] as? String,
                  let receiverID = dictionary[CallKitNotificationKey.receiverID.rawValue] as? String,
                  let rtcNotifyTimestamp = CallKitService.ringTimestamp(in: dictionary),
                  let remainingRingSeconds = dictionary[CallKitNotificationKey.remainingRingSeconds.rawValue] as? Int else {
                return nil // `missingRingKey` checked each of them.
            }
            self.receiverID = receiverID
            self.rtcNotifyTimestamp = rtcNotifyTimestamp

            let roomDisplayName = dictionary[CallKitNotificationKey.roomDisplayName.rawValue] as? String

            self.roomID = roomID
            self.rtcNotificationID = rtcNotificationID
            self.remainingRingSeconds = remainingRingSeconds
            self.roomDisplayName = roomDisplayName
            // A DM when absent: the NSE ships in lockstep with the app so the
            // key is always there in practice, and the DM reading degrades to
            // the plain caller name rather than a mislabelled group.
            isDM = dictionary[CallKitNotificationKey.isDM.rawValue] as? Bool ?? true
            callerID = dictionary[CallKitNotificationKey.callerID.rawValue] as? String ?? roomID
            callerDisplayName = dictionary[CallKitNotificationKey.callerDisplayName.rawValue] as? String
                ?? roomDisplayName
                ?? roomID
            callerAvatarData = dictionary[CallKitNotificationKey.callerAvatarData.rawValue] as? Data
            isVoiceCall = dictionary[CallKitNotificationKey.isVoiceCall.rawValue] as? Bool ?? false
        }
    }

    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
        guard let push = IncomingCallPush(payload: payload) else {
            reportImmediatelyEndedCall(reason: .failed, completion: completion)
            return
        }
        noteRingTime(of: push) // AGENT-PLATFORM (1.0.5, direct decline)

        let roomID = push.roomID
        let roomDisplayName = push.roomDisplayName

        // A REDELIVERED push (an APNs retry, the NSE run again) is not a new
        // call: of the ring already on screen — without this the C5
        // replacement below retired the LIVE ring as `.unanswered` and re-rang
        // it under a fresh UUID (audit W6-5-1) — of a call this device has,
        // also when its screen is stopping (L1 review) or it left its slot
        // before that screen's teardown (1.0.4), of a kept ring, or of a ring
        // already over without becoming a call here.
        if knowsRing(push.rtcNotificationID) {
            MXLog.warning("Duplicate push for a ring this device knows in room \(roomID); reporting it as handled")
            reportImmediatelyEndedCall(reason: .answeredElsewhere,
                                       callerInfo: callerInfo(of: push, else: roomID, name: roomDisplayName),
                                       completion: completion)
            return
        }

        // A call whose screen is stopping is no duplicate: a redial during
        // the stop rings, and an answer ends the stopping call rather than
        // parking it. A ring for the room of a call answered from CallKit
        // whose screen hasn't registered is kept for when that call is over
        // (1.0.4); one already over by now is a missed call below. A held
        // room's ring rings at once, as ever.
        if let ongoing = notEnding(ongoingCallID), ongoing.roomID == roomID {
            let isAwaitingScreen = answersAwaitingScreen.contains(ongoing.callKitID)
            if isAwaitingScreen, push.remainingRingSeconds > 0 {
                keep(push, for: ongoing)
                // Its Recents entry calls back into its room, as a ring's does.
                roomRouting.store(roomID: roomID, for: push.callerID, userID: push.receiverID)
                // Reported under the caller and name its ring will have, so
                // the Phone app folds the two into one Recents entry should
                // it ring later; CallKit has no per-call Recents switch.
                reportImmediatelyEndedCall(reason: .answeredElsewhere,
                                           callerInfo: callerInfo(of: push, else: push.callerID, name: push.ringDisplayName),
                                           completion: completion)
                return
            }
            if !isAwaitingScreen {
                MXLog.warning("Call already ongoing for room \(roomID), reporting the push as handled")
                reportImmediatelyEndedCall(reason: .answeredElsewhere,
                                           callerInfo: callerInfo(of: push, else: roomID, name: roomDisplayName),
                                           completion: completion)
                return
            }
        }

        // Audit W6-5-3 — how long is LEFT, computed by the NSE from two
        // server timestamps. This used to be an absolute expiry date
        // compared against the device clock with zero tolerance, so a
        // device whose clock ran ahead of the homeserver classified every
        // incoming call as already expired: CallKit flashed and died and
        // the user saw a missed call they were never offered.
        //
        // Checked BEFORE the retire below, not after. Validating the new
        // push only once the LIVE ring had already been torn down meant a
        // stale or malformed second push killed a call the user could still
        // have answered — and then reported itself missed as well, so two
        // calls ended for the price of one bad one. Nothing may be
        // destroyed on behalf of a push that is not going to ring.
        guard push.remainingRingSeconds > 0 else {
            MXLog.warning("Call expired for room \(roomID), reporting it as missed")
            // No `clearIncomingCallState()` here (critic A7): the dedup guard
            // above already returned for a redelivery of the LIVE ring, so
            // any `incomingCallID` at this point is a DIFFERENT call the user
            // can still answer — an expired push must not destroy its timer,
            // room observer and decline listener as collateral.
            reportImmediatelyEndedCall(reason: .unanswered,
                                       missed: push,
                                       callerInfo: callerInfo(of: push, else: roomID, name: roomDisplayName),
                                       completion: completion)
            return
        }

        // One pending ring per room, the newest: a ring of a room with a kept
        // ring (its call held now) replaces that one, a missed call.
        if let old = keptRings.first(where: { $0.push.roomID == roomID }) {
            keptRings.removeAll { $0.push.roomID == roomID }
            spend(old.push.rtcNotificationID)
            postMissedCallNotification(roomID: roomID, displayName: old.push.ringDisplayName, receiverID: old.push.receiverID)
        }

        ring(push, for: Self.ringDuration(of: push), completion: completion)
    }

    // MARK: - CXProviderDelegate

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        MXLog.info("Call provider did activate audio session")

        // AGENT-PLATFORM (Brief 0063): the media engine is parked until this
        // point, which is what makes audio survive answering on a locked
        // device.
        isHoldingCallKitAudio = true
        audio.callKitDidActivate(audioSession)
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        MXLog.info("Call provider did deactivate audio session")

        // AGENT-PLATFORM (Brief 0063): deliberately NOT keyed on the live call
        // — see `isHoldingCallKitAudio`. CallKit delivers this only after the
        // end action has settled, and `tearDownCallSession` has cleared the
        // call by then, so reading the live call made the engine-parking
        // safety net a no-op in the normal ordering.
        guard isHoldingCallKitAudio else { return }

        isHoldingCallKitAudio = false
        audio.callKitDidDeactivate(audioSession)
    }

    func providerDidReset(_ provider: CXProvider) {
        MXLog.info("Call provider did reset: \(provider)")

        // Every call this provider had is gone, so nothing is left to end the
        // activation window the usual way.
        isHoldingCallKitAudio = false
        releaseCallKitActivationAudio()

        // Audit W6-6-4: the SESSION does not die with the provider — a live
        // call kept its microphone and transport running with no
        // CallKit call attached, no system mute and no system end. A reset
        // means CallKit lost the call either way, so end it honestly.
        if let ongoingCallID {
            MXLog.warning("Provider reset with a live call in \(ongoingCallID.roomID); ending it")
            actionsSubject.send(.endCall(roomID: ongoingCallID.roomID))
        }
        if let heldCallID {
            MXLog.warning("Provider reset with a held call in \(heldCallID.roomID); ending it")
            actionsSubject.send(.endCall(roomID: heldCallID.roomID))
            setHeld(nil, name: nil)
        }
        clearIncomingCallState()
        tearDownCallSession(sendEndCallAction: false, forRoomID: nil, promoteHeld: false)
        offerKeptRings()
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        // Matched by the action's OWN call UUID (audit C5): with a stale ring
        // still on screen next to a fresh one, answering the stale UI used to
        // grab whatever `incomingCallID` currently held and join the WRONG
        // room. And an unmatched action must `fail()`, not fall through — a
        // dropped action wedges the system call UI until CallKit's own
        // timeout (audit A5-3, the answer racing ring expiry).
        guard let incomingCallID, incomingCallID.callKitID == action.callUUID else {
            MXLog.error("Failed answering incoming call: the action's call \(action.callUUID) is not the live ring")
            action.fail()
            return
        }

        // The user said yes — the missed-call timer dies NOW, synchronously;
        // an answer in the ring's final second must not lose the race and
        // post a "Missed call" for a call the user had just joined (critic
        // A1/B2).
        endUnansweredCallTask?.cancel()
        endUnansweredCallTask = nil

        // CallKit activates the audio session with whatever category is set at
        // fulfil time. On a fresh launch the answer arrives before the call
        // screen configures `.playAndRecord`, CallKit skips activation entirely
        // (no `provider(_:didActivate:)`) and the call stays silent.
        isHoldingCallKitAudio = true
        claimCallKitActivationAudio()

        // First fulfil the action
        action.fulfill()

        // AGENT-PLATFORM (Brief 0063): the CallKit call stays alive for the
        // whole call — media is in this process and the audio session is its.
        // Answering while another call is live. This app has one call
        // screen, so the previous call is over — and CallKit has to be
        // told. Overwriting the slot silently left the system holding a
        // call this service no longer knew about: every later action for
        // it fell through to the untracked branch, so it could not be
        // ended, held or muted, and it stayed in the system UI until the
        // OS gave up.
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): the calls of another account end instead: the app switches to
        // the answered call's account, and the switch stops the flow that would hold them.
        endCalls(ofAnotherAccountThan: incomingCallID)
        if let previous = ongoingCallID, previous.callKitID != incomingCallID.callKitID {
            parkOngoingCall(previous, answering: incomingCallID)
        }

        // The ring said it couldn't be held, for the calls it ended; the call it is now can.
        let wasUnholdable = !callsNotHoldableForRing.isEmpty
        clearIncomingCallState()
        if wasUnholdable {
            reportHolding(true, for: incomingCallID.callKitID)
        }
        ongoingCallID = incomingCallID
        ongoingCallDisplayName = incomingCallID.ringDisplayName
        answersAwaitingScreen.insert(incomingCallID.callKitID)
        actionsSubject.send(.startCall(roomID: incomingCallID.roomID,
                                       isVoiceCall: incomingCallID.isVoiceCall,
                                       receiverID: incomingCallID.receiverID))
        // The answer can have ended a third call or a stopping one.
        offerKeptRings()
    }

    // AGENT-PLATFORM (Brief 0063)
    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        MXLog.info("Call provider did start outgoing call")
        // Same category-at-fulfil-time requirement as CXAnswerCallAction. An
        // action for a call we do not know leaves the latch alone — it says
        // nothing about the call that is holding the audio.
        if callID(matching: action.callUUID) != nil {
            isHoldingCallKitAudio = true
            claimCallKitActivationAudio()
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        #if targetEnvironment(simulator)
        // Like `CXEndCallAction`, this arrives unprompted on simulators. Acting
        // on it mutes the microphone, and because the call runs on a shared
        // play-and-record audio unit that also silences what we play back.
        action.fulfill()
        #else
        setMuted(action.isMuted, forCallKitID: action.callUUID) { succeeded in
            if succeeded {
                action.fulfill()
            } else {
                // Fulfilling regardless is what left the system call UI showing
                // "muted" over a live microphone.
                action.fail()
            }
        }
        #endif
    }

    /// Asks whoever owns the microphone to change it and reports back whether
    /// it actually changed.
    ///
    /// Split out of the delegate method because the simulator branch above
    /// compiles this path away in tests, and because `CXAction.isComplete`
    /// cannot tell a fulfilled action from a failed one.
    /// `callKitID` is the action's own UUID, so a mute lands on the call the
    /// system meant rather than on whatever the ongoing slot holds — muting a
    /// held call must not mute the active one. `nil` targets the live call,
    /// which is what the in-app control wants.
    func setMuted(_ muted: Bool, forCallKitID callKitID: UUID? = nil, completion: @escaping (Bool) -> Void) {
        let target = if let callKitID { callID(matching: callKitID) } else { ongoingCallID }
        guard let target else {
            // No call is carrying audio, so a mute of it is already true and
            // an unmute has nothing to start. Failing here made CallKit
            // re-issue the action every audio frame (the retry storm behind
            // the post-call crackle, 2026-09-07); there is nothing to retry.
            MXLog.info("No matching call for a CallKit mute change; fulfilling it as a no-op")
            completion(true)
            return
        }

        var timeoutTask: Task<Void, Never>?
        let reply = CallKitActionReply { succeeded in
            timeoutTask?.cancel()
            if !succeeded {
                MXLog.error("The call microphone refused a CallKit mute change")
            }
            completion(succeeded)
        }

        // A screen that never answers — dismissed mid-action, wedged media —
        // must not leave CallKit waiting. Failing is the safe default: a mute
        // we cannot prove must never be shown as done.
        timeoutTask = Task { [weak self] in
            try? await self?.timeProvider.clock.sleep(for: Self.actionReplyTimeout)
            guard !Task.isCancelled else { return }
            MXLog.error("Timed out waiting for the call microphone to answer a CallKit mute change")
            reply.send(false)
        }

        actionsSubject.send(.setAudioEnabled(!muted, roomID: target.roomID, reply: reply))
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        // Call waiting: iOS holds this call when the user answers another
        // one. The session parks the audio and keeps the transport.
        //
        // Matched by the action's own UUID, for the reason W6-5-4 gave for
        // the end action: hold is the one control that only exists BECAUSE a
        // second call does, so acting on whatever the ongoing slot happened to
        // hold meant a swap could hold the call it had just resumed.
        guard let callID = callID(matching: action.callUUID) else {
            MXLog.error("Hold action for an untracked call \(action.callUUID); fulfilling with nothing to do")
            action.fulfill()
            return
        }

        // Brief 0068 Slice 2: resuming the parked call (the system UI's
        // swap) makes it the active one; the previously active call has
        // its own hold action in the same transaction, in either order.
        if !action.isOnHold, let heldCallID, heldCallID.callKitID == action.callUUID {
            promoteHeldCall(resumeThroughCallKit: false)
        }
        actionsSubject.send(.setCallHeld(action.isOnHold, roomID: callID.roomID))
        action.fulfill()
        // A swap ends a call whose screen is stopping.
        offerKeptRings()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        #if targetEnvironment(simulator)
        // This gets called for no reason on simulators, where CallKit
        // isn't even supported, ignore it.
        #else
        endCall(matching: action.callUUID)
        action.fulfill()
        #endif
    }

    /// What a CallKit end action does, split from the delegate method the way
    /// `setMuted` already is — and for a sharper reason: the delegate body is
    /// compiled out on simulators, and unit tests run on simulators, so the
    /// W6-5-4 fix in here — a P1: declining a call-waiting ring used to hang
    /// up the LIVE call — had zero regression protection. A refactor of the
    /// two-slot matching could not have failed any gate on this machine.
    ///
    /// Matched by the action's OWN call UUID (audit W6-5-4). The old handler
    /// acted on BOTH slots for every end action: declining a call-waiting
    /// ring hung up the live call, and ending the live call sent an MSC4310
    /// decline for an unrelated ring — the caller saw "declined" while the
    /// callee's phone kept ringing.
    func endCall(matching callKitID: UUID) {
        defer { offerKeptRings() }
        if let ongoingCallID, ongoingCallID.callKitID == callKitID {
            actionsSubject.send(.endCall(roomID: ongoingCallID.roomID))
            // Scoped to the active call: a parked one behind it comes back.
            tearDownCallSession(sendEndCallAction: false, forRoomID: ongoingCallID.roomID)
        } else if let heldCallID, heldCallID.callKitID == callKitID {
            // Ending the parked call from the system UI: the active one is
            // untouched (Brief 0068 Slice 2). CallKit already knows.
            MXLog.info("Ending the held call in \(heldCallID.roomID)")
            actionsSubject.send(.endCall(roomID: heldCallID.roomID))
            setHeld(nil, name: nil)
        } else if let incomingCallID, incomingCallID.callKitID == callKitID {
            decline(incomingCallID)
            clearIncomingCallState()
        } else {
            // A call this service no longer tracks (raced teardown, provider
            // reset). Nothing to act on — but the action must still settle.
            MXLog.warning("End action for an untracked call \(callKitID); fulfilling with nothing to do")
        }
    }

    // MARK: - Private

    /// The call a CallKit action refers to. Actions carry the UUID of the call
    /// they belong to, which is the only honest way to find THIS call while a
    /// ring and an ongoing call coexist.
    private func callID(matching callKitID: UUID) -> CallID? {
        if ongoingCallID?.callKitID == callKitID {
            return ongoingCallID
        }
        if heldCallID?.callKitID == callKitID {
            return heldCallID
        }
        if incomingCallID?.callKitID == callKitID {
            return incomingCallID
        }
        return nil
    }

    /// Takes the audio window a fulfilling CallKit action opens.
    ///
    /// The new claim is taken BEFORE any previous one is given back: releasing
    /// first would drop the holder count to zero between two CallKit calls and
    /// tear the audio down in the gap.
    private func claimCallKitActivationAudio() {
        let previous = callKitActivationAudioOwner
        callKitActivationAudioOwner = audio.claimActivationWindow()

        if let previous {
            audio.releaseActivationWindow(previous)
        }
    }

    /// Gives that window back. Safe to call on any path that ends a call —
    /// which is the point, because the paths that end one WITHOUT ever
    /// producing a `NativeCallSession` are exactly the ones that used to leave
    /// the process without a microphone.
    private func releaseCallKitActivationAudio() {
        guard let owner = callKitActivationAudioOwner else { return }
        callKitActivationAudioOwner = nil
        audio.releaseActivationWindow(owner)
    }

    /// Ends the ongoing CallKit call. `roomID` scopes it to one call; `nil`
    /// means "whatever is live", which is what sign-out and a provider reset
    /// want.
    ///
    /// Scoped because a replaced screen tears itself down asynchronously and
    /// slowly — an end tone, a Matrix leave and a transport disconnect, seconds
    /// in all. Answering a second call swaps the ongoing slot while the old
    /// screen is still stopping, so an unscoped teardown ended the call the
    /// user had just answered.
    ///
    /// Brief 0068 Slice 2: `roomID == nil` is UNSCOPED — sign-out, a provider
    /// reset, an outgoing call replacing everything — and ends the parked
    /// call too. A scoped teardown of the active call promotes the parked
    /// one unless `promoteHeld` says otherwise. A screen ending a call of
    /// its own leaves the room's accepted ring alone (`givingUpAcceptedRing`,
    /// follow-up N1): that ring is another screen's.
    private func tearDownCallSession(sendEndCallAction: Bool = true,
                                     forRoomID roomID: String? = nil,
                                     promoteHeld: Bool = true,
                                     givingUpAcceptedRing: Bool = true) {
        // Whatever ends here, the accepted ring of this room has no screen
        // left to register, and its ring goes with it — also when no call
        // is live to fall back to.
        let acceptedRing = givingUpAcceptedRing ? takeAcceptedInAppRing(forRoomID: roomID) : nil
        if let acceptedRing {
            forget(acceptedRing: acceptedRing)
        }
        // The parked call's screen ending itself: its CallKit call goes, the
        // active one is untouched.
        if let roomID, let heldCallID, heldCallID.roomID == roomID {
            MXLog.info("Tearing down the held call in \(roomID)")
            if sendEndCallAction {
                endInCallKit(heldCallID.callKitID)
            }
            // In the in-app ring's tap→adoption window the parked call still
            // sits in the active slot too; a dead call must not stay there
            // to be re-parked by the adoption.
            if ongoingCallID?.callKitID == heldCallID.callKitID {
                releaseCallKitActivationAudio()
                ongoingCallID = nil
                ongoingCallDisplayName = nil
            }
            setHeld(nil, name: nil)
            return
        }
        if let roomID, let ongoingCallID, ongoingCallID.roomID != roomID {
            // The accepted in-app ring's call not starting (room lookup,
            // coordinator init, the ring ending or being replaced first —
            // follow-up L1): the ring goes, and the call parked for it comes
            // back rather than staying held for nothing.
            if acceptedRing != nil {
                MXLog.info("The accepted ring in \(roomID) never started; un-parking \(ongoingCallID.roomID)")
                if let heldCallID, heldCallID.callKitID == ongoingCallID.callKitID {
                    setHeld(nil, name: nil)
                    callController.request(CXTransaction(action: CXSetHeldCallAction(call: heldCallID.callKitID, onHold: false))) { error in
                        if let error {
                            MXLog.error("Un-parking failed: \(error)")
                        }
                    }
                    // Its screen may have stayed parked for this accept,
                    // behind a screen the accept gave up.
                    actionsSubject.send(.activeCallChanged(roomID: heldCallID.roomID))
                }
                return
            }
            MXLog.info("Ignoring a teardown for \(roomID); the live call is in \(ongoingCallID.roomID)")
            return
        }
        if roomID == nil, let heldCallID {
            MXLog.info("Unscoped teardown: ending the held call in \(heldCallID.roomID) too")
            if sendEndCallAction {
                endInCallKit(heldCallID.callKitID)
            }
            actionsSubject.send(.endCall(roomID: heldCallID.roomID))
            setHeld(nil, name: nil)
        }

        if sendEndCallAction, let ongoingCallID {
            endInCallKit(ongoingCallID.callKitID)
        }

        // The session that took its own claim is gone by now (the screen tears
        // itself down first), so this is what actually returns the audio to the
        // SDK. `isHoldingCallKitAudio` deliberately survives: the
        // deactivation it is for has not been delivered yet.
        releaseCallKitActivationAudio()

        ongoingCallID = nil
        ongoingCallDisplayName = nil
        pendingOutgoingConnectionCallKitID = nil
        connectedBeforeSetupCallKitID = nil

        // The active call is gone; a parked one comes back (Brief 0068
        // Slice 2). CallKit does not resume it on its own, so we ask.
        if promoteHeld, heldCallID != nil {
            promoteHeldCall(resumeThroughCallKit: true)
        }
    }

    /// Every VoIP push must be reported to CallKit via `reportNewIncomingCall`, otherwise iOS
    /// terminates the app with `NSInternalInconsistencyException`. On early-return paths we report
    /// a call and immediately end it. `callerInfo` names the call after the room so the brief
    /// system UI and the Recents entry show the room rather than "Unknown", and the entry can be
    /// tapped to call back. AGENT-PLATFORM (1.0.5): it is a contact's own (`callerInfo(of:else:name:)`).
    /// AGENT-PLATFORM (1.0.5): `missed` is a ring the person is told they missed, unless CallKit says that its caller is blocked.
    private func reportImmediatelyEndedCall(reason: CXCallEndedReason,
                                            missed push: IncomingCallPush? = nil,
                                            callerInfo: (handle: CXHandle, name: String?)? = nil,
                                            completion: @escaping () -> Void) {
        let callID = UUID()
        let update = CXCallUpdate()
        update.hasVideo = false

        if let callerInfo {
            update.localizedCallerName = callerInfo.name
            update.remoteHandle = callerInfo.handle
        }

        // CallKit invokes the completion on a background queue, so hop back to the main actor
        // to report the ended call and to run the (main actor bound) completion.
        let mainActorCompletion = { @MainActor @Sendable in completion() }
        callProvider.reportNewIncomingCall(with: callID, update: update) { [weak self] error in
            if let error {
                MXLog.error("Failed reporting immediately ended call with error: \(error)")
            }

            Task { @MainActor in
                self?.callProvider.reportCall(with: callID, endedAt: nil, reason: reason)
                if let push, !CallKitPeople.isCallerBlocked(error) { // AGENT-PLATFORM (1.0.5)
                    self?.postMissedCallNotification(roomID: push.roomID, displayName: push.ringDisplayName, receiverID: push.receiverID)
                }
                mainActorCompletion()
            }
        }
    }

    private func observeIncomingCall() async {
        incomingCallRoomInfoCancellable = nil

        guard let incomingCallID else {
            MXLog.info("No incoming call to observe for.")
            return
        }

        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): in the ring's own account; another account in the room would
        // watch someone else's ring. One not live yet is watched once its session arrives (`updateLiveSessions`).
        guard let clientProxy = clientProxy(for: incomingCallID.receiverID) else {
            MXLog.warning("The ring's account has no session yet to fetch the room.")
            return
        }

        guard case let .joined(roomProxy) = await clientProxy.roomForIdentifier(incomingCallID.roomID) else {
            MXLog.warning("Failed to fetch a joined room for the incoming call.")
            return
        }

        // AGENT-PLATFORM (Brief 0067, call audit 2026-09-05): the lookup
        // above suspends, and a NEWER ring can replace this one meanwhile
        // — with its own observers already installed. Installing this
        // ring's over them handed the newer ring's fate to the older
        // ring's room, and the older caller's hang-up then cleared the
        // newer ring's timer and decline listener while the phone was
        // still ringing for it: answering failed the UUID guard.
        guard self.incomingCallID?.callKitID == incomingCallID.callKitID else {
            MXLog.info("Ring \(incomingCallID.callKitID) was replaced while its room was being looked up; not observing it")
            return
        }

        roomProxy.subscribeToRoomInfoUpdates()

        // AGENT-PLATFORM (1.0.5, ring end): upstream dropped every update until the room showed a call, so a call over
        // before the watch started was never seen ending; the watch reads the ring's own facts too (`watchCall`).
        incomingCallRoomInfoCancellable = watchCall(of: incomingCallID, in: roomProxy)
        // AGENT-PLATFORM (1.0.4, ring spend): the room's state can end the ring as the watch starts.
        guard keepsWatching(incomingCallID) else { return }

        guard let rtcNotificationID = incomingCallID.rtcNotificationID else {
            MXLog.warning("Decline: No RTC notification ID found for the incoming call.")
            return
        }

        MXLog.info("Observe decline events for notification \(rtcNotificationID)")

        let listener: CallDeclineListener = SDKListener.onMainActor { [weak self] senderID in
            guard let self else { return }

            // AGENT-PLATFORM (1.0.5): never from whom; an MXID stays out of the call's log.
            MXLog.debug("Call declined event received")

            if senderID == roomProxy.ownUserID {
                // Stop ringing!
                MXLog.debug("Call declined elsewhere")
                reportEndedCall(incomingCallID: incomingCallID, reason: .declinedElsewhere)
            }
        }

        guard case let .success(handle) = roomProxy.subscribeToCallDeclineEvents(rtcNotificationEventID: rtcNotificationID, listener: listener) else {
            MXLog.error("Unable to listen for decline events.")
            return
        }

        declineListenerHandle = handle
    }

    private func reportEndedCall(incomingCallID: CallID, reason: CXCallEndedReason) {
        callProvider.reportCall(with: incomingCallID.callKitID, endedAt: nil, reason: reason)
        // Only the ring that still owns the incoming slot may clear it: a
        // late callback for a ring that was already replaced reports its own
        // CallKit call ended (above) and touches nothing else.
        guard self.incomingCallID?.callKitID == incomingCallID.callKitID else {
            MXLog.info("Ring \(incomingCallID.callKitID) ended after being replaced; the live ring is untouched")
            return
        }
        // Only the caller hanging up mid-ring is a missed call. Answered or
        // declined elsewhere means the user already dealt with it on another
        // device — notifying would nag about a decision they made. Neither
        // is a ring the user accepted here.
        if reason == .remoteEnded, acceptedInAppRing?.callKitID != incomingCallID.callKitID {
            postMissedCallNotification(roomID: incomingCallID.roomID,
                                       displayName: incomingCallID.ringDisplayName,
                                       receiverID: incomingCallID.receiverID)
        }
        clearIncomingCallState()
        // G15 — when CallKit refused the ring, the in-app fallback screen is
        // ringing instead; every cancellation (remote hang-up, answered or
        // declined elsewhere) must take it down too, or it rings forever.
        actionsSubject.send(.stopInAppRinging(roomID: incomingCallID.roomID))
    }

    /// The lock-screen "Missed call from X" that CallKit will never post on
    /// its own: `.unanswered` writes to the Phone app's Recents and nothing
    /// else, which is why WhatsApp and Telegram post their own notification —
    /// and why until now our callee learnt about a missed call only by
    /// opening the room and finding the timeline tile.
    ///
    /// Tapping it routes to the room through the same userInfo keys the
    /// NSE's message notifications carry.
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): stamped with the account the ring was for, from its push, so its tap
    /// opens there (the root waits for an account still restoring). It no longer waits for a session to read the
    /// receiver from (critic A4's parking).
    private func postMissedCallNotification(roomID: String, displayName: String?, receiverID: String?) {
        guard let notificationCenter, let displayName else { return }
        guard let receiverID else {
            MXLog.error("A missed call in \(roomID) without its account; not posting a notification whose tap opens nothing")
            return
        }

        // Brief 0068 Slice 3: a ring that died while another Spiral call was
        // live is a different fact from one nobody was there for — the
        // notification says so, so the user knows why they never heard it.
        let wasInAnotherCall = ongoingCallID != nil && ongoingCallID?.roomID != roomID
        let content = UNMutableNotificationContent()
        content.title = displayName
        content.body = wasInAnotherCall
            ? UntranslatedL10n.notificationMissedCallWhileInCall
            : UntranslatedL10n.notificationMissedCall
        content.sound = .default
        content.threadIdentifier = roomID
        content.categoryIdentifier = NotificationConstants.Category.message
        content.userInfo = [NotificationConstants.UserInfoKey.roomIdentifier: roomID,
                            NotificationConstants.UserInfoKey.receiverIdentifier: receiverID]

        let request = UNNotificationRequest(identifier: "missed-call-\(UUID().uuidString)",
                                            content: content,
                                            trigger: nil)
        Task {
            do {
                try await notificationCenter.add(request)
            } catch {
                MXLog.error("Failed posting the missed-call notification: \(error)")
            }
        }
    }

    private func donateCallInteraction(roomID: String,
                                       roomDisplayName: String,
                                       isVoiceCall: Bool,
                                       receiverID: String?,
                                       person: CallKitPerson,
                                       direction: INInteractionDirection) async {
        await donateCallInteraction(roomID: roomID,
                                    callerID: roomID,
                                    callerDisplayName: roomDisplayName,
                                    callerAvatarData: nil,
                                    isVoiceCall: isVoiceCall,
                                    receiverID: receiverID,
                                    person: person,
                                    direction: direction)
    }

    // swiftlint:disable:next function_parameter_count
    private func donateCallInteraction(roomID: String,
                                       callerID: String,
                                       callerDisplayName: String,
                                       callerAvatarData: Data?,
                                       isVoiceCall: Bool,
                                       receiverID: String?,
                                       person callPerson: CallKitPerson,
                                       direction: INInteractionDirection) async {
        guard !ProcessInfo.isRunningTests else { return }

        // AGENT-PLATFORM (1.0.5): a contact's by their number.
        if await people.donate(callPerson, displayName: callerDisplayName, isVoiceCall: isVoiceCall, direction: direction) { return }
        let image = (callerAvatarData ?? Avatars.generatePlaceholderAvatarImageData(name: callerDisplayName,
                                                                                    id: callerID,
                                                                                    size: .init(width: 100, height: 100)))
            .map(INImage.init(imageData:))
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): the account too, as on the CallKit handle.
        let handle = INPersonHandle(value: recentsHandleValue(callerID, of: receiverID), type: .unknown)
        let person = INPerson(personHandle: handle,
                              nameComponents: nil,
                              displayName: callerDisplayName,
                              image: image,
                              contactIdentifier: nil,
                              customIdentifier: roomID)
        let intent = INStartCallIntent(callRecordFilter: nil,
                                       callRecordToCallBack: nil,
                                       audioRoute: .unknown,
                                       destinationType: .normal,
                                       contacts: [person],
                                       callCapability: isVoiceCall ? .audioCall : .videoCall)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = direction

        do {
            try await interaction.donate()
        } catch {
            MXLog.error("Failed donating call interaction: \(error)")
        }
    }

    /// A registration's ring leaves the ring slot; a ring for another room,
    /// up while a retired accepted ring is adopted, keeps ringing. An
    /// outgoing call (`nil`) ends the ring in the slot as the user's decline,
    /// unless the user accepted it.
    private func clearIncomingCallState(registering callID: CallID?) {
        guard callID == nil || incomingCallID?.callKitID == callID?.callKitID else { return }
        if callID == nil, let ring = incomingCallID {
            // A ring the user accepted rings on: its screen decides.
            guard ring.callKitID != acceptedInAppRing?.callKitID else { return }
            declineForOutgoingCall(ring)
        }
        clearIncomingCallState()
        // Follow-up N3: a ring adopted without an accept — its room's call
        // started another way — still shows in the app, haptic included.
        if let callID {
            actionsSubject.send(.stopInAppRinging(roomID: callID.roomID))
        }
    }

    /// Earlier follow-up 6b: the user calls out instead of answering, so the
    /// ring ends as their decline. Clearing it silently left a CallKit banner
    /// with nothing behind it (answering failed the UUID guard, ending it
    /// declined nothing) and an in-app ring ringing. Not a missed call.
    private func declineForOutgoingCall(_ ring: CallID) {
        MXLog.info("An outgoing call replaces the ring in \(ring.roomID); declining it")
        callProvider.reportCall(with: ring.callKitID, endedAt: nil, reason: .declinedElsewhere)
        actionsSubject.send(.stopInAppRinging(roomID: ring.roomID))
        decline(ring)
    }

    /// Cancels every subscription and task tied to a ringing incoming call and nils `incomingCallID`.
    /// Call this on every path that ends the incoming-call state (answered, declined, timed out,
    /// cancelled by remote, answered/declined elsewhere) so that follow-up calls to the same room
    /// start from a clean slate and the SDK decline-listener subscription doesn't leak.
    private func clearIncomingCallState() {
        if let incomingCallID, incomingCallID.callKitID != acceptedInAppRing?.callKitID {
            ringsCallKitRefused.remove(incomingCallID.callKitID)
        }
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): the ring is over, so the calls it made unholdable can be held
        // again; an answer has ended them already.
        for callKitID in callsNotHoldableForRing where isLive(callKitID) {
            reportHolding(true, for: callKitID)
        }
        callsNotHoldableForRing = []
        endUnansweredCallTask?.cancel()
        endUnansweredCallTask = nil
        declineListenerHandle?.cancel()
        declineListenerHandle = nil
        incomingCallRoomInfoCancellable = nil
        // AGENT-PLATFORM (1.0.4, ring spend): `incomingCallID = nil`, its event spent.
        emptyTheRingSlot()
    }
}

// MARK: - Accounts (1.0.4, multi-account iOS-3)

extension CallKitService {
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): the live sessions, `UserSessionManager.sessionsPublisher`, where
    /// upstream's `setClientProxy` took the shown account's client. An account that arrives (a cold launch's restore,
    /// a sign-in) gets the declines parked for it, and the ring up for it is watched in its room.
    /// `signedInUserIDs` is every account signed in, restoring or live (`UserSessionManager.userIDs`); `nil` takes
    /// the live sessions'.
    func observeSessions(_ sessionsPublisher: CurrentValuePublisher<[UserSessionProtocol], Never>,
                         signedInUserIDs: (() -> [String])? = nil) {
        self.sessionsPublisher = sessionsPublisher
        self.signedInUserIDs = signedInUserIDs
        people.observeSessions(sessionsPublisher, signedInUserIDs: signedInUserIDs) // AGENT-PLATFORM (1.0.5)
        sessionsCancellable = sessionsPublisher.sink { [weak self] sessions in
            self?.updateLiveSessions(sessions)
        }
    }

    var ongoingCallUserID: String? {
        notEnding(ongoingCallID)?.receiverID
    }

    var heldCallUserID: String? {
        notEnding(heldCallID)?.receiverID
    }

    var hasCallInProgress: Bool {
        isRingSeen || acceptedInAppRing != nil || notEnding(ongoingCallID) != nil || notEnding(heldCallID) != nil
    }

    /// The ring up is one the person can see: CallKit took it, or a flow shows its in-app ring now
    /// (`inAppRingShown(roomID:)` until `inAppRingHidden(roomID:)`). A ring CallKit refused whose in-app ring no flow
    /// shows (another account's under a Focus, any while a sign-in is up, or one whose flow stopped) is unseen, even once
    /// its account is shown, and lives on to its timeout or its caller's hang-up.
    private var isRingSeen: Bool {
        guard let ring = incomingCallID else { return false }
        return !ringsCallKitRefused.contains(ring.callKitID) || shownInAppRing == ring.callKitID
    }

    func inAppRingShown(roomID: String) {
        guard let ring = incomingCallID, ring.roomID == roomID else { return }
        shownInAppRing = ring.callKitID
    }

    func inAppRingHidden(roomID: String) {
        guard let ring = incomingCallID, ring.roomID == roomID, shownInAppRing == ring.callKitID else { return }
        shownInAppRing = nil
    }

    private func updateLiveSessions(_ sessions: [UserSessionProtocol]) {
        let userIDs = Set(sessions.map(\.clientProxy.userID))
        let arrived = userIDs.subtracting(liveUserIDs)
        liveUserIDs = userIDs
        for session in sessions where arrived.contains(session.clientProxy.userID) {
            flushPendingDeclines(for: session.clientProxy)
        }
        // A ring of a cold launch comes before its account's session is restored.
        if let receiverID = incomingCallID?.receiverID, arrived.contains(receiverID) {
            Task { await observeIncomingCall() }
        }
    }

    /// The live session's client of `userID`'s account.
    private func clientProxy(for userID: String?) -> ClientProxyProtocol? {
        guard let userID else { return nil }
        return sessionsPublisher?.value.first { $0.clientProxy.userID == userID }?.clientProxy
    }

    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): answering a ring of another account ends the live and held calls
    /// of the account shown, whose screens are told: holding one would leave a call without its flow once the app
    /// switches. A ring of the same account holds the live call, as before. The activation audio is the answer's.
    private func endCalls(ofAnotherAccountThan ring: CallID) {
        var ended = Set<UUID>()
        for call in [ongoingCallID, heldCallID].compactMap(\.self)
            where call.isOfAnotherAccount(than: ring.receiverID) && ended.insert(call.callKitID).inserted {
            MXLog.info("Answering another account's call in \(ring.roomID); ending the call in \(call.roomID) rather than holding it")
            actionsSubject.send(.endCall(roomID: call.roomID))
            if pendingOutgoingConnectionCallKitID == call.callKitID {
                pendingOutgoingConnectionCallKitID = nil
            }
            endInCallKitAndLeaveTheSlots(call)
        }
        if let accepted = acceptedInAppRing, let userID = accepted.receiverID, accepted.isOfAnotherAccount(than: ring.receiverID) {
            declineAcceptedInAppRing(ofAccount: userID)
        }
    }

    /// Ends `callID` in CallKit and takes it out of the slots; its screen's teardown finds it gone.
    private func endInCallKitAndLeaveTheSlots(_ callID: CallID) {
        endInCallKit(callID.callKitID)
        if ongoingCallID?.callKitID == callID.callKitID {
            ongoingCallID = nil
            ongoingCallDisplayName = nil
        }
        if heldCallID?.callKitID == callID.callKitID {
            setHeld(nil, name: nil)
        }
    }

    /// Only whether the call can be held; CallKit keeps what an update doesn't set.
    private func reportHolding(_ supportsHolding: Bool, for callKitID: UUID) {
        let update = CXCallUpdate()
        update.supportsHolding = supportsHolding
        callProvider.reportCall(with: callKitID, updated: update)
    }

    /// Whether iOS may offer to hold `callID`: not while a ring of another account is up, which answering would
    /// switch accounts for. A call reported in that time is made unholdable with the others.
    private func holdingOffered(for callID: CallID) -> Bool {
        if let ring = incomingCallID, ring.callKitID != callID.callKitID, ring.isOfAnotherAccount(than: callID.receiverID) {
            callsNotHoldableForRing.insert(callID.callKitID)
        }
        return !callsNotHoldableForRing.contains(callID.callKitID)
    }

    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): a call's CallKit handle, which a Recents redial hands back.
    private func recentsHandle(_ value: String, of userID: String?) -> CXHandle {
        CXHandle(type: .generic, value: recentsHandleValue(value, of: userID))
    }

    /// The handle names the call's account (`CallKitRecentsHandle`) only while more than one account is signed in,
    /// restoring or live, so with one account it is bare, as before 1.0.4.
    private func recentsHandleValue(_ value: String, of userID: String?) -> String {
        let signedIn = signedInUserIDs?() ?? sessionsPublisher?.value.map(\.clientProxy.userID) ?? []
        return CallKitRecentsHandle(value: value, userID: signedIn.count > 1 ? userID : nil).handle
    }

    /// Gives up the in-app ring `userID`'s account accepted whose screen hasn't registered, as its decline: that
    /// account's flow stops for a switch that keeps another account's call (`stop(keepingCallInRoomID:)`), or a ring of
    /// another account was answered. Its screen, should it come, finds its call gone.
    func declineAcceptedInAppRing(ofAccount userID: String) {
        guard let accepted = acceptedInAppRing, accepted.receiverID == userID else { return }
        MXLog.info("Giving up the in-app ring accepted in \(accepted.roomID), its account's flow is stopping")
        acceptedInAppRing = nil
        // AGENT-PLATFORM (1.0.5): declined while it still holds the slot, so its decline keeps the ring's own time.
        decline(accepted)
        forget(acceptedRing: accepted)
        actionsSubject.send(.stopInAppRinging(roomID: accepted.roomID))
        // The call parked for it at the tap, still in both slots until the ring's screen registers, comes back, as
        // when the accepted ring's call never starts (`tearDownCallSession`).
        if let parked = heldCallID, ongoingCallID?.callKitID == parked.callKitID {
            MXLog.info("Un-parking \(parked.roomID), the in-app ring it was parked for is given up")
            setHeld(nil, name: nil)
            callController.request(CXTransaction(action: CXSetHeldCallAction(call: parked.callKitID, onHold: false))) { error in
                if let error {
                    MXLog.error("Un-parking failed: \(error)")
                }
            }
            actionsSubject.send(.activeCallChanged(roomID: parked.roomID))
        }
    }
}

// MARK: - Ring records (1.0.4)

extension CallKitService {
    /// A ring for the room of a call answered from CallKit whose screen has
    /// not registered yet: in a sync race it is the caller hanging up and
    /// calling again before this device saw them leave. Offered once that
    /// call is no longer live here (`offerKeptRings`).
    private struct KeptRing {
        let push: IncomingCallPush
        /// The call it was kept for.
        let forCallKitID: UUID
        /// How much of its ring time is left, on the service's clock.
        let remaining: () -> Duration
    }

    /// More calls than stop at once, more rings than come in the time a push
    /// takes to be delivered again.
    private static let maxRingRecords = 8

    private func rememberRingIfOutOfTheSlots(_ callID: CallID?) {
        guard let callID, let ringID = callID.rtcNotificationID,
              ongoingCallID?.callKitID != callID.callKitID, heldCallID?.callKitID != callID.callKitID else { return }
        stoppedCallRings.removeAll { $0.callKitID == callID.callKitID }
        stoppedCallRings.append((callKitID: callID.callKitID, rtcNotificationID: ringID))
        stoppedCallRings = Array(stoppedCallRings.suffix(Self.maxRingRecords))
    }

    private func spend(_ ringID: String?) {
        guard let ringID else { return }
        spentRings.removeAll { $0 == ringID }
        spentRings.append(ringID)
        spentRings = Array(spentRings.suffix(Self.maxRingRecords))
    }

    /// The ring leaves its slot spent, whatever ended it: declined here, timed
    /// out, its caller gone, answered or declined elsewhere, replaced, given
    /// up. A redelivered push of its event rings nothing (agreed with Android
    /// 2026-12-09, ring-spend-vectors.json). One answered here is the call's
    /// now, and spent with it.
    private func emptyTheRingSlot() {
        spend(incomingCallID?.rtcNotificationID)
        incomingCallID = nil
        incomingRingWindow = nil // AGENT-PLATFORM (1.0.5): its decline took the window already, if it had one.
    }

    /// Whether `ring` still holds the slot once its room's watch is up. The
    /// room's state, read at once, can end it (still answered on another
    /// device); then it keeps no watch, and no decline listener is installed
    /// for it. A call already over ends it a moment later, once the ring's own
    /// state is read (`endRingIfItsCallIsOver`, 1.0.5).
    private func keepsWatching(_ ring: CallID) -> Bool {
        guard incomingCallID?.callKitID == ring.callKitID else {
            MXLog.info("Ring \(ring.callKitID) ended as its room's watch started; not watching it")
            incomingCallRoomInfoCancellable = nil
            return false
        }
        return true
    }

    /// A ring event already here: the ring up, the accepted one, a call in a
    /// slot, a call stopping, a kept ring or a spent one.
    private func knowsRing(_ ringID: String) -> Bool {
        [incomingCallID, acceptedInAppRing, ongoingCallID, heldCallID].contains { $0?.rtcNotificationID == ringID }
            || stoppedCallRings.contains { $0.rtcNotificationID == ringID }
            || keptRings.contains { $0.push.rtcNotificationID == ringID }
            || spentRings.contains(ringID)
    }

    /// The live call `callKitID` is, unless its screen is stopping.
    private func isLive(_ callKitID: UUID) -> Bool {
        [notEnding(ongoingCallID), notEnding(heldCallID)].contains { $0?.callKitID == callKitID }
    }

    /// Keeps `push` for the answered, unregistered call `callID` of its room,
    /// replacing an older kept ring of the room, which is a missed call.
    private func keep(_ push: IncomingCallPush, for callID: CallID) {
        if let old = keptRings.first(where: { $0.push.roomID == push.roomID }) {
            keptRings.removeAll { $0.push.rtcNotificationID == old.push.rtcNotificationID }
            spend(old.push.rtcNotificationID)
            postMissedCallNotification(roomID: old.push.roomID, displayName: old.push.ringDisplayName, receiverID: old.push.receiverID)
        }
        MXLog.info("A ring for \(push.roomID) while its answered call has no screen yet; keeping it for when that call is over")
        keptRings.append(KeptRing(push: push,
                                  forCallKitID: callID.callKitID,
                                  remaining: Self.countdown(Self.ringDuration(of: push), on: timeProvider.clock)))
    }

    /// A decline parked for a session: sent when the account it was for
    /// arrives within its ring's time, dropped otherwise.
    private struct PendingDecline {
        let ring: CallID
        let remaining: () -> Duration
    }

    /// Sends the decline for `ring` through this session, or through the next
    /// one when none is set yet (a cold VoIP launch whose session hasn't
    /// restored): the caller rings on until it is sent. A send that may pass
    /// is tried again while the ring rings, `remaining` (1.0.5, direct decline).
    private func decline(_ ring: CallID, within remaining: (() -> Duration)? = nil) {
        guard ring.rtcNotificationID != nil else {
            MXLog.info("No rtc notification event to decline.")
            return
        }
        // Only as the account the ring was for: another account in the room
        // would decline it as someone else. That account's session may come.
        guard let clientProxy = clientProxy(for: ring.receiverID) else {
            MXLog.info("No session of the ring's account; the decline for \(ring.roomID) waits for it")
            pendingDeclines.append(PendingDecline(ring: ring, remaining: remaining ?? ringWindow(of: ring)))
            return
        }
        let id = UUID()
        let remaining = remaining ?? ringWindow(of: ring)
        declinesInFlight[id] = Task { [weak self] in
            await self?.sendDeclineCallEvent(ring, through: clientProxy, within: remaining)
            self?.declinesInFlight[id] = nil
        }
    }

    /// The parked declines of `clientProxy`'s account, still within their
    /// ring's time, are sent; those whose ring is over are dropped.
    /// AGENT-PLATFORM (1.0.4, multi-account iOS-3): another account's wait for
    /// that account's session, which may still come.
    private func flushPendingDeclines(for clientProxy: ClientProxyProtocol) {
        let live = pendingDeclines.filter { parked in
            guard parked.remaining() > .zero else {
                MXLog.info("Dropping a parked decline for \(parked.ring.roomID): its ring is over")
                return false
            }
            return true
        }
        pendingDeclines = live.filter { $0.ring.receiverID != clientProxy.userID }
        for parked in live where parked.ring.receiverID == clientProxy.userID {
            decline(parked.ring, within: parked.remaining)
        }
    }

    func waitForDeclines(upTo timeout: Duration) async {
        let tasks = Array(declinesInFlight.values)
        guard !tasks.isEmpty else { return }
        let clock = timeProvider.clock
        // Whichever comes first: a decline's request ignores cancellation, so
        // nothing here may wait for it to give up (review, third round).
        let done = OneShot()
        let declines = Task {
            for task in tasks {
                await task.value
            }
            done.fire()
        }
        let deadline = Task {
            try? await clock.sleep(for: timeout)
            done.fire()
        }
        await done.wait()
        declines.cancel()
        deadline.cancel()
    }

    /// A screen registered the answered call `callID`: the room's call it
    /// joins is the one the caller rang again for, so the rings kept for it
    /// are over silently (review, review of 7aad65375: offered after the call
    /// they were part of, they rang or said «missed» once the person hung up).
    private func registerAnswer(_ callID: CallID) {
        answersAwaitingScreen.remove(callID.callKitID)
        for kept in keptRings where kept.forCallKitID == callID.callKitID {
            MXLog.info("The answered call in \(kept.push.roomID) got its screen; its kept ring is that call")
            spend(kept.push.rtcNotificationID)
        }
        keptRings.removeAll { $0.forCallKitID == callID.callKitID }
    }

    /// The kept rings whose answer was given up before its screen registered
    /// (S45b) are offered, the oldest first, as a new ring for their room
    /// would ring then: still fresh, its call not over and nothing
    /// ringing, it rings; its time over, its caller gone, or another ring
    /// up, it is a missed call. One whose room has a live call here by then
    /// is that call's, and is over silently. Run at the end of whatever can
    /// end a call, never in the middle of it.
    private func offerKeptRings() {
        let due = keptRings.filter { !isLive($0.forCallKitID) }
        guard !due.isEmpty else { return }
        keptRings.removeAll { !isLive($0.forCallKitID) }
        for kept in due {
            spend(kept.push.rtcNotificationID)
        }
        let signOuts = signOuts
        Task { [weak self] in
            for kept in due {
                // AGENT-PLATFORM (1.0.4, multi-account iOS-3): read in the ring's account.
                let isOver = await Self.isOver(kept.push, clientProxy: self?.clientProxy(for: kept.push.receiverID))
                // A sign-out during the lookup spent it.
                guard let self, self.signOuts == signOuts else { return }
                offer(kept, isOver: isOver)
            }
        }
    }

    /// Whether the call `push` rang for is over, by the rule the ring's watch goes by. Not when it can't be read (no session, a
    /// room not joined) or hasn't synced yet: then the watch decides once it rings.
    private static func isOver(_ push: IncomingCallPush, clientProxy: ClientProxyProtocol?) async -> Bool {
        guard let clientProxy, case let .joined(roomProxy) = await clientProxy.roomForIdentifier(push.roomID) else { return false }
        return await roomProxy.ringCallState(callerID: push.callerID, ringTimestamp: push.rtcNotifyTimestamp, ringEventID: push.rtcNotificationID) == .ended
    }

    private func offer(_ kept: KeptRing, isOver: Bool) {
        let push = kept.push
        if [notEnding(ongoingCallID), notEnding(heldCallID)].contains(where: { $0?.roomID == push.roomID }) {
            MXLog.info("The kept ring for \(push.roomID) is the room's live call's; it is over")
            return
        }
        let remaining = kept.remaining()
        guard remaining > .zero, !isOver, incomingCallID == nil else {
            MXLog.info("The kept ring for \(push.roomID) is over, its caller gone or another ring up; a missed call")
            postMissedCallNotification(roomID: push.roomID, displayName: push.ringDisplayName, receiverID: push.receiverID)
            return
        }
        MXLog.info("The answer the ring for \(push.roomID) was kept for was given up; ringing it")
        ring(push, for: min(remaining, Self.maxRingDuration)) { }
    }

    /// Signing out: the kept rings are over with everything else.
    private func spendKeptRings() {
        signOuts += 1
        for kept in keptRings {
            spend(kept.push.rtcNotificationID)
        }
        keptRings = []
    }

    private static let maxRingDuration = Duration.seconds(90)

    private static func ringDuration(of push: IncomingCallPush) -> Duration {
        min(.seconds(push.remainingRingSeconds), maxRingDuration)
    }

    /// How much is left of `duration` from now on `clock`.
    private static func countdown<C: Clock>(_ duration: Duration, on clock: C) -> () -> Duration where C.Duration == Duration {
        let end = clock.now.advanced(by: duration)
        return { clock.now.duration(to: end) }
    }

    /// `push` rings: in CallKit, or in the app when CallKit refuses it.
    /// A kept ring offered rings here too, with what is left of its time.
    private func ring(_ push: IncomingCallPush, for ringDuration: Duration, completion: @escaping () -> Void) {
        let roomID = push.roomID
        let rtcNotificationID = push.rtcNotificationID
        let callerID = push.callerID
        let callerAvatarData = push.callerAvatarData
        let isVoiceCall = push.isVoiceCall

        // AGENT-PLATFORM (Brief 0063, audit C5): a second ring while one is
        // still up used to OVERWRITE the single-slot bookkeeping — the old
        // ring's unanswered timer was reassigned without a cancel, its wake-up
        // guard then mismatched the new call, and the FIRST ring was never
        // reported ended: it rang until the user acted, and answering it
        // joined the SECOND room. Retire the old ring properly before
        // adopting the new one. (True call-waiting — both calls presented —
        // is deliberately out of scope until it can be exercised on a real
        // device; a clean "latest ring wins" is the honest single-slot
        // behaviour.)
        if missesRingOfAnotherRoom(push, completion: completion) { return } // AGENT-PLATFORM (1.0.5, rings A5)
        if let existing = incomingCallID {
            MXLog.warning("A new incoming ring for room \(roomID) replaces the active ring for room \(existing.roomID)")
            callProvider.reportCall(with: existing.callKitID, endedAt: nil, reason: .unanswered)
            actionsSubject.send(.stopInAppRinging(roomID: existing.roomID))
            // The user never acted on the retired ring — that is a missed
            // call by any honest reading, even though what killed it was
            // the next one arriving. An accepted one was answered.
            if acceptedInAppRing?.callKitID != existing.callKitID {
                postMissedCallNotification(roomID: existing.roomID, displayName: existing.ringDisplayName, receiverID: existing.receiverID)
            }
            // Over without becoming a call here, so spent by the clear: a
            // redelivered push of it is nothing, also of one the user
            // accepted, whose screen finds it gone (1.0.4).
            clearIncomingCallState()
        }

        // Recents routing, recorded only once this push is going to become a
        // real ring (audit follow-up). It used to run before every guard,
        // so a duplicate, an already-ongoing call or an expired push still
        // rebound `callerID -> roomID` permanently — and a later call-back
        // from Recents then opened whichever room the discarded push named.
        roomRouting.store(roomID: roomID, for: callerID, userID: push.receiverID)

        let callID = CallID(callKitID: UUID(),
                            roomID: roomID,
                            rtcNotificationID: rtcNotificationID,
                            isVoiceCall: isVoiceCall,
                            ringDisplayName: push.ringDisplayName,
                            receiverID: push.receiverID,
                            ringOrigin: RingOrigin(callerID: callerID, timestamp: push.rtcNotifyTimestamp),
                            person: person(of: push)) // AGENT-PLATFORM (1.0.5)
        incomingCallID = callID
        incomingRingWindow = (callID.callKitID, Self.countdown(ringDuration, on: timeProvider.clock)) // AGENT-PLATFORM (1.0.5)

        let update = CXCallUpdate()
        update.hasVideo = !isVoiceCall
        // "Group — Person" for a group ring, the person for a DM. This was
        // the caller's name unconditionally, so a group call introduced
        // itself as whoever happened to start it (regression against
        // upstream, which names the banner after the room).
        update.localizedCallerName = callID.person.caller?.name ?? push.ringDisplayName
        // https://stackoverflow.com/a/41230020/730924
        update.remoteHandle = callHandle(of: callID) // AGENT-PLATFORM (1.0.5): as the contact's, if they are one.
        // AGENT-PLATFORM (1.0.4, multi-account iOS-3): a ring of another account than the live call's can't hold that
        // call: answering it switches accounts, which a held call wouldn't survive (`endCalls(ofAnotherAccountThan:)`).
        // So iOS offers End & Accept and Decline, not Hold & Accept: neither the ring nor, while it rings, the live
        // calls say they can be held.
        let callsOfAnotherAccount = [notEnding(ongoingCallID), notEnding(heldCallID)].compactMap(\.self)
            .filter { $0.isOfAnotherAccount(than: push.receiverID) }
        if !callsOfAnotherAccount.isEmpty {
            update.supportsHolding = false
            for call in callsOfAnotherAccount where callsNotHoldableForRing.insert(call.callKitID).inserted {
                reportHolding(false, for: call.callKitID)
            }
        }

        // The push registry uses the main queue so the completion is main actor bound,
        // whereas CallKit invokes its completion on a background queue.
        let mainActorCompletion = { @MainActor @Sendable in completion() }
        callProvider.reportNewIncomingCall(with: callID.callKitID, update: update) { [weak self] error in
            if let error {
                MXLog.error("Failed reporting new incoming call with error: \(error)")
            }

            Task { @MainActor in
                if CallKitPeople.isCallerBlocked(error) { // AGENT-PLATFORM (1.0.5)
                    self?.silence(callID)
                    mainActorCompletion()
                    return
                }
                // AGENT-PLATFORM (1.0.5): CallKit also refuses a ring it was told had ended before it finished showing it, so
                // the refusal of a caller who gave up at once comes last: nobody would take an in-app ring down after it.
                if error != nil, self?.incomingCallID?.callKitID == callID.callKitID {
                    self?.ringsCallKitRefused.insert(callID.callKitID)
                    // AGENT-PLATFORM (Brief 0063, G15): CallKit refused the
                    // ring — the ONE branch that raises the in-app incoming
                    // screen, so it can never race a successful system ring
                    // for the same call.
                    self?.actionsSubject.send(.startInAppRinging(roomID: roomID,
                                                                 callerDisplayName: push.ringDisplayName,
                                                                 callerAvatarData: callerAvatarData,
                                                                 isVoiceCall: isVoiceCall,
                                                                 rtcNotificationID: rtcNotificationID,
                                                                 receiverID: push.receiverID))
                }
                self?.actionsSubject.send(.receivedIncomingCallRequest)

                mainActorCompletion()

                // AGENT-PLATFORM (1.0.5): after CallKit's word, as Siri isn't told of somebody blocked.
                // The same composed name the CallKit banner shows — a Recents row
                // saying "Tester" under a banner saying "welcome — Tester" reads
                // as two different calls (critic A5).
                await self?.donateCallInteraction(roomID: roomID,
                                                  callerID: callerID,
                                                  callerDisplayName: push.ringDisplayName,
                                                  callerAvatarData: callerAvatarData,
                                                  isVoiceCall: isVoiceCall,
                                                  receiverID: push.receiverID,
                                                  person: callID.person,
                                                  direction: .incoming)
            }
        }

        endUnansweredCallTask = Task { [weak self] in
            try? await self?.timeProvider.clock.sleep(for: ringDuration)

            guard let self, !Task.isCancelled else {
                return
            }

            if let incomingCallID, incomingCallID.callKitID == callID.callKitID {
                callProvider.reportCall(with: incomingCallID.callKitID, endedAt: nil, reason: .unanswered)
                // `.unanswered` only writes a Recents row — CallKit never
                // raises a lock-screen banner for third-party VoIP apps, so
                // without this the user learns about the missed call only by
                // opening the room.
                postMissedCallNotification(roomID: incomingCallID.roomID,
                                           displayName: incomingCallID.ringDisplayName,
                                           receiverID: incomingCallID.receiverID)
                clearIncomingCallState()
                // G15 — take the fallback ring down with the system one.
                actionsSubject.send(.stopInAppRinging(roomID: callID.roomID))
            }
        }
    }
}

/// Resumes its one waiter once, on the first `fire()`, also when that came
/// before the wait.
private final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var hasFired = false

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock {
                guard !hasFired else { return true }
                self.continuation = continuation
                return false
            }
            if resumeNow {
                continuation.resume()
            }
        }
    }

    func fire() {
        let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
            guard !hasFired else { return nil }
            hasFired = true
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }
}

// AGENT-PLATFORM (1.0.5, rings A5): out of the class body, which is at SwiftLint's length.
extension CallKitService {
    /// A ring from another chat doesn't replace the one showing: it is a missed call at once, spent, so a second push
    /// of it is nothing. One the user accepted in the app is no longer showing, and the next ring rings (R15).
    private func missesRingOfAnotherRoom(_ push: IncomingCallPush, completion: @escaping () -> Void) -> Bool {
        guard let existing = incomingCallID, existing.roomID != push.roomID,
              acceptedInAppRing?.callKitID != existing.callKitID else { return false }
        MXLog.info("A ring for another room while one rings; a missed call")
        spend(push.rtcNotificationID)
        reportImmediatelyEndedCall(reason: .unanswered,
                                   missed: push,
                                   callerInfo: callerInfo(of: push, else: push.roomID, name: push.roomDisplayName),
                                   completion: completion)
        return true
    }
}

// AGENT-PLATFORM (1.0.5): out of the class body, which is at SwiftLint's length.
extension CallKitService {
    /// Asks CallKit to end a call that is over here. Refused, the system would go on showing it, and the app has forgotten it by
    /// then: the provider is told that it ended, once for each refusal. Never of a call that is in a slot, so alive.
    private func endInCallKit(_ callKitID: UUID) {
        callController.request(CXTransaction(action: CXEndCallAction(call: callKitID))) { [weak self] error in
            guard let error else { return }
            MXLog.error("CallKit refused to end \(callKitID): \(error)")
            Task { @MainActor [weak self] in
                guard let self, !isLive(callKitID) else { return }
                callProvider.reportCall(with: callKitID, endedAt: nil, reason: .remoteEnded)
            }
        }
    }
}

// AGENT-PLATFORM (1.0.5, ring end): out of the class body, which is at SwiftLint's length.
extension CallKitService {
    /// Watches `ring`'s room for the end of its call: another device of the user's joining it, or Rust saying that it is over,
    /// asked at every update of the room. The room's own call flag and members end nothing: only Rust tells an assistant left
    /// behind from one that calls, and the user's own ID is in the call for a membership of this phone too.
    private func watchCall(of ring: CallID, in roomProxy: JoinedRoomProxyProtocol) -> AnyCancellable {
        let watch = RingWatch()
        let ownUserID = roomProxy.ownUserID
        return roomProxy.infoPublisher
            .map { $0.activeRoomCallParticipants.contains(ownUserID) }
            .sink { [weak self] isUserInTheCall in
                watch.updates += 1
                Task { [weak self, update = watch.updates] in
                    if isUserInTheCall, await self?.endRingIfAnotherDeviceAnswered(ring, watch: watch, in: roomProxy) == true { return }
                    await self?.endRingIfItsCallIsOver(ring, watch: watch, update: update, in: roomProxy)
                }
            }
    }

    /// Ends `ring` when another of the user's devices is in the room's call. This phone's own membership answers nothing: it
    /// lingers while its call there ends, and for hours after it was killed in one. Nor does a read that failed: the next
    /// update of the room asks again. Returns whether it ended it.
    private func endRingIfAnotherDeviceAnswered(_ ring: CallID, watch: RingWatch, in roomProxy: JoinedRoomProxyProtocol) async -> Bool {
        if watch.session == nil, case let .success(session) = roomProxy.matrixRTCSession() { watch.session = session }
        guard let ownDeviceID = clientProxy(for: ring.receiverID)?.deviceID,
              case let .success(memberships) = await watch.session?.memberships(),
              memberships.contains(where: { $0.userID == roomProxy.ownUserID && $0.deviceID != ownDeviceID }) else { return false }
        // The read suspends: the ring may have been answered here, or replaced.
        guard incomingCallID?.callKitID == ring.callKitID else { return false }
        MXLog.info("Call answered on another device")
        reportEndedCall(incomingCallID: ring, reason: .answeredElsewhere)
        return true
    }

    /// Ends `ring` as its caller's when its own state says the call it rang for is over, unless the read was overtaken:
    /// the room changed meanwhile, so a newer read has the answer, or the ring was answered, replaced or ended.
    private func endRingIfItsCallIsOver(_ ring: CallID, watch: RingWatch, update: Int, in roomProxy: JoinedRoomProxyProtocol) async {
        guard await ringCallState(of: ring, in: roomProxy) == .ended else { return }
        guard incomingCallID?.callKitID == ring.callKitID, watch.updates == update else { return }
        MXLog.info("The ring's caller left its call or the room after ringing")
        reportEndedCall(incomingCallID: ring, reason: .remoteEnded)
    }

    /// What `ring`'s call amounts to now, from its caller and its time, as Rust decides it; a ring without them is
    /// taken as not synced yet: it rings on.
    private func ringCallState(of ring: CallID, in roomProxy: JoinedRoomProxyProtocol) async -> RingCallState {
        guard let origin = ring.ringOrigin else { return .notSyncedYet }
        return await roomProxy.ringCallState(callerID: origin.callerID, ringTimestamp: origin.timestamp, ringEventID: ring.rtcNotificationID)
    }
}

// AGENT-PLATFORM (1.0.5, direct decline): out of the class body, which is at SwiftLint's length.
extension CallKitService {
    /// The first wait before a decline is tried again; each next one doubles, up to `declineRetryMaxBackoff`.
    private static let declineRetryFirstBackoff = Duration.seconds(1)
    private static let declineRetryMaxBackoff = Duration.seconds(8)

    /// A ring of `ring`'s room sent after it, by anyone in the room: that ring is the one that counts now (in a group
    /// room, another member's ring too). By the rings' own server times, so an older ring still in a slot (a call
    /// answered from it, stopping or held) or delivered late is no redial, and a redial that rang and ended within one
    /// backoff still is.
    private func hasNewerRing(than ring: CallID) -> Bool {
        guard let origin = ring.ringOrigin else { return false }
        return (newestRingTimes[ring.roomID] ?? 0) > origin.timestamp
    }

    /// Keeps the newest ring time of `push`'s room, for `hasNewerRing(than:)`; at most `maxRingRecords` rooms, the
    /// least recently rung dropped first.
    private func noteRingTime(of push: IncomingCallPush) {
        newestRingTimes[push.roomID] = max(newestRingTimes[push.roomID] ?? 0, push.rtcNotifyTimestamp)
        ringTimeRooms.removeAll { $0 == push.roomID }
        ringTimeRooms.append(push.roomID)
        for dropped in ringTimeRooms.dropLast(Self.maxRingRecords) {
            newestRingTimes.removeValue(forKey: dropped)
        }
        ringTimeRooms = Array(ringTimeRooms.suffix(Self.maxRingRecords))
    }

    /// The first key a ring's push lacks of those a ring needs, or `nil` when it carries them all. The NSE ships with
    /// the app, so a push without one is malformed, refused, never rung half-known.
    static func missingRingKey(in dictionary: [AnyHashable: Any]) -> CallKitNotificationKey? {
        let strings: [CallKitNotificationKey] = [.roomID, .rtcNotifyEventID, .receiverID]
        if let missing = strings.first(where: { dictionary[$0.rawValue] as? String == nil }) { return missing }
        if ringTimestamp(in: dictionary) == nil { return .rtcNotifyTimestamp }
        if dictionary[CallKitNotificationKey.remainingRingSeconds.rawValue] as? Int == nil { return .remainingRingSeconds }
        return nil
    }

    /// When the ring's notification was sent, by the server's clock, in ms.
    fileprivate static func ringTimestamp(in dictionary: [AnyHashable: Any]) -> UInt64? {
        (dictionary[CallKitNotificationKey.rtcNotifyTimestamp.rawValue] as? Int).flatMap(UInt64.init(exactly:))
    }

    /// How long `ring` still rings: the ring in the slot by its own time, any other at most `maxRingDuration` from now.
    private func ringWindow(of ring: CallID) -> () -> Duration {
        if let window = incomingRingWindow, window.callKitID == ring.callKitID {
            return window.remaining
        }
        return Self.countdown(Self.maxRingDuration, on: timeProvider.clock)
    }

    /// Sends `ring`'s decline through `clientProxy`. The proxy sends it directly, outside the room's send queue
    /// (`SpiralDirectSend`); a failure that may pass is tried again here while the ring rings.
    private func sendDeclineCallEvent(_ ring: CallID, through clientProxy: ClientProxyProtocol, within remaining: @escaping () -> Duration) async {
        guard let rtcNotificationID = ring.rtcNotificationID else { return }

        guard case let .joined(roomProxy) = await clientProxy.roomForIdentifier(ring.roomID) else {
            MXLog.warning("Failed to fetch a joined room for the incoming call.")
            return
        }

        var backoff = Self.declineRetryFirstBackoff
        var tries = 1
        while true {
            switch await roomProxy.declineCall(notificationID: rtcNotificationID) {
            case .success:
                return
            case .failure(.transient):
                MXLog.warning("The ring's decline didn't go out (try \(tries))")
            case .failure(let refusal):
                // Nothing to show for a decline: the caller's ring runs out on its own.
                MXLog.error("The ring's decline was refused, not trying again: \(refusal.logDescription)")
                return
            }
            try? await timeProvider.clock.sleep(for: backoff)
            guard await declineStillMatters(ring, in: roomProxy, within: remaining) else { return }
            backoff = min(backoff * 2, Self.declineRetryMaxBackoff)
            tries += 1
        }
    }

    /// Whether a decline that didn't go out is worth another try: the ring still rings, its account is still signed
    /// in, and its caller is still in the call.
    private func declineStillMatters(_ ring: CallID, in roomProxy: JoinedRoomProxyProtocol, within remaining: () -> Duration) async -> Bool {
        guard !Task.isCancelled, remaining() > .zero else {
            MXLog.info("The ring is over; its decline is not tried again")
            return false
        }
        guard clientProxy(for: ring.receiverID) != nil else {
            MXLog.info("The ring's account signed out; its decline is not tried again")
            return false
        }
        guard !hasNewerRing(than: ring) else {
            MXLog.info("The ring's caller rang again; the old ring's decline is not tried again")
            return false
        }
        guard await ringCallState(of: ring, in: roomProxy) != .ended else {
            MXLog.info("The ring's caller left the call; its decline is not tried again")
            return false
        }
        return true
    }
}

/// AGENT-PLATFORM (1.0.5, ring end): how many updates of its room one ring's watch has seen.
private final class RingWatch {
    var updates = 0
    /// Reads whose devices are in the room's call; it never joins.
    var session: MatrixRTCSessionProtocol?
}

/// AGENT-PLATFORM (1.0.5, ring end): who rang, and when their `m.rtc.notification` was sent by the server's clock,
/// in milliseconds.
private struct RingOrigin: Equatable {
    let callerID: String
    let timestamp: UInt64
}

// AGENT-PLATFORM (1.0.5): whom a call is with is `CallKitPeople`'s; here is what only the slots, private to this file, can say.
extension CallKitService {
    /// One answer for every push of a ring, and for a ring into a call that is here.
    private func person(of push: IncomingCallPush) -> CallKitPerson {
        let callHere = [ongoingCallID, heldCallID].compactMap(\.self).first { $0.roomID == push.roomID && !$0.isOfAnotherAccount(than: push.receiverID) }
        return people.person(ofRing: push.rtcNotificationID, by: push.isDM ? push.callerID : nil, callHere: callHere?.person, accountID: push.receiverID)
    }

    /// Anybody's call that rings is the caller's, and the room's once it is answered or placed.
    private func callHandle(of callID: CallID) -> CXHandle {
        let isRinging = incomingCallID?.callKitID == callID.callKitID
        return callID.person.handle ?? recentsHandle((isRinging ? callID.ringOrigin?.callerID : nil) ?? callID.roomID, of: callID.receiverID)
    }

    /// Whom a call that ends as it is reported was with: the same row of Recents as their other calls.
    private func callerInfo(of push: IncomingCallPush, else value: String, name: String?) -> (handle: CXHandle, name: String?) {
        let person = person(of: push)
        return (person.handle ?? recentsHandle(value, of: push.receiverID), person.caller?.name ?? name)
    }

    /// The person's match ended: their call, or ring, goes on as anybody's.
    private func reportNumberTakenBack(from person: CallKitPerson) {
        let calls = [(incomingCallID, incomingCallID?.ringDisplayName), (ongoingCallID, ongoingCallDisplayName), (heldCallID, heldCallDisplayName)]
        var reported = Set<UUID>()
        for case (let callID?, let name) in calls
            // A call is in two slots while it is parked. A ring CallKit refused isn't CallKit's.
            where callID.person == person && !ringsCallKitRefused.contains(callID.callKitID) && reported.insert(callID.callKitID).inserted {
            let update = CXCallUpdate()
            update.localizedCallerName = name
            update.remoteHandle = callHandle(of: callID)
            callProvider.reportCall(with: callID.callKitID, updated: update)
        }
    }

    /// The caller is blocked in the iPhone, which CallKit says of a call with a number: the ring is over with no word of it here, and
    /// they hear a call nobody answers, so it isn't declined.
    private func silence(_ ring: CallID) {
        MXLog.info("The ring's caller is blocked on this iPhone")
        guard incomingCallID?.callKitID == ring.callKitID else { return }
        clearIncomingCallState()
    }
}
