//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: feed (decision 289, contract § 7; 1.0.4 R1). The session's
// one copy of the feed: posts and comments by id, the person's lists as ids,
// and what the person sent that the server has not answered yet (keyed by the
// idempotency key). Every feed screen renders from here and holds only ids and
// its own UI state.
//
// The rules are spiral-platform's (`SpiralFeedCore`, the SDK's platform sync):
// what a sync change sets or marks stale, what is read again and when, and
// whether an answer may be written. This store holds what the core never sees
// (texts, authors, media), performs what the core asks for (reads, sends,
// drafts) with the app's REST service, and mirrors the core's values for the
// screens. Only the first page of Latest is kept on disk, by the service.
//

import Foundation
import MatrixRustSDK
import Observation

/// A list the person can have on screen.
nonisolated enum FeedListID: Hashable {
    case latest
    case author(userID: String)
    /// The person's own posts in every state (`/feed/me/posts`).
    case ownPosts
    case comments(postID: String)
    /// Activity, who liked a post and the notices: their rows are not shared
    /// by any other screen, so they stay on theirs; the store holds their ids
    /// and marks them stale.
    case activity
    case likers(postID: String)
    case notices
}

nonisolated struct FeedStoreList: Equatable {
    var ids: [String]
    /// Where the next page starts; `nil` at the end.
    var nextCursor: String?
}

/// Something the person sent that the server has not taken yet.
nonisolated enum FeedDelivery: Equatable {
    case sending
    /// Stays on screen with Retry.
    case failed(FeedError)
}

/// A post on its way, shown at once at the top of the person's lists.
nonisolated struct FeedPendingPost: Identifiable, Equatable {
    let key: UUID
    let text: String
    let createdAt: Date
    var delivery: FeedDelivery

    var id: UUID {
        key
    }
}

/// A comment on its way, shown at once under the post.
nonisolated struct FeedPendingComment: Identifiable, Equatable {
    let key: UUID
    let postID: String
    let text: String
    var replyTo: FeedCommentReply?
    let author: FeedAuthor
    let createdAt: Date
    var delivery: FeedDelivery

    var id: UUID {
        key
    }

    /// The row the comment will be, until the server's copy replaces it.
    var comment: FeedComment {
        FeedComment(id: "pending-\(key.uuidString.lowercased())", postID: postID, author: author, text: text, replyTo: replyTo,
                    createdAt: createdAt, state: .visible, heldReason: nil, isAuthor: true, canDelete: false, isSensitive: false)
    }
}

/// A comment typed and not sent, with the one it answers.
nonisolated struct FeedUnsentComment: Equatable {
    var text = ""
    var replyingTo: FeedComment?

    var isEmpty: Bool {
        text.isEmpty && replyingTo == nil
    }
}

/// How a like ended.
nonisolated enum FeedLikeOutcome: Equatable {
    /// The server's answer.
    case answered(FeedLikes)
    /// Refused: the app's guess goes back to what was shown before it.
    case refused(rollback: FeedLikes)
}

@Observable
final class FeedStore {
    /// The "N new posts" pill counts at most this many ("99+").
    static let newPostsCap = 99

    @ObservationIgnored let feedService: FeedServiceProtocol
    @ObservationIgnored let currentUserID: String
    @ObservationIgnored private let core: SpiralFeedCoreProtocol

    /// Posts as read, with the core's values (state, counts, the person's like and hide) over them.
    private(set) var posts: [String: FeedPost] = [:]
    private(set) var comments: [String: FeedComment] = [:]
    private(set) var lists: [FeedListID: FeedStoreList] = [:]
    /// Newest first.
    private(set) var pendingPosts: [FeedPendingPost] = []
    /// Oldest first.
    private(set) var pendingComments: [FeedPendingComment] = []
    private(set) var newPostsCount = 0
    private(set) var syncStatus: PlatformSyncStatus?
    #if DEBUG
    /// Previews only, and out of release builds: the line a standalone core (whose stream never opens) can't reach.
    @ObservationIgnored var previewSyncStatus: PlatformSyncStatus? {
        didSet { syncMirror() }
    }
    #endif

