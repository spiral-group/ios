//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM (Brief 0066, step 6): a generated Interactive Post the
// owner has not published yet, as a timeline row.
//
// The agent wrote it into the owner's DM thread (notebook § 5.35). The row
// shows a live preview of the code, lets the owner read the source, and
// publishes it — packs, hashes, encrypts, uploads and sends `com.spiral.app`
// into the room the owner chose — from this client, as the owner.
//

import Foundation
import MatrixRustSDK

nonisolated struct InteractiveDraftRoomTimelineItem: EventBasedTimelineItemProtocol, Equatable {
    let id: TimelineItemIdentifier
    let body: String
    let timestamp: Date
    let isOutgoing: Bool
    let isEditable: Bool
    let canBeRepliedTo: Bool

    let sender: TimelineItemSender

    let draft: SpiralAppDraft
    /// Whether the event came unencrypted: with the room's encryption, Rust says whether it previews or sends (1.0.5).
    var cameInClear = false

    var properties = RoomTimelineItemProperties()
}

/// What a draft carries, read from the event.
nonisolated struct SpiralAppDraft: Equatable {
    /// Where a draft's code is (1.0.5, large posts: `InteractiveDraftSource`). Rust reads the event and says which.
    enum Code: Equatable {
        /// In the event, as agents wrote it before 1.0.5: the manifest exactly as the agent serialised it, packed as
        /// TEXT so the digest this client computes is the one the agent computed, and the source.
        case inline(manifestJSON: String, source: String)
        /// In an encrypted file the agent uploaded: the packed container, its manifest inside, read through Rust's
        /// bounded download (`SpiralAppDraftFiles`). The `EncryptedFile` as JSON, its key included: never logged.
        case file(fileJSON: String)
    }

    let title: String
    let aspect: String
    let code: Code
    /// The agent's digest of the packed container.
    let sha256: String
    let version: UInt32
    let generatedByAgentID: String?
    /// The room the post is FOR, when the thread's root said (the modal
    /// flow): publishing sends it there, not into the DM the draft sits in.
    let targetRoomID: String?

    init(_ content: InteractiveDraftContent) {
        title = content.title
        aspect = content.aspect
        switch content.source {
        case .inline(let manifestJSON, let source, let sha256):
            code = .inline(manifestJSON: manifestJSON, source: source)
            self.sha256 = sha256
        case .file(let fileJSON, let sha256):
            code = .file(fileJSON: fileJSON)
            self.sha256 = sha256
        }
        version = content.version
        generatedByAgentID = content.generatedByAgentId
        targetRoomID = content.targetRoomId
    }

    /// `aspect` as a ratio, for the row's frame.
    var displayAspectRatio: CGFloat {
        let parts = aspect.split(separator: ":")
        guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]), w > 0, h > 0 else {
            return 4 / 3
        }
        return CGFloat(w / h)
    }
}

/// A draft packed and opened by Rust (`SpiralAppPublisher.open(draft:)`, the publish's own), as Android's draft verdicts.
/// AGENT-PLATFORM (1.0.5, `fix/1.0.5-post-reader-in-rust`): worked out once per draft by whoever shows it (the row's
/// `DraftPreview.packing(of:)`): it packs the draft and hashes it twice, up to 2 MiB.
/// AGENT-PLATFORM (1.0.5, large posts): a draft whose code is a file is worked out once its file is read; until then it
/// is `isReading`, and a read that failed says so.
nonisolated struct SpiralAppDraftPacking: Equatable {
    /// The artifact this draft packs to, verified against the agent's digest. Nil when the two do not agree — which
    /// means this client and the agent pack differently, and the post must not be published under a digest the
    /// receiving clients would then reject.
    let artifact: SpiralAppArtifact?
    /// Why Send is off, said under the card in place of the version; nil when it can go. A post past what readers
    /// open says so (Rust's pack refuses it before any digest); anything else Rust refuses, a digest this client
    /// can't reproduce included, is the bad-digest line.
    let publishRefusal: String?
    /// Rust's mount verdict on `artifact` as a preview (`spiralPostMountVerdict`), with the pack; nil when the draft
    /// doesn't pack.
    let verdict: SpiralPostMountVerdict?
    /// The draft's file is on its way: the card waits at its size, Send off and nothing said.
    var isReading = false
    /// The draft's file couldn't be read now (the network, the server): the card says so and offers Retry.
    var isUnavailable = false

    init(_ draft: SpiralAppDraft, read: SpiralAppDraftFiles.Read? = nil) {
        if case .file = draft.code {
            switch read {
            case nil, .reading:
                self.init(artifact: nil, publishRefusal: nil, verdict: nil)
                isReading = true
                return
            case .failed(.unavailable):
                self.init(artifact: nil, publishRefusal: nil, verdict: nil)
                isUnavailable = true
                return
            case .failed(.tooLarge):
                self.init(artifact: nil, publishRefusal: SpiralAppPublisher.tooLargeToSendMessage, verdict: nil)
                return
            case .failed(.notFound):
                // The server no longer has the file: nothing to open or publish, and no retry brings it back.
                self.init(artifact: nil, publishRefusal: UntranslatedL10n.screenRoomInteractiveDraftFileGone, verdict: nil)
                return
            case .failed(.refused):
                self.init(artifact: nil, publishRefusal: UntranslatedL10n.screenRoomInteractiveDraftBadDigest, verdict: nil)
                return
            case .read:
                break
            }
        }
        switch SpiralAppPublisher.open(draft: draft, read: read?.packed) {
        case .success(let opened):
            self.init(artifact: opened.artifact, publishRefusal: nil, verdict: opened.artifact.mountVerdict(.preview))
        case .failure(.tooLarge):
            self.init(artifact: nil, publishRefusal: SpiralAppPublisher.tooLargeToSendMessage, verdict: nil)
        case .failure:
            self.init(artifact: nil, publishRefusal: UntranslatedL10n.screenRoomInteractiveDraftBadDigest, verdict: nil)
        }
    }

    private init(artifact: SpiralAppArtifact?, publishRefusal: String?, verdict: SpiralPostMountVerdict?) {
        self.artifact = artifact
        self.publishRefusal = publishRefusal
        self.verdict = verdict
    }
}
