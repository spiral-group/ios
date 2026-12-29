//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): the Calls tab (`~/Projects/docs/DESIGNS/calls-redesign-2026-12-24/`).
//

import Compound
import MatrixRustSDK // The previews start from Rust's answer.
import MatrixRustSDKMocks
import SpiralComponents
import SwiftUI

/// The calls of all chats, the newest on top, and the tab's second half, Contacts, under one switch and one search.
///
/// Contacts is given to it as `contacts`: with nothing there, there is no switch and nothing that leads to it.
struct CallsScreen: View {
    @Bindable var context: CallsScreenViewModel.Context
    var contacts: ContactsScreenViewModel.Context?
    
    @State private var width: CGFloat = 0
    /// What an iPad's window has before the bar's first button, once it isn't as large as the screen.
    @State private var windowControlsWidth: CGFloat = 0
    
    private static let topID = "top"
    
    private var viewState: CallsScreenViewState {
        context.viewState
    }
    
    private var showsContacts: Bool {
        contacts != nil && context.part == .contacts
    }
    
    var body: some View {
        ZStack {
            // It stays under the search as it was, so that closing it brings back the half, its filter and its place.
            half
                .opacity(viewState.search == nil ? 1 : 0)
                .accessibilityHidden(viewState.search != nil)
            
            if let search = viewState.search {
                CallsSearchList(search: search, contacts: contacts, context: context)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .onGeometryChange(for: CGFloat.self) { geometry in
            if #available(iOS 26, *) { geometry.containerCornerInsets.topLeading.width } else { 0 }
        } action: { windowControlsWidth = $0 }
        .background(Color.compound.bgCanvasDefault.ignoresSafeArea())
        .navigationTitle(viewState.title)
        .toolbarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .callsSearchable(query: $context.searchQuery, isPresented: $context.isSearchPresented, isFocused: $context.isSearchFocused,
                         isAvailable: !viewState.isEditing)
        .contactsQuestions(contacts)
        .alert(item: $context.alertInfo)
        .onChange(of: context.part) { context.send(viewAction: .partChanged) }
        .onChange(of: context.searchQuery) { context.send(viewAction: .searchChanged) }
        .onChange(of: context.isSearchPresented) { context.send(viewAction: .searchChanged) }
        // A line that comes isn't read out: VoiceOver hears «Connecting…» once each time it starts, as in Chats.
        .onChange(of: viewState.isConnecting) { _, isConnecting in
            if isConnecting {
                AccessibilityNotification.Announcement(UntranslatedL10n.screenRoomHeaderConnecting).post()
            }
        }
    }
    
    // MARK: - The halves
    
    @ViewBuilder
    private var half: some View {
        if let contacts, showsContacts {
            ContactsScreen(context: contacts, isConnecting: viewState.isConnecting)
        } else {
            switch viewState.content {
            case .loading:
                // The rows' own size and place, so that nothing jumps when they come, and as many as fit under the heading.
                GeometryReader { geometry in
                    SpiralPreloader(label: L10n.commonLoading) {
                        VStack(spacing: 0) {
                            CallsListHeading(String(repeating: "0", count: 9))
                            CallsPlaceholderRows(count: max(1, Int(geometry.size.height / CallsListMetrics.rowHeight) - 1))
                        }
                    }
                    .frame(height: geometry.size.height, alignment: .top)
                    .clipped()
                }
                .accessibilityIdentifier(A11yIdentifiers.callsScreen.loading)
            case .empty(let reason):
                CallsEmptyView(reason: reason, findSomeone: contacts.map { _ in { context.part = .contacts } })
                    .overlay(alignment: .top) {
                        if viewState.showsFilter || viewState.isConnecting { heading }
                    }
            case .rows(let rows):
                list(rows)
            }
        }
    }
    
    private func list(_ rows: [CallsScreenRow]) -> some View {
        ScrollViewReader { proxy in
            List(selection: viewState.isEditing ? $context.selectedRowIDs : nil) {
                heading
                    .id(Self.topID)
                    .selectionDisabled()
                    .callsListRow()
                
                CallsListRows(rows: rows, isEditing: viewState.isEditing, listWidth: width, context: context)
                
                if viewState.isLoadingOlder {
                    OlderCallsLoader()
                        .selectionDisabled()
                        .callsListRow()
                }
            }
            .callsList()
            .environment(\.editMode, $context.editMode)
            .onScrollToEnd { context.send(viewAction: .reachedEnd) }
            // Another filter's list begins at its top.
            .onChange(of: viewState.filter) { proxy.scrollTo(Self.topID, anchor: .top) }
        }
        .accessibilityIdentifier(A11yIdentifiers.callsScreen.list)
    }
    
    /// Which calls are shown, and the way to change it. While calls are chosen it only says so.
    private var heading: some View {
        CallsListHeading(isConnecting: viewState.isConnecting) {
            if viewState.isEditing || !viewState.showsFilter {
                CallsHeadingText(title: viewState.filter.title, isFiltering: viewState.filter != .all)
                    .opacity(viewState.showsFilter ? 1 : 0)
                    .accessibilityHidden(!viewState.showsFilter)
            } else {
                filterMenu
            }
        }
    }
    
    /// Blue while only the missed calls show, as Chats' filter is while it is on.
    private var filterMenu: some View {
        let isFiltering = viewState.filter != .all
        return Menu {
            Picker(UntranslatedL10n.screenRoomlistFilterMenuTitle, selection: Binding { viewState.filter } set: { context.send(viewAction: .setFilter($0)) }) {
                Text(CallHistoryFilter.all.title).tag(CallHistoryFilter.all)
                Text(CallHistoryFilter.missed.title).tag(CallHistoryFilter.missed)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: CompoundDesignTokens.space1X) {
                Text(viewState.filter.title)
                    .font(.compound.bodyMDSemibold)
                    .multilineTextAlignment(.leading)
                CompoundIcon(\.chevronDown, size: .xSmall, relativeTo: .compound.bodyMDSemibold)
            }
            .foregroundStyle(isFiltering ? .compound.textActionAccent : .compound.textSecondary)
            .callsHeadingPlace()
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(UntranslatedL10n.screenRoomlistFilterMenuTitle)
        .accessibilityValue(viewState.filter.title)
        .accessibilityIdentifier(A11yIdentifiers.callsScreen.filter)
    }
    
    // MARK: - The bar
    
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if viewState.isEditing {
            ToolbarItem(placement: .topBarLeading) {
                ToolbarButton(role: .destructive(title: L10n.actionDelete)) { context.send(viewAction: .deleteSelected) }
                    // On iOS 18 it is a word, as blue as «Done» without this; the glass has its own red.
                    .tint(.compound.textCriticalPrimary)
                    .disabled(viewState.selectedCallCount == 0)
            }
            ToolbarItem(placement: .confirmationAction) {
                ToolbarButton(role: .done) { context.send(viewAction: .endEditing) }
            }
        } else {
            if viewState.canEdit, !showsContacts {
                ToolbarItem(placement: .topBarLeading) {
                    // A glyph, not the word: «Редактировать» pushed the title out of the middle. What it begins is a choice.
                    Button { context.send(viewAction: .edit) } label: {
                        CompoundIcon(\.checkCircle)
                    }
                    .disabled(!viewState.isBarActive)
                    .accessibilityLabel(L10n.actionEdit)
                    .accessibilityIdentifier(A11yIdentifiers.callsScreen.edit)
                }
            }
            if contacts != nil {
                ToolbarItem(placement: .principal) { partsSwitch }
            }
        }
    }
    
    /// Of its words' width, but wide enough to be the bar's middle, and on the narrowest screens of what the bar has between
    /// its buttons: the longest words would lie under them. As wide in both halves, though one has no button before it, so that
    /// nothing moves under the finger. Only in an iPad's small window it does by some 30 points: its middle there is what the
    /// window's controls and that button leave.
    private var partsSwitch: some View {
        IdealWidthLayout(minWidth: 220, maxWidth: Self.roomForSwitch(barWidth: width, windowControlsWidth: windowControlsWidth)) { partsPicker }
    }
    
    /// - Parameters:
    ///   - barWidth: Zero before it is measured, when there is no limit.
    ///   - windowControlsWidth: What the controls of an iPad's small window take before the first button.
    static func roomForSwitch(barWidth: CGFloat, windowControlsWidth: CGFloat) -> CGFloat {
        let sides = 2 * (CompoundDesignTokens.space4X + CompoundDesignTokens.space11X + CompoundDesignTokens.space2X) + windowControlsWidth
        return barWidth > sides ? barWidth - sides : .infinity
    }
    
    private var partsPicker: some View {
        Picker(UntranslatedL10n.screenHomeTabCalls, selection: $context.part) {
            Text(UntranslatedL10n.screenHomeTabCalls).tag(CallsScreenPart.calls)
            Text(UntranslatedL10n.screenContactsTitle).tag(CallsScreenPart.contacts)
        }
        .pickerStyle(.segmented)
        .disabled(!viewState.isBarActive)
        .accessibilityIdentifier(A11yIdentifiers.callsScreen.parts)
    }
}

/// A control as wide as it likes to be, but no narrower than it should look and no wider than there is room.
private struct IdealWidthLayout: Layout {
    let minWidth: CGFloat
    let maxWidth: CGFloat
    
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first.map { $0.sizeThatFits(self.proposal(for: $0)) } ?? .zero
    }
    
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first.map { $0.place(at: bounds.origin, proposal: self.proposal(for: $0)) }
    }
    