    /// What the core never holds: each post's and comment's content as last read.
    @ObservationIgnored private var postContents: [String: FeedPost] = [:]
    @ObservationIgnored private var commentContents: [String: FeedComment] = [:]
    /// The texts of what the person sent, by key; kept for the session (a draft's check needs a row's text after it went).
    @ObservationIgnored private var postTexts: [String: (text: String, createdAt: Date)] = [:]
    @ObservationIgnored private var commentDrafts: [String: FeedPendingComment] = [:]
    /// What was typed under each post and not sent, one for however many screens show the post. In memory alone: it goes with
    /// the signed-in session. Not observed: a screen reads it as it comes to the front.
    @ObservationIgnored private var unsentComments: [String: FeedUnsentComment] = [:]
    /// Why a send failed, by key, as the service said it.
    @ObservationIgnored private var sendErrors: [String: FeedError] = [:]
    /// The answers of sends, by key, for whoever awaits them.
    @ObservationIgnored private var postResults: [String: Result<FeedPost, FeedError>] = [:]
    @ObservationIgnored private var commentResults: [String: Result<FeedComment, FeedError>] = [:]
    @ObservationIgnored private var postWaiters: [String: [CheckedContinuation<Result<FeedPost, FeedError>, Never>]] = [:]
    /// Posts the server made whose draft deletion the core asked for and the store hasn't performed yet. The core's
    /// effects reach the main queue after the step that answered the post, so its sender is answered only once the
    /// draft is gone: one who acts on the answer (the composer closing, a Retry's caller) never finds the posted text
    /// still kept as a draft (1.0.4 R1, the full gate's `anEditOfAFailedPostKeptAsADraftIsWhatTheRowRetries`).
    @ObservationIgnored private var draftDeletionsOnTheirWay: Set<String> = []
    @ObservationIgnored private var commentWaiters: [String: [CheckedContinuation<Result<FeedComment, FeedError>, Never>]] = [:]
    /// Every list a screen showed or set: their mirrors follow the core.
    @ObservationIgnored private var knownLists: Set<FeedListID> = []
    @ObservationIgnored private var shownLists: [FeedListID: [ObjectIdentifier: @MainActor @Sendable () async -> Bool]] = [:]
    /// The core's views this store follows: each tells that its value changed.
    @ObservationIgnored private var subscriptions: [String: TaskHandle] = [:]
    @ObservationIgnored private var isSyncScheduled = false
    /// The core's notices of changed views, between its thread and the main queue.
    @ObservationIgnored private let noticesOnTheirWay = WorkOnItsWay()
    /// Where the core's effects reach this store (`PlatformSyncEffects.feedStore` sets it).
    @ObservationIgnored weak var effects: PlatformSyncEffects?
    /// The posts whose core values may have changed since the mirror last read them: the mirror reads only these, one
    /// call each, not every post held (review O3). The core keeps every post it was given (it has no eviction), so
    /// this store keeps their content too, as the old store did.
    @ObservationIgnored private var changedPostIDs: Set<String> = []
    /// The same for comments (review O-a). The core has no view of one comment, so a comment is marked by the store's
    /// own calls naming it and when its post's comments list changes (a removal elsewhere, a reply losing its parent).
    @ObservationIgnored private var changedCommentIDs: Set<String> = []
    /// The reads and sends running now, for tests to wait on.
    @ObservationIgnored private(set) var rereadTasks: [UUID: Task<Void, Never>] = [:]

    init(feedService: FeedServiceProtocol, currentUserID: String, core: SpiralFeedCoreProtocol) {
        self.feedService = feedService
        self.currentUserID = currentUserID
        self.core = core
        follow(.pending, key: "pending")
        follow(.newPosts, key: "new-posts")
        follow(.status, key: "status")
        syncMirror()
    }

    /// The core's values of these posts may have changed: the next `syncMirror` reads them.
    private func postsChanged(_ ids: some Sequence<String>) {
        changedPostIDs.formUnion(ids)
    }

    /// The core's values of these comments may have changed: the next `syncMirror` reads them.
    private func commentsChanged(_ ids: some Sequence<String>) {
        changedCommentIDs.formUnion(ids)
    }

    /// Every comment held on the post: a removal clears its replies' "replying to".
    private func commentsChanged(onPost postID: String) {
        commentsChanged(commentContents.values.lazy.filter { $0.postID == postID }.map(\.id))
    }

    /// Reads everything a screen renders, so `withObservationTracking` follows it all.
    func trackRenderedState() {
        _ = posts
        _ = comments
        _ = lists
        _ = pendingPosts
        _ = pendingComments
        _ = newPostsCount
        _ = syncStatus
    }

