//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: feed (decision 289, contract § 5 Feed and § 7). The
// session's store: each kind of the sync stream either sets a value or marks
// a post or a list stale; what is stale and shown is read again once,
// coalesced, and what is off screen when it shows again; a like on its way
// keeps what the app shows; and what the person sends shows at once.
//

import Foundation
@testable import Spiral
import Testing

@MainActor
@Suite(.streamedStores)
struct FeedStoreTests {
    private let service = FeedServiceMock()
    private let store: FeedStore
    private let owner = NSObject()
    private let post = FeedPreviewData.textPost
    private let mine = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000701", author: FeedPreviewData.ann, minutesAgo: 2,
                                            text: "Mine", isAuthor: true)

    init() async throws {
        store = try await FeedStore.streamed(feedService: service, currentUserID: "@me:spiral.md")
        service.activityCursorLimitReturnValue = .success(FeedActivityPage(items: [], nextCursor: nil, unread: 0))
        service.noticesCursorLimitLanguageReturnValue = .success(FeedNoticePage(items: [], nextCursor: nil, unread: 0))
        service.draftReturnValue = nil
        store.upsert([post, mine])
        store.setList(.latest, FeedStoreList(ids: [post.id, mine.id], nextCursor: nil))
        store.setList(.author(userID: post.author.userID), FeedStoreList(ids: [post.id], nextCursor: nil))
        store.setList(.ownPosts, FeedStoreList(ids: [mine.id], nextCursor: nil))
    }

    // MARK: - Values

    @Test
    func countsAreSetAndALikeOnItsWayKeepsWhatTheAppShows() async throws {
        try await store.apply([.counts(postID: post.id, counts: FeedCounts(likes: 4, comments: 2, shares: 1))])
        #expect(store.post(post.id)?.counts == FeedCounts(likes: 4, comments: 2, shares: 1))

        #expect(store.beginLike(postID: post.id))
        #expect(!store.beginLike(postID: post.id), "One like per post on its way")
        store.setLikes(FeedLikes(likes: 5, liked: true), postID: post.id)
        try await store.apply([.counts(postID: post.id, counts: FeedCounts(likes: 4, comments: 3, shares: 1)),
                     .viewerLike(postID: post.id, liked: false)])
        #expect(store.post(post.id)?.counts == FeedCounts(likes: 5, comments: 3, shares: 1))
        #expect(store.post(post.id)?.viewer.liked == true)
        store.endLike(postID: post.id, .refused(rollback: FeedLikes(likes: 4, liked: false)))

        try await store.apply([.viewerLike(postID: post.id, liked: true)])
        #expect(store.post(post.id)?.viewer.liked == true, "The person's like from another device")
    }

    /// A read answering while a like is on its way does not undo what the app shows.
    @Test
    func aReadDuringALikeKeepsTheLike() {
        _ = store.beginLike(postID: post.id)
        store.setLikes(FeedLikes(likes: 1, liked: true), postID: post.id)
        store.upsert([post.withCounts(comments: 9)])

        #expect(store.post(post.id)?.viewer.liked == true)
        #expect(store.post(post.id)?.counts.likes == 1)
        #expect(store.post(post.id)?.counts.comments == 9)
    }

    /// Liked here, then unliked on another device: both frames land before
    /// the like's answer, which is older than them and does not undo them.
    @Test
    func aLikesAnswerDoesNotUndoWhatTheStreamSaidMeanwhile() async throws {
        store.upsert([post.settingLike(false, likes: 2)])
        service.setLikedPostIDClosure = { [store, post] _, _ in
            // Sent, not settled: the read being settled is this one.
            try? await store.send([.viewerLike(postID: post.id, liked: true), .counts(postID: post.id, counts: FeedCounts(likes: 3, comments: 0, shares: 0)),
                             .viewerLike(postID: post.id, liked: false), .counts(postID: post.id, counts: FeedCounts(likes: 2, comments: 0, shares: 0))])
            return .success(FeedLikes(likes: 3, liked: true))
        }

        await engagement().toggleLike(post)
        #expect(store.post(post.id)?.viewer.liked == false)
        #expect(store.post(post.id)?.counts.likes == 2)

        // A page asked for before the frames keeps neither the answer nor its own copy.
        store.upsert([post.settingLike(true, likes: 3)])
        #expect(store.post(post.id)?.viewer.liked == false)
        #expect(store.post(post.id)?.counts.likes == 2)
    }

    /// review M1: a read of the post alone answering during the like ends the
    /// record but not what the stream said of the like since it began.
    @Test
    func aSingleReadDuringALikeKeepsWhatTheStreamSaidOfIt() async throws {
        store.upsert([post.settingLike(false, likes: 2)])
        store.show(postID: post.id, by: owner)
        service.postIdReturnValue = .success(post.settingLike(false, likes: 2).withCounts(comments: 5))
        service.setLikedPostIDClosure = { [store, post] _, _ in
            // Sent, not settled: the read being settled is this one.
            try? await store.send([.viewerLike(postID: post.id, liked: true), .counts(postID: post.id, counts: FeedCounts(likes: 3, comments: 0, shares: 0)),
                             .viewerLike(postID: post.id, liked: false), .counts(postID: post.id, counts: FeedCounts(likes: 2, comments: 0, shares: 0)),
                             .postUpdated(postID: post.id)])
            await store.settle()
            return .success(FeedLikes(likes: 3, liked: true))
        }

        await engagement().toggleLike(post)
        #expect(store.post(post.id)?.viewer.liked == false)
        #expect(store.post(post.id)?.counts.likes == 2)
        #expect(store.post(post.id)?.counts.comments == 5, "The rest is the read's")

        store.upsert([post.settingLike(true, likes: 3)])
        #expect(store.post(post.id)?.viewer.liked == false)
        #expect(store.post(post.id)?.counts.likes == 2)
    }

    /// review L4: a like that timed out after the server made it; its frames
    /// came during the like and show, and the rollback records nothing.
    @Test
    func aRefusedLikeShowsWhatTheStreamSaidMeanwhile() async throws {
        store.upsert([post.settingLike(false, likes: 2)])
        service.setLikedPostIDClosure = { [store, post] _, _ in
            // Sent, not settled: the read being settled is this one.
            try? await store.send([.viewerLike(postID: post.id, liked: true), .counts(postID: post.id, counts: FeedCounts(likes: 3, comments: 0, shares: 0))])
            return .failure(.transport)
        }

        await engagement().toggleLike(post)

        #expect(store.post(post.id)?.viewer.liked == true)
        #expect(store.post(post.id)?.counts.likes == 3)
    }

    /// With nothing newer from the stream, the answer is the word: a page read in flight does not undo it.
    @Test
    func aLikesAnswerOutlivesAPageReadInFlight() async throws {
        store.upsert([post.settingLike(false, likes: 2)])
        try await store.apply([.counts(postID: post.id, counts: FeedCounts(likes: 2, comments: 0, shares: 0))])
        service.setLikedPostIDReturnValue = .success(FeedLikes(likes: 3, liked: true))

        await engagement().toggleLike(post)
        store.upsert([post.settingLike(false, likes: 2)])

        #expect(store.post(post.id)?.viewer.liked == true)
        #expect(store.post(post.id)?.counts.likes == 3)
    }

    /// A refused like rolls back what the app guessed and records nothing: a later read is the word.
    @Test
    func aRefusedLikeRecordsNothing() async {
        store.upsert([post.settingLike(false, likes: 2)])
        service.setLikedPostIDReturnValue = .failure(.transport)

        await engagement().toggleLike(post)
        #expect(store.post(post.id)?.viewer.liked == false)
        #expect(store.post(post.id)?.counts.likes == 2)

        // Liked on another device; the read after it shows it.
        store.upsert([post.settingLike(true, likes: 3)])
        #expect(store.post(post.id)?.viewer.liked == true)
        #expect(store.post(post.id)?.counts.likes == 3)
    }

    /// review H1: a page asked for before the stream's change answers with the
    /// older copy; the change wins. A post gone, or hidden on another device,
    /// does not come back, and counts do not go backwards.
    @Test
    func aPageReadBeforeAStreamChangeDoesNotUndoIt() async throws {
        let other = FeedPreviewData.posts(1, startingAt: 7)[0]
        store.upsert([other])
        try await store.apply([.postState(postID: post.id, state: .other("gone")),
                     .hidden(postID: other.id),
                     .counts(postID: mine.id, counts: FeedCounts(likes: 5, comments: 4, shares: 3))])

        // The page that was in flight: every post as it was before.
        store.upsert([post, other, mine.withCounts(likes: 1, comments: 1, shares: 0)])
        store.setList(.latest, FeedStoreList(ids: [post.id, other.id, mine.id], nextCursor: nil))
        store.setList(.ownPosts, FeedStoreList(ids: [mine.id, post.id], nextCursor: nil))

        #expect(store.list(.latest)?.ids == [mine.id])
        #expect(store.list(.ownPosts)?.ids == [mine.id])
        #expect(store.post(post.id)?.state == .other("gone"))
        #expect(store.post(other.id)?.viewer.hidden == true)
        #expect(store.post(mine.id)?.counts == FeedCounts(likes: 5, comments: 4, shares: 3))
    }

    /// A read of the post alone, asked after the change, is newer than the stream's word; so is anything after a gap.
    @Test
    func aTargetedReadOrAGapEndsWhatTheStreamSaid() async throws {
        try await store.apply([.counts(postID: post.id, counts: FeedCounts(likes: 5, comments: 0, shares: 0))])
        service.postIdReturnValue = .success(post.withCounts(likes: 6))
        store.show(postID: post.id, by: owner)
        try await store.apply([.postUpdated(postID: post.id)])
        await store.settle()
        #expect(store.post(post.id)?.counts.likes == 6)
        store.upsert([post.withCounts(likes: 7)])
        #expect(store.post(post.id)?.counts.likes == 7)

        try await store.apply([.counts(postID: mine.id, counts: FeedCounts(likes: 9, comments: 0, shares: 0))])
        try await store.markEverythingStale()
        store.upsert([mine.withCounts(likes: 2)])
        #expect(store.post(mine.id)?.counts.likes == 2)
    }

    /// A read of the post alone that started before a later change ends only what was said before it (review H-1).
    @Test(arguments: [true, false])
    func aSingleReadInFlightKeepsALaterChange(isGone: Bool) async throws {
        store.show(postID: post.id, by: owner)
        service.postIdClosure = { [store, post] _ in
            // The next frame lands while the read is on its way; the read answers with the copy from before it.
            // Sent, not settled: the read being settled is this one.
            try? await store.send([isGone ? .postState(postID: post.id, state: .other("gone"))
                        : .counts(postID: post.id, counts: FeedCounts(likes: 6, comments: 0, shares: 0))])
            return .success(post.withCounts(likes: 5))
        }
        try await store.apply([.postUpdated(postID: post.id)])
        await store.settle()

        if isGone {
            #expect(store.post(post.id)?.state == .other("gone"))
        } else {
            #expect(store.post(post.id)?.counts.likes == 6)
        }
        store.upsert([post.withCounts(likes: 5)])
        store.setList(.latest, FeedStoreList(ids: [post.id, mine.id], nextCursor: nil))
        #expect(isGone ? store.list(.latest)?.ids == [mine.id] : store.post(post.id)?.counts.likes == 6)
    }

    /// The person's own comment moves the count at once, but the stream's counts stay the word (review M-1).
    @Test
    func anOwnCommentDoesNotPinTheCount() async throws {
        try await store.apply([.counts(postID: post.id, counts: FeedCounts(likes: 0, comments: 3, shares: 0))])
        let made = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000702", author: FeedPreviewData.ann, minutesAgo: 0, text: "Hi", isAuthor: true)
        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .success(made)

        // The server's count for this comment (3) came first; the answer then adds one locally.
        await store.sendComment(postID: post.id, text: "Hi", replyTo: nil, author: FeedPreviewData.ann)
        #expect(store.post(post.id)?.counts.comments == 4)

        store.upsert([post.withCounts(comments: 2)])
        #expect(store.post(post.id)?.counts.comments == 3, "The stream's word, not the local guess pinned over it")
    }

    /// A read's 404 (a block) is not the stream's word: lifted later, the post comes back with the next read (review M-2).
    @Test
    func aPostNotFoundByAReadComesBackWhenReadAgain() async throws {
        store.show(postID: post.id, by: owner)
        service.postIdReturnValue = .failure(.notFound)
        try await store.apply([.postUpdated(postID: post.id)])
        await store.settle()
        #expect(store.list(.latest)?.ids == [mine.id])

        store.upsert([post])
        store.setList(.latest, FeedStoreList(ids: [post.id, mine.id], nextCursor: nil))
        #expect(store.post(post.id)?.state == .visible)
        #expect(store.list(.latest)?.ids == [post.id, mine.id])
    }

    /// The person's like from another device is not turned back by a page read in flight.
    @Test
    func aViewerLikeIsNotUndoneByAPageInFlight() async throws {
        try await store.apply([.viewerLike(postID: post.id, liked: true)])
        store.upsert([post])
        #expect(store.post(post.id)?.viewer.liked == true)
    }

    /// Someone else sees `visible` or `gone` (§ 4): gone leaves every list and is "not available" where it is open.
    @Test
    func aPostGoneLeavesEveryList() async throws {
        try await store.apply([.postState(postID: post.id, state: .other("gone"))])

        #expect(store.list(.latest)?.ids == [mine.id])
        #expect(store.list(.author(userID: post.author.userID))?.ids == [])
        #expect(try FeedPostScreenViewModel.loadState(for: #require(store.post(post.id))) == .notAvailable)
    }

    /// The author sees the real state: held leaves Latest but stays in their own list, read again for its reason.
    @Test
    func theAuthorsHeldPostStaysInTheirOwnList() async throws {
        service.postIdReturnValue = .success(mine)
        store.show(postID: mine.id, by: owner)
        try await store.apply([.postState(postID: mine.id, state: .held)])
        await store.settle()

        #expect(store.list(.latest)?.ids == [post.id])
        #expect(store.list(.ownPosts)?.ids == [mine.id])
        #expect(service.postIdReceivedId == mine.id)
    }

    /// Review I6 L4: the author's held post released goes back where Latest
    /// and the author's list hold it, not only after a pull; one older than the pages read waits for its page.
    @Test
    func theAuthorsReleasedPostGoesBackInPlace() async throws {
        let newer = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000900", author: FeedPreviewData.ann, minutesAgo: 1, text: "Newer")
        let older = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000100", author: FeedPreviewData.ann, minutesAgo: 9, text: "Older")
        store.upsert([newer, older])
        store.setList(.latest, FeedStoreList(ids: [newer.id, mine.id, older.id], nextCursor: "next"))

        try await store.apply([.postState(postID: mine.id, state: .held)])
        #expect(store.list(.latest)?.ids == [newer.id, older.id])
        #expect(store.list(.author(userID: post.author.userID))?.ids == [post.id])

        try await store.apply([.postState(postID: mine.id, state: .visible)])
        #expect(store.list(.latest)?.ids == [newer.id, mine.id, older.id])
        #expect(store.list(.author(userID: post.author.userID))?.ids == [mine.id, post.id])

        store.setList(.latest, FeedStoreList(ids: [newer.id], nextCursor: "next"))
        try await store.apply([.postState(postID: older.id, state: .held), .postState(postID: older.id, state: .visible)])
        #expect(store.list(.latest)?.ids == [newer.id], "older than the pages read: it comes with its page")
    }

    /// B18 (L1): someone else's post released is not put back by the app (its author may block the person,
    /// or the person them): Latest and the author's list are read again, filtered by the server.
    @Test
    func someoneElsesReleasedPostIsReadAgainNotPutBack() async throws {
        let reads = Counter()
        store.show(.latest, by: owner) {
            reads.count += 1
            return true
        }
        try await store.apply([.postState(postID: post.id, state: .other("gone"))])
        #expect(store.list(.latest)?.ids == [mine.id])

        try await store.apply([.postState(postID: post.id, state: .visible)])
        await store.settle()

        #expect(store.list(.latest)?.ids == [mine.id], "Only the server's read puts it back")
        #expect(store.list(.author(userID: post.author.userID))?.ids == [])
        #expect(reads.count == 1)
        #expect(store.isStale(.author(userID: post.author.userID)), "Off screen: read when it shows")
    }

    /// B18 review: a release writes `post_state` then `post_published` (migration 0122). A post the person
    /// saw before is no new post: no pill. One they never saw is, as before.
    @Test
    func aReleasedPostIsNoNewPostForThePill() async throws {
        try await store.apply([.postState(postID: post.id, state: .other("gone"))])
        try await store.apply([.postState(postID: post.id, state: .visible), .postPublished(postID: post.id, authorID: post.author.userID)])
        #expect(store.newPostsCount == 0)

        let unseen = "01933f2a-0000-7000-8000-000000000950"
        try await store.apply([.postState(postID: unseen, state: .visible), .postPublished(postID: unseen, authorID: post.author.userID)])
        #expect(store.newPostsCount == 1, "Held from the start: new to everyone else")
    }

    /// B18 review: an open post screen reads someone else's released post again; a block answers 404, and it is gone.
    @Test
    func aReleasedPostOpenOnItsOwnIsReadAgain() async throws {
        service.postIdReturnValue = .failure(.notFound)
        store.show(postID: post.id, by: owner)
        try await store.apply([.postState(postID: post.id, state: .other("gone"))])
        try await store.apply([.postState(postID: post.id, state: .visible)])
        await store.settle()

        #expect(service.postIdCallsCount == 1)
        #expect(store.post(post.id)?.state == .other("gone"))
    }

    @Test
    func hiddenLeavesTheListsAndUnhiddenReadsThemAgain() async throws {
        let reads = Counter()
        store.show(.latest, by: owner) {
            reads.count += 1
            return true
        }
        try await store.apply([.hidden(postID: post.id)])
        #expect(store.post(post.id)?.viewer.hidden == true)
        #expect(store.list(.latest)?.ids == [mine.id])
        #expect(store.list(.author(userID: post.author.userID))?.ids == [])

        try await store.apply([.unhidden(postID: post.id)])
        await store.settle()
        #expect(store.post(post.id)?.viewer.hidden == false)
        #expect(reads.count == 1)
        #expect(store.isStale(.author(userID: post.author.userID)), "Off screen: read when it shows")
    }

    // MARK: - Stale

    /// `post_updated` re-reads a post that is shown, once however many changes come while it is read.
    @Test
    func aChangedPostShownIsReadAgainOnceCoalesced() async throws {
        service.postIdClosure = { [post] _ in
            .success(post.withCommentsEnabled(false))
        }
        try await store.apply([.postUpdated(postID: post.id)])
        await store.settle()
        #expect(service.postIdCallsCount == 0, "Not shown: nothing is read")

        store.show(.latest, by: owner) { true }
        await store.settle()
        try await store.apply([.postUpdated(postID: post.id), .postUpdated(postID: post.id), .postUpdated(postID: post.id)])
        await store.settle()

        #expect(service.postIdCallsCount == 2, "One read, and one more for the changes that came while it ran")
        #expect(store.post(post.id)?.commentsEnabled == false)
    }

    /// A failure is not an answer: what is shown stays, and the post stays stale for its next show.
    @Test
    func aFailedReadAgainKeepsThePost() async throws {
        service.postIdReturnValue = .failure(.transport)
        store.show(postID: post.id, by: owner)
        try await store.apply([.postUpdated(postID: post.id)])
        await store.settle()

        #expect(store.post(post.id) == post)
    }

    @Test
    func commentsAndLikersAreMarkedStaleByTheirKinds() async throws {
        store.setList(.comments(postID: post.id), FeedStoreList(ids: [], nextCursor: nil))
        store.setList(.likers(postID: post.id), FeedStoreList(ids: [], nextCursor: nil))

        try await store.apply([.commentAdded(postID: post.id, commentID: "c")])
        #expect(store.isStale(.comments(postID: post.id)))
        #expect(!store.isStale(.likers(postID: post.id)))

        try await store.apply([.counts(postID: post.id, counts: FeedCounts(likes: 3, comments: 0, shares: 0))])
        #expect(store.isStale(.likers(postID: post.id)))
    }

    /// A list nobody read is not stale: it is read when it opens anyway.
    @Test
    func aListNobodyReadIsNotMarked() async throws {
        try await store.apply([.postPublished(postID: "n1", authorID: "@olena:spiral.md")])
        #expect(!store.isStale(.author(userID: "@olena:spiral.md")))
        #expect(store.newPostsCount == 1)
    }

    @Test
    func theBlocksMarkEveryListStale() async throws {
        try await store.apply([.blocks])
        #expect(store.isStale(.latest))
        #expect(store.isStale(.ownPosts))
        #expect(store.isStale(.author(userID: post.author.userID)))
    }

    /// `ready.fresh` and `limited`: what is shown is read now, the rest when it shows, and the badges are read.
    @Test
    func everythingStaleReadsOnlyWhatIsShown() async throws {
        let latestReads = Counter()
        store.show(.latest, by: owner) {
            latestReads.count += 1
            return true
        }
        service.postIdReturnValue = .success(mine)
        store.show(postID: mine.id, by: owner)
        store.show(postID: "01933f2a-0000-7000-8000-000000000799", by: owner)

        try await store.markEverythingStale()
        await store.settle()

        #expect(latestReads.count == 1)
        #expect(service.postIdCallsCount == 0, "Its post is read with the list; one the store never held is the screen's to read")
        #expect(store.isStale(.ownPosts))
        #expect(service.activityCursorLimitReceivedArguments?.limit == 1)
        #expect(service.noticesCursorLimitLanguageReceivedArguments?.limit == 1)

        let ownReads = Counter()
        store.show(.ownPosts, by: owner) {
            ownReads.count += 1
            return true
        }
        await store.settle()
        #expect(ownReads.count == 1)
    }

    /// Feed (b): Activity's first page, the screen's own read, was out when the person left and a block came. The page
    /// answers while the screen is away: the list stays stale, and the badge it set is read again after it.
    @Test
    func aFirstPageAnsweringAfterALeaveAndABlockReadsTheBadgeAgain() async throws {
        store.show(.activity, by: owner) { true }
        store.stopShowing(.activity, by: owner)

        try await store.apply([.blocks])
        await store.settle()
        #expect(service.activityCursorLimitCallsCount == 1, "the block reads the badge")
        // The core marks Activity stale here, but holds no page of it yet, so `isStale` can't say so until the page.

        store.setList(.activity, FeedStoreList(ids: [], nextCursor: nil))
        await store.settle()

        #expect(service.activityCursorLimitCallsCount == 2, "the old page's badge was not read again")
        #expect(store.isStale(.activity), "only a read the core starts clears the mark")
    }

    // MARK: - Local echo: posts

    @Test
    func aPostIsSendingThenTheServersCopyAtTheTop() async {
        let key = UUID()
        service.draftReturnValue = FeedDraft(text: "New", idempotencyKey: key)
        let made = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000702", author: FeedPreviewData.ann, minutesAgo: 0, text: "New", isAuthor: true)
        var during: [FeedPendingPost] = []
        service.createPostTextIdempotencyKeyClosure = { [store] _, _ in
            during = store.pendingPosts
            return .success(made)
        }

        let result = await store.publishPost(text: "New", idempotencyKey: key)

        #expect(result == .success(made))
        #expect(during.map(\.key) == [key])
        #expect(during.first?.delivery == .sending)
        #expect(store.pendingPosts.isEmpty)
        #expect(store.list(.latest)?.ids.first == made.id)
        #expect(store.list(.ownPosts)?.ids.first == made.id)
        #expect(service.deleteDraftCallsCount == 1)
    }

    @Test
    func aRefusedPostStaysAndARetrySendsTheSameKey() async {
        let key = UUID()
        service.createPostTextIdempotencyKeyReturnValue = .failure(.duplicate)
        await store.publishPost(text: "Again", idempotencyKey: key)
        #expect(store.pendingPosts.first?.delivery == .failed(.duplicate))
        #expect(service.deleteDraftCallsCount == 0)

        service.createPostTextIdempotencyKeyReturnValue = .failure(.transport)
        await store.retryPost(key)
        #expect(service.createPostTextIdempotencyKeyReceivedInvocations.map(\.idempotencyKey) == [key, key])
        #expect(store.pendingPosts.count == 1)

        store.discardPost(key)
        #expect(store.pendingPosts.isEmpty)
    }

    // MARK: - Local echo: an edited failed post (defects 2026-11-25 § 3, W12 § 12.3)

    /// A: offline, the post fails; the person edits it and posts again, and it fails again.
    /// The row shows the edit, and Retry publishes the edit, never the text it replaced.
    @Test
    func anEditedFailedPostShowsAndRetriesTheNewTextNeverTheOld() async throws {
        let old = "My address is 5 Elm St"
        let edit = "Meet me downtown"
        let key = UUID()
        service.keepsOneDraft(FeedDraft(text: old, idempotencyKey: key))
        service.createPostTextIdempotencyKeyReturnValue = .failure(.transport)
        await store.publishPost(text: old, idempotencyKey: key)

        // The composer opened the failed draft, the text was changed, Post: it saves the edit with the draft's key.
        service.saveDraft(FeedDraft(text: edit, idempotencyKey: key))
        await store.publishPost(text: edit, idempotencyKey: key)

        #expect(store.pendingPosts.map(\.text) == [edit], "One row, and it shows what the person posted last")
        let row = try #require(store.pendingPosts.first)
        #expect(row.delivery == .failed(.transport))
        #expect(service.draftReturnValue == FeedDraft(text: edit, idempotencyKey: row.key),
                "The kept draft is the row's text under the row's key, so a relaunch replays the edit")

        let made = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000731", author: FeedPreviewData.ann, minutesAgo: 0, text: edit, isAuthor: true)
        service.createPostTextIdempotencyKeyReturnValue = .success(made)
        await store.retryPost(row.key)

        let afterTheFirst = service.createPostTextIdempotencyKeyReceivedInvocations.dropFirst()
        #expect(!afterTheFirst.contains { $0.text == old }, "The replaced text is never sent again")
        #expect(afterTheFirst.last?.text == edit)
        #expect(afterTheFirst.last?.idempotencyKey == row.key)
        #expect(store.pendingPosts.isEmpty)
        #expect(store.list(.ownPosts)?.ids.first == made.id)
    }

    /// B: the first answer was lost and the server has the post. The edit never meets
    /// the old key: it goes under a new one, the row and the draft hold the edit, and
    /// Latest and the own posts are read again, so the post the old key made shows
    /// and can be deleted, not believed unpublished (review of `b4bca8320`, finding 1).
    @Test
    func anEditOfAPostTheServerAlreadyHasKeepsTheNewTextUnderANewKey() async throws {
        let old = "My address is 5 Elm St"
        let edit = "Meet me downtown"
        let key = UUID()
        service.keepsOneDraft(FeedDraft(text: old, idempotencyKey: key))
        // The first: made on the server, the answer lost. The old key is taken from then on; anything else, still offline.
        var landed = false
        service.createPostTextIdempotencyKeyClosure = { _, sentKey in
            if sentKey == key {
                defer { landed = true }
                return landed ? .failure(.idempotencyKeyReused) : .failure(.transport)
            }
            return .failure(.transport)
        }
        await store.publishPost(text: old, idempotencyKey: key)
        #expect(!store.isStale(.latest))

        service.saveDraft(FeedDraft(text: edit, idempotencyKey: key))
        await store.publishPost(text: edit, idempotencyKey: key)

        #expect(store.pendingPosts.map(\.text) == [edit], "The row holds the edit, not the text the server already has")
        let row = try #require(store.pendingPosts.first)
        #expect(row.key != key, "The old key may belong to a post the server made")
        #expect(row.delivery == .failed(.transport))
        #expect(service.draftReturnValue == FeedDraft(text: edit, idempotencyKey: row.key))
        #expect(store.isStale(.latest), "A post the old key made is read in")
        #expect(store.isStale(.ownPosts))

        let made = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000732", author: FeedPreviewData.ann, minutesAgo: 0, text: edit, isAuthor: true)
        service.createPostTextIdempotencyKeyClosure = nil
        service.createPostTextIdempotencyKeyReturnValue = .success(made)
        await store.retryPost(row.key)

        let afterTheFirst = service.createPostTextIdempotencyKeyReceivedInvocations.dropFirst()
        #expect(!afterTheFirst.contains { $0.text == old }, "Never a second copy of the old text, nor a duplicate refusal for it")
        #expect(!afterTheFirst.contains { $0.idempotencyKey == key })
        #expect(afterTheFirst.last?.text == edit)
        #expect(afterTheFirst.last?.idempotencyKey == row.key)
        #expect(store.pendingPosts.isEmpty)
    }

    /// After a relaunch the edited draft is all there is, under the key the old text was made
    /// with: `idempotency-key-reused`, the row holds the edit under a new key and the draft follows.
    @Test
    func anEditedDraftRestoredAfterARelaunchThatMeetsItsOldKeyKeepsTheEdit() async throws {
        let edit = "Meet me downtown"
        let key = UUID()
        service.keepsOneDraft(FeedDraft(text: edit, idempotencyKey: key))
        service.createPostTextIdempotencyKeyReturnValue = .failure(.idempotencyKeyReused)

        await store.publishPost(text: edit, idempotencyKey: key)
        // The core's move of the draft comes as an effect, a moment after.
        await store.settle()

        let row = try #require(store.pendingPosts.first)
        #expect(store.pendingPosts.map(\.text) == [edit])
        #expect(row.key != key)
        #expect(row.delivery == .failed(.idempotencyKeyReused))
        #expect(service.draftReturnValue == FeedDraft(text: edit, idempotencyKey: row.key))
        #expect(store.isStale(.latest))
        #expect(store.isStale(.ownPosts))

        service.createPostTextIdempotencyKeyReturnValue = .failure(.transport)
        await store.retryPost(row.key)
        #expect(service.createPostTextIdempotencyKeyReceivedInvocations.map(\.idempotencyKey) == [key, row.key])
        #expect(service.createPostTextIdempotencyKeyReceivedInvocations.map(\.text) == [edit, edit])
    }

    /// A draft written while the post was on its way is the person's: the post's new key
    /// does not take its slot (review of `b4bca8320`, finding 3).
    @Test
    func aNewKeyNeverOverwritesADraftWrittenMeanwhile() async throws {
        let key = UUID()
        let written = FeedDraft(text: "Written meanwhile", idempotencyKey: UUID())
        service.keepsOneDraft(FeedDraft(text: "Sent", idempotencyKey: key))
        service.createPostTextIdempotencyKeyClosure = { [service] _, _ in
            service.saveDraft(written)
            return .failure(.idempotencyKeyReused)
        }

        await store.publishPost(text: "Sent", idempotencyKey: key)

        #expect(service.draftReturnValue == written)
        let row = try #require(store.pendingPosts.first)
        #expect(row.text == "Sent")
        #expect(row.key != key)
    }

    /// A failed post edited and kept as a draft without posting: the row takes the edit
    /// once (a sent key gets a new one), and further edits stay under that unsent key.
    @Test
    func aFailedPostRevisedAsADraftTakesTheEdit() async throws {
        let key = UUID()
        service.keepsOneDraft(FeedDraft(text: "Old", idempotencyKey: key))
        service.createPostTextIdempotencyKeyReturnValue = .failure(.transport)
        await store.publishPost(text: "Old", idempotencyKey: key)

        let revised = store.revisePendingPost(key, text: "Edit")
        #expect(revised != key)
        #expect(store.pendingPosts.map(\.text) == ["Edit"])
        #expect(store.pendingPosts.first?.key == revised)
        #expect(store.pendingPosts.first?.delivery == .failed(.transport))
        #expect(store.isStale(.latest))

        #expect(store.revisePendingPost(revised, text: "Edit 2") == revised, "A key never sent takes the text as it is")
        #expect(store.pendingPosts.map(\.text) == ["Edit 2"])
        let noRow = UUID()
        #expect(store.revisePendingPost(noRow, text: "No row") == noRow)
        #expect(store.pendingPosts.count == 1)
    }

    /// The old send landed, its answer lost, and the edit is only kept as a draft:
    /// Latest is read again and shows the post the old key made, so it can be deleted.
    @Test
    func anEditKeptAsADraftOfAPostThatLandedShowsTheLandedPostOnLatest() async throws {
        let old = "My address is 5 Elm St"
        let edit = "Meet me downtown"
        let key = UUID()
        let landed = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000751", author: FeedPreviewData.ann, minutesAgo: 0, text: old, isAuthor: true)
        service.keepsOneDraft(FeedDraft(text: old, idempotencyKey: key))
        // Made on the server, the answer lost.
        service.createPostTextIdempotencyKeyReturnValue = .failure(.transport)
        await store.publishPost(text: old, idempotencyKey: key)
        store.show(.latest, by: owner) { [store, post, mine] in
            store.upsert([landed])
            store.setList(.latest, FeedStoreList(ids: [landed.id, post.id, mine.id], nextCursor: nil))
            return true
        }
        try await syncEventually("Latest is read", seconds: 30) { store.list(.latest) != nil }
        #expect(store.list(.latest)?.ids.contains(landed.id) == false)

        let revised = store.revisePendingPost(key, text: edit)
        service.saveDraft(FeedDraft(text: edit, idempotencyKey: revised))

        // The draft's change reaches the core, which then asks for Latest again: no quiet moment says that it has.
        try await syncEventually("the post the old key made shows, so it can be deleted", seconds: 30) { store.list(.latest)?.ids.first == landed.id }
        #expect(store.pendingPosts.map(\.text) == [edit])
    }

    /// The edited row takes the place of the one it edits; the other failed row stays as it was.
    @Test
    func anEditedFailedPostReplacesItsRowInPlace() async {
        let first = UUID()
        let second = UUID()
        service.createPostTextIdempotencyKeyReturnValue = .failure(.transport)
        await store.publishPost(text: "First", idempotencyKey: first)
        await store.publishPost(text: "Second", idempotencyKey: second)
        #expect(store.pendingPosts.map(\.text) == ["Second", "First"])

        await store.publishPost(text: "First, edited", idempotencyKey: first)

        #expect(store.pendingPosts.map(\.text) == ["Second", "First, edited"])
        #expect(store.pendingPosts.first?.key == second)
    }

    /// Posted again unchanged, a failed post keeps its key: a lost answer is replayed, not posted twice.
    /// Existing behaviour; it guards the fix against minting a key for every resend.
    @Test
    func aFailedPostPostedAgainUnchangedKeepsItsKey() async {
        let key = UUID()
        service.createPostTextIdempotencyKeyReturnValue = .failure(.transport)
        await store.publishPost(text: "Same", idempotencyKey: key)
        await store.publishPost(text: "Same", idempotencyKey: key)

        #expect(service.createPostTextIdempotencyKeyReceivedInvocations.map(\.idempotencyKey) == [key, key])
        #expect(store.pendingPosts.map(\.key) == [key])
    }

    // MARK: - Local echo: comments

    @Test
    func aCommentIsSendingThenTheServersCopyCountedOnThePost() async {
        store.setList(.comments(postID: post.id), FeedStoreList(ids: [], nextCursor: nil))
        let made = FeedPreviewData.comment(id: "01933f2b-0000-7000-8000-000000000701", author: FeedPreviewData.ann, minutesAgo: 0, text: "Hi", isAuthor: true)
        var during: [FeedPendingComment] = []
        service.createCommentPostIDTextReplyToIdempotencyKeyClosure = { [store, post] _, _, _, _ in
            during = store.pendingComments(on: post.id)
            return .success(made)
        }

        await store.sendComment(postID: post.id, text: "Hi", replyTo: nil, author: FeedPreviewData.ann)

        #expect(during.map(\.text) == ["Hi"])
        #expect(during.first?.comment.isAuthor == true)
        #expect(store.pendingComments.isEmpty)
        #expect(store.list(.comments(postID: post.id))?.ids == [made.id])
        #expect(store.post(post.id)?.counts.comments == post.counts.comments + 1)
    }

    @Test
    func aFailedCommentStaysAndRetriesWithItsKey() async {
        let key = UUID()
        service.createCommentPostIDTextReplyToIdempotencyKeyReturnValue = .failure(.transport)
        await store.sendComment(postID: post.id, text: "Hi", replyTo: nil, author: FeedPreviewData.ann, idempotencyKey: key)
        #expect(store.pendingComments.first?.delivery == .failed(.transport))
        #expect(store.post(post.id)?.counts.comments == post.counts.comments)

        await store.retryComment(key)
        #expect(service.createCommentPostIDTextReplyToIdempotencyKeyReceivedInvocations.map(\.idempotencyKey) == [key, key])

        store.discardComment(key)
        #expect(store.pendingComments.isEmpty)
    }

    // MARK: - Helpers

    private func engagement() -> FeedEngagementController {
        FeedEngagementController(store: store, userIndicatorController: UserIndicatorControllerMock())
    }

    private final class Counter {
        var count = 0
    }

    /// Holds a re-read until the test opens it.
    private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var isOpen = false

        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { continuation = $0 }
        }

        func open() {
            isOpen = true
            continuation?.resume()
            continuation = nil
        }
    }
}
