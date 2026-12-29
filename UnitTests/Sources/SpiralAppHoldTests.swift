//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

@testable import Spiral
import Testing
import UIKit

/// A held finger on a post opens the message's menu, and lifting it is no tap for the post.
@MainActor
struct SpiralAppHoldTests {
    @Test
    func aHoldOnAPostCancelsThePostsTouches() {
        let surface = SpiralAppSurface()
        var menusOpened = 0
        surface.onLongPress = { menusOpened += 1 }
        let probes = addProbes(to: surface)
        
        hold(surface)
        
        #expect(probes.inside.changes == [false, true])
        #expect(probes.own.changes.isEmpty, "The hold itself goes on.")
        #expect(menusOpened == 1)
    }
    
    @Test
    func aHoldOnADraftsPreviewCancelsItsTouches() {
        let box = DraftPreviewBox()
        var menusOpened = 0
        box.onLongPress = { menusOpened += 1 }
        let probes = addProbes(to: box)
        
        hold(box)
        
        #expect(probes.inside.changes == [false, true])
        #expect(probes.own.changes.isEmpty)
        #expect(menusOpened == 1)
    }
    
    @Test
    func aRecogniserSwitchedOffStaysOff() {
        let surface = SpiralAppSurface()
        surface.onLongPress = { }
        let probes = addProbes(to: surface)
        probes.inside.isEnabled = false
        
        hold(surface)
        
        #expect(probes.inside.changes == [false])
    }
    
    // MARK: - Helpers
    
    /// A recogniser as deep as WebKit's, and one on the view itself.
    private func addProbes(to view: UIView) -> (inside: ProbeRecogniser, own: ProbeRecogniser) {
        let content = UIView()
        let container = UIView()
        container.addSubview(content)
        view.addSubview(container)
        let probes = (inside: ProbeRecogniser(), own: ProbeRecogniser())
        content.addGestureRecognizer(probes.inside)
        view.addGestureRecognizer(probes.own)
        return probes
    }
    
    /// The hold as UIKit reports it: begun, moved a little, lifted.
    private func hold(_ view: UIView) {
        for state in [UIGestureRecognizer.State.began, .changed, .ended] {
            let recogniser = StubLongPress()
            recogniser.stubbedState = state
            view.perform(NSSelectorFromString("handleLongPress:"), with: recogniser)
        }
    }
}

private final class StubLongPress: UILongPressGestureRecognizer {
    var stubbedState = UIGestureRecognizer.State.possible
    override var state: UIGestureRecognizer.State {
        get { stubbedState }
        set { stubbedState = newValue }
    }
}

private final class ProbeRecogniser: UITapGestureRecognizer {
    private(set) var changes: [Bool] = []
    override var isEnabled: Bool {
        didSet { changes.append(isEnabled) }
    }
}
