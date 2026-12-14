//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0083, question 357): the table snaps its offset to device pixels, so "at the newest message"
// allows for a bar whose height isn't on one. The jump-to-bottom button hangs on this.
//

import CoreGraphics
@testable import Spiral
import Testing

struct TimelineTableViewControllerTests {
    /// Measured on iOS 27 in a room with the "Not encrypted" line: the bar is 96.0868 pt and the table rests at -142.
    @Test
    func anOffsetSnappedShortOfAFractionalInsetIsAtTheNewestItem() {
        #expect(TimelineTableViewController.isAtNewestItem(offset: -142, bottomOffset: -142.086833, displayScale: 3))
    }
    
    @Test
    func theOffsetKeptPastTheNewestItemIsAtIt() {
        #expect(TimelineTableViewController.isAtNewestItem(offset: -143, bottomOffset: -142, displayScale: 3))
    }
    
    @Test
    func aPixelAwayIsNotAtTheNewestItem() {
        #expect(!TimelineTableViewController.isAtNewestItem(offset: -141.66, bottomOffset: -142, displayScale: 3))
        #expect(!TimelineTableViewController.isAtNewestItem(offset: -100, bottomOffset: -142, displayScale: 3))
    }
    
    @Test
    func aScaleNotKnownYetCountsAsOne() {
        #expect(TimelineTableViewController.isAtNewestItem(offset: -141.5, bottomOffset: -142, displayScale: 0))
    }
    
    @Test
    func aFingerOnTheEdgeIsLeftAlone() {
        #expect(!TimelineTableViewController.shouldStepOffNewestEdge(offset: -142, bottomOffset: -142.086833, displayScale: 3, isTracking: true))
    }
    
    @Test
    func theTableAtRestOnTheEdgeStepsOffIt() {
        #expect(TimelineTableViewController.shouldStepOffNewestEdge(offset: -142, bottomOffset: -142.086833, displayScale: 3, isTracking: false))
    }
    
    @Test
    func theOffsetKeptPastTheEdgeStaysThere() {
        #expect(!TimelineTableViewController.shouldStepOffNewestEdge(offset: -143, bottomOffset: -142, displayScale: 3, isTracking: false))
    }
    
    // MARK: - What counts as seen (question 364)
    
    @Test
    func aRowUnderTheComposerIsNotSeen() {
        // The bar covers 100 pt, and the table's scrolled up 30: the newest 30 pt are under it.
        #expect(!TimelineTableViewController.isClearOfComposer(rowMinY: 0, offset: -70, bottomOffset: -100, displayScale: 3))
        #expect(TimelineTableViewController.isClearOfComposer(rowMinY: 30, offset: -70, bottomOffset: -100, displayScale: 3))
    }
    
    @Test
    func theNewestRowIsSeenAtTheEnd() {
        #expect(TimelineTableViewController.isClearOfComposer(rowMinY: 0, offset: -101, bottomOffset: -100, displayScale: 3))
        #expect(TimelineTableViewController.isClearOfComposer(rowMinY: 0, offset: -142, bottomOffset: -142.086833, displayScale: 3))
    }
    
    // MARK: - Room above the composer (1.0.2, operator 2026-11-15)

    @Test
    func beforeLiquidGlassTheNewestMessageKeepsTheGapItHasAtRestOnIOS26() {
        // iOS 18's bar is the table's safe area, so the bar height the environment carries is zero.
        #expect(TimelineTableViewController.composerClearance(supportsGlass: false, composerBarHeight: 0, safeAreaBottom: 90, isKeyboardUp: false) == 12)
        // The keyboard up: no edge effect to clear, so the gap doesn't grow.
        #expect(TimelineTableViewController.composerClearance(supportsGlass: false, composerBarHeight: 0, safeAreaBottom: 0, isKeyboardUp: true) == 12)
    }

