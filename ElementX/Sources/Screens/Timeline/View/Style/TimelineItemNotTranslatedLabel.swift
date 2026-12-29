//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, lane AU): the line under a message an agent's translation Tool skipped
// (`~/Projects/docs/DESIGNS/skipped-translation-marker.md`). No reason, no target, the same for everyone.
//

import Compound
import SwiftUI

/// «Not translated», quietly, under a message.
struct TimelineItemNotTranslatedLabel: View {
    /// Hidden while messages are being selected.
    let isAccessibilityHidden: Bool
    
    var body: some View {
        Text(UntranslatedL10n.screenRoomTimelineNotTranslated)
            .font(.compound.bodyXS)
            .foregroundStyle(.compound.textSecondary)
            .accessibilityHidden(isAccessibilityHidden) // Before the chip, see `chatBackgroundChip()`.
            .chatBackgroundChip()
    }
}
