//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, operator Q15 2026-12-20, concept A): «People in Spiral» under the chats in Chats' search, in
// the rows of the chats above it. A person you already have a chat with says so and opens it; anyone else starts a
// new one. Design: docs/DESIGNS/chats-people-search-1.0.5.md.
//

import Compound
import SpiralComponents
import SwiftUI

/// The «People in Spiral» section of Chats' search results, or nothing.
struct SearchScreenPeopleSectionView: View {
    let section: SearchScreenPeopleSection
    let context: SearchScreenViewModel.Context

    var body: some View {
        switch section {
        case .hidden:
            EmptyView()
        case .loading:
            Section {
                // One row at a person's final size, so the first answer replaces it in place. The finder already waited
                // out the preloader's delay (`isPlaceholderDue`), for the header too.
                SpiralPreloader(label: L10n.commonLoading) {
                    SearchScreenPersonRow(person: .placeholder, mediaProvider: nil)
                }
                .environment(\.spiralPreloaderDelay, .zero)
                .peopleListRow()
            } header: {
                header
            }
        case .people(let people):
            Section {
                ForEach(people) { person in
                    Button {
                        context.send(viewAction: .selectPerson(person))
                    } label: {
                        SearchScreenPersonRow(person: person, mediaProvider: context.mediaProvider)
                    }
                    .buttonStyle(SearchScreenRoomCellButtonStyle(isSelected: false))
                    .peopleListRow()
                }
            } header: {
                header
            }
        }
    }

    private var header: some View {
        Text(UntranslatedL10n.screenSearchPeopleTitle)
            .compoundListSectionHeader()
            .accessibilityAddTraits(.isHeader)
    }
}

