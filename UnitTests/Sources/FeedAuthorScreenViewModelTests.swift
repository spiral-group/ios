//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: feed (Brief 0082). The author sheet: their posts, a global
// block behind a confirmation, and Message into an existing or new chat.
//

import Combine
import Foundation
@testable import Spiral
import Testing

@MainActor
@Suite(.streamedStores)
struct FeedAuthorScreenViewModelTests {
    private let service = FeedServiceMock()
    private let clientProxy = ClientProxyMock(.init(userID: "@me:spiral.md"))

    private let engagement: FeedEngagementController

    init() async throws {
        engagement = try await .streamed(service)
        clientProxy.ignoredUsersPublisher = CurrentValueSubject<[String]?, Never>([]).asCurrentValuePublisher()
        service.authorPostsUserIDCursorLimitReturnValue = .success(FeedPage(items: [FeedPreviewData.textPost], nextCursor: nil, pinned: nil))
        service.ownPostsCursorLimitReturnValue = .success(FeedPage(items: [], nextCursor: nil, pinned: nil))
    }

    private func loadedViewModel(author: FeedAuthor = FeedPreviewData.ann) async throws -> FeedAuthorScreenViewModel {
        let viewModel = FeedAuthorScreenViewModel(author: author,
                                                  feedService: service,
                                                  engagement: engagement,
                                                  clientProxy: clientProxy,
                                                  mediaProvider: MediaProviderMock(.init()),
                                                  userIndicatorController: UserIndicatorControllerMock())
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.postsState)) { $0 != .loading }
        try await loaded.fulfill()
        return viewModel
    }

    @Test
    func theirPostsAreReadByTheirMXID() async throws {
        let viewModel = try await loadedViewModel()

        #expect(service.authorPostsUserIDCursorLimitReceivedArguments?.userID == FeedPreviewData.ann.userID)
        #expect(viewModel.context.viewState.postsState == .loaded([FeedItem(post: FeedPreviewData.textPost)], loadMore: .exhausted))
        #expect(viewModel.context.viewState.isOwnProfile == false)
    }

    /// Decision 289: hidden, it leaves at once; shown again (from another device too), the sheet reads its first page again.
    @Test
    func aPostShownAgainComesBackToTheSheet() async throws {
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .appeared)
        let shown = FeedPreviewData.textPost

        try await engagement.store.apply([.hidden(postID: shown.id)])
        #expect(engagement.store.list(.author(userID: shown.author.userID))?.ids == [])

        let back = deferFulfillment(viewModel.context.observe(\.viewState.postsState)) { state in
            if case .loaded(let items, _) = state { items.map(\.id) == [shown.id] } else { false }
        }
        try await engagement.store.apply([.unhidden(postID: shown.id)])
        try await back.fulfill()
        #expect(service.authorPostsUserIDCursorLimitCallsCount == 2)
    }

    @Test
    func anAuthorNotThereIsNotAvailableAndAFailureIsNot() async throws {
        service.authorPostsUserIDCursorLimitReturnValue = .failure(.notFound)
        #expect(try await loadedViewModel().context.viewState.postsState == .notAvailable)

        service.authorPostsUserIDCursorLimitReturnValue = .failure(.transport)
        #expect(try await loadedViewModel().context.viewState.postsState == .failed)
    }

    /// An empty page with a cursor is not "No posts yet": the sheet reads on, as Latest does.
    @Test
    func anEmptyPageWithACursorIsReadPast() async throws {
        let posts = FeedPreviewData.posts(2)
        service.authorPostsUserIDCursorLimitClosure = { _, cursor, _ in
            switch cursor {
            case nil: .success(FeedPage(items: [], nextCursor: "c1", pinned: nil))
            case "c1": .success(FeedPage(items: [], nextCursor: "c2", pinned: nil))
            default: .success(FeedPage(items: posts, nextCursor: nil, pinned: nil))
            }
        }
        let viewModel = FeedAuthorScreenViewModel(author: FeedPreviewData.ann,
                                                  feedService: service,
                                                  engagement: engagement,
                                                  clientProxy: clientProxy,
                                                  mediaProvider: MediaProviderMock(.init()),
                                                  userIndicatorController: UserIndicatorControllerMock())

        let shown = deferFulfillment(viewModel.context.observe(\.viewState.postsState)) { state in
            if case .loaded(let items, .exhausted) = state { items.count == 2 } else { false }
        }
        try await shown.fulfill()

        #expect(viewModel.context.viewState.isEmpty == false)
        #expect(service.authorPostsUserIDCursorLimitCallsCount == 3)
    }

    /// Defects 2026-11-25 § 11: the next page is on its way when the sheet is read again (a new post of
    /// theirs) and answers first; a newer post pushed the oldest shown one off the first page, so it stays
    /// below. The next page's answer was dropped and the bottom row spun for good. Now the sheet reads on.
    @Test
    func aPageDroppedByAReadAgainLeavesTheSheetAbleToLoadMore() async throws {
        let posts = FeedPreviewData.posts(6)
        let pageTwo = FeedReadGate()
        service.authorPostsUserIDCursorLimitClosure = { [service] _, cursor, _ in
            guard let cursor else {
                let isFirstRead = service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 1
                return .success(FeedPage(items: isFirstRead ? Array(posts[1...3]) : Array(posts[0...2]), nextCursor: "c1", pinned: nil))
            }
            await pageTwo.wait()
            return .success(FeedPage(items: cursor == "c1" ? [posts[4]] : [posts[5]], nextCursor: "c2", pinned: nil))
        }
        let cursorReads = { [service] in service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor != nil }) }
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .appeared)

        let loading = deferFulfillment(viewModel.context.observe(\.viewState.sentinel)) { $0 == .loading }
        viewModel.context.send(viewAction: .loadMore)
        try await loading.fulfill()

        try await engagement.store.apply([.postPublished(postID: posts[0].id, authorID: FeedPreviewData.ann.userID)])
        await engagement.store.settle()
        #expect(service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 2)
        let reads = cursorReads()
        pageTwo.open()

        await feedEventually("A page dropped by a read again left the author sheet's bottom row spinning") {
            viewModel.context.viewState.sentinel?.isReadyToLoadMore == true
        }
        // The read again kept the older post, so the page lands under it: once each, in order.
        #expect(shownIDs(viewModel) == posts[0...4].map(\.id))
        viewModel.context.send(viewAction: .loadMore)
        await feedEventually("Scrolling to the bottom after a dropped page read nothing more") { cursorReads() > reads }
    }

    private func shownIDs(_ viewModel: FeedAuthorScreenViewModel) -> [String] {
        guard case .loaded(let items, _) = viewModel.context.viewState.postsState else { return [] }
        return items.map(\.post.id)
    }

    /// The other order: the read again holds every post shown (`older` is empty), so it replaces the list
    /// while the next page is on its way. The page's answer is dropped, and the sheet reads on from the new cursor.
    @Test
    func aPageOnItsWayIsDroppedWhenAReadAgainReplacesTheSheet() async throws {
        let posts = FeedPreviewData.posts(6)
        let pageTwo = FeedReadGate()
        service.authorPostsUserIDCursorLimitClosure = { [service] _, cursor, _ in
            guard let cursor else {
                let isFirstRead = service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 1
                return .success(FeedPage(items: isFirstRead ? Array(posts[1...3]) : Array(posts[0...3]), nextCursor: isFirstRead ? "c1" : "r1", pinned: nil))
            }
            await pageTwo.wait()
            return .success(FeedPage(items: cursor == "c1" ? [posts[4]] : [posts[5]], nextCursor: "c2", pinned: nil))
        }
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .appeared)

        let loading = deferFulfillment(viewModel.context.observe(\.viewState.sentinel)) { $0 == .loading }
        viewModel.context.send(viewAction: .loadMore)
        try await loading.fulfill()

        try await engagement.store.apply([.postPublished(postID: posts[0].id, authorID: FeedPreviewData.ann.userID)])
        await engagement.store.settle()
        #expect(viewModel.context.viewState.sentinel == .idle(cursor: "r1"))
        pageTwo.open()
        await feedEventually("The next page never answered") { pageTwo.passedCount == 1 }

        #expect(viewModel.context.viewState.sentinel == .idle(cursor: "r1"))
        viewModel.context.send(viewAction: .loadMore)
        await feedEventually("The replaced sheet did not read on from its own cursor") {
            service.authorPostsUserIDCursorLimitReceivedInvocations.contains { $0.cursor == "r1" } && viewModel.context.viewState.sentinel == .idle(cursor: "c2")
        }
        // The old list's next page never landed: the new list, then its own next page.
        #expect(shownIDs(viewModel) == (posts[0...3] + [posts[5]]).map(\.id))
    }

    /// An old cursor starts from the first page, and that read fails: the bottom row offers the read again
    /// instead of spinning with nothing on its way.
    @Test
    func anInvalidCursorWhoseFirstPageFailsDoesNotLeaveTheSpinner() async throws {
        let posts = FeedPreviewData.posts(4)
        service.authorPostsUserIDCursorLimitClosure = { [service] _, cursor, _ in
            guard cursor == nil else { return .failure(.invalidCursor) }
            let isFirstRead = service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 1
            return isFirstRead ? .success(FeedPage(items: Array(posts[0...2]), nextCursor: "c1", pinned: nil)) : .failure(.transport)
        }
        let viewModel = try await loadedViewModel()

        viewModel.context.send(viewAction: .loadMore)
        await feedEventually("A failed first page after an old cursor left the author sheet's bottom row spinning") {
            viewModel.context.viewState.sentinel == .failed(cursor: "c1")
        }
        #expect(shownIDs(viewModel) == posts[0...2].map(\.id))
    }

    /// An old cursor starts from the first page, and a new post of theirs reads the sheet again meanwhile,
    /// keeping the older post: the first page's answer is dropped, and the bottom row must not spin for good.
    @Test
    func anInvalidCursorSupersededByAReadAgainDoesNotLeaveTheSpinner() async throws {
        let posts = FeedPreviewData.posts(4)
        let firstPageAgain = FeedReadGate()
        service.authorPostsUserIDCursorLimitClosure = { [service] _, cursor, _ in
            guard cursor == nil else { return .failure(.invalidCursor) }
            switch service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) {
            case 1:
                return .success(FeedPage(items: Array(posts[1...3]), nextCursor: "c1", pinned: nil))
            case 2:
                await firstPageAgain.wait()
                return .failure(.transport)
            default:
                return .success(FeedPage(items: Array(posts[0...2]), nextCursor: "c1", pinned: nil))
            }
        }
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .appeared)

        viewModel.context.send(viewAction: .loadMore)
        await feedEventually("The old cursor did not start from the first page") {
            service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 2
        }
        try await engagement.store.apply([.postPublished(postID: posts[0].id, authorID: FeedPreviewData.ann.userID)])
        await engagement.store.settle()
        #expect(service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 3)
        firstPageAgain.open()

        // Nothing failed, and `.idle` draws the same spinner, which does not ask again while on screen: the
        // first page is asked for once more, and it replaces the sheet.
        await feedEventually("A first page dropped by a read again was not asked for again: the spinner stayed") {
            service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 4
                && viewModel.context.viewState.sentinel != .loading
        }
        #expect(viewModel.context.viewState.sentinel == .idle(cursor: "c1"))
        #expect(viewModel.context.viewState.isReadOnPaused == false)
        #expect(shownIDs(viewModel) == posts[0...2].map(\.id))
    }

    /// The first page asked for once more is taken over by a read again too: it is not asked for a third
    /// time (nothing loops); the bottom row becomes "Load more", a tap, rather than a spinner that waits.
    @Test
    func anInvalidCursorSupersededTwiceWaitsForATap() async throws {
        let posts = FeedPreviewData.posts(4)
        let firstPageAgain = FeedReadGate()
        let secondTry = FeedReadGate()
        service.authorPostsUserIDCursorLimitClosure = { [service] _, cursor, _ in
            guard cursor == nil else { return .failure(.invalidCursor) }
            switch service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) {
            case 1:
                return .success(FeedPage(items: Array(posts[1...3]), nextCursor: "c1", pinned: nil))
            case 2:
                await firstPageAgain.wait()
            case 4:
                await secondTry.wait()
            default:
                break
            }
            return .success(FeedPage(items: Array(posts[0...2]), nextCursor: "c1", pinned: nil))
        }
        let firstReads = { [service] in service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) }
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .appeared)

        viewModel.context.send(viewAction: .loadMore)
        await feedEventually("The old cursor did not start from the first page") { firstReads() == 2 }
        try await engagement.store.apply([.postPublished(postID: posts[0].id, authorID: FeedPreviewData.ann.userID)])
        await engagement.store.settle()
        firstPageAgain.open()
        await feedEventually("The first page was not asked for once more") { firstReads() == 4 }
        try await engagement.store.apply([.postPublished(postID: posts[0].id, authorID: FeedPreviewData.ann.userID)])
        await engagement.store.settle()
        #expect(firstReads() == 5)
        secondTry.open()

        await feedEventually("Twice taken over, the bottom row did not become a tap") {
            viewModel.context.viewState.isReadOnPaused && viewModel.context.viewState.sentinel == .idle(cursor: "c1")
        }
        #expect(firstReads() == 5)

        // The tap starts over from the first page; reading on from the old cursor would only fail. It shows
        // as loading at once, so the spinner's own onAppear cannot ask a second time.
        let oldCursorReads = service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor == "c1" })
        viewModel.context.send(viewAction: .loadMore)
        #expect(viewModel.context.viewState.sentinel == .loading)
        viewModel.context.send(viewAction: .loadMore) // The spinner appearing.
        await feedEventually("Load more after an old cursor did not start over from the first page") {
            firstReads() == 6 && viewModel.context.viewState.sentinel != .loading
        }
        #expect(viewModel.context.viewState.sentinel == .idle(cursor: "c1"))
        #expect(viewModel.context.viewState.isReadOnPaused == false)
        // One first page, and nothing asked of the old cursor.
        #expect(firstReads() == 6)
        #expect(service.authorPostsUserIDCursorLimitReceivedInvocations.count(where: { $0.cursor == "c1" }) == oldCursorReads)
    }

    @Test
    func onlyAFinishedEmptyReadIsNoPosts() async throws {
        service.authorPostsUserIDCursorLimitReturnValue = .success(FeedPage(items: [], nextCursor: nil, pinned: nil))

        #expect(try await loadedViewModel().context.viewState.isEmpty)
    }

    @Test
    func mediaIsHiddenUntilTheSettingArrives() {
        let viewModel = FeedAuthorScreenViewModel(author: FeedPreviewData.ann,
                                                  feedService: service,
                                                  engagement: engagement,
                                                  clientProxy: clientProxy,
                                                  mediaProvider: MediaProviderMock(.init()),
                                                  userIndicatorController: UserIndicatorControllerMock())

        #expect(viewModel.context.viewState.hidesMedia)
    }

    @Test
    func theOwnSheetIsMarkedOwn() async throws {
        let viewModel = try await loadedViewModel(author: FeedAuthor(userID: "@me:spiral.md", name: "Me", avatarURL: nil, bio: nil, isOfficial: false, isNameWithheld: false))

        #expect(viewModel.context.viewState.isOwnProfile)
    }

    // MARK: - Block

    /// The confirmation says the block is global, and only its confirm blocks.
    @Test
    func blockAsksFirstAndSaysItIsGlobal() async throws {
        let viewModel = try await loadedViewModel()

        viewModel.context.send(viewAction: .block)

        let alert = try #require(viewModel.context.alertInfo)
        #expect(alert.id == .confirmBlock)
        #expect(alert.message == UntranslatedL10n.screenFeedAuthorBlockMessage)
        #expect(clientProxy.ignoreUserCalled == false)

        let dismissed = deferFulfillment(viewModel.actionsPublisher) { if case .dismiss = $0 { true } else { false } }
        alert.secondaryButton?.action?()
        try await dismissed.fulfill()

        #expect(clientProxy.ignoreUserReceivedUserID == FeedPreviewData.ann.userID)
    }

    @Test
    func aFailedBlockSaysSo() async throws {
        clientProxy.ignoreUserReturnValue = .failure(.sdkError(ClientProxyMockError.generic))
        let viewModel = try await loadedViewModel()

        viewModel.context.send(viewAction: .block)
        let failed = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .blockFailed }
        viewModel.context.alertInfo?.secondaryButton?.action?()
        try await failed.fulfill()
    }

    /// An author blocked here or elsewhere has the way back on their sheet, behind the chat's own confirmation.
    @Test
    func aBlockedAuthorCanBeUnblocked() async throws {
        clientProxy.ignoredUsersPublisher = CurrentValueSubject<[String]?, Never>([FeedPreviewData.ann.userID]).asCurrentValuePublisher()
        clientProxy.unignoreUserReturnValue = .success(())
        let viewModel = try await loadedViewModel()
        try await deferFulfillment(viewModel.context.observe(\.viewState.isBlocked)) { $0 }.fulfill()

        viewModel.context.send(viewAction: .unblock)
        let alert = try #require(viewModel.context.alertInfo)
        #expect(alert.id == .confirmUnblock)
        #expect(!clientProxy.unignoreUserCalled)

        alert.secondaryButton?.action?()
        try await Self.waitUntil { clientProxy.unignoreUserCalled }
        #expect(clientProxy.unignoreUserReceivedUserID == FeedPreviewData.ann.userID)
    }

    @Test
    func aFailedUnblockSaysSo() async throws {
        clientProxy.ignoredUsersPublisher = CurrentValueSubject<[String]?, Never>([FeedPreviewData.ann.userID]).asCurrentValuePublisher()
        clientProxy.unignoreUserReturnValue = .failure(.sdkError(ClientProxyMockError.generic))
        let viewModel = try await loadedViewModel()
        try await deferFulfillment(viewModel.context.observe(\.viewState.isBlocked)) { $0 }.fulfill()

        viewModel.context.send(viewAction: .unblock)
        let failed = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .unblockFailed }
        viewModel.context.alertInfo?.secondaryButton?.action?()
        try await failed.fulfill()
    }

    /// Unblock is only for one who is blocked.
    @Test
    func anUnblockedAuthorHasNoUnblock() async throws {
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .unblock)
        #expect(viewModel.context.alertInfo == nil)
    }

    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }

    // MARK: - Message

    @Test
    func messageOpensTheExistingChat() async throws {
        clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!dm:spiral.md") }
        let viewModel = try await loadedViewModel()

        let opened = deferFulfillment(viewModel.actionsPublisher) { if case .openRoom("!dm:spiral.md") = $0 { true } else { false } }
        viewModel.context.send(viewAction: .message)
        try await opened.fulfill()
        #expect(clientProxy.createRoomCalled == false)
    }

    @Test
    func messageAsksBeforeStartingANewChat() async throws {
        clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success(nil) }
        clientProxy.createRoomReturnValue = .success("!new:spiral.md")
        let viewModel = try await loadedViewModel()

        viewModel.context.send(viewAction: .message)
        let alert = try #require(viewModel.context.alertInfo)
        #expect(alert.id == .confirmStartChat)

        let opened = deferFulfillment(viewModel.actionsPublisher) { if case .openRoom("!new:spiral.md") = $0 { true } else { false } }
        alert.secondaryButton?.action?()
        try await opened.fulfill()
    }

    /// Decision 272: a chat would show the real display name the feed filter withheld.
    @Test
    func messageIsRefusedForAnAuthorWhoseNameIsWithheld() async throws {
        clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!dm:spiral.md") }
        let viewModel = try await loadedViewModel(author: FeedPreviewData.withheld)
        var actions: [FeedAuthorScreenViewModelAction] = []
        let subscription = viewModel.actionsPublisher.sink { actions.append($0) }

        viewModel.context.send(viewAction: .message)
        await Task.yield()

        #expect(!clientProxy.directRoomOrPendingInviteForUserIDCalled)
        #expect(!clientProxy.createRoomCalled)
        #expect(viewModel.context.alertInfo == nil)
        #expect(actions.isEmpty)
        #expect(!viewModel.context.viewState.canMessage)
        subscription.cancel()
    }

    @Test
    func anAuthorShownByNameCanBeMessagedAndBlocked() async throws {
        let viewModel = try await loadedViewModel()

        #expect(viewModel.context.viewState.canMessage)
        #expect(viewModel.context.viewState.canBlock)
    }

    /// Operator, 2026-11-13: nobody reads the official account's chats, and blocking it would ignore Spiral itself.
    @Test
    func theOfficialAccountHasReportButNoMessageOrBlock() async throws {
        clientProxy.directRoomOrPendingInviteForUserIDClosure = { _ in .success("!dm:spiral.md") }
        let viewModel = try await loadedViewModel(author: FeedPreviewData.spiral)
        var actions: [FeedAuthorScreenViewModelAction] = []
        let subscription = viewModel.actionsPublisher.sink { actions.append($0) }

        #expect(!viewModel.context.viewState.canMessage)
        #expect(!viewModel.context.viewState.canBlock)

        viewModel.context.send(viewAction: .message)
        viewModel.context.send(viewAction: .block)
        await Task.yield()

        #expect(!clientProxy.directRoomOrPendingInviteForUserIDCalled)
        #expect(!clientProxy.createRoomCalled)
        #expect(!clientProxy.ignoreUserCalled)
        #expect(viewModel.context.alertInfo == nil)
        #expect(actions.isEmpty)
        subscription.cancel()

        let reported = deferFulfillment(viewModel.actionsPublisher) { if case .report(.author(FeedPreviewData.spiral.userID)) = $0 { true } else { false } }
        viewModel.context.send(viewAction: .report)
        try await reported.fulfill()
    }

    /// Block and Report stay for an author whose name is withheld.
    @Test
    func blockAndReportStayForAnAuthorWhoseNameIsWithheld() async throws {
        let viewModel = try await loadedViewModel(author: FeedPreviewData.withheld)

        viewModel.context.send(viewAction: .block)
        #expect(viewModel.context.alertInfo?.id == .confirmBlock)
        // M1: the alert names the neutral name, never the localpart.
        #expect(viewModel.context.alertInfo?.title == UntranslatedL10n.screenFeedAuthorBlockTitle(UntranslatedL10n.screenFeedAuthorWithheldName))
        #expect(viewModel.context.viewState.author.shownUserID == nil)

        let reported = deferFulfillment(viewModel.actionsPublisher) { if case .report(.author(FeedPreviewData.withheld.userID)) = $0 { true } else { false } }
        viewModel.context.send(viewAction: .report)
        try await reported.fulfill()
    }

    // MARK: - Own posts (lane I2)

    @Test
    func theOwnSheetReadsEveryStateOfTheirPosts() async throws {
        let me = FeedAuthor(userID: "@me:spiral.md", name: "Me", avatarURL: nil, bio: nil, isOfficial: false, isNameWithheld: false)
        let held = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000501", author: me, minutesAgo: 1, text: "Held",
                                        state: .held, heldReason: .filter, isAuthor: true)
        service.ownPostsCursorLimitReturnValue = .success(FeedPage(items: [held], nextCursor: nil, pinned: nil))

        let viewModel = try await loadedViewModel(author: me)

        #expect(service.ownPostsCursorLimitCalled)
        #expect(!service.authorPostsUserIDCursorLimitCalled)
        #expect(viewModel.context.viewState.postsState == .loaded([FeedItem(post: held)], loadMore: .exhausted))
        #expect(FeedAuthorScreen.ownStateLabel(held) == UntranslatedL10n.screenFeedPostHeldLabel)
        #expect(FeedAuthorScreen.ownStateLabel(FeedPreviewData.textPost) == nil)
    }

    /// Decision 289: a post gone for the person (`feed.post_state` → gone) leaves the sheet at once.
    @Test
    func aPostGoneLeavesTheSheetAtOnce() async throws {
        let viewModel = try await loadedViewModel()

        let gone = deferFulfillment(viewModel.context.observe(\.viewState.postsState)) { $0 == .loaded([], loadMore: .exhausted) }
        try await engagement.store.apply([.postState(postID: FeedPreviewData.textPost.id, state: .other("gone"))])
        try await gone.fulfill()
    }

    /// `422 idempotency-key-reused`: an earlier version is published, which the own sheet, shown, reads in.
    @Test
    func anEarlierVersionPublishedIsReadIntoTheOwnSheet() async throws {
        let me = FeedAuthor(userID: "@me:spiral.md", name: "Me", avatarURL: nil, bio: nil, isOfficial: false, isNameWithheld: false)
        let viewModel = try await loadedViewModel(author: me)
        viewModel.context.send(viewAction: .appeared)
        #expect(viewModel.context.viewState.postsState == .loaded([], loadMore: .exhausted))

        let earlier = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000503", author: me, minutesAgo: 1, text: "Earlier",
                                           isAuthor: true)
        service.ownPostsCursorLimitReturnValue = .success(FeedPage(items: [earlier], nextCursor: nil, pinned: nil))
        service.createPostTextIdempotencyKeyReturnValue = .failure(.idempotencyKeyReused)
        let readIn = deferFulfillment(viewModel.context.observe(\.viewState.postsState)) { $0 == .loaded([FeedItem(post: earlier)], loadMore: .exhausted) }
        await engagement.store.publishPost(text: "Later", idempotencyKey: UUID())
        try await readIn.fulfill()
    }

    /// The own sheet reads on past empty pages in `/feed/me/posts`, never in the public route.
    @Test
    func theOwnSheetReadsOnInItsOwnRoute() async throws {
        let me = FeedAuthor(userID: "@me:spiral.md", name: "Me", avatarURL: nil, bio: nil, isOfficial: false, isNameWithheld: false)
        let held = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000502", author: me, minutesAgo: 1, text: "Held",
                                        state: .held, isAuthor: true)
        service.ownPostsCursorLimitClosure = { cursor, _ in
            cursor == nil ? .success(FeedPage(items: [], nextCursor: "c1", pinned: nil)) : .success(FeedPage(items: [held], nextCursor: nil, pinned: nil))
        }
        let viewModel = FeedAuthorScreenViewModel(author: me,
                                                  feedService: service,
                                                  engagement: engagement,
                                                  clientProxy: clientProxy,
                                                  mediaProvider: MediaProviderMock(.init()),
                                                  userIndicatorController: UserIndicatorControllerMock())

        let shown = deferFulfillment(viewModel.context.observe(\.viewState.postsState)) { $0 == .loaded([FeedItem(post: held)], loadMore: .exhausted) }
        try await shown.fulfill()

        #expect(service.ownPostsCursorLimitCallsCount == 2)
        #expect(!service.authorPostsUserIDCursorLimitCalled)
    }
}