    /// Calls `onChange` after changes to what screens render, coalesced per
    /// turn of the main actor, for as long as it answers `true` (its owner lives).
    func observe(_ onChange: @escaping @MainActor @Sendable () -> Bool) {
        withObservationTracking {
            trackRenderedState()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, onChange() else { return }
                observe(onChange)
            }
        }
    }

    // MARK: - Reads

    func post(_ id: String) -> FeedPost? {
        posts[id]
    }

    func list(_ id: FeedListID) -> FeedStoreList? {
        lists[id]
    }

    func comment(_ id: String) -> FeedComment? {
        comments[id]
    }

    /// The posts of a list in order, those the store holds.
    func posts(in list: FeedListID) -> [FeedPost] {
        (lists[list]?.ids ?? []).compactMap { posts[$0] }
    }

    func comments(in list: FeedListID) -> [FeedComment] {
        (lists[list]?.ids ?? []).compactMap { comments[$0] }
    }

    func pendingComments(on postID: String) -> [FeedPendingComment] {
        pendingComments.filter { $0.postID == postID }
    }

    func unsentComment(on postID: String) -> FeedUnsentComment {
        unsentComments[postID.lowercased()] ?? FeedUnsentComment()
    }

    func setUnsentComment(_ comment: FeedUnsentComment, on postID: String) {
        unsentComments[postID.lowercased()] = comment.isEmpty ? nil : comment
    }

    func isLikeInFlight(postID: String) -> Bool {
        core.isLikeInFlight(post: postID)
    }

    func isShown(_ list: FeedListID) -> Bool {
        shownLists[list] != nil
    }

    func isStale(_ list: FeedListID) -> Bool {
        core.list(list: list.spiral)?.isStale ?? false
    }

    // MARK: - Writes from reads

    /// Posts as a read gave them. What the stream said since wins over the
    /// read's copy (the core's rule); a like on its way keeps what the app shows.
    func upsert(_ newPosts: [FeedPost]) {
        guard !newPosts.isEmpty else { return }
        hold(newPosts)
        core.upsert(posts: newPosts.map(\.spiralValues))
        syncMirror()
    }

    func upsert(_ newComments: [FeedComment]) {
        guard !newComments.isEmpty else { return }
        for comment in newComments {
            commentContents[comment.id] = comment
        }
        postsChanged(newComments.map(\.postID))
        commentsChanged(newComments.map(\.id))
        core.upsertComments(comments: newComments.map(\.spiralValues))
        syncMirror()
    }

    /// A page's ids, without a post the stream took out of the list since the page was asked for.
    func setList(_ id: FeedListID, _ list: FeedStoreList) {
        knownLists.insert(id)
        follow(list: id)
        core.setList(list: id.spiral, values: SpiralFeedListValues(ids: list.ids, nextCursor: list.nextCursor), posts: [])
        syncMirror()
    }

    /// Read above the top of Latest without moving what the person sees: the pill shows them.
    func addNewPosts(_ postIDs: some Sequence<String>) {
        core.addNewPosts(ids: Array(postIDs))
        syncMirror()
    }

    /// The pill was tapped, or Latest was read from its top again.
    func clearNewPosts() {
        core.clearNewPosts()
        syncMirror()
    }

    // MARK: - What is shown

    /// `owner` shows `list`; `reread` reads it again (`true` once read). A list
    /// that went stale while nobody showed it is read again now.
    func show(_ list: FeedListID, by owner: AnyObject, reread: @escaping @MainActor @Sendable () async -> Bool) {
        shownLists[list, default: [:]][ObjectIdentifier(owner)] = reread
        knownLists.insert(list)
        follow(list: list)
        core.showList(list: list.spiral, owner: Self.owner(owner))
        syncMirror()
    }

    func stopShowing(_ list: FeedListID, by owner: AnyObject) {
        shownLists[list]?[ObjectIdentifier(owner)] = nil
        if shownLists[list]?.isEmpty == true {
            shownLists[list] = nil
        }
        core.stopShowingList(list: list.spiral, owner: Self.owner(owner))
    }

    /// `owner` shows the post on its own (the post screen).
    func show(postID: String, by owner: AnyObject) {
        core.showPost(post: postID, owner: Self.owner(owner))
    }

    func stopShowing(postID: String, by owner: AnyObject) {
        core.stopShowingPost(post: postID, owner: Self.owner(owner))
    }

    // MARK: - What the core asks for

    /// The core's effects, in order, on the main actor.
    func perform(_ effects: [SpiralFeedEffect]) {
        for effect in effects {
            switch effect {
            case .readList(let list, let ticket):
                readList(FeedListID(list), ticket: ticket)
            case .readPost(let post, let ticket):
                readPost(post, ticket: ticket)
            case .readBadge(let badge, let ticket):
                readBadge(badge, ticket: ticket)
            case .createPost(let key, let ticket):
                createPost(key, ticket: ticket)
            case .createComment(let key, let post, let ticket):
                createComment(key, postID: post, ticket: ticket)
            case .saveDraft(let key, let previousKey):
                // An earlier text was made with the old key: the draft follows the row, unless it was written since.
                if feedService.draft()?.idempotencyKey.spiralKey == previousKey, let text = postTexts[key]?.text, let newKey = UUID(uuidString: key) {
                    feedService.saveDraft(FeedDraft(text: text, idempotencyKey: newKey))
                }
            case .deleteDraft(let key):
                draftDeletionsOnTheirWay.remove(key)
                // Only when it holds the row's text: one edited further (too long to post yet) is the person's.
                if let text = postTexts[key]?.text, let draftKey = UUID(uuidString: key), feedService.draft() == FeedDraft(text: text, idempotencyKey: draftKey) {
                    feedService.deleteDraft()
                }
            }
        }
        syncMirror()
    }

    /// A shown list is read by its screen; with no screen left it isn't answered, and is read when it shows.
    private func readList(_ list: FeedListID, ticket: UInt64) {
        guard let reread = shownLists[list]?.values.first else {
            core.finishList(ticket: ticket, answerer: FeedListAnswer(.failed))
            return
        }
        track { [weak self] in
            let isRead = await reread()
            guard let self else { return }
            core.finishList(ticket: ticket, answerer: FeedListAnswer(isRead ? .kept : .failed))
            syncMirror()
        }
    }

    private func readPost(_ postID: String, ticket: UInt64) {
        track { [weak self, feedService] in
            let result = await FeedReadWindow.retryingOnce { await feedService.post(id: postID) }
            guard let self else { return }
            switch result {
            case .success(let post):
                hold([post])
                core.finishPost(ticket: ticket, answer: .read(post: post.spiralValues))
            case .failure(.notFound):
                core.finishPost(ticket: ticket, answer: .notFound)
            case .failure(let error):
                // What is shown stays; it is read again when it next shows.
                MXLog.info("Could not read feed post \(postID) again: \(error)")
                core.finishPost(ticket: ticket, answer: .failed)
            }
            postsChanged([postID])
            syncMirror()
        }
    }

    /// The bell's counts: read again by the list when it shows, else on their own.
    private func readBadge(_ badge: SpiralBadge, ticket: UInt64) {
        track { [weak self, feedService] in
            let isRead: Bool
            switch badge {
            case .activity:
                let result = await FeedReadWindow.retryingOnce { await feedService.activity(cursor: nil, limit: 1) }
                if case .failure(let error) = result {
                    MXLog.info("Could not read the feed activity's unread count: \(error)")
                }
                isRead = (try? result.get()) != nil
            case .notices:
                let result = await FeedReadWindow.retryingOnce { await feedService.notices(cursor: nil, limit: 1, language: nil) }
                if case .failure(let error) = result {
                    MXLog.info("Could not read the feed notices' unread count: \(error)")
                }
                isRead = (try? result.get()) != nil
            }
            self?.core.finishBadge(ticket: ticket, read: isRead)
        }
    }

    private func createPost(_ key: String, ticket: UInt64) {
        guard let text = postTexts[key]?.text, let idempotencyKey = UUID(uuidString: key) else {
            core.finishCreatePost(ticket: ticket, answer: .failed(code: FeedError.server(status: 0).spiralCode))
            return
        }
        track { [weak self, feedService] in
            let result = await feedService.createPost(text: text, idempotencyKey: idempotencyKey)
            guard let self else { return }
            switch result {
            case .success(let post):
                hold([post])
                let wasSending = isSending(key)
                core.finishCreatePost(ticket: ticket, answer: .made(post: post.spiralValues))
                // The core took the answer (the row stopped sending), so it asked for the draft's deletion; that
                // batch reaches the main queue after this.
                if wasSending, !isSending(key) {
                    draftDeletionsOnTheirWay.insert(key)
                }
            case .failure(.idempotencyKeyReused):
                // An earlier text was made with the key: it is read in, and this text needs a key of its own.
                let newKey = UUID().spiralKey
                postTexts[newKey] = postTexts[key]
                sendErrors[newKey] = .idempotencyKeyReused
                core.finishCreatePost(ticket: ticket, answer: .keyReused(newKey: newKey))
            case .failure(let error):
                MXLog.error("Failed to publish a feed post: \(error)")
                sendErrors[key] = error
                core.finishCreatePost(ticket: ticket, answer: .failed(code: error.spiralCode))
            }
            postResults[key] = result
            syncMirror()
        }
    }

    private func createComment(_ key: String, postID: String, ticket: UInt64) {
        guard let pending = commentDrafts[key] else {
            core.finishCreateComment(ticket: ticket, answer: .failed(code: FeedError.server(status: 0).spiralCode))
            return
        }
        track { [weak self, feedService] in
            let result = await feedService.createComment(postID: postID, text: pending.text, replyTo: pending.replyTo?.id, idempotencyKey: pending.key)
            guard let self else { return }
            switch result {
            case .success(let comment):
                commentContents[comment.id] = comment
                core.finishCreateComment(ticket: ticket, answer: .made(comment: comment.spiralValues))
                postsChanged([postID])
                commentsChanged([comment.id])
            case .failure(let error):
                MXLog.error("Failed to send a comment on feed post \(postID): \(error)")
                sendErrors[key] = error
                core.finishCreateComment(ticket: ticket, answer: .failed(code: error.spiralCode))
            }
            commentResults[key] = result
            syncMirror()
        }
    }

    // MARK: - The person's own changes

    /// `false` when a like of the post is already on its way.
    func beginLike(postID: String) -> Bool {
        postsChanged([postID])
        return core.beginLike(post: postID)
    }

    /// The like or unlike as the app shows it before the server's answer.
    func setLikes(_ likes: FeedLikes, postID: String) {
        core.setLikes(post: postID, likes: likes.spiral)
        postsChanged([postID])
        syncMirror()
    }

    /// The server's answer is recorded, so a page read in flight does not undo
    /// it; a refusal is not. What the stream said since the like began is newer.
    func endLike(postID: String, _ outcome: FeedLikeOutcome) {
        switch outcome {
        case .answered(let likes):
            core.endLike(post: postID, outcome: .answered(likes: likes.spiral))
        case .refused(let rollback):
            core.endLike(post: postID, outcome: .refused(rollback: rollback.spiral))
        }
        postsChanged([postID])
        syncMirror()
    }

    /// Out of Latest and the authors' lists; still readable by id. Shown again,
    /// it is where the server puts it: those lists are read again.
    func setHidden(_ hidden: Bool, postID: String) {
        core.setHidden(post: postID, hidden: hidden)
        postsChanged([postID])
        syncMirror()
    }

    /// The author deleted it.
    func removePost(_ postID: String) {
        setUnsentComment(FeedUnsentComment(), on: postID)
        core.removePost(post: postID)
        postsChanged([postID])
        syncMirror()
    }

    // MARK: - Posting (local echo)

    /// Shows the post at once as sending, then as the server made it. The key
    /// is the composer's: a retry, and a draft restored after the app closed,
    /// send the same one, so the server answers the post it already made.
    ///
    /// A row holds one text under one key, and what it shows is what it sends
    /// (defects 2026-11-25 § 3, W12 § 12.3). A failed post opened as an edit
    /// comes back with its key: unchanged, it keeps the key, so a lost answer is
    /// replayed rather than posted twice; changed, see `revisePendingPost`.
    @discardableResult
    func publishPost(text: String, idempotencyKey: UUID) async -> Result<FeedPost, FeedError> {
        var key = idempotencyKey.spiralKey
        if pendingPosts.contains(where: { $0.key == idempotencyKey && $0.delivery != .sending }) {
            key = revise(key, text: text).spiralKey
        } else if !pendingPosts.contains(where: { $0.key == idempotencyKey }) {
            postTexts[key] = (text, .now)
        }
        postResults[key] = nil
        core.publish(key: key)
        syncMirror()
        return await postResult(for: key)
    }

    /// Sends the row's own text under its own key.
    @discardableResult
    func retryPost(_ key: UUID) async -> Result<FeedPost, FeedError>? {
        postResults[key.spiralKey] = nil
        guard core.retryPost(key: key.spiralKey) else { return nil }
        syncMirror()
        return await postResult(for: key.spiralKey)
    }

    /// A failed post edited in the composer and kept as a draft: the row takes the
    /// edit, so neither its Retry sends the text the person changed nor its Discard
    /// deletes their edit. Returns the key the draft is kept under from now on.
    func revisePendingPost(_ key: UUID, text: String) -> UUID {
        guard pendingPosts.contains(where: { $0.key == key && $0.delivery != .sending }) else { return key }
        let revised = revise(key.spiralKey, text: text)
        syncMirror()
        return revised
    }

    /// The edit given up (Discard, or the text cleared): the row as the composer
    /// opened it, so the discarded text is never left to Retry. `false` when the
    /// row is gone or sending.
    @discardableResult
    func restorePendingPost(_ original: FeedPendingPost, from key: UUID) -> Bool {
        guard core.restorePost(original: original.key.spiralKey, from: key.spiralKey) else { return false }
        postTexts[original.key.spiralKey] = (original.text, original.createdAt)
        syncMirror()
        return true
    }

    /// Its send is on its way: the key and the draft kept under it are the post's until the send ends.
    func isSending(_ key: UUID) -> Bool {
        core.pendingPosts().contains { $0.key == key.spiralKey && $0.delivery == .sending }
    }

    /// The person gave up on it: the draft goes with it.
    func discardPost(_ key: UUID) {
        _ = core.discardPost(key: key.spiralKey)
        syncMirror()
    }

    /// The row with this text, and the key it is under: the core keeps a key never sent, and
    /// moves a sent one's new text to a key of its own (its old text may be on the server). A draft
    /// kept under the old key moves with it, there and then (the core leaves that to the app).
    private func revise(_ key: String, text: String) -> UUID {
        guard let oldKey = UUID(uuidString: key) else { return UUID() }
        guard postTexts[key]?.text != text else { return oldKey }
        let createdAt = postTexts[key]?.createdAt ?? .now
        let revised = core.revisePost(key: key, newKey: UUID().spiralKey)
        postTexts[revised] = (text, createdAt)
        guard revised != key, let newKey = UUID(uuidString: revised) else { return oldKey }
        sendErrors[revised] = sendErrors[key]
        if feedService.draft()?.idempotencyKey == oldKey {
            feedService.saveDraft(FeedDraft(text: text, idempotencyKey: newKey))
        }
        return newKey
    }

    /// The answer to the send under `key`, once it came or the row stopped sending without one; for a made post, once
    /// its draft deletion was performed too.
    private func postResult(for key: String) async -> Result<FeedPost, FeedError> {
        if let result = postResults[key], !isSending(key), !draftDeletionsOnTheirWay.contains(key) {
            return result
        }
        return await withCheckedContinuation { postWaiters[key, default: []].append($0) }
    }

    // MARK: - Comments (local echo)

    /// Shows the comment at once as sending, then as the server made it. One
    /// key per comment: a retry sends the same text with the same key.
    @discardableResult
    func sendComment(postID: String, text: String, replyTo: FeedCommentReply?, author: FeedAuthor,
                     idempotencyKey: UUID = UUID()) async -> Result<FeedComment, FeedError> {
        let key = idempotencyKey.spiralKey
        commentResults[key] = nil
        if commentDrafts[key] != nil, core.retryComment(key: key) {
            // A failed one sent again with its own text.
        } else {
            commentDrafts[key] = FeedPendingComment(key: idempotencyKey, postID: postID, text: text, replyTo: replyTo,
                                                    author: author, createdAt: .now, delivery: .sending)
            core.sendComment(key: key, post: postID)
        }
        postsChanged([postID])
        syncMirror()
        if let result = commentResults[key], !isCommentSending(key) {
            return result
        }
        return await withCheckedContinuation { commentWaiters[key, default: []].append($0) }
    }

    @discardableResult
    func retryComment(_ key: UUID) async -> Result<FeedComment, FeedError>? {
        guard let pending = commentDrafts[key.spiralKey], pendingComments.contains(where: { $0.key == key && $0.delivery != .sending }) else { return nil }
        return await sendComment(postID: pending.postID, text: pending.text, replyTo: pending.replyTo, author: pending.author, idempotencyKey: key)
    }

    func discardComment(_ key: UUID) {
        postsChanged(commentDrafts[key.spiralKey].map { [$0.postID] } ?? [])
        _ = core.discardComment(key: key.spiralKey)
        syncMirror()
    }

    /// The comment it answers is gone: its Retry sends the same text without the reply. The server kept nothing under the key.
    func dropReply(ofComment key: UUID) {
        commentDrafts[key.spiralKey]?.replyTo = nil
        syncMirror()
    }

    /// Deleted by the person; replies to it lose their "replying to", as on the server.
    func removeComment(_ commentID: String, postID: String) {
        core.removeComment(comment: commentID, post: postID)
        postsChanged([postID])
        commentsChanged(onPost: postID)
        syncMirror()
    }

    private func isSending(_ key: String) -> Bool {
        core.pendingPosts().contains { $0.key == key && $0.delivery == .sending }
    }

    private func isCommentSending(_ key: String) -> Bool {
        core.pendingComments().contains { $0.key == key && $0.delivery == .sending }
    }

    // MARK: - The mirror

    /// Content read for posts: kept, and followed in the core.
    private func hold(_ newPosts: [FeedPost]) {
        for post in newPosts {
            postContents[post.id] = post
            follow(.post(id: post.id), key: "post|\(post.id)", postID: post.id)
        }
        postsChanged(newPosts.map(\.id))
    }

    private func follow(list: FeedListID) {
        if case .comments(let postID) = list {
            follow(.list(list: list.spiral), key: "list|\(list)") { [weak self] in self?.commentsChanged(onPost: postID) }
        } else {
            follow(.list(list: list.spiral), key: "list|\(list)")
        }
    }

    /// The core tells when a view's value changes, the stream's changes included; the mirror reads it then. A post's
    /// view says which post changed, so the mirror reads only that one.
    private func follow(_ view: SpiralFeedView, key: String, postID: String? = nil, onChange: (@MainActor () -> Void)? = nil) {
        guard subscriptions[key] == nil else { return }
        subscriptions[key] = try? core.subscribe(view: view, listener: FeedChangeListener(onTheirWay: noticesOnTheirWay) { [weak self] in
            if let postID {
                self?.postsChanged([postID])
            }
            onChange?()
            self?.scheduleSync()
        })
    }

    /// Once per turn of the main actor, however many views changed.
    private func scheduleSync() {
        guard !isSyncScheduled else { return }
        isSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.isSyncScheduled = false
                self?.syncMirror()
            }
        }
    }

    /// What screens render, from the core's values over the content this store holds.
    func syncMirror() {
        var updatedPosts = posts
        let changed = changedPostIDs
        changedPostIDs = []
        for id in changed {
            updatedPosts[id] = postContents[id].flatMap { content in core.post(id: id).map(content.applying) }
        }
        if updatedPosts != posts {
            posts = updatedPosts
        }

        var updatedComments = comments
        let changedComments = changedCommentIDs
        changedCommentIDs = []
        for id in changedComments {
            updatedComments[id] = commentContents[id].flatMap { content in
                core.comment(id: id).map { values in values.replyTo == nil && content.replyTo != nil ? content.withoutReply : content }
            }
        }
        if updatedComments != comments {
            comments = updatedComments
        }

        var updatedLists: [FeedListID: FeedStoreList] = [:]
        for list in knownLists {
            if let view = core.list(list: list.spiral) {
                updatedLists[list] = FeedStoreList(ids: view.ids, nextCursor: view.nextCursor)
            }
        }
        if updatedLists != lists {
            lists = updatedLists
        }

        let updatedPending = core.pendingPosts().compactMap { pending -> FeedPendingPost? in
            guard let key = UUID(uuidString: pending.key), let text = postTexts[pending.key] else { return nil }
            return FeedPendingPost(key: key, text: text.text, createdAt: text.createdAt, delivery: delivery(pending.delivery, key: pending.key))
        }
        if updatedPending != pendingPosts {
            pendingPosts = updatedPending
        }
        let updatedPendingComments = core.pendingComments().compactMap { pending -> FeedPendingComment? in
            guard var comment = commentDrafts[pending.key] else { return nil }
            comment.delivery = delivery(pending.delivery, key: pending.key)
            return comment
        }
        if updatedPendingComments != pendingComments {
            pendingComments = updatedPendingComments
        }

        let count = min(Int(core.newPostsCount()), Self.newPostsCap)
        if count != newPostsCount {
            newPostsCount = count
        }
        var status = core.status().map(PlatformSyncStatus.init)
        #if DEBUG
        status = previewSyncStatus ?? status
        #endif
        if status != syncStatus {
            syncStatus = status
        }
        answerWaiters()
    }

    private func delivery(_ delivery: SpiralDelivery, key: String) -> FeedDelivery {
        switch delivery {
        case .sending:
            .sending
        case .failed(let code):
            .failed(sendErrors[key] ?? FeedError(spiralCode: code))
        }
    }

    /// A send that stopped sending answers whoever waits: with its answer, or, when the runner was replaced, as failed.
    private func answerWaiters() {
        for (key, waiters) in postWaiters where !isSending(key) && !draftDeletionsOnTheirWay.contains(key) {
            postWaiters[key] = nil
            let result = postResults[key] ?? .failure(sendErrors[key] ?? FeedError(spiralCode: "abandoned"))
            waiters.forEach { $0.resume(returning: result) }
        }
        for (key, waiters) in commentWaiters where !isCommentSending(key) {
            commentWaiters[key] = nil
            let result = commentResults[key] ?? .failure(sendErrors[key] ?? FeedError(spiralCode: "abandoned"))
            waiters.forEach { $0.resume(returning: result) }
        }
    }

    /// Work this store does next without being asked: reads and sends running, a sync of the mirror scheduled, the
    /// core's effects and notices on their way to the main queue. Tests wait on it (`settle`); what the core decided
    /// and its driver hasn't handed over yet is not seen (the FFI has no flush, and the feed core no `is_reading`).
    var hasWorkOnItsWay: Bool {
        !rereadTasks.isEmpty || isSyncScheduled || noticesOnTheirWay.count > 0 || (effects?.feedBatchesOnTheirWay ?? 0) > 0
    }

    /// Each read and send is kept until it ends, for tests to wait on.
    private func track(_ operation: @escaping @MainActor @Sendable () async -> Void) {
        let id = UUID()
        rereadTasks[id] = Task { [weak self] in
            await operation()
            self?.rereadTasks[id] = nil
        }
    }

    /// The core's number for a screen.
    private static func owner(_ owner: AnyObject) -> UInt64 {
        UInt64(UInt(bitPattern: ObjectIdentifier(owner).hashValue))
    }
}

