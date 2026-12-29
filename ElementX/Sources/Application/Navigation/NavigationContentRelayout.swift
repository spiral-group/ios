//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): the gap under the title once a call went to its bar.
//

import SwiftUI

/// Goes behind the app's tabs, past every safe area, and has their navigation controllers lay their screens out once more
/// when the tabs' own top safe area changes.
///
/// The call's bar pushes the tabs down, off the status bar, and their safe area's top goes from the status bar's height to
/// nothing in one step. On iOS 27 a `UINavigationController` then lays its screen out by where its own bar still stands, and
/// only after that moves the bar up: the screen kept a gap under the title until something else laid it out. iOS 26 has none.
/// A tab that isn't on the screen meanwhile needs nothing: coming back it is laid out by where its bar stands then.
@available(iOS 27, *)
struct NavigationContentRelayout: UIViewRepresentable {
    func makeUIView(context: Context) -> ProbeView {
        ProbeView()
    }
    
    func updateUIView(_ uiView: ProbeView, context: Context) { }
    
    final class ProbeView: UIView {
        private var laidOutTop: CGFloat?
        
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }
        
        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
        
        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
        }
        
        /// In the same pass as the change, so no frame with the gap is drawn.
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let root = window?.rootViewController else { return } // Nothing to lay out: the change still waits for it.
            let top = safeAreaInsets.top
            let previousTop = laidOutTop
            laidOutTop = top
            guard let previousTop, previousTop != top else { return }
            for navigationController in navigationControllers(in: root) {
                navigationController.view.layoutIfNeeded() // The pass that moves the bar.
                navigationController.view.setNeedsLayout()
                navigationController.view.layoutIfNeeded()
            }
        }
        
        private func navigationControllers(in controller: UIViewController) -> [UINavigationController] {
            guard controller.viewIfLoaded?.window != nil else { return [] }
            return [controller as? UINavigationController].compactMap(\.self) + controller.children.flatMap(navigationControllers)
        }
    }
}
