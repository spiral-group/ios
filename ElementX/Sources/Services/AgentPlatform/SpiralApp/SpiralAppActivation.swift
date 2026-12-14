//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (security pass 2, posts H2): whether the reader asked.
//
// A post is somebody else's code running as the reader. A ping pushes people
// as the reader and `ui.expand` takes the reader's screen — and both used to
// need nothing but the post's own say-so: the frame reports
// `userActivation`, and a frame can say what it likes. So the host looks for
// itself. A touch on the post's own view is recorded natively, and those two
// need one in the last few seconds. Without one a write still goes, and its
// ping reaches only whoever it answers (decision 235): games answer for the
// reader, keyboards never touch the container, and «your move» still has to
// reach the mover. The write bucket bounds them all.
// AGENT-PLATFORM (1.0.4, lane CD, SDK spiral.14): the buckets are the crate's
// (`spiralPostWriteBucket`), one rule for both apps.
// AGENT-PLATFORM (1.0.4, posts crate P6, SDK spiral.22): the rules are the
// crate's too (`SpiralPostTouches`: the 5 s window, one expand per touch, the
// floor at the viewer's close, the haptics bucket). What stays here is the
// clock and the recogniser that sees the touches.
// AGENT-PLATFORM (1.0.4, 2026-12-09): an assistive action on a live post is a
// touch. A key the post holds the keyboard for (a hardware keyboard, Full
// Keyboard Access) reaches the recogniser as a `UIPress`. VoiceOver's and
// Switch Control's activation runs inside WebKit's web process as a trusted
// click and never reaches the recogniser: a listener of ours in the host
// world reports it, and `SpiralAppActivationRelay` records the touch. The
// trust boundary for those is the web process (operator, 2026-12-09, «Так,
// робимо (C)»).
//

import MatrixRustSDK
import UIKit.UIGestureRecognizerSubclass
import WebKit

/// The reader's touches on this post, as the host saw them, asked of the
/// crate's `SpiralPostTouches` on this app's clock.
@MainActor
final class SpiralAppActivation {
    private let now: () -> TimeInterval
    /// One per post instance, so a pooled view's last touch never counts for
    /// the next post.
    private let touches = SpiralPostTouches()
    /// When the recorder last took a touch back for a scroll.
    private var revokedAt: TimeInterval?

    /// - Parameter now: seconds on `SpiralAppClock`, the one clock a post hands Rust (spiral.25: it counts
    ///   sleep). The touch is stamped when the recogniser sees it. Injected so a test can move it.
    init(now: @escaping () -> TimeInterval = { SpiralAppClock.now() }) {
        self.now = now
    }

    func recordTouch() {
        touches.record(atS: now())
    }

    /// How long after a scroll's revoke the web process's report of the same finger is refused.
    static let scrollGrace: TimeInterval = 1

    /// An activation the web process reported (`SpiralAppActivationRelay`):
    /// a touch, unless the recorder took a touch back for a scroll within
    /// `scrollGrace`. A finger that scrolled the timeline lifts with a trusted
    /// `touchend` in the post, and its report arrives after the revoke. This is
    /// the second layer: the post decides when the report arrives, so the
    /// listener sends no `touchend` of a touch that moved, nor a stale one
    /// (`SpiralAppContentWorld.activationScript`).
    func recordReportedActivation() {
        if let revokedAt, now() - revokedAt < Self.scrollGrace { return }
        recordTouch()
    }

    /// A touch that turned out to be the timeline scrolling, not the post.
    func revokeTouch() {
        revokedAt = now()
        touches.revoke()
    }

    /// Whether the reader touched the post recently: what a write made now carries.
    var isRecent: Bool {
        touches.isRecent(atS: now())
    }

    /// Take the screen once for a recent touch; the next expand needs a new one.
    func consumeForExpand() -> Bool {
        touches.consumeForExpand(atS: now())
    }

    /// The viewer closed: nothing touched before now may open it again.
    func viewerDismissed() {
        touches.viewerClosed(atS: now())
    }

    /// `ui.haptic`: feel, not data, so not behind the touch — an opponent's
    /// move may buzz — but never a buzz that does not stop.
    func allowsHaptic() -> Bool {
        touches.allowsHaptic(atS: now())
    }
}

/// Records touches on a post's view without taking part in them.
///
/// Never recognises, never cancels, never delays, and is never prevented:
/// the web view's own recognisers and the timeline's see exactly what they
/// saw before it existed.
final class SpiralAppTouchRecorder: UIGestureRecognizer {
    private let activation: SpiralAppActivation