// MARK: - The core's terms

/// A list's read is answered by its screen, which wrote the page already: kept or failed.
private final nonisolated class FeedListAnswer: SpiralFeedListAnswerer {
    private let answer: SpiralFeedListAnswer

    init(_ answer: SpiralFeedListAnswer) {
        self.answer = answer
    }

    func answer(held: SpiralFeedListValues?) -> SpiralFeedListAnswer {
        answer
    }
}

/// Tells that a view's value changed; the store reads the value itself, on the main actor.
private final nonisolated class FeedChangeListener: SpiralFeedListener {
    private let onChange: @MainActor () -> Void
    private let onTheirWay: WorkOnItsWay

    init(onTheirWay: WorkOnItsWay, _ onChange: @escaping @MainActor () -> Void) {
        self.onTheirWay = onTheirWay
        self.onChange = onChange
    }

    func onUpdate(value: SpiralFeedViewValue) {
        onTheirWay.begin()
        DispatchQueue.main.async { [onChange, onTheirWay] in
            MainActor.assumeIsolated { onChange() }
            onTheirWay.end()
        }
    }
}

/// A count of hand-overs from the SDK's threads to the main queue that haven't run yet.
final nonisolated class WorkOnItsWay: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0

    var count: Int {
        lock.withLock { stored }
    }

    func begin() {
        lock.withLock { stored += 1 }
    }

    func end() {
        lock.withLock { stored -= 1 }
    }
}

