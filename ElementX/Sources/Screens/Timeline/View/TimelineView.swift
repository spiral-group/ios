//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import SwiftUI
import Translation
import WysiwygComposer

struct TimelineView: View {
    @ObservedObject var timelineContext: TimelineViewModel.Context
    
    /// AGENT-PLATFORM (1.0.3): any of the timeline's own sheets is up.
    private var isSheetShown: Bool {
        timelineContext.manageMemberViewModel != nil || timelineContext.debugInfo != nil || timelineContext.draftCode != nil
            || timelineContext.redactConfirmationInfo != nil || timelineContext.actionMenuInfo != nil
            || timelineContext.reactionSummaryInfo != nil || timelineContext.readReceiptsSummaryInfo != nil
    }

    var body: some View {
        TimelineViewRepresentable()
            .id(timelineContext.viewState.roomID)
            // It is tempting to inject these environment values last to avoid also injecting them into the sheets,
            // and that approach works great on iOS. But it doesn't work on macOS (as of 15.5) where the app goes 💥
            .environmentObject(timelineContext)
            .environment(\.timelineContext, timelineContext)
            .environment(\.focussedEventID, timelineContext.viewState.timelineState.focussedEvent?.eventID)
            .alert(item: $timelineContext.alertInfo)
            // AGENT-PLATFORM (1.0.3, operator 2026-11-21): a sheet over the composer takes its keyboard.
            .onChange(of: isSheetShown) { _, isShown in
                if isShown { KeyboardDismissal.endEditing() }
                // AGENT-PLATFORM (1.0.4 low defect #30): a row arriving under the sheet isn't watched.
                timelineContext.send(viewAction: .coveringScreen(.timelineSheet, isShowing: isShown))
            }
            .sheet(item: $timelineContext.manageMemberViewModel) {
                ManageRoomMemberSheetView(context: $0.context)
            }
            .sheet(item: $timelineContext.debugInfo) { TimelineItemDebugView(info: $0) }
            // AGENT-PLATFORM (Brief 0066): a draft's «Code».
            .sheet(item: $timelineContext.draftCode) { InteractiveDraftCodeView(code: $0) }
            .sheet(item: $timelineContext.redactConfirmationInfo) { info in
                RedactConfirmationView { reason in
                    timelineContext.send(viewAction: .redactConfirmed(itemID: info.id, reason: reason))
                }
            }
            .sheet(item: $timelineContext.actionMenuInfo) { info in
                let actions = TimelineItemMenuActionProvider(timelineItem: info.item,
                                                             canCurrentUserSendMessage: timelineContext.viewState.canCurrentUserSendMessage,
                                                             canCurrentUserRedactSelf: timelineContext.viewState.canCurrentUserRedactSelf,
                                                             canCurrentUserRedactOthers: timelineContext.viewState.canCurrentUserRedactOthers,
                                                             canCurrentUserPin: timelineContext.viewState.canCurrentUserPin,
                                                             pinnedEventIDs: timelineContext.viewState.pinnedEventIDs,
                                                             isViewSourceEnabled: timelineContext.viewState.isViewSourceEnabled,
                                                             areThreadsEnabled: timelineContext.viewState.areThreadsEnabled,
                                                             timelineKind: timelineContext.viewState.timelineKind,
                                                             emojiProvider: timelineContext.viewState.emojiProvider,
                                                             hasReaders: timelineContext.viewState.hasReaders(info.item),
                                                             roomEncryption: timelineContext.viewState.roomEncryption) // AGENT-PLATFORM (1.0.5)
                    .makeActions()
                if let actions {
                    TimelineItemMenu(item: info.item, actions: actions)
                        .environmentObject(timelineContext)
                }
            }
            .sheet(item: $timelineContext.reactionSummaryInfo) {
                ReactionsSummaryView(reactions: $0.reactions,
                                     members: timelineContext.viewState.members,
                                     mediaProvider: timelineContext.mediaProvider,
                                     selectedReactionKey: $0.selectedKey)
                    .edgesIgnoringSafeArea([.bottom])
            }
            .sheet(item: $timelineContext.readReceiptsSummaryInfo) {
                ReadReceiptsSummaryView(orderedReadReceipts: $0.orderedReceipts)
                    .environmentObject(timelineContext)
            }
            .translationPresentation(isPresented: $timelineContext.showTranslation, text: timelineContext.textToBeTranslated ?? "")
            .onChange(of: timelineContext.showTranslation) { oldValue, newValue in
                if oldValue, !newValue {
                    // clear texts after translation was dismissed
                    timelineContext.textToBeTranslated = nil
                }
            }
            .onDrop(of: ["public.item", "public.file-url"], isTargeted: nil) { providers -> Bool in
                let supportedProviders = providers.filter(\.isSupportedForPasteOrDrop)
                
                guard !supportedProviders.isEmpty else {
                    return false
                }
                
                timelineContext.send(viewAction: .handlePasteOrDrop(providers: supportedProviders))
                return true
            }
    }
}

/// A table view wrapper that displays the timeline of a room.
struct TimelineViewRepresentable: UIViewControllerRepresentable {
    @EnvironmentObject private var viewModelContext: TimelineViewModel.Context
    @Environment(\.timelineComposerBarHeight) private var composerBarHeight // AGENT-PLATFORM (Brief 0083, decision 334)
    @Environment(\.timelineHeaderBlockHeight) private var headerBlockHeight // AGENT-PLATFORM (Brief 0083, decision 345)
    @Environment(\.isChatBackgroundDrawn) private var isChatBackgroundDrawn // AGENT-PLATFORM (Brief 0083, question 357)
    
