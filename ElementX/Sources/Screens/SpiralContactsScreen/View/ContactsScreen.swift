//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): Contacts, the Calls tab's second half (`~/Projects/docs/DESIGNS/calls-tab-1.0.5-contacts.png`).
//

import Compound
import SpiralComponents
import SwiftUI

/// The phone book's people who are on Spiral, the people the person chats with, and their assistants. `CallsScreen` shows it
/// under its bar, whose search looks among these people too, and its questions (`contactsQuestions`) over either half.
struct ContactsScreen: View {
    let context: ContactsScreenViewModel.Context
    /// Said on the first heading's line, as the calls say it.
    let isConnecting: Bool
    
    private var viewState: ContactsScreenViewState {
        context.viewState
    }
    
    var body: some View {
        content
            .onAppear { context.send(viewAction: .appeared) }
            .onDisappear { context.send(viewAction: .disappeared) }
    }
    
    @ViewBuilder
    private var content: some View {
        if let sections = viewState.sections {
            list(sections)
        } else {
            // The rows' own size and place, so that nothing jumps when they come, and as many as fit under the heading.
            GeometryReader { geometry in
                SpiralPreloader(label: L10n.commonLoading) {
                    VStack(alignment: .leading, spacing: 0) {
                        CallsListHeading(String(repeating: "0", count: 16))
                        ContactPlaceholderRows(count: max(1, Int(geometry.size.height / CallsListMetrics.rowHeight) - 1))
                    }
                }
                .frame(height: geometry.size.height, alignment: .top)
                .clipped()
            }
            .accessibilityIdentifier(A11yIdentifiers.contactsScreen.loading)
        }
    }
    
    // MARK: - The list
    
    private func list(_ sections: ContactsSections) -> some View {
        List {
            if let card = sections.card {
                ContactsCardView(card: card) { context.send(viewAction: .useCard(card)) }
                    .callsListRow()
            }
            if sections.isLimitReached {
                HStack(spacing: 0) {
                    CallsListMargin()
                    Text(UntranslatedL10n.screenContactsLimitReached)
                        .font(.compound.bodySM)
                        .foregroundStyle(.compound.textSecondary)
                }
                .padding(.trailing, CompoundDesignTokens.space4X)
                .padding(.top, CompoundDesignTokens.space4X)
                .callsListRow()
            }
            found(sections)
            if let empty = sections.empty {
                ContactsEmptyView(reason: empty) { context.send(viewAction: .invite) }
                    .callsListRow()
            }
            people(sections.chats, under: .chats, of: sections)
            people(sections.assistants, under: .assistants, of: sections)
            if isConnecting, sections.firstHeading == nil {
                // Nobody to head yet: under all there is, so that it moves nothing.
                CallsProgressLine(title: UntranslatedL10n.screenRoomHeaderConnecting)
                    .callsListRow()
            }
        }
        .callsList()
        .refreshable { await refresh() }
        .accessibilityIdentifier(A11yIdentifiers.contactsScreen.list)
    }
    
    private func heading(_ heading: ContactsSections.Heading, of sections: ContactsSections) -> some View {
        CallsListHeading(heading.title, isConnecting: isConnecting && sections.firstHeading == heading)
            .callsListRow()
    }
    
    @ViewBuilder
    private func found(_ sections: ContactsSections) -> some View {
        if sections.showsFound {
            heading(.found, of: sections)
        }
        switch sections.found {
        case .hidden:
            EmptyView()
        case .people(let people):
            rows(people)
        case .looking:
            SpiralPreloader(label: L10n.commonLoading) { ContactPlaceholderRows(count: 2) }
                .callsListRow()
        case .nobody:
            ContactsNote(icon: .invite,
                         title: UntranslatedL10n.screenContactsNobodyFoundTitle,
                         texts: [UntranslatedL10n.screenContactsNobodyFoundMessage],
                         button: UntranslatedL10n.screenInvitePeopleTitle) { context.send(viewAction: .invite) }
                .callsListRow()
        case .failed:
            ContactsNote(icon: .failure,
                         title: UntranslatedL10n.screenContactsCheckFailedTitle,
                         texts: [UntranslatedL10n.screenContactsCheckFailedMessage],
                         button: L10n.actionRetry,
                         isWaiting: viewState.isRefreshing) { context.send(viewAction: .refresh) }
                .callsListRow()
        }
        if sections.isAccessLimited {
            ContactsNote(icon: .phoneBook,
                         title: UntranslatedL10n.screenContactsLimitedTitleIos,
                         texts: [UntranslatedL10n.screenContactsLimitedMessageIos],
                         button: UntranslatedL10n.screenContactsLimitedActionIos) { context.send(viewAction: .chooseContacts) }
                .callsListRow()
        }
    }
    