extension FeedListID {
    nonisolated var spiral: SpiralFeedList {
        switch self {
        case .latest: .latest
        case .author(let userID): .author(author: userID)
        case .ownPosts: .ownPosts
        case .comments(let postID): .comments(post: postID)
        case .activity: .activity
        case .likers(let postID): .likers(post: postID)
        case .notices: .notices
        }
    }

    nonisolated init(_ list: SpiralFeedList) {
        switch list {
        case .latest: self = .latest
        case .author(let author): self = .author(userID: author)
        case .ownPosts: self = .ownPosts
        case .comments(let post): self = .comments(postID: post)
        case .activity: self = .activity
        case .likers(let post): self = .likers(postID: post)
        case .notices: self = .notices
        }
    }
}

private extension FeedPost {
    nonisolated var spiralValues: SpiralPostValues {
        SpiralPostValues(id: id, authorId: author.userID, isAuthor: viewer.isAuthor, state: state.spiral,
                         counts: SpiralCounts(likes: Int64(counts.likes), comments: Int64(counts.comments), shares: Int64(counts.shares)),
                         liked: viewer.liked, hidden: viewer.hidden)
    }

    nonisolated func applying(_ values: SpiralPostValues) -> FeedPost {
        var post = self
        post.state = FeedPostState(values.state)
        post.counts = FeedCounts(likes: Int(values.counts.likes), comments: Int(values.counts.comments), shares: Int(values.counts.shares))
        post.viewer.liked = values.liked
        post.viewer.hidden = values.hidden
        return post
    }
}