/// A person: avatar, name and handle, and whether a chat with them exists or a tap starts a new one.
struct SearchScreenPersonRow: View {
    let person: SearchScreenPerson
    let mediaProvider: MediaProviderProtocol?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 16) {
            avatar

            ZStack(alignment: .leading) {
                SearchScreenRowHeightPlaceholder()

                VStack(alignment: .leading, spacing: 2) {
                    Text(person.title)
                        .font(.compound.bodyLGSemibold)
                        .foregroundStyle(.compound.textPrimary)
                        .lineLimit(1)

                    Text(subtitle)
                        .font(.compound.bodyMD)
                        .foregroundStyle(.compound.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isAccessibilitySize, person != .placeholder {
                trailing
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var isAccessibilitySize: Bool {
        dynamicTypeSize >= .accessibility1
    }

    /// The handle, then what a tap does: «you have a chat», or at the accessibility sizes «New chat» too, as the
    /// trailing label has no room there.
    private var subtitle: AttributedString {
        var subtitle = person.profile.displayName == nil ? AttributedString() : AttributedString(identifier: person.handle)

        let status: String? = if person.existingRoomID != nil {
            UntranslatedL10n.screenSearchPeopleHasChat
        } else if isAccessibilitySize {
            UntranslatedL10n.screenSearchPeopleNewChat
        } else {
            nil
        }

        if let status {
            subtitle += AttributedString(subtitle.characters.isEmpty ? status : String.listSeparator + status)
        }
        return subtitle
    }

    @ViewBuilder
    private var avatar: some View {
        if dynamicTypeSize < .accessibility3 {
            LoadableAvatarImage(url: person.profile.avatarURL,
                                name: person.profile.displayName,
                                contentID: person.id,
                                avatarSize: .user(on: .search),
                                mediaProvider: mediaProvider)
                .dynamicTypeSize(dynamicTypeSize < .accessibility1 ? dynamicTypeSize : .accessibility1)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if person.existingRoomID != nil {
            // The subtitle says it in words.
            CompoundIcon(\.chat)
                .foregroundStyle(.compound.iconAccentPrimary)
                .accessibilityHidden(true)
        } else {
            Text(UntranslatedL10n.screenSearchPeopleNewChat)
                .font(.compound.bodySMSemibold)
                .foregroundStyle(.compound.textActionAccent)
        }
    }
}

private extension View {
    func peopleListRow() -> some View {
        listRowInsets(.init())
            .listRowSeparator(.hidden)
            .rowDivider()
    }
}

extension SearchScreenPerson {
    /// The loading row's stand-in, redacted to grey shapes.
    static let placeholder = SearchScreenPerson(profile: .init(userID: "@placeholder:spiral.md", displayName: "Placeholder name"),
                                                existingRoomID: nil)
}

// MARK: - Previews

struct SearchScreenPeopleSection_Previews: PreviewProvider, TestablePreview {
    static let mixedViewModel = makeViewModel(query: "olena",
                                              rooms: [.mock(id: "!kovalenko:spiral.md", name: "Olena Koval", isDirect: true),
                                                      .mock(id: "!trip:spiral.md", name: "Olena, Ihor and 3 others")],
                                              people: [.init(userID: "@olena.k:spiral.md", displayName: "Olena Koval"),
                                                       .init(userID: "@olena.m:spiral.md", displayName: "Olena Melnyk"),
                                                       .init(userID: "@shevchuk:spiral.md", displayName: "Olena Shevchuk")],
                                              directRooms: ["@olena.k:spiral.md": "!kovalenko:spiral.md"])
    static let peopleOnlyViewModel = makeViewModel(query: "@olena",
                                                   people: [.init(userID: "@olena.k:spiral.md", displayName: "Olena Koval"),
                                                            .init(userID: "@olena.m:spiral.md", displayName: "Olena Melnyk")],
                                                   directRooms: ["@olena.k:spiral.md": "!elsewhere:spiral.md"])
    static let loadingViewModel = makeViewModel(query: "olen",
                                                rooms: [.mock(id: "!trip:spiral.md", name: "Olena, Ihor and 3 others")],
                                                people: nil)

    static var previews: some View {
        ElementNavigationStack {
            SearchScreen(context: mixedViewModel.context)
        }
        .snapshotPreferences(expect: mixedViewModel.context.observe(\.viewState.peopleSection).map { $0 != .loading && $0 != .hidden })
        .previewDisplayName("Chats and people")

        ElementNavigationStack {
            SearchScreen(context: peopleOnlyViewModel.context)
        }
        .snapshotPreferences(expect: peopleOnlyViewModel.context.observe(\.viewState.peopleSection).map { $0 != .loading && $0 != .hidden })
        .previewDisplayName("People only")

        ElementNavigationStack {
            SearchScreen(context: loadingViewModel.context)
        }
        .environment(\.spiralPreloaderDelay, .zero)
        .snapshotPreferences(expect: loadingViewModel.context.observe(\.viewState.peopleSection).map { $0 == .loading })
        .previewDisplayName("Loading people")
    }

    /// A search for `query`; `people` is the directory's answer, never given when `nil`.
    private static func makeViewModel(query: String,
                                      rooms: [RoomSummary] = [],
                                      people: [UserProfile]?,
                                      directRooms: [String: String] = [:]) -> SearchScreenViewModel {
        let clientProxy = ClientProxyMock(.init(userID: "@me:spiral.md"))
        clientProxy.directRoomOrPendingInviteForUserIDClosure = { .success(directRooms[$0]) }
        clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: .loaded(directRooms.map { userID, roomID in
            .mock(id: roomID, name: userID, isDirect: true, heroes: [.init(userID: userID)])
        })))

        let userDiscoveryService = UserDiscoveryServiceMock()
        userDiscoveryService.searchProfilesWithClosure = { _ in
            guard let people else {
                try? await Task.sleep(for: .seconds(3600))
                return .success([])
            }
            return .success(people)
        }

        return SearchScreenViewModel(roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(rooms))),
                                     userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                     userIndicatorController: UserIndicatorControllerMock(),
                                     initialSearchQuery: query,
                                     userDiscoveryService: userDiscoveryService,
                                     peopleSearchDebounce: .zero,
                                     peoplePlaceholderDelay: .zero)
    }
}
