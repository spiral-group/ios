//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
@testable import Spiral
import Testing

private enum SpiralResolveTestError: Error { // AGENT-PLATFORM (1.0.4)
    case failed
}

@MainActor
struct ResolveVerifiedUserSendFailureScreenViewModelTests {
    private let roomProxy = JoinedRoomProxyMock(.init())
    
    @Test
    func unsignedDevice() async throws {
        // Given a failure where a single user has an unverified device
        let userID = "@alice:matrix.org"
        let viewModel = makeViewModel(with: .hasUnsignedDevice(devices: [userID: ["DEVICE1"]]))
        
        try await verifyResolving(viewModel: viewModel, userIDs: [userID])
    }
    
    @Test
    func multipleUnsignedDevices() async throws {
        // Given a failure where a multiple users have unverified devices.
        let userIDs = ["@alice:matrix.org", "@bob:matrix.org", "@charlie:matrix.org"]
        let devices = Dictionary(uniqueKeysWithValues: userIDs.map { ($0, ["DEVICE1, DEVICE2"]) })
        let viewModel = makeViewModel(with: .hasUnsignedDevice(devices: devices))
        
        try await verifyResolving(viewModel: viewModel, userIDs: userIDs, assertStrings: false)
    }
    
    @Test
    func changedIdentity() async throws {
        // Given a failure where a single user's identity has changed.
        let userID = "@alice:matrix.org"
        let viewModel = makeViewModel(with: .changedIdentity(users: [userID]))
        
        try await verifyResolving(viewModel: viewModel, userIDs: [userID])
    }
    
    @Test
    func multipleChangedIdentities() async throws {
        // Given a failure where a multiple users have unverified devices.
        let userIDs = ["@alice:matrix.org", "@bob:matrix.org", "@charlie:matrix.org"]
        let viewModel = makeViewModel(with: .changedIdentity(users: userIDs))
        
        try await verifyResolving(viewModel: viewModel, userIDs: userIDs)
    }
    
    // AGENT-PLATFORM (1.0.4): a second tap while an answer is being carried out is ignored. Each tap used to start
    // its own resolve, which could agree for the next user before the sheet showed them.
    @Test
    func aTapWhileAnAnswerIsCarriedOutIsIgnored() async throws {
        let userIDs = ["@alice:matrix.org", "@bob:matrix.org"]
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: userIDs)
        var answered: [TimelineItemSendFailure.VerifiedUser] = []
        var resends = 0
        var letGo = false
        let resolver = VerifiedUserSendFailureResolver(roomProxy: roomProxy,
                                                       resolve: { current, _, _ in
                                                           answered.append(current)
                                                           while !letGo {
                                                               try? await Task.sleep(for: .milliseconds(1))
                                                           }
                                                           return .success(())
                                                       },
                                                       resend: {
                                                           resends += 1
                                                           return .success(())
                                                       })
        let viewModel = ResolveVerifiedUserSendFailureScreenViewModel(failure: failure, resolver: resolver,
                                                                      userIndicatorController: UserIndicatorControllerMock())
        let context = viewModel.context

        context.send(viewAction: .resolveAndResend)
        for _ in 0..<500 where answered.isEmpty {
            await Task.yield()
        }
        context.send(viewAction: .resolveAndResend)
        context.send(viewAction: .resend)
        for _ in 0..<50 {
            await Task.yield()
        }
        #expect(answered == [.changedIdentity(users: ["@alice:matrix.org"])], "a second tap answered for someone not shown")
        #expect(resends == 0, "«Retry» went while an answer was being carried out")

        letGo = true
        for _ in 0..<500 where context.viewState.currentFailure != .changedIdentity(users: ["@bob:matrix.org"]) {
            await Task.yield()
        }
        #expect(context.viewState.currentFailure == .changedIdentity(users: ["@bob:matrix.org"]))

