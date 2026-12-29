//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): a draft row's preview whose shell never became ready starts again by itself a bounded number
// of times in a row (§ 5.80); then its card says it couldn't start and offers Retry, which starts it once more. It used
// to stay a card with nothing to say and no way on. A start that works gives the restarts back. No clock: each shell
// answers when the test says so.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing
import UIKit

@MainActor
struct InteractiveDraftPreviewRetryTests {
    private let shells = Shells()
    private let preview: DraftPreview

    init() {
        let shells = shells
        let preview = DraftPreview { GatedHost(shells: shells) }
        // What the row hands its preview (`InteractiveDraftRoomTimelineView.startPreview`).
        preview.startAgain = { [weak preview] in preview?.start(Self.draft, viewerID: "@me:spiral.md", people: nil) }
        self.preview = preview
    }

    @Test
    func aPreviewWhoseStartsRanOutOffersRetry() async {
        preview.start(Self.draft, viewerID: "@me:spiral.md", people: nil)

        var offersRetry: [Bool] = []
        for start in 1...(DraftPreview.retries + 1) {
            await shells.untilAsked(start)
            shells.answer(ready: false)
            await settle()
            offersRetry.append(preview.offersRetry)
        }

        #expect(shells.asked == DraftPreview.retries + 1, "the first start and its restarts, then nothing by itself")
        #expect(offersRetry == [false, false, true], "Retry only once the row stops starting by itself")
        #expect(preview.instance == nil)
    }

    @Test
    func retryStartsTheShellOnce() async {
        await runOut()

        preview.retry()
        await shells.untilAsked(DraftPreview.retries + 2)
        #expect(!preview.offersRetry, "a start under way says nothing of the failures before it")
        shells.answer(ready: false)
        await settle()

        #expect(shells.asked == DraftPreview.retries + 2, "Retry starts it once, and nothing starts it by itself after")
        #expect(preview.offersRetry, "a Retry that failed offers Retry again")
    }

    /// A start that works sets the count back, as the post registry does: the next death gets its restarts again.
    @Test
    func aRetryThatWorksGivesTheRestartsBack() async {
        await runOut()
        preview.retry()
        await shells.untilAsked(DraftPreview.retries + 2)
        shells.answer(ready: true)
        await settle()
        #expect(preview.isReady)
        #expect(preview.failuresInARow == 0)

        shells.lastHost?.onContentProcessDied?()
        await shells.untilAsked(DraftPreview.retries + 3)

        #expect(!preview.offersRetry)
        #expect(preview.instance != nil, "started again by itself")
    }

    /// Scrolled back into view (or its room moved, or it opens again), a run-out row starts as it appears and says
    /// nothing about failing while it does.
    @Test
    func aReappearingRowDoesNotSayItFailedWhileItStarts() async {
        await runOut()
        preview.stop()

        preview.start(Self.draft, viewerID: "@me:spiral.md", people: nil)
        await shells.untilAsked(DraftPreview.retries + 2)

        #expect(!preview.offersRetry)
        let face = InteractiveDraftRoomTimelineView.face(of: Self.draft, opening: .opens, previewOffersRetry: preview.offersRetry, verdict: Self.verdict)
        #expect(face == Self.quietFace)
    }

    // MARK: - The card

    @Test
    func aRunOutDraftThatOpensSaysItCouldNotStartWithRetry() {
        let face = InteractiveDraftRoomTimelineView.face(of: Self.draft, opening: .opens, previewOffersRetry: true, verdict: Self.verdict)

        #expect(face.subtitle == UntranslatedL10n.screenPostFailedToStart)
        #expect(face.accessibilityLabel == UntranslatedL10n.a11ySpiralAppPost("Where do we eat?, \(UntranslatedL10n.screenPostFailedToStart)"))
        #expect(face.offersRetry)
    }

    /// A draft that won't be opened has its own reason: no failure line, no Retry.
    @Test(arguments: [SpiralPostOpening.sentInClear, .roomNotKnown])
    func aDraftThatWontOpenShowsNoFailureAndNoRetry(opening: SpiralPostOpening) {
        #expect(InteractiveDraftRoomTimelineView.face(of: Self.draft, opening: opening, previewOffersRetry: true, verdict: Self.verdict) == Self.quietFace)
    }

