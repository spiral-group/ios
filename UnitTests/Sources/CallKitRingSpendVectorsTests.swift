//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, ring spend): a ring that ended while showing here is
// spent, whatever ended it, so a redelivered push of its event (an APNs retry,
// the NSE run again) rings nothing and tells of no missed call; a ring never
// shown here still rings, and so does a new ring event in the same room.
// Agreed with Android on 2026-12-09; the shared rows are
// docs DESIGNS/android/ring-spend-vectors.json, run here through
// `CallKitService`.
//
// How the rows' words read on iOS:
// - `ring <call> [ms]`: a VoIP push of the call's room and ring event, with
//   `ms` of its ring left (30000 when left out).
// - `ringEnded <id> declinedHere`: CallKit's end action on the ring
//   (`endCall(matching:)`), or the in-app ring's Decline
//   (`handleInAppRingDecision(accepted: false)`); both are run.
// - `timeout`: the ring's time running out on the service's clock.
// - `callerGone`: the room's call ending; `answeredElsewhere`: this account
//   joining it from another device; `declinedElsewhere`: this account's
//   decline of the ring event arriving.
// - `replaced` has no path of its own here: a ring is replaced by another
//   ring (R6's `ring other`) or by an outgoing call (R16's `register out`),
//   and both leave something live. R7, its bare end, is not run.
// - `givenUp`: the in-app ring accepted, and its screen gone before it
//   registered (`tearDownCallSession(forRoomID:)`).
// - `answer`: CallKit's answer. `answerGivenUp`: an answer that never got a
//   screen dropped (`RootFlowCoordinator.dropCall`, so
//   `declineCallSession(forRoomID:)`).
// - `register`: the call screen registering; a call with no ring event is an
//   outgoing call. `stopping`, `ended`: the screen stopping, and its
//   teardown.
// - The slots `accepted` and `active`: the room of the live call.
// - A call's `sessionId` is the account its push is for. Every account is a
//   live session with its own copy of the room, as on a phone signed in to
//   two accounts that are both in the room (R18).
//
// Effects are read from what the service does: `showRing` is a push that
// took the ring slot and was offered as a new call (its time is checked by
// its timer at the row's end when it is the ring left up), `clearRing` is the ring's room
// watch going, `sendDecline` the decline sent into the room, `missed` the
// missed-call notification.
//

import CallKit
import Clocks
import Combine
import CryptoKit
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
import PushKit
@testable import Spiral
import Testing

@Suite(.timeLimit(.minutes(2)))
@MainActor
struct CallKitRingSpendVectorsTests {
    /// R7's bare `replaced` end has no iOS path (see above).
    @Test
    func everyRowHoldsWithACallKitDecline() async throws {
        try await runRows(declinedHere: .callKit, skipping: ["R7"])
    }

    /// The in-app ring's decline is sent by the flow that shows it, not by
    /// this service, so R13 (which counts the decline) is CallKit's alone.
    @Test
    func everyRowHoldsWithAnInAppDecline() async throws {
        try await runRows(declinedHere: .inApp, skipping: ["R7", "R13"])
    }

