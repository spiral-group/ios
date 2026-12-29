//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0063): system Picture in Picture for native video
// calls — attempt 2. Attempt 1 (`3c1f68444`, reverted) died of twelve
// lifecycle defects; the constraints it proved are recorded in
// `docs/project/DESIGNS/native-call-pip.md` and every structural choice
// below cites the defect it answers.
//
// The floating window shows the REMOTE party. AGENT-PLATFORM (1.0.5): our
// camera keeps sending while the window shows outside the app, because the
// transport builds the camera itself and turns on multitasking camera
// access before its capture first runs (it can't be gained after the
// session started — AVCaptureSession.h — which is why attempt 2 paused it,
// Option C); where it can't run there, the camera pauses as before
// (`NativeCallVisibility`).

import AVKit
import Combine
import SwiftUI

enum NativeCallPictureInPictureAction {
    /// The floating window took over; the full screen should step aside.
    case started
    /// The user tapped the window's restore affordance: bring the call
    /// screen back. This is the ONLY signal that expands the screen — a
    /// window closed with ✕ (or a failed start) must not resurrect a call
    /// screen the user dismissed (attempt-1 C6).
    case restoreRequested
    /// AGENT-PLATFORM (1.0.5): `isWindowShowing` changed; the call's visibility (and our camera) follows it.
    case windowShowingChanged
}

/// Owns the system PiP session for one call screen.
@MainActor
final class NativeCallPictureInPictureController: NSObject {
    /// What the floating window should show. `source` nil means "no remote
    /// picture right now": the card is all there is.
    struct Content: Equatable {
        var source: NativeCallVideoSource?
        var card: NativeCallWindowCard.Content
    }

