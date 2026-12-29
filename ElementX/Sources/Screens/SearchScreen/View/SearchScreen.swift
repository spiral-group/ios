//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Compound
import GameController
import SpiralComponents // AGENT-PLATFORM (1.0.4)
import SwiftUI
import SwiftUIIntrospect

// AGENT-PLATFORM (Brief 0083, question 343): search has no tab. This screen hosts Chats: it puts the field on Chats' bar,
// and while the field is active the results take the list's place.
struct SearchScreen<Base: View>: View {
    @Bindable var context: SearchScreenViewModel.Context
    private let base: Base
    
    @FocusState private var isSearchFieldFocused: Bool
    /// The result highlighted for hardware keyboard selection (arrow keys + return). Holds the id of a
    /// room or a message depending on the active tab.
    @State private var selectedID: String?
    /// The selection is only meaningful with a hardware keyboard, so don't highlight anything otherwise.
    @State private var isHardwareKeyboardConnected = false
    /// AGENT-PLATFORM (1.0.5): the system's controller behind the field, to know when its dismissal has finished.
    @State private var searchController = SearchControllerReference()
    
    init(context: SearchScreenViewModel.Context,
         @ViewBuilder base: () -> Base) {
        self.context = context
        self.base = base()
    }
    
    /// Previews show the results alone, without a field.
    private var isPreviewingResults: Bool {
        Base.self == EmptyView.self
    }
    
    private var showsResults: Bool {
        isPreviewingResults || context.isSearchPresented
    }
    @State private var isPresentingHistoryLimitSheet = false
    
    /// The ids of the rows the user can select, in display order. These are the breadcrumbs
    /// until a query is entered, after which they're the active tab's results.
    private var selectableIDs: [String] {
        guard context.viewState.isSearching else {
            return context.viewState.breadcrumbs.map(\.id)
        }
        
        return switch context.viewState.bindings.searchMode {
        case .rooms: context.viewState.rooms.map(\.id)
        case .messages: context.viewState.messages.map(\.id)
        }
    }
    
    var body: some View {
        ZStack {
            base
                .opacity(showsResults ? 0 : 1)
                .accessibilityHidden(showsResults)
            
            if showsResults {
                results
            }
        }
        .conditionalSearchable(isEnabled: !isPreviewingResults,
                               searchQuery: $context.searchQuery,
                               isPresented: $context.isSearchPresented)
        .searchFocused($isSearchFieldFocused)
        .autocorrectionDisabled(true)
        .scrollDismissesKeyboard(.immediately)
        .onSubmit(of: .search) {
            context.send(viewAction: .submitQuery)
            // A software keyboard's submit/search button just dismisses; only a hardware return selects.
            if isHardwareKeyboardConnected, selectedID != nil {
                selectCurrent()
            } else {
                isSearchFieldFocused = false
            }
        }
        // AGENT-PLATFORM (Brief 0083): the field takes focus when search opens and only then, so a tab's return
        // undoes the system's. That comes within a moment, if at all: after it, a focus is the person's.
        .onChange(of: context.isSearchPresented) { _, isPresented in
            isSearchFieldFocused = isPresented
            if !isPresented {
                reportWhenSearchHasClosed() // AGENT-PLATFORM (1.0.5)
            }
        }
        .onChange(of: isSearchFieldFocused) { _, isFocused in
            guard isFocused, context.isFieldReturning else { return }
            context.isFieldReturning = false
            isSearchFieldFocused = false
        }
        .onDisappear {
            context.isFieldReturning = context.isSearchPresented
        }
        .task {
            guard context.isFieldReturning else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            context.isFieldReturning = false
        }
        .searchResultsKeyboardNavigation(searchController: searchController, // AGENT-PLATFORM (1.0.5)
                                         moveUp: { moveSelection(backwards: true) },
                                         moveDown: { moveSelection(backwards: false) },
                                         cancel: { context.send(viewAction: .cancel) })
    }
    
