//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, step 6): a generated Interactive Post the
// owner has not published, as a row in their DM thread with the agent.
//
// Three things, in a bubble: a LIVE preview of the code (the same runtime
// the post will run in, on a preview session with nothing behind it — § 7.7
// exists for exactly this), the source to read, and "Send". Send
// posts `com.spiral.app` into THIS room as the owner; forwarding takes it
// anywhere else, which is the flow the operator chose (notebook § 5.35).
//
// The preview is not shared and not pooled: one host per draft row, built
// when the row appears and torn down when it goes. Drafts are few and live
// in one thread, so the pool's economy does not apply, and a preview that
// shared a host with a real post would be a post that could not run.
//

import Compound
import MatrixRustSDK
import SwiftUI

struct InteractiveDraftRoomTimelineView: View {
    @Environment(\.timelineContext) private var context
    @Environment(\.timelineRowContext) private var rowContext // AGENT-PLATFORM (Brief 0083, question 359)
    let timelineItem: InteractiveDraftRoomTimelineItem
    /// Off only where no web view can start: a preview or a snapshot of a draft that packs to its digest.
    var runsPreview = true

    @StateObject private var preview: DraftPreview
    /// Bumped when the full-screen viewer closes: the row's box adopts the
    /// container again. The viewer's box took it; the row's never left the
    /// window, so nothing else would ask (6.11 A1).
    @State private var reclaimCount = 0
    /// The room whose people the running preview was given (`startPreview`), and whether the card is on screen: the
    /// live post read after the card appeared may move it to another room (1.0.4, spiral.21).
    @State private var previewRoomID: String?
    @State private var isOnScreen = false

    /// `preview`: the row's own, one per row; a snapshot passes one whose starts already ran out.
    init(timelineItem: InteractiveDraftRoomTimelineItem, runsPreview: Bool = true, preview: @autoclosure @escaping () -> DraftPreview = DraftPreview()) {
        self.timelineItem = timelineItem
        self.runsPreview = runsPreview
        _preview = StateObject(wrappedValue: preview())
    }

