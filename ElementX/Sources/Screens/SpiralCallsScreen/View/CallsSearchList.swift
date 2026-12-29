//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): one search over both halves of the Calls tab, by the rules of
// `~/Projects/docs/DESIGNS/calls-redesign-2026-12-24/SEARCH.md`.
//

import Compound
import MatrixRustSDK // The previews start from Rust's answer.
import MatrixRustSDKMocks
import SwiftUI

/// What the search found, the people first and the calls under them. A group with nothing in it isn't there.
struct CallsSearchList: View {
    private static let topID = "top"
    
    let search: CallsSearch
    let contacts: ContactsScreenViewModel.Context?
    let context: CallsScreenViewModel.Context
    
    var body: some View {
        ScrollViewReader { proxy in
            List {
                // Of no height: where another search begins, whatever is first in the list.
                Color.clear
                    .frame(height: 0)
                    .callsListRow()
                    .id(Self.topID)
                    .accessibilityHidden(true)
                
                if let contacts, !search.contacts.isEmpty {
                    CallsListHeading(UntranslatedL10n.screenContactsTitle)
                        .callsListRow()
                    ForEach(search.contacts) { person in
                        let isOpen = person.userID == contacts.viewState.openProfileUserID
                        ContactRowView(person: person, isOpen: isOpen, mediaProvider: contacts.mediaProvider) { contacts.send(viewAction: $0) }
                            .callsListRow(isOpen: isOpen)
                    }
                }
                
                if !search.rows.isEmpty {
                    CallsListHeading(UntranslatedL10n.screenHomeTabCalls)
                        .callsListRow()
                    CallsListRows(rows: search.rows, context: context)
                }
                
                rest
                    .callsListRow()
            }
            .callsList()
            .scrollDismissesKeyboard(.immediately)
            .onScrollToEnd { context.send(viewAction: .reachedEnd) }
            // Opened on a scrolled list, another search would show the end of what it found.
            .onChange(of: context.searchQuery) { proxy.scrollTo(Self.topID, anchor: .top) }
        }
        .accessibilityIdentifier(A11yIdentifiers.callsScreen.searchResults)
    }
    
    @ViewBuilder
    private var rest: some View {
        if search.hasNoResults {
            noResults
        } else if search.showsWaiting {
            // The words take its place without a jump.
            noResults
                .hidden()
                .overlay { ProgressView().controlSize(.small) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.commonLoading)
        } else {
            switch search.rest {
            case .loadingOlder: CallsProgressLine(title: UntranslatedL10n.screenCallsLoadingOlder)
            // It goes on by itself once there is a network.
            case .waitingForNetwork: CallsProgressLine(title: L10n.commonOffline, isInProgress: false)
            case .reading, .resting, .nothing: EmptyView()
            }
        }
    }
    
    private var noResults: some View {
        Text(L10n.commonNoResults)
            .font(.compound.bodyLG)
            .foregroundStyle(.compound.textSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, CompoundDesignTokens.space4X)
            .padding(.vertical, CompoundDesignTokens.space12X)
    }
}

// MARK: - Previews

struct CallsSearchList_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    /// Found in both groups, and older calls are being read.
    static let both = CallsPreview(.init(all: .mock(rows: CallHistoryFixture.rows, hasMore: true, coverage: .filling)), query: "ole")
    static let contactsOnly = CallsPreview(.init(all: .mock(rows: Array(CallHistoryFixture.rows.prefix(3)))), part: .contacts, query: "sofia")
    static let callsOnly = CallsPreview(.init(all: .mock(rows: CallHistoryFixture.rows)), query: "design")
    static let nobody = CallsPreview(.init(all: .mock(rows: CallHistoryFixture.rows)), query: "zoo")
    /// The calls are all read, and the phone book isn't yet.
    static let waiting = CallsPreview(.init(all: .mock(rows: CallHistoryFixture.rows)),
                                      contacts: ContactsScreen_Previews.makeViewModel(number: .unknown, lookup: .init(access: .notAsked), rooms: nil, waits: .init(firstAnswer: .seconds(3600))),
                                      query: "zoo")
    static let offline = CallsPreview(.init(all: .mock(rows: CallHistoryFixture.rows, hasMore: true, coverage: .waitingForNetwork)), isConnecting: true, query: "maria")
    
    static var previews: some View {
        screen(both) { !$0.contacts.isEmpty && !$0.rows.isEmpty }.previewDisplayName("Contacts and calls")
        screen(contactsOnly) { !$0.contacts.isEmpty && $0.rest == .nothing }.previewDisplayName("Only a contact")
        screen(callsOnly) { $0.areContactsKnown && !$0.rows.isEmpty }.previewDisplayName("Only calls")
        screen(nobody) { $0.hasNoResults }.previewDisplayName("No results")
        screen(waiting) { $0.showsWaiting }.previewDisplayName("Waiting for contacts")
        screen(offline) { !$0.contacts.isEmpty && !$0.rows.isEmpty }.previewDisplayName("Offline")
    }
    
    private static func screen(_ preview: CallsPreview, isDone: @escaping (CallsSearch) -> Bool) -> some View {
        ElementNavigationStack { preview.screen }
            // On iOS 18 the search field's clear button renders inconsistently in snapshots; it is 0.11 % of the picture.
            .snapshotPreferences(expect: preview.calls.context.observe(\.viewState.search).map { $0.map(isDone) ?? false },
                                 precision: 0.998)
    }
}