private extension FeedComment {
    nonisolated var spiralValues: SpiralCommentValues {
        SpiralCommentValues(id: id, isVisible: state == .visible, replyTo: replyTo?.id)
    }
}

private extension FeedPostState {
    nonisolated var spiral: SpiralPostState {
        switch self {
        case .visible: .visible
        case .held: .held
        case .hiddenAuthor: .hiddenAuthor
        case .removed: .removed
        case .other("gone"): .gone
        case .other(let name): .other(name: name)
        }
    }

    nonisolated init(_ state: SpiralPostState) {
        switch state {
        case .visible: self = .visible
        case .held: self = .held
        case .hiddenAuthor: self = .hiddenAuthor
        case .removed: self = .removed
        case .gone: self = .other("gone")
        case .other(let name): self = .other(name)
        }
    }
}

private extension FeedLikes {
    nonisolated var spiral: SpiralLikes {
        SpiralLikes(likes: Int64(likes), liked: liked)
    }
}

extension UUID {
    /// The core's spelling of a key: lower-case.
    nonisolated var spiralKey: String {
        uuidString.lowercased()
    }
}

extension PlatformSyncStatus {
    nonisolated init(_ status: SpiralSyncStatus) {
        switch status {
        case .updating: self = .updating
        case .noConnection: self = .noConnection
        }
    }
}

extension FeedError {
    /// The core's name of a failure: the core only tells failures apart by it.
    nonisolated var spiralCode: String {
        switch self {
        case .idempotencyKeyReused: "idempotency_key_reused"
        case .notFound: "not_found"
        // The service's error stays with the store, by key; the core needs only that it failed.
        default: "failed"
        }
    }

    /// A failure the core named without the app's answer: the key reused, or a runner replaced ("abandoned").
    nonisolated init(spiralCode code: String) {
        switch code {
        case "idempotency_key_reused": self = .idempotencyKeyReused
        case "not_found": self = .notFound
        default: self = .transport
        }
    }
}