    /// AGENT-PLATFORM (1.0.5): tells the screen once the field's dismissal has finished, so a room opened from a result
    /// isn't pushed while it runs (UIKit drops that push). SwiftUI hands the closed state to the system's controller
    /// after this update, so it is read on the next turn of the main queue: by then the dismissal has begun, and its
    /// transition says when it ends. With no dismissal running, the search has already closed.
    private func reportWhenSearchHasClosed() {
        DispatchQueue.main.async { [searchController, context] in
            guard let transitionCoordinator = searchController.controller?.transitionCoordinator,
                  transitionCoordinator.animate(alongsideTransition: nil, completion: { _ in
                      context.send(viewAction: .searchClosed)
                  }) else {
                context.send(viewAction: .searchClosed)
                return
            }
        }
    }
    
    private var results: some View {
        VStack(alignment: .leading, spacing: 0) {
            // There's nothing to switch between until the user searches for something.
            if context.viewState.isSearching {
                Picker(L10n.actionSearch, selection: $context.searchMode) {
                    ForEach(SearchScreenMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
            
            switch context.viewState.bindings.searchMode {
            case .rooms:
                if context.viewState.rooms.isEmpty, context.viewState.peopleSection == .hidden { // AGENT-PLATFORM (1.0.5)
                    if context.viewState.isLoadingRooms {
                        loadingState
                    } else {
                        emptyState
                    }
                } else {
                    roomList
                }
            case .messages:
                if context.viewState.messages.isEmpty {
                    if context.viewState.isLoadingMessages || context.viewState.isSearchPending {
                        loadingState
                    } else {
                        emptyState
                    }
                } else {
                    messagesList
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.compound.bgCanvasDefault)
        .background(tabShortcuts)
        // AGENT-PLATFORM (Brief 0083): this runs on a tab's return too, so it leaves the query and the focus alone.
        .onAppear {
            context.send(viewAction: .appeared)
            selectedID = selectableIDs.first
            updateHardwareKeyboardConnected()
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in
            updateHardwareKeyboardConnected()
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in
            updateHardwareKeyboardConnected()
        }
        // Reset to the first result when the results change (e.g. a new query), keyed on the top result
        // so pagination and background updates that leave it untouched don't clobber the selection.
        .onChange(of: selectableIDs.first) {
            selectedID = selectableIDs.first
        }
        // Reset the selection to the top when switching tabs.
        .onChange(of: context.viewState.bindings.searchMode) {
            selectedID = selectableIDs.first
        }
        .sheet(isPresented: $isPresentingHistoryLimitSheet) {
            SearchScreenHistoryLimitSheet()
        }
        // AGENT-PLATFORM (1.0.5): a new person is confirmed before their chat starts, as in Start chat.
        .sheet(item: $context.personToInvite) { userToInvite in
            SendInviteConfirmationView(userToInvite: userToInvite, mediaProvider: context.mediaProvider) {
                context.send(viewAction: .startDirectChat(userToInvite.user))
            }
        }
    }
    
    @ViewBuilder
    private var emptyState: some View {
        if context.viewState.isSearching, context.viewState.bindings.searchMode == .messages {
            SearchScreenMessagesNoResultsView(query: context.searchQuery) { isPresentingHistoryLimitSheet = true }
        } else if context.viewState.isSearching {
            TitleAndIcon(title: L10n.commonNoResults,
                         subtitle: L10n.screenSearchNoResultsMessage(context.searchQuery),
                         icon: \.search,
                         iconStyle: .defaultSolid)
                .frame(maxWidth: .infinity)
                .padding(40)
        } else if !context.viewState.breadcrumbs.isEmpty {
            breadcrumbsList
        } else {
            TitleAndIcon(title: L10n.screenSearchEmptyStateTitle,
                         subtitle: L10n.screenSearchEmptyStateMessage,
                         icon: \.search,
                         iconStyle: .defaultSolid)
                .frame(maxWidth: .infinity)
                .padding(40)
        }
    }
    
    private var loadingState: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .padding(40)
    }
    
    private var roomList: some View {
        List {
            // AGENT-PLATFORM (1.0.5): the chats get a header once «People in Spiral» may follow them.
            if context.viewState.showsChatsHeader {
                Section {
                    roomRows
                } header: {
                    Text(L10n.screenSearchTabChats)
                        .compoundListSectionHeader()
                }
            } else {
                roomRows
            }
            
            SearchScreenPeopleSectionView(section: context.viewState.peopleSection, context: context) // AGENT-PLATFORM (1.0.5)
        }
        .compoundList(.plain)
    }
    
    // AGENT-PLATFORM (1.0.5): upstream's rows, split out of `roomList` for its sections.
    private var roomRows: some View {
        ForEach(context.viewState.rooms) { room in
            SearchScreenRoomCell(room: room,
                                 context: context,
                                 isSelected: isHardwareKeyboardConnected && selectedID == room.id)
                .onAppear {
                    if room == context.viewState.rooms.first {
                        context.send(viewAction: .reachedTop)
                    } else if room == context.viewState.rooms.last {
                        context.send(viewAction: .reachedBottom)
                    }
                }
        }
    }
    
    private var messagesList: some View {
        List {
            ForEach(context.viewState.messages) { message in
                SearchScreenMessageCell(message: message,
                                        context: context,
                                        isSelected: isHardwareKeyboardConnected && selectedID == message.id)
                    .onAppear {
                        if message == context.viewState.messages.last {
                            context.send(viewAction: .reachedBottom)
                        }
                    }
            }
        }
        .compoundList(.plain)
    }
    
    private var breadcrumbsList: some View {
        List {
            Section {
                ForEach(context.viewState.breadcrumbs) { breadcrumb in
                    let isSelected = isHardwareKeyboardConnected && selectedID == breadcrumb.id
                    
                    let onRemove = { context.send(viewAction: .removeBreadcrumb(breadcrumb)) }
                    
                    switch breadcrumb {
                    case .query(let query):
                        SearchScreenQueryCell(query: query, isSelected: isSelected, onRemove: onRemove) { context.searchQuery = query }
                    case .room(let room):
                        SearchScreenRoomCell(room: room, context: context, isSelected: isSelected, avatarSize: .searchHistory, onRemove: onRemove)
                    }
                }
            } header: {
                HStack(spacing: 8) {
                    Text(L10n.screenSearchRecentSearches)
                        .compoundListSectionHeader()
                    
                    Spacer()
                    
                    // The compound text link style has no accent colour variant.
                    Button { context.send(viewAction: .clearBreadcrumbs) } label: {
                        Text(L10n.actionClearAll)
                            .font(.compound.bodyMDSemibold)
                            .foregroundStyle(.compound.textActionAccent)
                    }
                }
            }
        }
        .compoundList(.plain)
    }
    
    /// Hidden buttons that switch tabs via ⌘1/⌘2, the common shortcut for jumping to tab N.
    private var tabShortcuts: some View {
        ForEach(Array(SearchScreenMode.allCases.enumerated()), id: \.element) { index, mode in
            Button("") { context.searchMode = mode }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .hidden()
        }
    }
    
    private func moveSelection(backwards: Bool) {
        let ids = selectableIDs
        guard let selectedID,
              let currentIndex = ids.firstIndex(of: selectedID)
        else {
            selectedID = ids.first
            return
        }
        
        let nextIndex = backwards ? currentIndex - 1 : currentIndex + 1
        guard ids.indices.contains(nextIndex) else { return }
        self.selectedID = ids[nextIndex]
    }
    
    private func selectCurrent() {
        guard let selectedID else { return }
        
        guard context.viewState.isSearching else {
            let breadcrumb = context.viewState.breadcrumbs.first { $0.id == selectedID }
            switch breadcrumb {
            case .query(let query):
                context.searchQuery = query
            case .room(let room):
                context.send(viewAction: .selectRoom(roomID: room.id))
            case nil:
                break
            }
            return
        }
        
        switch context.viewState.bindings.searchMode {
        case .rooms:
            context.send(viewAction: .selectRoom(roomID: selectedID))
        case .messages:
            guard let message = context.viewState.messages.first(where: { $0.id == selectedID }) else { return }
            context.send(viewAction: .selectMessage(roomID: message.roomID, eventID: message.id))
        }
    }
    
    private func updateHardwareKeyboardConnected() {
        // AGENT-PLATFORM (1.0.5): the test simulator's keyboard connects a moment after launch, which highlighted the first
        // row in snapshots that wait for the people search.
        isHardwareKeyboardConnected = GCKeyboard.coalesced != nil && !ProcessInfo.isRunningUnitTests
    }
}

// Previews show the results without a field, so nothing needs the type's `Base`.
extension SearchScreen where Base == EmptyView {
    init(context: SearchScreenViewModel.Context) {
        self.init(context: context) { EmptyView() }
    }
}

private extension View {
    /// Searchable makes the preview contents randomly appear lower
    @ViewBuilder func conditionalSearchable(isEnabled: Bool,
                                            searchQuery: Binding<String>,
                                            isPresented: Binding<Bool>) -> some View {
        if isEnabled {
            searchable(text: searchQuery,
                       isPresented: isPresented,
                       placement: .navigationBarDrawer(displayMode: .always),
                       prompt: L10n.actionSearch)
                .compoundSearchField()
        } else {
            self
        }
    }
}

private struct SearchScreenRoomCell: View {
    let room: SearchScreenRoom
    let context: SearchScreenViewModel.Context
    let isSelected: Bool
    var avatarSize: RoomAvatarSizeOnScreen = .search
    var onRemove: (() -> Void)?
    
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    
    var body: some View {
        Button {
            context.send(viewAction: .selectRoom(roomID: room.id))
        } label: {
            HStack(spacing: 16) {
                avatar
                
                ZStack(alignment: .leading) {
                    SearchScreenRowHeightPlaceholder()
                    
                    VStack(alignment: .leading, spacing: 2) {
                        title // AGENT-PLATFORM (1.0.4)
                            .font(.compound.bodyLGSemibold)
                            .foregroundStyle(.compound.textPrimary)
                        
                        if !room.description.isEmpty {
                            Text(room.description)
                                .font(.compound.bodyMD)
                                .foregroundStyle(.compound.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                
                if let onRemove {
                    SearchScreenRemoveBreadcrumbButton(action: onRemove)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .buttonStyle(SearchScreenRoomCellButtonStyle(isSelected: isSelected))
        .accessibilityIdentifier(A11yIdentifiers.searchScreen.roomName(room.title))
        .listRowInsets(.init())
        .listRowSeparator(.hidden)
        .rowDivider()
    }
    
    /// AGENT-PLATFORM (1.0.4): an agent's name gives way in its owner's part, never in its role («Olena Kov… · assistant»).
    @ViewBuilder
    private var title: some View {
        if room.avatar.heroUserID.map(SpiralAppPostSession.isAgent) ?? false {
            SpiralAgentNameLine(room.title)
        } else {
            Text(room.title)
                .lineLimit(1)
        }
    }
    
    @ViewBuilder
    private var avatar: some View {
        if dynamicTypeSize < .accessibility3 {
            RoomAvatarImage(avatar: room.avatar,
                            avatarSize: .room(on: avatarSize),
                            mediaProvider: context.mediaProvider)
                .dynamicTypeSize(dynamicTypeSize < .accessibility1 ? dynamicTypeSize : .accessibility1)
                .accessibilityHidden(true)
        }
    }
}

struct SearchScreenRoomCellButtonStyle: ButtonStyle { // AGENT-PLATFORM (1.0.5): not private, the people rows use it
    let isSelected: Bool
    
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(isSelected || configuration.isPressed ? Color.compound.bgSubtleSecondary : Color.compound.bgCanvasDefault)
            .contentShape(Rectangle())
            .animation(isSelected ? .none : .easeOut(duration: 0.1).disabledDuringTests(), value: isSelected)
    }
}

private struct SearchScreenQueryCell: View {
    let query: String
    let isSelected: Bool
    let onRemove: () -> Void
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                CompoundIcon(\.history, size: .small, relativeTo: .compound.bodyLG)
                    .foregroundStyle(.compound.iconPrimary)
                    .scaledFrame(width: 32, height: 32)
                    .background(.compound.bgSubtleSecondary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                
                ZStack(alignment: .leading) {
                    SearchScreenRowHeightPlaceholder()
                    
                    Text(query)
                        .font(.compound.bodyLG)
                        .foregroundStyle(.compound.textPrimary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                
                SearchScreenRemoveBreadcrumbButton(action: onRemove)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .buttonStyle(SearchScreenRoomCellButtonStyle(isSelected: isSelected))
        .listRowInsets(.init())
        .listRowSeparator(.hidden)
        .rowDivider()
    }
}

/// Reserves the height of a title and subtitle so every row matches, scaling with dynamic type.
struct SearchScreenRowHeightPlaceholder: View { // AGENT-PLATFORM (1.0.5): not private, the people rows use it
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: " ")
                .font(.compound.bodyLGSemibold)
            Text(verbatim: " ")
                .font(.compound.bodyMD)
        }
        .hidden()
        .accessibilityHidden(true)
    }
}

private struct SearchScreenRemoveBreadcrumbButton: View {
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            CompoundIcon(\.close)
                .foregroundStyle(.compound.iconTertiary)
                .accessibilityLabel(L10n.actionRemove)
        }
        // Borderless so the button handles its own taps instead of the row it's nested in.
        .buttonStyle(.borderless)
    }
}

private struct SearchScreenMessageCell: View {
    let message: SearchScreenMessage
    let context: SearchScreenViewModel.Context
    let isSelected: Bool
    
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    
    var body: some View {
        Button {
            context.send(viewAction: .selectMessage(roomID: message.roomID, eventID: message.id))
        } label: {
            HStack(alignment: .top, spacing: 16) {
                avatar
                
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(message.roomName)
                            .font(.compound.bodyLGSemibold)
                            .foregroundStyle(.compound.textPrimary)
                            .lineLimit(3)
                        
                        Spacer()
                        
                        Text(message.timestamp.formattedMinimal())
                            .font(.compound.bodySM)
                            .foregroundStyle(.compound.textSecondary)
                    }
                    
                    if let mediaPreview = message.mediaPreview {
                        SearchScreenMediaPreviewView(preview: mediaPreview, mediaProvider: context.mediaProvider)
                    } else if let preview = message.preview {
                        Text(preview)
                            .font(.compound.bodyMD)
                            .foregroundStyle(.compound.textSecondary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .buttonStyle(SearchScreenRoomCellButtonStyle(isSelected: isSelected))
        .listRowInsets(.init())
        .listRowSeparator(.hidden)
        .rowDivider()
    }
    
    @ViewBuilder
    private var avatar: some View {
        if dynamicTypeSize < .accessibility3 {
            RoomAvatarImage(avatar: message.roomAvatar,
                            avatarSize: .room(on: .search),
                            mediaProvider: context.mediaProvider)
                .dynamicTypeSize(dynamicTypeSize < .accessibility1 ? dynamicTypeSize : .accessibility1)
                .accessibilityHidden(true)
        }
    }
}

private struct SearchScreenMediaPreviewView: View {
    let preview: SearchScreenMediaPreview
    let mediaProvider: MediaProviderProtocol?
    
    var body: some View {
        HStack(spacing: 8) {
            media
                .scaledFrame(width: 36, height: 36)
            
            VStack(alignment: .leading, spacing: 0) {
                Text(preview.title)
                    .font(.compound.bodyLG)
                    .foregroundStyle(.compound.textPrimary)
                    .lineLimit(1)
                Text(preview.details)
                    .font(.compound.bodySM)
                    .foregroundStyle(.compound.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.compound.bgSubtleSecondary, in: RoundedRectangle(cornerRadius: 12))
    }
    
    @ViewBuilder
    private var media: some View {
        switch preview.kind {
        case .file:
            icon(\.attachment)
        case .audio:
            icon(\.audio)
        case .image(let thumbnail, let size, let blurhash):
            thumbnailView(thumbnail, size: size, blurhash: blurhash, isVideo: false)
        case .video(let thumbnail, let size, let blurhash):
            thumbnailView(thumbnail, size: size, blurhash: blurhash, isVideo: true)
        }
    }
    
    private func icon(_ icon: KeyPath<CompoundIcons, Image>) -> some View {
        CompoundIcon(icon)
            .foregroundStyle(.compound.iconPrimary)
            .scaledFrame(width: 36, height: 36)
            // AGENT-PLATFORM: Spiral's iconOnSolidPrimary is white in dark mode too, under the white icon.
            .background(.compound.bgCanvasDefault,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
    
    private func thumbnailView(_ thumbnail: MediaSourceProxy?, size: CGSize?, blurhash: String?, isVideo: Bool) -> some View {
        // AGENT-PLATFORM: Spiral's bgSubtlePrimary is white in light mode, under the white play icon; the
        // empty-item gray is translucent, so it shows on the card in both modes. The image covers it.
        Color.compound._bgEmptyItemAlpha // Let the image aspect fill in place
            .overlay {
                if let thumbnail {
                    LoadableImage(mediaSource: thumbnail,
                                  blurhash: blurhash,
                                  size: size,
                                  mediaProvider: mediaProvider) {
                        Color.clear // AGENT-PLATFORM: the gray behind shows through
                    }
                    .mediaGalleryTimelineAspectRatio(size: size)
                }
            }
            .overlay {
                if isVideo {
                    CompoundIcon(\.playSolid, size: .small, relativeTo: .body)
                        .foregroundStyle(.compound.iconOnSolidPrimary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

private extension View {
    /// Forwards hardware up/down arrow and escape presses from the system search field to the given closures.
    ///
    /// The `.search` role tab owns its text field, so there's no SwiftUI hook for its key presses. We reach the
    /// field through the navigation stack (as ``SearchFieldStyle`` does) and swap its class for one that overrides
    /// `pressesBegan` — the same key interception the old global search performed on its own field.
    func searchResultsKeyboardNavigation(searchController: SearchControllerReference, // AGENT-PLATFORM (1.0.5)
                                         moveUp: @escaping () -> Void, moveDown: @escaping () -> Void, cancel: @escaping () -> Void) -> some View {
        introspect(.navigationStack, on: .supportedVersions, scope: .ancestor) { navigationController in
            guard let controller = navigationController.navigationBar.topItem?.searchController else {
                return
            }
            searchController.controller = controller // AGENT-PLATFORM (1.0.5)
            let textField = controller.searchBar.searchTextField
            
            if !(textField is KeyNavigatingSearchTextField) {
                object_setClass(textField, KeyNavigatingSearchTextField.self)
            }
            
            KeyNavigatingSearchTextField.keyHandler = { keyCode in
                switch keyCode {
                case .keyboardUpArrow:
                    moveUp()
                case .keyboardDownArrow:
                    moveDown()
                case .keyboardEscape:
                    cancel()
                default:
                    return false
                }
                return true
            }
        }
    }
}

/// AGENT-PLATFORM (1.0.5): the system's search controller behind Chats' field, held weakly; it isn't view state.
@MainActor
final class SearchControllerReference {
    weak var controller: UISearchController?
}

/// A `UISearchTextField` whose class is installed at runtime via `object_setClass`, so it must not declare any
/// stored properties. The handler is static, which is fine as there's only ever a single search field.
private final class KeyNavigatingSearchTextField: UISearchTextField {
    static var keyHandler: ((UIKeyboardHIDUsage) -> Bool)?
    
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let keyCode = presses.first?.key?.keyCode, Self.keyHandler?(keyCode) == true {
            return
        }
        super.pressesBegan(presses, with: event)
    }
}

// MARK: - Previews

struct SearchScreen_Previews: PreviewProvider, TestablePreview {
    static let emptyViewModel = SearchScreenViewModel(roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded([]))),
                                                      userSession: UserSessionMock(.init(clientProxy: makeClientProxy())),
                                                      userIndicatorController: UserIndicatorControllerMock())
    static let noResultsViewModel = SearchScreenViewModel(roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded([]))),
                                                          userSession: UserSessionMock(.init(clientProxy: makeClientProxy())),
                                                          userIndicatorController: UserIndicatorControllerMock(),
                                                          initialSearchQuery: "John Doe")
    static let roomsViewModel = SearchScreenViewModel(roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(.mockRooms))),
                                                      userSession: UserSessionMock(.init(clientProxy: makeClientProxy())),
                                                      userIndicatorController: UserIndicatorControllerMock(),
                                                      initialSearchQuery: "Foundation")
    static let messagesViewModel = SearchScreenViewModel(roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded([]))),
                                                         userSession: UserSessionMock(.init(clientProxy: makeClientProxy(searchService: makeSearchService(results: .mockResults)))),
                                                         userIndicatorController: UserIndicatorControllerMock(),
                                                         initialSearchQuery: "Foundation",
                                                         initialSearchMode: .messages)
    static let loadingMessagesViewModel = SearchScreenViewModel(roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded([]))),
                                                                userSession: UserSessionMock(.init(clientProxy: makeClientProxy(searchService: makeSearchService(paginationState: .loading)))),
                                                                userIndicatorController: UserIndicatorControllerMock(),
                                                                initialSearchQuery: "Foundation",
                                                                initialSearchMode: .messages)
    
    static let breadcrumbsViewModel = SearchScreenViewModel(roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded([]))),
                                                            userSession: UserSessionMock(.init(clientProxy: makeClientProxy(),
                                                                                               userSettings: makeUserSettings(breadcrumbs: [.room(roomID: "!room1:matrix.org"),
                                                                                                                                            .query("Bob"),
                                                                                                                                            .room(roomID: "!room5:matrix.org"),
                                                                                                                                            .query("Element HR"),
                                                                                                                                            .query("Alice")]))),
                                                            userIndicatorController: UserIndicatorControllerMock())
    
    static var previews: some View {
        ElementNavigationStack {
            SearchScreen(context: emptyViewModel.context)
        }
        .previewDisplayName("Empty")
        
        ElementNavigationStack {
            SearchScreen(context: breadcrumbsViewModel.context)
        }
        .previewDisplayName("Recent searches")
        
        ElementNavigationStack {
            SearchScreen(context: noResultsViewModel.context)
        }
        .snapshotPreferences(expect: noResultsViewModel.context.observe(\.viewState.people).map(\.isSettled)) // AGENT-PLATFORM (1.0.5)
        .previewDisplayName("No results")
        
        ElementNavigationStack {
            SearchScreen(context: roomsViewModel.context)
        }
        .snapshotPreferences(expect: roomsViewModel.context.observe(\.viewState.people).map(\.isSettled)) // AGENT-PLATFORM (1.0.5)
        .previewDisplayName("Rooms")
        
        ElementNavigationStack {
            SearchScreen(context: messagesViewModel.context)
        }
        // AGENT-PLATFORM: the results arrive on the main queue after the first render; wait for them (their
        // timestamps are the fixed `Date.mock`, so the snapshot doesn't change with the clock).
        .snapshotPreferences(expect: messagesViewModel.context.observe(\.viewState.messages).map { !$0.isEmpty })
        .previewDisplayName("Messages")
        
        ElementNavigationStack {
            SearchScreen(context: loadingMessagesViewModel.context)
        }
        .previewDisplayName("Loading messages")
    }
    
    private static func makeSearchService(results: [SearchServiceResult] = [], paginationState: SearchServicePaginationState = .idle(endReached: true)) -> SearchServiceProxyMock {
        let mock = SearchServiceProxyMock()
        mock.underlyingResultsPublisher = CurrentValueSubject<[SearchServiceResult], Never>(results).asCurrentValuePublisher()
        mock.underlyingPaginationStatePublisher = CurrentValueSubject(paginationState).asCurrentValuePublisher()
        mock.setQueryReturnValue = .success(())
        return mock
    }
    
    private static func makeUserSettings(breadcrumbs: [SearchBreadcrumb]) -> UserSettings {
        let userSettings = UserSettings.mock()
        userSettings.account.searchBreadcrumbs = breadcrumbs
        return userSettings
    }
    
    private static func makeClientProxy(searchService: SearchServiceProxyMock = makeSearchService()) -> ClientProxyMock {
        let mock = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        mock.searchService = searchService
        let names: [String: String] = ["!room1:matrix.org": "Alice", "!room2:matrix.org": "Bob", "!room3:matrix.org": "Coline",
                                       "!room4:matrix.org": "Bob", "!room5:matrix.org": "Office", "!room6:matrix.org": "Data analytics",
                                       "!room7:matrix.org": "Alice", "!room8:matrix.org": "Bob", "!room9:matrix.org": "Coline"]
        mock.roomSummaryForIdentifierClosure = { id in
            let name = names[id] ?? id
            return .mock(id: id, name: name, canonicalAlias: "#\(name.lowercased()):matrix.org")
        }
        return mock
    }
}

private extension [SearchServiceResult] {
    static var mockResults: [SearchServiceResult] {
        [
            SearchServiceResult(roomID: "!room1:matrix.org",
                                eventID: "$1",
                                sender: .init(id: "@alice:matrix.org", displayName: "Alice"),
                                content: .message(.text(.init(body: "Have you read the Foundation series?"))),
                                timestamp: .mock),
            SearchServiceResult(roomID: "!room2:matrix.org",
                                eventID: "$2",
                                sender: .init(id: "@bob:matrix.org", displayName: "Bob"),
                                content: .message(.text(.init(body: "The Second Foundation was hidden at the other end of the galaxy."))),
                                timestamp: .mock),
            SearchServiceResult(roomID: "!room3:matrix.org",
                                eventID: "$3",
                                sender: .init(id: "@coline:matrix.org", displayName: "Coline"),
                                content: .message(.file(.init(filename: "Foundation.pdf",
                                                              caption: nil,
                                                              source: nil,
                                                              fileSize: 4 * 1024 * 1024,
                                                              thumbnailSource: nil,
                                                              contentType: nil))),
                                timestamp: .mock),
            SearchServiceResult(roomID: "!room4:matrix.org",
                                eventID: "$4",
                                sender: .init(id: "@bob:matrix.org", displayName: "Bob"),
                                content: .message(.audio(.init(filename: "Foundation.mp3",
                                                               caption: nil,
                                                               duration: 42,
                                                               waveform: nil,
                                                               source: nil,
                                                               fileSize: 4 * 1024 * 1024,
                                                               contentType: nil))),
                                timestamp: .mock),
            SearchServiceResult(roomID: "!room5:matrix.org",
                                eventID: "$5",
                                sender: .init(id: "@office:matrix.org", displayName: "Office"),
                                content: .message(.image(.init(filename: "Foundation.jpg",
                                                               caption: nil,
                                                               source: .mockImage,
                                                               imageInfo: .mockImage(),
                                                               contentType: nil))),
                                timestamp: .mock),
            SearchServiceResult(roomID: "!room6:matrix.org",
                                eventID: "$6",
                                sender: .init(id: "@data:matrix.org", displayName: "Data analytics"),
                                content: .message(.video(.init(filename: "Foundation.mp4",
                                                               caption: nil,
                                                               videoInfo: .mockVideo,
                                                               thumbnailSource: .mockImage,
                                                               thumbnailInfo: .mockThumbnail,
                                                               blurhash: nil,
                                                               contentType: nil))),
                                timestamp: .mock),
            // AGENT-PLATFORM: a video without a thumbnail shows the placeholder behind its play icon.
            SearchServiceResult(roomID: "!room6:matrix.org",
                                eventID: "$6b",
                                sender: .init(id: "@data:matrix.org", displayName: "Data analytics"),
                                content: .message(.video(.init(filename: "Foundation trailer.mp4",
                                                               caption: nil,
                                                               videoInfo: .mockVideo,
                                                               thumbnailSource: nil,
                                                               thumbnailInfo: nil,
                                                               blurhash: nil,
                                                               contentType: nil))),
                                timestamp: .mock),
            SearchServiceResult(roomID: "!room7:matrix.org",
                                eventID: "$7",
                                sender: .init(id: "@alice:matrix.org", displayName: "Alice"),
                                content: .poll(question: "What's your favourite Foundation book?"),
                                timestamp: .mock),
            SearchServiceResult(roomID: "!room8:matrix.org",
                                eventID: "$8",
                                sender: .init(id: "@bob:matrix.org", displayName: "Bob"),
                                content: .liveLocation,
                                timestamp: .mock),
            SearchServiceResult(roomID: "!room9:matrix.org",
                                eventID: "$9",
                                sender: .init(id: "@coline:matrix.org", displayName: "Coline"),
                                content: .redacted,
                                timestamp: .mock)
        ]
    }
}