        // The next user is answered as before, once the first answer is done.
        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .dismiss }
        context.send(viewAction: .resolveAndResend)
        try await deferred.fulfill()
        #expect(answered == [.changedIdentity(users: ["@alice:matrix.org"]), .changedIdentity(users: ["@bob:matrix.org"])])
    }
    
    // AGENT-PLATFORM (1.0.4): the sheet was told to go («Cancel») while an answer was carried out. Closing is final:
    // the answer's late result dismisses nothing more and shows no error, so it can't take down the sheet that
    // replaced this one, and a tap after it does nothing.
    @Test(arguments: [true, false])
    func anAnswerReturningAfterTheSheetClosedChangesNothing(succeeded: Bool) async throws {
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@alice:matrix.org"])
        var resolving = false
        var letGo = false
        var resolves = 0
        let resolver = VerifiedUserSendFailureResolver(roomProxy: roomProxy,
                                                       resolve: { _, _, _ in
                                                           resolves += 1
                                                           resolving = true
                                                           while !letGo {
                                                               try? await Task.sleep(for: .milliseconds(1))
                                                           }
                                                           return succeeded ? .success(()) : .failure(SpiralResolveTestError.failed)
                                                       },
                                                       resend: { .success(()) })
        let indicators = UserIndicatorControllerMock()
        let viewModel = ResolveVerifiedUserSendFailureScreenViewModel(failure: failure, resolver: resolver,
                                                                      userIndicatorController: indicators)
        var dismissals = 0
        let subscription = viewModel.actionsPublisher.sink { if $0 == .dismiss { dismissals += 1 } }
        defer { subscription.cancel() }

        viewModel.context.send(viewAction: .resolveAndResend)
        for _ in 0..<500 where !resolving {
            await Task.yield()
        }
        try #require(resolving)

        viewModel.context.send(viewAction: .cancel)
        #expect(dismissals == 1, "«Cancel» didn't take the sheet down")

        letGo = true
        for _ in 0..<100 {
            await Task.yield()
        }
        #expect(dismissals == 1, "the late result asked for the sheet to go again")
        #expect(!indicators.submitIndicatorDelayCalled, "the late result showed an error on a closed sheet")

        viewModel.context.send(viewAction: .resolveAndResend)
        viewModel.context.send(viewAction: .cancel)
        for _ in 0..<50 {
            await Task.yield()
        }
        #expect(resolves == 1, "a tap after the sheet closed was carried out")
        #expect(dismissals == 1)
    }
    
    // AGENT-PLATFORM (1.0.4, SDK spiral.28): «Review» on the banner for a post's refused move sets aside exactly whom
    // the refusal names, as a draft's resolve does, and sends nothing: the refused move was let go.
    @Test
    func aPostsPausedMovesAreResolvedForWhomTheyNameWithNothingSent() async throws {
        let room = JoinedRoomProxyMock(.init())
        room.withdrawVerificationUserIDsReturnValue = .success(())
        room.ignoreDeviceTrustDevicesReturnValue = .success(())
        var finished = 0
        let resolver = VerifiedUserSendFailureResolver.spiralMovesPaused(roomProxy: room) { finished += 1 }
        
        let identity = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@alice:matrix.org"])
        _ = try await resolver.resolve(identity, identity, true).get()
        let devices = TimelineItemSendFailure.VerifiedUser.hasUnsignedDevice(devices: ["@bob:matrix.org": ["DEVICE"]])
        _ = try await resolver.resolve(devices, devices, true).get()
        _ = try await resolver.resend().get()
        resolver.finished()
        
        #expect(room.withdrawVerificationUserIDsReceivedUserIDs == ["@alice:matrix.org"])
        #expect(room.ignoreDeviceTrustDevicesReceivedDevices == ["@bob:matrix.org": ["DEVICE"]])
        #expect(!room.sendSpiralPostActionContentTransactionIDStartMayHaveSentCalled, "a move was sent")
        #expect(!room.withdrawVerificationAndResendUserIDsSendHandleCalled && !room.ignoreDeviceTrustAndResendDevicesSendHandleCalled)
        #expect(finished == 1)
    }
    
    // AGENT-PLATFORM (1.0.4, SDK spiral.28): the sheet opened for a post's paused moves has nothing to send again, so
    // its second button says «Done», not «Retry»; a draft's and a queued message's keep «Retry».
    @Test
    func aPostsPausedMovesSheetSaysDoneWhereADraftsSaysRetry() {
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@alice:matrix.org"])
        let paused = ResolveVerifiedUserSendFailureScreenViewModel(failure: failure,
                                                                   resolver: .spiralMovesPaused(roomProxy: roomProxy) { },
                                                                   userIndicatorController: UserIndicatorControllerMock())
        
        #expect(paused.context.viewState.resendButtonTitle == L10n.actionDone)
        #expect(makeViewModel(with: failure).context.viewState.resendButtonTitle == L10n.actionRetry)
    }
    
    // AGENT-PLATFORM (1.0.5): a Discard that fails keeps the sheet, so the person can try again or answer otherwise,
    // and says so.
    @Test
    func aDiscardThatFailsKeepsTheSheetAndSaysSo() async throws {
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@alice:matrix.org"])
        let resolver = VerifiedUserSendFailureResolver(roomProxy: roomProxy,
                                                       resolve: { _, _, _ in .success(()) },
                                                       resend: { .success(()) },
                                                       discard: .init(title: L10n.actionDiscard) { .failure(SpiralResolveTestError.failed) })
        let indicators = UserIndicatorControllerMock()
        let viewModel = ResolveVerifiedUserSendFailureScreenViewModel(failure: failure, resolver: resolver, userIndicatorController: indicators)

        let stays = deferFailure(viewModel.actionsPublisher, timeout: .milliseconds(300)) { $0 == .dismiss }
        viewModel.context.send(viewAction: .discard)
        try await stays.fulfill()

        #expect(indicators.submitIndicatorDelayReceivedArguments?.indicator.title == L10n.errorUnknown)
    }

    // AGENT-PLATFORM (1.0.5): a second tap on Discard, or a Discard during a Retry, waits for nothing and does
    // nothing: one answer at a time, as for the other buttons.
    @Test(arguments: [ResolveVerifiedUserSendFailureScreenViewAction.discard, .resend])
    func aDiscardWhileAnotherAnswerIsCarriedOutIsIgnored(first: ResolveVerifiedUserSendFailureScreenViewAction) async throws {
        let failure = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@alice:matrix.org"])
        var discards = 0
        var resends = 0
        var started = false
        var letGo = false
        let wait = {
            started = true
            while !letGo {
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        let resolver = VerifiedUserSendFailureResolver(roomProxy: roomProxy,
                                                       resolve: { _, _, _ in .success(()) },
                                                       resend: {
                                                           resends += 1
                                                           await wait()
                                                           return .success(())
                                                       },
                                                       discard: .init(title: L10n.actionDiscard) {
                                                           discards += 1
                                                           await wait()
                                                           return .success(())
                                                       })
        let viewModel = ResolveVerifiedUserSendFailureScreenViewModel(failure: failure, resolver: resolver,
                                                                      userIndicatorController: UserIndicatorControllerMock())

        viewModel.context.send(viewAction: first)
        for _ in 0..<500 where !started {
            await Task.yield()
        }
        try #require(started)
        viewModel.context.send(viewAction: .discard)
        viewModel.context.send(viewAction: .discard)

        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .dismiss }
        letGo = true
        try await deferred.fulfill()
        for _ in 0..<50 {
            await Task.yield()
        }
        #expect(discards == (first == .discard ? 1 : 0), "a Discard ran while another answer was carried out")
        #expect(resends == (first == .resend ? 1 : 0))
    }

    // MARK: Helpers

    private func makeViewModel(with failure: TimelineItemSendFailure.VerifiedUser) -> ResolveVerifiedUserSendFailureScreenViewModel {
        ResolveVerifiedUserSendFailureScreenViewModel(failure: failure,
                                                      resolver: .sendQueue(sendHandle: .mock, roomProxy: roomProxy), // AGENT-PLATFORM: § 5.87
                                                      userIndicatorController: UserIndicatorControllerMock())
    }
    
    private func verifyResolving(viewModel: ResolveVerifiedUserSendFailureScreenViewModel, userIDs: [String], assertStrings: Bool = true) async throws {
        var remainingUserIDs = userIDs
        let context = viewModel.context
        
        while remainingUserIDs.count > 1 {
            // Verify that the strings are being updated.
            if assertStrings {
                try verifyDisplayName(context: context, from: remainingUserIDs)
            }
            
            // When resolving the first failure.
            let deferredFailure = deferFailure(viewModel.actionsPublisher, timeout: .milliseconds(300)) { $0 == .dismiss }
            context.send(viewAction: .resolveAndResend)
            
            // Then the sheet should remain open for the next failure.
            try await deferredFailure.fulfill()
            
            remainingUserIDs.removeFirst()
        }
        
        // Verify the final string.
        if assertStrings {
            try verifyDisplayName(context: context, from: remainingUserIDs)
        }
        
        // When resolving the final failure.
        let deferred = deferFulfillment(viewModel.actionsPublisher) { $0 == .dismiss }
        context.send(viewAction: .resolveAndResend)
        
        // Then the sheet should be dismissed.
        try await deferred.fulfill()
    }
    
    private func verifyDisplayName(context: ResolveVerifiedUserSendFailureScreenViewModel.Context, from remainingUserIDs: [String]) throws {
        let userID = try #require(remainingUserIDs.first, "There should be a user ID to check.")
        let displayName = try #require(roomProxy.membersPublisher.value.first { $0.userID == userID }?.displayName,
                                       "There should be a matching mock user")
        
        #expect(context.viewState.title.contains(displayName))
        #expect(context.viewState.subtitle.contains(displayName))
    }
}
