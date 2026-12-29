//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: feed (Brief 0082, decision 289). Lane I3 on the post
// screen: a like is rolled back when the server refuses it, a comment shows
// at once as sending and is replaced by the server's copy, a refused one stays
// with Retry under one key, a delete removes a comment only once the server
// did, and the author's comment switch, hide and the rules sheet behave as
// the contract says. The post and its comments follow the sync stream.
//

import Combine
import Foundation
@testable import Spiral
import Testing

@MainActor
@Suite(.streamedStores)
struct FeedPostScreenEngagementTests {
    private let service = FeedServiceMock()
    private let engagement: FeedEngagementController
    private let clientProxy = ClientProxyMock(.init(userID: "@me:spiral.md"))
    private let indicators = UserIndicatorControllerMock()

    private static let post = FeedPreviewData.textPost.withCounts(likes: 4, comments: 2)
    private static let ownPost = FeedPreviewData.post(id: FeedPreviewData.textPost.id, author: FeedPreviewData.ann, minutesAgo: 1,
                                                      text: "Mine", isAuthor: true)
    private static let first = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000001", author: FeedPreviewData.bob,
                                                       minutesAgo: 3, text: "First")
    private static let second = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000002", author: FeedPreviewData.ann,
                                                        minutesAgo: 2, text: "Second", replyTo: FeedCommentReply(id: first.id, author: FeedPreviewData.bob),
                                                        isAuthor: true)

    init() async throws {
        engagement = try await .streamed(service, userIndicatorController: indicators)
        // Lane I3 on B4: the notices behind the badge and a held post's banner.
        service.noticesUnreadPublisher = Empty().eraseToAnyPublisher()
        service.activityUnreadPublisher = Empty().eraseToAnyPublisher()
        service.noticesCursorLimitLanguageReturnValue = .success(FeedNoticePage(items: [], nextCursor: nil, unread: 0))
        clientProxy.ignoredUsersPublisher = CurrentValueSubject<[String]?, Never>([]).asCurrentValuePublisher()
        service.postIdReturnValue = .success(Self.post)
        service.commentsPostIDCursorLimitReturnValue = .success(FeedCommentPage(items: [Self.first, Self.second], nextCursor: nil))
    }

    private func loadedViewModel() async throws -> FeedPostScreenViewModel {
        let viewModel = FeedPostScreenViewModel(postID: FeedPreviewData.textPost.id,
                                                post: nil,
                                                feedService: service,
                                                engagement: engagement,
                                                clientProxy: clientProxy,
                                                mediaProvider: MediaProviderMock(.init()),
                                                userIndicatorController: indicators)
        let read = deferFulfillment(viewModel.context.observe(\.viewState.commentsState)) { state in
            if case .loading = state { false } else { true }
        }
        try await read.fulfill()
        return viewModel
    }

    private func post(of viewModel: FeedPostScreenViewModel) throws -> FeedPost {
        try #require(viewModel.context.viewState.post)
    }

    // MARK: - Who liked and live counts (lane I5)

    @Test
    func theLikesCountOpensWhoLiked() async throws {
        let viewModel = try await loadedViewModel()

        let opened = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .openLikers(let postID) = action { postID == Self.post.id } else { false }
        }
        viewModel.context.send(viewAction: .card(.openLikers))
        try await opened.fulfill()
    }

    /// Decision 289: a counts change from the sync stream shows on the open post.
    @Test
    func aCountsChangeShowsOnTheOpenPost() async throws {
        let viewModel = try await loadedViewModel()

        let moved = deferFulfillment(viewModel.context.observe(\.viewState.post?.counts.comments)) { $0 == 5 }
        try await engagement.store.apply([.counts(postID: Self.post.id, counts: FeedCounts(likes: 6, comments: 5, shares: 0))])
        try await moved.fulfill()
        #expect(viewModel.context.viewState.post?.counts.likes == 6)
    }

    /// While it shows, a new comment from someone else reads the comments again; gone from screen, it waits until it shows.
    @Test
    func aNewCommentIsReadWhileThePostShows() async throws {
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .appeared)
        let third = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000003", author: FeedPreviewData.bob, minutesAgo: 1, text: "Third")
        service.commentsPostIDCursorLimitReturnValue = .success(FeedCommentPage(items: [Self.first, Self.second, third], nextCursor: nil))

        let read = deferFulfillment(viewModel.context.observe(\.viewState.visibleComments.count)) { $0 == 3 }
        try await engagement.store.apply([.commentAdded(postID: Self.post.id, commentID: third.id)])
        try await read.fulfill()

        viewModel.context.send(viewAction: .disappeared)
        service.commentsPostIDCursorLimitReturnValue = .success(FeedCommentPage(items: [Self.first, third], nextCursor: nil))
        try await engagement.store.apply([.commentRemoved(postID: Self.post.id, commentID: Self.second.id)])
        await engagement.store.settle()
        #expect(viewModel.context.viewState.visibleComments.count == 3)

        let back = deferFulfillment(viewModel.context.observe(\.viewState.visibleComments.count)) { $0 == 2 }
        viewModel.context.send(viewAction: .appeared)
        try await back.fulfill()
    }

    /// A failure is not an answer: comments read again and not answered stay as shown.
    @Test
    func aFailedReadAgainKeepsTheComments() async throws {
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .appeared)
        let reads = service.commentsPostIDCursorLimitCallsCount
        service.commentsPostIDCursorLimitReturnValue = .failure(.transport)

        try await engagement.store.apply([.commentAdded(postID: Self.post.id, commentID: nil)])
        await engagement.store.settle()

        #expect(service.commentsPostIDCursorLimitCallsCount > reads)
        #expect(viewModel.context.viewState.visibleComments.map(\.id) == [Self.first.id, Self.second.id])
        #expect(engagement.store.isStale(.comments(postID: Self.post.id)))
    }

    /// Defects 2026-11-25 § 11: more comments are on their way when a new one reads them again, and that
    /// read fails. The page's answer was dropped and "Show more comments" spun for good; now it reads on.
    @Test
    func aPageDroppedByAFailedReadAgainLeavesTheCommentsAbleToLoadMore() async throws {
        let third = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000003", author: FeedPreviewData.bob, minutesAgo: 1, text: "Third")
        let fourth = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000004", author: FeedPreviewData.ann, minutesAgo: 0, text: "Fourth")
        let pageTwo = FeedReadGate()
        service.commentsPostIDCursorLimitClosure = { [service] _, cursor, _ in
            guard let cursor else {
                let isFirstRead = service.commentsPostIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 1
                return isFirstRead ? .success(FeedCommentPage(items: [Self.first, Self.second], nextCursor: "k1")) : .failure(.transport)
            }
            await pageTwo.wait()
            return .success(FeedCommentPage(items: cursor == "k1" ? [third] : [fourth], nextCursor: "k2"))
        }
        let cursorReads = { [service] in service.commentsPostIDCursorLimitReceivedInvocations.count(where: { $0.cursor != nil }) }
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .appeared)

        let loading = deferFulfillment(viewModel.context.observe(\.viewState.commentsSentinel)) { $0 == .loading }
        viewModel.context.send(viewAction: .loadMoreComments)
        try await loading.fulfill()

        try await engagement.store.apply([.commentAdded(postID: Self.post.id, commentID: nil)])
        await engagement.store.settle()
        #expect(service.commentsPostIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 2)
        let reads = cursorReads()
        pageTwo.open()

        await feedEventually("A page dropped by a failed read again left the comments' bottom row spinning") {
            viewModel.context.viewState.commentsSentinel?.isReadyToLoadMore == true
        }
        viewModel.context.send(viewAction: .loadMoreComments)
        await feedEventually("Show more comments after a dropped page read nothing more") { cursorReads() > reads }
    }

    private static let third = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000003", author: FeedPreviewData.bob,
                                                       minutesAgo: 1, text: "Third")
    private static let fourth = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000004", author: FeedPreviewData.ann,
                                                        minutesAgo: 0, text: "Fourth")

    private func shownCommentIDs(_ viewModel: FeedPostScreenViewModel) -> [String] {
        viewModel.context.viewState.visibleComments.map(\.comment.id)
    }

    /// Defects 2026-11-25 § 11, one order: a new comment reads them again from the start while "Show more
    /// comments" is on its way, and the read again answers first. It replaces the list, so the page's answer
    /// is dropped, and the list reads on from the new cursor.
    @Test
    func aReadAgainThatLandsFirstDropsShowMoreAndReadsOn() async throws {
        let pageTwo = FeedReadGate()
        service.commentsPostIDCursorLimitClosure = { [service] _, cursor, _ in
            guard let cursor else {
                let isFirstRead = service.commentsPostIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 1
                return .success(FeedCommentPage(items: [Self.first, Self.second], nextCursor: isFirstRead ? "k1" : "r1"))
            }
            await pageTwo.wait()
            return .success(FeedCommentPage(items: cursor == "k1" ? [Self.third] : [Self.fourth], nextCursor: "k2"))
        }
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .appeared)

        let loading = deferFulfillment(viewModel.context.observe(\.viewState.commentsSentinel)) { $0 == .loading }
        viewModel.context.send(viewAction: .loadMoreComments)
        try await loading.fulfill()

        try await engagement.store.apply([.commentAdded(postID: Self.post.id, commentID: nil)])
        await engagement.store.settle()
        #expect(viewModel.context.viewState.commentsSentinel == .idle(cursor: "r1"))
        pageTwo.open()
        await feedEventually("Show more comments never answered") { pageTwo.passedCount == 1 }

        #expect(viewModel.context.viewState.commentsSentinel == .idle(cursor: "r1"))
        viewModel.context.send(viewAction: .loadMoreComments)
        await feedEventually("The replaced comments did not read on from their own cursor") {
            service.commentsPostIDCursorLimitReceivedInvocations.contains { $0.cursor == "r1" } && shownCommentIDs(viewModel).count == 3
        }
        // The old list's page never landed: the comments read again, then their own next page.
        #expect(shownCommentIDs(viewModel) == [Self.first.id, Self.second.id, Self.fourth.id])
    }

    /// "Show more comments" meets an old cursor and starts from the first page (the spec), and that read
    /// fails: the comments shown stay, and only the row says it, with a tap to read again.
    @Test
    func showMoreWhoseRestartFailsKeepsTheCommentsShown() async throws {
        service.commentsPostIDCursorLimitClosure = { [service] _, cursor, _ in
            guard cursor == nil else { return .failure(.invalidCursor) }
            let isFirstRead = service.commentsPostIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 1
            return isFirstRead ? .success(FeedCommentPage(items: [Self.first, Self.second], nextCursor: "k1")) : .failure(.transport)
        }
        let viewModel = try await loadedViewModel()

        viewModel.context.send(viewAction: .loadMoreComments)
        await feedEventually("Show more comments after an old cursor never settled") {
            service.commentsPostIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 2
                && viewModel.context.viewState.commentsSentinel != .loading
        }
        #expect(shownCommentIDs(viewModel) == [Self.first.id, Self.second.id])
        #expect(viewModel.context.viewState.commentsSentinel == .failed(cursor: "k1"))
    }

    /// The other order: "Show more comments" lands while the read again is on its way. That read went only as
    /// far as was shown before, so the comments the page just showed stay, with the cursor after them.
    @Test
    func showMoreThatLandsDuringAReadAgainKeepsItsComments() async throws {
        let readAgain = FeedReadGate()
        service.commentsPostIDCursorLimitClosure = { [service] _, cursor, _ in
            guard let cursor else {
                if service.commentsPostIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) > 1 {
                    await readAgain.wait()
                }
                return .success(FeedCommentPage(items: [Self.first, Self.second], nextCursor: "k1"))
            }
            return .success(FeedCommentPage(items: cursor == "k1" ? [Self.third] : [], nextCursor: "k2"))
        }
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .appeared)

        try await engagement.store.send([.commentAdded(postID: Self.post.id, commentID: nil)])
        await feedEventually("The new comment did not read the comments again") {
            service.commentsPostIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 2
        }
        viewModel.context.send(viewAction: .loadMoreComments)
        await feedEventually("Show more comments did not land") { shownCommentIDs(viewModel).count == 3 }
        readAgain.open()
        await engagement.store.settle()

        #expect(shownCommentIDs(viewModel) == [Self.first.id, Self.second.id, Self.third.id])
        #expect(viewModel.context.viewState.commentsSentinel == .idle(cursor: "k2"))
    }

    /// The same, when the first page it starts over from is empty with a cursor and the page after it fails:
    /// the comments shown stay too, never the empty list the start-over had read so far.
    @Test
    func showMoreWhoseRestartFailsAfterAnEmptyPageKeepsTheCommentsShown() async throws {
        service.commentsPostIDCursorLimitClosure = { [service] _, cursor, _ in
            switch cursor {
            case nil:
                let isFirstRead = service.commentsPostIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 1
                return .success(isFirstRead ? FeedCommentPage(items: [Self.first, Self.second], nextCursor: "k1") : FeedCommentPage(items: [], nextCursor: "e1"))
            case "k1":
                return .failure(.invalidCursor)
            default:
                return .failure(.transport)
            }
        }
        let viewModel = try await loadedViewModel()

        viewModel.context.send(viewAction: .loadMoreComments)
        await feedEventually("Show more comments after an old cursor never settled") {
            service.commentsPostIDCursorLimitReceivedInvocations.contains { $0.cursor == "e1" }
                && viewModel.context.viewState.commentsSentinel != .loading
        }
        #expect(shownCommentIDs(viewModel) == [Self.first.id, Self.second.id])
        #expect(viewModel.context.viewState.commentsSentinel == .failed(cursor: "k1"))
    }

    /// The same, when every page it starts over from comes back empty with a cursor until it stops reading:
    /// the comments shown stay, never the empty list the start-over had read so far.
    @Test
    func showMoreWhoseRestartFindsOnlyEmptyPagesKeepsTheCommentsShown() async throws {
        service.commentsPostIDCursorLimitClosure = { [service] _, cursor, _ in
            switch cursor {
            case nil:
                let isFirstRead = service.commentsPostIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 1
                return .success(isFirstRead ? FeedCommentPage(items: [Self.first, Self.second], nextCursor: "k1") : FeedCommentPage(items: [], nextCursor: "e"))
            case "k1":
                return .failure(.invalidCursor)
            case let cursor?:
                return .success(FeedCommentPage(items: [], nextCursor: cursor + "e"))
            }
        }
        let viewModel = try await loadedViewModel()

        viewModel.context.send(viewAction: .loadMoreComments)
        await feedEventually("Show more comments after an old cursor never settled") {
            service.commentsPostIDCursorLimitReceivedInvocations.count(where: { $0.cursor == nil }) == 2
                && viewModel.context.viewState.commentsSentinel != .loading
        }
        #expect(shownCommentIDs(viewModel) == [Self.first.id, Self.second.id])
        #expect(viewModel.context.viewState.commentsSentinel?.isReadyToLoadMore == true)
    }

    /// A screen dropped without `disappeared` (its stack torn down) is no longer shown.
    @Test
    func aDroppedScreenIsNoLongerShown() async throws {
        var viewModel: FeedPostScreenViewModel? = FeedPostScreenViewModel(postID: Self.post.id, post: Self.post, feedService: service, engagement: engagement,
                                                                          clientProxy: clientProxy, mediaProvider: MediaProviderMock(.init()),
                                                                          userIndicatorController: indicators)
        let read = try #require(viewModel).context.observe(\.viewState.isSettled)
        try await deferFulfillment(read) { $0 }.fulfill()
        viewModel?.context.send(viewAction: .appeared)
        #expect(engagement.store.isShown(.comments(postID: Self.post.id)))

        viewModel = nil
        for _ in 0..<300 where engagement.store.isShown(.comments(postID: Self.post.id)) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!engagement.store.isShown(.comments(postID: Self.post.id)))
    }

    /// Opened from an Activity entry: the screen knows the comment to scroll to.
    @Test
    func anActivityEntryOpensThePostAtItsComment() {
        let viewModel = FeedPostScreenViewModel(postID: Self.post.id, post: Self.post, focusedCommentID: Self.second.id, feedService: service,
                                                engagement: engagement,
                                                clientProxy: clientProxy, mediaProvider: MediaProviderMock(.init()), userIndicatorController: indicators)

        #expect(viewModel.context.viewState.focusedCommentID == Self.second.id)
    }

    /// Defects 2026-11-25 # 17 (W12 § 12.4): an Activity entry's comment past the first page of 20 was never
    /// reached, as the screen scrolls only to a comment it has read. It reads on to it, and no further.
    @Test
    func anActivityEntryBeyondTheFirstPageReadsOnToItsComment() async {
        let comments = (1...5).map(Self.pagedComment)
        let focused = comments[3]
        service.commentsPostIDCursorLimitClosure = { _, cursor, _ in
            switch cursor {
            case nil: .success(FeedCommentPage(items: [comments[0], comments[1]], nextCursor: "p2"))
            case "p2": .success(FeedCommentPage(items: [comments[2]], nextCursor: "p3"))
            case "p3": .success(FeedCommentPage(items: [focused], nextCursor: "p4"))
            default: .success(FeedCommentPage(items: [comments[4]], nextCursor: nil))
            }
        }

        let viewModel = openedAtComment(focused.id)

        await feedEventually("The comment an Activity entry named was never read") {
            shownCommentIDs(viewModel).contains(focused.id)
        }
        #expect(shownCommentIDs(viewModel) == comments.prefix(4).map(\.id))
        #expect(!service.commentsPostIDCursorLimitReceivedInvocations.contains { $0.cursor == "p4" })
        #expect(viewModel.context.viewState.commentsSentinel == .idle(cursor: "p4"))
    }

    /// A comment no page holds (deleted since) is looked for on ten pages at most; what was read stays, and
    /// "Show more comments" reads on from there.
    @Test
    func aCommentNotFoundIsLookedForOnTenPagesAtMost() async throws {
        service.commentsPostIDCursorLimitClosure = { [service] _, _, _ in
            let page = service.commentsPostIDCursorLimitReceivedInvocations.count
            return .success(FeedCommentPage(items: [Self.pagedComment(page)], nextCursor: "p\(page + 1)"))
        }

        let viewModel = openedAtComment("01933f2b-0000-7000-8000-0000000009ff")

        await feedEventually("The search for a comment no page holds did not read ten pages") {
            service.commentsPostIDCursorLimitCallsCount == FeedPostScreenViewModel.maxPagesToAFocusedComment
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(FeedPostScreenViewModel.maxPagesToAFocusedComment == 10)
        #expect(service.commentsPostIDCursorLimitCallsCount == 10)
        #expect(shownCommentIDs(viewModel) == (1...10).map { Self.pagedComment($0).id })
        #expect(viewModel.context.viewState.commentsSentinel == .idle(cursor: "p11"))
    }

    /// A page that fails on the way leaves what was read on screen, and the row offers to read on from it.
    @Test
    func aFailedPageOnTheWayToTheCommentKeepsWhatWasRead() async {
        let comments = (1...4).map(Self.pagedComment)
        service.commentsPostIDCursorLimitClosure = { _, cursor, _ in
            switch cursor {
            case nil: .success(FeedCommentPage(items: [comments[0], comments[1]], nextCursor: "p2"))
            case "p2": .success(FeedCommentPage(items: [comments[2]], nextCursor: "p3"))
            default: .failure(.transport)
            }
        }

        let viewModel = openedAtComment(comments[3].id)

        await feedEventually("A failed page on the way to the comment did not settle") {
            viewModel.context.viewState.commentsSentinel == .failed(cursor: "p3")
        }
        #expect(shownCommentIDs(viewModel) == comments.prefix(3).map(\.id))
    }

    /// A comment on the first page needs no more reads.
    @Test
    func aCommentOnTheFirstPageReadsNoMore() async throws {
        service.commentsPostIDCursorLimitReturnValue = .success(FeedCommentPage(items: [Self.first, Self.second], nextCursor: "p2"))

        let viewModel = openedAtComment(Self.second.id)

        await feedEventually("The first page never showed") { shownCommentIDs(viewModel).contains(Self.second.id) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.commentsPostIDCursorLimitCallsCount == 1)
        #expect(viewModel.context.viewState.commentsSentinel == .idle(cursor: "p2"))
    }

    /// Review of 1.0.4 lane B: Back right after opening a push for a comment no page holds read on for a screen
    /// no longer there. Leaving stops the search; the page on its way still lands.
    @Test
    func leavingThePostStopsTheSearchForItsComment() async throws {
        let gate = FeedReadGate()
        service.commentsPostIDCursorLimitClosure = { [service] _, _, _ in
            let page = service.commentsPostIDCursorLimitReceivedInvocations.count
            if page > 1 {
                await gate.wait()
            }
            return .success(FeedCommentPage(items: [Self.pagedComment(page)], nextCursor: "p\(page + 1)"))
        }

        let viewModel = openedAtComment("01933f2b-0000-7000-8000-0000000009ff")
        await feedEventually("The search never asked for its second page") { service.commentsPostIDCursorLimitCallsCount == 2 }
        viewModel.context.send(viewAction: .disappeared)
        gate.open()
        await feedEventually("The page on its way never landed") { gate.passedCount == 1 }
        try await Task.sleep(for: .milliseconds(200))

        #expect(service.commentsPostIDCursorLimitCallsCount == 2)
        #expect(shownCommentIDs(viewModel) == [Self.pagedComment(1).id, Self.pagedComment(2).id])
        #expect(viewModel.context.viewState.commentsSentinel == .idle(cursor: "p3"))
    }

    /// Review of 1.0.4 lane B: a read again from the start that lands while the search is on its way replaced the
    /// list, and the search ended for good. It goes on from the list read again, and reaches the comment.
    @Test
    func aReadAgainMidSearchLetsTheSearchGoOn() async throws {
        let comments = (1...4).map(Self.pagedComment)
        let pageTwo = FeedReadGate()
        service.commentsPostIDCursorLimitClosure = { _, cursor, _ in
            switch cursor {
            case nil: return .success(FeedCommentPage(items: [comments[0]], nextCursor: "p2"))
            case "p2":
                await pageTwo.wait()
                return .success(FeedCommentPage(items: [comments[1]], nextCursor: "p3"))
            case "p3": return .success(FeedCommentPage(items: [comments[2]], nextCursor: "p4"))
            default: return .success(FeedCommentPage(items: [comments[3]], nextCursor: nil))
            }
        }

        let viewModel = openedAtComment(comments[3].id)
        viewModel.context.send(viewAction: .appeared)
        await feedEventually("The search never asked for page two") {
            service.commentsPostIDCursorLimitReceivedInvocations.contains { $0.cursor == "p2" }
        }
        try await engagement.store.apply([.commentAdded(postID: Self.post.id, commentID: nil)])
        await engagement.store.settle()
        #expect(service.commentsPostIDCursorLimitReceivedInvocations.count { $0.cursor == nil } == 2)
        pageTwo.open()

        await feedEventually("The search ended at the read again") { shownCommentIDs(viewModel).contains(comments[3].id) }
        #expect(shownCommentIDs(viewModel) == comments.map(\.id))
        #expect(service.commentsPostIDCursorLimitCallsCount <= FeedPostScreenViewModel.maxPagesToAFocusedComment + 1)
    }

    private func openedAtComment(_ commentID: String) -> FeedPostScreenViewModel {
        FeedPostScreenViewModel(postID: Self.post.id, post: Self.post, focusedCommentID: commentID, feedService: service,
                                engagement: engagement,
                                clientProxy: clientProxy, mediaProvider: MediaProviderMock(.init()), userIndicatorController: indicators)
    }

    /// The n-th comment of a long thread; ids sort by n, as UUIDv7 ids sort by time.
    private static func pagedComment(_ index: Int) -> FeedComment {
        FeedPreviewData.comment(id: String(format: "01933f2b-0000-7000-8000-000000000%03x", 0x100 + index), author: FeedPreviewData.bob,
                                minutesAgo: 60 - index, text: "Comment \(index)")
    }

    // MARK: - Like

    @Test
    func aLikeShowsAtOnceAndTakesTheServersCount() async throws {
        let viewModel = try await loadedViewModel()
        var duringRequest: FeedPost?
        service.setLikedPostIDClosure = { _, _ in
            duringRequest = viewModel.context.viewState.post
            return .success(FeedLikes(likes: 9, liked: true))
        }

        let settled = deferFulfillment(viewModel.context.observe(\.viewState.post)) { $0?.counts.likes == 9 }
        viewModel.context.send(viewAction: .card(.like))
        try await settled.fulfill()

        #expect(duringRequest?.viewer.liked == true)
        #expect(duringRequest?.counts.likes == 5)
        #expect(try post(of: viewModel).viewer.liked)
        #expect(service.setLikedPostIDReceivedArguments?.liked == true)
    }

    /// A failure is not an answer: a refused like never stays liked.
    @Test
    func aRefusedLikeIsRolledBack() async throws {
        let viewModel = try await loadedViewModel()
        var likedDuringRequest = false
        service.setLikedPostIDClosure = { _, _ in
            likedDuringRequest = viewModel.context.viewState.post?.viewer.liked == true
            return .failure(.rateLimited(retryAfterSeconds: 30))
        }

        let rolledBack = deferFulfillment(viewModel.context.observe(\.viewState.post)) { post in
            service.setLikedPostIDCallsCount == 1 && post?.viewer.liked == false && post?.counts.likes == 4
        }
        viewModel.context.send(viewAction: .card(.like))
        try await rolledBack.fulfill()

        #expect(likedDuringRequest)

        #expect(indicators.submitIndicatorDelayReceivedArguments?.indicator.title == UntranslatedL10n.screenFeedLikeRateLimited)
    }

    @Test
    func aSecondTapWaitsForTheFirstAnswer() async throws {
        let viewModel = try await loadedViewModel()
        var calls = 0
        service.setLikedPostIDClosure = { liked, _ in
            calls += 1
            if calls == 1 {
                viewModel.context.send(viewAction: .card(.like))
            }
            return .success(FeedLikes(likes: liked ? 9 : 4, liked: liked))
        }

        let settled = deferFulfillment(viewModel.context.observe(\.viewState.post)) { $0?.counts.likes == 9 && $0?.viewer.liked == true }
        viewModel.context.send(viewAction: .card(.like))
        try await settled.fulfill()
        // A second tap that was not held back would have run by now.
        try await Task.sleep(for: .milliseconds(100))

        #expect(calls == 1)
    }

    // MARK: - Comments

    @Test
    func commentsReadOldestFirstWithTheirReply() async throws {
        let viewModel = try await loadedViewModel()

        #expect(viewModel.context.viewState.visibleComments.map(\.id) == [Self.first.id, Self.second.id])
        #expect(viewModel.context.viewState.visibleComments[1].comment.replyTo?.id == Self.first.id)
        #expect(service.commentsPostIDCursorLimitReceivedArguments?.cursor == nil)
    }

    @Test
    func commentsTheAuthorTurnedOffAreNotReadForAnyoneElse() async throws {
        service.postIdReturnValue = .success(Self.post.withCommentsEnabled(false))

        let viewModel = try await loadedViewModel()

        #expect(viewModel.context.viewState.commentsState == .off)
        #expect(!viewModel.context.viewState.canComment)
        #expect(!service.commentsPostIDCursorLimitCalled)
    }

    @Test
    func theAuthorStillSeesCommentsTheyTurnedOff() async throws {
        service.postIdReturnValue = .success(Self.ownPost.withCommentsEnabled(false))

        let viewModel = try await loadedViewModel()

        #expect(viewModel.context.viewState.visibleComments.count == 2)
        #expect(!viewModel.context.viewState.canComment)
    }

    /// Only the feed's own 404 is "not available"; any other failure is a Retry.
    @Test(arguments: [(FeedError.notFound, FeedCommentsState.notAvailable), (.server(status: 404), .failed), (.transport, .failed)])
    func aFailedReadOfTheCommentsSaysWhich(error: FeedError, expected: FeedCommentsState) async throws {
        service.commentsPostIDCursorLimitReturnValue = .failure(error)

        let viewModel = try await loadedViewModel()

        #expect(viewModel.context.viewState.commentsState == expected)
    }

    /// An empty page with a cursor is not the end: reading goes on.
    @Test
    func anEmptyPageWithACursorReadsOn() async throws {
        var pages = [FeedCommentPage(items: [], nextCursor: "c1"), FeedCommentPage(items: [Self.first], nextCursor: nil)]
        service.commentsPostIDCursorLimitClosure = { _, _, _ in .success(pages.removeFirst()) }

        let viewModel = try await loadedViewModel()

        #expect(viewModel.context.viewState.visibleComments.map(\.id) == [Self.first.id])
        #expect(service.commentsPostIDCursorLimitReceivedInvocations.map(\.cursor) == [nil, "c1"])
    }

    /// Decision 289: the comment shows at once as sending, and the server's copy replaces it.
    @Test
    func aSentCommentShowsAtOnceAndTheServersCopyReplacesIt() async throws {
        let viewModel = try await loadedViewModel()
        let sent = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000009", author: FeedPreviewData.ann, minutesAgo: 0,
                                           text: "Nice", isAuthor: true)
        var duringRequest: [FeedCommentItem] = []
        var fieldDuringRequest = "unread"
        service.createCommentPostIDTextReplyToIdempotencyKeyClosure = { _, _, _, _ in
            duringRequest = viewModel.context.viewState.pendingComments
            fieldDuringRequest = viewModel.context.commentText
            return .success(sent)
        }

        viewModel.context.commentText = "Nice"
        await viewModel.sendComment()

        #expect(duringRequest.map(\.comment.text) == ["Nice"])
        #expect(duringRequest.first?.delivery == .sending)
        #expect(duringRequest.first?.pendingKey == service.createCommentPostIDTextReplyToIdempotencyKeyReceivedArguments?.idempotencyKey)
        #expect(fieldDuringRequest.isEmpty)
        #expect(viewModel.context.viewState.pendingComments.isEmpty)
        #expect(viewModel.context.viewState.visibleComments.last?.id == sent.id)
        #expect(try post(of: viewModel).counts.comments == 3)
    }

    /// 1.0.5: one comment begun per post, with the one it answers, for both screens of a post open twice. Sent from the upper,
    /// it isn't left on the lower, to be sent again.
    @Test
    func aCommentBegunIsOneForAPostOpenTwice() async throws {
        let lower = try await loadedViewModel()
        lower.reply(to: Self.first.id)
        lower.context.commentText = "Nice"
        lower.context.send(viewAction: .unsentCommentChanged)
        lower.context.send(viewAction: .disappeared)

        let upper = try await loadedViewModel()
        #expect(upper.context.commentText == "Nice")
        #expect(upper.context.viewState.replyingTo?.id == Self.first.id)
        #expect(upper.context.viewState.focusCommentFieldRequest == 0, "A comment that comes back doesn't open the keyboard")

        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .success(FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000009",
                                                                                                           author: FeedPreviewData.ann, minutesAgo: 0,
                                                                                                           text: "Nice", isAuthor: true))
        await upper.sendComment()
        #expect(service.createCommentPostIDTextReplyToIdempotencyKeyReceivedArguments?.replyTo == Self.first.id)

        // The lower page's copy changes while it lies under the upper: what was sent doesn't come back.
        lower.context.send(viewAction: .cancelReply)
        lower.context.send(viewAction: .unsentCommentChanged)
        #expect(engagement.store.unsentComment(on: Self.post.id).isEmpty)
        #expect(lower.context.commentText.isEmpty)
        lower.context.send(viewAction: .appeared)
        #expect(lower.context.commentText.isEmpty)
        #expect(lower.context.viewState.replyingTo == nil)
        #expect(try await loadedViewModel().context.commentText.isEmpty)
    }

    /// The person's own delete of the comment answered may end while the page is covered: back on it, the page keeps its text
    /// and doesn't answer that comment again.
    @Test
    func aPageShownAgainKeepsWhatChangedOnItMeanwhile() async throws {
        let viewModel = try await loadedViewModel()
        viewModel.reply(to: Self.first.id)
        viewModel.context.commentText = "Nice"
        viewModel.context.send(viewAction: .unsentCommentChanged)
        viewModel.context.send(viewAction: .disappeared)

        service.deleteCommentIdReturnValue = .success(())
        await viewModel.deleteComment(Self.first.id)
        viewModel.context.send(viewAction: .appeared)
        #expect(viewModel.context.viewState.replyingTo == nil)
        #expect(viewModel.context.commentText == "Nice")
        #expect(engagement.store.unsentComment(on: Self.post.id) == FeedUnsentComment(text: "Nice", replyingTo: nil))
    }

    /// Text taken back out of the field is no comment begun, and a deleted post keeps none.
    @Test
    func aCommentBegunGoesWithItsTextAndItsPost() async throws {
        let viewModel = try await loadedViewModel()
        viewModel.context.commentText = "Nice"
        viewModel.context.send(viewAction: .unsentCommentChanged)
        #expect(!engagement.store.unsentComment(on: Self.post.id).isEmpty)
        viewModel.context.commentText = ""
        viewModel.context.send(viewAction: .unsentCommentChanged)
        #expect(engagement.store.unsentComment(on: Self.post.id).isEmpty)

        viewModel.context.commentText = "Nice"
        viewModel.context.send(viewAction: .unsentCommentChanged)
        engagement.store.removePost(Self.post.id)
        #expect(engagement.store.unsentComment(on: Self.post.id).isEmpty)
    }

    /// A failure is not an answer: a refused comment stays with Retry, which sends the same text with the same key.
    @Test
    func aRefusedCommentStaysWithRetryUnderItsKey() async throws {
        let viewModel = try await loadedViewModel()
        // A refusal the server answered: nothing was made.
        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .failure(.rateLimited(retryAfterSeconds: 30))

        viewModel.context.commentText = "Nice"
        await viewModel.sendComment()
        let pending = try #require(viewModel.context.viewState.pendingComments.first)
        #expect(pending.delivery == .failed(.rateLimited(retryAfterSeconds: 30)))
        #expect(pending.comment.text == "Nice")
        #expect(viewModel.context.viewState.visibleComments.count == 2)
        #expect(viewModel.context.alertInfo?.id == .commentRefused)
        #expect(try post(of: viewModel).counts.comments == 2)

        let made = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000009", author: FeedPreviewData.ann, minutesAgo: 0,
                                           text: "Nice", isAuthor: true)
        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .success(made)
        try await viewModel.retryComment(#require(pending.pendingKey))

        let invocations = service.createCommentPostIDTextReplyToIdempotencyKeyReceivedInvocations
        #expect(invocations.count == 2)
        #expect(invocations[0].idempotencyKey == invocations[1].idempotencyKey)
        #expect(invocations[1].text == "Nice")
        #expect(viewModel.context.viewState.pendingComments.isEmpty)
        #expect(viewModel.context.viewState.visibleComments.last?.id == made.id)
    }

    /// No answer: no alert, the comment says "Couldn't send" with Retry; Discard drops it.
    @Test(arguments: [FeedError.transport, .server(status: 502)])
    func aLostAnswerStaysWithRetryAndCanBeDiscarded(error: FeedError) async throws {
        let viewModel = try await loadedViewModel()
        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .failure(error)

        viewModel.context.commentText = "Nice"
        await viewModel.sendComment()

        let pending = try #require(viewModel.context.viewState.pendingComments.first)
        #expect(pending.delivery == .failed(error))
        #expect(viewModel.context.alertInfo == nil)

        try viewModel.context.send(viewAction: .discardComment(#require(pending.pendingKey)))
        #expect(viewModel.context.viewState.pendingComments.isEmpty)
        #expect(service.createCommentPostIDTextReplyToIdempotencyKeyCallsCount == 1)
    }

    /// Each comment sent has a key of its own.
    @Test
    func anotherCommentIsAnotherKey() async throws {
        let viewModel = try await loadedViewModel()
        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .failure(.transport)

        viewModel.context.commentText = "Nice"
        await viewModel.sendComment()
        viewModel.context.commentText = "Nice"
        await viewModel.sendComment()

        let keys = service.createCommentPostIDTextReplyToIdempotencyKeyReceivedInvocations.map(\.idempotencyKey)
        #expect(keys.count == 2)
        #expect(keys[0] != keys[1])
        #expect(viewModel.context.viewState.pendingComments.count == 2)
    }

    /// Somebody else deletes the comment answered while the reply waits. The list read again doesn't show it, which alone says
    /// nothing; the server's refusal does, and gives the text back without the reply.
    @Test
    func aReplyToACommentSomebodyDeletedGivesItsTextBack() async throws {
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .reply(commentID: Self.first.id))
        viewModel.context.commentText = "Agreed"
        service.commentsPostIDCursorLimitReturnValue = .success(FeedCommentPage(items: [Self.second], nextCursor: nil))
        _ = await viewModel.readCommentsAgain()
        #expect(viewModel.context.viewState.replyingTo?.id == Self.first.id)

        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .failure(.unprocessable)
        await viewModel.sendComment()
        #expect(service.createCommentPostIDTextReplyToIdempotencyKeyReceivedArguments?.replyTo == Self.first.id)
        #expect(viewModel.context.alertInfo?.title == UntranslatedL10n.screenFeedCommentErrorReplyGoneTitle)
        #expect(viewModel.context.viewState.pendingComments.isEmpty)
        #expect(viewModel.context.commentText == "Agreed")
        #expect(viewModel.context.viewState.replyingTo == nil)
        #expect(engagement.store.unsentComment(on: Self.post.id) == FeedUnsentComment(text: "Agreed"))
    }

    /// With another comment begun meanwhile the text stays in its row, and Retry sends it without the reply.
    @Test
    func aReplyToAGoneCommentLeavesACommentBegunMeanwhile() async throws {
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .reply(commentID: Self.first.id))
        viewModel.context.commentText = "Agreed"
        service.createCommentPostIDTextReplyToIdempotencyKeyClosure = { [weak viewModel] _, _, _, _ in
            viewModel?.context.commentText = "Something else"
            return .failure(.unprocessable)
        }
        await viewModel.sendComment()
        #expect(viewModel.context.commentText == "Something else")
        let pending = try #require(viewModel.context.viewState.pendingComments.first)
        #expect(pending.comment.text == "Agreed")
        #expect(pending.comment.replyTo == nil)

        let key = try #require(pending.pendingKey)
        await viewModel.retryComment(key)
        #expect(service.createCommentPostIDTextReplyToIdempotencyKeyReceivedArguments?.text == "Agreed")
        #expect(service.createCommentPostIDTextReplyToIdempotencyKeyReceivedArguments?.replyTo == nil)
    }

    @Test
    func theDailyCapIsNamedFromTheStanding() async throws {
        let viewModel = try await loadedViewModel()
        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .failure(.rateLimited(retryAfterSeconds: 20000))
        service.standingReturnValue = .success(FeedStanding(rulesVersion: FeedRules.version, rulesAccepted: true,
                                                            postsPerDay: 20, postsToday: 0, suspendedUntil: nil,
                                                            commentsPerDay: 20, commentsToday: 20))

        viewModel.context.commentText = "One more"
        await viewModel.sendComment()

        #expect(viewModel.context.alertInfo?.message == UntranslatedL10n.screenFeedCommentDailyCapNotice(20))
        #expect(viewModel.context.viewState.commentCapNotice == UntranslatedL10n.screenFeedCommentDailyCapNotice(20))
    }

    /// The first comment of someone who never posted meets the rules; agreeing sends the same comment with the same key.
    @Test
    func theRulesComeFirstAndAgreeingSendsTheSameComment() async throws {
        let viewModel = try await loadedViewModel()
        let sent = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000009", author: FeedPreviewData.ann, minutesAgo: 0,
                                           text: "Hello", isAuthor: true)
        var answers: [Result<FeedComment, FeedError>] = [.failure(.rulesNotAccepted(currentVersion: FeedRules.version)), .success(sent)]
        service.createCommentPostIDTextReplyToIdempotencyKeyClosure = { _, _, _, _ in answers.removeFirst() }
        service.acceptRulesVersionReturnValue = .success(FeedStanding(rulesVersion: FeedRules.version, rulesAccepted: true,
                                                                      postsPerDay: nil, postsToday: 0, suspendedUntil: nil))

        viewModel.context.commentText = "Hello"
        await viewModel.sendComment()
        #expect(viewModel.context.isPresentingRules)
        #expect(viewModel.context.alertInfo == nil)

        await viewModel.acceptRules()

        let keys = service.createCommentPostIDTextReplyToIdempotencyKeyReceivedInvocations.map(\.idempotencyKey)
        #expect(keys.count == 2)
        #expect(keys[0] == keys[1])
        #expect(!viewModel.context.isPresentingRules)
        #expect(viewModel.context.viewState.visibleComments.last?.id == sent.id)
    }

    /// `2026-10-27` is a server from before the app's rules: an update would change nothing.
    @Test("An agree the server refuses without naming newer rules says posting is paused and keeps the comment for Retry",
          arguments: [String?.none, "2026-10-27", FeedRules.version])
    func refusedAgreeWithoutNewerRules(serverVersion: String?) async throws {
        let viewModel = try await loadedViewModel()
        let refusal = FeedError.rulesNotAccepted(currentVersion: serverVersion)
        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .failure(refusal)
        service.acceptRulesVersionReturnValue = .failure(refusal)
        viewModel.context.commentText = "Hello"
        await viewModel.sendComment()
        #expect(viewModel.context.isPresentingRules)

        await viewModel.acceptRules()
        #expect(service.acceptRulesVersionReceivedVersion == "2026-12-20")
        #expect(!viewModel.context.isPresentingRules)
        #expect(viewModel.context.alertInfo == nil, "An alert set while the sheet closes is dropped")
        viewModel.context.send(viewAction: .rulesSheetDismissed)

        #expect(viewModel.context.alertInfo?.id == .postingPaused)
        #expect(viewModel.context.alertInfo?.title == UntranslatedL10n.screenFeedComposerErrorReadOnlyTitle)
        #expect(viewModel.context.alertInfo?.message == UntranslatedL10n.screenFeedCommentReadOnlyMessage)
        let pending = try #require(viewModel.context.viewState.pendingComments.first)
        #expect(pending.comment.text == "Hello")
        #expect(pending.delivery == .failed(refusal))

        let sent = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000009", author: FeedPreviewData.ann, minutesAgo: 0,
                                           text: "Hello", isAuthor: true)
        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .success(sent)
        try await viewModel.retryComment(#require(pending.pendingKey))
        let invocations = service.createCommentPostIDTextReplyToIdempotencyKeyReceivedInvocations
        #expect(invocations.map(\.text) == ["Hello", "Hello"])
        #expect(Set(invocations.map(\.idempotencyKey)).count == 1)
        #expect(viewModel.context.viewState.pendingComments.isEmpty)
    }

    @Test("An agree the server refuses with newer rules asks for an update and keeps the comment")
    func refusedAgreeWithNewerRules() async throws {
        let viewModel = try await loadedViewModel()
        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .failure(.rulesNotAccepted(currentVersion: FeedRules.version))
        service.acceptRulesVersionReturnValue = .failure(.rulesNotAccepted(currentVersion: "2099-01-01"))
        viewModel.context.commentText = "Hello"
        await viewModel.sendComment()

        await viewModel.acceptRules()
        viewModel.context.send(viewAction: .rulesSheetDismissed)

        #expect(viewModel.context.alertInfo?.id == .updateRequired)
        #expect(viewModel.context.viewState.pendingComments.first?.comment.text == "Hello")
    }

    @Test
    func aHeldCommentShowsToItsAuthorWithoutCounting() async throws {
        let viewModel = try await loadedViewModel()
        let held = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000009", author: FeedPreviewData.ann, minutesAgo: 0,
                                           text: "Hmm", state: .held, isAuthor: true)
        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .success(held)

        viewModel.context.commentText = "Hmm"
        await viewModel.sendComment()

        #expect(viewModel.context.viewState.visibleComments.last?.authorLabel == UntranslatedL10n.screenFeedPostHeldLabel)
        #expect(try post(of: viewModel).counts.comments == 2)
    }

    // MARK: - Delete a comment

    @Test
    func aCommentLeavesOnlyOnceTheServerDeletedIt() async throws {
        let viewModel = try await loadedViewModel()
        service.deleteCommentIdReturnValue = .failure(.server(status: 404))

        await viewModel.deleteComment(Self.second.id)
        #expect(viewModel.context.viewState.visibleComments.count == 2)
        #expect(viewModel.context.alertInfo?.id == .deleteCommentFailed)

        service.deleteCommentIdReturnValue = .success(())
        await viewModel.deleteComment(Self.first.id)
        #expect(viewModel.context.viewState.visibleComments.map(\.id) == [Self.second.id])
        #expect(viewModel.context.viewState.visibleComments[0].comment.replyTo == nil, "A reply loses its \"replying to\"")
        #expect(try post(of: viewModel).counts.comments == 1)
    }

    @Test
    func onlyADeletableCommentAsksToBeDeleted() async throws {
        let viewModel = try await loadedViewModel()

        viewModel.context.send(viewAction: .deleteComment(commentID: Self.first.id))
        #expect(viewModel.context.alertInfo == nil)

        viewModel.context.send(viewAction: .deleteComment(commentID: Self.second.id))
        #expect(viewModel.context.alertInfo?.id == .confirmDeleteComment(commentID: Self.second.id))
    }

    // MARK: - The author's switch, hide

    @Test
    func theCommentSwitchChangesOnlyWhenTheServerDid() async throws {
        service.postIdReturnValue = .success(Self.ownPost)
        let viewModel = try await loadedViewModel()
        #expect(viewModel.context.viewState.canToggleComments)

        service.setCommentsEnabledPostIDReturnValue = .failure(.transport)
        viewModel.context.send(viewAction: .setCommentsEnabled(false))
        let failed = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0?.id == .actionFailed }
        try await failed.fulfill()
        #expect(try post(of: viewModel).commentsEnabled)

        service.setCommentsEnabledPostIDReturnValue = .success(Self.ownPost.withCommentsEnabled(false))
        let off = deferFulfillment(viewModel.context.observe(\.viewState.post)) { $0?.commentsEnabled == false }
        viewModel.context.send(viewAction: .setCommentsEnabled(false))
        try await off.fulfill()
        #expect(service.setCommentsEnabledPostIDReceivedArguments?.enabled == false)
        #expect(viewModel.context.viewState.visibleComments.count == 2, "The author keeps seeing them")
    }

    /// `feed.post_updated` from the sync stream: the shown post is read again, and comments turned off leave.
    @Test
    func commentsTurnedOffElsewhereLeaveTheScreen() async throws {
        let viewModel = try await loadedViewModel()
        viewModel.context.send(viewAction: .appeared)
        service.postIdReturnValue = .success(Self.post.withCommentsEnabled(false))

        let off = deferFulfillment(viewModel.context.observe(\.viewState.commentsState)) { $0 == .off }
        try await engagement.store.apply([.postUpdated(postID: Self.post.id)])
        try await off.fulfill()

        #expect(!viewModel.context.viewState.canComment)
        #expect(service.postIdCallsCount == 2)
    }

    /// A post gone for the person (`feed.post_state` → gone) is "not available" where it is open.
    @Test
    func aPostGoneWhileOpenIsNotAvailable() async throws {
        let viewModel = try await loadedViewModel()

        let gone = deferFulfillment(viewModel.context.observe(\.viewState.visibleLoadState)) { $0 == .notAvailable }
        try await engagement.store.apply([.postState(postID: Self.post.id, state: .other("gone"))])
        try await gone.fulfill()
    }

    @Test
    func aPostIsHiddenOnlyOnceTheServerHidIt() async throws {
        let viewModel = try await loadedViewModel()
        #expect(viewModel.context.viewState.canHide)

        service.setHiddenPostIDReturnValue = .failure(.transport)
        await viewModel.hide()
        #expect(!viewModel.context.viewState.isHidden)

        service.setHiddenPostIDReturnValue = .success(())
        await viewModel.hide()
        #expect(viewModel.context.viewState.isHidden)
        #expect(!viewModel.context.viewState.canHide)
        #expect(service.setHiddenPostIDReceivedArguments?.hidden == true)
    }

    @Test
    func onlyOthersHideAndAHiddenPostCanComeBack() async throws {
        service.postIdReturnValue = .success(Self.ownPost)
        var viewModel = try await loadedViewModel()
        #expect(!viewModel.context.viewState.canHide)

        var hidden = Self.post
        hidden.viewer.hidden = true
        service.postIdReturnValue = .success(hidden)
        viewModel = try await loadedViewModel()
        #expect(viewModel.context.viewState.isHidden)
        #expect(!viewModel.context.viewState.canHide)

        service.setHiddenPostIDReturnValue = .success(())
        let shown = deferFulfillment(viewModel.context.observe(\.viewState.post)) { $0?.viewer.hidden == false }
        viewModel.context.send(viewAction: .unhide)
        try await shown.fulfill()
        #expect(service.setHiddenPostIDReceivedArguments?.hidden == false)
    }

    // MARK: - Share

    /// Decision 267: a sensitive post is shared only after "Show".
    @Test
    func aSensitivePostIsSharedOnlyOnceShown() async throws {
        service.postIdReturnValue = .success(FeedPreviewData.sensitivePost)
        let viewModel = try await loadedViewModel()
        var shared = 0
        let cancellable = viewModel.actionsPublisher.sink { if case .share = $0 { shared += 1 } }
        defer { cancellable.cancel() }

        viewModel.context.send(viewAction: .card(.share))
        #expect(shared == 0)

        viewModel.context.send(viewAction: .card(.reveal))
        viewModel.context.send(viewAction: .card(.share))
        #expect(shared == 1)
    }

    // MARK: - Sensitive (decision 265)

    @Test
    func aSensitiveCommentsTextIsNotReadUntilShown() {
        let item = FeedCommentItem(comment: FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000003", author: FeedPreviewData.bob,
                                                                    minutesAgo: 1, text: "Secret words", isSensitive: true))

        #expect(!item.accessibilityLabel(isRevealed: false).contains("Secret words"))
        #expect(item.accessibilityLabel(isRevealed: true).contains("Secret words"))
    }

    @Test
    func aCommentStateNewerThanTheAppIsNotAvailable() {
        let item = FeedCommentItem(comment: FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000003", author: FeedPreviewData.bob,
                                                                    minutesAgo: 1, text: "x", state: .other("archived")))

        #expect(!item.isAvailable)
        #expect(item.accessibilityLabel(isRevealed: true) == UntranslatedL10n.screenFeedCommentNotAvailable)
    }

    // MARK: - Refusals are not the connection (L-b)

    /// Only "no answer" blames the connection; a server's refusal of a comment says what it refused.
    @Test(arguments: [(FeedError.temporarilyUnavailable(retryAfterSeconds: 5), UntranslatedL10n.screenFeedCommentErrorTryShortlyMessage),
                      (.forbidden, UntranslatedL10n.screenFeedCommentErrorAccountRestrictedMessage),
                      (.server(status: 500), UntranslatedL10n.screenFeedCommentErrorServerMessage),
                      (.server(status: 400), UntranslatedL10n.screenFeedCommentErrorServerMessage),
                      (.transport, UntranslatedL10n.screenFeedCommentErrorGenericMessage)])
    func aRefusedCommentIsNotBlamedOnTheConnection(error: FeedError, message: String) {
        #expect(FeedPostScreenViewModel.commentMessage(for: error).message == message)
    }

    @Test(arguments: [(FeedError.transport, UntranslatedL10n.screenFeedCommentDeleteFailedMessage),
                      (.unavailable, UntranslatedL10n.screenFeedCommentDeleteFailedUnavailableMessage),
                      (.rateLimited(retryAfterSeconds: 10), UntranslatedL10n.screenFeedCommentDeleteFailedTryShortlyMessage),
                      (.temporarilyUnavailable(retryAfterSeconds: nil), UntranslatedL10n.screenFeedCommentDeleteFailedTryShortlyMessage),
                      (.forbidden, UntranslatedL10n.screenFeedCommentDeleteFailedAccountRestrictedMessage),
                      (.server(status: 500), UntranslatedL10n.screenFeedCommentDeleteFailedServerMessage)])
    func aFailedCommentDeleteSaysWhy(error: FeedError, message: String) async throws {
        service.deleteCommentIdReturnValue = .failure(error)
        let viewModel = try await loadedViewModel()

        await viewModel.deleteComment(Self.second.id)

        #expect(viewModel.context.alertInfo?.message == message)
    }

    /// An unhide, the comment switch and a report share one message per refusal.
    @Test(arguments: [(FeedError.transport, UntranslatedL10n.screenFeedActionFailedMessage),
                      (.unavailable, UntranslatedL10n.screenFeedActionFailedUnavailableMessage),
                      (.rateLimited(retryAfterSeconds: nil), UntranslatedL10n.screenFeedActionFailedTryShortlyMessage),
                      (.temporarilyUnavailable(retryAfterSeconds: 3), UntranslatedL10n.screenFeedActionFailedTryShortlyMessage),
                      (.forbidden, UntranslatedL10n.screenFeedActionFailedAccountRestrictedMessage),
                      (.server(status: 502), UntranslatedL10n.screenFeedActionFailedServerMessage)])
    func aRefusedActionSaysWhy(error: FeedError, message: String) {
        #expect(error.actionFailedMessage == message)
    }

    @Test
    func aRefusedReportIsNotBlamedOnTheConnection() {
        let alert = FeedReportScreenViewModel.alert(for: .server(status: 500)) { }
        #expect(alert.message == UntranslatedL10n.screenFeedActionFailedServerMessage)
    }
}