    var body: some View {
        // AGENT-PLATFORM (1.0.5, `fix/1.0.5-post-reader-in-rust`): packed, opened and judged once per draft, not per
        // draw: the row's preview keeps Rust's answer (up to 2 MiB packed and hashed twice, and the mount verdict) for
        // the line, Send, the card's face and the preview. At once, on the first draw, so the card never changes its
        // line, Send or Retry under the reader.
        // AGENT-PLATFORM (1.0.5, posts in clear): a draft that isn't to be opened neither previews nor goes; sent in the
        // clear it says so, while the room's encryption isn't known it waits as a loading card.
        // AGENT-PLATFORM (1.0.5, large posts): a draft whose code is a file waits for it at its size, Send off; one that
        // couldn't be read now says so with Retry.
        let opening = self.opening
        let packing = preview.packing(of: timelineItem.draft)
        let refusal = opening == .sentInClear ? UntranslatedL10n.screenPostNotOpenedUnencrypted : packing.publishRefusal
        let mayPublish = refusal == nil && packing.artifact != nil && opening == .opens
        let face = Self.face(of: timelineItem.draft, opening: opening, previewOffersRetry: preview.offersRetry, verdict: packing.verdict,
                             isFileUnavailable: packing.isUnavailable)
        return TimelineStyler(timelineItem: timelineItem) {
            // A poll's layout: the content, then ONE primary action across
            // the bubble ("End poll"). The post is drawn by the very view
            // the room uses, so what the owner sees is what the room will
            // show after Publish. Everything else — the code, the version —
            // is secondary and lives in the item menu and under the bubble,
            // not beside the primary action (HIG: one primary per object).
            VStack(spacing: 8) {
                SpiralAppPostFrame(aspectRatio: timelineItem.draft.displayAspectRatio,
                                   isReady: preview.isReady,
                                   isLoading: opening == .roomNotKnown || (opening == .opens && packing.isReading)
                                       || (preview.instance != nil && !preview.isReady),
                                   cardTitle: timelineItem.draft.title,
                                   cardSubtitle: face.subtitle,
                                   accessibilityLabel: face.accessibilityLabel,
                                   onRetry: face.offersRetry ? { retry(isFileUnavailable: packing.isUnavailable) } : nil,
                                   isRefused: opening == .sentInClear,
                                   isChatCard: true,
                                   onExpandedDismissed: {
                                       preview.setViewport(.row)
                                       reclaimCount += 1
                                   },
                                   expandRequests: preview.expandRequests) {
                    previewSurface { context?.send(viewAction: .displayTimelineItemMenu(itemID: timelineItem.id)) }
                } expanded: {
                    SpiralAppExpandedView(title: timelineItem.draft.title,
                                          author: SpiralAppViewerAuthor(timelineItem.sender),
                                          mediaProvider: context?.mediaProvider) {
                        previewSurface()
                            .onAppear { preview.setViewport(.expanded) }
                    }
                }

                publishButton(refusal: refusal, mayPublish: mayPublish)
                    .padding(.horizontal, 8)
                    .padding(.bottom, rowContext.draftOffer.offersPublishAsNew ? 0 : 8)
                
                // A thread whose post is out there updates it; starting over
                // is the second choice, and says so (§ 5.55). When the post
                // couldn't be checked, it is the way on beside Retry (1.0.4,
                // spiral.21): never «Send», which could post a second one.
                // While Retry reads it stays, off, so the card keeps its height.
                if rowContext.draftOffer.offersPublishAsNew {
                    Button(UntranslatedL10n.screenRoomInteractivePostPublishNew) {
                        context?.send(viewAction: .publishInteractiveDraftAsNew(itemID: timelineItem.id))
                    }
                    .font(.compound.bodyMDSemibold)
                    .foregroundColor(.compound.textActionPrimary)
                    .disabled(!mayPublish || rowContext.draftOffer.isChecking)
                    .opacity(!mayPublish || rowContext.draftOffer.isChecking ? 0.5 : 1)
                    .accessibilityValue(refusal ?? "")
                    .padding(.bottom, 8)
                }
            }
        }
        // The version, as quiet text where reactions hang; a refused digest
        // or a post too large to open says so here, in red.
        .environment(\.timelineItemAccessory, AnyView(versionLine(refusal: refusal)))
        .onAppear {
            isOnScreen = true
            readFile()
            startPreview()
            // AGENT-PLATFORM (1.0.4, spiral.21): the thread's first card reads its live post, before any tap.
            context?.send(viewAction: .spiralDraftCardAppeared(itemID: timelineItem.id))
        }
        // The live post, once read or published from here, may move the preview's people to another room.
        .onChange(of: rowContext.draftLivePostRoomID) { restartPreviewIfItsRoomMoved() }
        .onDisappear {
            isOnScreen = false
            preview.stop()
            preview.startAgain = nil // AGENT-PLATFORM (1.0.5): it holds this row
        }
        // AGENT-PLATFORM (1.0.5, large posts): the draft changed in place (an edit replaced its code): its new file is
        // read, or the card would wait on the old one's read for good.
        .onChange(of: timelineItem.draft) {
            if isOnScreen {
                preview.stop()
                readFile()
                startPreview()
            }
        }
        // AGENT-PLATFORM (1.0.5, large posts): the draft's file was read: its preview starts.
        .onChange(of: preview.fileReads) {
            if isOnScreen { startPreview() }
        }
        // AGENT-PLATFORM (1.0.5, posts in clear): the answer turned: a preview starts once it opens (on screen only),
        // stops once refused.
        .onChange(of: opening) { _, opening in
            if opening != .opens {
                preview.stop()
            } else if isOnScreen {
                readFile()
                startPreview()
            }
        }
    }

    /// What the card says, and whether it offers Retry.
    struct Face: Equatable {
        let subtitle: String
        let accessibilityLabel: String
        let offersRetry: Bool
    }

