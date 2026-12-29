//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 5.13): artifact bytes, fetched and
// verified before anything is allowed to run them.
// AGENT-PLATFORM (2026-12-03): a fetch is shared by digest and source.
// AGENT-PLATFORM (1.0.5): the bytes are opened by Rust (`spiralPostOpen`).
// AGENT-PLATFORM (1.0.4): the download is Rust's (`spiralPostArtifactFetch`): bounded
// before anything is decrypted, and never through the SDK media cache, which a
// hostile post could poison. This store's in-memory cache by digest is the only one.
//
// A post names its artifact by `sha256` and says where the bytes live. This
// turns that pair into a `SpiralAppArtifact`, or refuses. There is deliberately
// no third outcome: a caller cannot ask for the bytes without the check, and
// cannot get a partially trusted result.
//
// Content addressing does most of the work here. Two posts naming one digest
// are one artifact, so the cache is keyed by digest rather than by event, and
// a second post costs nothing. It also means a cache entry can never go stale:
// the key IS the content.
//

import Foundation
import MatrixRustSDK

enum SpiralAppArtifactStoreError: Error, Equatable {
    /// The bytes could not be fetched. The post may still be fine — the
    /// network, the media repository or the key was not.
    case unavailable
    /// Larger than any artifact has cause to be.
    case tooLarge(Int)
    /// The bytes arrived and are not this artifact — either they do not match
    /// the digest, or they match it and are not a container this build reads.
    ///
    /// One case rather than two because the caller does the same thing for
    /// both, and `SpiralAppArtifact.open` already logs which it was. Kept
    /// apart from `unavailable` because these mean opposite things: one invites
    /// a retry, the other says this post will never run, however often it is
    /// asked.
    case refused
    // AGENT-PLATFORM (1.0.5, D10): the card said «couldn't start» and offered a Retry that could never work.
    /// The server no longer has the file. Refused as `refused` is, and said apart: no retry brings it back.
    case notFound
}

/// Fetches artifacts and verifies them against the digest the post claims.
actor SpiralAppArtifactStore {
    /// How many verified artifacts to keep. Small on purpose — a timeline shows
    /// few distinct apps, and an unbounded cache keyed by a value an author
    /// controls is a way to be grown without limit.
    private static let maxCachedArtifacts = 16

    /// A post's artifact as Rust downloads it: `ClientProxyProtocol.spiralPostArtifact`.
    typealias Fetch = @MainActor (MediaSource) async -> Result<Data, SpiralArtifactFetchError>

    private let fetch: Fetch
    private var cache: [String: SpiralAppArtifact] = [:]
    private var insertionOrder: [String] = []
    /// One fetch per digest AND source, however many callers ask at once. A
    /// room showing four posts of the same app must not fetch it four times.
    /// By digest alone, a post claiming a real game's digest over junk took
    /// the real post down with it: mounted together, the real one joined the
    /// junk fetch, was refused and stayed a card. The verified `cache` stays
    /// keyed by digest: verified bytes are the same whoever named them.
    private var inFlight: [String: Task<SpiralAppArtifact, Error>] = [:]

    init(fetch: @escaping Fetch) {
        self.fetch = fetch
    }

    /// The artifact this post names, fetched and verified.
    func artifact(for post: SpiralAppPost) async -> Result<SpiralAppArtifact, SpiralAppArtifactStoreError> {
        let digest = post.digest.lowercased()

        if let cached = cache[digest] {
            return .success(cached)
        }

        let key = digest + "\n" + (post.source.mediaSourceJSON ?? "")
        let task: Task<SpiralAppArtifact, Error>
        if let existing = inFlight[key] {
            task = existing
        } else {
            task = Task { [fetch] in
                try await Self.fetchAndVerify(post: post, digest: digest, using: fetch)
            }
            inFlight[key] = task
        }

        defer { inFlight[key] = nil }

        do {
            let artifact = try await task.value
            store(artifact, for: digest)
            return .success(artifact)
        } catch let error as SpiralAppArtifactStoreError {
            return .failure(error)
        } catch {
            return .failure(.unavailable)
        }
    }

    /// Whether this digest is already verified and in memory.
    ///
    /// Lets a caller decide to render immediately rather than showing a
    /// placeholder it will replace a frame later.
    func isReady(_ digest: String) -> Bool {
        cache.keys.contains(digest.lowercased())
    }

    private func store(_ artifact: SpiralAppArtifact, for digest: String) {
        guard !cache.keys.contains(digest) else { return }

        cache[digest] = artifact
        insertionOrder.append(digest)

        while insertionOrder.count > Self.maxCachedArtifacts {
            cache[insertionOrder.removeFirst()] = nil
        }
    }

    private static func fetchAndVerify(post: SpiralAppPost,
                                       digest: String,
                                       using fetch: Fetch) async throws -> SpiralAppArtifact {
        // One constructor for both shapes: `fromJson` reads `{"url"}` and
        // `{"file"}` alike, and `Source.mediaSourceJSON` is what puts the
        // encrypted one under `file` so the SDK decrypts it.
        guard let json = post.source.mediaSourceJSON else {
            throw SpiralAppArtifactStoreError.unavailable
        }
        let source = try MediaSource.fromJson(json: json)

        let packed: Data
        switch await fetch(source) {
        case .success(let bytes):
            packed = bytes
        case .failure(let error):
            MXLog.error("[SpiralApp] could not fetch \(digest): \(error)")
            throw SpiralAppArtifactStoreError(error)
        }

        // AGENT-PLATFORM (1.0.5): Rust's open (`spiralPostOpen`), as Android's store: the size, then the digest, only
        // then the container, so unverified bytes never reach a reader.
        switch SpiralAppArtifact.open(packed: packed, claimedDigest: digest) {
        case .success(let artifact):
            return artifact
        case .failure(.TooLarge(let byteCount)):
            throw SpiralAppArtifactStoreError.tooLarge(Int(clamping: byteCount))
        case .failure:
            throw SpiralAppArtifactStoreError.refused
        }
    }
}

private extension SpiralAppArtifactStoreError {
    /// What a failed download means for the post (operator 2026-12-07: a file the server no longer has is refused, as
    /// Android). A refusal is never cached, so a reopen asks again.
    init(_ error: SpiralArtifactFetchError) {
        switch error {
        case .TooLarge(let atLeast): self = .tooLarge(Int(clamping: atLeast))
        case .NotFound: self = .notFound
        case .Undecryptable: self = .refused
        case .Unavailable: self = .unavailable
        }
    }
}
