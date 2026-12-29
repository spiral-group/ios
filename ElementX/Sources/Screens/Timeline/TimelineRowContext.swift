//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0083, question 359 item 16): what a row reads from the timeline's state, as a value of its own.
//

import SwiftUI

/// All that a row takes from the timeline's state. Each row holds its own, so it re-renders when this changes for that row,
/// and a typing notice, a read receipt or a pin elsewhere reach no row at all. A row that read the view state directly re-rendered
/// on every change to it.
struct TimelineRowContext: Equatable {
    var timelineKind = TimelineKind.live
    var isDM = false
    var areThreadsEnabled = true
    /// AGENT-PLATFORM (1.0.4, spiral.21): what a draft in this thread offers: «Send», a check in progress, «Update the
    /// post», or «Couldn't check».
    var draftOffer = SpiralDraftOffer.send
    /// The room a draft in this thread publishes to, when it isn't this one.
    var publishRoomName: String?
    /// The room of this thread's live post, once known: an update lands there, so a draft previews with its people.
    var draftLivePostRoomID: String?
    
    var isSelecting = false
    var selectedCount = 0
    var isSelected = false
    
    var isPinned = false
    /// Whether an own message shows two ticks.
    var isRead = false
    var areReactionsCollapsed = true
    var isLiveLocationStopped = false
    /// AGENT-PLATFORM (decision 371): kept out of the row, which a table reuses and scrolls away.
    var isCallSummaryExpanded = false
    /// AGENT-PLATFORM (1.0.3 A3): what the assistant's welcome offers under its hello.
    var spiralWelcomeExtras = SpiralWelcomeExtras.none
    /// AGENT-PLATFORM (decision 150): whether the reader allows third-party AI, for the notice that asks them to.
    var spiralReaderAI = SpiralReaderAI.notAllowed
    /// AGENT-PLATFORM (1.0.4, lane AU): an agent's translation Tool skipped this message.
    var isNotTranslated = false
    /// AGENT-PLATFORM (1.0.5): the person's vote or end in this poll that it doesn't count yet.
    var spiralPendingPoll: SpiralPendingPoll?
}

extension TimelineRowContext {
    /// What's drawn beside an own message's time. A failed send has its mark instead, a pinned message neither.
    func deliveryStatus(of timelineItem: EventBasedTimelineItemProtocol,
                        adjustedDeliveryStatus: TimelineItemDeliveryStatus?) -> TimelineDeliveryStatusView.Status? {
        guard timelineItem.isOutgoing, timelineKind != .pinned else { return nil }
        
        switch adjustedDeliveryStatus {
        case .sending:
            return .sending
        case .sendingFailed:
            return nil
        case .sent, .none:
            return isRead ? .read : .sent
        }
    }
}

extension EnvironmentValues {
    /// This row's context, set by `RoomTimelineItemView`.
    @Entry var timelineRowContext = TimelineRowContext()
}

/// What a quote's preview watches, as its mentions show the names of the room's members. Observable by itself, so that a change
/// of the members redraws the quotes and leaves the rows around them alone.
@Observable
final class TimelineMembersRevision {
    var value = 0
}

/// The parts of the timeline's state the rows' contexts are made from. Comparing these is what keeps a change to the rest of the
/// state away from the rows, and it's cheap: nearly every update leaves these sets sharing their storage.
struct TimelineRowContextInputs: Equatable {
    let timelineKind: TimelineKind
    let isDM: Bool
    let areThreadsEnabled: Bool
    let draftOffer: SpiralDraftOffer
    let publishRoomName: String?
    let draftLivePostRoomID: String?
    let messageSelection: TimelineMessageSelectionState
    let pinnedEventIDs: Set<String>
    let readOwnItemIDs: Set<TimelineItemIdentifier.UniqueID>
    let showReadReceipts: Bool
    let reactionsCollapsed: [TimelineItemIdentifier: Bool]
    let stoppedLiveLocationIDs: Set<TimelineItemIdentifier>
    let expandedCallSummaries: Set<TimelineItemIdentifier>
    let spiralWelcomeExtras: SpiralWelcomeExtras // AGENT-PLATFORM (1.0.3 A3)
    let spiralReaderAI: SpiralReaderAI // AGENT-PLATFORM (decision 150)
    let notTranslatedEventIDs: Set<String> // AGENT-PLATFORM (1.0.4, lane AU)
    let spiralPendingPolls: SpiralPendingPolls // AGENT-PLATFORM (1.0.5)
    
    init(_ viewState: TimelineViewState) {
        timelineKind = viewState.timelineKind
        isDM = viewState.isDM
        areThreadsEnabled = viewState.areThreadsEnabled
        draftOffer = viewState.spiralDraftOffer
        publishRoomName = viewState.spiralPublishRoom?.name
        draftLivePostRoomID = viewState.spiralDraftLivePost.livePost?.roomID
        messageSelection = viewState.messageSelection
        pinnedEventIDs = viewState.pinnedEventIDs
        readOwnItemIDs = viewState.timelineState.readOwnItemIDs
        showReadReceipts = viewState.showReadReceipts
        reactionsCollapsed = viewState.bindings.reactionsCollapsed
        stoppedLiveLocationIDs = viewState.stoppedLiveLocationIDs
        expandedCallSummaries = viewState.bindings.expandedCallSummaries
        spiralWelcomeExtras = viewState.spiralWelcomeExtras
        spiralReaderAI = viewState.spiralReaderAI
        notTranslatedEventIDs = viewState.timelineState.notTranslatedEventIDs
        spiralPendingPolls = viewState.spiralPendingPolls
    }
    
    func rowContext(for itemID: TimelineItemIdentifier) -> TimelineRowContext {
        TimelineRowContext(timelineKind: timelineKind,
                           isDM: isDM,
                           areThreadsEnabled: areThreadsEnabled,
                           draftOffer: draftOffer,
                           publishRoomName: publishRoomName,
                           draftLivePostRoomID: draftLivePostRoomID,
                           isSelecting: messageSelection.isActive,
                           selectedCount: messageSelection.count,
                           isSelected: messageSelection.contains(itemID.eventID),
                           isPinned: timelineKind != .pinned && itemID.eventID.map(pinnedEventIDs.contains) == true,
                           isRead: showReadReceipts && readOwnItemIDs.contains(itemID.uniqueID),
                           areReactionsCollapsed: reactionsCollapsed[itemID] ?? true,
                           isLiveLocationStopped: stoppedLiveLocationIDs.contains(itemID),
                           isCallSummaryExpanded: expandedCallSummaries.contains(itemID),
                           spiralWelcomeExtras: spiralWelcomeExtras,
                           spiralReaderAI: spiralReaderAI,
                           isNotTranslated: itemID.eventID.map(notTranslatedEventIDs.contains) == true,
                           spiralPendingPoll: itemID.eventID.flatMap { spiralPendingPolls[$0] })
    }
}
