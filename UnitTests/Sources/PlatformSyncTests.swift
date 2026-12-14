//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 R1): the session's sync is `spiral-platform`'s. These
// follow it end to end, from a stream on 127.0.0.1 to the stores: the stream
// carries the session's token, a change reaches the store that shows it, a
// resumed stream reads the feed's stale screens again (1.0.4 defect 19), a
// reconnect waits a random part on top of its backoff (defect 21), and `stop()`
// closes the stream for good. The machines' own rules are W4's vectors, run
// in the SDK.
//

import Combine
import Foundation
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
@Suite(.serialized)
struct PlatformSyncTests {
    @Test
    func theStreamCarriesTheSessionsToken() async throws {
        let stub = try await PlatformSyncStreamStub()
        let sync = try await stub.platformSync()

        let first = try #require(stub.requests.first)
        #expect(first.path == "/api/v1/sync")
        #expect(first.authorization == "Bearer stub-access-token")
        sync.stop()
    }

    @Test
    func aChangeOfTheAgentsTabReadsWhatIsShown() async throws {
        let stub = try await PlatformSyncStreamStub()
        let service = AgentPlatformServiceMock()
        service.listMyAgentSpacesReturnValue = .success(.init(spaces: [], provisioningStatus: .ready))
        let sync = try await stub.platformSync(agentsService: service)
        let owner = NSObject()
        sync.agentsStore.show(.spaces, by: owner)
        try await syncEventually("the first read") { service.listMyAgentSpacesCallsCount == 1 }
        await sync.agentsStore.settle()

        try await stub.send([.spaceUpdated(spaceID: "space-1")])

        try await syncEventually("the read the change asks for") { service.listMyAgentSpacesCallsCount == 2 }
        sync.agentsStore.stopShowing(.spaces, by: owner)
        sync.stop()
    }

    @Test
    func aChangeOfTheFeedReachesAHeldPost() async throws {
        let stub = try await PlatformSyncStreamStub()
        let sync = try await stub.platformSync()
        let post = FeedPreviewData.textPost
        sync.feedStore.upsert([post])
        let owner = NSObject()
        sync.feedStore.show(postID: post.id, by: owner)

        try await stub.send([.counts(postID: post.id, counts: FeedCounts(likes: 41, comments: 2, shares: 0))])

        try await syncEventually("the counts") { sync.feedStore.post(post.id)?.counts.likes == 41 }
        sync.feedStore.stopShowing(postID: post.id, by: owner)
        sync.stop()
    }

    /// 1.0.4 defect 19: a shown list whose read failed while the stream was down is read again when the stream
    /// resumes from its position.
    @Test
    func aResumedStreamReadsTheFeedsStaleScreensAgain() async throws {
        let stub = try await PlatformSyncStreamStub()
        let sync = try await stub.platformSync()
        let owner = NSObject()
        var reads = 0
        var answers = [false]
        // The screen's own first read: a list nobody read isn't read by the core.
        sync.feedStore.setList(.latest, FeedStoreList(ids: [], nextCursor: nil))
        sync.feedStore.show(.latest, by: owner) {
            reads += 1
            return answers.isEmpty ? true : answers.removeFirst()
        }

        // Past the log: everything shown is read again, and that read fails.
        try await stub.limited()
        try await syncEventually("the read past the log") { reads == 1 }
        try await syncEventually("the failed read leaves the list stale") { sync.feedStore.isStale(.latest) }

        // The stream drops and resumes from its position (`ready {fresh: false}`).
        stub.endStreams()
        try await syncEventually("the resumed stream", seconds: 8) { stub.requests.count == 2 }
        #expect(stub.requests[1].path.contains("since="))
        try await syncEventually("the stale list read again") { reads == 2 }
        #expect(!sync.feedStore.isStale(.latest))
        sync.feedStore.stopShowing(.latest, by: owner)
        sync.stop()
    }