    /// AGENT-PLATFORM (1.0.5): a preview whose own starts ran out says so, as a post's card does, with Retry; it used
    /// to stay a card with nothing to say and no way on. Only a draft that opens: one that won't (sent in the clear,
    /// its room not known yet) has its own reason and nothing to retry. `verdict` is Rust's mount verdict on the draft
    /// (`SpiralAppDraftPacking`, nil when it doesn't pack), read with the first draw, as a post's card reads its runtime
    /// (`fix/1.0.5-post-reader-in-rust`): a newer runtime asks for an update with no Retry. Retry is offered only when
    /// it can act, once the preview's starts ran out (a refused draft's run out at its first start), as Android's
    /// `SpiralDraftFace`.
    /// AGENT-PLATFORM (1.0.5, large posts): a draft whose file couldn't be read now says so, in a post card's words,
    /// with Retry (`isFileUnavailable`).
    static func face(of draft: SpiralAppDraft, opening: SpiralPostOpening, previewOffersRetry: Bool, verdict: SpiralPostMountVerdict?,
                     isFileUnavailable: Bool = false) -> Face {
        if opening == .opens, isFileUnavailable {
            let line = UntranslatedL10n.screenPostTryAgainLater
            return Face(subtitle: line, accessibilityLabel: UntranslatedL10n.a11ySpiralAppPost("\(draft.title), \(line)"), offersRetry: true)
        }
        if opening == .opens, verdict == .needsNewerApp {
            let line = UntranslatedL10n.spiralAppNeedsUpdate
            return Face(subtitle: line, accessibilityLabel: UntranslatedL10n.a11ySpiralAppPost("\(draft.title), \(line)"), offersRetry: false)
        }
        guard opening == .opens, previewOffersRetry else {
            return Face(subtitle: UntranslatedL10n.screenRoomInteractiveDraftVersion(Int(draft.version)),
                        accessibilityLabel: UntranslatedL10n.a11ySpiralAppPost(draft.title),
                        offersRetry: false)
        }
        let line = UntranslatedL10n.screenPostFailedToStart
        return Face(subtitle: line, accessibilityLabel: UntranslatedL10n.a11ySpiralAppPost("\(draft.title), \(line)"), offersRetry: true)
    }

    /// Rust's answer for this draft in this room, now (1.0.5).
    private var opening: SpiralPostOpening {
        context?.viewState.postOpening(cameInClear: timelineItem.cameInClear) ?? .roomNotKnown
    }

    /// AGENT-PLATFORM (1.0.5, large posts): a draft whose code is a file reads it, once it is to be opened.
    private func readFile() {
        guard opening == .opens else { return }
        preview.read(timelineItem.draft, from: context?.viewState.spiralDraftFiles)
    }

    /// Retry: the draft's file read again, or the preview started again.
    private func retry(isFileUnavailable: Bool) {
        if isFileUnavailable {
            preview.read(timelineItem.draft, from: context?.viewState.spiralDraftFiles)
        } else {
            preview.retry()
        }
    }

    private func startPreview() {
        guard runsPreview, opening == .opens else { return } // AGENT-PLATFORM (1.0.5)
        // The people of the room this draft will actually land in, decided as
        // the publish decides it (Rust's `spiralPostPublishDestination`): the
        // live post's room when it updates one, else the room a new post goes
        // into — a draft's own target only when a local agent sent it.
        let landsIn = previewLandsIn
        previewRoomID = landsIn
        // AGENT-PLATFORM (1.0.5): after a failure the preview starts itself again through here, a bounded number of
        // times (§ 5.80), and once from Retry; let go of on disappearing.
        preview.startAgain = { startPreview() }
        preview.start(timelineItem.draft,
                      viewerID: context?.viewState.ownUserID ?? "",
                      people: context?.viewState.spiralPreviewPeopleResolver?(landsIn))
    }

    private var previewLandsIn: String? {
        context?.viewState.spiralDraftPreviewRoomID(draftTargetRoomID: timelineItem.draft.targetRoomID,
                                                    draftSender: timelineItem.sender.id)
    }

    /// A running preview given another room's people than the publish now goes to starts again, on the same host.
    private func restartPreviewIfItsRoomMoved() {
        guard runsPreview, preview.instance != nil, previewLandsIn != previewRoomID else { return }
        Task {
            await preview.stopAndWait(keepingHost: true)
            guard isOnScreen else {
                preview.dropKeptHost()
                return
            }
            startPreview()
        }
    }