    private func runRows(declinedHere: RingSpendHarness.Decline, skipping: Set<String> = []) async throws {
        let file = try Self.vectors.get()
        let rows = try (file["rows"] as? [[String: Any]]).orThrowRingSpend("the vectors have no rows")
        let calls = try (file["calls"] as? [String: [String: Any]]).orThrowRingSpend("the vectors have no calls")
        #expect(rows.count == 19)
        var failures: [String] = []
        for row in rows {
            let name = row["name"] as? String ?? "?"
            guard !skipping.contains(String(name.prefix { $0 != " " })) else { continue }
            let harness = RingSpendHarness(calls: calls, declinedHere: declinedHere)
            do {
                for event in row["given"] as? [String] ?? [] {
                    _ = try await harness.perform(event)
                }
                var effects: [String] = []
                for event in row["events"] as? [String] ?? [] {
                    effects += try await harness.perform(event)
                }
                let expected = row["effects"] as? [String] ?? []
                if effects != expected {
                    failures.append("\(name): effects \(effects) ≠ \(expected)")
                }
                let slots = row["slots"] as? [String: String] ?? [:]
                if let problem = try await harness.checkSlots(ringing: slots["ringing"], live: slots["accepted"] ?? slots["active"]) {
                    failures.append("\(name): \(problem)")
                }
            } catch {
                failures.append("\(name): \(error)")
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    nonisolated static let vectorsSHA256 = "4ced1013738e03e515d59f1a81dac91b8c4ea18c642bdd9bcdd4d550639d1f6f"

    private static let vectors: Result<[String: Any], Error> = Result {
        let url = try Bundle(for: RingSpendVectorsBundleToken.self).url(forResource: "ring-spend-vectors", withExtension: "json")
            .orThrowRingSpend("ring-spend-vectors.json is not in the test bundle")
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == vectorsSHA256 else { throw RingSpendFailure("the vectors are not the agreed ones: \(digest)") }
        return try (JSONSerialization.jsonObject(with: data) as? [String: Any]).orThrowRingSpend("the vectors are not an object")
    }
}

/// One row's service, its rooms and what it was seen to do.
@MainActor
private final class RingSpendHarness {
    enum Decline {
        case callKit
        case inApp
    }

    private struct Call {
        let id: String
        /// The account the call is for: each is a session of its own, in its
        /// own copy of the room (two accounts in one room, R18).
        let sessionID: String
        let roomID: String
        /// `nil` for an outgoing call.
        let ringEventID: String?
    }

    private struct Watch {
        let eventID: String
        let listener: CallDeclineListener
        let handle: TaskHandleSDKMock
    }

    private struct ShownRing {
        let id: String
        let callKitID: UUID
        /// `nil` when the room's state ended the ring as its watch started.
        let handle: TaskHandleSDKMock?
        let ms: Int
    }

    private let calls: [String: Call]
    private let declinedHere: Decline
    private let callProvider = CXProviderMock(.init())
    private let callController = RingSpendCallController()
    private let testClock = TestClock<Duration>()
    private let pushRegistry = PKPushRegistry(queue: nil)
    private let notificationCenter = UserNotificationCenterMock()
    private let recents = IsolatedRecents()
    private let sessions: CurrentValueSubject<[UserSessionProtocol], Never>
    private let service: CallKitService

    /// By account, then room.
    private var rooms: [String: [String: (proxy: JoinedRoomProxyMock, info: CurrentValueSubject<RoomInfoProxyProtocol, Never>)]] = [:]
    /// Every watch of a ring event's declines, in order.
    private var watches: [Watch] = []

    /// The CallKit call, the ring's watch and its time, of each call shown.
    private var shown: [ShownRing] = []
    private var cleared = Set<String>()
    private var declinesSeen = 0
    private var missedSeen = 0
    /// The pushes that took the ring slot: a duplicate or an expired push is
    /// reported to CallKit too, ended at once, and never offered.
    private var ringsOffered = 0
    private var actionsCancellable: AnyCancellable?

    init(calls: [String: [String: Any]], declinedHere: Decline) {
        self.calls = calls.mapValues { Call(id: $0["id"] as? String ?? "?",
                                            sessionID: $0["sessionId"] as? String ?? "?",
                                            roomID: $0["roomId"] as? String ?? "?",
                                            ringEventID: $0["ringEventId"] as? String) }
        self.declinedHere = declinedHere
        let accounts = Set(self.calls.values.map(\.sessionID)).sorted()
        let clients = accounts.map { ClientProxyMock(.init(userID: $0, deviceID: "THIS")) }
        sessions = .init(clients.map { UserSessionMock(.init(clientProxy: $0)) })
        service = CallKitService(callProvider: callProvider,
                                 callController: callController,
                                 timeProvider: TimeProvider(clock: testClock),
                                 notificationCenter: notificationCenter,
                                 roomRouting: recents.routing)

        for (account, roomID) in Set(self.calls.values.map { [$0.sessionID, $0.roomID] }).map({ ($0[0], $0[1]) }) {
            let proxy = JoinedRoomProxyMock(.init(id: roomID, hasOngoingCall: true, ownUserID: account))
            let info = CurrentValueSubject<RoomInfoProxyProtocol, Never>(proxy.infoPublisher.value)
            proxy.infoPublisher = info.asCurrentValuePublisher()
            proxy.declineCallNotificationIDReturnValue = .success(())
            proxy.subscribeToCallDeclineEventsRtcNotificationEventIDListenerClosure = { [weak self] eventID, listener in
                let handle = TaskHandleSDKMock()
                MainActor.assumeIsolated { self?.watches.append(Watch(eventID: eventID, listener: listener, handle: handle)) }
                return .success(handle)
            }
            rooms[account, default: [:]][roomID] = (proxy, info)
        }
        for client in clients {
            let accountRooms = rooms[client.userID] ?? [:]
            client.roomForIdentifierClosure = { roomID in accountRooms[roomID].map { .joined($0.proxy) } }
        }
        service.observeSessions(sessions.asCurrentValuePublisher())
        actionsCancellable = service.actions.sink { [weak self] action in
            guard case .receivedIncomingCallRequest = action else { return }
            MainActor.assumeIsolated { self?.ringsOffered += 1 }
        }
    }

    /// Runs one event word and returns what it did, as effect words.
    func perform(_ event: String) async throws -> [String] {
        let words = event.split(separator: " ").map(String.init)
        guard let verb = words.first, words.count >= 2 else { throw RingSpendFailure("unreadable event \(event)") }
        var effects: [String] = []
        var subject = words[1]
        switch verb {
        case "ring":
            let call = try calls[words[1]].orThrowRingSpend("no call \(words[1])")
            subject = call.id
            var ms = 30000
            if words.count > 2 {
                ms = try Int(words[2]).orThrowRingSpend("unreadable time in \(event)")
            }
            if let shownRing = try await ring(call, ms: ms) {
                effects.append("showRing \(call.id) \(shownRing)")
            }
        case "ringEnded":
            guard words.count == 3 else { throw RingSpendFailure("unreadable event \(event)") }
            try await endRing(id: words[1], why: words[2])
        case "answer":
            let callKitID = try ringCallKitID(of: words[1])
            service.provider(CXProvider(configuration: CXProviderConfiguration()), perform: CXAnswerCallAction(call: callKitID))
        case "answerGivenUp":
            let call = try findCall(id: words[1])
            service.declineCallSession(forRoomID: call.roomID)
        case "register":
            let call = try findCall(id: words[1])
            // A call with no ring event is an outgoing one: no CallKit call yet.
            var callKitID: UUID?
            if call.ringEventID != nil {
                callKitID = try ringCallKitID(of: call.id)
            }
            _ = await service.setupCallSession(roomID: call.roomID, roomDisplayName: call.roomID, isVoiceCall: true,
                                               callKitID: callKitID, userID: call.sessionID)
        case "stopping":
            let callKitID = try ringCallKitID(of: words[1])
            service.markCallEnding(callKitID: callKitID)
        case "ended":
            let call = try findCall(id: words[1])
            let callKitID = try ringCallKitID(of: call.id)
            service.tearDownCallSession(forRoomID: call.roomID, callKitID: callKitID)
        default:
            throw RingSpendFailure("unknown event \(event)")
        }
        await settle()
        return effects + observedEffects(subject: subject)
    }

    /// Whether the ring left up is the one the row names, by its timer: it
    /// times out exactly at the end of its time. With none named, no ring
    /// times out at all. The live call is in `live`'s room, or none is.
    func checkSlots(ringing key: String?, live liveKey: String?) async throws -> String? {
        let liveRoomID = try liveKey.map { try calls[$0].orThrowRingSpend("no call \($0)").roomID }
        if service.ongoingCallRoomIDPublisher.value != liveRoomID {
            return "the live call is in \(service.ongoingCallRoomIDPublisher.value ?? "no room"), not \(liveRoomID ?? "no room")"
        }
        let unansweredBefore = unanswered().count
        let missedBefore = notificationCenter.addCallsCount
        guard let key else {
            await testClock.advance(by: .seconds(100))
            await settle()
            if unanswered().count != unansweredBefore || notificationCenter.addCallsCount != missedBefore {
                return "a ring is still up"
            }
            return nil
        }
        let id = try calls[key].orThrowRingSpend("no call \(key)").id
        guard let ring = shown.last(where: { $0.id == id }) else { return "\(id) never rang" }
        try await waitForScheduledSleep()
        await testClock.advance(by: .milliseconds(ring.ms - 1000))
        await settle()
        if unanswered().contains(ring.callKitID) { return "\(id) timed out early" }
        await testClock.advance(by: .seconds(2))
        await settle()
        return unanswered().contains(ring.callKitID) ? nil : "\(id) is not the ring up"
    }

    // MARK: - Events

    /// The push of `call`'s ring; its time when it rang, `nil` when it didn't.
    /// A ring its room's watch ends at once still rang.
    private func ring(_ call: Call, ms: Int) async throws -> Int? {
        let push = PKPushPayloadMock().updatingExpiration(Date(), lifetime: TimeInterval(ms / 1000)).updateIsVoice(true)
        push.dict[CallKitNotificationKey.roomID.rawValue] = call.roomID
        let ringEventID = try call.ringEventID.orThrowRingSpend("\(call.id) has no ring event")
        push.dict[CallKitNotificationKey.rtcNotifyEventID.rawValue] = ringEventID
        push.dict[CallKitNotificationKey.receiverID.rawValue] = call.sessionID
        let watchesBefore = watches.count
        let offeredBefore = ringsOffered
        await waitForConfirmation { confirmation in
            service.pushRegistry(pushRegistry, didReceiveIncomingPushWith: push, for: .voIP) { confirmation() }
        }
        let callKitID = try #require(callProvider.reportNewIncomingCallWithUpdateCompletionReceivedInvocations.last).uuid
        guard ringsOffered > offeredBefore else { return nil }
        // Its room is watched once the room is looked up, unless the room's
        // state ends it then.
        for _ in 0..<200 {
            if watches.dropFirst(watchesBefore).contains(where: { $0.eventID == call.ringEventID }) || hasEnded(callKitID) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let watch = watches.dropFirst(watchesBefore).last { $0.eventID == call.ringEventID }
        if watch == nil, !hasEnded(callKitID) { throw RingSpendFailure("\(call.id)'s room is not watched") }
        shown.append(ShownRing(id: call.id, callKitID: callKitID, handle: watch?.handle, ms: ms))
        return ms
    }

    private func endRing(id: String, why: String) async throws {
        let call = try findCall(id: id)
        let callKitID = try ringCallKitID(of: id)
        guard let room = rooms[call.sessionID]?[call.roomID] else { throw RingSpendFailure("no room \(call.roomID)") }
        switch why {
        case "declinedHere":
            switch declinedHere {
            case .callKit: service.endCall(matching: callKitID)
            case .inApp: service.handleInAppRingDecision(roomID: call.roomID, accepted: false)
            }
        case "timeout":
            try await waitForScheduledSleep()
            await testClock.advance(by: .seconds(91))
        case "callerGone":
            room.proxy.ringCallStateCallerIDRingTimestampRingEventIDReturnValue = .ended
            room.info.send(RoomInfoProxyMock(.init(id: call.roomID, hasOngoingCall: false, ownUserID: call.sessionID)))
        case "answeredElsewhere":
            let rtcSession = MatrixRTCSessionMock()
            rtcSession.membershipsReturnValue = .success([.init(userID: call.sessionID, deviceID: "OTHER", identity: "\(call.sessionID):OTHER")])
            room.proxy.matrixRTCSessionReturnValue = .success(rtcSession)
            room.info.send(RoomInfoProxyMock(.init(id: call.roomID, hasOngoingCall: true,
                                                   activeRoomCallParticipants: [call.sessionID, "@caller"], ownUserID: call.sessionID)))
        case "declinedElsewhere":
            let watch = try watches.last { $0.eventID == call.ringEventID }.orThrowRingSpend("\(id)'s declines are not watched")
            watch.listener.call(declinerUserId: call.sessionID)
        case "givenUp":
            service.handleInAppRingDecision(roomID: call.roomID, accepted: true)
            service.tearDownCallSession(forRoomID: call.roomID)
        default:
            throw RingSpendFailure("unknown end \(why)")
        }
    }

    // MARK: - Effects

    /// What the service did since the last event: rings whose watch went,
    /// declines sent and missed calls told of, the last two for the event's
    /// call.
    private func observedEffects(subject: String) -> [String] {
        var effects: [String] = []
        for ring in shown where !cleared.contains(ring.id) && (ring.handle?.cancelCalled ?? hasEnded(ring.callKitID)) {
            cleared.insert(ring.id)
            effects.append("clearRing \(ring.id)")
        }
        let declines = rooms.values.flatMap(\.values).reduce(0) { $0 + $1.proxy.declineCallNotificationIDCallsCount }
        effects += Array(repeating: "sendDecline \(subject)", count: declines - declinesSeen)
        declinesSeen = declines
        let missed = notificationCenter.addCallsCount
        effects += Array(repeating: "missed \(subject)", count: missed - missedSeen)
        missedSeen = missed
        return effects
    }

    private func hasEnded(_ callKitID: UUID) -> Bool {
        callProvider.reportCallWithEndedAtReasonReceivedInvocations.contains { $0.uuid == callKitID }
    }

    private func unanswered() -> [UUID] {
        callProvider.reportCallWithEndedAtReasonReceivedInvocations.filter { $0.reason == .unanswered }.map(\.uuid)
    }

    // MARK: - Helpers

    private func findCall(id: String) throws -> Call {
        try calls.values.first { $0.id == id }.orThrowRingSpend("no call \(id)")
    }

    private func ringCallKitID(of id: String) throws -> UUID {
        try shown.last { $0.id == id }.orThrowRingSpend("\(id) never rang").callKitID
    }

    /// Lets the service's tasks run: room lookups, declines, notifications.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(40))
        for _ in 0..<20 {
            await Task.yield()
        }
    }

    /// Waits until the ring's timer sleeps on the test clock, so advancing it wakes the timer.
    private func waitForScheduledSleep() async throws {
        for _ in 0..<2000 {
            if await (try? testClock.checkSuspension()) == nil { return }
            await Task.yield()
        }
        throw RingSpendFailure("no ring timer is running")
    }
}

/// CallKit accepting every transaction.
private final class RingSpendCallController: CXCallControllerProtocol {
    func request(_ transaction: CXTransaction) async throws { }

    func request(_ transaction: CXTransaction, completion: @escaping @Sendable (Error?) -> Void) {
        completion(nil)
    }
}

private final class RingSpendVectorsBundleToken { }

private struct RingSpendFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

private extension Optional {
    func orThrowRingSpend(_ message: String) throws -> Wrapped {
        guard let self else { throw RingSpendFailure(message) }
        return self
    }
}