    @ViewBuilder
    private func people(_ people: [ContactPerson], under heading: ContactsSections.Heading, of sections: ContactsSections) -> some View {
        if !people.isEmpty {
            self.heading(heading, of: sections)
            rows(people)
        }
    }
    
    private func rows(_ people: [ContactPerson]) -> some View {
        ForEach(people) { person in
            let isOpen = person.userID == viewState.openProfileUserID
            ContactRowView(person: person, isOpen: isOpen, mediaProvider: context.mediaProvider) { context.send(viewAction: $0) }
                .callsListRow(isOpen: isOpen)
        }
    }
    
    /// The spinner stays for as long as the contacts are checked.
    private func refresh() async {
        context.send(viewAction: .refresh)
        for await isRefreshing in context.observe(\.viewState.isRefreshing) where !isRefreshing {
            return
        }
    }
}

private extension ContactsSections.Heading {
    var title: String {
        switch self {
        case .found: UntranslatedL10n.screenContactsSectionOnSpiral
        case .chats: UntranslatedL10n.screenContactsSectionChats
        case .assistants: UntranslatedL10n.screenContactsSectionAssistants
        }
    }
}

// MARK: - The questions

extension View {
    /// What a person of Contacts may lead to, a chat being found or made, a question before a new one and what went wrong:
    /// over the half or the search they were chosen in.
    @ViewBuilder
    func contactsQuestions(_ context: ContactsScreenViewModel.Context?) -> some View {
        if let context {
            modifier(ContactsQuestions(context: context))
        } else {
            self
        }
    }
}

struct ContactsQuestions: ViewModifier {
    @Bindable var context: ContactsScreenViewModel.Context
    
    func body(content: Content) -> some View {
        content
            .overlay {
                if context.viewState.isStartingChat {
                    StartingChatView { context.send(viewAction: .cancelCall) }
                }
            }
            .onChange(of: context.viewState.isStartingChat) { _, isStartingChat in
                if isStartingChat { AccessibilityNotification.Announcement(L10n.commonStartingChat).post() }
            }
            .alert(item: $context.alertInfo)
            .sheet(item: $context.personToInvite) { user in
                SendInviteConfirmationView(userToInvite: user,
                                           mediaProvider: context.mediaProvider,
                                           note: UntranslatedL10n.screenContactsCallAfterInvite) {
                    context.send(viewAction: .createChat)
                }
            }
    }
}

// MARK: - Previews

