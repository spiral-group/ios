//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): a call's decline, a poll's vote and a poll's end, sent directly, with one bounded try again
// after a transient failure and none after a refusal.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct SpiralDirectSendTests {
    private nonisolated static let refusals: [SpiralDirectSendFailure] = [.verifiedUser(.changedIdentity(users: ["@bob:matrix.org"])),
                                                              .verifiedUser(.hasUnsignedDevice(devices: ["@bob:matrix.org": ["DEVICE"]])),
                                                              .crossVerificationRequired,
                                                              .failed]

    // MARK: - The log

    @Test("A failure is logged by its kind, never by the users or devices it names",
          arguments: refusals + [.transient, .superseded])
    func logNamesNoOne(failure: SpiralDirectSendFailure) {
        #expect(!failure.logDescription.isEmpty)
        #expect(!failure.logDescription.contains("@"), "no user id")
        #expect(!failure.logDescription.contains("DEVICE"), "no device id")
    }

    @Test("A verified user's refusal is logged by its kind and how many it names")
    func verifiedUserRefusalLogsACount() {
        let devices = TimelineItemSendFailure.VerifiedUser.hasUnsignedDevice(devices: ["@a:x.org": ["A"], "@b:x.org": ["B"]])
        #expect(devices.logDescription == "unsigned devices of 2 verified user(s)")
        #expect(TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@a:x.org"]).logDescription == "a new identity of 1 verified user(s)")
    }

    // MARK: - The try again

    @Test("A transient failure is tried once more after the delay, and its second answer counts")
    func transientRetriedOnce() async {
        var attempts = 0
        var waits: [Duration] = []

        let result = await SpiralDirectSendRetry.send(sleep: { waits.append($0) }) {
            attempts += 1
            return attempts == 1 ? .failure(.transient) : .success(())
        }

        #expect(failure(of: result) == nil)
        #expect(attempts == 2)
        #expect(waits == [SpiralDirectSendRetry.delay])
    }

    @Test("A send that stays transient is tried twice in all, then fails")
    func transientRetryIsBounded() async {
        var attempts = 0

        let result = await SpiralDirectSendRetry.send(sleep: { _ in }) {
            attempts += 1
            return .failure(.transient)
        }

        #expect(failure(of: result) == .transient)
        #expect(attempts == 2)
    }

    @Test("A refusal or a failure for good is not tried again", arguments: refusals)
    func refusalNotRetried(refusal: SpiralDirectSendFailure) async {
        var attempts = 0
        var waited = false

        let result = await SpiralDirectSendRetry.send(sleep: { _ in waited = true }) {
            attempts += 1
            return .failure(refusal)
        }

        #expect(failure(of: result) == refusal)
        #expect(attempts == 1)
        #expect(!waited)
    }

    @Test("A try again that went out says sent, though the send stopped being wanted meanwhile")
    func sentRetryIsSentEvenWhenReplaced() async {
        var attempts = 0
        var isWanted = true

        let result = await SpiralDirectSendRetry.send(sleep: { _ in }, isWanted: { isWanted }) {
            attempts += 1
            if attempts == 1 { return .failure(.transient) }
            isWanted = false // a newer vote while this one was on its way
            return .success(())
        }

        #expect(failure(of: result) == nil)
        #expect(attempts == 2)
    }

    @Test("A send no longer wanted by its try again is dropped, not sent again")
    func unwantedRetryDropped() async {
        var attempts = 0
        var isWanted = true

        let result = await SpiralDirectSendRetry.send(sleep: { _ in isWanted = false }, isWanted: { isWanted }) {
            attempts += 1
            return .failure(.transient)
        }

        #expect(failure(of: result) == .superseded)
        #expect(attempts == 1)
    }

    @Test("A wait that is cancelled ends with the transient answer, not a try again")
    func cancelledWaitEndsTheSend() async {
        var attempts = 0

        let result = await SpiralDirectSendRetry.send(sleep: { _ in throw CancellationError() }) {
            attempts += 1
            return .failure(.transient)
        }

        #expect(failure(of: result) == .transient)
        #expect(attempts == 1)
    }

    // MARK: - The SDK's answer

    @Test("The SDK's direct-send errors read as the app's")
    func sdkErrorMapping() {
        #expect(SpiralDirectSendFailure(sdkError: SpiralDirectSendError.InsecureDevices(userDeviceMap: ["@bob:matrix.org": ["DEVICE"]]))
            == .verifiedUser(.hasUnsignedDevice(devices: ["@bob:matrix.org": ["DEVICE"]])))
        #expect(SpiralDirectSendFailure(sdkError: SpiralDirectSendError.IdentityViolations(users: ["@bob:matrix.org"]))
            == .verifiedUser(.changedIdentity(users: ["@bob:matrix.org"])))
        #expect(SpiralDirectSendFailure(sdkError: SpiralDirectSendError.CrossVerificationRequired) == .crossVerificationRequired)
        #expect(SpiralDirectSendFailure(sdkError: SpiralDirectSendError.Transient(msg: "offline")) == .transient)
        #expect(SpiralDirectSendFailure(sdkError: SpiralDirectSendError.Failed(msg: "forbidden", details: nil)) == .failed)
        #expect(SpiralDirectSendFailure(sdkError: CancellationError()) == .failed)
    }
    
    // MARK: - A call's decline

    @Test("A decline that failed for now is sent once more")
    func declineRetriedOnTransient() async {
        let roomProxy = JoinedRoomProxyMock(.init())
        roomProxy.declineCallNotificationIDClosure = { _ in
            roomProxy.declineCallNotificationIDCallsCount == 1 ? .failure(.transient) : .success(())
        }

        await SpiralCallDecline.decline(notificationID: "$ring", in: roomProxy, sleep: { _ in })

        #expect(roomProxy.declineCallNotificationIDReceivedInvocations == ["$ring", "$ring"])
    }

    @Test("A refused decline gives up at once", arguments: refusals)
    func refusedDeclineGivesUp(refusal: SpiralDirectSendFailure) async {
        let roomProxy = JoinedRoomProxyMock(.init())
        roomProxy.declineCallNotificationIDReturnValue = .failure(refusal)

        await SpiralCallDecline.decline(notificationID: "$ring", in: roomProxy, sleep: { _ in })

        #expect(roomProxy.declineCallNotificationIDCallsCount == 1)
    }

    // MARK: - Private

    private func failure(of result: Result<Void, SpiralDirectSendFailure>) -> SpiralDirectSendFailure? {
        if case .failure(let failure) = result { failure } else { nil }
    }
}
