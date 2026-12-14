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

    @StateObject private var preview = DraftPreview()
    /// Bumped when the full-screen viewer closes: the row's box adopts the
    /// container again. The viewer's box took it; the row's never left the
    /// window, so nothing else would ask (6.11 A1).
    @State private var reclaimCount = 0
    /// The room whose people the running preview was given (`startPreview`), and whether the card is on screen: the
    /// live post read after the card appeared may move it to another room (1.0.4, spiral.21).
    @State private var previewRoomID: String?
    @State private var isOnScreen = false

    var body: some View {
        // Worked out once per draw: checking the digest packs the draft and hashes it, up to 2 MB.
        let refusal = timelineItem.draft.publishRefusal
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
                                   isLoading: preview.instance != nil && !preview.isReady,
                                   cardTitle: timelineItem.draft.title,
                                   cardSubtitle: UntranslatedL10n.screenRoomInteractiveDraftVersion(Int(timelineItem.draft.version)),
                                   accessibilityLabel: UntranslatedL10n.a11ySpiralAppPost(timelineItem.draft.title),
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

                publishButton(refusal: refusal)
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
                    .disabled(refusal != nil || rowContext.draftOffer.isChecking)
                    .opacity(refusal != nil || rowContext.draftOffer.isChecking ? 0.5 : 1)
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
            startPreview()
            // AGENT-PLATFORM (1.0.4, spiral.21): the thread's first card reads its live post, before any tap.
            context?.send(viewAction: .spiralDraftCardAppeared(itemID: timelineItem.id))
        }
        // The read's answer may move the publish, and so the preview's people, to the live post's room.
        .onChange(of: rowContext.draftOffer) { restartPreviewIfItsRoomMoved() }
        // A preview that failed to come up is tried again — a bounded number
        // of times, not for ever (§ 5.80).
        .onChange(of: preview.failures) { _, failures in
            if failures <= DraftPreview.retries { startPreview() }
        }
        .onDisappear {
            isOnScreen = false
            preview.stop()
        }
    }

    private func startPreview() {
        guard runsPreview else { return }
        let draft = timelineItem.draft
        let resolver = context?.viewState.spiralMembersResolver
        // The people of the room this draft will actually land in, decided as
        // the publish decides it (Rust's `spiralPostPublishDestination`): the
        // live post's room when it updates one, else the room a new post goes
        // into — a draft's own target only when a local agent sent it.
        let landsIn = previewLandsIn
        previewRoomID = landsIn
        preview.start(draft, viewerID: context?.viewState.ownUserID ?? "") {
            await resolver?(landsIn) ?? ["members": []]
        }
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
    private func publishButton(refusal: String?) -> some View {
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
        .disabled(refusal != nil || rowContext.draftOffer.isChecking)
        .opacity(refusal != nil ? 0.5 : 1)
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
    /// A pool of one, so the preview's host is its own and goes with it.
    private let pool: SpiralAppHostPool
    private var running: Task<Void, Never>?

    init(makeHost: @escaping @MainActor () -> SpiralAppHostProtocol = { SpiralAppWebViewHost() }) {
        pool = SpiralAppHostPool(makeHost: makeHost)
    }

    func start(_ draft: SpiralAppDraft, viewerID: String, members: (() async -> [String: Any])? = nil) {
        guard let artifact = draft.artifact else { return }
        start(artifact, viewerID: viewerID, title: draft.title, members: members)
    }

    /// The same preview over any verified artifact — the catalogue's running
    /// post and the layout lab mount through here. `title` names the shell's
    /// page for a screen reader; every caller says which, so none forgets it.
    func start(_ artifact: SpiralAppArtifact, viewerID: String, title: String?, members: (() async -> [String: Any])? = nil) {
        guard instance == nil else { return }

        let session = SpiralAppPreviewSession(userID: viewerID,
                                              loadMembers: members ?? { ["members": []] })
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
            let started = await instance.start(artifact, instanceID: "draft-preview", title: title) == .started
            // A process that died during the start has already failed this instance.
            guard !Task.isCancelled, self?.instance === instance else { return }
            if started {
                self?.isReady = true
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
        let pool = pool
        Task {
            await failed.discard()
            pool.drain()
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