struct ContactsScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let everybodyViewModel = everybody()
    static let offline = CallsPreview(isConnecting: true, part: .contacts)
    static let restTomorrowViewModel = makeViewModel(lookup: lookup(matches: [ContactsFixture.match("sofia")], end: .askedAboutPart(restAt: .distantFuture)))
    static let limitedViewModel = makeViewModel(lookup: lookup(.limited, matches: [ContactsFixture.match("sofia")], end: .askedAboutAll))
    static let addNumberViewModel = makeViewModel(number: .missing(isReconfirmNeeded: false), lookup: .init(access: .notAsked))
    /// 1.0.5: as wide as the sidebar of an iPhone on its side, with Sofia's profile open beside it.
    static let sidebarViewModel = {
        let viewModel = makeViewModel(number: .missing(isReconfirmNeeded: false), lookup: .init(access: .notAsked))
        viewModel.setOpenProfile(userID: "@sofia:spiral.md")
        return viewModel
    }()

    static let findPeopleViewModel = makeViewModel(lookup: .init(access: .notAsked))
    static let noAccessViewModel = makeViewModel(lookup: lookup(.denied))
    static let lookingViewModel = makeViewModel(lookup: lookup(isRunning: true))
    static let nobodyViewModel = makeViewModel(lookup: lookup(end: .askedAboutAll))
    static let failedViewModel = makeViewModel(lookup: lookup(end: .failed))
    static let emptyViewModel = makeViewModel(lookup: lookup(end: .askedAboutAll), rooms: [])
    static let loadingViewModel = makeViewModel(number: .unknown, lookup: .init(access: .notAsked), rooms: nil, waits: .init(firstAnswer: .seconds(3600)))
    
    static var previews: some View {
        screen(everybodyViewModel).previewDisplayName("Everybody")
        screen(restTomorrowViewModel).previewDisplayName("The rest tomorrow")
        screen(limitedViewModel).previewDisplayName("Limited access")
        screen(addNumberViewModel).previewDisplayName("No number")
        screen(sidebarViewModel).frame(width: 320).previewDisplayName("In the sidebar")
        screen(findPeopleViewModel).previewDisplayName("Not asked")
        screen(noAccessViewModel).previewDisplayName("No access")
        screen(lookingViewModel).environment(\.spiralPreloaderDelay, .zero).previewDisplayName("Looking")
        screen(nobodyViewModel).previewDisplayName("Nobody found")
        screen(failedViewModel).previewDisplayName("Failed")
        screen(emptyViewModel).previewDisplayName("Nobody at all")
        screen(loadingViewModel, isLoading: true).environment(\.spiralPreloaderDelay, .zero).previewDisplayName("Loading")
        ElementNavigationStack { offline.screen }
            .snapshotPreferences(expect: offline.contacts?.context.observe(\.viewState.sections).map { $0?.assistants.isEmpty == false })
            .previewDisplayName("Offline")
        ZStack { StartingChatView { } }.previewDisplayName("Starting chat")
        ContactsPrivacySheet().previewDisplayName("What is sent")
    }
    
    /// Everybody the phone book and the chats have, for the search's previews too.
    static func everybody() -> ContactsScreenViewModel {
        makeViewModel(lookup: lookup(matches: ContactsFixture.matches, end: .askedAboutAll))
    }
    
    static func screen(_ viewModel: ContactsScreenViewModel, isLoading: Bool = false) -> some View {
        ElementNavigationStack {
            CallsPreview(contacts: viewModel, part: .contacts).screen
        }
        .snapshotPreferences(expect: viewModel.context.observe(\.viewState.content).map { content in
            // The agents are the last to be read.
            if case .people(let sections) = content { !sections.assistants.isEmpty } else { isLoading }
        })
    }
    
    static func lookup(_ access: PhoneBookAccess = .full, matches: [ContactMatch] = [], end: ContactsRoundEnd? = nil, isRunning: Bool = false) -> ContactsLookupState {
        .init(access: access, isPrivacyNoteAccepted: true, matches: matches, isRunning: isRunning, lastRoundEnd: end, hasLooked: !isRunning)
    }
    
    static func makeViewModel(number: OwnPhoneNumberState = ContactsFixture.number,
                              lookup: ContactsLookupState,
                              rooms: [RoomSummary]? = ContactsFixture.rooms,
                              waits: ContactsScreenViewModel.Waits = .init()) -> ContactsScreenViewModel {
        let viewModel = ContactsScreenViewModel(contacts: .mock(number: number, lookup: lookup, names: ContactsFixture.names),
                                                userSession: ContactsFixture.userSession(rooms: rooms),
                                                userIndicatorController: UserIndicatorControllerMock(),
                                                analytics: AnalyticsServiceMock(.init()),
                                                waits: waits)
        viewModel.setTabShown(true)
        viewModel.setAppInFront(true)
        return viewModel
    }
}
