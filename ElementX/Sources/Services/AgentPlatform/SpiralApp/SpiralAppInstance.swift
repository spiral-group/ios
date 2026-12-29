//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007): one running app — a session bound to
// a host.
// AGENT-PLATFORM (plan item for 1.0.4, 2026-12-03): `catchUp` on a push from
// a re-read of history.
//
// This exists because the binding was a checklist and someone skipped a line.
// Starting an app is five steps: make a session, bind the bridge to it, forward
// its state into the running app, start it, mount the artifact. The harness did
// all five. The timeline did four — it never forwarded — so an action taken on
// another phone changed nothing on screen until the row was rebuilt and the app
// happened to read again. Measured between two simulators: the feed delivered,
// the session folded to `{"count":6}`, and the app went on showing 5.
//
// A checklist repeated at two call sites will be missed at one of them. The
// binding is therefore a type, and the forwarding is not something a caller can
// forget to ask for.
//
// What stays with the caller is what genuinely differs: which session, whether
// to pool, and what else to do when the state changes. `snapshots` is published
// for that, but nothing depends on anyone subscribing to it.
//

import Combine
import Foundation
import MatrixRustSDK
import UIKit

@MainActor
final class SpiralAppInstance {
    /// The view to place on screen. Exists from construction, so a row has
    /// something real to hold before the app has started.
    var containerView: UIView {
        host.containerView
    }

    /// Where the app is being shown: a row, or the full-screen viewer.
    ///
    /// The app is told, because the two differ in one thing it cannot see
    /// from inside a frame: a row never scrolls its own overflow (a swipe
    /// there belongs to the timeline), the viewer may. The bootstrap marks
    /// the document; the kit's `.s-scroll` and the SDK's `useViewport` read
    /// the mark.
    func setViewport(_ mode: SpiralAppViewportMode) {
        guard mode != viewportMode else { return }
        viewportMode = mode
        let host = host
        Task { await host.push(["kind": "viewport.changed", "mode": mode.rawValue]) }
    }

    private var viewportMode: SpiralAppViewportMode = .row

    /// `setViewport`, sent before this returns: what is asked of the page next
    /// runs after the app has heard it.
    func applyViewport(_ mode: SpiralAppViewportMode) async {
        guard mode != viewportMode else { return }
        viewportMode = mode
        await host.push(["kind": "viewport.changed", "mode": mode.rawValue])
    }

    /// Called when the running app asks for the whole screen (`ui.expand`).
    ///
    /// Owned by the row, because only it knows where "full screen" is. An
    /// instance with nobody listening simply does not grow, which is what a
    /// preview should do.
    var onExpandRequested: (() -> Void)? {
        get { session.onExpandRequested }
        set { session.onExpandRequested = newValue }
    }

    /// Called when the system kills this app's web content process. The app is
    /// gone at that point whatever the row still shows.
    var onContentProcessDied: (@MainActor () -> Void)? {
        get { host.onContentProcessDied }
        set { host.onContentProcessDied = newValue }
    }

    private var session: SpiralAppSessionProtocol
    private let pool: SpiralAppHostPool
    private var host: SpiralAppHostProtocol
    /// The reader's touches on this app's view (H2). Per instance, not per
    /// host: a pooled host's last touch belonged to somebody else's post.
    let activation: SpiralAppActivation
    private let touchRecorder: SpiralAppTouchRecorder
    /// What the app was granted at its mount, which the bridge checks every
    /// call against (posts crate P5): nothing before the mount.
    private var granted: [SpiralPostCapability] = []
    private var forwarding: AnyCancellable?
    private var membersForwarding: AnyCancellable?
    /// Whether this app has already been taken down.
    ///
    /// Stopping twice used to give the host back to the pool twice, and the
    /// pool would then hand ONE web view to TWO apps. Both showed it; each
    /// stole it from the other; whichever lost was a grey rectangle the reader
    /// was looking at. It is reachable in ordinary use: an eviction stops an
    /// app WHILE it is starting, and the start's own cleanup then stops it
    /// again. Measured 2026-09-15 — two posts trading one container back and
    /// forth twice a second.
    private var isStopped = false

