//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, `fix/1.0.5-post-reader-in-rust`): the registry and Rust's reading of a fetched post — the
// mount verdict before any host, a refusal that stays refused (as on Android), and a mount that carries exactly what
// the verdict granted. Out of `SpiralAppHostRegistryTests.swift`, which is at SwiftLint's length limit.
//

#if DEBUG
import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

// MARK: - Rust's mount verdict (1.0.5, `fix/1.0.5-post-reader-in-rust`)

extension SpiralAppHostRegistryTests {
    /// F6: an artifact whose manifest names a runtime this build does not
    /// carry keeps its card, says the app needs updating, and takes no page.
    /// AGENT-PLATFORM (1.0.5): Rust's verdict, before any host; decision 96 —
    /// a manifest for a newer runtime that names no `capabilities` asks for an
    /// update too (Swift's reader refused it as unreadable).
    @Test
    func aPostForANewerRuntimeAsksForAnUpdate() async throws {
        let world = try World()
        let post = try world.post(manifestJSON: #"{"app_id":"conformance","runtime":"9","entry":"app.jsx","aspect":"4:3"}"#)

        world.show("$future", post: post)
        try await world.settle()

        let slot = world.registry.slot(for: "$future", post: post)
        #expect(slot.needsNewerApp, "a post for a newer runtime didn't ask for an update")
        #expect(slot.failure == nil)
        #expect(slot.phase == .waiting)
        #expect(world.hostsBound == 0, "a post that can never run here took a page")
        #expect(world.registry.liveHostCount == 0)
    }

    /// The event's runtime is Rust's to judge with the manifest's: a newer one asks for an update whatever the
    /// manifest says.
    @Test
    func anEventForANewerRuntimeAsksForAnUpdate() async throws {
        let world = try World()
        let post = try world.post(manifestJSON: #"{"app_id":"conformance","runtime":"1","entry":"app.jsx","capabilities":[]}"#,
                                  eventRuntime: "2")

        world.show("$future", post: post)
        try await world.settle()

        let slot = world.registry.slot(for: "$future", post: post)
        #expect(slot.needsNewerApp)
        #expect(world.hostsBound == 0)
    }

    /// A manifest Rust refuses (here: no `app_id`) is the ordinary can't-open card, as bytes that aren't the post's,
    /// and takes no page.
    @Test
    func aManifestRustRefusesShowsTheCantOpenCard() async throws {
        let world = try World()
        let post = try world.post(manifestJSON: #"{"runtime":"1","entry":"app.jsx","capabilities":[]}"#)

        world.show("$refused", post: post)
        try await world.settle()

        let slot = world.registry.slot(for: "$refused", post: post)
        #expect(slot.failure == .failedToStart)
        #expect(!slot.needsNewerApp)
        #expect(world.hostsBound == 0)
    }
}

// MARK: - A refusal is final; the mount is the verdict's (1.0.5, `fix/1.0.5-post-reader-in-rust`, review)

extension SpiralAppHostRegistryTests {
    /// AGENT-PLATFORM (1.0.5): the same bytes give the same answer, so a post Rust refused is not armed again by
    /// itself, its back-off over and the watch beating: no second arming, no second fetch, no host. The app coming
    /// back asks again, once, as Android's registry does (`SpiralPostRegistry.forgive`): bytes refused by the digest
    /// are fetched again; bytes that opened and were refused by the verdict come from the store's cache.
    @Test(arguments: [RefusedBy.verdict, .digest])
    func aRefusalIsNotArmedAgainUntilTheAppComesBack(by refusal: RefusedBy) async throws {
        let world = try World(clock: SteppedClock())
        let post = try refusal.post(in: world)
        try await Self.refuse("$refused", post, in: world)
        let fetches = world.loader.loadMediaContentForSourceCallsCount
        let armings = world.registry.armings

        world.registry.endBackOffForTesting("$refused")
        for _ in 0..<3 {
            try await world.runInvariantWatch()
            try await world.pass(SpiralAppHostRegistry.settleBeforeMount)
        }
        #expect(world.registry.armings == armings, "a refused post was armed again by itself")
        #expect(world.loader.loadMediaContentForSourceCallsCount == fetches, "a refused post was fetched again")
        #expect(world.hostsBound == 0)
        #expect(world.registry.slot(for: "$refused", post: post).failure == .failedToStart, "the card is Retry's, as on Android")

        world.registry.appWillEnterForegroundForTesting()
        world.registry.runInvariantWatchForTesting()
        try await world.untilWaiting([SpiralAppHostRegistry.settleBeforeMount])
        try await world.pass(SpiralAppHostRegistry.settleBeforeMount)
        #expect(world.registry.armings == armings + 1, "the app coming back didn't ask again")
        if refusal == .digest {
            #expect(world.loader.loadMediaContentForSourceCallsCount == fetches + 1, "bytes the store refused weren't fetched again")
        }
        #expect(world.hostsBound == 0)
        #expect(world.registry.slot(for: "$refused", post: post).failure == .failedToStart)
    }

    /// The reader's Retry asks once more: one arming, refused again, and then nothing arms it by itself.
    @Test
    func retryOnARefusedPostArmsItOnceAndItStaysRefused() async throws {
        let world = try World(clock: SteppedClock())
        let post = try world.post(asking: ["state.future.read"])
        try await Self.refuse("$refused", post, in: world)
        let armings = world.registry.armings

        world.registry.retry(eventID: "$refused")
        try await world.untilWaiting([SpiralAppHostRegistry.settleBeforeMount])
        try await world.pass(SpiralAppHostRegistry.settleBeforeMount)
        #expect(world.registry.armings == armings + 1, "Retry didn't ask again")
        #expect(world.registry.slot(for: "$refused", post: post).failure == .failedToStart)

        world.registry.endBackOffForTesting("$refused")
        for _ in 0..<3 {
            try await world.runInvariantWatch()
            try await world.pass(SpiralAppHostRegistry.settleBeforeMount)
        }
        #expect(world.registry.armings == armings + 1, "refused again, it was armed again by itself")
        #expect(world.hostsBound == 0)
    }

    /// A fetch that failed isn't Rust's answer about the bytes: once its back-off is over, the watch arms it again.
    @Test
    func anUnavailableFetchIsArmedAgainAfterItsBackOff() async throws {
        let world = try World(clock: SteppedClock())
        world.loader.loadMediaContentForSourceClosure = { _ in throw SpiralAppTestError.broken }
        try await Self.refuse("$post0", world.post, in: world)
        let fetches = world.loader.loadMediaContentForSourceCallsCount
        let armings = world.registry.armings

        world.registry.endBackOffForTesting("$post0")
        world.registry.runInvariantWatchForTesting()
        try await world.untilWaiting([SpiralAppHostRegistry.settleBeforeMount])
        try await world.pass(SpiralAppHostRegistry.settleBeforeMount)

        #expect(world.registry.armings == armings + 1, "a failed fetch was treated as a refusal")
        #expect(world.loader.loadMediaContentForSourceCallsCount == fetches + 1)
    }

    /// An edit is new bytes: judged afresh, and run when it can.
    @Test
    func anEditOfARefusedPostIsJudgedAfresh() async throws {
        let world = try World()
        let refused = try world.post(asking: ["state.future.read"])
        world.show("$post", post: refused)
        try await world.settle()
        #expect(world.registry.slot(for: "$post", post: refused).failure == .failedToStart)
        world.surface("$post")?.post = world.post
        try await world.settle()
        #expect(world.presented("$post") != nil, "the edit kept the old version's refusal, or its back-off")
    }

    /// An edit from one refused version to another: no host, its card's failure cleared by the edit and set again by
    /// Rust's answer for the new bytes, which are fetched once.
    @Test
    func anEditFromOneRefusedVersionToAnotherIsFetchedAndRefusedAfresh() async throws {
        let world = try World()
        let first = try world.post(asking: ["state.future.read"])
        world.show("$post", post: first)
        try await world.settle()
        let slot = world.registry.slot(for: "$post", post: first)
        #expect(slot.failure == .failedToStart)

        let second = try world.post(asking: ["state.other.read"])
        try #require(second.digest != first.digest)
        let fetches = world.loader.loadMediaContentForSourceCallsCount
        var seen: [SpiralAppSlot.Failure?] = []
        let watching = slot.$failure.dropFirst().sink { seen.append($0) }
        world.surface("$post")?.post = second
        try await world.settle()
        watching.cancel()

        #expect(seen.first == .some(nil), "the edit kept the old version's failure: \(seen)")
        #expect(slot.failure == .failedToStart, "the new bytes weren't refused")
        #expect(world.loader.loadMediaContentForSourceCallsCount == fetches + 1)
        #expect(world.hostsBound == 0)
    }

    /// An edit there and back while the first version's fetch is under way: that arming was cancelled, so its failure is
    /// not the post's to act on. Only the arming after it counts one failure (the back-off doesn't double), and it keeps
    /// its place, still cancellable.
    @Test
    func aCancelledArmingsFailureDoesNotTakeTheNextArmingsPlace() async throws {
        let world = try World()
        let edited = try world.editedPost()
        world.holdThenFailArtifact(except: "edited")
        world.show("$post")
        try await world.settle()
        let slot = world.registry.slot(for: "$post", post: world.post)
        #expect(slot.phase == .loading, "the first version's fetch is under way")

        world.surface("$post")?.post = edited
        try await world.untilPresented("$post")
        world.surface("$post")?.post = world.post
        try await syncEventually("the first version is fetched again", seconds: 30) { slot.phase == .loading }

        world.releaseArtifact()
        try await world.settle()

        #expect(slot.failure == .failedToStart)
        #expect(world.registry.failuresForTesting("$post") == 1, "a cancelled arming's failure was counted too")
    }

    /// A blank runtime on the event is runtime 1 (Rust's rule): it mounts, and the app is told `1`.
    @Test
    func aBlankEventRuntimeCountsAsOne() async throws {
        let world = try World()
        let post = try world.post(manifestJSON: #"{"app_id":"conformance","runtime":"1","entry":"app.jsx","capabilities":["time.read"]}"#,
                                  eventRuntime: "")

        world.show("$blank", post: post)
        try await world.settle()
        let slot = world.registry.slot(for: "$blank", post: post)
        #expect(!slot.needsNewerApp)
        #expect(slot.failure == nil)
        #expect(world.mounts.map(\.runtime) == ["1"])
    }

    /// What a host is handed is exactly the verdict's: the names Rust granted, each once in the order first asked,
    /// and its runtime (a blank one in the manifest is `1`), not the nine this build knows.
    @Test
    func theMountCarriesExactlyTheVerdictsNamesAndRuntime() async throws {
        let manifest = #"{"app_id":"t","runtime":"","entry":"app.jsx","capabilities":["time.read","state.shared.read","time.read"]}"#
        let (counts, outcome) = await Self.start(try Self.artifact(manifest))
        #expect(outcome == .started)
        let mount = try #require(counts.mounts.last)
        #expect(mount.capabilities == ["time.read", "state.shared.read"])
        #expect(mount.runtime == "1")
    }

    /// Refused or needing a newer app, the instance never mounts.
    @Test(arguments: [(#"{"app_id":"t","runtime":"1","entry":"app.jsx","capabilities":["state.future.read"]}"#, SpiralAppInstance.Outcome.refused),
                      (#"{"app_id":"t","runtime":"9","entry":"app.jsx","capabilities":[]}"#, .needsNewerApp)])
    func aVerdictThatDoesNotMountNeverMounts(manifest: String, expected: SpiralAppInstance.Outcome) async throws {
        let (counts, outcome) = await Self.start(try Self.artifact(manifest))
        #expect(outcome == expected)
        #expect(counts.mountAttempts == 0)
        #expect(counts.mounts.isEmpty)
    }

    /// By Rust's mount verdict (a capability outside the nine), or by its open (bytes that aren't the event's digest).
    enum RefusedBy: CaseIterable, Sendable {
        case verdict, digest

        @MainActor
        func post(in world: World) throws -> SpiralAppPost {
            switch self {
            case .verdict:
                return try world.post(asking: ["state.future.read"])
            case .digest:
                return SpiralAppPost(InteractivePostContent(body: "Conformance", appId: "conformance", runtime: "1",
                                                            title: "Conformance", aspect: "4:3", stateChannel: "default",
                                                            sha256: String(repeating: "0", count: 64),
                                                            url: "mxc://spiral.md/abcdef", fileJson: nil))
            }
        }
    }

    /// Shows `post` on the world's stepped clock, past its settle, until its card says it couldn't start.
    static func refuse(_ eventID: String, _ post: SpiralAppPost, in world: World) async throws {
        world.show(eventID, post: post)
        try await world.untilWaiting([SpiralAppHostRegistry.settleBeforeReturn, SpiralAppHostRegistry.settleBeforeMount])
        try await world.pass(SpiralAppHostRegistry.settleBeforeMount)
        try await world.until("its card says it couldn't start") { world.registry.slot(for: eventID, post: post).failure == .failedToStart }
    }

    private static func artifact(_ manifest: String) throws -> SpiralAppArtifact {
        let packed = SpiralAppTestContainer.pack(manifestJSON: manifest, entry: "app.jsx", source: "export default () => null;")
        return try #require(SpiralAppArtifact.opened(packed: packed, claimedDigest: spiralPostDigest(packed: packed)))
    }

    private static func start(_ artifact: SpiralAppArtifact) async -> (Counts, SpiralAppInstance.Outcome) {
        let counts = Counts()
        let pool = SpiralAppHostPool {
            counts.made += 1
            return FakeHost(counts: counts)
        }
        let instance = SpiralAppInstance(session: ScriptedSession(), pool: pool)
        let outcome = await instance.start(artifact, judged: .event("1"), instanceID: "verdict")
        await instance.stop()
        return (counts, outcome)
    }
}

// MARK: - A file the server no longer has (1.0.5, D10)

extension SpiralAppHostRegistryTests {
    /// D10: a published post whose file the server no longer has says so and offers no Retry, as a draft's gone file;
    /// bytes that don't open, a fetch that failed and bytes past the bound keep «couldn't start» and its Retry.
    @Test(arguments: [(SpiralArtifactFetchError.NotFound, SpiralAppSlot.Failure.fileGone),
                      (.Undecryptable(msg: "bad key"), .failedToStart),
                      (.Unavailable(msg: "offline"), .failedToStart),
                      (.TooLarge(atLeast: 3_000_000), .failedToStart)])
    func aFetchFailureSaysWhichOnTheCard(fetch error: SpiralArtifactFetchError, expected: SpiralAppSlot.Failure) async throws {
        let world = try World(clock: SteppedClock())
        world.loader.loadMediaContentForSourceClosure = { _ in throw error }

        world.show("$post0")
        try await world.untilWaiting([SpiralAppHostRegistry.settleBeforeReturn, SpiralAppHostRegistry.settleBeforeMount])
        try await world.pass(SpiralAppHostRegistry.settleBeforeMount)
        let slot = world.registry.slot(for: "$post0", post: world.post)
        try await world.until("its card says why it isn't running") { slot.failure != nil }

        #expect(slot.failure == expected)
        #expect(world.hostsBound == 0)
        let problem = InteractivePostRoomTimelineView.problem(isRuntimeSupported: true, needsNewerApp: false, failure: slot.failure)
        if expected == .fileGone {
            #expect(problem == .init(line: UntranslatedL10n.screenRoomInteractivePostFileGone, offersRetry: false))
        } else {
            #expect(problem == .init(line: UntranslatedL10n.screenPostFailedToStart, offersRetry: true))
        }
    }

    /// A gone file is refused as bytes that don't open are: nothing arms it again by itself.
    @Test
    func aPostWhoseFileIsGoneIsNotArmedAgainByItself() async throws {
        let world = try World(clock: SteppedClock())
        world.loader.loadMediaContentForSourceClosure = { _ in throw SpiralArtifactFetchError.NotFound }
        world.show("$gone")
        try await world.untilWaiting([SpiralAppHostRegistry.settleBeforeReturn, SpiralAppHostRegistry.settleBeforeMount])
        try await world.pass(SpiralAppHostRegistry.settleBeforeMount)
        try await world.until("its card says its file is gone") { world.registry.slot(for: "$gone", post: world.post).failure == .fileGone }
        let fetches = world.loader.loadMediaContentForSourceCallsCount
        let armings = world.registry.armings

        world.registry.endBackOffForTesting("$gone")
        for _ in 0..<3 {
            try await world.runInvariantWatch()
            try await world.pass(SpiralAppHostRegistry.settleBeforeMount)
        }

        #expect(world.registry.armings == armings, "a post whose file is gone was armed again by itself")
        #expect(world.loader.loadMediaContentForSourceCallsCount == fetches)
        #expect(world.registry.slot(for: "$gone", post: world.post).failure == .fileGone)
    }

    /// The card's other lines are unchanged: a failure to start and a temporary stop both keep their Retry.
    @Test
    func theCardsOtherFailuresKeepTheirRetry() {
        #expect(InteractivePostRoomTimelineView.problem(isRuntimeSupported: true, needsNewerApp: false, failure: .temporary)
            == .init(line: UntranslatedL10n.screenPostTryAgainLater, offersRetry: true))
        #expect(InteractivePostRoomTimelineView.problem(isRuntimeSupported: true, needsNewerApp: false, failure: .failedToStart)
            == .init(line: UntranslatedL10n.screenPostFailedToStart, offersRetry: true))
    }
}

#endif
