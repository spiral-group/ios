//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 5.15): does the registry hold to the
// policy the measurement asked for?
//
// The measurement said two things a naive registry gets wrong: visibility
// overshoots what is on screen, and a row can appear and disappear inside one
// flick. Both tests below fail against "visible means mounted", which is the
// implementation anyone would write first.
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import SpiralAppTestArtifacts
import SwiftUI
import Testing
import UIKit

@MainActor
struct SpiralAppHostRegistryTests {
    #if DEBUG

    // MARK: - Visibility arms a mount; it does not cause one

    @Test
    func aPostFlickedPastNeverCostsAWebView() async throws {
        let world = try World()

        world.show("$flicked")
        // Gone well before the settle, as happens on any fast scroll.
        world.hide("$flicked")
        try await Task.sleep(for: .milliseconds(150))

        #expect(world.registry.liveHostCount == 0)
        #expect(world.hostsMade == 0)
        // Not even fetched: the cheapest work is the work not started.
        #expect(world.loader.loadMediaContentForSourceCallsCount == 0)
    }

    /// A post still on its way to the server is nobody else's business.
    ///
    /// Rows ask for a slot before they appear, and a local echo has no event id
    /// to ask with. Those all arrived as `""` — so every unsent post in the room
    /// shared one slot and watched whatever the others were doing, and each left
    /// an entry that nothing could ever arm, since arming needs the event id
    /// too.
    @Test
    func aPostWithNoEventIDYetIsNobodyElsesBusiness() throws {
        let world = try World()

        let first = world.registry.slot(for: "", post: world.post)
        let second = world.registry.slot(for: "", post: world.post)

        #expect(first !== second, "two unsent posts were handed the same slot")
        #expect(world.registry.rememberedPostCount == 0, "an unsent post was remembered")

        // A real id still behaves as it must: one slot, kept, so a row that
        // scrolls back finds the app it left.
        #expect(world.registry.slot(for: "$sent", post: world.post)
            === world.registry.slot(for: "$sent", post: world.post))
    }

    @Test
    func aPostThatStaysIsMounted() async throws {
        let world = try World()

        world.show("$stays")
        try await world.settle()

        #expect(world.registry.liveHostCount == 1)
        #expect(world.presented("$stays") != nil)
    }

    /// § 5.55: an edit keeps the event id and replaces the artifact. The
    /// entry kept the post it first saw, so the row went on running the old
    /// version until the room was left; now the old app stops and the new
    /// one mounts in its place.
    @Test
    func anEditedPostIsRemountedWithItsNewArtifact() async throws {
        let world = try World()
        world.show("$post")
        try await world.settle()
        #expect(world.registry.liveHostCount == 1)
        let before = world.mountAttempts

        world.surface("$post")?.post = try world.editedPost()
        try await world.settle()

        #expect(world.mountAttempts == before + 1, "the edit was never mounted")
        #expect(world.registry.liveHostCount == 1, "the old version kept a host")
        #expect(world.presented("$post") != nil)
    }

    /// A row leaving is not a reason to take an app down.
    ///
    /// This is the bug that made posts go blank, as a test. A timeline jumping
    /// to a pinned event makes rows leave and return several times a second,
    /// and each of those flickers used to destroy a live `WKWebView` and build
    /// another — ten in sixteen seconds for three posts. What survived that
    /// churn painted nothing ever again.
    ///
    /// The property is not "it recovers". It is that the churn never happens:
    /// one web view, still the same one, still running.
    @Test
    func aRowThatLeavesKeepsItsApp() async throws {
        let world = try World()
        world.show("$stays")
        try await world.settle()

        let view = world.presented("$stays")

        for _ in 0..<5 {
            world.hide("$stays")
            try await Task.sleep(for: .milliseconds(40))
            world.show("$stays")
            try await Task.sleep(for: .milliseconds(40))
        }

        #expect(world.registry.liveHostCount == 1)
        #expect(world.hostsMade == 1, "leaving the screen must not cost a second web view")
        #expect(world.destroyed == 0)
        #expect(world.presented("$stays") === view,
                "the row must find the same app it left, not a new one")
    }

    @Test
    func appearingTwiceDoesNotMountTwice() async throws {
        // Balanced signals were measured, but a row re-arming while already
        // live must still not take a second web view.
        let world = try World()

        world.show("$twice")
        try await world.settle()
        world.show("$twice")
        try await world.settle()

        #expect(world.registry.liveHostCount == 1)
        #expect(world.hostsMade == 1)
    }

    // MARK: - The pool never exceeds what the gate proved

    @Test
    func theOvershootMeasuredOnDeviceDoesNotExceedTheCap() async throws {
        // More rows claiming to be visible at once than the pool allows is not
        // hypothetical: five at once was the peak measured while scrolling a
        // room with six posts (§5.15), against a gate that only ever proved
        // four live hosts. Written against the cap rather than against four,
        // because the cap now depends on the phone's memory (§5.48).
        let world = try World()

        for index in 0...SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.show("$post\(index)")
        }
        try await world.settle()

        #expect(world.registry.liveHostCount == SpiralAppHostRegistry.defaultMaxLiveHosts)
    }

    /// The pool is full and every app in it is on screen. A fifth row arrives.
    ///
    /// Before this, the fifth evicted the "coldest" of the four — which was
    /// merely the one whose row appeared first, and was still on screen — and
    /// the reader watched a working app turn into a card that never came back,
    /// because nothing re-arms a row that is already visible. Twelve posts
    /// scrolled back and forth did this ninety times in five minutes.
    @Test
    func aNewcomerWaitsRatherThanEvictingAnAppTheReaderCanSee() async throws {
        let world = try World()
        for index in 0..<SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.show("$post\(index)")
            try await Task.sleep(for: .milliseconds(20))
        }
        try await world.settle()

        world.show("$newcomer")
        try await world.settle()

        for index in 0..<SpiralAppHostRegistry.defaultMaxLiveHosts {
            #expect(world.presented("$post\(index)") != nil,
                    "$post\(index) was evicted while on screen")
        }
        #expect(world.presented("$newcomer") == nil, "the newcomer jumped the queue")
        #expect(world.registry.slot(for: "$newcomer", post: world.post).phase == .waiting)
        #expect(world.registry.liveHostCount == SpiralAppHostRegistry.defaultMaxLiveHosts)
        #expect(world.destroyed == 0)
    }

    /// An app the reader CANNOT see gives way to one they can, however little
    /// of it shows.
    ///
    /// The eviction margin exists so two rows of nearly equal share do not
    /// swap a host back and forth. Applied to a holder that is off screen
    /// entirely it only blocked: scrolling Public 0067 produced `no room for
    /// $tPVzNW — holders: $Js6WhS|unseen …` for a post 16 % into view, because
    /// 0 + 0.2 is more than 0.16, and the reader watched a grey rectangle
    /// while an app nobody could see kept its web view (2026-09-21).
    @Test
    func anAppNobodyCanSeeGivesWayToOneTheReaderCanBarelySee() async throws {
        let world = try World()
        for index in 0..<(SpiralAppHostRegistry.defaultMaxLiveHosts - 1) {
            world.show("$seen\(index)")
            try await Task.sleep(for: .milliseconds(20))
        }
        world.show("$unseen")
        try await world.settle()
        world.moveOffScreen("$unseen")
        #expect(world.registry.liveHostCount == SpiralAppHostRegistry.defaultMaxLiveHosts,
                "the pool should be full before the newcomer arrives")

        // 30 points of a 200-point row: 15 %, less than the 20 % margin.
        world.showPartly("$sliver", visible: 30)
        try await world.settle()

        #expect(world.presented("$sliver") != nil,
                "a post the reader can see was refused a host held by one they cannot")
        #expect(world.presented("$unseen") == nil, "the off-screen app kept its host")
    }

    /// A post that is on screen with no app and nothing on the way is asked
    /// for again, without waiting for a row to enter or leave.
    ///
    /// Every other cue is an event: `didMoveToWindow`, a row leaving, or the
    /// surface re-asserting after a scroll. The last of those is a DEBOUNCE —
    /// a slow continuous scroll cancels it on every frame — so a post refused
    /// for want of a host while it was a sliver had no cue at all until the
    /// reader stopped moving. Measured scrolling Public 0067: a post that lost
    /// its host waited a median of 3.4 s to get one back and the worst waited
    /// 129 s, while the mount itself takes 46 ms (2026-09-21).
    @Test
    func aVisiblePostWithNoAppIsAskedForAgainWithoutAnEvent() async throws {
        let world = try World()
        for index in 0..<SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.show("$post\(index)")
            try await Task.sleep(for: .milliseconds(20))
        }
        world.showPartly("$late", visible: 20)
        try await world.settle()
        #expect(world.presented("$late") == nil, "the pool was not full to begin with")

        // The reader scrolls: the holders go off screen and the late post
        // comes fully into view. Frames change, so NO surface enters or leaves
        // a window and nothing in the event path fires.
        for index in 0..<SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.surface("$post\(index)")?.frame = CGRect(x: 0, y: 2000, width: 300, height: 200)
        }
        world.surface("$late")?.frame = CGRect(x: 0, y: 0, width: 300, height: 200)

        // The watchdog's beat, and its arming settle.
        try await world.untilPresented("$late")

        #expect(world.presented("$late") != nil,
                "a post on screen with no app was left as a grey rectangle")
    }

    /// The same newcomer gets its turn the moment any row leaves — its own
    /// `onAppear` will never fire again, so a row leaving has to be the cue.
    @Test
    func aWaitingPostIsMountedWhenARowLeaves() async throws {
        let world = try World()
        for index in 0..<SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.show("$post\(index)")
            try await Task.sleep(for: .milliseconds(20))
        }
        try await world.settle()
        world.show("$newcomer")
        try await world.settle()
        #expect(world.presented("$newcomer") == nil)

        world.hide("$post2")
        try await world.settle()

        #expect(world.presented("$newcomer") != nil, "the waiting post was not mounted")
        #expect(world.presented("$post2") == nil, "the post that left was not the one evicted")
        #expect(world.registry.liveHostCount == SpiralAppHostRegistry.defaultMaxLiveHosts)
        #expect(world.destroyed == 0, "an evicted host was destroyed rather than parked")
        #expect(world.hostsMade == SpiralAppHostRegistry.defaultMaxLiveHosts, "the newcomer did not take the parked host")
    }

    /// Cell recycling gives a post two rows for a moment: the new one enters
    /// the window BEFORE the old one leaves. With SwiftUI's hints this was
    /// invisible to the registry, and an aggressive scroll left the new row
    /// grey — the app's container was in the old row, which was gone. The
    /// newest surface must win, and the old one leaving must not count as
    /// the post leaving.
    @Test
    func aRecycledRowTakesTheAppFromTheRowItReplaces() async throws {
        let world = try World()
        world.show("$post0")
        try await world.settle()
        let container = try #require(world.presented("$post0"))

        // A second surface for the same post, while the first is still up.
        let replacement = SpiralAppSurface(frame: CGRect(x: 0, y: 300, width: 300, height: 200))
        replacement.registry = world.registry
        replacement.post = world.post
        replacement.eventID = "$post0"
        world.window.addSubview(replacement)
        try await world.settleOnReturn()

        #expect(replacement.presented === container, "the new row did not take the app")
        #expect(world.presented("$post0") == nil, "the old row still shows the app")

        // Now the old row goes. The post is still on screen.
        world.hide("$post0")
        #expect(replacement.presented === container, "the old row leaving took the app with it")
        #expect(world.registry.liveHostCount == 1, "the old row leaving was treated as the post leaving")

        // And it is still visible to eviction policy: fill the pool and the
        // recycled post must not be the one taken.
        for index in 1...SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.show("$other\(index)")
            try await Task.sleep(for: .milliseconds(20))
        }
        try await world.settle()
        #expect(replacement.presented === container, "a visible post was evicted because its surface was the replacement")
    }

    /// A VIEWER OUTRANKS A ROW. When the full-screen cover is up, the
    /// timeline is still in a window behind it, and the row re-asserts itself
    /// after every scroll settles. Before this, that first settle pulled the
    /// app out of the viewer and the reader was left looking at an empty
    /// screen — caught on two simulators, mid-drawing.
    @Test
    func aViewerKeepsTheAppWhenTheRowBehindItComesBack() async throws {
        let world = try World()
        world.show("$post0")
        try await world.settle()
        let container = try #require(world.presented("$post0"))

        // The cover goes up: a second surface, expanded, takes the app.
        let viewer = SpiralAppSurface(frame: CGRect(x: 0, y: 0, width: 402, height: 758))
        viewer.viewportMode = .expanded
        viewer.registry = world.registry
        viewer.post = world.post
        viewer.eventID = "$post0"
        world.window.addSubview(viewer)
        #expect(viewer.presented === container, "the viewer never got the app")

        // The row behind the cover re-asserts itself, as a scroll makes it do.
        let row = SpiralAppSurface(frame: CGRect(x: 0, y: 300, width: 322, height: 242))
        row.registry = world.registry
        row.post = world.post
        row.eventID = "$post0"
        world.window.addSubview(row)

        #expect(viewer.presented === container, "the row behind the cover took the app back")
        #expect(row.presented == nil, "the row took an app the viewer is showing")
    }

    /// SwiftUI recycles the UIKit view under a row: the same surface that
    /// showed post A is handed post B. Before this, A's container stayed
    /// inside it and B's row showed A's app — grey, since A had been told to
    /// stop painting when its row left. This was the "grey until it gets
    /// killed" the operator caught on an aggressive scroll.
    @Test
    func aSurfaceHandedANewPostDropsTheOldPostsApp() async throws {
        let world = try World()
        world.show("$a")
        try await world.settle()
        let surface = try #require(world.surface("$a"))
        let containerA = try #require(surface.presented)

        // The cell is recycled: same UIView, different post, still in window.
        surface.eventID = "$b"

        #expect(surface.presented == nil, "the recycled surface still shows the previous post's app")
        #expect(containerA.superview == nil, "A's container is inside a surface that now belongs to B")

        // B mounts into it; A is still live (it was not evicted, just unseen).
        try await world.settle()
        #expect(surface.presented != nil)
        #expect(surface.presented !== containerA, "B's row shows A's app")
        #expect(world.registry.liveHostCount == 2)
    }

    /// A timeline keeps rows in the hierarchy past the viewport, so "in a
    /// window" is not "on screen". With membership as the test, six posts
    /// reported themselves visible at once against a cap of four: none could
    /// be evicted, nothing on screen could get a turn, and every row that
    /// arrived kept its card. Measured in the room, not imagined.
    @Test
    func aRowPastTheViewportIsNotVisibleAndMayBeEvicted() async throws {
        let world = try World()
        for index in 0..<SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.show("$past\(index)")
            try await Task.sleep(for: .milliseconds(20))
        }
        try await world.settle()
        for index in 0..<SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.moveOffScreen("$past\(index)")
        }
        #expect(world.registry.liveHostCount == SpiralAppHostRegistry.defaultMaxLiveHosts,
                "the rows past the viewport were never started")

        world.show("$seen")
        try await world.settle()

        #expect(world.presented("$seen") != nil,
                "a row the reader can see was refused because rows past the viewport counted as visible")
    }

    /// A surface recycled to a new post while OFF screen used to keep the old
    /// post's registration. The registry reads "is this post visible" from the
    /// surface it was given, so when that view came back on screen showing the
    /// new post, the old one looked visible for ever: never evictable, the
    /// pool full of posts nobody could see, and every post actually on screen
    /// stuck with its card. This is the state the operator kept catching.
    @Test
    func aPostWhoseSurfaceWasRecycledOffScreenStopsLookingVisible() async throws {
        let world = try World()
        for index in 0..<SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.show("$old\(index)")
            try await Task.sleep(for: .milliseconds(20))
        }
        try await world.settle()
        #expect(world.registry.liveHostCount == SpiralAppHostRegistry.defaultMaxLiveHosts)

        // Every row leaves the screen and its view is recycled onto a new post
        // while off screen — which is what a fast scroll does.
        for index in 0..<SpiralAppHostRegistry.defaultMaxLiveHosts {
            let surface = try #require(world.surface("$old\(index)"))
            surface.removeFromSuperview()
            surface.eventID = "$recycled\(index)"
        }

        // A post the reader can actually see arrives. Every live app is off
        // screen, so there is room for it.
        world.show("$visible")
        try await world.settle()

        #expect(world.presented("$visible") != nil, "a visible post could not get a turn: the pool is full of ghosts")
    }

    /// A start interrupted by something that is not the app's fault — its slot
    /// taken while it was starting, the page churning under the call — used to
    /// leave the post as a card for ever, because every failure looked alike.
    /// Measured 2026-09-16: two posts ended a session that way, sitting on
    /// screen while everything around them ran.
    @Test
    func aStartInterruptedByContentionIsTriedAgain() async throws {
        let world = try World()
        world.failNextMount(SpiralAppTestError.superseded)

        world.show("$post0")
        // Twice: the first settle covers the failed start, the second the
        // turn it is given afterwards.
        try await world.settle()
        try await world.settle()

        #expect(world.presented("$post0") != nil, "an interrupted start was left as a card")
        #expect(world.mountAttempts >= 2, "the post was never given another turn")
    }

    /// A refused start is not contention: its own arming doesn't try again on
    /// the spot. The watchdog's next beat does (`aTransientRefusalIsStillTriedAgain`).
    @Test
    func aRefusedStartIsNotRetriedOnTheSpot() async throws {
        let world = try World()
        world.failNextMount(SpiralAppTestError.broken)

        world.show("$post0")
        let slot = world.registry.slot(for: "$post0", post: world.post)
        var beatsBeforeTheMount = 0
        try await syncEventually("the mount is refused", seconds: 30) {
            if world.mountAttempts == 0 {
                beatsBeforeTheMount = world.registry.watchdogTicks
            }
            return slot.failure != nil
        }

        #expect(world.presented("$post0") == nil)
        #expect(world.mountAttempts == 1)
        // Looked at as it fails: a second arming is the watchdog's only if it has had a beat since the mount.
        let beats = world.registry.watchdogTicks - beatsBeforeTheMount
        #expect(world.registry.armings <= 1 + beats, "a broken artifact was retried on the spot")
    }

    /// A row with a corner showing is not a row being read.
    ///
    /// Measured 2026-09-16 in an 874pt window of 235pt posts: five or six rows
    /// intersect the window at once, of which three or four are really visible.
    /// While a sliver counted as fully on screen it could not be evicted, so
    /// the posts under the reader's eye kept their cards — with hosts to spare
    /// held by rows nobody could see.
    @Test
    func aSliverAtTheEdgeGivesItsHostToAPostBeingRead() async throws {
        let world = try World(maxLiveHosts: 1)

        world.showPartly("$sliver", visible: 20)
        try await world.settle()
        #expect(world.presented("$sliver") != nil, "the only post on screen never got the only host")

        world.show("$read")
        try await world.settle()

        #expect(world.presented("$read") != nil, "a post in full view could not take a host from a sliver")
        #expect(world.presented("$sliver") == nil)
    }

    /// The other half of the same rule: near-equal shares keep their hosts,
    /// or two rows swap one host for as long as the reader keeps scrolling.
    @Test
    func twoRowsSharingTheViewDoNotSwapTheHostBackAndForth() async throws {
        let world = try World(maxLiveHosts: 1)

        world.showPartly("$upper", visible: 110)
        try await world.settle()
        #expect(world.presented("$upper") != nil)

        world.showPartly("$lower", visible: 100)
        try await world.settle()

        #expect(world.presented("$upper") != nil, "a host moved for a share barely different from its own")
        #expect(world.presented("$lower") == nil)
    }

    /// One web view cannot serve two apps. Stopping an app twice used to give
    /// its host back to the pool twice, and the pool then handed that one host
    /// to two apps: both showed it, each stole it from the other, and whichever
    /// lost was a grey rectangle the reader was looking at. Reachable in
    /// ordinary use — an eviction stops an app WHILE it is starting, and the
    /// start's own cleanup stops it again. Measured in the room: two posts
    /// trading one container twice a second, 181 times.
    @Test
    func aHostGivenBackTwiceIsParkedOnce() async {
        let counts = Counts()
        let pool = SpiralAppHostPool {
            counts.made += 1
            return FakeHost(counts: counts)
        }

        let host = pool.acquire()
        await pool.release(host)
        await pool.release(host)

        #expect(pool.parkedCount == 1, "one host was parked twice")

        let first = pool.acquire()
        let second = pool.acquire()
        #expect(first !== second, "two apps were handed the same host")
        #expect(counts.made == 2, "the pool served a host it had already given away")
    }

    /// M3: an app spinning in `while (true) {}` blocks the shell's own
    /// JavaScript, so its unmount never answers. The host is destroyed at
    /// the deadline instead of waited on, and never parked.
    @Test
    func aHostWhoseUnmountNeverReturnsIsDestroyedAtTheDeadline() async {
        let counts = Counts()
        counts.unmountHangs = true
        let pool = SpiralAppHostPool(unmountDeadline: .milliseconds(100)) {
            counts.made += 1
            return FakeHost(counts: counts)
        }

        let started = ContinuousClock.now
        let outcome = await pool.release(pool.acquire())

        #expect(outcome == .wedged)
        #expect(ContinuousClock.now - started < .seconds(2), "the release waited on the hung unmount")
        #expect(counts.destroyed == 1)
        #expect(pool.parkedCount == 0, "a wedged host was parked for the next app")
    }

    /// M3, as the reader meets it: a wedged app must not keep the next post
    /// from mounting, and a post that wedges twice stays a card.
    @Test
    func aWedgedAppDoesNotHoldUpTheNextPost() async throws {
        let world = try World(maxLiveHosts: 1, unmountDeadline: .milliseconds(100))
        world.show("$wedged")
        try await world.settle()
        #expect(world.presented("$wedged") != nil)

        world.wedgeUnmounts()
        world.hide("$wedged")
        world.show("$next")
        try await world.settle()

        #expect(world.presented("$next") != nil, "the eviction waited on an app that never left")
        #expect(world.destroyed >= 1, "the wedged host was kept")

        // A first wedge is a death and the post may run again; a second is
        // final, as for a content process killed twice.
        world.hide("$next")
        world.show("$wedged")
        try await world.settle()
        #expect(world.presented("$wedged") != nil, "one wedge was final")

        world.hide("$wedged")
        world.show("$next")
        try await world.settle()
        world.hide("$next")
        world.show("$wedged")
        try await world.settle()
        #expect(world.presented("$wedged") == nil, "a post that wedged twice was mounted again")
    }

    /// The instance refuses the second stop, which is where the double-park
    /// came from: an eviction takes an app down WHILE it is starting, and the
    /// start's own cleanup then takes it down again.
    @Test
    func stoppingAnAppTwiceGivesItsHostBackOnce() async {
        let counts = Counts()
        let pool = SpiralAppHostPool {
            counts.made += 1
            return FakeHost(counts: counts)
        }
        let instance = SpiralAppInstance(session: SilentSession(), pool: pool)

        await instance.stop()
        #expect(pool.parkedCount == 1)

        await instance.stop()
        #expect(pool.parkedCount == 1, "the second stop parked the same host again")

        // And the proof that matters: two apps never get one web view.
        let first = pool.acquire()
        let second = pool.acquire()
        #expect(first !== second, "two apps were handed the same host")
    }

    /// Two surfaces for one post can be in a window at once while a cell is
    /// recycled. The container can only be in one of them. When both were
    /// allowed to claim it from `layoutSubviews`, they took it from each other
    /// on every pass — 379,309 times in one run, which froze the app, and the
    /// loser was the grey row the reader was looking at.
    ///
    /// Only the registry's current surface is answered. Laying out the other
    /// one must change nothing at all.
    @Test
    func twoSurfacesForOnePostDoNotFightOverIt() async throws {
        let world = try World()
        world.show("$post0")
        try await world.settle()
        let first = try #require(world.surface("$post0"))
        let container = try #require(first.presented)

        let second = SpiralAppSurface(frame: CGRect(x: 0, y: 300, width: 300, height: 200))
        second.registry = world.registry
        second.post = world.post
        second.eventID = "$post0"
        world.window.addSubview(second)
        try await world.settleOnReturn()
        #expect(second.presented === container, "the newest surface in a window did not become the current one")

        // Laying either one out must MOVE nothing. Layout that mutates the
        // hierarchy re-enters itself: an earlier version asked the registry
        // for the app from `layoutSubviews`, and `present` → `addSubview` →
        // `didMoveToWindow` → `layoutSubviews` spun the app at 115% CPU.
        for _ in 0..<5 {
            first.setNeedsLayout()
            first.layoutIfNeeded()
            second.setNeedsLayout()
            second.layoutIfNeeded()
        }
        #expect(second.presented === container, "layout moved the app")
        #expect(first.presented == nil, "layout gave the app to the surface that lost")
    }

    /// A table keeps the cells it may reuse as hidden subviews, in the window
    /// and at the frame they last had. One that last showed this post asked for
    /// its app at the table's rest like any row, and won: the page drew in a
    /// cell nobody could see, and the row in sight stayed an empty grey frame
    /// (Dev-B, a finished tug-of-war, question 411).
    @Test
    func aHiddenRowDoesNotTakeTheAppFromTheRowInSight() async throws {
        let world = try World()
        world.showInTable("$post0")
        try await world.settle()
        let container = try #require(world.presented("$post0"))

        // Lying right under the row in sight, as a cell hidden in place does.
        let hidden = world.showHiddenInTable("$post0")
        #expect(hidden.visibleFraction == 0, "a hidden row counted as seen")
        #expect(!hidden.isOnScreen)

        // The table's rest has every surface in its window ask again.
        hidden.reclaim()
        try await world.settleOnReturn()
        #expect(world.presented("$post0") === container, "the hidden row took the app from the row in sight")
        #expect(hidden.presented == nil, "the app went into a row nobody can see")
        #expect(world.registry.slot(for: "$post0", post: world.post).phase == .ready)
    }

    /// The other half: a table can show a reused cell again, and hide the one
    /// it replaces, with no row entering or leaving its window. The row now in
    /// sight gets the app without waiting for the table to move and rest.
    @Test
    func aRowShownAgainInItsWindowGetsItsApp() async throws {
        let world = try World()
        world.showInTable("$post0")
        try await world.settle()
        let container = try #require(world.presented("$post0"))

        // The replacement arrives hidden, so it doesn't ask…
        let replacement = world.showHiddenInTable("$post0")
        try await world.settleOnReturn()
        #expect(replacement.presented == nil)

        // …then the table swaps them in place.
        try #require(world.surface("$post0")).isHidden = true
        try #require(replacement.superview).isHidden = false
        let deadline = ContinuousClock.now + .seconds(3)
        while replacement.presented !== container, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(replacement.presented === container, "the row in sight never got its app")
        #expect(world.presented("$post0") == nil)
        #expect(world.registry.slot(for: "$post0", post: world.post).phase == .ready, "the row in sight kept its cover")
    }

    /// An animated reload keeps two shown cells for one post. The second one,
    /// past the viewport under a still table, covers the post for a return that
    /// never comes; the row in sight, which never lost the app, is then adopted
    /// and lifts that cover rather than keep it over a live app (411 L1).
    @Test
    func aRowAdoptedWhileItShowsTheAppLiftsItsCover() async throws {
        let world = try World()
        world.showInTable("$post0")
        try await world.settle()
        let row = try #require(world.surface("$post0"))
        let container = try #require(row.presented)
        let slot = world.registry.slot(for: "$post0", post: world.post)
        #expect(slot.phase == .ready)

        // Read at once: the registry's watch may adopt the row in sight on its next tick.
        world.showInTable("$post0", below: 2000)
        #expect(row.presented === container, "the cell out of sight took the app")
        #expect(slot.phase == .away)

        // That cell's return finds it out of sight; the watch adopts the row in sight.
        let deadline = ContinuousClock.now + .seconds(3)
        while slot.phase != .ready, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(slot.phase == .ready, "the row in sight kept its cover over its own app")
        #expect(row.presented === container)
    }

    /// A row in sight under the full-screen viewer is the one row the watch
    /// leaves alone: the viewer keeps the app, also while its cover slides and
    /// it is out of sight (411 L3).
    @Test
    func theWatchLeavesTheViewerItsApp() async throws {
        let world = try World()
        world.showInTable("$post0")
        try await world.settle()
        let container = try #require(world.presented("$post0"))

        world.showViewer("$post0")
        try await world.settleOnReturn()
        let viewer = try #require(world.viewer("$post0"))
        #expect(viewer.presented === container)

        try await world.untilBeats(2)
        #expect(viewer.presented === container, "the watch gave the viewer's app to the row behind it")

        // Mid-slide: in the window, out of sight.
        viewer.frame.origin.y = world.window.bounds.height
        try await world.untilBeats(2)
        #expect(viewer.presented === container, "the watch took the app from a sliding viewer")
        #expect(world.presented("$post0") == nil)
    }

    /// The timeline hides its whole table while the opening rows load, and
    /// shows it again without a scroll. A post whose row arrived meanwhile was
    /// refused (hidden), so the registry has never heard of it; it still gets
    /// its app once the table is shown, not on the reader's first scroll.
    @Test
    func aPostFirstSeenInAHiddenTableStartsOnceTheTableShows() async throws {
        let world = try World()
        let row = world.showHiddenInTable("$post0")
        try await world.settle()
        #expect(world.registry.rememberedPostCount == 0, "a hidden row registered its post")
        #expect(row.presented == nil)

        try #require(row.superview).isHidden = false
        let deadline = ContinuousClock.now + .seconds(3)
        while row.presented == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(row.presented != nil, "the row stayed on its card until a scroll")
        #expect(world.registry.liveHostCount == 1)
    }

    /// Among posts NOT on screen, the coldest goes first — recency still
    /// decides, it just no longer decides against the reader.
    @Test
    func evictionTakesTheColdestOffScreenPost() async throws {
        let world = try World()
        for index in 0..<SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.show("$post\(index)")
            try await Task.sleep(for: .milliseconds(20))
        }
        try await world.settle()

        // All four scroll away; $post0 was wanted longest ago.
        for index in 0..<SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.hide("$post\(index)")
        }

        world.show("$newcomer")
        try await world.settle()
        #expect(world.presented("$newcomer") != nil)
        #expect(world.registry.liveHostCount == SpiralAppHostRegistry.defaultMaxLiveHosts)

        // A warmer post scrolling back finds its app still running and is
        // shown it at once — no mount. The coldest one was the one evicted,
        // and scrolling back to it starts from the card.
        let bindsBefore = world.hostsBound
        world.show("$post1")
        try await world.untilPresented("$post1")
        #expect(world.presented("$post1") != nil, "a warmer post was evicted instead")
        #expect(world.hostsBound == bindsBefore, "a running app was mounted again on return")

        world.show("$post0")
        try await world.settle()
        #expect(world.hostsBound == bindsBefore + 1, "the coldest post didn't start again from its card")
    }

    /// iOS kills the content processes of web views nobody is looking at, so a
    /// timeline holding several will meet this in ordinary use. Before this,
    /// the host logged the death and the row kept a correctly sized,
    /// permanently blank rectangle — reproduced on a simulator by killing the
    /// process by hand.
    @Test
    func anAppWhoseContentProcessDiesComesBack() async throws {
        let world = try World()
        world.show("$post0")
        try await world.settle()
        #expect(world.registry.liveHostCount == 1)

        world.killContentProcess()
        try await world.settle()

        #expect(world.registry.liveHostCount == 1, "the app did not come back after a first death")
        #expect(world.destroyed == 1, "a host whose process died was parked as if warm")

        // It started again, so this is a new life and not a second death in
        // one: iOS kills what a backgrounded app leaves, and it mustn't add up.
        world.killContentProcess()
        try await world.settle()

        #expect(world.registry.liveHostCount == 1, "one death was final after a good start")
    }

    /// Dying again before it has started is memory running out, not a
    /// transient reclaim, and a retry loop is the worst answer to that.
    @Test
    func aPostThatDiesTwiceBeforeStartingBacksOff() async throws {
        let world = try World()
        world.blockStart()
        world.show("$post0")
        try await world.settle()

        world.killContentProcess()
        try await world.settle()
        let made = world.hostsMade
        world.killContentProcess()
        world.unblockStart()
        // Past the watchdog's beat, which used to start it again regardless.
        try await world.untilBeats(2)

        #expect(world.registry.liveHostCount == 0, "a second death was retried at once")
        #expect(world.hostsMade == made)
        #expect(world.registry.slot(for: "$post0", post: world.post).failure == .temporary, "losing its page twice is not a post that can't start")

        world.registry.endBackOffForTesting("$post0")
        try await world.untilBeats(1)
        #expect(world.registry.liveHostCount == 1, "a second death was final")
    }

    /// An eviction used to cost a whole new web view. Now the evicted app's
    /// host is parked and the next app takes it — one host made, two apps
    /// served.
    @Test
    func anEvictedHostIsReusedByTheNextApp() async throws {
        let world = try World()
        world.show("$post0")
        try await world.settle()
        let first = try #require(world.lastHost)
        #expect(world.hostsMade == 1)

        world.hide("$post0")
        // The pool is full of on-screen apps only when the cap is reached;
        // here we force the eviction by filling to the cap and beyond.
        for index in 1...SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.show("$post\(index)")
            try await Task.sleep(for: .milliseconds(20))
        }
        try await world.settle()

        #expect(world.presented("$post0") == nil, "$post0 was not evicted")
        #expect(world.hostsMade == SpiralAppHostRegistry.defaultMaxLiveHosts, "the evicted host was not reused")
        #expect(world.destroyed == 0, "a host was destroyed instead of parked")
        #expect(first.unmounts == 1)
        #expect(world.registry.liveHostCount == SpiralAppHostRegistry.defaultMaxLiveHosts)
    }

    /// The invariant the pool must not weaken: an app sees only the state of
    /// the post it is mounted on. A host that has been given back answers
    /// nobody until the next app binds it — there is no window in which it
    /// could still reach the session it served a moment ago.
    @Test
    func aParkedHostCannotReachTheSessionItServed() async throws {
        let world = try World()
        world.show("$post0")
        try await world.settle()
        let host = try #require(world.lastHost)
        #expect(host.boundHandler != nil, "a mounted host must be bound")

        world.registry.releaseAll()
        try await world.settleOnReturn()

        #expect(host.boundHandler == nil, "a released host is still bound to its old session")
    }

    /// Warm hosts are still a process each, so the pool keeps a few and no more.
    ///
    /// Tested on the pool itself: through the registry, every eviction parks
    /// one host that the very next newcomer takes, so the cap is never
    /// reached that way. It is reached when several apps stop at once.
    @Test
    func thePoolKeepsAFewWarmHostsAndDestroysTheRest() async {
        let counts = Counts()
        let pool = SpiralAppHostPool {
            counts.made += 1
            return FakeHost(counts: counts)
        }

        let hosts = (0..<4).map { _ in pool.acquire() }
        #expect(counts.made == 4)

        for host in hosts {
            await pool.release(host)
        }

        #expect(pool.parkedCount == SpiralAppHostPool.maxParked)
        #expect(counts.destroyed == 4 - SpiralAppHostPool.maxParked, "hosts beyond the cap were parked, not destroyed")

        _ = pool.acquire()
        _ = pool.acquire()
        #expect(counts.made == 4, "a warm host was available and a new one was built instead")
        #expect(pool.parkedCount == 0)

        _ = pool.acquire()
        #expect(counts.made == 5, "the pool was empty and no host was built")
    }

    /// The moment nothing covered: `releaseAll` worked and nobody called it.
    ///
    /// Measured on a simulator before this existed — leaving a room with three
    /// posts running left three `WKWebView`s and their WebContent processes
    /// alive, and three visits to the one room left nine. The registry's own
    /// deallocation cannot be the signal, because it was still held; the
    /// timeline's is, through `SpiralAppTeardown`.
    @Test
    func theAppsGoWhenTheThingThatOwnsThemDoes() async throws {
        let world = try World()
        for index in 0..<3 {
            world.show("$post\(index)")
        }
        try await world.settle()
        #expect(world.registry.liveHostCount == 3)

        var teardown: SpiralAppTeardown? = SpiralAppTeardown(registry: world.registry)
        _ = teardown
        teardown = nil
        try await world.settleOnReturn()

        #expect(world.registry.liveHostCount == 0)
        #expect(world.destroyed == 3, "the hosts were dropped rather than destroyed")
    }

    /// A sheet of ours over the room (the catalogue, a generation thread):
    /// the rows under it are still "on screen" to every measure the registry
    /// has, and the room kept all its apps running under the catalogue —
    /// WebContent processes nobody could see (§ 5.80). Covered, nothing runs
    /// and nothing starts, the warm hosts included; uncovered, the posts on
    /// screen come back.
    @Test
    func aRoomUnderOurSheetRunsNothingAndComesBackAfter() async throws {
        let world = try World()
        for index in 0..<3 {
            world.show("$post\(index)")
        }
        try await world.settle()
        #expect(world.registry.liveHostCount == 3)

        world.registry.setCovered(true)
        try await world.settleOnReturn()
        #expect(world.registry.liveHostCount == 0)
        #expect(world.presented("$post0") == nil, "a row under the sheet still showed its app")
        #expect(world.registry.pool.parkedCount == 0, "the warm hosts outlived the room being covered")

        // A row arriving under the sheet, and the watchdog's beats, ask
        // for nothing.
        world.show("$post3")
        try await world.untilBeats(2)
        #expect(world.registry.liveHostCount == 0, "a post started under the sheet")

        world.registry.setCovered(false)
        try await world.settle()
        #expect(world.registry.liveHostCount == 4)
        #expect(world.presented("$post3") != nil)
    }

    @Test
    func releasingEverythingLeavesNothingLive() async throws {
        let world = try World()
        for index in 0..<3 {
            world.show("$post\(index)")
        }
        try await world.settle()

        world.registry.releaseAll()
        try await world.settleOnReturn()

        #expect(world.registry.liveHostCount == 0)
        #expect(world.destroyed == 3)
    }

    @Test
    func scrollingPastManyPostsDoesNotAccumulateThemForEver() throws {
        // An entry outlives its host so eviction can pick the coldest. Nothing
        // bounded it, so a long room would leave one per post ever seen.
        let world = try World()

        for index in 0..<(SpiralAppHostRegistry.maxRememberedPosts * 2) {
            world.show("$scrolled\(index)")
            world.hide("$scrolled\(index)")
        }

        #expect(world.registry.rememberedPostCount <= SpiralAppHostRegistry.maxRememberedPosts)
    }

    // MARK: - A running app hears about someone else's action

    @Test
    func aStateChangeReachesTheRunningApp() async throws {
        // The gap this test exists for: an app only ever learns state by
        // asking, and it asks once at mount. Measured between two simulators
        // before the push existed — the feed delivered, the session folded, and
        // the app went on showing the old number until its row was rebuilt.
        let world = try World()
        world.show("$live")
        try await world.settle()

        let host = try #require(world.lastHost)
        let pushed = host.pushes.filter { $0["kind"] as? String == "state.changed" }

        #expect(pushed.isEmpty == false, "a mounted app was never told the state")
    }

    @Test
    func theAppIsToldTheSequenceAndNotJustTheState() async throws {
        // `seq` is what lets the SDK drop its optimistic copy; a push without
        // it would leave an app unable to tell its own write from anyone else's.
        let world = try World()
        world.show("$live")
        try await world.settle()

        let host = try #require(world.lastHost)
        let pushed = try #require(host.pushes.last { $0["kind"] as? String == "state.changed" })

        #expect(pushed["seq"] is Int)
        #expect(pushed["state"] != nil)
    }

    /// A push from a re-read of history carries `catchUp: true`; a live one
    /// carries no such field (shell README § Pushes), so the post animates
    /// only what happens while it is on screen.
    @Test
    func aPushCatchingUpIsMarkedAndALiveOneIsNot() async throws {
        let counts = Counts()
        let pool = SpiralAppHostPool {
            counts.made += 1
            return FakeHost(counts: counts)
        }
        let session = ScriptedSession()
        let instance = SpiralAppInstance(session: session, pool: pool)
        let host = try #require(counts.lastHost as? FakeHost)

        session.subject.send(.init(stateJSON: #"{"n":3}"#, seq: 3, readiness: .ready, summary: nil, catchUp: true))
        session.subject.send(.init(stateJSON: #"{"n":4}"#, seq: 4, readiness: .ready, summary: nil))
        for _ in 0..<50 where host.pushes.count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }

        let pushed = host.pushes.filter { $0["kind"] as? String == "state.changed" }
        try #require(pushed.count == 2)
        let marks = pushed.map { $0["catchUp"] as? Bool }
        #expect(Set(marks.map { $0 ?? false }) == [true, false])
        let live = try #require(pushed.first { $0["seq"] as? Int == 4 })
        let caughtUp = try #require(pushed.first { $0["seq"] as? Int == 3 })
        #expect(caughtUp["catchUp"] as? Bool == true)
        #expect(live["catchUp"] == nil, "a live push carried the mark")
        await instance.stop()
    }

    @Test
    func theRowIsGivenTheViewBeforeTheAppStarts() async throws {
        // A `WKWebView` that is not in a window has no viewport to render into.
        // Mounting first and showing after left an app running in a detached,
        // zero-sized frame: the row stayed grey until it was scrolled away and
        // rebuilt. Measured on a simulator before this order was swapped.
        let world = try World()
        world.blockStart()

        world.show("$early")
        try await world.settle()

        #expect(world.presented("$early") != nil,
                "the row had nothing to show while the app was starting")

        world.unblockStart()
    }

    // MARK: - What a post says when it is not running

    @Test
    func anEvictedPostKeepsTheLastThingItSaid() async throws {
        // The line exists to be read where the app is not running, so losing it
        // when the app is taken down would defeat the point of having it.
        let world = try World()
        world.show("$said")
        try await world.settle()

        let slot = world.registry.slot(for: "$said", post: world.post)
        let moment = Date(timeIntervalSince1970: 1_798_761_600)
        slot.reportForTesting(summaryLine: "3 of 5 have voted", countdown: moment)

        // Evicted rather than merely scrolled past: leaving the screen no
        // longer takes an app down, so filling the pool is the only way to
        // reach the state this test is about.
        world.hide("$said")
        for index in 0..<SpiralAppHostRegistry.defaultMaxLiveHosts {
            world.show("$other\(index)")
            try await Task.sleep(for: .milliseconds(20))
        }
        try await world.settle()

        #expect(slot.phase == .waiting, "the app is still mounted")
        #expect(slot.summaryLine == "3 of 5 have voted")
        #expect(slot.summaryCountdown == moment, "the card forgot what it counts down to")
    }

    // MARK: - A post that may not run is still read (§ 5.79)

    /// A reader who hid media gets no app — somebody else's code is not run
    /// for them — but what the post last SAID is data: the card shows the
    /// newest line and counts down to its moment, read from the room, with no
    /// web view and no place in the pool.
    @Test
    func aPostThatMayNotRunStillSaysItsLineAndCountsDown() async throws {
        let world = try World()
        world.room.loadSpiralAppRelationsForReturnValue = .success([Self.action(on: "$quiet",
                                                                                line: "3 are waiting",
                                                                                countdownTo: "2027-01-01T00:00:00.000Z")])

        world.show("$quiet", mayRun: false)
        try await world.settle()

        let slot = world.registry.slot(for: "$quiet", post: world.post)
        #expect(world.hostsMade == 0, "a post that may not run was given a web view")
        #expect(world.mountAttempts == 0)
        #expect(slot.phase == .waiting)
        #expect(slot.summaryLine == "3 are waiting")
        #expect(slot.summaryCountdown == Date(timeIntervalSince1970: 1_798_761_600))

        // Gone from the screen: the card keeps what it said.
        world.hide("$quiet")
        try await world.settle()
        #expect(slot.summaryLine == "3 are waiting")
    }

    // MARK: - A mount that never answers (§ 7 #19)

    /// A mount the frame never answers is bounded by the host
    /// (`mountDeadline`) and arrives here as `timedOut`: the row keeps
    /// its card, never uncovering a frame the app did not draw into.
    @Test
    func aMountThatNeverAnswersLeavesTheCard() async throws {
        let world = try World()
        world.failNextMount(SpiralAppHostError.timedOut)

        world.show("$silent")
        let slot = world.registry.slot(for: "$silent", post: world.post)
        // The moment it fails, and not a settle later: the watchdog's next beat starts it again.
        try await syncEventually("the mount fails", seconds: 30) { slot.failure != nil }

        #expect(slot.phase == .waiting, "the card lifted off an app that never drew")
        #expect(world.presented("$silent") == nil, "a frame nobody drew into was left in the row")
        #expect(world.registry.liveHostCount == 0)
    }

    /// One action on `post`, carrying a summary — the raw event a session reads.
    private static func action(on post: String, line: String, countdownTo: String) -> String {
        """
        {"type":"com.spiral.app.action","event_id":"$act-\(post)","sender":"@a:spiral.md",
         "origin_server_ts":1700000000000,
         "content":{"m.relates_to":{"rel_type":"m.reference","event_id":"\(post)"},
                    "op":{"set":{"path":"lastTouch","value":"@a:spiral.md"}},
                    "seq":1,
                    "summary":{"line":"\(line)","countdown_to":"\(countdownTo)"}}}
        """
    }

    // MARK: - A post that cannot be fetched keeps its quiet card

    @Test
    func anArtifactThatCannotBeFetchedMountsNothing() async throws {
        let world = try World()
        world.loader.loadMediaContentForSourceClosure = nil
        world.loader.loadMediaContentForSourceThrowableError = MediaLoaderError.unexpectedResponse

        world.show("$broken")
        try await world.settle()

        #expect(world.registry.liveHostCount == 0)
        #expect(world.presented("$broken") == nil)
        #expect(world.registry.slot(for: "$broken", post: world.post).failure == .failedToStart)
    }

    /// The watchdog asks for a visible post with no app every half second,
    /// which for a failed download was a request every 0.75 s for as long as
    /// the row stayed.
    @Test
    func aFailedDownloadIsNotAskedForOnTheWatchdogsBeat() async throws {
        let world = try World()
        // Through the closure: the mock throws its own error before it counts.
        world.loader.loadMediaContentForSourceClosure = { _ in throw MediaLoaderError.unexpectedResponse }

        world.show("$broken")
        try await world.settle()
        try await world.untilBeats(3)

        #expect(world.loader.loadMediaContentForSourceCallsCount == 1)
    }

    // MARK: - What a post that failed says (lane AY, operator 2026-12-05)

    @Test("A failed post's card names the failure and offers Retry; a phone that can't play the post only says so")
    func aFailedPostSaysWhy() {
        typealias Card = InteractivePostRoomTimelineView
        #expect(Card.problem(isRuntimeSupported: true, needsNewerApp: false, failure: .failedToStart)
            == .init(line: UntranslatedL10n.screenPostFailedToStart, offersRetry: true))
        #expect(Card.problem(isRuntimeSupported: true, needsNewerApp: false, failure: .temporary)
            == .init(line: UntranslatedL10n.screenPostTryAgainLater, offersRetry: true))
        #expect(Card.problem(isRuntimeSupported: true, needsNewerApp: false, failure: nil) == nil)

        let needsUpdate = Card.Problem(line: UntranslatedL10n.spiralAppNeedsUpdate, offersRetry: false)
        for failure in [nil, .failedToStart, .temporary] as [SpiralAppSlot.Failure?] {
            #expect(Card.problem(isRuntimeSupported: false, needsNewerApp: false, failure: failure) == needsUpdate)
            #expect(Card.problem(isRuntimeSupported: true, needsNewerApp: true, failure: failure) == needsUpdate)
        }
    }

    @Test("Retry starts a post that couldn't start again at once, without waiting out the back-off")
    func retryStartsAFailedPostAgain() async throws {
        let world = try World()
        let bytes = world.loader.loadMediaContentForSourceClosure
        world.loader.loadMediaContentForSourceClosure = { _ in throw MediaLoaderError.unexpectedResponse }
        world.show("$broken")
        try await world.settle()
        let slot = world.registry.slot(for: "$broken", post: world.post)
        #expect(slot.failure == .failedToStart)

        // The first back-off is two seconds: a start inside the settle below is Retry's.
        world.loader.loadMediaContentForSourceClosure = bytes
        world.registry.retry(eventID: "$broken")
        try await world.settle()

        #expect(world.registry.liveHostCount == 1, "Retry waited out the back-off")
        #expect(slot.failure == nil)
        #expect(slot.phase == .ready)
    }

    @Test("Retry starts a post stopped by a temporary failure again")
    func retryStartsATemporarilyFailedPostAgain() async throws {
        let world = try World()
        world.room.loadSpiralAppRelationsForReturnValue = .failure(.sdkError(SpiralAppTestError.broken))
        world.show("$unread")
        try await world.settle()
        let slot = world.registry.slot(for: "$unread", post: world.post)
        #expect(slot.failure == .temporary)

        world.room.loadSpiralAppRelationsForReturnValue = .success([])
        world.registry.retry(eventID: "$unread")
        try await world.settle()

        #expect(slot.phase == .ready, "Retry waited out the back-off")
        #expect(slot.failure == nil)
    }

    @Test("A failure's words stay while the post tries again, until a start works")
    func aFailureStaysUntilAStartWorks() async throws {
        let world = try World()
        let bytes = world.loader.loadMediaContentForSourceClosure
        world.loader.loadMediaContentForSourceClosure = { _ in throw MediaLoaderError.unexpectedResponse }
        world.show("$broken")
        try await world.settle()
        let slot = world.registry.slot(for: "$broken", post: world.post)

        world.loader.loadMediaContentForSourceClosure = bytes
        world.holdArtifact()
        world.registry.retry(eventID: "$broken")
        try await world.settle()
        #expect(slot.phase == .loading)
        #expect(slot.failure == .failedToStart, "the card forgot why while it was trying again")

        world.releaseArtifact()
        try await world.settle()
        #expect(slot.phase == .ready)
        #expect(slot.failure == nil)
    }

    @Test("A start the runtime refused says the post couldn't start")
    func aRefusedStartSaysItCouldNotStart() async throws {
        let world = try World()
        world.failNextMount(SpiralAppTestError.broken)

        world.show("$refused")
        let slot = world.registry.slot(for: "$refused", post: world.post)
        // Not a settle later: a start that works on the watchdog's next beat takes the words away.
        try await syncEventually("the mount is refused", seconds: 30) { slot.failure != nil }

        #expect(slot.failure == .failedToStart)
    }

    @Test("Retry while the post is already being tried again starts nothing more")
    func retryDuringAnArmingDoesNothing() async throws {
        let world = try World()
        world.room.loadSpiralAppRelationsForReturnValue = .failure(.sdkError(SpiralAppTestError.broken))
        world.show("$unread")
        try await world.settle()
        world.room.loadSpiralAppRelationsForReturnValue = .success([])
        let attempts = world.mountAttempts

        world.registry.retry(eventID: "$unread")
        world.registry.retry(eventID: "$unread")
        try await world.settle()

        #expect(world.mountAttempts == attempts + 1, "two taps started the post twice")
    }

    @Test("Retry in a row that may not run its app (media hidden) starts nothing")
    func retryWithMediaHiddenDoesNothing() async throws {
        let world = try World()
        world.loader.loadMediaContentForSourceClosure = { _ in throw MediaLoaderError.unexpectedResponse }
        world.show("$broken")
        try await world.settle()
        let fetches = world.loader.loadMediaContentForSourceCallsCount

        world.surface("$broken")?.mayRunAutomatically = false
        world.registry.retry(eventID: "$broken")
        try await world.settle()

        #expect(world.loader.loadMediaContentForSourceCallsCount == fetches)
    }

    @Test("A failed post that then wedges its host twice offers no Retry, and Retry starts nothing")
    func aWedgedPostOffersNoRetry() async throws {
        let world = try World(unmountDeadline: .milliseconds(100))
        let bytes = world.loader.loadMediaContentForSourceClosure
        world.loader.loadMediaContentForSourceClosure = { _ in throw MediaLoaderError.unexpectedResponse }
        world.show("$post0")
        try await world.settle()
        let slot = world.registry.slot(for: "$post0", post: world.post)
        #expect(slot.failure == .failedToStart)

        // Two tries the runtime refuses, each of whose hosts never leaves.
        world.loader.loadMediaContentForSourceClosure = bytes
        world.wedgeUnmounts()
        world.failNextMount(SpiralAppTestError.broken)
        world.failNextMount(SpiralAppTestError.broken)
        world.registry.retry(eventID: "$post0")
        try await world.settle()
        world.registry.retry(eventID: "$post0")
        try await world.settle()
        #expect(slot.failure == nil, "a post nothing will start again still offered Retry")

        let attempts = world.mountAttempts
        world.registry.retry(eventID: "$post0")
        try await world.settle()
        #expect(world.mountAttempts == attempts, "Retry started a wedged post")
    }

    @Test("Retry on a post that is running starts nothing")
    func retryOnARunningPostDoesNothing() async throws {
        let world = try World()
        world.show("$post0")
        try await world.settle()
        let attempts = world.mountAttempts

        world.registry.retry(eventID: "$post0")
        try await world.settle()

        #expect(world.mountAttempts == attempts)
        #expect(world.registry.liveHostCount == 1)
    }

    // MARK: - A post asking for what this app can't give (lane BD, 2026-12-05; Rust's verdict since 1.0.5)

    /// AGENT-PLATFORM (1.0.5): Rust refuses it as not granted (`spiralPostMountVerdict`): the ordinary can't-open card,
    /// as agreed with Android (posts-crate plan, P2, 2026-12-07), where lane BD said «Update the app». Still no page.
    /// On the registry's clock: its settle passes when the test says so, and the watch beats only when it is run.
    @Test("A post asking for a capability this app lacks shows the can't-open card, and no watchdog cycle takes a page for it")
    func aCapabilityRefusalTakesNoPage() async throws {
        let world = try World(clock: SteppedClock())
        let post = try world.post(asking: ["state.shared.read", "state.future.read"])

        try await Self.refuse("$future", post, in: world)
        // Four beats of the watchdog, its back-off over.
        world.registry.endBackOffForTesting("$future")
        for _ in 0..<4 {
            try await world.runInvariantWatch()
            try await world.pass(SpiralAppHostRegistry.settleBeforeMount)
        }

        let slot = world.registry.slot(for: "$future", post: post)
        #expect(slot.failure == .failedToStart, "a post refused by Rust's verdict didn't say it couldn't start")
        #expect(!slot.needsNewerApp, "a refusal is not a newer runtime")
        #expect(world.hostsBound == 0, "a post that can never run took a page \(world.hostsBound) times")
        #expect(world.registry.liveHostCount == 0)
        #expect(slot.phase == .waiting)
    }

    @Test("Retry on a post refused for a capability takes no page")
    func aCapabilityRefusalRetryTakesNoPage() async throws {
        let world = try World()
        let post = try world.post(asking: ["state.future.read"])
        world.show("$future", post: post)
        try await world.settle()
        let slot = world.registry.slot(for: "$future", post: post)

        let problem = InteractivePostRoomTimelineView.problem(isRuntimeSupported: post.isRuntimeSupported,
                                                              needsNewerApp: slot.needsNewerApp,
                                                              failure: slot.failure)
        #expect(problem == .init(line: UntranslatedL10n.screenPostFailedToStart, offersRetry: true))

        let bound = world.hostsBound
        world.registry.retry(eventID: "$future")
        try await world.settle()
        #expect(world.hostsBound == bound, "Retry ran a post Rust refuses")
        #expect(world.registry.slot(for: "$future", post: post).failure == .failedToStart)
    }

    @Test("An edit of a post that needed a newer app is judged afresh, and runs when it can")
    func anEditClearsTheNeedForANewerApp() async throws {
        let world = try World()
        let asking = try world.post(manifestJSON: #"{"app_id":"conformance","runtime":"9","entry":"app.jsx"}"#)
        world.show("$post", post: asking)
        try await world.settle()
        let slot = world.registry.slot(for: "$post", post: asking)
        #expect(slot.needsNewerApp)

        world.surface("$post")?.post = world.post
        try await world.settle()

        #expect(!slot.needsNewerApp, "the edit kept the old version's verdict")
        #expect(world.presented("$post") != nil, "the edit that can run never ran")
    }

    @Test("The old version's artifact, arriving after an edit, doesn't mark the edit as needing a newer app")
    func anOldArtifactArrivingAfterAnEditIsIgnored() async throws {
        let world = try World()
        let asking = try world.post(manifestJSON: #"{"app_id":"conformance","runtime":"9","entry":"app.jsx"}"#)
        world.holdArtifact()
        world.show("$post", post: asking)
        try await world.settle()

        world.surface("$post")?.post = world.post
        world.releaseArtifact()
        try await world.settle()
        try await world.settle()

        let slot = world.registry.slot(for: "$post", post: world.post)
        #expect(!slot.needsNewerApp, "the old version's verdict landed on the edit")
        #expect(world.presented("$post") != nil)
    }

    @Test("A mount that failed for a reason a fresh host may cure is still tried again by itself")
    func aTransientRefusalIsStillTriedAgain() async throws {
        let world = try World()
        world.failNextMount(SpiralAppTestError.broken)

        world.show("$post0")
        let slot = world.registry.slot(for: "$post0", post: world.post)
        try await syncEventually("the mount fails", seconds: 30) { slot.failure != nil }
        #expect(slot.failure == .failedToStart)
        #expect(!slot.needsNewerApp)

        // No Retry: the watchdog's next beat is what starts it.
        try await syncEventually("a failure a fresh host may cure is tried again", seconds: 30) { slot.phase == .ready }
        #expect(world.mountAttempts == 2)
        #expect(slot.phase == .ready)
        #expect(slot.failure == nil)
    }

    #endif
}

// The struct is at SwiftLint's length limit; later suites go in extensions.
extension SpiralAppHostRegistryTests {
    #if DEBUG

    // MARK: - Where the capability check stands, and a fetch an edit outdated (lane BG, 2026-12-06)

    @Test("A running app keeps its host when a post this app can't give what it asks for comes into view")
    func aCapabilityRefusalTakesNoRunningAppsHost() async throws {
        let world = try World(maxLiveHosts: 1)
        world.show("$running")
        try await world.settle()
        #expect(world.presented("$running") != nil)
        // Out of sight, so `makeRoom` would hand its host to a newcomer.
        world.hide("$running")

        let future = try world.post(asking: ["state.future.read"])
        world.show("$future", post: future)
        try await world.settle()
        #expect(world.registry.slot(for: "$future", post: future).failure == .failedToStart)
        #expect(world.registry.liveHostCount == 1, "a post that can never run took the only host")

        let attempts = world.mountAttempts
        world.show("$running")
        try await world.untilPresented("$running")
        #expect(world.mountAttempts == attempts, "the running app was stopped for a post that can never run")
    }

    @Test("The old version's fetch failing after an edit leaves the edited post running, with no failure")
    func anOldFetchFailingAfterAnEditIsIgnored() async throws {
        let world = try World()
        let edited = try world.editedPost()
        world.holdThenFailArtifact(except: "edited")
        world.show("$post")
        try await world.settle()
        // The old version's fetch is under way: cancelling its arming no longer stops it.
        #expect(world.registry.slot(for: "$post", post: world.post).phase == .loading)

        world.surface("$post")?.post = edited
        try await world.untilPresented("$post")
        #expect(world.presented("$post") != nil, "the edit never ran")

        world.releaseArtifact()
        try await world.settle()

        let slot = world.registry.slot(for: "$post", post: edited)
        #expect(slot.failure == nil, "the old version's failure landed on the edit")
        #expect(slot.phase == .ready, "the old version's failure put the running edit back to its card")
        #expect(world.presented("$post") != nil)
    }

    @Test("An edit landing while the old version waits for the table to stop runs the edit, not the old version")
    func anOldArtifactWaitingForTheTableIsDroppedAfterAnEdit() async throws {
        let world = try World()
        let edited = try world.editedPost()
        world.holdArtifact()
        world.showInTable("$post")
        let slot = world.registry.slot(for: "$post", post: world.post)
        try await syncEventually("the old version's download starts", seconds: 30) { slot.phase == .loading }

        // The old version arrives under a moving table and waits for it; the edit lands meanwhile.
        world.holdTable()
        world.releaseArtifact()
        try await Task.sleep(for: .milliseconds(150))
        #expect(world.registry.scrollWatch.isMoving, "the table stopped before the edit; this test proves nothing then")
        world.surface("$post")?.post = edited
        // The surface reports an edit a turn of the main queue later; the registry puts the post back to its card for it. A mount
        // under the moving table is the old version's: the checks below say so.
        try await syncEventually("the edit reaches the registry", seconds: 30) { slot.phase == .waiting || world.mountAttempts > 0 }
        world.releaseTable()
        try await world.settle()

        #expect(world.mountedDigests.last == edited.digest.lowercased(), "the old version ran in the edited post's row")
        #expect(!world.mountedDigests.contains(world.post.digest.lowercased()), "the old version took a host after the edit")
    }

    /// The row's leaving cancels its start, and a cancelled wait for the table ends at once: the download that came back
    /// found the row on screen again and mounted under the finger.
    @Test("A row that left and came back during the download mounts once the table is still, not under the finger")
    func aRowThatCameBackDuringTheDownloadWaitsForTheTable() async throws {
        let world = try World()
        world.holdArtifact()
        world.showInTable("$post")
        let slot = world.registry.slot(for: "$post", post: world.post)
        try await syncEventually("the download starts", seconds: 30) { slot.phase == .loading }

        world.holdTable()
        world.hide("$post")
        world.showInTable("$post")
        world.releaseArtifact()
        try await Task.sleep(for: .milliseconds(200))
        #expect(world.registry.scrollWatch.isMoving)
        #expect(world.mountAttempts == 0, "the post was mounted under a moving table")

        world.releaseTable()
        try await syncEventually("the post mounts once the table is still", seconds: 30) { slot.phase == .ready }
        #expect(world.presented("$post") != nil)
        #expect(world.mountAttempts == 1)
    }

    @Test("A row that left for good during the download is back on its card, also if it came back once meanwhile", arguments: [false, true])
    func aRowThatLeftDuringTheDownloadIsBackOnItsCard(afterComingBack: Bool) async throws {
        let world = try World()
        world.holdArtifact()
        world.showInTable("$post")
        let slot = world.registry.slot(for: "$post", post: world.post)
        try await syncEventually("the download starts", seconds: 30) { slot.phase == .loading }

        if afterComingBack {
            // The first start ends here and leaves the post to the second one, which waits for the table.
            world.holdTable()
            world.hide("$post")
            world.showInTable("$post")
            world.releaseArtifact()
            try await Task.sleep(for: .milliseconds(150))
        }
        world.hide("$post")
        world.releaseArtifact()
        try await syncEventually("the start is given up", seconds: 30) { slot.phase == .waiting }
        #expect(world.mountAttempts == 0)
    }

    @Test("A row that left and came back while its first start waited for an eviction keeps the app its second start ran")
    func aRowThatCameBackDuringAnEvictionKeepsItsApp() async throws {
        let world = try World(maxLiveHosts: 1, unmountDeadline: .milliseconds(1500))
        world.show("$other")
        try await world.settle()
        #expect(world.presented("$other") != nil)
        let mountsBefore = world.mountAttempts
        world.hide("$other")
        world.wedgeUnmounts()

        // The first start is in `makeRoom`, waiting for `$other` to leave.
        world.show("$post")
        try await syncEventually("`$other` is evicted", seconds: 30) { world.registry.liveHostCount == 0 }
        world.hide("$post")
        world.show("$post")
        let slot = world.registry.slot(for: "$post", post: world.post)
        try await syncEventually("the second start runs the post", seconds: 30) { slot.phase == .ready }
        #expect(world.destroyed == 0, "the first start had gone on already; this test proves nothing then")

        // Past the deadline, when the first start's `makeRoom` returns.
        try await syncEventually("`$other` is given up on", seconds: 30) { world.destroyed == 1 }
        try await world.settle()

        #expect(slot.phase == .ready, "the first start put the card over the running app")
        #expect(world.presented("$post") != nil)
        #expect(world.mountAttempts == mountsBefore + 1, "the first start mounted the post again")
        #expect(world.registry.liveHostCount == 1)
    }

    @Test("An edit landing while the old version waits for an eviction runs the edit, not the old version")
    func anOldArtifactWaitingForAnEvictionIsDroppedAfterAnEdit() async throws {
        let world = try World(maxLiveHosts: 1, unmountDeadline: .milliseconds(800))
        let edited = try world.editedPost()
        world.show("$other")
        try await world.settle()
        #expect(world.presented("$other") != nil)
        // `$other` runs the same old version; only mounts after it count.
        let mountsBefore = world.mountedDigests.count
        world.hide("$other")
        world.wedgeUnmounts()
        // The edit's own download waits until the old version is out of `makeRoom`, or it takes the host first.
        world.holdArtifact(only: "edited")

        // The old version is past the table's rest and in `makeRoom`, waiting for `$other` to leave.
        world.show("$post")
        let deadline = ContinuousClock.now + .seconds(3)
        while world.registry.liveHostCount > 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(world.registry.liveHostCount == 0, "nothing was evicted for the post; this test proves nothing then")
        world.surface("$post")?.post = edited
        // Past the 800 ms deadline, when the old version's `makeRoom` returns.
        try await world.until("`$other` is given up on") { world.destroyed == 1 }
        try await world.settle()
        world.releaseArtifact()
        try await world.settle()
        try await world.settle()

        let mountsAfter = world.mountedDigests.dropFirst(mountsBefore)
        #expect(!mountsAfter.contains(world.post.digest.lowercased()), "the old version took a host after the edit")
        #expect(mountsAfter.last == edited.digest.lowercased(), "the edit never ran")
        #expect(world.registry.slot(for: "$post", post: edited).phase == .ready)
    }

    #endif

    // MARK: - The bridge as bound (posts crate P5)

    /// The grant a mounted post is checked against is its manifest's, read
    /// through the handler the instance binds to its host: a post asking for
    /// `time.read` alone gets the clock and Rust's «not granted» for the rest.
    @Test
    func aMountedPostIsRefusedWhatItsManifestDidNotAskFor() async throws {
        let counts = Counts()
        let pool = SpiralAppHostPool {
            counts.made += 1
            return FakeHost(counts: counts)
        }
        let instance = SpiralAppInstance(session: ScriptedSession(), pool: pool)
        let host = try #require(counts.lastHost as? FakeHost)
        guard case .started = await instance.start(try Self.clockOnlyArtifact(), judged: .event("1"), instanceID: "clock-only") else {
            Issue.record("the post did not start")
            return
        }
        let bridge = try #require(host.boundHandler)

        let write = await bridge("state.shared.write", #"{"op":{"incr":{"path":["n"],"by":1}}}"#, true)
        let context = await bridge("app.context.read", "null", true)
        let clock = await bridge("time.read", "null", true)

        #expect(write == #"{"ok":false,"code":"rejected","message":"not granted: state.shared.write"}"#)
        #expect(context == #"{"ok":false,"code":"rejected","message":"not granted: app.context.read"}"#)
        #expect(clock.hasPrefix(#"{"ok":true,"#), "\(clock)")
        await instance.stop()
    }

    /// VoiceOver's and Switch Control's activations run in the web process and
    /// reach the instance through its host as a touch on this post, until the
    /// app stops: a parked host may serve somebody else's post next.
    @Test
    func anActivationTheWebProcessReportsIsATouchUntilTheAppStops() async throws {
        let counts = Counts()
        let pool = SpiralAppHostPool {
            counts.made += 1
            return FakeHost(counts: counts)
        }
        let instance = SpiralAppInstance(session: SilentSession(), pool: pool)
        let host = try #require(counts.lastHost as? FakeHost)
        #expect(instance.activation.isRecent == false)

        let report = try #require(host.onActivation, "the instance does not hear the web process")
        report()
        #expect(instance.activation.isRecent)

        // A finger the recorder took back for a scroll: its report doesn't put the touch back.
        instance.activation.revokeTouch()
        report()
        #expect(instance.activation.isRecent == false, "a scroll's touchend counted")

        await instance.stop()
        #expect(host.onActivation == nil, "a parked host still reports to the post it left")
    }

    /// A host whose instance is gone answers as a gone session does, even
    /// while its session lives on elsewhere: the post is no longer mounted,
    /// not short of a grant.
    @Test
    func aHostWhoseInstanceIsGoneAnswersGone() async throws {
        let counts = Counts()
        let pool = SpiralAppHostPool {
            counts.made += 1
            return FakeHost(counts: counts)
        }
        let session = ScriptedSession()
        var instance: SpiralAppInstance? = SpiralAppInstance(session: session, pool: pool)
        weak var released = instance
        let bridge = try #require((counts.lastHost as? FakeHost)?.boundHandler)

        instance = nil
        try #require(released == nil, "the instance outlived its last reference")
        let reply = await bridge("time.read", "null", true)

        #expect(reply == #"{"ok":false,"code":"gone","message":"this app is no longer mounted"}"#)
        withExtendedLifetime(session) { }
    }

    private static func clockOnlyArtifact() throws -> SpiralAppArtifact {
        let manifest = #"{"app_id":"clock-only","runtime":"1","entry":"app.jsx","capabilities":["time.read"]}"#
        let packed = SpiralAppTestContainer.pack(manifestJSON: manifest, entry: "app.jsx", source: "export default () => null;")
        return try #require(SpiralAppArtifact.opened(packed: packed, claimedDigest: spiralPostDigest(packed: packed)))
    }
}

// MARK: - Posts sent in the clear (1.0.5)

extension SpiralAppHostRegistryTests {
    @Test("A post sent in the clear in an encrypted room says so and offers no Retry; one in a room not known yet waits")
    func aPostSentInTheClearSaysItWasNotOpened() {
        typealias Card = InteractivePostRoomTimelineView
        let refused = Card.Problem(line: UntranslatedL10n.screenPostNotOpenedUnencrypted, offersRetry: false)
        for failure in [nil, .failedToStart, .temporary] as [SpiralAppSlot.Failure?] {
            #expect(Card.problem(opening: .sentInClear, isRuntimeSupported: true, needsNewerApp: false, failure: failure) == refused)
            #expect(Card.problem(opening: .sentInClear, isRuntimeSupported: false, needsNewerApp: true, failure: failure) == refused)
        }
        #expect(Card.problem(opening: .roomNotKnown, isRuntimeSupported: true, needsNewerApp: false, failure: nil) == nil,
                "a room not known yet is no failure: the card waits as it does while loading")
    }

    @Test("A post refused while it runs stops and goes back to its card, without its picture")
    func aRefusedPostStopsAndGoesBackToItsCard() async throws {
        let world = try World()
        world.show("$post")
        try await world.settle()
        #expect(world.registry.liveHostCount == 1)
        let slot = world.registry.slot(for: "$post", post: world.post)

        // Its row mounts no surface once the post is refused.
        world.hide("$post")
        world.registry.refuse(eventID: "$post")
        try await world.settle()

        #expect(world.registry.liveHostCount == 0, "the refused post kept running")
        #expect(slot.phase == .waiting)
        #expect(slot.standIn == nil)
    }
}

/// AGENT-PLATFORM (1.0.5, posts parity with Android): what a post's card says to VoiceOver while it is on its way.
@MainActor
@Suite(AccessibilityTree())
struct SpiralAppPostFrameAccessibilityTests {
    /// The card is one element: the post's own label, and «Loading…» as its value (Android's state description), read
    /// again as it changes. The corner spinner is not read a second time.
    @Test
    func aCardOnItsWaySaysLoadingAsItsValue() async throws {
        let host = try await Self.host(isLoading: true)

        let card = try #require(Self.elements(in: host.view).first { $0.accessibilityLabel == Self.label })
        #expect(card.accessibilityValue == L10n.commonLoading)
        let spoken = Self.elements(in: host.view).flatMap { [$0.accessibilityLabel, $0.accessibilityValue] }.compactMap { $0 }
        #expect(spoken.filter { $0 != Self.label && $0 != L10n.commonLoading && !$0.isEmpty }.isEmpty, "read twice: \(spoken)")
    }

    @Test
    func aCardAtRestSaysOnlyItsLabel() async throws {
        let host = try await Self.host(isLoading: false)

        let card = try #require(Self.elements(in: host.view).first { $0.accessibilityLabel == Self.label })
        #expect(card.accessibilityValue?.isEmpty ?? true)
    }

    private static let label = "Where do we eat?"

    private static func host(isLoading: Bool) async throws -> UIViewController {
        let frame = SpiralAppPostFrame(aspectRatio: 4 / 3, isReady: false, isLoading: isLoading, cardTitle: label,
                                       cardSubtitle: "Interactive", accessibilityLabel: label) {
            Color.clear
        } expanded: {
            EmptyView()
        }
        let host = UIHostingController(rootView: frame.frame(width: 300))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 900))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300)) // The tree is built on a later pass of the run loop.
        return host
    }

    /// The elements VoiceOver stops on.
    private static func elements(in view: UIView) -> [NSObject] {
        AccessibilityElements.all(in: view).filter(\.isAccessibilityElement)
    }
}