    @Test
    func aDraftWhosePreviewHasNotRunOutSaysItsVersion() {
        #expect(InteractiveDraftRoomTimelineView.face(of: Self.draft, opening: .opens, previewOffersRetry: false, verdict: Self.verdict) == Self.quietFace)
    }

    // MARK: - Rust's verdict (1.0.5, `fix/1.0.5-post-reader-in-rust`)

    /// A draft Rust's verdict refuses takes no host (a host is taken as the instance is made): its starts run out at
    /// once (the same bytes give the same answer), its card offers Retry, and Retry asks once more, again with no host
    /// (Android's draft preview).
    @Test
    func aRefusedDraftPreviewTakesNoHostAndOffersRetry() async {
        let draft = Self.makeDraft(manifestJSON: Self.refusedManifest)
        preview.startAgain = { [weak preview] in preview?.start(draft, viewerID: "@me:spiral.md", people: nil) }

        preview.start(draft, viewerID: "@me:spiral.md", people: nil)
        await settle()
        #expect(shells.made == 0, "a refused draft took a host")
        #expect(preview.instance == nil)
        #expect(preview.failures == 1, "a refusal is one failure, not a start and its restarts")
        #expect(preview.offersRetry)
        #expect(!preview.needsNewerApp)

        preview.retry()
        await settle()
        #expect(shells.made == 0, "Retry took a host for a draft Rust refuses")
        #expect(preview.failures == 2)
        #expect(preview.offersRetry)
    }

    /// A draft for a runtime this build doesn't play asks for an update, offers no Retry and takes no host.
    @Test
    func aDraftPreviewForANewerRuntimeAsksForAnUpdate() async {
        let draft = Self.makeDraft(manifestJSON: Self.newerManifest)

        preview.start(draft, viewerID: "@me:spiral.md", people: nil)
        await settle()

        #expect(shells.made == 0)
        #expect(preview.failures == 0)
        #expect(preview.needsNewerApp)
        #expect(!preview.offersRetry)
    }

    /// The catalogue and the lab start one preview with one artifact after another: a newer runtime's verdict is
    /// that artifact's, and the next one runs.
    @Test
    func aPreviewRunsTheNextArtifactAfterOneForANewerApp() async throws {
        let newer = try #require(SpiralAppDraftPacking(Self.makeDraft(manifestJSON: Self.newerManifest)).artifact)
        let runs = try #require(SpiralAppDraftPacking(Self.draft).artifact)

        preview.start(newer, viewerID: "@me:spiral.md", title: "Newer")
        #expect(preview.needsNewerApp)

        preview.start(runs, viewerID: "@me:spiral.md", title: "Runs")
        #expect(!preview.needsNewerApp)
        await shells.untilAsked(1)
        #expect(shells.made == 1, "the next artifact didn't start")
        #expect(preview.instance != nil)
    }

