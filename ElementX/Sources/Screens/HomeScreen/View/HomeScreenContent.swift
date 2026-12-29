//
// Copyright 2025 Element Creations Ltd.
// Copyright 2024-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Compound
import SpiralComponents // AGENT-PLATFORM (Brief 0083)
import SwiftUI

struct HomeScreenContent: View {
    @Environment(\.offersTabLongPress) private var offersTabLongPress // AGENT-PLATFORM (1.0.5, Q9 group 5)
    @ObservedObject var context: HomeScreenViewModel.Context
    let scrollViewAdapter: ScrollViewAdapter
    
    @State private var topSectionHeight: CGFloat = 0
    
    var body: some View {
        roomList // AGENT-PLATFORM (Brief 0078): no Sentry view tracing.
    }
    
    private var roomList: some View {
        GeometryReader { geometry in
            ScrollView {
                switch context.viewState.roomListMode {
                case .awaitingCachedRooms, .skeletons:
                    // AGENT-PLATFORM (Brief 0083, decision 330): Spiral's preloader redacts the placeholder rooms, with
                    // its delay, its quiet shimmer and one loading element for VoiceOver.
                    SpiralPreloader(label: L10n.commonLoading) {
                        LazyVStack(spacing: 0) {
                            ForEach(context.viewState.visibleRooms) { room in
                                HomeScreenRoomCell(room: room, isSelected: false, mediaProvider: context.mediaProvider, action: context.send)
                            }
                        }
                    }
                    // Laid out but hidden while awaiting so the rooms replace it without a growing animation.
                    .opacity(context.viewState.roomListMode == .awaitingCachedRooms ? 0 : 1)
                case .empty:
                    HomeScreenEmptyStateLayout(minHeight: geometry.size.height) {
                        topSection
                        
                        HomeScreenEmptyStateView(context: context)
                            .layoutPriority(1)
                    }
                case .rooms:
                    LazyVStack(spacing: 0) {
                        Section {
                            if context.viewState.shouldShowEmptyFilterState {
                                RoomListFiltersEmptyStateView(state: context.filtersState)
                                    .frame(maxWidth: .infinity, minHeight: max(0, geometry.size.height - topSectionHeight))
                            } else {
                                HomeScreenRoomList(context: context)
                                    .accessibilityAddTraits(.updatesFrequently)
                            }
                        } header: {
                            topSection
                        }
                    }
                    .roomListSearchable(isEnabled: context.viewState.isRoomListSearchEnabled,
                                        isSearchFieldFocused: $context.isSearchFieldFocused,
                                        searchQuery: $context.searchQuery)
                }
            }
            .introspect(.scrollView, on: .supportedVersions) { scrollView in
                guard scrollView != scrollViewAdapter.scrollView else { return }
                scrollViewAdapter.scrollView = scrollView
            }
            .onReceive(scrollViewAdapter.didScroll) { _ in
                sendVisibleRange()
            }
            .onReceive(scrollViewAdapter.isScrolling) { _ in
                updateVisibleRange()
            }
            .onChange(of: context.searchQuery) {
                updateVisibleRange()
            }
            .onChange(of: context.viewState.visibleRooms) {
                updateVisibleRange()
                
                // We have been seeing a lot of issues around the room list not updating properly after
                // rooms shifting around:
                // * Tapping on the room list doesn't always take you to the right room  - https://github.com/element-hq/element-x-ios/issues/2386
                // * Big blank gaps in the room list - https://github.com/element-hq/element-x-ios/issues/3026
                //
                // We initially thought it's caused by the filters header or the geometry reader but
                // the problem is still reproducible without those.
                //
                // As a last attempt we will manually force it to update by shifting the
                // inner scroll view by a point every time the room list is updated
                DispatchQueue.main.async {
                    guard !scrollViewAdapter.isScrolling.value, let scrollView = scrollViewAdapter.scrollView else {
                        return
                    }
                    
                    let oldOffset = scrollView.contentOffset
                    var newOffset = scrollView.contentOffset
                    newOffset.y += 1
                    
                    scrollView.setContentOffset(newOffset, animated: false)
                    scrollView.setContentOffset(oldOffset, animated: false)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .scrollDisabled(context.viewState.roomListMode == .skeletons || context.viewState.roomListMode == .awaitingCachedRooms)
            .scrollBounceBehavior(context.viewState.roomListMode == .empty ? .basedOnSize : .automatic)
            .animation(.elementDefault, value: context.viewState.roomListMode)
            .animation(.none, value: context.viewState.visibleRooms)
        }
    }
    
    @ViewBuilder
    private var topSection: some View {
        // An empty VStack causes glitches within the room list
        if shouldShowFiltersRow || context.viewState.shouldShowBanner || showsMultiAccountGestureBanner { // AGENT-PLATFORM (Brief 0083; 1.0.5, Q9 group 5)
            VStack(spacing: 0) {
                if shouldShowFiltersRow { // AGENT-PLATFORM (Brief 0083)
                    RoomListFiltersView(state: $context.filtersState)
                }
                
                // AGENT-PLATFORM (Element X 26.12.3 sync): Spiral's banners keep their own blocks and margins. (1.0.5, Q9
                // group 5) Chats has no avatar to swipe, so the gesture banner teaches the long press on the Settings tab.
                if case let .show(state) = context.viewState.securityBannerMode {
                    HomeScreenRecoveryKeyConfirmationBanner(state: state, context: context)
                } else if context.viewState.shouldShowNewSoundBanner {
                    HomeScreenNewSoundBanner { context.send(viewAction: .dismissNewSoundBanner) }
                } else if showsMultiAccountGestureBanner {
                    HomeScreenMultiAccountGestureBanner { context.send(viewAction: .dismissMultiAccountGestureBanner) }
                }
            }
            .background(Color.compound.bgCanvasDefault)
            .readHeight($topSectionHeight)
        }
    }
    
    // AGENT-PLATFORM (1.0.5, Q9 group 5): follows the layout, so a size-class change (split view) shows or hides it.
    private var showsMultiAccountGestureBanner: Bool {
        context.viewState.showsMultiAccountGestureBanner(offersTabLongPress: offersTabLongPress)
    }
    
    // AGENT-PLATFORM (Brief 0083): the filter menu is in the bar; the list shows the tokens only while filtering.
    private var shouldShowFiltersRow: Bool {
        context.viewState.shouldShowFilters && context.filtersState.isFiltering
    }
    
    /// Often times the scroll view's content size isn't correct yet when this method is called e.g. when cancelling a search
    /// Dispatch it with a delay to allow the UI to update and the computations to be correct
    /// Once we move to iOS 17 we should remove all of this and use scroll anchors instead
    /// Update: We're on iOS 26 now and the scroll achors still don't work properly.
    private func updateVisibleRange() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { delayedUpdateVisibleRange() }
    }
    
    private func delayedUpdateVisibleRange() {
        guard scrollViewAdapter.isScrolling.value == false else {
            // Scrolling reports live through didScroll
            return
        }
        sendVisibleRange()
    }
    
    private func sendVisibleRange() {
        guard let scrollView = scrollViewAdapter.scrollView,
              context.searchQuery.isEmpty == true, // Ignore while filtering
              !context.viewState.visibleRooms.isEmpty else {
            return
        }
        
        guard scrollView.contentSize.height > scrollView.bounds.height else {
            // This list never scrolls, publish the range manually.
            context.send(viewAction: .updateVisibleItemRange(0..<context.viewState.visibleRooms.count))
            return
        }
        
        let adjustedContentSize = max(scrollView.contentSize.height - scrollView.contentInset.top - scrollView.contentInset.bottom, scrollView.bounds.height)
        let cellHeight = adjustedContentSize / Double(context.viewState.visibleRooms.count)
        
        let firstIndex = Int(max(0.0, scrollView.contentOffset.y + scrollView.contentInset.top) / cellHeight)
        let lastIndex = Int(max(0.0, scrollView.contentOffset.y + scrollView.bounds.height) / cellHeight)
        
        // This will be deduped and throttled on the view model layer
        context.send(viewAction: .updateVisibleItemRange(firstIndex..<lastIndex))
    }
}

private extension View {
    @ViewBuilder
    func roomListSearchable(isEnabled: Bool, isSearchFieldFocused: Binding<Bool>, searchQuery: Binding<String>) -> some View {
        if isEnabled {
            isSearching(isSearchFieldFocused)
                .searchable(text: searchQuery, placement: .navigationBarDrawer(displayMode: .always))
                .compoundSearchField()
                .disableAutocorrection(true)
        } else {
            self
        }
    }
}