    /// Send — the poll's "End poll": a capsule across the bubble. In a
    /// thread whose post is live, it updates that post instead. `refusal`:
    /// why it can't go — a digest this client can't reproduce, or a post past
    /// what readers open (1.0.4: refused up front, not after the tap).
    ///
    /// AGENT-PLATFORM (1.0.4, spiral.21): «Send» first reads the thread's live
    /// post from the server, and the capsule says it is checking meanwhile, at
    /// the same size; a failed read turns it into Retry.
    private func publishButton(refusal: String?, mayPublish: Bool) -> some View {
        Button {
            if let action = rowContext.draftOffer.primaryViewAction(itemID: timelineItem.id) {
                context?.send(viewAction: action)
            }
        } label: {
            publishLabel
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .font(.compound.bodyLGSemibold)
                .foregroundColor(.compound.textOnSolidPrimary)
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background {
                    Capsule()
                        .foregroundColor(.compound.bgActionPrimaryRest)
                }
        }
        // Off, not hidden, when the post can't go: the card keeps its shape and the line under it says why.
        .disabled(!mayPublish || rowContext.draftOffer.isChecking)
        .opacity(mayPublish ? 1 : 0.5) // Checking keeps it bright: the capsule says so.
        .accessibilityLabel(publishAccessibilityLabel)
        // VoiceOver says why the dimmed button won't go, as the line under the bubble does.
        .accessibilityValue(refusal ?? (rowContext.draftOffer == .couldNotCheck ? UntranslatedL10n.screenRoomInteractiveDraftLivePostUnknown : ""))
    }

    @ViewBuilder
    private var publishLabel: some View {
        switch rowContext.draftOffer {
        case .checking, .rechecking:
            Label {
                Text(UntranslatedL10n.screenRoomInteractiveDraftChecking)
            } icon: {
                ProgressView()
                    .tint(.compound.textOnSolidPrimary)
            }
        case .couldNotCheck:
            Label(L10n.actionRetry, icon: \.restart)
        case .send, .update:
            Label(publishTitle, icon: \.send)
        }
    }

    /// «Update the post» in a live post's thread, else «Send», as short as the catalogue's (question 412, A1): the
    /// chat it goes to is VoiceOver's to say.
    private var publishTitle: String {
        rowContext.draftOffer == .update ? UntranslatedL10n.screenRoomInteractivePostUpdate : L10n.actionSend
    }

    private var publishAccessibilityLabel: String {
        switch rowContext.draftOffer {
        case .checking, .rechecking:
            return UntranslatedL10n.screenRoomInteractiveDraftChecking
        case .couldNotCheck:
            return L10n.actionRetry
        case .update:
            return publishTitle
        case .send:
            guard let publishRoomName = rowContext.publishRoomName else { return publishTitle }
            return UntranslatedL10n.a11yInteractivePostSendToChat(publishRoomName)
        }
    }

    /// The version, or in red why the draft can't go, or that its thread's live post couldn't be checked.
    private func versionLine(refusal: String?) -> some View {
        let unchecked = rowContext.draftOffer == .couldNotCheck ? UntranslatedL10n.screenRoomInteractiveDraftLivePostUnknown : nil
        let warning = refusal ?? unchecked
        return Text(warning ?? UntranslatedL10n.screenRoomInteractiveDraftVersion(Int(timelineItem.draft.version)))
            .font(.compound.bodyXS)
            .foregroundColor(warning != nil ? .compound.textCriticalPrimary : .compound.textSecondary)
            .chatBackgroundChip() // AGENT-PLATFORM (Brief 0083, question 359): 2.49:1 in red and 3.91:1 in grey on the picture without it
            .padding(.top, 6)
    }

    /// `onLongPress` is the row's menu; nil in the full-screen viewer, which has none.
    @ViewBuilder
    private func previewSurface(onLongPress: (() -> Void)? = nil) -> some View {
        if let instance = preview.instance {
            DraftPreviewSurface(container: instance.containerView, reclaimCount: reclaimCount, onLongPress: onLongPress)
        } else {
            Color.clear
        }
    }
}