    /// The card's face is right on the first draw, before the preview has started: Rust's verdict comes with the pack.
    @Test
    func aDraftsVerdictShowsOnItsFirstDraw() {
        let newer = Self.makeDraft(manifestJSON: Self.newerManifest)
        let newerFace = InteractiveDraftRoomTimelineView.face(of: newer, opening: .opens, previewOffersRetry: false,
                                                              verdict: SpiralAppDraftPacking(newer).verdict)
        #expect(newerFace == .init(subtitle: UntranslatedL10n.spiralAppNeedsUpdate,
                                   accessibilityLabel: UntranslatedL10n.a11ySpiralAppPost("Where do we eat?, \(UntranslatedL10n.spiralAppNeedsUpdate)"),
                                   offersRetry: false))

        // A refused draft offers Retry only once its preview's start ran out, when Retry can act (Android's `SpiralDraftFace`):
        // before any start (a snapshot, a row that runs no preview) it has nothing to retry.
        let refused = Self.makeDraft(manifestJSON: Self.refusedManifest)
        let verdict = SpiralAppDraftPacking(refused).verdict
        let beforeAnyStart = InteractiveDraftRoomTimelineView.face(of: refused, opening: .opens, previewOffersRetry: false, verdict: verdict)
        #expect(!beforeAnyStart.offersRetry)
        #expect(beforeAnyStart.subtitle == UntranslatedL10n.screenRoomInteractiveDraftVersion(1))
        let ranOut = InteractiveDraftRoomTimelineView.face(of: refused, opening: .opens, previewOffersRetry: true, verdict: verdict)
        #expect(ranOut.subtitle == UntranslatedL10n.screenPostFailedToStart)
        #expect(ranOut.offersRetry)

        // Not opened (sent in the clear, its room not known yet), it has its own reason.
        #expect(InteractiveDraftRoomTimelineView.face(of: newer, opening: .sentInClear, previewOffersRetry: false,
                                                      verdict: SpiralAppDraftPacking(newer).verdict).subtitle
            == UntranslatedL10n.screenRoomInteractiveDraftVersion(1))
    }

    /// AGENT-PLATFORM (1.0.5, large posts): a draft changed in place while its old file was still being read reads
    /// its new file, and the card leaves «reading» for it; the old read's late answer doesn't land on it.
    @Test
    func aDraftChangedInPlaceReadsItsNewFile() async throws {
        let first = try Self.packedFile(source: "export default () => 1;")
        let second = try Self.packedFile(source: "export default () => 2;")
        let files = SpiralAppDraftFiles { source in
            let isFirst = source.toJson().contains("FIRSTFILE")
            if isFirst { try? await Task.sleep(for: .milliseconds(300)) }
            return .success(isFirst ? first : second)
        }
        let old = Self.fileDraft(fileJSON: Self.fileJSON(id: "FIRSTFILE"), sha256: spiralPostDigest(packed: first))
        let new = Self.fileDraft(fileJSON: Self.fileJSON(id: "SECONDFILE"), sha256: spiralPostDigest(packed: second))

        preview.read(old, from: files)
        #expect(preview.packing(of: old).isReading)
        preview.read(new, from: files)
        for _ in 0..<100 where preview.packing(of: new).isReading {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!preview.packing(of: new).isReading)
        #expect(preview.packing(of: new).artifact != nil)
        try await Task.sleep(for: .milliseconds(400))
        #expect(preview.packing(of: new).artifact != nil, "the old file's late read didn't replace the new one's")
    }

    private static func packedFile(source: String) throws -> Data {
        try spiralPostPack(manifestJson: #"{"app_id":"gen-wheel","runtime":"1","entry":"app.jsx","capabilities":[]}"#,
                           entry: "app.jsx", source: Data(source.utf8))
    }

    private static func fileJSON(id: String) -> String {
        #"{"v":"v2","url":"mxc://spiral.md/"# + id + #"","key":{"kty":"oct","alg":"A256CTR","ext":true,"k":"yMnKy8zNzs_Q0dLT1NXW19jZ2tvc3d7f4OHi4-Tl5uc","key_ops":["encrypt","decrypt"]},"iv":"8PHy8/T19vcAAAAAAAAAAA","hashes":{"sha256":"MFUx3MUOvKMc8dWzHp/HbtUfZrO23VoDDGU5rmUy+Xk"}}"#
    }

    private static func fileDraft(fileJSON: String, sha256: String) -> SpiralAppDraft {
        SpiralAppDraft(InteractiveDraftContent(body: "Wheel", title: "Wheel", aspect: "16:9",
                                               source: .file(fileJson: fileJSON, sha256: sha256),
                                               version: 1, generatedByAgentId: nil, targetRoomId: nil))
    }

    /// The row packs its draft once, however many times the card is drawn; another draft is packed anew.
    @Test
    func theRowPacksItsDraftOnce() {
        var packs = 0
        let preview = DraftPreview { GatedHost(shells: Shells()) } pack: { draft, read in
            packs += 1
            return SpiralAppDraftPacking(draft, read: read)
        }

        let first = preview.packing(of: Self.draft)
        _ = preview.packing(of: Self.draft)
        _ = preview.packing(of: Self.draft)
        #expect(packs == 1)
        #expect(first.artifact != nil)
        #expect(first.verdict == .mount(granted: [], runtime: "1"))

        _ = preview.packing(of: Self.makeDraft(manifestJSON: Self.newerManifest))
        #expect(packs == 2)
    }

    private static let refusedManifest = #"{"app_id":"gen-wheel","runtime":"1","entry":"app.jsx","aspect":"16:9","capabilities":["state.future.read"]}"#
    private static let newerManifest = #"{"app_id":"gen-wheel","runtime":"9","entry":"app.jsx","aspect":"16:9","capabilities":[]}"#

    // MARK: - Helpers

    private static let quietFace = InteractiveDraftRoomTimelineView.Face(subtitle: UntranslatedL10n.screenRoomInteractiveDraftVersion(1),
                                                                        accessibilityLabel: UntranslatedL10n.a11ySpiralAppPost("Where do we eat?"),
                                                                        offersRetry: false)

    /// Every start fails until Retry is offered.
    private func runOut() async {
        preview.start(Self.draft, viewerID: "@me:spiral.md", people: nil)
        for start in 1...(DraftPreview.retries + 1) {
            await shells.untilAsked(start)
            shells.answer(ready: false)
        }
        await settle()
        #expect(preview.offersRetry)
    }

    /// Lets the main actor's other tasks run, with no clock.
    private func settle() async {
        for _ in 0..<200 {
            await Task.yield()
        }
    }

    private static let draft = makeDraft(manifestJSON: #"{"app_id":"gen-wheel","runtime":"1","entry":"app.jsx","aspect":"16:9","capabilities":[]}"#)

    /// Rust's verdict on `draft`: it mounts.
    private static let verdict = SpiralAppDraftPacking(draft).verdict

    /// A draft of `manifestJSON` that packs to its own digest.
    private static func makeDraft(manifestJSON: String) -> SpiralAppDraft {
        let source = "export default () => null;"
        let packed = SpiralAppTestContainer.pack(manifestJSON: manifestJSON, entry: "app.jsx", source: source)
        return SpiralAppDraft(InteractiveDraftContent(body: "Where do we eat?", title: "Where do we eat?", aspect: "16:9",
                                                      source: .inline(manifestJson: manifestJSON, source: source, sha256: spiralPostDigest(packed: packed)),
                                                      version: 1, generatedByAgentId: nil, targetRoomId: nil))
    }
}

