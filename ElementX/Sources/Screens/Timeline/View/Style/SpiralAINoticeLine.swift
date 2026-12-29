//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): the quiet line under an assistant's answer (`~/Projects/docs/DESIGNS/ai-notice-line-1.0.5.png`).
//

import Compound
import SwiftUI

/// «This is AI, not a person», the last row of an assistant's answer, at its leading edge.
///
/// The bubble draws the time over its own bottom corner, so the row leaves that room free. Where the two don't fit side
/// by side, and at accessibility sizes, the line takes the full width above the time. A copy of the time that isn't seen
/// holds its place there: it wraps as the time does, so a long one makes the bubble higher and never wider than its limit.
struct SpiralAINoticeLine: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isTimelineItemPinned) private var isPinned
    
    let timelineItem: EventBasedTimelineItemProtocol
    
    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            aboveTime
                .padding(.top, 6) // The answer's own lines stand further apart there: closer than they, it reads as its last words.
        } else {
            ViewThatFits(in: .horizontal) {
                besideTime
                aboveTime
            }
        }
    }
    
    private var besideTime: some View {
        let timeSize = timelineItem.trailingReservedSize
        return HStack(spacing: 8) {
            label
            Color.clear
                .frame(width: timeSize.width + (isPinned ? TimelineItemSendInfo.pinSlotWidth : 0), height: timeSize.height)
        }
        .padding(.horizontal, 4) // Level with the text.
        .padding(.bottom, -4) // Level with the time, which hangs into the bubble's inset by as much.
    }
    
    private var aboveTime: some View {
        VStack(alignment: .leading, spacing: 0) {
            label
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
            TimelineItemSendInfoLabel(sendInfo: sendInfo)
                .hidden()
        }
    }
    
    private var label: some View {
        Text(UntranslatedL10n.screenRoomTimelineAiNotice)
            .font(.compound.bodyXS)
            .foregroundStyle(.compound.textSecondary)
    }
    
    /// What the bubble draws in its corner. The answer is somebody else's message, so it has no ticks.
    private var sendInfo: TimelineItemSendInfo {
        var sendInfo = TimelineItemSendInfo(timelineItem: timelineItem, adjustedDeliveryStatus: nil, deliveryStatus: nil)
        sendInfo.isPinned = isPinned
        return sendInfo
    }
}