/// One live preview: a host of its own, a session with nothing behind it.
@MainActor
final class DraftPreview: ObservableObject {
    @Published private(set) var instance: SpiralAppInstance?
    @Published private(set) var isReady = false
    /// How many times this preview has failed to come up — a start that did
    /// not start, or a content process the system killed. The preview then
    /// lets go of the instance and counts, so a caller that still wants it can
    /// start it again, a bounded number of times (§ 5.80). It used to keep
    /// the dead instance, which made `start` a no-op: the card stayed a
    /// picture until the screen was left.
    @Published private(set) var failures = 0
    /// Bumped when the running app asks for the whole screen (`ui.expand`): whoever shows the preview opens its viewer.
    @Published private(set) var expandRequests = 0
    /// How many failures a caller should start again after.
    static let retries = 2
    /// AGENT-PLATFORM (1.0.5): failures since the preview last started; a start that works sets it back to 0, as the
    /// post registry does. `failures` keeps counting them all (the catalogue's own budget reads it).
    @Published private(set) var failuresInARow = 0
    /// A draft row's way to start this preview again, with the people of where it would land now. Set, the preview
    /// calls it after a failure up to `retries` times in a row, and once from `retry()`.
    var startAgain: (@MainActor () -> Void)?

    /// AGENT-PLATFORM (1.0.5): the starts ran out and nothing runs: the card says it couldn't start and offers Retry.
    /// A start under way, after a reappearance or Retry, says nothing of the failures before it.
    var offersRetry: Bool {
        failuresInARow > Self.retries && instance == nil && !needsNewerApp
    }
    /// AGENT-PLATFORM (1.0.5, `fix/1.0.5-post-reader-in-rust`): Rust's mount verdict on the artifact last started says
    /// a newer app plays it (Android's `needsNewerApp`): nothing starts it again by itself, and no Retry. Decided anew
    /// by every start, so the catalogue's and the lab's shared preview runs the next artifact.
    @Published private(set) var needsNewerApp = false
    /// AGENT-PLATFORM (1.0.5, large posts): bumped whenever the file of the draft this row shows moves on (read, or
    /// failed), so the row starts its preview once there is something to run.
    @Published private(set) var fileReads = 0
    /// Where the file of `fileDraft` stands; nil before its first read and for a draft whose code is in its event.
    private var fileRead: SpiralAppDraftFiles.Read?
    private var fileDraft: SpiralAppDraft?
    private var reading: Task<Void, Never>?
    /// The last draft this row packed, at which of its file's reads, and Rust's answer for it (`packing(of:)`).
    private var packed: (draft: SpiralAppDraft, fileReads: Int, packing: SpiralAppDraftPacking)?
    /// Rust's pack, open and verdict of a draft; another only in tests, which count the packs.
    private let pack: (SpiralAppDraft, SpiralAppDraftFiles.Read?) -> SpiralAppDraftPacking
    /// A pool of one, so the preview's host is its own and goes with it.
    private let pool: SpiralAppHostPool
    private var running: Task<Void, Never>?

    /// `failuresInARow`: starts already failed, for a snapshot of a row whose starts ran out.
    init(failuresInARow: Int = 0,
         makeHost: @escaping @MainActor () -> SpiralAppHostProtocol = { SpiralAppWebViewHost() },
         pack: @escaping (SpiralAppDraft, SpiralAppDraftFiles.Read?) -> SpiralAppDraftPacking = SpiralAppDraftPacking.init) {
        self.failuresInARow = failuresInARow
        self.pack = pack
        failures = failuresInARow
        pool = SpiralAppHostPool(makeHost: makeHost)
    }

    /// Retry, while `offersRetry`: one more start. If it fails too, Retry is offered again; nothing starts by itself.
    func retry() {
        guard offersRetry else { return }
        startAgain?()
    }

    func start(_ draft: SpiralAppDraft, viewerID: String, people: SpiralAppPreviewPeople?) {
        guard let artifact = packing(of: draft).artifact else { return }
        start(artifact, viewerID: viewerID, title: draft.title, people: people)
    }