    func makeUIViewController(context: Context) -> TimelineTableViewController {
        TimelineTableViewController(coordinator: context.coordinator,
                                    isScrolledToBottom: $viewModelContext.isScrolledToBottom,
                                    isReadMarkerVisible: $viewModelContext.isReadMarkerVisible,
                                    hasNewMessagesAtBottom: $viewModelContext.hasNewMessagesAtBottom,
                                    floatingDate: $viewModelContext.floatingDate,
                                    scrollToBottomPublisher: viewModelContext.viewState.timelineState.scrollToBottomPublisher,
                                    scrollToFirstItemForDatePublisher: viewModelContext.viewState.timelineState.scrollToFirstItemForDatePublisher,
                                    scrollToReadMarkerPublisher: viewModelContext.viewState.timelineState.scrollToReadMarkerPublisher)
    }
    
    func updateUIViewController(_ uiViewController: TimelineTableViewController, context: Context) {
        if uiViewController.isOnChatBackground != isChatBackgroundDrawn { // AGENT-PLATFORM (Brief 0083, question 357): before the rows
            uiViewController.isOnChatBackground = isChatBackgroundDrawn
        }
        context.coordinator.update(tableViewController: uiViewController)
        if uiViewController.composerBarHeight != composerBarHeight { // AGENT-PLATFORM (Brief 0083, decision 334)
            uiViewController.composerBarHeight = composerBarHeight
        }
        if uiViewController.headerBlockHeight != headerBlockHeight { // AGENT-PLATFORM (Brief 0083, decision 345)
            uiViewController.headerBlockHeight = headerBlockHeight
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(viewModelContext: viewModelContext)
    }
    
    // MARK: - Coordinator
    
    class Coordinator {
        let context: TimelineViewModel.Context
        
        init(viewModelContext: TimelineViewModel.Context) {
            context = viewModelContext
        }
        
        /// Updates the specified table view's properties from the current view state.
        func update(tableViewController: TimelineTableViewController) {
            // AGENT-PLATFORM (Brief 0083, question 359)
            let viewState = context.viewState
            let timelineState = viewState.timelineState
            let signpost = TimelineSignposts.beginInterval("Update table", count: timelineState.itemsDictionary.count)
            defer { TimelineSignposts.endInterval("Update table", signpost) }
            
            if tableViewController.isSwitchingTimelines != timelineState.isSwitchingTimelines {
                // Must come before timelineItemsDictionary in order to disable animations.
                tableViewController.isSwitchingTimelines = timelineState.isSwitchingTimelines
            }
            if tableViewController.opening != timelineState.opening {
                // Also before timelineItemsDictionary, so the rows land in the place they open at.
                tableViewController.opening = timelineState.opening
            }
            // AGENT-PLATFORM (Brief 0083, question 359): this runs on every update of the state, so it goes by the ID.
            if tableViewController.timelineBuildID != timelineState.buildID {
                tableViewController.timelineBuildID = timelineState.buildID
                tableViewController.timelineItemsDictionary = timelineState.itemsDictionary
            }
            if tableViewController.paginationState != timelineState.paginationState {
                tableViewController.paginationState = timelineState.paginationState
            }
            if tableViewController.isLive != timelineState.isLive {
                tableViewController.isLive = timelineState.isLive
            }
            if tableViewController.focussedEvent != timelineState.focussedEvent {
                tableViewController.focussedEvent = timelineState.focussedEvent
            }
            if tableViewController.hideTimelineMedia != viewState.hideTimelineMedia {
                tableViewController.hideTimelineMedia = viewState.hideTimelineMedia
            }
            if tableViewController.readMarkerUniqueID != timelineState.readMarkerUniqueID {
                tableViewController.readMarkerUniqueID = timelineState.readMarkerUniqueID
            }
            tableViewController.settleOpeningIfNeeded()
        }
        
        func send(viewAction: TimelineViewAction) {
            context.send(viewAction: viewAction)
        }
    }
}

// MARK: - Previews

struct TimelineView_Previews: PreviewProvider { // Not testable as this preview is built the same way as RoomScreen.
    static let roomProxyMock = JoinedRoomProxyMock(.init(id: "stable_id",
                                                         name: "Preview room"))
    static let roomViewModel = RoomScreenViewModel.mock(roomProxyMock: roomProxyMock)
    static let composerViewModel = ComposerToolbarViewModel.mock()
    static let timelineViewModel = TimelineViewModel(roomProxy: roomProxyMock,
                                                     timelineController: TimelineControllerMock(.init()),
                                                     userSession: UserSessionMock(.init()),
                                                     mediaPlayerProvider: MediaPlayerProviderMock(),
                                                     userIndicatorController: UserIndicatorControllerMock(),
                                                     appMediator: AppMediatorMock(.init()),
                                                     analyticsService: AnalyticsServiceMock(.init()),
                                                     emojiProvider: EmojiProvider(userSettings: .mock()),
                                                     linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                                                     timelineControllerFactory: TimelineControllerFactoryMock(.init()))
    
    static var previews: some View {
        ElementNavigationStack {
            RoomScreen(context: roomViewModel.context,
                       timelineContext: timelineViewModel.context,
                       composerToolbar: ComposerToolbar(context: composerViewModel.context))
        }
    }
}
