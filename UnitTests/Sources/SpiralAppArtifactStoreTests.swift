//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 5.13): does the store refuse what it
// should refuse, and fetch no more than once?
//
// The interesting assertions here are about the two things a content-addressed
// fetch buys: nothing unverified escapes, and one digest is one download
// however many posts name it. Both are properties a caller cannot check for
// itself, which is why they live behind the store rather than at each call.
//
// AGENT-PLATFORM (1.0.4): the download and its bound are Rust's
// (`spiralPostArtifactFetch`); here, what each of its answers means for a post.
//

import CryptoKit
import Foundation
import MatrixRustSDK
@testable import Spiral
import SpiralAppTestArtifacts
import Testing

struct SpiralAppArtifactStoreTests {
    // MARK: - Nothing unverified escapes

    #if DEBUG
    @Test
    func aTruthfulPostYieldsItsArtifact() async throws {
        let packed = try #require(SpiralAppTestArtifacts.conformance)
        let store = SpiralAppArtifactStore(fetch: FetchSpy(returning: packed.bytes).fetch)

        let result = await store.artifact(for: Self.post(digest: packed.digest))

        let artifact = try #require(try? result.get())
        #expect(artifact.manifest.appId == "conformance")
        #expect(artifact.digest == packed.digest)
    }

    @Test
    func bytesThatDoNotMatchTheClaimedDigestAreRefused() async throws {
        let packed = try #require(SpiralAppTestArtifacts.conformance)
        // The bytes are a real, valid artifact — they are simply not the one
        // this post claims. That is the case the digest exists to catch: a
        // media repository serving something else entirely.
        let store = SpiralAppArtifactStore(fetch: FetchSpy(returning: packed.bytes).fetch)

        let result = await store.artifact(for: Self.post(digest: String(repeating: "a", count: 64)))

        #expect(result.failure == .refused)
    }

    @Test
    func aMatchingDigestOverSomethingThatIsNotAContainerIsRefused() async {
        // Honest bytes, honestly hashed, and still not runnable. Verifying the
        // digest is not the same as knowing what arrived.
        let notAContainer = Data("this is not SPIRALv1".utf8)
        let digest = SHA256.hash(data: notAContainer).map { String(format: "%02x", $0) }.joined()
        let store = SpiralAppArtifactStore(fetch: FetchSpy(returning: notAContainer).fetch)

        let result = await store.artifact(for: Self.post(digest: digest))

        #expect(result.failure == .refused)
    }

    /// Rust stopped the read past the bound, before anything was decrypted: too large, for good.
    @Test
    func aReadPastTheBoundIsTooLarge() async {
        let atLeast = spiralPostArtifactMaxBytes() + 1
        let spy = FetchSpy(failing: .TooLarge(atLeast: atLeast))
        let store = SpiralAppArtifactStore(fetch: spy.fetch)

        let result = await store.artifact(for: Self.post(digest: String(repeating: "c", count: 64)))

        #expect(result.failure == .tooLarge(Int(atLeast)))
        #expect(spy.calls == 1)
    }

    @Test
    func aFetchThatFailsIsUnavailableRatherThanRefused() async throws {
        // The distinction is the whole point of having two cases: this post may
        // be perfectly good and the network merely down, so a caller may retry.
        let packed = try #require(SpiralAppTestArtifacts.conformance)
        let store = SpiralAppArtifactStore(fetch: FetchSpy(failing: .Unavailable(msg: "offline")).fetch)

        let result = await store.artifact(for: Self.post(digest: packed.digest))

        #expect(result.failure == .unavailable)
    }

    /// The server has no such file: it won't come back, so the post can't open (operator 2026-12-07, as Android), and
    /// it says so apart from bytes that aren't the post's (D10, operator 2026-12-21).
    @Test
    func aFileTheServerDoesNotHaveIsNotFound() async throws {
        let packed = try #require(SpiralAppTestArtifacts.conformance)
        let store = SpiralAppArtifactStore(fetch: FetchSpy(failing: .NotFound).fetch)

        let result = await store.artifact(for: Self.post(digest: packed.digest))

        #expect(result.failure == .notFound)
    }

    /// The key or the hash the post gives doesn't open the bytes: not this artifact.
    @Test
    func bytesThatDoNotDecryptAreRefused() async throws {
        let packed = try #require(SpiralAppTestArtifacts.conformance)
        let store = SpiralAppArtifactStore(fetch: FetchSpy(failing: .Undecryptable(msg: "hash")).fetch)

        let result = await store.artifact(for: Self.post(digest: packed.digest))

        #expect(result.failure == .refused)
    }

    /// A refusal is never remembered: a reopen asks Rust again.
    @Test
    func aRefusedFetchIsAskedAgain() async throws {
        let packed = try #require(SpiralAppTestArtifacts.conformance)
        let spy = FetchSpy(failing: .NotFound)
        let store = SpiralAppArtifactStore(fetch: spy.fetch)
        let post = Self.post(digest: packed.digest)

        _ = await store.artifact(for: post)
        _ = await store.artifact(for: post)

        #expect(spy.calls == 2)
    }

