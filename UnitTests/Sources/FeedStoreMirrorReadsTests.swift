//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 R1, review O3 / O-a / O-b): the feed mirror reads from the core only the posts and comments
// that may have changed, one FFI call each, not every one it holds on every call. Counted, not timed: a return to
// reading everything held fails here.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct FeedStoreMirrorReadsTests {
    @Test
    func aLikeAfterManyHeldPostsAndCommentsReadsOnlyThatPost() async throws {
        let effects = PlatformSyncEffects()
        let core = CountingFeedCore(PlatformSync.standaloneSync(me: "@me:spiral.md", effects: effects).feed())
        let store = FeedStore(feedService: FeedServiceMock.empty(), currentUserID: "@me:spiral.md", core: core)
        effects.feedStore = store
        let posts = (0..<1500).map { index in
            FeedPreviewData.post(id: String(format: "01933f2a-0000-7000-8000-%012d", index), author: FeedPreviewData.ann, minutesAgo: index, text: "Post \(index)")
        }
        let comments = (0..<300).map { index in
            FeedPreviewData.comment(id: String(format: "01933f2b-0000-7000-8000-%012d", index), author: FeedPreviewData.ann, minutesAgo: index, text: "Comment \(index)")
        }
        store.upsert(posts)
        store.upsert(comments)
        await store.settle() // The core's notices of what was held, and the syncs they ask for.
        #expect(store.post(posts[42].id) != nil)
        core.resetCounts()

        let liked = posts[42].id
        #expect(store.beginLike(postID: liked))
        store.setLikes(FeedLikes(likes: 1, liked: true), postID: liked)
        await store.settle() // The core's notice of the like, and its sync.

        #expect(store.post(liked)?.viewer.liked == true)
        // One read in the like's own sync, at most one more when the core's notice of the change comes.
        #expect((1...2).contains(core.postReads), "read \(core.postReads) posts for one like among 1,500")
        #expect(core.commentReads == 0, "read \(core.commentReads) comments for a like")
    }
}

/// The session's feed core, counting the mirror's reads of a post's and a comment's values.
private nonisolated final class CountingFeedCore: SpiralFeedCoreProtocol, @unchecked Sendable {
    private let core: SpiralFeedCoreProtocol
    private let lock = NSLock()
    private var storedPostReads = 0
    private var storedCommentReads = 0

    init(_ core: SpiralFeedCoreProtocol) {
        self.core = core
    }

    var postReads: Int {
        lock.withLock { storedPostReads }
    }

    var commentReads: Int {
        lock.withLock { storedCommentReads }
    }

    func resetCounts() {
        lock.withLock {
            storedPostReads = 0
            storedCommentReads = 0
        }
    }

    func abandonRequests() {
        core.abandonRequests()
    }

    func addNewPosts(ids: [String]) {
        core.addNewPosts(ids: ids)
    }

    func beginLike(post: String) -> Bool {
        core.beginLike(post: post)
    }

    func clearNewPosts() {
        core.clearNewPosts()
    }

    func comment(id: String) -> SpiralCommentValues? {
        lock.withLock { storedCommentReads += 1 }
        return core.comment(id: id)
    }

    func discardComment(key: String) -> Bool {
        core.discardComment(key: key)
    }

    func discardPost(key: String) -> Bool {
        core.discardPost(key: key)
    }

    func endLike(post: String, outcome: SpiralLikeOutcome) {
        core.endLike(post: post, outcome: outcome)
    }

    func finishBadge(ticket: UInt64, read: Bool) {
        core.finishBadge(ticket: ticket, read: read)
    }

    func finishCreateComment(ticket: UInt64, answer: SpiralCreateCommentAnswer) {
        core.finishCreateComment(ticket: ticket, answer: answer)
    }

    func finishCreatePost(ticket: UInt64, answer: SpiralCreatePostAnswer) {
        core.finishCreatePost(ticket: ticket, answer: answer)
    }

    func finishList(ticket: UInt64, answerer: SpiralFeedListAnswerer) {
        core.finishList(ticket: ticket, answerer: answerer)
    }

    func finishPost(ticket: UInt64, answer: SpiralPostAnswer) {
        core.finishPost(ticket: ticket, answer: answer)
    }

    func forget() {
        core.forget()
    }

    func isLikeInFlight(post: String) -> Bool {
        core.isLikeInFlight(post: post)
    }

    func list(list: SpiralFeedList) -> SpiralFeedListView? {
        core.list(list: list)
    }

    func newPostsCount() -> UInt32 {
        core.newPostsCount()
    }

    func pendingComments() -> [SpiralPendingComment] {
        core.pendingComments()
    }

    func pendingPosts() -> [SpiralPendingPost] {
        core.pendingPosts()
    }

    func post(id: String) -> SpiralPostValues? {
        lock.withLock { storedPostReads += 1 }
        return core.post(id: id)
    }

    func publish(key: String) {
        core.publish(key: key)
    }

    func removeComment(comment: String, post: String) {
        core.removeComment(comment: comment, post: post)
    }

    func removePost(post: String) {
        core.removePost(post: post)
    }

    func restorePost(original: String, from: String) -> Bool {
        core.restorePost(original: original, from: from)
    }

    func retryComment(key: String) -> Bool {
        core.retryComment(key: key)
    }

    func retryPost(key: String) -> Bool {
        core.retryPost(key: key)
    }

    func revisePost(key: String, newKey: String) -> String {
        core.revisePost(key: key, newKey: newKey)
    }

    func sendComment(key: String, post: String) {
        core.sendComment(key: key, post: post)
    }

    func setHidden(post: String, hidden: Bool) {
        core.setHidden(post: post, hidden: hidden)
    }

    func setLikes(post: String, likes: SpiralLikes) {
        core.setLikes(post: post, likes: likes)
    }

    func setList(list: SpiralFeedList, values: SpiralFeedListValues, posts: [SpiralPostValues]) {
        core.setList(list: list, values: values, posts: posts)
    }

    func showList(list: SpiralFeedList, owner: UInt64) {
        core.showList(list: list, owner: owner)
    }

    func showPost(post: String, owner: UInt64) {
        core.showPost(post: post, owner: owner)
    }

    func status() -> SpiralSyncStatus? {
        core.status()
    }

    func stopShowingList(list: SpiralFeedList, owner: UInt64) {
        core.stopShowingList(list: list, owner: owner)
    }

    func stopShowingPost(post: String, owner: UInt64) {
        core.stopShowingPost(post: post, owner: owner)
    }

    func subscribe(view: SpiralFeedView, listener: SpiralFeedListener) throws -> TaskHandle {
        try core.subscribe(view: view, listener: listener)
    }

    func upsert(posts: [SpiralPostValues]) {
        core.upsert(posts: posts)
    }

    func upsertComments(comments: [SpiralCommentValues]) {
        core.upsertComments(comments: comments)
    }
}