    /// Bind a session to a host taken from the pool.
    ///
    /// The bridge is bound HERE, before anything can be mounted, because it
    /// must answer from this session and no other: an app may only ever see
    /// the state of the post it is mounted on. The host may have served
    /// another app a moment ago — that is the point of the pool — and it
    /// arrives unbound, answering `gone`, until this line.
    init(session: SpiralAppSessionProtocol,
         pool: SpiralAppHostPool,
         activation: SpiralAppActivation = SpiralAppActivation()) {
        self.session = session
        self.pool = pool
        self.activation = activation
        touchRecorder = SpiralAppTouchRecorder(activation: activation)
        host = pool.acquire()
        host.containerView.addGestureRecognizer(touchRecorder)
        // What VoiceOver and Switch Control activate on the post runs in the
        // web process and passes no recogniser: the host hears it instead.
        host.onActivation = { activation.recordReportedActivation() }
        // The frame's `userActivation` is dropped here on purpose: it is the
        // post's own word for whether the reader asked.
        // An instance that is gone answers as a gone session does: its post is
        // no longer mounted, which is not the same as a method it wasn't granted.
        host.bind { [weak self] method, args, _ in
            guard let self else { return SpiralAppInstance.unmountedReply() }
            return await answer(method: method, argsJSON: args)
        }

        // Subscribed before anything is mounted, deliberately. A push to an
        // unmounted host is dropped harmlessly, whereas subscribing after the
        // mount would leave a window between the app's own first read and this
        // subscription in which someone else's action could be lost for good.
        //
        // Only what was vouched for: the SDK takes any push as the state, so
        // the empty fold of a read still running would draw an untouched post.
        //
        // A state folded by a re-read of the post's history carries
        // `catchUp: true`, and a live one no such field: the SDK takes the
        // first as its base, so the post neither animates nor plays a sound for
        // moves made before its reader was looking (plan item for 1.0.4,
        // shell README § Pushes).
        forwarding = session.snapshotPublisher
            .filter(\.readiness.isVouched)
            .sink { [weak host] snapshot in
                Task {
                    var push: [String: Any] = ["kind": "state.changed",
                                               "state": snapshot.state,
                                               "seq": snapshot.seq]
                    if snapshot.catchUp {
                        push["catchUp"] = true
                    }
                    await host?.push(push)
                }
            }
        // The people too (§ 5.67): someone who joins while the post is
        // mounted is a player at once, not on the next mount.
        membersForwarding = session.membersPublisher
            .sink { [weak host] payload in
                Task {
                    // `data` is exactly what `members.basic.read` answers,
                    // so the SDK reads both with one parser.
                    await host?.push(["kind": "members.changed", "data": payload])
                }
            }
    }

    func takeSnapshot(_ completion: @escaping (UIImage?) -> Void) {
        host.takeSnapshot(completion)
    }

    func waitForPaint() async -> Bool {
        await host.waitForPaint()
    }

    func waitForLayout(_ size: CGSize) async -> Bool {
        await host.waitForLayout(size)
    }

    /// How starting an app ended.
    ///
    /// Two failures that used to be one `false`, and the difference decides
    /// whether the reader ever sees the app. An INTERRUPTED start is not the
    /// artifact's fault — its slot was taken, or the page churned under the
    /// call — so the post deserves another turn. A REFUSED one is a shell
    /// that never came or a mount that failed, which a fresh host may cure.
    ///
    /// Measured 2026-09-16: two posts ended their day on an interrupted start
    /// and never tried again, so they sat on screen as cards while everything
    /// around them ran.
    enum Outcome {
        case started
        case interrupted
        case refused
        /// The app ran, but the post's state could not be read, so there is
        /// nothing true for it to show.
        case unreadable
        /// The artifact needs a newer runtime than this build carries: the
        /// card asks for an update, and no retry will change that.
        case needsNewerApp
    }

    /// The bridge, as bound to this instance's host: every call checked
    /// against what this mount was granted (posts crate P5), nothing before
    /// the mount.
    private func answer(method: String, argsJSON: String) async -> String {
        await session.answer(method: method, argsJSON: argsJSON, granted: granted, activation: activation)
    }

    /// What a call to an app that is no longer mounted gets.
    nonisolated static func unmountedReply() -> String {
        spiralPostBridgeFailure(code: .gone, message: "this app is no longer mounted")
    }

