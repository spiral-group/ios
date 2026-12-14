//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: feed (Brief 0082, decisions 266, 287). The feed's section of
// the notification settings screen: likes, comments and replies, each "From
// everyone" or "Off".
//

import Compound
import SwiftUI

struct FeedNotificationSettingsSection: View {
    let context: FeedNotificationSettingsViewModel.Context

    private static let audienceItems = [(title: UntranslatedL10n.screenFeedNotificationSettingsEveryone, tag: FeedPushAudience.everyone),
                                        (title: UntranslatedL10n.screenFeedNotificationSettingsOff, tag: FeedPushAudience.off)]

    var body: some View {
        switch context.viewState.settingsState {
        case .unavailable:
            EmptyView()
        case .loading:
            section {
                ForEach(FeedPushKind.allCases, id: \.self) { kind in
                    waitingRow(kind)
                }
            }
        case .failed:
            section {
                ListRow(label: .plain(title: UntranslatedL10n.screenFeedNotificationSettingsLoadFailed),
                        kind: .label)
                ListRow(label: .plain(title: L10n.actionRetry),
                        kind: .button { context.send(viewAction: .retry) })
            }
        case .loaded(let settings):
            section {
                ForEach(FeedPushKind.allCases, id: \.self) { kind in
                    row(kind, audience: settings[kind])
                }
            }
        }
    }

    /// `ListRow`'s picker row with the default answer as a placeholder: the same layout, so nothing moves when the answer lands.
    private func waitingRow(_ kind: FeedPushKind) -> some View {
        ListRow(kind: .custom {
            HStack(spacing: 0) {
                ListRowLabel.plain(title: kind.title)
                Spacer()
                // The value's real width wraps the label as the answer will; a redacted bar is narrower, so it's drawn over.
                placeholderPicker(UntranslatedL10n.screenFeedNotificationSettingsEveryone)
                    .hidden()
                    .overlay(alignment: .trailing) {
                        // A shorter value where the default's doesn't fit: a truncated one draws an ellipsis between the bars.
                        ViewThatFits(in: .horizontal) {
                            placeholderPicker(UntranslatedL10n.screenFeedNotificationSettingsEveryone)
                            placeholderPicker(UntranslatedL10n.screenFeedNotificationSettingsOff)
                        }
                        .redacted(reason: .placeholder)
                    }
                    .padding(.vertical, -10)
                    .padding(.trailing, ListRowPadding.horizontal)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(kind.title)
            .accessibilityValue(L10n.commonLoading)
        })
    }

    private func placeholderPicker(_ value: String) -> some View {
        Picker("", selection: .constant(FeedPushAudience.everyone)) {
            Text(value)
                .tag(FeedPushAudience.everyone)
        }
        .labelsHidden()
        .disabled(true)
    }

    @ViewBuilder
    private func row(_ kind: FeedPushKind, audience: FeedPushAudience) -> some View {
        switch audience {
        case .everyone, .off:
            ListRow(label: .plain(title: kind.title),
                    kind: .picker(selection: Binding(get: { audience },
                                                     set: { context.send(viewAction: .set(kind, $0)) }),
                                  items: Self.audienceItems))
                .disabled(context.viewState.isSaving)
                .accessibilityIdentifier(kind.accessibilityIdentifier)
        case .other:
            // A choice newer than this build: shown, not offered (decision 96).
            ListRow(label: .plain(title: kind.title),
                    details: .title(UntranslatedL10n.screenFeedNotificationSettingsUpdateRequired),
                    kind: .label)
                .accessibilityIdentifier(kind.accessibilityIdentifier)
        }
    }

    private func section(@ViewBuilder rows: () -> some View) -> some View {
        Section {
            rows()
        } header: {
            Text(UntranslatedL10n.screenFeedNotificationSettingsTitle)
                .compoundListSectionHeader()
        } footer: {
            Text(UntranslatedL10n.screenFeedNotificationSettingsFooter)
                .compoundListSectionFooter()
        }
    }
}

private extension FeedPushKind {
    var title: String {
        switch self {
        case .likes: UntranslatedL10n.screenFeedNotificationSettingsLikes
        case .comments: UntranslatedL10n.screenFeedNotificationSettingsComments
        case .replies: UntranslatedL10n.screenFeedNotificationSettingsReplies
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .likes: A11yIdentifiers.feedNotificationSettings.likes
        case .comments: A11yIdentifiers.feedNotificationSettings.comments
        case .replies: A11yIdentifiers.feedNotificationSettings.replies
        }
    }
}

// MARK: - Previews

struct FeedNotificationSettingsSection_Previews: PreviewProvider, TestablePreview {
    static let everyoneViewModel = makeViewModel(.success(FeedNotificationSettings(likes: .everyone, comments: .everyone, replies: .everyone)))
    static let mixedViewModel = makeViewModel(.success(FeedNotificationSettings(likes: .off, comments: .everyone, replies: .off)))
    static let newerValueViewModel = makeViewModel(.success(FeedNotificationSettings(likes: .other("following"), comments: .everyone, replies: .off)))
    static let savingViewModel = makeViewModel(.success(FeedNotificationSettings(likes: .everyone, comments: .everyone, replies: .everyone)), isSaving: true)
    static let failedViewModel = makeViewModel(.failure(.transport))
    static let loadingViewModel = makeViewModel(nil)

    static var previews: some View {
        preview(loadingViewModel, name: "Loading")
        preview(everyoneViewModel, name: "Everyone")
        preview(mixedViewModel, name: "Mixed")
        preview(newerValueViewModel, name: "Newer value")
        preview(savingViewModel, name: "Saving")
        preview(failedViewModel, name: "Failed")
        preview(everyoneViewModel, name: "Everyone AX5")
            .dynamicTypeSize(.accessibility5)
        preview(loadingViewModel, name: "Loading AX5")
            .dynamicTypeSize(.accessibility5)
    }

    private static func preview(_ viewModel: FeedNotificationSettingsViewModel, name: String) -> some View {
        let isLoadingPreview = viewModel === loadingViewModel
        return Form {
            FeedNotificationSettingsSection(context: viewModel.context)
        }
        .compoundList()
        .snapshotPreferences(expect: viewModel.context.observe(\.viewState.settingsState).map { if case .loading = $0 { isLoadingPreview } else { true } })
        .previewDisplayName(name)
    }

    /// - Parameter result: `nil` keeps the read waiting.
    static func makeViewModel(_ result: Result<FeedNotificationSettings, FeedError>?, isSaving: Bool = false) -> FeedNotificationSettingsViewModel {
        let service = FeedServiceMock()
        if let result {
            service.notificationSettingsReturnValue = result
        } else {
            service.notificationSettingsClosure = {
                try? await Task.sleep(for: .seconds(600))
                return .failure(.transport)
            }
        }
        let userSettings = UserSettings.mock()
        userSettings.account.feedIsOn = true
        let viewModel = FeedNotificationSettingsViewModel(feedService: service,
                                                          accountSettings: userSettings.account,
                                                          userIndicatorController: UserIndicatorControllerMock())
        viewModel.state.isSaving = isSaving
        return viewModel
    }
}