    /// Rust's pack and open of `draft`, worked out once per draft and kept for the card's line, Send and the preview
    /// (1.0.5, `fix/1.0.5-post-reader-in-rust`): packing it per draw cost up to 2 MiB and two hashes a frame. A draft
    /// whose code is a file is worked out again each time its read moves on.
    func packing(of draft: SpiralAppDraft) -> SpiralAppDraftPacking {
        let read = fileDraft == draft ? fileRead : nil
        if let packed, packed.draft == draft, packed.fileReads == fileReads { return packed.packing }
        let packing = pack(draft, read)
        packed = (draft, fileReads, packing)
        return packing
    }

    /// AGENT-PLATFORM (1.0.5, large posts): read the file of a draft whose code is one, unless it is read or on its way.
    /// A read that failed for now is read again; one refused for good isn't, as the same file gives the same answer.
    func read(_ draft: SpiralAppDraft, from files: SpiralAppDraftFiles?) {
        guard case .file(let fileJSON) = draft.code, let files else { return }
        if fileDraft == draft, let fileRead, fileRead != .failed(.unavailable) { return }
        fileDraft = draft
        moveFileRead(to: .reading)
        reading?.cancel()
        reading = Task { [weak self] in
            let result = await files.packed(fileJSON: fileJSON, sha256: draft.sha256)
            guard !Task.isCancelled, let self, fileDraft == draft else { return }
            switch result {
            case .success(let packed): moveFileRead(to: .read(packed))
            case .failure(let failure): moveFileRead(to: .failed(failure))
            }
        }
    }

    private func moveFileRead(to read: SpiralAppDraftFiles.Read) {
        fileRead = read
        fileReads += 1
    }

    /// The same preview over any verified artifact — the catalogue's running
    /// post and the layout lab mount through here. `title` names the shell's
    /// page for a screen reader; every caller says which, so none forgets it.
    func start(_ artifact: SpiralAppArtifact, viewerID: String, title: String?, people: SpiralAppPreviewPeople? = nil) {
        guard instance == nil else { return }
        // AGENT-PLATFORM (1.0.5, `fix/1.0.5-post-reader-in-rust`): Rust's verdict before a host, as the registry's
        // `mayMount`. A preview has no event: its manifest stands for one. Refused, its starts run out at once (the
        // same bytes give the same answer) and Retry asks once more; a newer runtime asks for an update.
        let verdict = artifact.mountVerdict(.preview)
        needsNewerApp = verdict == .needsNewerApp
        switch verdict {
        case .mount:
            break
        case .needsNewerApp:
            MXLog.info("[SpiralApp] a preview needs a newer app")
            return
        case .refused(let reason):
            MXLog.info("[SpiralApp] a preview is refused: \(reason)")
            failures += 1
            failuresInARow = Self.retries + 1
            return
        }

        let session = SpiralAppPreviewSession(userID: viewerID, people: people)
        let instance = SpiralAppInstance(session: session, pool: pool)
        self.instance = instance
        instance.onExpandRequested = { [weak self] in
            self?.expandRequests += 1
        }
        // The system reclaims web views nobody is looking at; a preview whose
        // process died is a blank box, not a preview.
        instance.onContentProcessDied = { [weak self, weak instance] in
            guard let instance else { return }
            MXLog.info("[SpiralApp] a preview lost its content process")
            self?.fail(instance)
        }

        running = Task { [weak self] in
            let started = await instance.start(artifact, judged: .preview, instanceID: "draft-preview", title: title) == .started
            // A process that died during the start has already failed this instance.
            guard !Task.isCancelled, self?.instance === instance else { return }
            if started {
                self?.isReady = true
                self?.failuresInARow = 0 // AGENT-PLATFORM (1.0.5)
            } else {
                MXLog.error("[SpiralApp] the draft preview refused to start")
                self?.fail(instance)
            }
        }
    }

    /// Let go of an instance that will not show anything, so the next
    /// `start` builds a fresh one.
    private func fail(_ failed: SpiralAppInstance) {
        guard instance === failed else { return }
        instance = nil
        isReady = false
        failures += 1
        failuresInARow += 1
        let pool = pool
        Task {
            await failed.discard()
            pool.drain()
        }
        // A preview that failed to come up is tried again — a bounded number of times, not for ever (§ 5.80).
        if failuresInARow <= Self.retries {
            startAgain?()
        }
    }