    private func proposal(for control: LayoutSubview) -> ProposedViewSize {
        ProposedViewSize(width: min(max(control.sizeThatFits(.unspecified).width, minWidth), maxWidth), height: nil)
    }
}

private extension CallHistoryFilter {
    var title: String {
        switch self {
        case .all: UntranslatedL10n.screenCallsFilterAll
        case .missed: UntranslatedL10n.screenCallsFilterMissed
        }
    }
}

/// The calls of a list, the tab's own or the search's.
struct CallsListRows: View {
    /// What the list takes from a row for its tick while calls are chosen.
    @State private var tickWidth: CGFloat = 0
    
    let rows: [CallsScreenRow]
    var isEditing = false
    /// The list's own, needed only where calls are chosen.
    var listWidth: CGFloat = 0
    let context: CallsScreenViewModel.Context
    
    var body: some View {
        ForEach(rows) { row in
            CallsRowView(row: row, isEditing: isEditing, mediaProvider: context.mediaProvider) { context.send(viewAction: $0) }
                // A call that goes has no tick, and stands on the others' line all the same.
                .padding(.leading, isEditing && !row.canDelete ? tickWidth : 0)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
                    if isEditing, row.canDelete { tickWidth = max(0, listWidth - width) }
                }
                .swipeActions(edge: .trailing) {
                    if row.canDelete {
                        // No `.destructive` role: the row stays until the person has answered, and Rust's list lost it.
                        Button { context.send(viewAction: .delete(rowID: row.id)) } label: {
                            Label(L10n.actionDelete, icon: \.delete)
                        }
                        .tint(.compound.bgCriticalPrimary)
                    }
                }
                .selectionDisabled(!row.canDelete)
                .callsListRow()
        }
    }
}

