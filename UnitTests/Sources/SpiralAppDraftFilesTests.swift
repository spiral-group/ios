//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, SDK spiral.7, large posts lane 1): a draft whose code the agent uploaded as an encrypted
// file. It is read once through Rust's bounded download, kept only once it opens under the agent's digest, and
// published from those very bytes (`spiralPostFromDraft`).
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct SpiralAppDraftFilesTests {
    // MARK: - Reading

    @Test
    func aFileIsReadOnceAndKeptUnderItsDigest() async throws {
        let packed = try Self.packed()
        var fetches = 0
        let files = SpiralAppDraftFiles { _ in
            fetches += 1
            return .success(packed)
        }
        let digest = spiralPostDigest(packed: packed)

        #expect(await files.packed(fileJSON: Self.fileJSON, sha256: digest) == .success(packed))
        #expect(await files.packed(fileJSON: Self.fileJSON, sha256: digest.uppercased()) == .success(packed))
        #expect(fetches == 1, "kept under its digest, whatever its case")
    }

    @Test
    func readsAskedTogetherShareOneDownload() async throws {
        let packed = try Self.packed()
        var fetches = 0
        let files = SpiralAppDraftFiles { _ in
            fetches += 1
            try? await Task.sleep(for: .milliseconds(50))
            return .success(packed)
        }
        let digest = spiralPostDigest(packed: packed)

        async let first = files.packed(fileJSON: Self.fileJSON, sha256: digest)
        async let second = files.packed(fileJSON: Self.fileJSON, sha256: digest)
        let results = await [first, second]

        #expect(results == [.success(packed), .success(packed)])
        #expect(fetches == 1)
    }

    @Test
    func bytesThatAreNotTheAgentsDigestAreRefusedAndNotKept() async throws {
        let packed = try Self.packed()
        var fetches = 0
        let files = SpiralAppDraftFiles { _ in
            fetches += 1
            return .success(packed)
        }
        let other = String(repeating: "a", count: 64)

        #expect(await files.packed(fileJSON: Self.fileJSON, sha256: other) == .failure(.refused))
        #expect(await files.packed(fileJSON: Self.fileJSON, sha256: other) == .failure(.refused))
        #expect(fetches == 2, "nothing was kept")
    }

    @Test
    func aFetchFailureSaysWhyAndOnlyTheNetworkIsTriedAgain() async {
        let cases: [(SpiralArtifactFetchError, SpiralAppDraftFiles.Failure)] = [
            (.NotFound, .notFound),
            (.TooLarge(atLeast: 3_000_000), .tooLarge),
            (.Undecryptable(msg: "bad key"), .refused),
            (.Unavailable(msg: "offline"), .unavailable)
        ]
        for (error, failure) in cases {
            var fetches = 0
            let files = SpiralAppDraftFiles { _ in
                fetches += 1
                return .failure(error)
            }
            #expect(await files.packed(fileJSON: Self.fileJSON, sha256: String(repeating: "b", count: 64)) == .failure(failure))
            // A failure isn't kept: the next ask reads again.
            _ = await files.packed(fileJSON: Self.fileJSON, sha256: String(repeating: "b", count: 64))
            #expect(fetches == 2, "\(error)")
        }
    }

    @Test
    func aFileThatIsNoMediaSourceIsRefusedWithoutADownload() async {
        var fetches = 0
        let files = SpiralAppDraftFiles { _ in
            fetches += 1
            return .failure(.NotFound)
        }
        #expect(await files.packed(fileJSON: "not json", sha256: String(repeating: "c", count: 64)) == .failure(.refused))
        #expect(fetches == 0)
    }

    // MARK: - The card and the publish

    @Test
    func aFileDraftsCardFollowsItsRead() throws {
        let packed = try Self.packed()
        let draft = Self.fileDraft(sha256: spiralPostDigest(packed: packed))

        #expect(SpiralAppDraftPacking(draft).isReading)
        #expect(SpiralAppDraftPacking(draft, read: .reading).isReading)
        #expect(SpiralAppDraftPacking(draft, read: .failed(.unavailable)).isUnavailable)
        #expect(SpiralAppDraftPacking(draft, read: .failed(.tooLarge)).publishRefusal == SpiralAppPublisher.tooLargeToSendMessage)
        #expect(SpiralAppDraftPacking(draft, read: .failed(.refused)).publishRefusal == UntranslatedL10n.screenRoomInteractiveDraftBadDigest)
        #expect(SpiralAppDraftPacking(draft, read: .failed(.notFound)).publishRefusal == UntranslatedL10n.screenRoomInteractiveDraftFileGone)
        #expect(UntranslatedL10n.screenRoomInteractiveDraftFileGone == "This draft can't be opened anymore")

        let read = SpiralAppDraftPacking(draft, read: .read(packed))
        #expect(read.artifact != nil)
        #expect(read.publishRefusal == nil)
        #expect(!read.isReading)
    }

    /// The publish sends the fetched container as it is: Rust's post of it, under its own digest.
    @Test
    func aFileDraftPublishesTheBytesItRead() throws {
        let packed = try Self.packed()
        let digest = spiralPostDigest(packed: packed)
        let draft = Self.fileDraft(sha256: digest)

        let post = try SpiralAppPublisher.pack(draft: draft, read: packed).get()
        #expect(post.packed == packed)
        #expect(post.post.sha256 == digest)
        #expect(post.post.appId == "gen-abc")
        #expect(post.post.title == "Табло")
        guard case .failure = SpiralAppPublisher.pack(draft: draft) else {
            Issue.record("a file draft with nothing read has nothing to publish")
            return
        }
    }

    // MARK: - Helpers

    private static let fileJSON = #"{"v":"v2","url":"mxc://spiral.md/wYxZvUtSrQpOnMlKjIhGfEdC","key":{"kty":"oct","alg":"A256CTR","ext":true,"k":"yMnKy8zNzs_Q0dLT1NXW19jZ2tvc3d7f4OHi4-Tl5uc","key_ops":["encrypt","decrypt"]},"iv":"8PHy8/T19vcAAAAAAAAAAA","hashes":{"sha256":"MFUx3MUOvKMc8dWzHp/HbtUfZrO23VoDDGU5rmUy+Xk"}}"#

    /// A draft's container as the agent uploads it.
    private static func packed() throws -> Data {
        try spiralPostPack(manifestJson: #"{"app_id":"gen-abc","runtime":"1","entry":"app.jsx","capabilities":[]}"#,
                           entry: "app.jsx",
                           source: Data("export default function App() { return null; }".utf8))
    }

    private static func fileDraft(sha256: String) -> SpiralAppDraft {
        SpiralAppDraft(InteractiveDraftContent(body: "Табло", title: "Табло", aspect: "1:1",
                                               source: .file(fileJson: fileJSON, sha256: sha256),
                                               version: 1, generatedByAgentId: nil, targetRoomId: nil))
    }
}
