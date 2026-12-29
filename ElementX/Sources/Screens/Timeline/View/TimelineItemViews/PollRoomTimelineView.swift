//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import SwiftUI

struct PollRoomTimelineView: View {
    let timelineItem: PollRoomTimelineItem
    @Environment(\.timelineContext) private var context
    @Environment(\.timelineRowContext.timelineKind) private var timelineKind // AGENT-PLATFORM (Brief 0083, question 359)
    @Environment(\.timelineRowContext.spiralPendingPoll) private var pendingPoll // AGENT-PLATFORM (1.0.5)
    
    private var state: PollViewState {
        if timelineKind == .pinned {
            return .preview
        } else {
            return .full(isEditable: timelineItem.isEditable)
        }
    }
    
    var body: some View {
        TimelineStyler(timelineItem: timelineItem) {
            PollView(poll: poll,
                     state: state,
                     sender: timelineItem.sender,
                     isEnding: pendingPoll?.isEnding == true) { action in // AGENT-PLATFORM (1.0.5)
                switch action {
                case .sendResponse(let answerIDs):
                    guard let eventID else { return }
                    context?.send(viewAction: .handlePollAction(.sendResponse(pollStartID: eventID, answerIDs: answerIDs)))
                case .edit:
                    guard let eventID else { return }
                    context?.send(viewAction: .handlePollAction(.edit(pollStartID: eventID, poll: poll)))
                case .end:
                    guard let eventID else { return }
                    context?.send(viewAction: .handlePollAction(.end(pollStartID: eventID)))
                }
            }
        }
    }
    
    // MARK: - Private
    
    // AGENT-PLATFORM (1.0.5): the person's vote not counted yet shows, and the next tap builds on it.
    private var poll: Poll {
        timelineItem.poll.applying(pendingPoll)
    }
    
    private var eventID: String? {
        timelineItem.id.eventID
    }
}

struct PollRoomTimelineView_Previews: PreviewProvider, TestablePreview {
    static let viewModel = TimelineViewModel.mock
    static let pinnedEventsTimelineViewModel = TimelineViewModel.mock(timelineKind: .pinned)
    
    static var previews: some View {
        PollRoomTimelineView(timelineItem: .mock(poll: .disclosed(), isOutgoing: false))
            .environmentObject(viewModel.context)
            .previewDisplayName("Disclosed, Bubble")
        
        PollRoomTimelineView(timelineItem: .mock(poll: .undisclosed(), isOutgoing: false))
            .environmentObject(viewModel.context)
            .previewDisplayName("Undisclosed, Bubble")
        
        PollRoomTimelineView(timelineItem: .mock(poll: .endedDisclosed))
            .environmentObject(viewModel.context)
            .previewDisplayName("Ended, Disclosed, Bubble")
        
        PollRoomTimelineView(timelineItem: .mock(poll: .endedUndisclosed))
            .environmentObject(viewModel.context)
            .previewDisplayName("Ended, Undisclosed, Bubble")
        
        PollRoomTimelineView(timelineItem: .mock(poll: .disclosed(createdByAccountOwner: true)))
            .environmentObject(viewModel.context)
            .previewDisplayName("Creator, disclosed, Bubble")
        
        PollRoomTimelineView(timelineItem: .mock(poll: .emptyDisclosed, isEditable: true))
            .environmentObject(viewModel.context)
            .previewDisplayName("Creator, no votes, Bubble")
        
        PollRoomTimelineView(timelineItem: .mock(poll: .disclosed(), isEditable: true))
            .environmentObject(pinnedEventsTimelineViewModel.context)
            .previewDisplayName("Preview")
    }
}