    init(activation: SpiralAppActivation) {
        self.activation = activation
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        activation.recordTouch()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        noteUnlessScrolling()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        noteUnlessScrolling()
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    /// A key pressed while the post's web view holds the keyboard (a hardware keyboard's, or Full Keyboard
    /// Access's) is a touch (2026-12-09): UIKit hands it to this recogniser as a `UIPress`, which no page can make.
    /// Keys reach it only while the web view is first responder; a post's own `focus()` didn't take that from the
    /// composer, even after the reader had typed in the post (measured live, 2026-12-09). A press with no `key` —
    /// a controller's d-pad shares the arrows' types — is no touch.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard presses.contains(where: { $0.key != nil }) else { return }
        activation.recordTouch()
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        state = .failed
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        state = .failed
    }

    /// A plain recogniser takes no press type: UIKit asks it about a key, then keeps the key from it. So it takes
    /// each keyboard key as the key arrives, by the type UIKit gives it, and never a remote's or a controller's
    /// button (a press with no `key`), even one whose type an arrow key already taught it.
    override func shouldReceive(_ event: UIEvent) -> Bool {
        if let presses = event as? UIPressesEvent {
            let pressedKeys = presses.allPresses.filter { $0.key != nil }
            guard !pressedKeys.isEmpty else { return false }
            let keys = Set(pressedKeys.map { NSNumber(value: $0.type.rawValue) })
            let missing = keys.subtracting(allowedPressTypes)
            if !missing.isEmpty {
                allowedPressTypes += missing.sorted { $0.intValue < $1.intValue }
            }
        }
        return super.shouldReceive(event)
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    /// A finger that lands on a post and scrolls the timeline touched the
    /// timeline, not the post: the touch it began with is taken back.
    private func noteUnlessScrolling() {
        var ancestor = view?.superview
        var scrolling = false
        while let current = ancestor, !scrolling {
            scrolling = (current as? UIScrollView)?.isDragging == true
            ancestor = current.superview
        }
        if scrolling {
            activation.revokeTouch()
        } else {
            activation.recordTouch()
        }
    }
}

/// Hears the activations WebKit runs inside the web process — VoiceOver's
/// double-tap, Switch Control's tap — which reach no recogniser of this app,
/// and hands each on as a touch (operator, 2026-12-09, option C).
///
/// The listener (`SpiralAppContentWorld.activationScript`) runs in the host
/// world of every frame and sends a constant for a trusted click, `touchend`,
/// or Enter or Space. What this trusts is the web process's own `isTrusted`: the
/// trust boundary for these touches is the web process, not this app
/// (operator, 2026-12-09). A post can't make a trusted event, can't reach the
/// host world and has no handler of this name in its own world. A message
/// from any other world or any other web view is refused, the body is never
/// read, and pings closer than `minimumInterval` count once.
final class SpiralAppActivationRelay: NSObject, WKScriptMessageHandler {
    static let handlerName = "spiralAppActivation"
    /// The listener's own spacing, held here too on this app's clock.
    static let minimumInterval: TimeInterval = 0.25

    /// The only web view whose pings count: set once it exists, cleared when its host is destroyed.
    weak var webView: WKWebView?
    /// Told once per counted ping.
    var onActivation: (@MainActor () -> Void)?

    private let now: () -> TimeInterval
    private var lastCounted: TimeInterval?

    /// - Parameter now: seconds on `SpiralAppClock`; injected so a test can move it.
    init(now: @escaping () -> TimeInterval = { SpiralAppClock.now() }) {
        self.now = now
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        receive(from: message.world, in: message.webView)
    }

    /// All a ping says is where it came from. Refused while the timeline is
    /// dragged: the finger that scrolls it may lift with a `touchend` in the post.
    func receive(from world: WKContentWorld, in sender: WKWebView?) {
        guard world == SpiralAppContentWorld.host, let webView, sender === webView, !Self.isDragged(webView) else { return }
        let time = now()
        if let lastCounted, time - lastCounted < Self.minimumInterval { return }
        lastCounted = time
        onActivation?()
    }

    private static func isDragged(_ view: UIView) -> Bool {
        var ancestor = view.superview
        while let current = ancestor {
            if (current as? UIScrollView)?.isDragging == true { return true }
            ancestor = current.superview
        }
        return false
    }
}
