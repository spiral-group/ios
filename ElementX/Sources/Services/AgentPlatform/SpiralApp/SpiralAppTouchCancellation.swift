//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import SwiftUI

extension UIView {
    /// Ends the touches the views inside are following, as a cancel and not as a release.
    ///
    /// A held finger opens the message's menu while the post still follows that finger, so lifting it counted as a tap:
    /// a poll voted and star merge opened over the menu. WebKit follows a finger with gesture recognisers of its own;
    /// one switched off mid-touch cancels, and switched on again it waits for the next touch.
    func cancelTouchesInside() {
        for view in subviews {
            for recogniser in view.gestureRecognizers ?? [] where recogniser.isEnabled {
                recogniser.isEnabled = false
                recogniser.isEnabled = true
            }
            view.cancelTouchesInside()
        }
    }
}