    // MARK: - One digest, one download

    @Test
    func aSecondAskForTheSameDigestDoesNotFetchAgain() async throws {
        let packed = try #require(SpiralAppTestArtifacts.conformance)
        let spy = FetchSpy(returning: packed.bytes)
        let store = SpiralAppArtifactStore(fetch: spy.fetch)
        let post = Self.post(digest: packed.digest)

        _ = await store.artifact(for: post)
        _ = await store.artifact(for: post)

        #expect(spy.calls == 1)
    }

    @Test
    func postsAskingAtTheSameMomentShareOneFetch() async throws {
        // A room showing four posts of one app must not fetch it four times.
        // Without coalescing this passes the cache test above and still makes
        // four requests, because none of them has finished to populate it.
        let packed = try #require(SpiralAppTestArtifacts.conformance)
        let spy = FetchSpy(returning: packed.bytes, delay: .milliseconds(120))
        let store = SpiralAppArtifactStore(fetch: spy.fetch)
        let post = Self.post(digest: packed.digest)

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask { _ = await store.artifact(for: post) }
            }
        }

        #expect(spy.calls == 1)
    }

    /// A post can claim a real game's digest and point at junk. Sharing the
    /// fetch by digest alone let it take the real post down with it: mounted
    /// together, the real one joined the junk fetch, was refused and stayed a
    /// card. A fetch is shared by digest AND source; what is verified is still
    /// one artifact whoever named it.
    @Test
    func aPostPointingAtJunkUnderARealDigestDoesNotTakeTheRealOneDown() async throws {
        let packed = try #require(SpiralAppTestArtifacts.conformance)
        let spy = FetchSpy { source in
            try? await Task.sleep(for: .milliseconds(120))
            return .success(source.url() == "mxc://spiral.md/junk" ? Data("junk".utf8) : packed.bytes)
        }
        let store = SpiralAppArtifactStore(fetch: spy.fetch)
        let junk = Self.post(digest: packed.digest, url: "mxc://spiral.md/junk")
        let real = Self.post(digest: packed.digest)

        let junkFirst = Task { await store.artifact(for: junk) }
        try await Task.sleep(for: .milliseconds(20))
        let realResult = await store.artifact(for: real)
        let junkResult = await junkFirst.value

        #expect(junkResult.failure == .refused)
        let artifact = try #require(try? realResult.get(), "the real post joined the junk fetch")
        #expect(artifact.digest == packed.digest)
        #expect(await store.isReady(packed.digest))
    }

    @Test
    func readinessIsFalseUntilSomethingIsVerified() async throws {
        let packed = try #require(SpiralAppTestArtifacts.conformance)
        let store = SpiralAppArtifactStore(fetch: FetchSpy(returning: packed.bytes).fetch)

        #expect(await store.isReady(packed.digest) == false)
        _ = await store.artifact(for: Self.post(digest: packed.digest))
        #expect(await store.isReady(packed.digest) == true)
    }

    @Test
    func aRefusedArtifactIsNotRemembered() async throws {
        // Caching a failure would turn one bad response into a permanent one.
        let packed = try #require(SpiralAppTestArtifacts.conformance)
        let store = SpiralAppArtifactStore(fetch: FetchSpy(returning: packed.bytes).fetch)
        let liar = Self.post(digest: String(repeating: "b", count: 64))

        _ = await store.artifact(for: liar)

        #expect(await store.isReady(liar.digest) == false)
    }
    #endif

    // MARK: - Helpers

    private static func post(digest: String, url: String = "mxc://spiral.md/abcdef") -> SpiralAppPost {
        SpiralAppPost(InteractivePostContent(body: "Conformance",
                                             appId: "conformance",
                                             runtime: "1",
                                             title: "Conformance",
                                             aspect: "4:3",
                                             stateChannel: "default",
                                             sha256: digest,
                                             url: url,
                                             fileJson: nil))
    }
}

private extension Result {
    var failure: Failure? {
        guard case .failure(let error) = self else { return nil }
        return error
    }
}

/// Rust's download, answered as a test says, counting the asks.
private final class FetchSpy {
    private(set) var calls = 0
    private let answer: (MediaSource) async -> Result<Data, SpiralArtifactFetchError>

    init(_ answer: @escaping (MediaSource) async -> Result<Data, SpiralArtifactFetchError>) {
        self.answer = answer
    }

    convenience init(returning bytes: Data, delay: Duration? = nil) {
        self.init { _ in
            if let delay { try? await Task.sleep(for: delay) }
            return .success(bytes)
        }
    }

    convenience init(failing error: SpiralArtifactFetchError) {
        self.init { _ in .failure(error) }
    }

    var fetch: SpiralAppArtifactStore.Fetch {
        { [self] source in
            calls += 1
            return await answer(source)
        }
    }
}