/// Older calls on their way, in the places they will take.
private struct OlderCallsLoader: View {
    var body: some View {
        VStack(spacing: 0) {
            SpiralPreloader(label: L10n.commonLoading) { CallsPlaceholderRows(count: 3) }
                .accessibilityHidden(true)
            CallsProgressLine(title: UntranslatedL10n.screenCallsLoadingOlder)
        }
    }
}

private struct CallsEmptyView: View {
    let reason: CallsScreenNoRows
    /// To Contacts; nil while there is none.
    let findSomeone: (() -> Void)?
    
    var body: some View {
        content
            .centredInScrollView()
            .accessibilityIdentifier(A11yIdentifiers.callsScreen.empty)
    }
    
    @ViewBuilder
    private var content: some View {
        switch reason {
        case .noCalls:
            SpiralEmptyState(symbol: .phone,
                             title: UntranslatedL10n.screenCallsEmptyTitle,
                             message: UntranslatedL10n.screenCallsEmptyMessage,
                             action: findSomeone.map { .init(UntranslatedL10n.screenCallsEmptyAction, perform: $0) })
        case .noMissedCalls:
            SpiralEmptyState(symbol: .phone, title: UntranslatedL10n.screenCallsEmptyMissedTitle)
        case .notKnown:
            // No title: it isn't known that there are none.
            ContentUnavailableView {
                Image(systemSymbol: .phone)
                    .foregroundStyle(.compound.iconSecondary)
            } description: {
                Text(UntranslatedL10n.screenCallsEmptyMessage)
                    .font(.compound.bodyMD)
                    .foregroundStyle(.compound.textSecondary)
            }
        }
    }
}

// MARK: - Previews

