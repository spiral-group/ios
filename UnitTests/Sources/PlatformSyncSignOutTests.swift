//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 R1, review N1–N3): when the platform sync's stream is given back after a failed sign-out
// request (the Spiral account's deletion). Only while the session is live and its account's flow shows it; never
// during a sign-out request, nor once the session is being removed.
//

import Combine
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
struct PlatformSyncSignOutTests {
    let sdkSync = SpiralPlatformSyncSDKMock.overStandaloneCores()

    @Test
    func aFailedRequestGivesTheStreamBackToTheShownAccount() throws {
        let platformSync = try makePlatformSync()
        platformSync.start()
        platformSync.stopForASignOutRequest()

        platformSync.startAgainAfterAFailedSignOutRequest()

        #expect(sdkSync.startInBackgroundCallsCount == 2)
    }

    @Test
    func aHiddenAccountsStreamOpensOnlyWhenItIsShownAgain() throws {
        let platformSync = try makePlatformSync()
        platformSync.start()
        platformSync.stopForASignOutRequest()
        platformSync.stop() // Another account is shown meanwhile.

        platformSync.startAgainAfterAFailedSignOutRequest()
        #expect(sdkSync.startInBackgroundCallsCount == 1, "a hidden account's stream stays closed")

        platformSync.start()
        #expect(sdkSync.startInBackgroundCallsCount == 2, "and opens when its account is shown again")
    }

    @Test
    func theFlowOpensNothingWhileARequestIsOnItsWay() throws {
        let platformSync = try makePlatformSync()
        platformSync.start()
        platformSync.stopForASignOutRequest()
        platformSync.stop()

        platformSync.start() // The account is shown again during the request.
        #expect(sdkSync.startInBackgroundCallsCount == 1)

        platformSync.startAgainAfterAFailedSignOutRequest()
        #expect(sdkSync.startInBackgroundCallsCount == 2)
    }

    /// Review L1–L4 recheck: once ended, neither a failed request's restart, the flow's `start()` nor a return to the
    /// foreground opens it.
    @Test
    func nothingOpensOnceTheSessionIsBeingRemoved() throws {
        let moves = PassthroughSubject<Bool, Never>()
        let platformSync = try makePlatformSync(appMoves: moves)
        platformSync.start()
        platformSync.stopForASignOutRequest()
        platformSync.end()

        platformSync.startAgainAfterAFailedSignOutRequest()
        platformSync.start()
        moves.send(true)

        #expect(sdkSync.startInBackgroundCallsCount == 1)
    }

    /// Review L1: the liveness said no for a passing reason (one failed keychain read) when the request failed; the
    /// shown account opens its stream at the next return to the foreground.
    @Test
    func aShownAccountTriesAgainAtTheNextForeground() throws {
        let moves = PassthroughSubject<Bool, Never>()
        var isLive = true
        let platformSync = try makePlatformSync(appMoves: moves) { isLive }
        platformSync.start()
        platformSync.stopForASignOutRequest()
        isLive = false
        platformSync.startAgainAfterAFailedSignOutRequest()
        #expect(sdkSync.startInBackgroundCallsCount == 1)

        isLive = true
        moves.send(false)
        #expect(sdkSync.startInBackgroundCallsCount == 1, "not on going to the background")
        moves.send(true)
        #expect(sdkSync.startInBackgroundCallsCount == 2)

        moves.send(true)
        #expect(sdkSync.startInBackgroundCallsCount == 2, "an open stream isn't opened twice")
    }

    /// Review L1: the foreground's try asks the liveness again, and a hidden account's stream stays closed.
    @Test
    func theForegroundsTryOpensNothingForADeadOrHiddenSession() throws {
        let moves = PassthroughSubject<Bool, Never>()
        var isLive = false
        let platformSync = try makePlatformSync(appMoves: moves) { isLive }
        platformSync.start()
        platformSync.stopForASignOutRequest()
        platformSync.startAgainAfterAFailedSignOutRequest()

        moves.send(true)
        #expect(sdkSync.startInBackgroundCallsCount == 1, "still not live")

        isLive = true
        platformSync.stop() // Another account is shown.
        moves.send(true)
        #expect(sdkSync.startInBackgroundCallsCount == 1, "hidden")
    }

    @Test
    func nothingOpensOnceTheSessionIsNoLongerLive() throws {
        var isLive = true
        let platformSync = try makePlatformSync { isLive }
        platformSync.start()
        platformSync.stopForASignOutRequest()
        isLive = false

        platformSync.startAgainAfterAFailedSignOutRequest()

        #expect(sdkSync.startInBackgroundCallsCount == 1)
    }

    private func makePlatformSync(appMoves: PassthroughSubject<Bool, Never> = .init(),
                                  isSessionLive: @escaping () -> Bool = { true }) throws -> PlatformSync {
        try #require(PlatformSync.overRecordedSync(sdkSync, appMoves: appMoves.eraseToAnyPublisher(), isSessionLive: isSessionLive))
    }
}

extension SpiralPlatformSyncSDKMock {
    /// A sync whose cores are a session-less client's real ones, and whose start and stop are only counted.
    @MainActor
    static func overStandaloneCores() -> SpiralPlatformSyncSDKMock {
        let real = PlatformSync.standaloneSync(me: "@me:spiral.md", effects: PlatformSyncEffects())
        let mock = SpiralPlatformSyncSDKMock()
        mock.feedClosure = { real.feed() }
        mock.agentsClosure = { real.agents() }
        mock.subscribeStateListenerClosure = { real.subscribeState(listener: $0) }
        return mock
    }
}

extension PlatformSync {
    /// The session's wrapper over `sync` (see `SpiralPlatformSyncSDKMock.overStandaloneCores`).
    static func overRecordedSync(_ sync: SpiralPlatformSyncSDKMock,
                                 reachability: AnyPublisher<HomeserverReachability, Never>? = nil,
                                 appMoves: AnyPublisher<Bool, Never> = Empty().eraseToAnyPublisher(),
                                 networkInterfaces: AnyPublisher<String?, Never> = Empty().eraseToAnyPublisher(),
                                 isSessionLive: @escaping () -> Bool) -> PlatformSync? {
        PlatformSync(feedService: FeedServiceMock.empty(),
                     agentsService: AgentPlatformServiceMock(),
                     currentUserID: "@me:spiral.md",
                     reachability: reachability,
                     isApplicationInBackground: { false },
                     isSessionLive: isSessionLive,
                     appMoves: appMoves,
                     networkInterfaces: networkInterfaces) { _ in sync }
    }
}
