//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, large posts: `DESIGNS/prep-1.0.4/step2-post-source-as-artifact.md` § 4): a draft whose code
// the agent uploaded as an encrypted file, read for its card, its code and its publish.
//
// The bytes come through Rust's bounded download (`spiralPostArtifact`, which also refuses a file on another server)
// and are kept only once they open under the agent's digest (`spiralPostOpen`). The publish uploads those very bytes
// (`spiralPostFromDraft`), so what goes out is what was checked.
//

import Foundation
import MatrixRustSDK

/// Reads draft files, one download per file however many ask, and keeps the verified bytes of the last few.
@MainActor
final class SpiralAppDraftFiles {
    /// Why a draft's file wasn't read.
    nonisolated enum Failure: Error, Equatable {
        /// The network or the server, now: another try may read it.
        case unavailable
        /// The server no longer has the file.
        case notFound
        /// Past what any reader opens.
        case tooLarge
        /// The bytes aren't the agent's digest, don't decrypt, or aren't a container this build reads.
        case refused
    }

    /// Where a draft's file stands, for whoever shows it.
    nonisolated enum Read: Equatable {
        case reading
        case read(Data)
        case failed(Failure)

        /// The verified bytes, once read.
        var packed: Data? {
            guard case .read(let packed) = self else { return nil }
            return packed
        }
    }

    /// How many verified files to keep: a thread shows few drafts, and the bytes are up to 2 MiB each.
    private static let maxKept = 4

    private let fetch: SpiralAppArtifactStore.Fetch
    private var kept: [String: Data] = [:]
    private var keptOrder: [String] = []
    /// By digest AND file: a draft naming a real draft's digest over another file must not take the real one's read.
    private var inFlight: [String: Task<Result<Data, Failure>, Never>] = [:]

    init(fetch: @escaping SpiralAppArtifactStore.Fetch) {
        self.fetch = fetch
    }

    /// The bytes of `fileJSON`, opened under `sha256`, or why not. Read once while it is asked for; a failure isn't kept.
    func packed(fileJSON: String, sha256: String) async -> Result<Data, Failure> {
        let digest = sha256.lowercased()
        if let packed = kept[digest] {
            return .success(packed)
        }
        let key = digest + "\n" + fileJSON
        let task: Task<Result<Data, Failure>, Never>
        if let running = inFlight[key] {
            task = running
        } else {
            task = Task { [fetch] in await Self.read(fileJSON: fileJSON, digest: digest, using: fetch) }
            inFlight[key] = task
        }
        let result = await task.value
        inFlight[key] = nil
        if case .success(let packed) = result {
            keep(packed, for: digest)
        }
        return result
    }

    private func keep(_ packed: Data, for digest: String) {
        guard kept[digest] == nil else { return }
        kept[digest] = packed
        keptOrder.append(digest)
        while keptOrder.count > Self.maxKept {
            kept[keptOrder.removeFirst()] = nil
        }
    }

    private static func read(fileJSON: String, digest: String, using fetch: SpiralAppArtifactStore.Fetch) async -> Result<Data, Failure> {
        // Rust's `MediaSource::from_json` takes an encrypted file as `{"file": …}`.
        guard let source = try? MediaSource.fromJson(json: "{\"file\":\(fileJSON)}") else {
            MXLog.error("[SpiralApp] a draft's file can't be read as a media source")
            return .failure(.refused)
        }
        let packed: Data
        switch await fetch(source) {
        case .success(let bytes):
            packed = bytes
        case .failure(let error):
            MXLog.error("[SpiralApp] could not fetch the draft \(digest.prefix(12)): \(error.kind)")
            return .failure(Failure(error))
        }
        switch SpiralAppArtifact.open(packed: packed, claimedDigest: digest) {
        case .success:
            return .success(packed)
        case .failure(.TooLarge):
            return .failure(.tooLarge)
        case .failure:
            return .failure(.refused)
        }
    }
}

private extension SpiralAppDraftFiles.Failure {
    init(_ error: SpiralArtifactFetchError) {
        switch error {
        case .TooLarge: self = .tooLarge
        case .NotFound: self = .notFound
        case .Undecryptable: self = .refused
        case .Unavailable: self = .unavailable
        }
    }
}

private extension SpiralArtifactFetchError {
    /// The case alone: an `Unavailable`'s message may carry the server's address.
    var kind: String {
        switch self {
        case .TooLarge: "TooLarge"
        case .NotFound: "NotFound"
        case .Undecryptable: "Undecryptable"
        case .Unavailable: "Unavailable"
        }
    }
}