/// The shells the hosts wait for, each held until the test answers it.
private final class Shells {
    /// Hosts made: a host is taken as an instance is made, before its shell is asked for.
    var made = 0
    private(set) var asked = 0
    private(set) var lastHost: GatedHost?
    private var waiting: [CheckedContinuation<Bool, Never>] = []

    func ready(for host: GatedHost) async -> Bool {
        asked += 1
        lastHost = host
        return await withCheckedContinuation { waiting.append($0) }
    }

    /// Answers the oldest shell waiting.
    func answer(ready: Bool) {
        guard !waiting.isEmpty else {
            Issue.record("no shell is waiting")
            return
        }
        waiting.removeFirst().resume(returning: ready)
    }

    /// Returns once `count` shells have been asked for and one waits, letting the main actor's tasks run: no clock.
    func untilAsked(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<1000 where asked < count || waiting.isEmpty {
            await Task.yield()
        }
        if asked < count {
            Issue.record("only \(asked) shells were asked for, not \(count)", sourceLocation: sourceLocation)
        }
    }
}

/// A host whose shell is ready when `Shells` says so; otherwise it does everything but touch WebKit.
private final class GatedHost: SpiralAppHostProtocol {
    let containerView = UIView(frame: .zero)
    var onContentProcessDied: (@MainActor () -> Void)?
    var onActivation: (@MainActor () -> Void)?
    private let shells: Shells

    init(shells: Shells) {
        self.shells = shells
        shells.made += 1
    }

    func waitUntilReady() async throws {
        guard await shells.ready(for: self) else { throw SpiralAppHostError.shellUnavailable }
    }

    func bind(_ handler: @escaping SpiralAppMethodHandler) { }
    func mount(_ mount: SpiralAppMount) async throws { }
    func push(_ message: [String: Any]) async { }
    func unmount() async { }
    func destroy() { }

    func takeSnapshot(_ completion: @escaping (UIImage?) -> Void) {
        completion(nil)
    }

    func waitForPaint() async -> Bool {
        true
    }

    func waitForLayout(_ size: CGSize) async -> Bool {
        true
    }
}