    /// 1.0.4 defect 21: a stream that ends right away waits its backoff (1 s) and up to 2 s more at random, so a
    /// deploy that ends every stream doesn't bring every client back in the same second.
    @Test
    func aReconnectWaitsItsBackoffAndARandomPart() async throws {
        let stub = try await PlatformSyncStreamStub()
        let sync = try await stub.platformSync()

        stub.endStreams()
        try await syncEventually("the reconnect", seconds: 8) { stub.requests.count == 2 }

        let ended = try #require(stub.streamEnds.first)
        let wait = stub.requests[1].at - ended
        #expect(wait >= .milliseconds(950), "waited \(wait)")
        #expect(wait <= .milliseconds(3500), "waited \(wait)")
        sync.stop()
    }

    /// A sign-out stops the sync before its request: the stream closes and isn't opened again.
    @Test
    func stopClosesTheStreamForGood() async throws {
        let stub = try await PlatformSyncStreamStub()
        let sync = try await stub.platformSync()

        sync.stop()

        try await syncEventually("the stream closes") { stub.openStreams == 0 }
        try await Task.sleep(for: .milliseconds(3500))
        #expect(stub.requests.count == 1)
        #expect(sync.state == .idle)
    }
    // MARK: - The app's wiring (review test gaps)

    /// The stream asks in the app's language (`Accept-Language`), so what the server writes reads in it.
    @Test
    func theStreamAsksInTheAppsLanguage() async throws {
        let stub = try await PlatformSyncStreamStub()
        let sync = try await stub.platformSync(language: "uk")

        #expect(stub.requests.first?.acceptLanguage == "uk")
        sync.stop()
    }

    /// The background closes the stream; the return opens it again from its position.
    @Test
    func theBackgroundClosesTheStreamAndTheReturnResumesIt() async throws {
        let stub = try await PlatformSyncStreamStub()
        let moves = PassthroughSubject<Bool, Never>()
        let sync = try await stub.platformSync(appMoves: moves.eraseToAnyPublisher())

        moves.send(false)
        try await syncEventually("the background closes the stream") { stub.openStreams == 0 }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(stub.requests.count == 1, "Nothing opens in the background")

        moves.send(true)
        try await syncEventually("the return opens it again") { stub.openStreams == 1 }
        #expect(stub.requests.count == 2)
        #expect(stub.requests[1].path.contains("since="), "From the position")
        sync.stop()
    }

    /// A launch into the background (a push, a background task) opens nothing until the app comes forward.
    @Test
    func aLaunchIntoTheBackgroundOpensNothing() async throws {
        let stub = try await PlatformSyncStreamStub()
        let moves = PassthroughSubject<Bool, Never>()
        let sync = try await stub.platformSync(appMoves: moves.eraseToAnyPublisher(), inBackground: true)

        try await Task.sleep(for: .milliseconds(1500))
        #expect(stub.requests.isEmpty)

        moves.send(true)
        try await syncEventually("the foreground opens it") { stub.openStreams == 1 }
        sync.stop()
    }

    /// The network's return ends the wait at once (`retryNow`), not after the backoff (at least 1 s).
    @Test
    func theNetworksReturnTriesAgainAtOnce() throws {
        // Over a sync that only counts: nothing but `retryNow` can explain a reconnect here, and no clock is read
        // (review O-c; the crate's tests pin what `retry_now` does).
        let sdkSync = SpiralPlatformSyncSDKMock.overStandaloneCores()
        let reachability = CurrentValueSubject<HomeserverReachability, Never>(.reachable)
        let sync = try #require(PlatformSync.overRecordedSync(sdkSync, reachability: reachability.eraseToAnyPublisher()) { true })
        sync.start()
        #expect(sdkSync.retryNowCallsCount == 0, "the network as it is at the start is no return")

        reachability.send(.unreachable)
        reachability.send(.reachable)
        #expect(sdkSync.retryNowCallsCount == 1)

        reachability.send(.reachable)
        #expect(sdkSync.retryNowCallsCount == 1, "nor is the same state again")

        sync.stop()
        reachability.send(.unreachable)
        reachability.send(.reachable)
        #expect(sdkSync.retryNowCallsCount == 1, "a stopped sync isn't asked")
    }
}
