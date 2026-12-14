//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (security pass 2, posts H2 · M2 · L3): what a post may do in
// the reader's name, and how often.
//
// A post's code used to write, ping and take the whole screen on its own
// word that the reader had asked. These pin the native answer: a touch the
// host saw itself, recently, and buckets that let a tap's burst through and
// a flood not.
// AGENT-PLATFORM (1.0.4, posts crate P6): the touch rules and whom a write
// pushes are Rust's (`SpiralPostTouches`, `writeSummary`), held by the shared
// vectors (`SpiralPostTouchesVectorsTests`). These pin that the app hands Rust
// its clock and its writes on the way, through the session.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import SwiftUI
import Testing
import UIKit
import WebKit

extension SpiralAppActivation {
    /// A reader who has just touched the post.
    static func touched() -> SpiralAppActivation {
        let activation = SpiralAppActivation()
        activation.recordTouch()
        return activation
    }
}

/// A key, or a button, as UIKit hands it to a recogniser.
private final class Press: UIPress {
    private nonisolated let pressType: Int
    private nonisolated(unsafe) let pressKey: UIKey?

    nonisolated init(type: Int, key: UIKey?) {
        pressType = type
        pressKey = key
        super.init()
    }

    nonisolated override init() {
        pressType = 0
        pressKey = nil
        super.init()
    }

    nonisolated override var type: UIPress.PressType { UIPress.PressType(rawValue: pressType) ?? .select }
    nonisolated override var key: UIKey? { pressKey }
}

/// The event that carries it.
private final class Presses: UIPressesEvent {
    private let presses: Set<UIPress>

    init(_ presses: Set<UIPress>) {
        self.presses = presses
        super.init()
    }

    override var allPresses: Set<UIPress> { presses }
}

@MainActor
struct SpiralAppActivationTests {
    /// A clock a test moves by hand.
    private final class Clock {
        var now: TimeInterval = 1000
    }

    private static func activation(_ clock: Clock) -> SpiralAppActivation {
        SpiralAppActivation { clock.now }
    }

