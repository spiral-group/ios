//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Compound
import SpiralComponents
import SpiralTokens
import SwiftUI

/// Everyone who came by the person's link, newest first, in the look of the Contacts list.
struct InvitedPeopleScreen: View {
    let context: InvitedPeopleScreenViewModel.Context
    /// Pinned in snapshots (`EnvironmentValues.relativeTimeAnchor`); the clock otherwise.
    @Environment(\.relativeTimeAnchor) private var fixedNow
    
    private var everyone: InvitedPeople.State {
        context.viewState.everyone
    }
    
    var body: some View {
        List {
            ForEach(everyone.people) { person in
                InvitedPersonRow(person: person, now: fixedNow ?? .now, mediaProvider: context.mediaProvider) {
                    context.send(viewAction: .openProfile(userID: person.id))
                }
                .onAppear { context.send(viewAction: .appeared(userID: person.id)) }
                .onDisappear { context.send(viewAction: .disappeared(userID: person.id)) }
                .callsListRow()
            }
            
            if everyone.hasMore {
                InvitedPeopleNextPage(hasFailed: everyone.hasFailed, isLoading: everyone.isLoading) {
                    context.send(viewAction: .retry)
                }
                .callsListRow()
            }
        }
        .callsList()
        .accessibilityIdentifier(A11yIdentifiers.invitedPeopleScreen.list)
        .background(Color.compound.bgCanvasDefault)
        .navigationTitle(UntranslatedL10n.screenInvitePeopleEveryone)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A row as those of Contacts (`ContactRowView`), with the day the person came under their name.
private struct InvitedPersonRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    
    let person: InvitedPerson
    let now: Date
    let mediaProvider: MediaProviderProtocol?
    let action: () -> Void
    
    private var day: String {
        person.day(now: now)
    }
    
    private var isAvatarShown: Bool {
        dynamicTypeSize < .accessibility3
    }
    
    var body: some View {
        Button(action: action) { content }
            .buttonStyle(CallsListRowButtonStyle())
            .overlay(alignment: .bottom) {
                CallsListDivider(isFaceShown: isAvatarShown)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(person.title), \(day)")
            .accessibilityInputLabels([person.title])
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(L10n.screenBottomSheetManageRoomMemberMemberUserInfo)
            .accessibilityAction { action() }
            .accessibilityIdentifier(A11yIdentifiers.invitedPeopleScreen.person(person.id))
    }
    
    private var content: some View {
        HStack(spacing: 0) {
            CallsListMargin()
            
            if isAvatarShown {
                LoadableAvatarImage(url: person.profile.avatarURL,
                                    name: person.name,
                                    contentID: person.id,
                                    avatarSize: .custom(SpiralAvatarSize.medium),
                                    mediaProvider: mediaProvider)
                    .dynamicTypeSize(dynamicTypeSize < .accessibility1 ? dynamicTypeSize : .accessibility1)
                    .padding(.trailing, CallsListMetrics.faceSpacing)
            }
            
            ZStack(alignment: .topLeading) {
                if dynamicTypeSize.isAccessibilitySize {
                    // As tall as a name of two lines from the start: a long name that comes doesn't move the rows under it, and
                    // the day stays right under a short one.
                    texts { Text(person.title).lineLimit(2, reservesSpace: true) }
                        .hidden()
                    texts { Text(person.title).lineLimit(2) }
                } else {
                    texts { SpiralAgentNameLine(person.title) }
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, CallsListMetrics.rowInset)
        .padding(.trailing, CompoundDesignTokens.space4X)
        .contentShape(.rect)
    }
    
    private func texts(@ViewBuilder name: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: CompoundDesignTokens.space0_5X) {
            name()
                .font(.compound.bodyLGSemibold)
                .foregroundStyle(.compound.textPrimary)
            Text(day)
                .font(.compound.bodyMD)
                .foregroundStyle(.compound.textSecondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
        }
    }
}

/// Under the rows while there are more: the page on its way, or the way to ask for it again. As tall in both.
private struct InvitedPeopleNextPage: View {
    let hasFailed: Bool
    let isLoading: Bool
    let retry: () -> Void
    
    var body: some View {
        ZStack {
            Button(action: retry) {
                Text(L10n.actionRetry)
                    .font(.compound.bodyLGSemibold)
                    .foregroundStyle(.compound.textActionAccent)
                    .frame(maxWidth: .infinity, minHeight: CallsListMetrics.rowHeight)
                    .contentShape(.rect)
            }
            .buttonStyle(CallsListRowButtonStyle())
            .accessibilityIdentifier(A11yIdentifiers.invitedPeopleScreen.retry)
            .opacity(isRetryShown ? 1 : 0)
            
            // Taken out, not made see-through: VoiceOver would still find the system's spinner behind «Retry».
            if !isRetryShown {
                ProgressView()
                    .accessibilityLabel(L10n.commonLoading)
            }
        }
    }
    
    private var isRetryShown: Bool {
        hasFailed && !isLoading
    }
}

// MARK: - Previews

struct InvitedPeopleScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let firstPage = makeViewModel(InvitedPeopleFixture.people(count: 128))
    static let everyone = makeViewModel(InvitedPeopleFixture.people(count: 5))
    static let failedPage = makeViewModel(InvitedPeopleFixture.people(count: 128, pageSize: 5, failsFrom: 1))
    static let loadingPage = makeViewModel(InvitedPeopleFixture.people(count: 128, pageSize: 5, waitsFrom: 1))
    
    static var previews: some View {
        preview(firstPage, "Everyone") { $0.isRead && !$0.isLoading }
        preview(everyone, "End of the list") { !$0.hasMore }
        preview(failedPage, "Next page failed") { $0.hasFailed }
        preview(loadingPage, "Next page loading") { $0.isLoading && $0.isRead }
    }
    
    static func preview(_ viewModel: InvitedPeopleScreenViewModel, _ name: String, isReady: @escaping (InvitedPeople.State) -> Bool) -> some View {
        ElementNavigationStack {
            InvitedPeopleScreen(context: viewModel.context)
                // Not the snapshots' own now, the day of the run: these rows show dates.
                .environment(\.relativeTimeAnchor, InvitedPeopleFixture.now)
        }
        .snapshotPreferences(expect: viewModel.context.observe(\.viewState.everyone).map { state in
            isReady(state) && state.people.prefix(InvitedPeopleFixture.named).allSatisfy { $0.name != nil }
        })
        .previewDisplayName(name)
    }
    
    static func makeViewModel(_ people: InvitedPeople) -> InvitedPeopleScreenViewModel {
        InvitedPeopleScreenViewModel(people: people, mediaProvider: MediaProviderMock(.init()))
    }
}

/// People who came by a link, for the previews of this screen and the invite one.
enum InvitedPeopleFixture {
    /// 16 June 2026, 12:00 UTC.
    nonisolated static let now = Date(timeIntervalSince1970: 1_781_611_200)
    
    private static let names = ["Соломія Гнатюк", "Marta Kowalska", "Bohdan", "Іван Франко", "Oleksandra Shevchenko-Kovalchuk", "Theo",
                                "Дарина", "Yusuf Demir", "Nina", "Роман Ткач"]
    
    /// As many as a screen shows: a snapshot waits for their names before its rows are there to ask for them.
    static let named = 20
    
    /// Already reading its first page, and the one that fails or waits after it. The pages from `failsFrom` on fail, those
    /// from `waitsFrom` on never come.
    static func people(count: Int, pageSize: Int = 50, failsFrom: Int = .max, waitsFrom: Int = .max) -> InvitedPeople {
        let clientProxy = ClientProxyMock(.init(userID: "@oleksandr:spiral.md"))
        clientProxy.profileForClosure = { .success(profile($0)) }
        let service = AgentPlatformServiceMock()
        service.fetchInviteJoinedPageAfterClosure = { await page($0, count: count, pageSize: pageSize, failsFrom: failsFrom, waitsFrom: waitsFrom) }
        let people = InvitedPeople(service: service, clientProxy: clientProxy)
        people.loadMore()
        Task {
            for await state in people.statePublisher.values {
                people.showFaces(state.people.prefix(named).map(\.id))
                if state.isRead, !state.isLoading, !state.hasFailed, min(failsFrom, waitsFrom) == 1 { people.loadMore() }
            }
        }
        return people
    }
    
    nonisolated static func page(_ cursor: String?, count: Int, pageSize: Int, failsFrom: Int, waitsFrom: Int) async -> Result<InviteJoinedPage, AgentPlatformError> {
        let index = cursor.flatMap(Int.init) ?? 0
        if index >= waitsFrom { try? await Task.sleep(for: .seconds(3600)) }
        if index >= failsFrom { return .failure(.serverError(status: 500)) }
        let start = index * pageSize
        let end = min(count, start + pageSize)
        // Today, yesterday, three days ago, six, ten and so on.
        let joined = (start..<end).map { InviteJoinedEntry(userID: "@person\($0):spiral.md", joinedAt: now.addingTimeInterval(-Double($0 * ($0 + 1) / 2) * 86400)) }
        return .success(.init(joined: joined,
                              total: count,
                              nextCursor: end < count ? "\(index + 1)" : nil))
    }
    
    static func profile(_ userID: String) -> UserProfile {
        let index = Int(userID.drop { !$0.isNumber }.prefix { $0.isNumber }) ?? 0
        return UserProfile(userID: userID, displayName: names[index % names.count])
    }
}