    /// Tell the app where it is being shown (see `SpiralAppInstance.setViewport`).
    func setViewport(_ mode: SpiralAppViewportMode) {
        instance?.setViewport(mode)
    }

    func stop() {
        running?.cancel()
        let instance = instance
        let pool = pool
        self.instance = nil
        isReady = false
        Task {
            await instance?.stop()
            pool.drain()
        }
    }

    /// `stop`, and only return once the host is back in the pool — for a
    /// caller that mounts the next artifact straight after (the lab). A caller
    /// that is about to take the host again keeps it, shell warm.
    func stopAndWait(keepingHost: Bool = false) async {
        running?.cancel()
        let instance = instance
        self.instance = nil
        isReady = false
        await instance?.stop()
        if !keepingHost {
            pool.drain()
        }
    }

    /// Destroy the host a `stopAndWait(keepingHost: true)` kept, for a caller
    /// that found it has no next artifact after all.
    func dropKeptHost() {
        pool.drain()
    }

    /// A picture of what the app shows now, nil when there is nothing to take.
    func takeSnapshot() async -> UIImage? {
        guard let instance else { return nil }
        return await withCheckedContinuation { continuation in
            instance.takeSnapshot { continuation.resume(returning: $0) }
        }
    }
}

struct DraftPreviewSurface: UIViewRepresentable {
    let container: UIView
    var reclaimCount = 0
    var onLongPress: (() -> Void)?

    func makeUIView(context: Context) -> DraftPreviewBox {
        let box = DraftPreviewBox()
        box.backgroundColor = .clear
        box.container = container
        box.onLongPress = onLongPress
        return box
    }

    func updateUIView(_ uiView: DraftPreviewBox, context: Context) {
        uiView.container = container
        uiView.onLongPress = onLongPress
        if context.coordinator.reclaimCount != reclaimCount {
            context.coordinator.reclaimCount = reclaimCount
            uiView.reclaim()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var reclaimCount = 0
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: DraftPreviewBox, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
}

/// The view that shows the preview's container — and takes it only once it
/// is itself in a window.
///
/// The timeline sizes a row in a hosting view that is never on screen, so
/// `makeUIView` runs TWICE per row and the second, invisible box would take
/// the container from the first: the app then mounted into a detached view,
/// the host's wait-for-window gave up, and the card stayed blank until the
/// room was re-entered (2026-09-17, the first two drafts). Adopting on
/// `didMoveToWindow` puts it in the box the reader is looking at, whichever
/// order the boxes were made in, and a recycled cell takes it the same way.
final class DraftPreviewBox: UIView {
    var container: UIView? {
        didSet {
            guard container !== oldValue else { return }
            if window != nil { adopt() }
        }
    }

    /// A held finger on the preview opens the row's menu, as on a post (§ 5.66): the web view takes every touch, and
    /// the strip under the draft that used to answer is gone. Beside WebKit's recognisers, never instead of them.
    var onLongPress: (() -> Void)? {
        didSet {
            guard onLongPress != nil, longPress == nil else { return }
            let recogniser = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress))
            recogniser.minimumPressDuration = 0.5
            recogniser.allowableMovement = 10
            recogniser.cancelsTouchesInView = false
            recogniser.delegate = self
            addGestureRecognizer(recogniser)
            longPress = recogniser
        }
    }

    private var longPress: UILongPressGestureRecognizer?

    @objc private func handleLongPress(_ recogniser: UILongPressGestureRecognizer) {
        guard recogniser.state == .began else { return }
        cancelTouchesInside() // As on a post (1.0.5).
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        onLongPress?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { adopt() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        container?.frame = bounds
    }

    /// Take the container back while in a window (the full-screen viewer had it).
    func reclaim() {
        if window != nil { adopt() }
    }

    private func adopt() {
        guard let container, container.superview !== self else { return }
        container.removeFromSuperview()
        container.translatesAutoresizingMaskIntoConstraints = true
        container.frame = bounds
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(container)
    }
}

extension DraftPreviewBox: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}