    @Test
    func withLiquidGlassTheNewestMessageClearsTheEdgeEffect() {
        #expect(TimelineTableViewController.composerClearance(supportsGlass: true, composerBarHeight: 96, safeAreaBottom: 34, isKeyboardUp: false) == 12)
        // No home indicator and no keyboard (a Touch ID iPhone): the effect runs on past the short bar.
        #expect(TimelineTableViewController.composerClearance(supportsGlass: true, composerBarHeight: 60, safeAreaBottom: 0, isKeyboardUp: false) == 32)
        #expect(TimelineTableViewController.composerClearance(supportsGlass: true, composerBarHeight: 0, safeAreaBottom: 34, isKeyboardUp: false) == 0)
        #expect(!TimelineTableViewController.hidesComposerEdgeEffect(composerBarHeight: 96, isKeyboardUp: false, isAtNewestItem: true))
    }
    
    // 1.0.4, operator 2026-12-13: the keyboard up hides the effect, and the gap stays what it is at rest.
    @Test
    func withTheKeyboardUpTheNewestMessageKeepsItsGapAtRest() {
        #expect(TimelineTableViewController.composerClearance(supportsGlass: true, composerBarHeight: 60, safeAreaBottom: 0, isKeyboardUp: true) == 12)
        #expect(TimelineTableViewController.hidesComposerEdgeEffect(composerBarHeight: 60, isKeyboardUp: true, isAtNewestItem: true))
        // No composer, nothing to clear: the effect stays as the system draws it.
        #expect(!TimelineTableViewController.hidesComposerEdgeEffect(composerBarHeight: 0, isKeyboardUp: true, isAtNewestItem: true))
    }
    
    @Test
    func awayFromTheNewestMessageTheEffectStillBlursTheRowsUnderTheBar() {
        // A reply to an older message, a jump to a quote: rows are under the bar with the keyboard up.
        #expect(!TimelineTableViewController.hidesComposerEdgeEffect(composerBarHeight: 60, isKeyboardUp: true, isAtNewestItem: false))
    }
    
    @Test
    func theKeyboardIsUpOnlyWhenItCoversTheWindow() {
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        #expect(TimelineTableViewController.isKeyboardUp(keyboardFrame: CGRect(x: 0, y: 538, width: 402, height: 336), windowBounds: window))
        // A hardware keyboard's bar of shortcuts.
        #expect(TimelineTableViewController.isKeyboardUp(keyboardFrame: CGRect(x: 0, y: 819, width: 402, height: 55), windowBounds: window))
        // Hiding: the frame goes below the screen.
        #expect(!TimelineTableViewController.isKeyboardUp(keyboardFrame: CGRect(x: 0, y: 874, width: 402, height: 336), windowBounds: window))
        // An undocked iPad keyboard reports an empty frame.
        #expect(!TimelineTableViewController.isKeyboardUp(keyboardFrame: .zero, windowBounds: window))
        // A Stage Manager window that ends above the keyboard.
        #expect(!TimelineTableViewController.isKeyboardUp(keyboardFrame: CGRect(x: -200, y: 700, width: 1024, height: 320), windowBounds: CGRect(x: 0, y: 0, width: 600, height: 500)))
    }

    @Test
    func aFoldNamesItsNewestEvent() {
        let fold = CollapsibleTimelineItem(items: ["0", "1", "2"].map(stateRow))
        
        let viewState = RoomTimelineItemViewState(item: fold, groupStyle: .single)
        
        #expect(viewState.newestEventItemID?.eventID == "$2")
    }
    
    @Test
    func aVirtualRowNamesNoEvent() {
        let marker = ReadMarkerRoomTimelineItem(id: .virtual(uniqueID: .init("marker")))
        
        let viewState = RoomTimelineItemViewState(item: marker, groupStyle: .single)
        
        #expect(viewState.newestEventItemID == nil)
    }
    
    private func stateRow(_ id: String) -> StateRoomTimelineItem {
        StateRoomTimelineItem(id: .event(uniqueID: .init(id), eventOrTransactionID: .eventID("$\(id)")),
                              body: "Alice joined",
                              timestamp: .now,
                              isOutgoing: false,
                              isEditable: false,
                              canBeRepliedTo: false,
                              sender: .init(id: "@alice:spiral.test"))
    }
}