    private static let write = SpiralAppCapability.stateSharedWrite.rawValue
    private nonisolated static let increment = Data(#"{"op":{"incr":{"path":["n"],"by":1}}}"#.utf8)

    // MARK: - The touch

    @Test
    func noTouchIsNoActivation() {
        #expect(Self.activation(Clock()).isRecent == false)
    }

    /// The crate's window, 5 s, on the app's clock.
    @Test
    func aTouchCountsForTheWindowAndNoLonger() {
        let clock = Clock()
        let activation = Self.activation(clock)

        activation.recordTouch()
        clock.now += 5
        #expect(activation.isRecent)

        clock.now += 0.01
        #expect(activation.isRecent == false)
    }

    // MARK: - Keys (2026-12-09: an assistive action on a live post is a touch)

    /// A key pressed while the post has the keyboard — a hardware keyboard's
    /// key, or Full Keyboard Access's Space on a control inside it — reaches
    /// the recogniser on the post's own view as a `UIPress`, which a page
    /// cannot make.
    @Test
    func aKeyPressedOnThePostIsATouch() {
        let activation = Self.activation(Clock())
        let recorder = SpiralAppTouchRecorder(activation: activation)

        let key = Press(type: 2027, key: UIKey())

        recorder.pressesBegan([key], with: Presses([key]))

        #expect(activation.isRecent)
    }

    /// A controller's d-pad shares its press types with a keyboard's arrows.
    /// After an arrow key taught the recorder its type, a d-pad press of the
    /// same type is still no key: not taken, and no touch.
    @Test
    func aDPadAfterAnArrowKeyIsNotTaken() {
        let activation = Self.activation(Clock())
        let recorder = SpiralAppTouchRecorder(activation: activation)
        let arrow = Press(type: UIPress.PressType.upArrow.rawValue, key: UIKey())
        let dPad = Press(type: UIPress.PressType.upArrow.rawValue, key: nil)

        #expect(recorder.shouldReceive(Presses([arrow])))
        #expect(recorder.shouldReceive(Presses([dPad])) == false)
        recorder.pressesBegan([dPad], with: Presses([dPad]))

        #expect(activation.isRecent == false)
    }

    /// Like a touch, a key never takes part. What this test checks: the
    /// recorder never recognises a press, never delays or cancels what the
    /// web view gets, and never prevents another recogniser.
    ///
    /// What it does NOT check: that `pressesEnded` ends the press with
    /// `.failed`. UIKit applies a recogniser's `state` only while it delivers
    /// an event, so no test can see it (measured 2026-12-09: even a
    /// `UITapGestureRecognizer` in a window stays `.possible` when `.failed`
    /// is set directly). Only the live run on the simulator covers it: keys
    /// typed into a post's field kept reaching the field.
    @Test
    func aKeyOnThePostIsNeverTakenFromIt() {
        let recorder = SpiralAppTouchRecorder(activation: Self.activation(Clock()))
        let other = UITapGestureRecognizer()

        recorder.pressesBegan([], with: UIPressesEvent())
        recorder.pressesEnded([], with: UIPressesEvent())

        #expect(recorder.state == .possible)
        #expect(recorder.cancelsTouchesInView == false)
        #expect(recorder.delaysTouchesBegan == false)
        #expect(recorder.delaysTouchesEnded == false)
        #expect(recorder.canPrevent(other) == false)
        #expect(recorder.canBePrevented(by: other) == false)
    }

    /// A plain recogniser takes no press type, so UIKit asked it about the
    /// post's keys and then kept them from it. It takes a keyboard's key, as
    /// the key arrives: what UIKit calls its type is its own business.
    @Test
    func theRecorderTakesTheKeyboardsKeys() {
        let recorder = SpiralAppTouchRecorder(activation: Self.activation(Clock()))
        let key = Press(type: 2027, key: UIKey())

        #expect(recorder.shouldReceive(Presses([key])))

        #expect(recorder.allowedPressTypes.map(\.intValue) == [2027])
    }

    /// A remote's or a game controller's button is not a key on the post.
    @Test
    func theRecorderTakesNoButtonThatIsNotAKey() {
        let recorder = SpiralAppTouchRecorder(activation: Self.activation(Clock()))

        _ = recorder.shouldReceive(Presses([Press(type: UIPress.PressType.select.rawValue, key: nil)]))

        #expect(recorder.allowedPressTypes.isEmpty)
    }

    @Test
    func aTouchThatScrolledTheTimelineIsTakenBack() {
        let activation = Self.activation(Clock())
        activation.recordTouch()

        activation.revokeTouch()

        #expect(activation.isRecent == false)
    }

    // MARK: - Activations the web process runs (2026-12-09, option C)

    /// Counts what the relay hands on.
    private final class Pings {
        var count = 0
    }

    private static func relay(_ clock: Clock, for webView: WKWebView, _ pings: Pings) -> SpiralAppActivationRelay {
        let relay = SpiralAppActivationRelay { clock.now }
        relay.webView = webView
        relay.onActivation = { pings.count += 1 }
        return relay
    }

    /// VoiceOver's double-tap and Switch Control's tap run in WebKit's web
    /// process and reach no recogniser here. The listener in the host world
    /// of this host's own web view reports them, and that is a touch.
    @Test
    func aPingFromTheListenerIsATouch() {
        let clock = Clock()
        let activation = Self.activation(clock)
        let webView = WKWebView()
        let relay = SpiralAppActivationRelay { clock.now }
        relay.webView = webView
        relay.onActivation = { activation.recordTouch() }

        relay.receive(from: SpiralAppContentWorld.host, in: webView)

        #expect(activation.isRecent)
    }

    /// The page's world, any other world, another host's web view, no web
    /// view, or a host already destroyed: never a touch.
    @Test
    func aPingFromAnywhereElseIsRefused() {
        let clock = Clock()
        let pings = Pings()
        let webView = WKWebView()
        let relay = Self.relay(clock, for: webView, pings)
        let elsewhere: [(WKContentWorld, WKWebView?)] = [(.page, webView),
                                                         (.defaultClient, webView),
                                                         (WKContentWorld.world(name: "spiral-app-elsewhere"), webView),
                                                         (SpiralAppContentWorld.host, WKWebView()),
                                                         (SpiralAppContentWorld.host, nil)]

        for (world, sender) in elsewhere {
            clock.now += 1
            relay.receive(from: world, in: sender)
        }
        relay.webView = nil
        clock.now += 1
        relay.receive(from: SpiralAppContentWorld.host, in: webView)

        #expect(pings.count == 0)
    }

    /// A finger that scrolled the timeline lifts with a `touchend` the web
    /// process reports: while the timeline is dragged, a ping is no touch.
    @Test
    func aPingWhileTheTimelineIsDraggedIsRefused() {
        let clock = Clock()
        let pings = Pings()
        let webView = WKWebView()
        let relay = Self.relay(clock, for: webView, pings)
        let timeline = DraggingScrollView()
        let row = UIView()
        timeline.addSubview(row)
        row.addSubview(webView)

        relay.receive(from: SpiralAppContentWorld.host, in: webView)
        #expect(pings.count == 0)

        webView.removeFromSuperview()
        clock.now += 1
        relay.receive(from: SpiralAppContentWorld.host, in: webView)
        #expect(pings.count == 1)
    }

    /// The report of a finger the recorder took back for a scroll may come
    /// just after the drag ended: it doesn't put the touch back.
    ///
    /// After `scrollGrace` a report counts again, and must: a VoiceOver
    /// activation has no native touch for the host to weigh it against. That
    /// is the host's honest limit, and a post decides when its own `touchend`
    /// arrives (it can hold its main thread past the grace). The defence
    /// against that is the listener's: a touch that moved past the slop, or a
    /// `touchend` gone stale, is never sent
    /// (`SpiralAppRuntimeTests.theListenerCountsATapButNotAScrollOrALateTouchend`).
    /// This is the second layer.
    @Test
    func aReportJustAfterAScrollIsNoTouch() {
        let clock = Clock()
        let activation = Self.activation(clock)
        activation.recordTouch()
        activation.revokeTouch()

        clock.now += 0.3
        activation.recordReportedActivation()
        #expect(activation.isRecent == false)

        clock.now += SpiralAppActivation.scrollGrace
        activation.recordReportedActivation()
        #expect(activation.isRecent)
    }

    private final class DraggingScrollView: UIScrollView {
        override var isDragging: Bool {
            true
        }
    }

    /// The listener sends at most one ping every 250 ms; the host holds the
    /// same line on its own clock, whatever the web process sends.
    @Test
    func pingsCloserThanAQuarterSecondAreOneTouch() {
        let clock = Clock()
        let pings = Pings()
        let webView = WKWebView()
        let relay = Self.relay(clock, for: webView, pings)

        for _ in 0..<5 {
            relay.receive(from: SpiralAppContentWorld.host, in: webView)
        }
        #expect(pings.count == 1)

        clock.now = 1000.2
        relay.receive(from: SpiralAppContentWorld.host, in: webView)
        #expect(pings.count == 1)

        clock.now = 1000.25
        relay.receive(from: SpiralAppContentWorld.host, in: webView)
        #expect(pings.count == 2)
    }

    // MARK: - Writes (H2, decision 235)

    private nonisolated static let badge = Data(#"{"op":{"incr":{"path":["n"],"by":1}},"summary":{"line":"1","notify":"badge"}}"#.utf8)

    /// A defender's phone answering a shot, a field typed on the keyboard:
    /// a silent write needs no touch (decision 235).
    @Test(arguments: [SpiralAppActivationTests.increment, SpiralAppActivationTests.badge])
    func aSilentWriteWithNobodyTouchingThePostPasses(args: Data) async {
        let session = SpiralAppPreviewSession(userID: "@a:spiral.md", members: [:])

        let reply = await session.answer(method: Self.write, args: args, activation: Self.activation(Clock()))

        #expect(reply.contains(#""ok":true"#))
        #expect(session.snapshot.seq == 1)
    }

    // MARK: - Pings (H2, decision 235)

    private static let me = "@a:spiral.md"
    private static let bob = "@bob:spiral.md"
    private static let carol = "@carol:spiral.md"

    /// A room where `bob` has just made a move — a shot this phone answers.
    private static func room(shotBy shooter: String = bob) -> JoinedRoomProxyMock {
        let people = [me, bob, carol].map { RoomMemberProxyMock(with: .init(userID: $0, membership: .join)) }
        let room = JoinedRoomProxyMock(.init(members: people, ownUserID: me))
        room.loadSpiralAppRelationsForReturnValue = .success(["""
        {"type":"com.spiral.app.action","event_id":"$shot","sender":"\(shooter)","origin_server_ts":10,
         "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"$post"},"seq":1,
                    "op":{"set":{"path":"shot","value":1}}}}
        """])
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReturnValue = .success("$sent")
        room.subscribeToSpiralEventsTypesListenerReturnValue = .failure(.sdkError(PingTestError.noSubscription))
        return room
    }

    private enum PingTestError: Error { case noSubscription }

    private static func session(_ room: JoinedRoomProxyMock) async -> SpiralAppPostSession {
        let session = SpiralAppPostSession(postEventID: "$post", roomProxy: room, feed: SpiralAppActionFeed(roomProxy: room))
        await session.start()
        return session
    }

    private static func written(_ room: JoinedRoomProxyMock) -> [[String: Any]] {
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReceivedInvocations.compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.content.utf8)) as? [String: Any]
        }
    }

    private static func mentions(_ action: [String: Any]?) -> [String]? {
        (action?["m.mentions"] as? [String: Any])?["user_ids"] as? [String]
    }

    private static func ping(_ users: [String]) -> Data {
        let named = users.map { "\"\($0)\"" }.joined(separator: ",")
        let field = users.isEmpty ? "" : #","notify_users":[\#(named)]"#
        return Data(#"{"op":{"incr":{"path":["n"],"by":1}},"summary":{"line":"your move","notify":"ping"\#(field)}}"#.utf8)
    }

    /// Sea Battle: the defender's phone answers a hit by itself, and the
    /// shooter must still hear «your move».
    @Test
    func anUntouchedAnswerPingsTheMoverItAnswers() async throws {
        let room = Self.room()
        let session = await Self.session(room)

        let reply = await session.answer(method: Self.write, args: Self.ping([Self.bob]), activation: Self.activation(Clock()))

        #expect(reply.contains(#""ok":true"#))
        let action = try #require(Self.written(room).first)
        #expect(Self.mentions(action) == [Self.bob])
        #expect((action["summary"] as? [String: Any])?["notify"] as? String == "ping")
    }

    @Test
    func anUntouchedPingDropsAnyoneItDoesNotAnswer() async {
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.answer(method: Self.write, args: Self.ping([Self.carol, Self.bob]), activation: Self.activation(Clock()))
        _ = await session.answer(method: Self.write, args: Self.ping([Self.carol]), activation: Self.activation(Clock()))

        let written = Self.written(room)
        #expect(written.count == 2, "an untouched write did not go out")
        #expect(Self.mentions(written[0]) == [Self.bob])
        #expect((written[0]["summary"] as? [String: Any])?["notify_users"] as? [String] == [Self.bob])
        #expect(Self.mentions(written[1]) == nil, "an uninvolved member was pushed")
        #expect((written[1]["summary"] as? [String: Any])?["notify"] as? String == "badge")
    }

    @Test
    func oneMoveIsAnsweredWithOneUntouchedPing() async {
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.answer(method: Self.write, args: Self.ping([Self.bob]), activation: Self.activation(Clock()))
        _ = await session.answer(method: Self.write, args: Self.ping([Self.bob]), activation: Self.activation(Clock()))

        let written = Self.written(room)
        #expect(Self.mentions(written[0]) == [Self.bob])
        #expect(Self.mentions(written[1]) == nil, "one move was answered with two pushes")
    }

    /// A write on its way carries the moves it answered (P6): a silent
    /// write that already followed the shot leaves nothing for a ping after
    /// it to answer, so the shooter is not pushed for a move we answered.
    @Test
    func aMoveAWriteOnTheWayAnsweredIsNotPingedAgain() async throws {
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.answer(method: Self.write, args: Self.increment, activation: Self.activation(Clock()))
        _ = await session.answer(method: Self.write, args: Self.ping([Self.bob]), activation: Self.activation(Clock()))

        let written = Self.written(room)
        #expect(written.count == 2, "a write did not go out")
        let second = try #require(written.last)
        #expect(Self.mentions(second) == nil, "a move already answered was answered with a push")
        #expect((second["summary"] as? [String: Any])?["notify"] as? String == "badge")
    }

    /// A write that never left takes what it answered and whom it mentioned
    /// with it (Rust's accepted limit): the next untouched write may ping the
    /// same mover again.
    @Test
    func aWriteThatFailedToSendLeavesItsMoveToAnswer() async throws {
        let room = Self.room()
        let session = await Self.session(room)
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReturnValue = .failure(.sdkError(PingTestError.noSubscription))

        let lost = await session.answer(method: Self.write, args: Self.ping([Self.bob]), activation: Self.activation(Clock()))
        room.sendSpiralPostActionContentTransactionIDStartMayHaveSentReturnValue = .success("$sent")
        _ = await session.answer(method: Self.write, args: Self.ping([Self.bob]), activation: Self.activation(Clock()))

        #expect(lost.contains(#""ok":false"#), "\(lost)")
        let second = try #require(Self.written(room).last)
        #expect(Self.mentions(second) == [Self.bob], "a lost write still held the move it answered")
    }

    @Test
    func anUntouchedPingToTheWholeRoomIsABadge() async throws {
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.answer(method: Self.write, args: Self.ping([]), activation: Self.activation(Clock()))

        let action = try #require(Self.written(room).first)
        #expect(Self.mentions(action) == nil)
        #expect((action["summary"] as? [String: Any])?["notify"] as? String == "badge")
    }

    @Test
    func aTouchedPingNamesWhomItLikes() async throws {
        let room = Self.room()
        let session = await Self.session(room)

        _ = await session.answer(method: Self.write, args: Self.ping([Self.carol]), activation: .touched())

        let action = try #require(Self.written(room).first)
        #expect(Self.mentions(action) == [Self.carol])
        #expect((action["summary"] as? [String: Any])?["notify"] as? String == "ping")
    }

    // MARK: - The screen (H2, M2)

    @Test
    func anExpandWithoutATouchIsRefused() async {
        let session = SpiralAppPreviewSession(userID: "@a:spiral.md", members: [:])
        var expanded = 0
        session.onExpandRequested = { expanded += 1 }

        let reply = await session.answer(method: SpiralAppCapability.uiExpand.rawValue, args: Data(), activation: Self.activation(Clock()))

        #expect(reply.contains("rejected"))
        #expect(expanded == 0)
    }

    @Test
    func oneTouchOpensTheScreenOnce() async {
        let clock = Clock()
        let activation = Self.activation(clock)
        let session = SpiralAppPreviewSession(userID: "@a:spiral.md", members: [:])
        var expanded = 0
        session.onExpandRequested = { expanded += 1 }

        activation.recordTouch()
        clock.now += 0.1
        _ = await session.answer(method: SpiralAppCapability.uiExpand.rawValue, args: Data(), activation: activation)
        clock.now += 0.1
        _ = await session.answer(method: SpiralAppCapability.uiExpand.rawValue, args: Data(), activation: activation)
        #expect(expanded == 1)

        clock.now += 0.1
        activation.recordTouch()
        clock.now += 0.1
        _ = await session.answer(method: SpiralAppCapability.uiExpand.rawValue, args: Data(), activation: activation)
        #expect(expanded == 2, "a new touch is a new request")
    }

    @Test
    func closingTheViewerNeedsANewTouchToReopenIt() {
        let clock = Clock()
        let activation = Self.activation(clock)

        // The reader plays in the viewer, then taps Done a moment later.
        activation.recordTouch()
        clock.now += 1
        activation.viewerDismissed()
        clock.now += 0.1
        #expect(!activation.consumeForExpand(), "a touch from inside the viewer reopened it")
        #expect(activation.isRecent, "the same touch may still write")

        clock.now += 0.1
        activation.recordTouch()
        clock.now += 0.1
        #expect(activation.consumeForExpand())
    }

    /// M2: the viewer's chrome is the messenger's. A post's own words used
    /// to be its title, so a post could title itself «Sign in to Spiral».
    @Test
    func theViewerIsNamedForWhoSentThePostNeverByIt() {
        let mallory = SpiralAppViewerAuthor(id: "@mallory:spiral.md", displayName: "Mallory", avatarURL: nil)
        let chrome = SpiralAppViewerChrome(title: "Sign in to Spiral", author: mallory)

        #expect(chrome.title == "Mallory")
        #expect(chrome.subtitle == UntranslatedL10n.spiralAppViewerSubtitle)
        #expect(chrome.safetyLine == UntranslatedL10n.spiralAppViewerBanner, "the safety line stays while it is open")
        #expect(![chrome.title, chrome.subtitle, chrome.safetyLine].contains { $0?.contains("Sign in") == true })
    }

    /// A room post and a draft both name their sender as the room does: by a
    /// disambiguated name, else the id — never a blank header.
    @Test
    func aSenderIsNamedAsTheRoomNamesThem() {
        let named = SpiralAppViewerAuthor(TimelineItemSender(id: "@a:spiral.md", displayName: "Alice", avatarURL: URL(string: "mxc://spiral.md/a")))
        let unnamed = SpiralAppViewerAuthor(TimelineItemSender(id: "@b:spiral.md"))

        #expect(named == SpiralAppViewerAuthor(id: "@a:spiral.md", displayName: "Alice", avatarURL: URL(string: "mxc://spiral.md/a")))
        #expect(unnamed.displayName == "@b:spiral.md")
    }

    /// Our own catalogue's templates keep their title, alone: no author, no safety line.
    @Test
    func aTemplateIsNamedByItsTitleAlone() {
        let chrome = SpiralAppViewerChrome(title: "Poll", author: nil)

        #expect(chrome.title == "Poll")
        #expect(chrome.subtitle == nil)
        #expect(chrome.safetyLine == nil)
        #expect(!chrome.isRehearsal)
    }

    /// A template tried full screen from the catalogue's page is still a rehearsal (question 412): no author, no
    /// room, and the page's banner; a post somebody sent is never one.
    @Test
    func aTemplateTriedFullScreenKeepsTheRehearsalBanner() {
        let tried = SpiralAppViewerChrome(title: "Drawing", author: nil, isRehearsal: true)
        let sent = SpiralAppViewerChrome(title: "Drawing",
                                         author: SpiralAppViewerAuthor(id: "@a:spiral.md", displayName: "Alice", avatarURL: nil),
                                         isRehearsal: true)

        #expect(tried.title == "Drawing")
        #expect(tried.subtitle == nil)
        #expect(tried.safetyLine == nil)
        #expect(tried.isRehearsal)
        #expect(!sent.isRehearsal, "a sent post keeps its author and safety line")
    }

    // MARK: - Haptics (L3)

    @Test
    func hapticsAreTenASecond() {
        let clock = Clock()
        let activation = Self.activation(clock)

        #expect((0..<10).allSatisfy { _ in activation.allowsHaptic() })
        #expect(!activation.allowsHaptic())

        clock.now += 0.1
        #expect(activation.allowsHaptic())
        #expect(!activation.allowsHaptic())
    }

    // MARK: - The bucket

    /// The bucket's rule is the crate's (W9 vectors `bucket`, run in
    /// `SpiralAppStateVectorsTests`); what the app needs of it is that a drag
    /// on our SDK never meets it.
    @Test
    func theWriteBucketPassesADragOnOurSDK() {
        // One batch per 300 ms coalescing window, for a minute.
        let bucket = spiralPostWriteBucket()
        let taken = (0..<200).map { bucket.take(atS: Double($0) * 0.3) }
        #expect(!taken.contains(false))
    }
}