    /// Run the artifact. The session is its owner's to start.
    /// - Parameters:
    ///   - judged: a fetched post's event runtime, or a preview, whose manifest stands for its event.
    ///   - title: the post's title, which the shell names its page by for a screen reader; nil for none.
    func start(_ artifact: SpiralAppArtifact, judged: SpiralAppJudged, instanceID: String, title: String? = nil) async -> Outcome {
        // AGENT-PLATFORM (1.0.5, `fix/1.0.5-post-reader-in-rust`): Rust's verdict decides the runtime, the manifest's
        // required fields and the all-or-nothing grant (`spiralPostMountVerdict`), as on Android. The registry asks it
        // before it takes a host (`SpiralAppHostRegistry.mayMount`); here it is what the mount is built from.
        let granted: [SpiralPostCapability]
        let runtime: String
        switch artifact.mountVerdict(judged) {
        case .mount(let capabilities, let mountRuntime):
            granted = capabilities
            runtime = mountRuntime
        case .needsNewerApp:
            MXLog.info("[SpiralApp] \(instanceID) needs a newer app than this build")
            return .needsNewerApp
        case .refused(let reason):
            // Refused whole rather than granted in part: an app expecting something it will not get is better not
            // started than started half-working, inside a frame whose console reaches nobody.
            MXLog.error("[SpiralApp] \(instanceID) is not run here: \(reason)")
            return .refused
        }

        self.granted = granted
        do {
            try await host.waitUntilReady()
            // A cold shell is a long wait, and a stop during it has given the
            // host back: mounting now would run this app on the next one's.
            guard !isStopped else { return .interrupted }
            try await host.mount(SpiralAppMount(instanceID: instanceID,
                                                artifact: artifact,
                                                capabilities: granted.map { spiralPostCapabilityName(capability: $0) },
                                                runtime: runtime,
                                                viewerID: session.context["userId"] as? String ?? "",
                                                title: title))
            // The read has been going on all this while, and usually got here
            // first. The shell asked for it (with the roster and the clock) as
            // the frame loaded and handed it over in `spiral-init`, so the
            // app's first render already has it
            // (1.0.4; spiral-app-shell README § The handshake). A verdict
            // later than the shell's budget leaves the app starting from `{}`,
            // and the row's cover stays on until it is in.
            return await session.hasReadableState() ? .started : .unreadable
        } catch {
            MXLog.error("[SpiralApp] could not mount \(instanceID): \(error)")
            return SpiralAppInstance.isInterrupted(error) ? .interrupted : .refused
        }
    }

    /// Whether this failure says "someone else took the slot" rather than
    /// "this app will not run".
    ///
    /// Both arrive as a `WKError` carrying a JavaScript message, so the text is
    /// what there is to read. Brittle, and named here once so it is brittle in
    /// exactly one place.
    private static func isInterrupted(_ error: Error) -> Bool {
        if case SpiralAppHostError.unmountedWhileWaiting = error { return true }
        let description = String(describing: error)
        return description.contains(SpiralAppShellContract.abandoned)
            || description.contains("no longer reachable")
    }

    /// Take the app down and give the host back. The session is its owner's,
    /// and outlives this.
    ///
    /// The host is not destroyed: the pool unbinds it and keeps its shell warm
    /// for the next app. Whether it is actually kept is the pool's call.
    @discardableResult
    func stop() async -> SpiralAppUnmount {
        guard !isStopped else { return .answered }
        letGoOfSession()
        return await pool.release(host)
    }

    /// Like `stop`, but the host is destroyed rather than given back.
    ///
    /// For a host whose web content process the system has killed: there is
    /// no shell left in it to keep warm, and parking it would hand the next
    /// app a web view that will never paint.
    func discard() async {
        guard !isStopped else { return }
        letGoOfSession()
        host.destroy()
    }

    /// The session goes on after this app, and the host may serve another
    /// post's: nothing of one may reach the other.
    private func letGoOfSession() {
        isStopped = true
        forwarding = nil
        membersForwarding = nil
        session.onExpandRequested = nil
        host.onActivation = nil
        host.containerView.removeGestureRecognizer(touchRecorder)
    }
}

/// How a post is presented, as the app is told (`viewport.changed`).
enum SpiralAppViewportMode: String {
    /// A chat bubble: small, fixed, never scrolls.
    case row
    /// The full-screen viewer: the app may scroll its own overflow.
    case expanded
}
