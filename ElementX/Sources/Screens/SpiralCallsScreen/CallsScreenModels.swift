//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import SwiftUI

enum CallsScreenViewModelAction: Equatable {
    /// Calls the row's chat back, as Call in the chat does. `name` is who the call is to.
    case callBack(roomID: String, isVoiceCall: Bool, name: String)
    /// A call that still goes: opens it when the person is in it, else its chat, where its Join is.
    case openRunningCall(roomID: String, callID: String, isVoiceCall: Bool)
    /// Opens the chat at the call.
    case openChat(roomID: String, callID: String)
}

/// The tab's two halves. The switch between them shows once the screen is given Contacts.
enum CallsScreenPart: Hashable {
    case calls
    case contacts
}

struct CallsScreenViewState: BindableState {
    var content = CallsScreenContent.loading
    /// The one chosen; its rows may still be on their way.
    var filter = CallHistoryFilter.all
    var isConnecting = false
    /// Older calls are on their way, under the rows.
    var isLoadingOlder = false
    /// What answers the letters typed, over both halves; nil until there is one. The half stays as it was underneath.
    var search: CallsSearch?
    var bindings = CallsScreenViewStateBindings()
    
    /// The bar shows it while calls are chosen, and where there is no switch; the way back to the tab is named by it too.
    var title: String {
        isEditing && selectedCallCount > 0 ? L10n.commonSelectedCount(selectedCallCount) : UntranslatedL10n.screenHomeTabCalls
    }
    
    /// The chosen filter's.
    var rows: [CallsScreenRow] {
        if case .rows(let rows) = content { rows } else { [] }
    }
    
    /// The calls under the person's finger.
    var shownRows: [CallsScreenRow] {
        search.map(\.rows) ?? rows
    }
    
    var isEditing: Bool {
        bindings.editMode.isEditing
    }
    
    /// Nothing to filter in a list without calls; the filter that left nothing stays, or there is no way back.
    var showsFilter: Bool {
        !rows.isEmpty || filter != .all
    }
    
    /// What the bar does is for the half: while the search is open it isn't there, though on an iPad the bar still shows it.
    var isBarActive: Bool {
        !bindings.isSearchPresented
    }
    
    var canEdit: Bool {
        rows.contains(where: \.canDelete)
    }
    
    /// Calls, not rows, as the question before a deletion counts them.
    var selectedCallCount: Int {
        rows.filter { bindings.selectedRowIDs.contains($0.id) }.reduce(0) { $0 + $1.callIDs.count }
    }
}

/// One search over both halves, the same from either: the people first, then the calls of all chats.
struct CallsSearch: Equatable {
    /// What is said under the calls found.
    enum Rest: Equatable {
        /// This device's own calls are still being read.
        case reading
        /// Older calls are being asked of the server.
        case loadingOlder
        case waitingForNetwork
        /// More are found once the person scrolls to the end.
        case resting
        case nothing
    }
    
    /// Who answers, by the phone's own knowledge.
    var contacts = [ContactPerson]()
    /// The contacts are read, so that none is none.
    var areContactsKnown = false
    /// The calls that answer; those of the letters before until the new ones come, so that nothing flickers.
    var rows = [CallsScreenRow]()
    var rest = Rest.reading
    
    /// Only what is wholly read says it. A ring whose key never came may stay unread for good, and takes nothing back: unlike
    /// «No calls yet», this isn't said of the calls but of the letters.
    var hasNoResults: Bool {
        contacts.isEmpty && areContactsKnown && rows.isEmpty && rest == .nothing
    }
    
    /// No call answers, and whether a contact does isn't known yet: there is nothing to show.
    var isWaitingForContacts: Bool {
        contacts.isEmpty && !areContactsKnown && rows.isEmpty && rest == .nothing
    }
    
    /// That has lasted long enough to be said, in the place of «No results».
    var showsWaiting = false
}

struct CallsScreenViewStateBindings {
    var part = CallsScreenPart.calls
    /// The field is open, with or without a letter in it.
    var isSearchPresented = false
    /// The person types in it, until they leave the tab. Kept here, as the screen is made anew when its window becomes too narrow for the sidebar.
    var isSearchFocused = false
    /// Never saved or logged: it may be a name.
    var searchQuery = ""
    var editMode = EditMode.inactive
    var selectedRowIDs = Set<String>()
    var alertInfo: AlertInfo<CallsScreenAlertType>?
}

enum CallsScreenAlertType: Hashable {
    case delete
    case deletionFailed
}

enum CallsScreenContent: Equatable {
    case loading
    case empty(CallsScreenNoRows)
    case rows([CallsScreenRow])
}

nonisolated enum CallsScreenNoRows: Equatable {
    /// Everything was read, and there are no calls.
    case noCalls
    /// Everything was read, and none was missed; there may be others.
    case noMissedCalls
    /// There may be some this phone doesn't know of, or can't read: only what will be here is said.
    case notKnown
}

/// One of Rust's rows with the name and the picture the app has for its chat.
struct CallsScreenRow: Identifiable, Equatable {
    let id: String
    /// The calls of the row as it is drawn, the newest first.
    let callIDs: [String]
    let roomID: String
    /// Nil for a group without a name.
    let name: String?
    let avatar: RoomAvatar
    let line: RoomListCallLine
    /// When it rang, short: the time today, the weekday this week, else the date.
    let time: String
    /// The same for VoiceOver, with the day written out.
    let spokenTime: String
    let isMissed: Bool
    let isOutgoing: Bool
    let isVoiceCall: Bool
    let tap: CallHistoryRow.Tap
    let canDelete: Bool
    /// What came of it, voice or video and how long, for VoiceOver.
    let spokenDetails: [String]
    
    var displayName: String {
        name ?? L10n.commonNoRoomName
    }
    
    /// «Olena (2)».
    var title: String {
        callIDs.count > 1 ? "\(displayName) \(countText)" : displayName
    }
    
    var countText: String {
        "(\(callIDs.count))"
    }
    
    /// The row in one sentence.
    var accessibilityLabel: String {
        ([title] + spokenDetails + [spokenTime]).joined(separator: ", ")
    }
}

enum CallsScreenViewAction {
    case setFilter(CallHistoryFilter)
    /// The person scrolled to the end of the list.
    case reachedEnd
    /// A finger on a row.
    case tap(rowID: String)
    /// The same, chosen by its name with VoiceOver: no finger to miss.
    case activate(rowID: String)
    case openChat(rowID: String)
    case delete(rowID: String)
    case deleteSelected
    case edit
    case endEditing
    case partChanged
    /// A letter was typed, or the field was opened or closed.
    case searchChanged
}

// Who called whom, and whom one looks for, is private.
nonisolated extension CallsSearch: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        "CallsSearch(\(contacts.count) contacts, \(rows.count) calls)"
    }
    
    var debugDescription: String {
        description
    }
}

nonisolated extension CallsScreenRow: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        "CallsScreenRow(\(callIDs.count))"
    }
    
    var debugDescription: String {
        description
    }
}