struct CallsScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let calls = CallsPreview(.init(all: .mock(rows: CallHistoryFixture.rows)))
    static let ringing = CallsPreview(.init(all: .mock(rows: [CallHistoryFixture.ringingRow] + CallHistoryFixture.rows.prefix(3))))
    static let loading = CallsPreview(.init(all: .mock(coverage: .loading), answers: false))
    static let filling = CallsPreview(.init(all: .mock(rows: Array(CallHistoryFixture.rows[1...3]), hasMore: true, coverage: .filling)))
    static let offline = CallsPreview(.init(all: .mock(rows: CallHistoryFixture.rows, hasMore: true, coverage: .waitingForNetwork)), isConnecting: true)
    static let missed = CallsPreview(.init(missed: .mock(rows: CallHistoryFixture.missedRows)), filter: .missed)
    static let noCalls = CallsPreview(.init())
    static let noMissedCalls = CallsPreview(.init(), filter: .missed)
    static let notKnown = CallsPreview(.init(all: .mock(coverage: .waitingForNetwork)), isConnecting: true)
    static let withoutContacts = CallsPreview(.init(all: .mock(rows: CallHistoryFixture.rows)), hasContacts: false)
    static let editing = {
        let preview = CallsPreview(.init(all: .mock(rows: CallHistoryFixture.rows)))
        preview.calls.context.send(viewAction: .edit)
        return preview
    }()
    
    static var previews: some View {
        screen(calls).previewDisplayName("Calls")
        screen(ringing).previewDisplayName("Ringing")
        ElementNavigationStack { loading.screen }
            .environment(\.spiralPreloaderDelay, .zero)
            .previewDisplayName("Loading")
        screen(filling).environment(\.spiralPreloaderDelay, .zero).previewDisplayName("Loading older")
        screen(offline).previewDisplayName("Offline")
        screen(missed).previewDisplayName("Missed")
        screen(noCalls).previewDisplayName("No calls")
        screen(noMissedCalls).previewDisplayName("No missed calls")
        screen(notKnown).previewDisplayName("Not known")
        ElementNavigationStack { editing.screen }
            .snapshotPreferences(expect: editing.calls.context.observe(\.viewState.selectedCallCount).map { $0 == 3 })
            .onAppear { selectTwoRows(editing.calls) }
            .previewDisplayName("Editing")
        screen(withoutContacts).previewDisplayName("Without Contacts")
    }
    
    private static func screen(_ preview: CallsPreview) -> some View {
        ElementNavigationStack { preview.screen }
            .snapshotPreferences(expect: preview.calls.context.observe(\.viewState.content).map { if case .loading = $0 { false } else { true } })
    }
    
    /// Once its rows are there: a row that isn't can't be selected.
    private static func selectTwoRows(_ viewModel: CallsScreenViewModel) {
        Task {
            for await content in viewModel.context.observe(\.viewState.content) where content != .loading {
                viewModel.context.selectedRowIDs = ["2", "4"]
                return
            }
        }
    }
}

/// The tab as its coordinator puts it together, from Rust's answers and a phone book's.
struct CallsPreview {
    let calls: CallsScreenViewModel
    let contacts: ContactsScreenViewModel?
    
    var screen: CallsScreen {
        CallsScreen(context: calls.context, contacts: contacts?.context)
    }
    
    init(_ history: SpiralCallHistorySDKMock.Configuration = .init(),
         filter: CallHistoryFilter = .all,
         isConnecting: Bool = false,
         hasContacts: Bool = true,
         contacts: ContactsScreenViewModel? = nil,
         part: CallsScreenPart = .calls,
         query: String? = nil) {
        self.contacts = contacts ?? (hasContacts ? ContactsScreen_Previews.everybody() : nil)
        let clientProxy = ClientProxyMock(.init(userID: "@me:spiral.md"))
        clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded(CallHistoryFixture.rooms)))
        if isConnecting { clientProxy.loadingStatePublisher = .init(.loading) }
        let history = SpiralCallHistorySDKMock(history)
        calls = CallsScreenViewModel(callHistory: CallHistoryService { history },
                                     clientProxy: clientProxy,
                                     mediaProvider: MediaProviderMock(.init()),
                                     contacts: self.contacts,
                                     readPerson: { _ in .init() },
                                     today: { .mock })
        calls.context.part = part
        for viewModel in [self.contacts].compactMap(\.self) {
            viewModel.setTabShown(true)
            viewModel.setAppInFront(true)
        }
        calls.setTabShown(true)
        calls.setAppInFront(true)
        calls.context.send(viewAction: .setFilter(filter))
        if let query {
            calls.context.isSearchPresented = true
            calls.context.searchQuery = query
            calls.context.send(viewAction: .searchChanged)
        }
    }
}
