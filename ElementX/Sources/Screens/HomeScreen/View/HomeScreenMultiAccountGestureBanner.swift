//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import Compound
import SpiralTokens // AGENT-PLATFORM (1.0.5, Q9 group 5)
import SwiftUI

// AGENT-PLATFORM (1.0.5, Q9 group 5): upstream's banner, which the Element X 26.12.3 sync left out. Spiral has no avatar
// to swipe, so it teaches the long press on the Settings tab, in the recovery banner's block (decision 313): a small
// accent glyph before the title, the sentence, and only ✕, as upstream's has no button.
struct HomeScreenMultiAccountGestureBanner: View {
    let dismissAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: CompoundDesignTokens.space1X) {
            HStack(alignment: .center, spacing: CompoundDesignTokens.space3X) {
                CompoundIcon(\.userProfileSolid, size: .medium, relativeTo: .compound.bodyLGSemibold)
                    .foregroundStyle(.compound.iconAccentPrimary)
                    .accessibilityHidden(true)

                Text(L10n.bannerSwipeAvatarTitle)
                    .font(.compound.bodyLGSemibold)
                    .foregroundStyle(.compound.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: dismissAction) {
                    CompoundIcon(\.close, size: .medium, relativeTo: .compound.bodyLGSemibold)
                        .foregroundStyle(.compound.iconSecondary)
                }
                .accessibilityLabel(L10n.actionClose)
            }

            Text(L10n.bannerSwipeAvatarContent)
                .font(.compound.bodyMD)
                .foregroundStyle(.compound.textSecondary)
        }
        .padding(CompoundDesignTokens.space4X)
        .background(.compound.bgSubtleSecondary, in: RoundedRectangle(cornerRadius: SpiralRadius.block, style: .continuous))
        .padding(.horizontal, CompoundDesignTokens.space4X)
    }
}

struct HomeScreenMultiAccountGestureBanner_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let chatsViewModel = makeViewModel()

    static var previews: some View {
        HomeScreenMultiAccountGestureBanner { }
            .previewDisplayName("Banner")

        // The banner where a person with two accounts sees it.
        ElementNavigationStack {
            HomeScreen(context: chatsViewModel.context)
        }
        .environment(\.offersTabLongPress, true) // As the tabs say on iPhone.
        .snapshotPreferences(expect: chatsViewModel.context.$viewState.map { state in
            state.roomListMode == .rooms && state.shouldShowMultiAccountGestureBanner
        })
        .previewDisplayName("In Chats")
    }

    /// Two accounts with recovery set up, so this banner is the one Chats shows.
    static func makeViewModel() -> HomeScreenViewModel {
        let clientProxy = ClientProxyMock(.init(userID: "@alice:example.com",
                                                roomSummaryProvider: RoomSummaryProviderMock(.init(state: .loaded(.mockRooms)))))
        let userSettings = UserSettings.mock(userID: "@alice:example.com")
        userSettings.app.hasSeenNewSoundBanner = true
        userSettings.app.hasSeenMultiAccountGestureBanner = false

        let userSession = UserSessionMock(.init(clientProxy: clientProxy, userSettings: userSettings))
        let securityState = SessionSecurityState(verificationState: .verified, recoveryState: .enabled)
        userSession.sessionSecurityStatePublisher = CurrentValueSubject<SessionSecurityState, Never>(securityState).asCurrentValuePublisher()
        let otherAccount = UserSessionDetails(userProfile: .init(userID: "@alice.studio:example.com", displayName: "Alice — Studio"),
                                              unreadCount: 0,
                                              mediaProvider: MediaProviderMock(.init()))

        return HomeScreenViewModel(userSession: userSession,
                                   availableSessionsPublisher: .init([.init(userSession: userSession), otherAccount]),
                                   selectedRoomPublisher: CurrentValueSubject<String?, Never>(nil).asCurrentValuePublisher(),
                                   analyticsService: AnalyticsServiceMock(.init()),
                                   bugReportService: BugReportServiceMock(.init()),
                                   userIndicatorController: UserIndicatorControllerMock())
    }
}
