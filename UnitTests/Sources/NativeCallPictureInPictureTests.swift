//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
@testable import Spiral
import SwiftUI
import Testing
import UIKit

/// The PiP session's app-side decisions. The `AVPictureInPictureController`
/// itself is the OS's and cannot start in a test process — the window
/// lifecycle is driven through the same internal entry points the AVKit
/// delegate calls (`handleWillStart`/`handleDidStop`), which is exactly the
/// boundary attempt 1 left untested and paid for.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NativeCallPictureInPictureTests {
    private let renderer: PictureInPictureRendererSpy
    private let controller: NativeCallPictureInPictureController
    private let source = NativeCallVideoSource(identity: "@peer:spiral.md", trackID: "TR_1", isLocal: false)

    init() {
        renderer = PictureInPictureRendererSpy()
        controller = NativeCallPictureInPictureController(renderer: renderer)
    }

    private static func content(_ source: NativeCallVideoSource?, of userID: String = "@peer:spiral.md",
                                avatarURL: URL? = nil) -> NativeCallPictureInPictureController.Content {
        .init(source: source, card: .init(person: .init(userID: userID, name: "Peer", avatarURL: avatarURL),
                                          roomAvatar: .room(id: "!room:spiral.md", name: "Peer", avatarURL: nil),
                                          line: .words("")))
    }

    @Test
    func theAnchorIsOwnedByTheControllerAndSurvivesRemounts() {
        // Minimal Block E 2026-09-14: AVKit holds the anchor weakly and
        // consults it as the app backgrounds; a SwiftUI-owned anchor was
        // already dead at that moment and auto-start never fired.
        let firstHost = UIView()
        let secondHost = UIView()
        let representable = NativeCallPictureInPictureAnchor(controller: controller)

        representable.mount(in: firstHost)
        #expect(controller.anchorView.superview === firstHost)

        representable.mount(in: secondHost)
        #expect(controller.anchorView.superview === secondHost, "a rebuilt tree re-parents the SAME view")
        #expect(firstHost.subviews.isEmpty)
    }

    // MARK: - Minimise into the window (AGENT-PLATFORM (1.0.5))

    @Test
    func aMinimiseGoesToTheWindowOnlyForALiveVideoCallWhoseWindowCanOpen() {
        #expect(NativeCallPictureInPictureController.minimisesToWindow(hasVideoContent: true, isPossible: true, isShowing: false))
        #expect(!NativeCallPictureInPictureController.minimisesToWindow(hasVideoContent: false, isPossible: true, isShowing: false),
                "an audio call goes to the bar")
        #expect(!NativeCallPictureInPictureController.minimisesToWindow(hasVideoContent: true, isPossible: false, isShowing: false),
                "no window possible: the bar")
        #expect(!NativeCallPictureInPictureController.minimisesToWindow(hasVideoContent: true, isPossible: true, isShowing: true),
                "a window already up isn't started twice")
    }

    @Test
    func aStartWithoutAWindowSessionDoesNothing() {
        // No AVKit controller in a test process (nothing is attached to a window): `start()` must not claim the
        // window is coming, or the call would count as seen on the bar and its camera would never pause.
        controller.setContent(Self.content(source), isVideoCall: true)
        controller.start()
        #expect(!controller.isWindowShowing)
    }

    @Test
    func aWindowRequestThatFailsToStartReadsAsClosed() {
        controller.markWindowRequested()
        #expect(controller.isWindowShowing, "asked for: the call counts as seen while the window opens")

        controller.handleDidStop() // what `failedToStart` calls
        #expect(!controller.isWindowShowing)
        #expect(!NativeCallVisibility(isFullScreen: false, isWindowShowing: controller.isWindowShowing).isSeen)
    }

    @Test
    func aWindowRequestAVKitNeverAnswersTimesOut() async throws {
        let controller = NativeCallPictureInPictureController(renderer: renderer, windowRequestTimeout: .milliseconds(50))
        controller.markWindowRequested()
        #expect(controller.isWindowShowing)

        try await Task.sleep(for: .milliseconds(300))
        #expect(!controller.isWindowShowing, "a request with no answer from AVKit doesn't count as a window for ever")
    }

    @Test
    func theWindowOpeningAndClosingIsReportedOnce() {
        var reports = 0
        let cancellable = controller.actions.sink { action in
            if case .windowShowingChanged = action { reports += 1 }
        }

        controller.handleWillStart()
        #expect(controller.isWindowShowing)
        #expect(reports == 1)

        controller.handleDidStop()
        #expect(!controller.isWindowShowing)
        #expect(reports == 2)

        controller.handleDidStop()
        #expect(reports == 2, "a second stop (a failed start after a stop) changes nothing")
        withExtendedLifetime(cancellable) { }
    }

    @Test
    func nothingRendersWhileTheWindowIsDown() {
        controller.setContent(Self.content(source), isVideoCall: true)

        // Attempt-1 C8: content installed outside willStart/didStop renders
        // every incoming frame all call long — a second full render path in
        // parallel with the on-screen one, for a window nobody can see.
        #expect(renderer.buildRequests.isEmpty)
    }

    @Test
    func theWindowOpeningInstallsTheLatestContent() {
        controller.setContent(Self.content(source), isVideoCall: true)

        controller.handleWillStart()

        #expect(renderer.buildRequests == [source])
    }

    @Test
    func theWindowClosingTearsTheRendererDown() {
        controller.setContent(Self.content(source), isVideoCall: true)
        controller.handleWillStart()
        let installed = renderer.builtViews.last

        controller.handleDidStop()

        // Attempt-1 C10: the SDK only deregisters a renderer when its track
        // is reassigned — skipping the teardown leaves a dead adapter
        // receiving every frame for the track's whole life.
        #expect(renderer.tornDownViews.count == 1)
        #expect(renderer.tornDownViews.last === installed)
    }

    @Test
    func theCardUpgradesToThePictureWhenTheTrackLands() {
        renderer.resolvesTracks = false
        controller.setContent(Self.content(source), isVideoCall: true)
        controller.handleWillStart()
        #expect(controller.shown.source == nil && controller.contentChildCount == 1, "the card, until the track is here")

        // The subscription lands a beat later — the state every call starts
        // in. Attempt-1 C5 deduplicated on the REQUEST, so the card
        // pinned for the rest of the call.
        renderer.resolvesTracks = true
        controller.setContent(Self.content(source), isVideoCall: true)

        #expect(renderer.buildRequests == [source])
        #expect(controller.shown.source == source)
    }

    @Test
    func unchangedContentIsNotRebuilt() {
        controller.setContent(Self.content(source), isVideoCall: true)
        controller.handleWillStart()

        controller.setContent(Self.content(source), isVideoCall: true)

        // The call screen re-renders constantly (timer, waves): rebuilding
        // the window's content on every pass would flicker.
        #expect(renderer.buildRequests.count == 1)
    }

    @Test
    func aStageSwapReplacesTheContentAndTearsTheOldViewDown() {
        let second = NativeCallVideoSource(identity: "@other:spiral.md", trackID: "TR_2", isLocal: false)
        controller.setContent(Self.content(source), isVideoCall: true)
        controller.handleWillStart()

        controller.setContent(Self.content(second, of: "@other:spiral.md"), isVideoCall: true)

        #expect(renderer.buildRequests == [source, second])
        #expect(renderer.tornDownViews.count == 1)
    }

    @Test
    func twoCameraOffParticipantsStillSwapTheCard() {
        controller.setContent(Self.content(nil), isVideoCall: true)
        controller.handleWillStart()
        controller.setContent(Self.content(nil, of: "@other:spiral.md"), isVideoCall: true)

        // Attempt-1 C5b: keyed on the nil source alone, the second person
        // inherited the first person's face.
        #expect(renderer.buildRequests.isEmpty, "no video was ever resolvable")
        #expect(controller.shown.card?.person.userID == "@other:spiral.md")
        // Each card is a retained hosting controller (attempt-1 S3).
        #expect(controller.contentChildCount == 1, "the second card replaced the first")
    }

    @Test
    func theEndOfTheCallLeavesTheCardInAWindowThatIsStillClosing() {
        controller.setContent(Self.content(source), isVideoCall: true)
        controller.handleWillStart()

        controller.invalidate()

        #expect(renderer.tornDownViews.count == 1)
        #expect(controller.contentChildCount == 1, "never an empty window")
        #expect(!controller.isActive)

        controller.handleWillStart()
        #expect(renderer.buildRequests.count == 1, "nothing opens after the call")
    }

    /// Honest name (critic-2 N6): this drives the willStart→didStop order —
    /// the CLOSED-WINDOW path. The failed-start path shares `handleDidStop`
    /// but arrives without a prior willStart; both must emit nothing.
    @Test
    func aClosingWindowEmitsNoUIAction() {
        var actions: [NativeCallPictureInPictureAction] = []
        let cancellable = controller.actions.sink { actions.append($0) }
        defer { cancellable.cancel() }

        controller.setContent(Self.content(source), isVideoCall: true)
        controller.handleWillStart()
        controller.handleDidStop()

        // Attempt-1 C6 mapped both a closed window and a FAILED start to
        // "bring the call screen back full screen" — resurrecting a screen
        // the user had dismissed. Only an explicit restore may expand.
        // (The window's showing state is reported for the camera, 1.0.5; that is not a UI action.)
        #expect(actions.filter { $0 != .windowShowingChanged }.isEmpty)
    }

    @Test
    func aDidStopWithoutAWillStartEmitsNoUIActionEither() {
        var actions: [NativeCallPictureInPictureAction] = []
        let cancellable = controller.actions.sink { actions.append($0) }
        defer { cancellable.cancel() }

        // The failed-start order: no willStart ever arrived.
        controller.handleDidStop()

        #expect(actions.isEmpty)
        #expect(!controller.isActive)
    }

    // MARK: - The window is never empty (AGENT-PLATFORM (1.0.5))

    /// The operator's empty window, 2026-12-28: the last camera went off before it opened, or under it, and nothing was left to
    /// put into it.
    @Test(arguments: [true, false])
    func theLastCameraGoingOffLeavesTheCard(isWindowUpFirst: Bool) {
        controller.setContent(Self.content(source), isVideoCall: true)
        if isWindowUpFirst {
            controller.handleWillStart()
            #expect(controller.shown.source == source)
        }

        controller.setContent(Self.content(nil), isVideoCall: false)
        if !isWindowUpFirst { controller.handleWillStart() }

        #expect(controller.shown.source == nil)
        #expect(controller.shown.card?.person.userID == "@peer:spiral.md")
        #expect(controller.contentChildCount == 1)
        #expect(controller.isWindowShowing, "the window stays")

        controller.setContent(Self.content(source), isVideoCall: true)
        #expect(controller.shown.source == source, "their camera comes back into it")
    }

    /// A picture that hasn't drawn yet, or stands still, has the card under it.
    @Test
    func theCardIsUnderThePicture() throws {
        controller.setContent(Self.content(source), isVideoCall: true)
        controller.handleWillStart()

        let picture = try #require(renderer.builtViews.last)
        let views = try #require(picture.superview?.subviews)
        #expect(views.count == 2)
        #expect(views.last === picture)
        #expect(views.first?.backgroundColor == .black)
    }

    /// Under a picture that draws, and once the call is over, its time and its Aura rest.
    @Test
    func theCardRunsOnlyWhileItIsSeen() {
        controller.setContent(Self.content(source), isVideoCall: true)
        controller.handleWillStart()
        renderer.setDrawing(true)
        #expect(!controller.isCardSeen)

        controller.setContent(Self.content(nil), isVideoCall: false)
        #expect(controller.isCardSeen)

        controller.invalidate()
        #expect(!controller.isCardSeen)
    }

    /// A picture that is installed but has no frames covers nothing: the card under it goes on, also where the frames stop.
    @Test
    func underAPictureThatDoesntDrawTheCardGoesOn() {
        controller.setContent(Self.content(nil), isVideoCall: true)
        controller.handleWillStart()
        controller.setContent(Self.content(source), isVideoCall: true)
        #expect(controller.shown.source == source)
        #expect(controller.isCardSeen, "no frame yet")

        renderer.setDrawing(true)
        #expect(!controller.isCardSeen)
        renderer.setDrawing(false)
        #expect(controller.isCardSeen, "the frames stopped")
    }

    /// The window opens from a screen that showed the picture: the card doesn't blink up before it is drawn again, and comes if
    /// it isn't.
    @Test
    func theCardWaitsForThePictureTheScreenAlreadyShowed() async throws {
        controller.setContent(Self.content(source), isVideoCall: true)
        controller.handleWillStart()
        let card = try #require(renderer.builtViews.last?.superview?.subviews.first)
        #expect(card.isHidden && !controller.isCardSeen)

        for _ in 0..<200 where card.isHidden {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!card.isHidden && controller.isCardSeen)
    }

    /// Nobody waits for a picture that isn't there, or that went.
    @Test
    func withoutAPictureTheCardIsThereAtOnce() {
        controller.setContent(Self.content(source), isVideoCall: true)
        controller.handleWillStart()
        controller.setContent(Self.content(nil), isVideoCall: false)
        #expect(controller.isCardSeen)

        controller.handleDidStop()
        controller.handleWillStart()
        #expect(controller.isCardSeen)
    }

    @Test
    func onALockedPhoneTheCardRests() {
        controller.setContent(Self.content(nil), isVideoCall: true)
        controller.handleWillStart()
        #expect(controller.isCardSeen)

        controller.isPhoneLocked = true
        controller.setContent(Self.content(nil, of: "@other:spiral.md"), isVideoCall: true)
        #expect(!controller.isCardSeen)
        controller.isPhoneLocked = false
        #expect(controller.isCardSeen)
    }

    /// The track is gone before the call hears that the camera is off.
    @Test
    func aTrackThatGoesLeavesTheCard() {
        controller.setContent(Self.content(source), isVideoCall: true)
        controller.handleWillStart()

        renderer.resolvesTracks = false
        controller.setContent(Self.content(source), isVideoCall: true)

        #expect(controller.shown.source == nil)
        #expect(renderer.tornDownViews.count == 1)
        #expect(controller.contentChildCount == 1)
    }

    @Test
    func theirPictureLandsOnTheCardOnceItIsKnown() {
        controller.setContent(Self.content(nil), isVideoCall: true)
        controller.handleWillStart()
        let avatarURL = URL(string: "mxc://spiral.md/peer")
        controller.setContent(Self.content(nil, avatarURL: avatarURL), isVideoCall: true)

        #expect(controller.shown.card?.person.avatarURL == avatarURL)
        #expect(controller.contentChildCount == 1)
    }

    /// Outside the app only a window that is up counts, so one that was asked for and then opens is told of again.
    @Test
    func aWindowThatWasAskedForIsToldOfAgainWhenItOpens() {
        var told: [Bool] = []
        let cancellable = controller.actions.sink { [controller] in
            if case .windowShowingChanged = $0 { told.append(controller.isActive) }
        }
        controller.markWindowRequested()
        controller.handleWillStart()
        controller.handleDidStop()

        #expect(told == [false, true, false])
        withExtendedLifetime(cancellable) { }
    }

    @Test
    func anInvalidatedControllerIsInert() {
        controller.invalidate()

        // A makeUIView landing between invalidate() and the view tree
        // unmounting must not arm a controller for a dead call (critic-2
        // N3), and late content must not repopulate it.
        controller.setContent(Self.content(source), isVideoCall: true)
        controller.handleWillStart()

        #expect(renderer.buildRequests.isEmpty)
        #expect(controller.contentChildCount == 0)
    }
}

@MainActor
private final class PictureInPictureRendererSpy: NativeCallVideoRendering {
    var resolvesTracks = true
    private(set) var buildRequests: [NativeCallVideoSource] = []
    private(set) var builtViews: [UIView] = []
    private(set) var tornDownViews: [UIView] = []
    private var onDrawingChange: ((Bool) -> Void)?

    func videoView(for source: NativeCallVideoSource) -> AnyView? {
        nil
    }

    func canRenderPictureInPictureVideo(for source: NativeCallVideoSource) -> Bool {
        resolvesTracks
    }

    func pictureInPictureVideoView(for source: NativeCallVideoSource, onDrawingChange: @escaping (Bool) -> Void) -> UIView? {
        buildRequests.append(source)
        guard resolvesTracks else { return nil }
        let view = UIView()
        builtViews.append(view)
        self.onDrawingChange = onDrawingChange
        return view
    }

    func setDrawing(_ isDrawing: Bool) {
        onDrawingChange?(isDrawing)
    }

    func tearDownPictureInPictureVideoView(_ view: UIView) {
        tornDownViews.append(view)
    }
}
