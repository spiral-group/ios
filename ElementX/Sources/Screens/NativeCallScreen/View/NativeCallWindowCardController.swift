// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.

import SwiftUI

/// Keeps the floating window's card up to date without waiting for SwiftUI, which draws a hidden app's screens when it likes:
/// every change, the time's next second included, is handed to the card and drawn at once.
final class NativeCallWindowCardController: UIViewController {
    private(set) var content: NativeCallWindowCard.Content
    private let mediaProvider: MediaProviderProtocol?
    private weak var levels: NativeCallVoiceLevelReading?
    
    private var card: UIHostingController<NativeCallWindowCard>?
    @CancellableTask private var clockTask: Task<Void, Never>?
    
    /// No picture covers the card. Covered, it rests: neither the time nor the Aura costs anything.
    var isShowing = false {
        didSet {
            guard isShowing != oldValue else { return }
            redraw()
            runClock()
        }
    }
    
    /// A new speaker's card comes over the last one's.
    private static let crossfade = 0.3
    
    init(content: NativeCallWindowCard.Content, mediaProvider: MediaProviderProtocol?, levels: NativeCallVoiceLevelReading?) {
        self.content = content
        self.mediaProvider = mediaProvider
        self.levels = levels
        super.init(nibName: nil, bundle: nil)
    }
    
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        install()
    }
    
    func show(_ content: NativeCallWindowCard.Content) {
        guard content != self.content else { return }
        let isSamePerson = content.person.userID == self.content.person.userID
        self.content = content
        guard isViewLoaded else { return }
        isSamePerson ? redraw() : install()
        runClock()
    }
    
    /// How many cards are in the window: two only while one fades in over another; for tests.
    var cardCount: Int {
        children.count
    }
    
    // MARK: - Private
    
    private func makeCard(isShowing: Bool) -> NativeCallWindowCard {
        NativeCallWindowCard(content: content, now: .now, mediaProvider: mediaProvider, levels: levels, isShowing: isShowing)
    }
    
    private func redraw() {
        guard let card else { return }
        card.rootView = makeCard(isShowing: isShowing)
        card.view.setNeedsLayout()
        card.view.layoutIfNeeded()
    }
    
    private func install() {
        let last = card
        let next = UIHostingController(rootView: makeCard(isShowing: isShowing))
        next.view.backgroundColor = .clear
        next.view.frame = view.bounds
        next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(next)
        view.addSubview(next.view)
        next.didMove(toParent: self)
        card = next
        redraw()
        
        // Only the last card stays under the new one, however quickly they follow.
        for older in children where older !== next && older !== last {
            remove(older)
        }
        guard let last else { return }
        guard isShowing, view.window != nil else {
            remove(last)
            return
        }
        last.rootView.isShowing = false
        next.view.alpha = 0
        UIView.animate(withDuration: Self.crossfade, delay: 0, options: .curveEaseInOut) {
            next.view.alpha = 1
        } completion: { [weak self, weak last] _ in
            guard let last else { return }
            self?.remove(last)
        }
    }
    
    private func remove(_ child: UIViewController) {
        child.willMove(toParent: nil)
        child.view.removeFromSuperview()
        child.removeFromParent()
    }
    
    /// A tick on each of the call's whole seconds.
    private func runClock() {
        guard isShowing, case .time(let start) = content.line else {
            clockTask = nil
            return
        }
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                let elapsed = max(0, Date.now.timeIntervalSince(start))
                try? await Task.sleep(for: .seconds(1.02 - elapsed.truncatingRemainder(dividingBy: 1)))
                guard !Task.isCancelled else { return }
                self?.redraw()
            }
        }
    }
}