    private let actionsSubject: PassthroughSubject<NativeCallPictureInPictureAction, Never> = .init()
    var actions: AnyPublisher<NativeCallPictureInPictureAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }

    private weak var renderer: NativeCallVideoRendering?
    private var controller: AVPictureInPictureController?
    private let contentViewController = AVPictureInPictureVideoCallViewController()
    /// The view AVKit animates from and, more importantly, the one it
    /// consults when the app goes to the background to decide whether to
    /// auto-start. It is OWNED here, not by SwiftUI: the call screen's
    /// tree is rebuilt on every overlay transition and a SwiftUI-owned
    /// anchor died before AVKit looked at it (`activeVideoCallSourceView`
    /// is weak), so the automatic start silently never happened — the
    /// minimal Block E smoke on 2026-09-14, `anchor … window nil` on every
    /// rebind. The SwiftUI side merely mounts this same view.
    let anchorView: UIView = {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }()

    /// What the window shows, or would. Kept through a call with every camera off: the window may be up, or on its way.
    private var desiredContent: Content?
    private let mediaProvider: MediaProviderProtocol?
    private weak var levels: NativeCallVoiceLevelReading?
    /// AGENT-PLATFORM (1.0.5): somebody's camera is on, so the call may open the window (a video affordance, by the operator's
    /// decision). A window that is up stays when the last camera goes off, and shows who the call is with.
    private var isOffered = false

    /// AGENT-PLATFORM (1.0.5): what is physically in the window right now: the card for as long as the window is up, and the
    /// picture over it. So the window is never empty, not before a picture's first frame either, and going back to the card
    /// takes nothing that would have to be drawn outside the app.
    ///
    /// The card's controller is retained deliberately: handing out its view without keeping it is the classic dead-view bug
    /// (attempt-1 S3).
    private var installedCard: NativeCallWindowCardController?
    private var installedPicture: (source: NativeCallVideoSource, view: UIView)?
    /// The picture's frames come. Before the first, and where they stop, the card is what one sees.
    private var isPictureDrawing = false {
        didSet { updateCard() }
    }

    /// The window opens from a screen that showed the picture, which is only being drawn again: the card waits this long for
    /// its first frame, so it doesn't blink up between the two.
    private let cardDelay: Duration
    @CancellableTask private var cardDelayTask: Task<Void, Never>? {
        didSet { updateCard() }
    }

    /// AGENT-PLATFORM (1.0.5): nobody sees a locked phone's window, so its card rests.
    var isPhoneLocked = false {
        didSet { updateCard() }
    }

    private var loggedContent: String?

    /// AGENT-PLATFORM (1.0.5): what is in the window; for tests.
    var shown: (card: NativeCallWindowCard.Content?, source: NativeCallVideoSource?) {
        (installedCard?.content, installedPicture?.source)
    }

    /// The card is what one sees: its time and its Aura run; for tests.
    var isCardSeen: Bool {
        installedCard?.isShowing ?? false
    }

    /// Content exists only between `willStart` and `didStop` (attempt-1
    /// C8): an installed sample-buffer view renders every frame all call
    /// long otherwise — a second full render path on the codepath the
    /// thermal work of the same day was trimming.
    private(set) var isActive = false {
        didSet {
            // Also of a window that was asked for: outside the app only one that is up counts.
            if isActive != oldValue { actionsSubject.send(.windowShowingChanged) }
        }
    }

    /// AGENT-PLATFORM (1.0.5): `start()` asked for the window and AVKit hasn't answered yet. Counted as showing, so a
    /// minimise into the window doesn't pause the camera for the moment the window takes to open.
    private var isWindowRequested = false {
        didSet {
            if isWindowRequested != oldValue, !isActive { actionsSubject.send(.windowShowingChanged) }
            if !isWindowRequested { windowRequestTimeoutTask = nil }
        }
    }

    /// AVKit answers a start with `willStart` or `failedToStart`; if neither comes, the request is given up after this,
    /// so the call isn't counted as seen in a window that never opened.
    private let windowRequestTimeout: Duration
    @CancellableTask private var windowRequestTimeoutTask: Task<Void, Never>?

    /// The floating window is up, or asked for and on its way: the call can be seen in it (`NativeCallVisibility`).
    var isWindowShowing: Bool {
        isActive || isWindowRequested
    }

    /// Once the call is over this object is inert: a `makeUIView` landing
    /// between `invalidate()` and the view tree unmounting must not
    /// resurrect a controller (with auto-start armed) bound to a dead call
    /// (critic-2 N3).
    private var isInvalidated = false

    /// How many hosted cards the window currently owns — lets a test
    /// see an install/uninstall without a view hierarchy.
    var contentChildCount: Int {
        contentViewController.children.count
    }

    init(renderer: NativeCallVideoRendering?,
         mediaProvider: MediaProviderProtocol? = nil,
         levels: NativeCallVoiceLevelReading? = nil,
         windowRequestTimeout: Duration = .seconds(3),
         cardDelay: Duration = .milliseconds(250)) {
        self.renderer = renderer
        self.mediaProvider = mediaProvider
        self.levels = levels
        self.windowRequestTimeout = windowRequestTimeout
        self.cardDelay = cardDelay
        super.init()

        // Portrait phone camera frames (the capture is 720p, framed
        // 720×1280 in portrait). AVKit shapes the window from this size
        // for the video-call content source; it is not inferred from
        // frames (attempt-1 C7 had it backwards, in both number and
        // comment).
        contentViewController.preferredContentSize = CGSize(width: 720, height: 1280)
    }

    /// Creates the PiP session bound to the owned anchor. Idempotent: the
    /// SwiftUI mount point calls this whenever its tree is rebuilt, and the
    /// controller must NOT be recreated (a fresh controller re-arms
    /// auto-start against a source AVKit has not laid out yet).
    func attach() {
        guard !isInvalidated, controller == nil else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            MXLog.info("Picture in Picture is unsupported on this device")
            return
        }
        MXLog.info("Picture in Picture controller CREATE; anchor \(Self.describe(anchorView))")

        let source = AVPictureInPictureController.ContentSource(activeVideoCallSourceView: anchorView,
                                                                contentViewController: contentViewController)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        // The Telegram behaviour the operator asked for: swiping home during
        // a video call starts PiP by itself, with no button to find.
        controller.canStartPictureInPictureAutomaticallyFromInline = isOffered
        self.controller = controller
        // AVKit's readiness is the one fact the device smoke needs when
        // auto-start silently does nothing.
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { controller, _ in
            let possible = controller.isPictureInPicturePossible
            Task { @MainActor in
                MXLog.info("Picture in Picture possible: \(possible)")
            }
        }
    }

    private var possibleObservation: NSKeyValueObservation?

    /// AGENT-PLATFORM (1.0.5): the anchor stays mounted from then on: the last camera going off doesn't pull it from under a
    /// window that is up.
    var isAttached: Bool {
        controller != nil
    }

    private static func describe(_ view: UIView) -> String {
        "frame \(view.frame.integral) window \(view.window == nil ? "nil" : "set") superview \(view.superview == nil ? "nil" : "set") hidden \(view.isHidden)"
    }

    /// AGENT-PLATFORM (1.0.5): what the call looks like now, after every change of it, straight from the view model: SwiftUI
    /// tells nothing about a screen that is out of sight, and outside the app the window is all there is.
    ///
    /// While the window is up, a change (stage swap, camera toggle, the track finally resolving) is drawn; while it is down,
    /// this is just bookkeeping for the next `willStart`.
    func setContent(_ content: Content, isVideoCall: Bool) {
        guard !isInvalidated else { return }
        desiredContent = content
        if isOffered != isVideoCall {
            isOffered = isVideoCall
            controller?.canStartPictureInPictureAutomaticallyFromInline = isVideoCall
            MXLog.info("The call has \(isVideoCall ? "a" : "no") camera on; the floating window is \(isWindowShowing ? "up" : "down")")
        }
        refreshInstalledContentIfNeeded()
    }

    /// Stops the floating window because the full call screen is coming
    /// back by a route that is NOT the window's own restore button — the
    /// call bar tap, a same-room re-entry. Without this the screen and the
    /// window showed the same call twice (critic-2 N1).
    func stopForFullScreenReturn() {
        controller?.stopPictureInPicture()
    }

    /// Starts PiP explicitly — the notification-navigation path and the
    /// call's own minimise (1.0.5), where the app stays foreground but the
    /// call screen must get out of the way. Does nothing when the window
    /// can't open or the call isn't a video call: the bar is the answer then.
    func start() {
        guard let controller,
              Self.minimisesToWindow(hasVideoContent: isOffered,
                                     isPossible: controller.isPictureInPicturePossible,
                                     isShowing: isWindowShowing || controller.isPictureInPictureActive) else {
            return
        }
        markWindowRequested()
        controller.startPictureInPicture()
    }

    /// The window was asked for (internal so tests can drive it without AVKit).
    func markWindowRequested() {
        isWindowRequested = true
        windowRequestTimeoutTask = Task { [weak self, windowRequestTimeout] in
            try? await Task.sleep(for: windowRequestTimeout)
            guard !Task.isCancelled, let self, isWindowRequested else { return }
            MXLog.warning("Picture in Picture didn't answer the start; the window counts as closed")
            isWindowRequested = false
        }
    }

    /// AGENT-PLATFORM (1.0.5): a minimise goes to the floating window only for a live video call (the window has
    /// something to show) when AVKit can open it and it isn't up already. Otherwise the call goes to the bar.
    static func minimisesToWindow(hasVideoContent: Bool, isPossible: Bool, isShowing: Bool) -> Bool {
        hasVideoContent && isPossible && !isShowing
    }

    /// Tears the session down when the call ends.
    ///
    /// `stopPictureInPicture()` is called UNCONDITIONALLY (not guarded on
    /// `isPictureInPictureActive`): a call that ends during the start
    /// transition — peer hangs up as the user swipes home — is not
    /// "active" yet, and skipping the stop there orphans the window
    /// (attempt-1 C9). Nil-ing `contentSource` is AVKit's documented
    /// end-of-call contract (`AVPictureInPictureController_VideoCallSupport.h:28`).
    func invalidate() {
        isInvalidated = true
        controller?.stopPictureInPicture()
        // The card stays in a window that is still closing, at rest: the call's time is over. It goes with this object.
        uninstallPicture()
        installedCard?.view.isHidden = false
        installedCard?.isShowing = false
        if !isActive { uninstallCard() }
        isWindowRequested = false
        isActive = false
        controller?.contentSource = nil
        controller?.delegate = nil
        possibleObservation = nil
        controller = nil
        desiredContent = nil
    }

    // MARK: - Window lifecycle (internal so tests can drive it without AVKit)

    func handleWillStart() {
        guard !isInvalidated else { return }
        isActive = true
        isWindowRequested = false
        refreshInstalledContentIfNeeded()
        guard installedPicture != nil, !isPictureDrawing else { return }
        cardDelayTask = Task { [weak self, cardDelay] in
            try? await Task.sleep(for: cardDelay)
            guard !Task.isCancelled else { return }
            self?.cardDelayTask = nil
        }
    }

    func handleDidStop() {
        cardDelayTask = nil
        isWindowRequested = false
        isActive = false
        uninstallPicture()
        uninstallCard()
        loggedContent = nil
    }

    // MARK: - Content

    /// Draws what isn't drawn yet. The picture is looked for each time, not only when what is asked for changes: a track that
    /// lands after the window opened, or goes, is met here (attempt-1 C5).
    private func refreshInstalledContentIfNeeded() {
        guard isActive, let desiredContent else { return }
        if let installedCard {
            installedCard.show(desiredContent.card)
        } else {
            installCard(desiredContent.card)
        }

        let source = desiredContent.source.flatMap { renderer?.canRenderPictureInPictureVideo(for: $0) == true ? $0 : nil }
        if source != installedPicture?.source {
            uninstallPicture()
            if let source, let view = renderer?.pictureInPictureVideoView(for: source, onDrawingChange: { [weak self] in self?.isPictureDrawing = $0 }) {
                installedPicture = (source, view)
                fill(with: view)
            }
        }

        updateCard()

        // Never whose: a source names a person and a device.
        let shown = installedPicture != nil ? "a picture" : desiredContent.source == nil ? "the card: nobody else's camera is on" : "the card: the picture isn't here yet"
        guard shown != loggedContent else { return }
        loggedContent = shown
        MXLog.info("The floating window shows \(shown)")
    }

    /// The card's time and its Aura run only while it is seen.
    private func updateCard() {
        guard !isInvalidated, let installedCard else { return }
        let isWaitingForPicture = cardDelayTask != nil && installedPicture != nil && !isPictureDrawing
        installedCard.view.isHidden = isWaitingForPicture
        installedCard.isShowing = !isPhoneLocked && !isWaitingForPicture && !(installedPicture != nil && isPictureDrawing)
    }

    private func installCard(_ content: NativeCallWindowCard.Content) {
        let card = NativeCallWindowCardController(content: content, mediaProvider: mediaProvider, levels: levels)
        contentViewController.addChild(card)
        installedCard = card
        fill(with: card.view)
        contentViewController.view.sendSubviewToBack(card.view)
        card.didMove(toParent: contentViewController)
    }

    private func fill(with content: UIView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        contentViewController.view.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: contentViewController.view.topAnchor),
            content.bottomAnchor.constraint(equalTo: contentViewController.view.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: contentViewController.view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: contentViewController.view.trailingAnchor)
        ])
    }

    private func uninstallCard() {
        guard let card = installedCard else { return }
        card.isShowing = false
        card.willMove(toParent: nil)
        card.view.removeFromSuperview()
        card.removeFromParent()
        installedCard = nil
    }

    private func uninstallPicture() {
        guard let view = installedPicture?.view else { return }
        // Deregister from the track before the view goes (attempt-1
        // C10): the SDK only releases the renderer when the track is
        // reassigned, never on deallocation.
        renderer?.tearDownPictureInPictureVideoView(view)
        view.removeFromSuperview()
        installedPicture = nil
        isPictureDrawing = false
    }
}

