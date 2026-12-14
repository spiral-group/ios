//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: feed (Brief 0082, decisions 266, 287). The feed's push
// settings per kind: a row moves only on the server's answer, a failed read
// is never "off", one change is on its way at a time, all three kinds go with
// it, and a value newer than this build is shown, never offered or replaced.
// The section is there or not from the first frame, on the last answer (1.0.4).
//

import Foundation
@testable import Spiral
import Testing

@MainActor
struct FeedNotificationSettingsViewModelTests {
    private let service = FeedServiceMock()
    private let userSettings = UserSettings.mock()
    private static let everyone = FeedNotificationSettings(likes: .everyone, comments: .everyone, replies: .everyone)

    // MARK: - The section's presence (stable UI)

    /// The feed was off last time: no section and no loading rows on the first frame, nor once the read answers.
    @Test
    func anOffFeedHasNoSectionFromTheFirstFrame() async {
        userSettings.account.feedIsOn = false
        let viewModel = makeViewModel(.failure(.unavailable))

        #expect(viewModel.context.viewState.settingsState == .unavailable)

        await viewModel.firstRead?.value
        #expect(viewModel.context.viewState.settingsState == .unavailable)
        #expect(userSettings.account.feedIsOn == false)
    }

    /// The feed was on last time: the section is there on the first frame, its rows waiting.
    @Test
    func anOnFeedHasTheSectionFromTheFirstFrame() async {
        userSettings.account.feedIsOn = true
        let viewModel = makeViewModel(.success(Self.everyone))

        #expect(viewModel.context.viewState.settingsState == .loading)

        await viewModel.firstRead?.value
        #expect(viewModel.context.viewState.settingsState == .loaded(Self.everyone))
    }

    /// No answer kept yet: a first page the feed once gave says it is on; nothing says it is off, as prod's feed is.
    @Test(arguments: [true, false])
    func withoutAKeptAnswerTheFeedsCacheDecides(hasCachedPage: Bool) {
        service.cachedFirstPageReturnValue = hasCachedPage ? FeedPage(items: [], nextCursor: nil, pinned: nil) : nil
        let viewModel = makeViewModel(.success(Self.everyone), readsAtOnce: false)

        #expect(viewModel.context.viewState.settingsState == (hasCachedPage ? .loading : .unavailable))
    }

    /// The feed turned on since: the section appears, and the answer is kept for next time.
    @Test
    func aFeedTurnedOnShowsTheSection() async {
        userSettings.account.feedIsOn = false
        let viewModel = makeViewModel(.success(Self.everyone))

        await viewModel.firstRead?.value

        #expect(viewModel.context.viewState.settingsState == .loaded(Self.everyone))
        #expect(userSettings.account.feedIsOn == true)
    }

    /// The feed turned off since: the section goes, and the answer is kept for next time.
    @Test
    func aFeedTurnedOffHidesTheSection() async {
        userSettings.account.feedIsOn = true
        let viewModel = makeViewModel(.failure(.unavailable))

        await viewModel.firstRead?.value

        #expect(viewModel.context.viewState.settingsState == .unavailable)
        #expect(userSettings.account.feedIsOn == false)
    }

    /// A failure is no answer: a section hidden on the last answer doesn't appear with a Retry, and nothing is kept.
    @Test
    func aFailedReadLeavesAHiddenSectionHidden() async {
        userSettings.account.feedIsOn = false
        let viewModel = makeViewModel(.failure(.transport))

        await viewModel.firstRead?.value

        #expect(viewModel.context.viewState.settingsState == .unavailable)
        #expect(userSettings.account.feedIsOn == false)
    }

    // MARK: - The rows

    /// A failure is not an answer: settings that could not be read are not shown as off.
    @Test
    func aFailedReadIsNotOff() async throws {
        let viewModel = try await loadedViewModel(.failure(.transport))

        #expect(viewModel.context.viewState.settingsState == .failed)
        #expect(viewModel.context.viewState.settings == nil)

        await viewModel.set(.likes, to: .off)
        #expect(service.setNotificationSettingsCallsCount == 0)
    }

    /// One kind changes; the other two go with it as the server stored them.
    @Test(arguments: [FeedPushKind.likes, .comments, .replies])
    func aRowMovesOnlyOnTheServersAnswer(kind: FeedPushKind) async throws {
        let viewModel = try await loadedViewModel(.success(Self.everyone))
        var shownWhileSaving: FeedPushAudience?
        service.setNotificationSettingsClosure = { settings in
            shownWhileSaving = viewModel.context.viewState.settings?[kind]
            return .success(settings)
        }

        await viewModel.set(kind, to: .off)

        var expected = Self.everyone
        expected[kind] = .off
        #expect(shownWhileSaving == .everyone)
        #expect(viewModel.context.viewState.settings == expected)
        #expect(service.setNotificationSettingsReceivedSettings == expected)
    }

    @Test
    func aRefusalLeavesTheRowAsItWas() async throws {
        let viewModel = try await loadedViewModel(.success(Self.everyone))
        service.setNotificationSettingsReturnValue = .failure(.server(status: 500))

        await viewModel.set(.comments, to: .off)

        #expect(viewModel.context.viewState.settings == Self.everyone)
        #expect(!viewModel.context.viewState.isSaving)
    }

    @Test
    func oneChangeAtATime() async throws {
        let viewModel = try await loadedViewModel(.success(Self.everyone))
        service.setNotificationSettingsClosure = { settings in
            await viewModel.set(.replies, to: .off)
            return .success(settings)
        }

        await viewModel.set(.likes, to: .off)

        #expect(service.setNotificationSettingsCallsCount == 1)
    }

    /// Decision 96: a newer server's value is not this build's to replace, nor a value it may send.
    @Test
    func aValueNewerThanThisBuildIsShownAndKept() async throws {
        let newer = FeedNotificationSettings(likes: .other("following"), comments: .everyone, replies: .everyone)
        let viewModel = try await loadedViewModel(.success(newer))
        service.setNotificationSettingsClosure = { .success($0) }

        await viewModel.set(.likes, to: .other("close_friends"))
        #expect(service.setNotificationSettingsCallsCount == 0)

        await viewModel.set(.comments, to: .off)
        #expect(service.setNotificationSettingsReceivedSettings == FeedNotificationSettings(likes: .other("following"), comments: .off, replies: .everyone))
    }

    @Test
    func anOffFeedHidesTheSection() async throws {
        let viewModel = try await loadedViewModel(.failure(.unavailable))

        #expect(viewModel.context.viewState.settingsState == .unavailable)
    }

    // MARK: - Helpers

    /// - Parameter readsAtOnce: `false` holds the read, for what the first frame shows on its own.
    private func makeViewModel(_ result: Result<FeedNotificationSettings, FeedError>, readsAtOnce: Bool = true) -> FeedNotificationSettingsViewModel {
        if readsAtOnce {
            service.notificationSettingsReturnValue = result
        } else {
            service.notificationSettingsClosure = {
                try? await Task.sleep(for: .seconds(5))
                return result
            }
        }
        return FeedNotificationSettingsViewModel(feedService: service,
                                                 accountSettings: userSettings.account,
                                                 userIndicatorController: UserIndicatorControllerMock())
    }

    /// The feed was on last time, so the rows wait in the section until the read answers.
    private func loadedViewModel(_ result: Result<FeedNotificationSettings, FeedError>) async throws -> FeedNotificationSettingsViewModel {
        userSettings.account.feedIsOn = true
        let viewModel = makeViewModel(result)
        await viewModel.firstRead?.value
        return viewModel
    }
}