// MARK: - AVPictureInPictureControllerDelegate

// Every method is `nonisolated` with an explicit hop: AVKit does not
// document its delegate queue, and under this target's MainActor default
// isolation an off-main callback into an isolated method TRAPS rather than
// races.
extension NativeCallPictureInPictureController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.handleWillStart()
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        MXLog.info("Picture in Picture started")
        Task { @MainActor in
            self.actionsSubject.send(.started)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        // Deliberately NOT a "go full screen" signal: the window stopping
        // can mean the user closed it with ✕, wanting neither the window
        // nor the screen (attempt-1 C6). The call stays behind the in-app
        // bar; only `restoreRequested` expands.
        MXLog.info("Picture in Picture stopped")
        Task { @MainActor in
            self.handleDidStop()
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        // A failure to start must not touch the UI at all — force-expanding
        // a call the user had minimized because PiP could not start was
        // attempt-1 C6's worst case.
        MXLog.error("Picture in Picture failed to start: \(error)")
        Task { @MainActor in
            self.handleDidStop()
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in
            self.actionsSubject.send(.restoreRequested)
        }
        // Answered on AVKit's own thread: the handler is not Sendable, so it
        // cannot ride into the actor hop — and the restore animation not
        // waiting for our remount is acknowledged cosmetic debt (critic-2
        // N5), not a correctness edge.
        completionHandler(true)
    }
}

// MARK: - The stage anchor

/// Mounts the controller-owned anchor into the call screen's tree.
///
/// A `UIViewRepresentable` because the call screen is SwiftUI and AVKit
/// needs a real `UIView` in the window. The view itself belongs to the
/// controller so that it outlives every SwiftUI rebuild; this wrapper
/// only parents it. Re-parenting a view that is already in a superview
/// is fine — UIKit moves it.
struct NativeCallPictureInPictureAnchor: UIViewRepresentable {
    let controller: NativeCallPictureInPictureController

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.isUserInteractionEnabled = false
        host.backgroundColor = .clear
        mount(in: host)
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        mount(in: uiView)
    }

    func mount(in host: UIView) {
        let anchor = controller.anchorView
        if anchor.superview !== host {
            anchor.removeFromSuperview()
            anchor.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(anchor)
            NSLayoutConstraint.activate([
                anchor.topAnchor.constraint(equalTo: host.topAnchor),
                anchor.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                anchor.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                anchor.trailingAnchor.constraint(equalTo: host.trailingAnchor)
            ])
        }
        controller.attach()
    }
}
