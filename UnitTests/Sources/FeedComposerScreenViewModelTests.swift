//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: feed (Brief 0082). The text composer (lane I2): one key per
// session through every retry, a failure that never looks posted, the rules
// sheet on `409` or "Update Spiral" for newer rules, the link warning and the
// daily cap from the standing, and a draft kept until it is posted.
//

import Combine
import Foundation
@testable import Spiral
import Testing

@MainActor
struct FeedComposerScreenViewModelTests {
    private let service = FeedServiceMock()

    private static let trusted = FeedStanding(rulesVersion: FeedRules.version, rulesAccepted: true,
                                              postsPerDay: 30, postsToday: 0, suspendedUntil: nil)

    init() {
        service.draftReturnValue = nil
        service.standingReturnValue = .success(Self.trusted)
    }

    private static let draftSaveDelay = Duration.milliseconds(20)

    private func makeViewModel(text: String = "Hello feed",
                               clientProxy: ClientProxyMock = ClientProxyMock(.init(userID: "@me:spiral.md"))) -> FeedComposerScreenViewModel {
        let viewModel = FeedComposerScreenViewModel(feedService: service, store: FeedStore.standalone(feedService: service, currentUserID: "@me:spiral.md"),
                                                    clientProxy: clientProxy, mediaProvider: MediaProviderMock(.init()), draftSaveDelay: Self.draftSaveDelay)
        viewModel.context.text = text
        return viewModel
    }

    /// What the composer handed on: the sheet closes and the store sends it (decision 289).
    private func sent(by viewModel: FeedComposerScreenViewModel, _ action: () async -> Void) async -> (text: String, key: UUID)? {
        var sent: (String, UUID)?
        let cancellable = viewModel.actionsPublisher.sink { action in
            if case .send(let text, let key) = action { sent = (text, key) }
        }
        await action()
        _ = cancellable
        return sent
    }

    // MARK: - The byline

    /// A name or photo changed elsewhere reaches a composer already open.
    @Test
    func theBylineFollowsAChangedProfile() async throws {
        let profile = CurrentValueSubject<UserProfile, Never>(UserProfile(userID: "@me:spiral.md", displayName: "Before"))
        let clientProxy = ClientProxyMock(.init(userID: "@me:spiral.md"))
        clientProxy.userProfilePublisher = profile.asCurrentValuePublisher()
        let viewModel = makeViewModel(clientProxy: clientProxy)
        #expect(viewModel.context.viewState.ownProfile?.displayName == "Before")

        let changed = deferFulfillment(viewModel.context.observe(\.viewState.ownProfile)) { $0?.displayName == "After" }
        profile.send(UserProfile(userID: "@me:spiral.md", displayName: "After"))
        try await changed.fulfill()
    }

    // MARK: - The key

    /// Decision 289: posting closes the composer at once; the draft is kept with the key until the store has the post.
    @Test
    func postingHandsTheTextAndItsKeyOnAndKeepsTheDraft() async throws {
        let viewModel = makeViewModel()

        let sent = await sent(by: viewModel) { await viewModel.post() }

        #expect(sent?.text == "Hello feed")
        #expect(sent?.key == viewModel.idempotencyKey)
        #expect(service.saveDraftReceivedDraft == FeedDraft(text: "Hello feed", idempotencyKey: viewModel.idempotencyKey))
        #expect(service.deleteDraftCallsCount == 0)
        #expect(!service.createPostTextIdempotencyKeyCalled)
    }

    @Test
    func aRestoredDraftReplaysItsKeyAndText() async throws {
        let key = UUID()
        service.draftReturnValue = FeedDraft(text: "Written before the app closed", idempotencyKey: key)

        let viewModel = FeedComposerScreenViewModel(feedService: service, store: FeedStore.standalone(feedService: service, currentUserID: "@me:spiral.md"),
                                                    clientProxy: ClientProxyMock(.init(userID: "@me:spiral.md")), mediaProvider: MediaProviderMock(.init()))
        #expect(viewModel.context.text == "Written before the app closed")
        let sent = await sent(by: viewModel) { await viewModel.post() }

        #expect(sent?.key == key)
        #expect(sent?.text == "Written before the app closed")
    }

    // MARK: - A draft whose post is on its way or failed (defects 2026-11-25 § 3, W12 § 12.3)

    /// The composer over the session's store, which says whether the draft's key is sending or failed.
    private func makeViewModel(store: FeedStore) -> FeedComposerScreenViewModel {
        FeedComposerScreenViewModel(feedService: service, store: store, clientProxy: ClientProxyMock(.init(userID: "@me:spiral.md")),
                                    mediaProvider: MediaProviderMock(.init()), draftSaveDelay: Self.draftSaveDelay)
    }

    /// A post whose send is held open by `gate`, with its draft kept as the composer kept it.
    private func sendingPost(_ text: String, key: UUID, gate: FeedReadGate) async -> (FeedStore, Task<Void, Never>) {
        let store = FeedStore.standalone(feedService: service, currentUserID: "@me:spiral.md")
        service.keepsOneDraft(FeedDraft(text: text, idempotencyKey: key))
        service.createPostTextIdempotencyKeyClosure = { _, _ in
            await gate.wait()
            return .failure(.transport)
        }
        let sending = Task { _ = await store.publishPost(text: text, idempotencyKey: key) }
        await feedEventually("The post is on its way") { store.pendingPosts.first?.delivery == .sending }
        return (store, sending)
    }

    /// Android's rule: the text of a post on its way is not an unsent draft, so the composer
    /// opens blank under a key of its own, and closing it leaves that post's draft alone.
    @Test
    func aDraftWhoseKeyIsSendingOpensBlankWithANewKey() async {
        let key = UUID()
        let gate = FeedReadGate()
        let (store, sending) = await sendingPost("My address is 5 Elm St", key: key, gate: gate)

        let viewModel = makeViewModel(store: store)

        #expect(viewModel.context.text.isEmpty, "The sending post's text is not shown as an unsent draft")
        #expect(viewModel.idempotencyKey != key)

        viewModel.stop()
        #expect(service.deleteDraftCallsCount == 0, "The sending post's draft stays until its send ends")
        #expect(service.draftReturnValue == FeedDraft(text: "My address is 5 Elm St", idempotencyKey: key))

        gate.open()
        await sending.value
    }

    /// A second post written while the first is on its way goes under its own key and leaves the first as it was.
    @Test
    func postingWhileAPostIsSendingLeavesThatPostAlone() async throws {
        let key = UUID()
        let gate = FeedReadGate()
        let (store, sending) = await sendingPost("First", key: key, gate: gate)

        let viewModel = makeViewModel(store: store)
        viewModel.context.text = "Second"
        let sent = try #require(await sent(by: viewModel) { await viewModel.post() })

        #expect(sent.text == "Second")
        #expect(sent.key != key)
        #expect(store.pendingPosts.first { $0.key == key }?.text == "First")
        #expect(store.pendingPosts.first { $0.key == key }?.delivery == .sending)

        gate.open()
        await sending.value
    }

    /// Scenario A through the composer: a failed post opens as an edit; once the text is
    /// changed it goes under a new key, replaces its row, and Retry publishes the edit.
    @Test
    func anEditedFailedPostGoesUnderANewKeyAndRetryPublishesTheEdit() async throws {
        let old = "My address is 5 Elm St"
        let edit = "Meet me downtown"
        let store = FeedStore.standalone(feedService: service, currentUserID: "@me:spiral.md")
        service.keepsOneDraft()
        service.createPostTextIdempotencyKeyReturnValue = .failure(.transport)

        let first = makeViewModel(store: store)
        first.context.text = old
        let firstSent = try #require(await sent(by: first) { await first.post() })
        await store.publishPost(text: firstSent.text, idempotencyKey: firstSent.key)
        #expect(store.pendingPosts.first?.delivery == .failed(.transport))

        let second = makeViewModel(store: store)
        #expect(second.context.text == old, "A failed post opens as an edit")
        second.context.text = edit
        let secondSent = try #require(await sent(by: second) { await second.post() })
        await store.publishPost(text: secondSent.text, idempotencyKey: secondSent.key)

        let invocations = service.createPostTextIdempotencyKeyReceivedInvocations
        #expect(invocations.map(\.text) == [old, edit])
        #expect(invocations.last?.idempotencyKey != firstSent.key, "A changed text gets a new key")
        #expect(store.pendingPosts.map(\.text) == [edit], "The edit replaces the failed row")
        let row = try #require(store.pendingPosts.first)
        #expect(service.draftReturnValue == FeedDraft(text: edit, idempotencyKey: row.key))

        let made = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000741", author: FeedPreviewData.ann, minutesAgo: 0, text: edit, isAuthor: true)
        service.createPostTextIdempotencyKeyReturnValue = .success(made)
        await store.retryPost(row.key)

        #expect(service.createPostTextIdempotencyKeyReceivedInvocations.last?.text == edit)
        #expect(!service.createPostTextIdempotencyKeyReceivedInvocations.dropFirst().contains { $0.text == old })
        #expect(store.pendingPosts.isEmpty)
        #expect(service.draftReturnValue == nil, "Published: the draft goes")
    }

    /// While another post is on its way, a pause in the typing does not take its draft's slot.
    @Test
    func typingWhileAPostIsSendingLeavesItsDraftAlone() async throws {
        let key = UUID()
        let gate = FeedReadGate()
        let (store, sending) = await sendingPost("First", key: key, gate: gate)

        let viewModel = makeViewModel(store: store)
        viewModel.context.text = "Second"
        viewModel.context.send(viewAction: .textChanged)
        try await Task.sleep(for: Self.draftSaveDelay * 10)

        #expect(!service.saveDraftCalled)
        #expect(service.draftReturnValue == FeedDraft(text: "First", idempotencyKey: key))

        gate.open()
        await sending.value
    }

    /// Save draft while another post is on its way: the person asked, so their text is kept, under the composer's own key.
    @Test
    func savingADraftWhileAPostIsSendingKeepsItUnderItsOwnKey() async throws {
        let key = UUID()
        let gate = FeedReadGate()
        let (store, sending) = await sendingPost("First", key: key, gate: gate)

        let viewModel = makeViewModel(store: store)
        viewModel.context.text = "Second"
        viewModel.context.send(viewAction: .cancel)
        let alert = try #require(viewModel.context.alertInfo)
        alert.verticalButtons?.first?.action?()

        #expect(service.draftReturnValue == FeedDraft(text: "Second", idempotencyKey: viewModel.idempotencyKey))
        #expect(viewModel.idempotencyKey != key)
        #expect(store.pendingPosts.map(\.text) == ["First"])
        #expect(store.pendingPosts.first?.delivery == .sending)

        gate.open()
        await sending.value
    }

    /// Discard while another post is on its way discards this composer's text, never that post's draft.
    @Test
    func discardingWhileAPostIsSendingLeavesItsDraftAlone() async throws {
        let key = UUID()
        let gate = FeedReadGate()
        let (store, sending) = await sendingPost("First", key: key, gate: gate)

        let viewModel = makeViewModel(store: store)
        viewModel.context.text = "Second"
        viewModel.context.send(viewAction: .cancel)
        let alert = try #require(viewModel.context.alertInfo)
        alert.verticalButtons?.last?.action?()
        viewModel.stop()

        #expect(service.deleteDraftCallsCount == 0)
        #expect(service.draftReturnValue == FeedDraft(text: "First", idempotencyKey: key))

        gate.open()
        await sending.value
    }

    /// A failed post opened as an edit and kept with Save draft: the row takes the edit, so its
    /// Retry publishes the edit and never the old text, and the edit is not deleted with it
    /// (review of `b4bca8320`, finding 2).
    @Test
    func anEditOfAFailedPostKeptAsADraftIsWhatTheRowRetries() async throws {
        let old = "My address is 5 Elm St"
        let edit = "Meet me downtown"
        let (store, firstKey) = try await failedPost(old)

        let viewModel = makeViewModel(store: store)
        #expect(viewModel.context.text == old)
        viewModel.context.text = edit
        viewModel.context.send(viewAction: .cancel)
        let alert = try #require(viewModel.context.alertInfo)
        alert.verticalButtons?.first?.action?()

        let row = try #require(store.pendingPosts.first)
        #expect(store.pendingPosts.map(\.text) == [edit])
        #expect(row.key != firstKey, "The old key may have made the old text on the server")
        #expect(service.draftReturnValue == FeedDraft(text: edit, idempotencyKey: row.key))

        let made = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000742", author: FeedPreviewData.ann, minutesAgo: 0, text: edit, isAuthor: true)
        service.createPostTextIdempotencyKeyReturnValue = .success(made)
        await store.retryPost(row.key)

        #expect(service.createPostTextIdempotencyKeyReceivedInvocations.map(\.text) == [old, edit])
        #expect(store.pendingPosts.isEmpty)
        #expect(service.draftReturnValue == nil)
    }

    /// The same edit kept by the typing pause and a close from outside: the row's Discard
    /// throws away what the row shows, which is the edit, and no Retry is left to send the old text.
    @Test
    func anEditOfAFailedPostKeptOnCloseIsWhatTheRowShows() async throws {
        let old = "My address is 5 Elm St"
        let (store, firstKey) = try await failedPost(old)

        let viewModel = makeViewModel(store: store)
        viewModel.context.text = "Meet"
        viewModel.context.send(viewAction: .textChanged)
        try await Task.sleep(for: Self.draftSaveDelay * 10)
        viewModel.context.text = "Meet me downtown"
        viewModel.stop()

        let row = try #require(store.pendingPosts.first)
        #expect(store.pendingPosts.map(\.text) == ["Meet me downtown"])
        #expect(row.key != firstKey)
        #expect(row.key == viewModel.idempotencyKey, "Rekeyed once: the new key was never sent")
        #expect(service.draftReturnValue == FeedDraft(text: "Meet me downtown", idempotencyKey: row.key))

        store.discardPost(row.key)
        #expect(store.pendingPosts.isEmpty)
        #expect(service.createPostTextIdempotencyKeyReceivedInvocations.map(\.text) == [old])
    }

    /// The edit was kept by the typing pause, then given up with Discard: the row is the
    /// post as it was, never the discarded text with Retry (review round 2 on `7e2dd8e46`).
    @Test
    func discardingAnEditOfAFailedPostPutsThePostBack() async throws {
        let original = "Meet at 5"
        let (store, firstKey) = try await failedPost(original)
        let viewModel = try await autosavedEdit(of: store, original: original)

        viewModel.context.send(viewAction: .cancel)
        let alert = try #require(viewModel.context.alertInfo)
        alert.verticalButtons?.last?.action?()
        viewModel.stop()

        try await expectThePostIsBack(original, key: firstKey, in: store)
    }

    /// The same when the text is cleared after the pause: blank is no edit.
    @Test
    func clearingAnEditOfAFailedPostPutsThePostBack() async throws {
        let original = "Meet at 5"
        let (store, firstKey) = try await failedPost(original)
        let viewModel = try await autosavedEdit(of: store, original: original)

        viewModel.context.text = ""
        viewModel.context.send(viewAction: .textChanged)
        try await Task.sleep(for: Self.draftSaveDelay * 10)
        #expect(store.pendingPosts.map(\.text) == [original])
        viewModel.stop()

        try await expectThePostIsBack(original, key: firstKey, in: store)
    }

    /// The failed post went out again (its Retry) while the composer edits it: its key and
    /// draft are the send's, and the edit is kept under a key of its own.
    @Test
    func anEditOfAPostSendingAgainNeverTakesItsKey() async throws {
        let old = "My address is 5 Elm St"
        let (store, firstKey) = try await failedPost(old)
        let viewModel = makeViewModel(store: store)
        let gate = FeedReadGate()
        service.createPostTextIdempotencyKeyClosure = { _, _ in
            await gate.wait()
            return .failure(.transport)
        }
        let retrying = Task { _ = await store.retryPost(firstKey) }
        await feedEventually("The post is on its way again") { store.isSending(firstKey) }

        viewModel.context.text = "Meet me downtown"
        viewModel.context.send(viewAction: .textChanged)
        try await Task.sleep(for: Self.draftSaveDelay * 10)
        #expect(service.draftReturnValue == FeedDraft(text: old, idempotencyKey: firstKey), "The pause leaves the send's draft alone")

        viewModel.context.send(viewAction: .cancel)
        let alert = try #require(viewModel.context.alertInfo)
        alert.verticalButtons?.first?.action?()

        #expect(viewModel.idempotencyKey != firstKey)
        #expect(service.draftReturnValue == FeedDraft(text: "Meet me downtown", idempotencyKey: viewModel.idempotencyKey))
        #expect(store.pendingPosts.map(\.text) == [old])
        #expect(store.pendingPosts.map(\.key) == [firstKey])

        gate.open()
        await retrying.value
    }

    /// Text too long to post is kept as typed, and the row keeps the last text it can send;
    /// that row's Retry does not delete the longer draft.
    @Test
    func anEditTooLongToPostIsKeptAsADraftAndLeavesTheRow() async throws {
        let old = "Meet at 5"
        let (store, firstKey) = try await failedPost(old)
        let viewModel = makeViewModel(store: store)
        let long = String(repeating: "a", count: FeedPostText.maximumLength + 1)
        viewModel.context.text = long
        viewModel.context.send(viewAction: .cancel)
        let alert = try #require(viewModel.context.alertInfo)
        alert.verticalButtons?.first?.action?()

        #expect(store.pendingPosts.map(\.text) == [old])
        #expect(store.pendingPosts.map(\.key) == [firstKey])
        #expect(service.draftReturnValue == FeedDraft(text: long, idempotencyKey: firstKey))

        let made = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000743", author: FeedPreviewData.ann, minutesAgo: 0, text: old, isAuthor: true)
        service.createPostTextIdempotencyKeyReturnValue = .success(made)
        await store.retryPost(firstKey)

        #expect(store.pendingPosts.isEmpty)
        #expect(service.draftReturnValue == FeedDraft(text: long, idempotencyKey: firstKey), "The person's longer text stays")
    }

    /// Opened blank beside a post on its way that failed meanwhile: closing blank, or
    /// discarding other text, leaves that post's draft, its text's only copy past a
    /// relaunch (review round 3 on `019cdff57`).
    @Test
    func aComposerOpenedBesideAPostThatFailedLeavesItsDraft() async throws {
        for discardsText in [false, true] {
            let key = UUID()
            let gate = FeedReadGate()
            let (store, sending) = await sendingPost("First", key: key, gate: gate)
            let viewModel = makeViewModel(store: store)
            gate.open()
            await sending.value
            #expect(store.pendingPosts.first?.delivery == .failed(.transport))

            if discardsText {
                viewModel.context.text = "Second"
                viewModel.context.send(viewAction: .cancel)
                let alert = try #require(viewModel.context.alertInfo)
                alert.verticalButtons?.last?.action?()
            }
            viewModel.stop()

            #expect(service.deleteDraftCallsCount == 0)
            #expect(service.draftReturnValue == FeedDraft(text: "First", idempotencyKey: key))
        }
    }

    /// The edited post's Retry succeeded while the composer was open: its key is spent,
    /// so the composer's Post goes under a new one instead of meeting `key reused`.
    @Test
    func postingAfterTheEditedPostWasPublishedUsesANewKey() async throws {
        let old = "Meet at 5"
        let (store, firstKey) = try await failedPost(old)
        let viewModel = makeViewModel(store: store)
        #expect(viewModel.idempotencyKey == firstKey)

        let made = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000745", author: FeedPreviewData.ann, minutesAgo: 0, text: old, isAuthor: true)
        service.createPostTextIdempotencyKeyReturnValue = .success(made)
        await store.retryPost(firstKey)
        #expect(store.pendingPosts.isEmpty)

        viewModel.context.text = "Meet at 6"
        let sent = try #require(await sent(by: viewModel) { await viewModel.post() })

        #expect(sent.key != firstKey)
        #expect(sent.text == "Meet at 6")
        #expect(service.draftReturnValue == FeedDraft(text: "Meet at 6", idempotencyKey: sent.key))
    }

    /// A composer opened over the failed post, its edit kept by the typing pause.
    private func autosavedEdit(of store: FeedStore, original: String) async throws -> FeedComposerScreenViewModel {
        let viewModel = makeViewModel(store: store)
        #expect(viewModel.context.text == original)
        viewModel.context.text = "\(original), my address is 5 Elm St"
        viewModel.context.send(viewAction: .textChanged)
        try await Task.sleep(for: Self.draftSaveDelay * 10)
        #expect(store.pendingPosts.map(\.text) == ["\(original), my address is 5 Elm St"], "The row took the edit")
        return viewModel
    }

    /// The row and its draft are the post as it failed, and its Retry sends that, never the discarded edit.
    private func expectThePostIsBack(_ original: String, key: UUID, in store: FeedStore) async throws {
        let row = try #require(store.pendingPosts.first)
        #expect(store.pendingPosts.map(\.text) == [original])
        #expect(row.key == key, "Its own key: a lost answer is replayed, not posted twice")
        #expect(service.draftReturnValue == FeedDraft(text: original, idempotencyKey: key))

        let made = FeedPreviewData.post(id: "01933f2a-0000-7000-8000-000000000744", author: FeedPreviewData.ann, minutesAgo: 0, text: original, isAuthor: true)
        service.createPostTextIdempotencyKeyClosure = nil
        service.createPostTextIdempotencyKeyReturnValue = .success(made)
        await store.retryPost(row.key)
        #expect(!service.createPostTextIdempotencyKeyReceivedInvocations.contains { $0.text.contains("Elm St") })
        #expect(service.createPostTextIdempotencyKeyReceivedInvocations.map(\.idempotencyKey) == [key, key])
        #expect(store.pendingPosts.isEmpty)
    }

    /// A post that failed offline, its draft kept under its key as the composer left it.
    private func failedPost(_ text: String) async throws -> (FeedStore, UUID) {
        let store = FeedStore.standalone(feedService: service, currentUserID: "@me:spiral.md")
        service.keepsOneDraft()
        service.createPostTextIdempotencyKeyReturnValue = .failure(.transport)
        let first = makeViewModel(store: store)
        first.context.text = text
        let sent = try #require(await sent(by: first) { await first.post() })
        await store.publishPost(text: sent.text, idempotencyKey: sent.key)
        return (store, sent.key)
    }

    @Test
    func emptyOrTooLongTextIsNotSent() async throws {
        for text in ["   \n ", String(repeating: "a", count: FeedPostText.maximumLength + 1)] {
            let viewModel = makeViewModel(text: text)
            #expect(!viewModel.context.viewState.canPost)
            #expect(await sent(by: viewModel) { await viewModel.post() } == nil)
        }
    }

    struct Refusal: CustomTestStringConvertible {
        let error: FeedError
        let title: String
        var testDescription: String {
            error.description
        }
    }

    /// What a post on its way says when it was refused (the row on Latest).
    @Test(arguments: [
        Refusal(error: .linkRefused, title: UntranslatedL10n.screenFeedComposerErrorLinkRefusedTitle),
        Refusal(error: .duplicate, title: UntranslatedL10n.screenFeedComposerErrorDuplicateTitle),
        Refusal(error: .suspended, title: UntranslatedL10n.screenFeedComposerErrorSuspendedTitle),
        Refusal(error: .rateLimited(retryAfterSeconds: 90), title: UntranslatedL10n.screenFeedComposerErrorRateLimitedTitle),
        Refusal(error: .readOnly, title: UntranslatedL10n.screenFeedComposerErrorReadOnlyTitle),
        Refusal(error: .idempotencyKeyReused, title: UntranslatedL10n.screenFeedComposerErrorKeyReusedTitle),
        // Unknown refusals: the generic error.
        Refusal(error: .server(status: 422), title: UntranslatedL10n.screenFeedComposerErrorGenericTitle),
        Refusal(error: .forbidden, title: UntranslatedL10n.screenFeedComposerErrorSuspendedTitle),
        Refusal(error: .temporarilyUnavailable(retryAfterSeconds: nil), title: UntranslatedL10n.screenFeedComposerErrorGenericTitle),
        Refusal(error: .transport, title: UntranslatedL10n.screenFeedComposerErrorGenericTitle)
    ])
    func eachRefusalSaysWhatHappened(refusal: Refusal) {
        #expect(FeedComposerScreenViewModel.message(for: refusal.error).title == refusal.title)
    }

    @Test
    func aFeedThatIsOffSaysSoNotThatItCanBeRead() {
        let message = FeedComposerScreenViewModel.message(for: .unavailable)
        #expect(message.title == UntranslatedL10n.screenFeedUnavailableTitle)
        #expect(message.message == UntranslatedL10n.screenFeedComposerErrorUnavailableMessage)
        #expect(FeedComposerScreenViewModel.message(for: .readOnly).message == UntranslatedL10n.screenFeedComposerErrorReadOnlyMessage)
    }

    /// Only "no answer" blames the connection; a server's refusal says what it refused (L-b).
    @Test(arguments: [(FeedError.temporarilyUnavailable(retryAfterSeconds: 5), UntranslatedL10n.screenFeedComposerErrorTryShortlyMessage),
                      (.forbidden, UntranslatedL10n.screenFeedComposerErrorAccountRestrictedMessage),
                      (.server(status: 400), UntranslatedL10n.screenFeedComposerErrorNotAcceptedMessage),
                      (.unprocessable, UntranslatedL10n.screenFeedComposerErrorUnsupportedMessage),
                      (.server(status: 500), UntranslatedL10n.screenFeedComposerErrorServerMessage),
                      (.transport, UntranslatedL10n.screenFeedComposerErrorGenericMessage)])
    func aRefusalIsNotBlamedOnTheConnection(error: FeedError, message: String) {
        #expect(FeedComposerScreenViewModel.message(for: error).message == message)
        if error != .transport {
            #expect(message != UntranslatedL10n.screenFeedComposerErrorGenericMessage)
        }
    }

    /// The daily cap answers with the seconds to midnight UTC: that is said as
    /// the standing notice says it, not as ~1,440 minutes.
    @Test
    func aDailyCapSaysAfterMidnightUTC() {
        #expect(FeedComposerScreenViewModel.message(for: .rateLimited(retryAfterSeconds: 3600), dailyCap: 5).message
            == UntranslatedL10n.screenFeedComposerErrorRateLimitedMinutes(60))
        #expect(FeedComposerScreenViewModel.message(for: .rateLimited(retryAfterSeconds: 3601), dailyCap: 5).message
            == UntranslatedL10n.screenFeedComposerDailyCapNotice(5))
        #expect(FeedComposerScreenViewModel.message(for: .rateLimited(retryAfterSeconds: 86000), dailyCap: nil).message
            == UntranslatedL10n.screenFeedComposerErrorRateLimitedLater)

    }

    @Test
    func aRateLimitSaysWhenInWholeMinutes() {
        #expect(FeedComposerScreenViewModel.minutes(fromSeconds: 1) == 1)
        #expect(FeedComposerScreenViewModel.minutes(fromSeconds: 60) == 1)
        #expect(FeedComposerScreenViewModel.minutes(fromSeconds: 61) == 2)
        #expect(FeedComposerScreenViewModel.message(for: .rateLimited(retryAfterSeconds: 61)).message
            == UntranslatedL10n.screenFeedComposerErrorRateLimitedMinutes(2))
        #expect(FeedComposerScreenViewModel.message(for: .rateLimited(retryAfterSeconds: nil)).message
            == UntranslatedL10n.screenFeedComposerErrorRateLimitedLater)
    }

    // MARK: - Rules

    private static let rulesNotAccepted = FeedStanding(rulesVersion: FeedRules.version, rulesAccepted: false,
                                                       postsPerDay: 30, postsToday: 0, suspendedUntil: nil)

    /// The rules come before the post when the standing says they are not accepted; agreeing sends it with the same key.
    @Test
    func rulesNotAcceptedShowsTheRulesAndAgreeingPostsWithTheSameKey() async throws {
        let viewModel = makeViewModel()
        await setStanding(Self.rulesNotAccepted, on: viewModel)
        let held = await sent(by: viewModel) { await viewModel.post() }
        #expect(held == nil)
        #expect(viewModel.context.isPresentingRules)
        #expect(viewModel.context.alertInfo == nil)

        service.acceptRulesVersionReturnValue = .success(Self.trusted)
        let posted = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .send(_, let key) = action { key == viewModel.idempotencyKey } else { false }
        }
        viewModel.context.send(viewAction: .acceptRules)
        try await posted.fulfill()

        #expect(!viewModel.context.isPresentingRules)
        #expect(service.acceptRulesVersionReceivedVersion == FeedRules.version)
    }

    @Test
    func aFailedAgreeKeepsTheRulesAndPostsNothing() async throws {
        let viewModel = makeViewModel()
        await setStanding(Self.rulesNotAccepted, on: viewModel)
        await viewModel.post()
        service.acceptRulesVersionReturnValue = .failure(.transport)

        var actions = 0
        let cancellable = viewModel.actionsPublisher.sink { _ in actions += 1 }
        let failed = deferFulfillment(viewModel.context.observe(\.viewState.rulesAcceptFailed)) { $0 }
        viewModel.context.send(viewAction: .acceptRules)
        try await failed.fulfill()

        #expect(viewModel.context.isPresentingRules)
        #expect(actions == 0)
        _ = cancellable
    }

    @Test
    func notNowClosesTheRulesAndKeepsTheText() async throws {
        let viewModel = makeViewModel()
        await setStanding(Self.rulesNotAccepted, on: viewModel)
        await viewModel.post()

        viewModel.context.send(viewAction: .declineRules)

        #expect(!viewModel.context.isPresentingRules)
        #expect(viewModel.context.text == "Hello feed")
        #expect(!service.acceptRulesVersionCalled)
    }

    // MARK: - The keyboard after the rules

    /// Agreeing posts and closes the composer: the keyboard must not rise on the way out.
    @Test
    func agreeingLeavesTheKeyboardDown() async throws {
        let viewModel = makeViewModel()
        await setStanding(Self.rulesNotAccepted, on: viewModel)
        await viewModel.post()
        service.acceptRulesVersionReturnValue = .success(Self.trusted)

        let posted = deferFulfillment(viewModel.actionsPublisher) { if case .send = $0 { true } else { false } }
        viewModel.context.send(viewAction: .acceptRules)
        try await posted.fulfill()
        viewModel.context.send(viewAction: .rulesSheetDismissed)

        #expect(viewModel.context.viewState.focusEditorRequest == 0)
    }

    /// Not now keeps the composer: the keyboard comes back, once the sheet has gone.
    @Test
    func notNowBringsTheKeyboardBackOnceTheSheetHasClosed() async {
        let viewModel = makeViewModel()
        await setStanding(Self.rulesNotAccepted, on: viewModel)
        await viewModel.post()

        viewModel.context.send(viewAction: .declineRules)
        #expect(viewModel.context.viewState.focusEditorRequest == 0)

        viewModel.context.send(viewAction: .rulesSheetDismissed)
        #expect(viewModel.context.viewState.focusEditorRequest == 1)
    }

    /// A refused Agree keeps the composer too, with the text the person wrote.
    @Test
    func aRefusedAgreeBringsTheKeyboardBack() async throws {
        let viewModel = makeViewModel()
        await setStanding(Self.rulesNotAccepted, on: viewModel)
        await viewModel.post()
        service.acceptRulesVersionReturnValue = .failure(.rulesNotAccepted(currentVersion: nil))

        let closed = deferFulfillment(viewModel.context.observe(\.isPresentingRules)) { !$0 }
        viewModel.context.send(viewAction: .acceptRules)
        try await closed.fulfill()
        viewModel.context.send(viewAction: .rulesSheetDismissed)

        #expect(viewModel.context.viewState.focusEditorRequest == 1)
    }

    // MARK: - Rules versions

    @Test
    func newerRulesOnTheServerAskForAnUpdateInsteadOfTheSheet() async throws {
        let viewModel = makeViewModel()
        await setStanding(FeedStanding(rulesVersion: "2099-01-01", rulesAccepted: false, postsPerDay: 30, postsToday: 0, suspendedUntil: nil), on: viewModel)

        let sent = await sent(by: viewModel) { await viewModel.post() }

        #expect(sent == nil)
        #expect(!viewModel.context.isPresentingRules)
        #expect(viewModel.context.alertInfo?.id == .updateRequired)
        #expect(viewModel.context.text == "Hello feed")
    }

    /// The alert waits for the rules sheet to finish closing: set in the same
    /// tick as the sheet's close, SwiftUI drops it.
    @Test
    func aRefusedAgreeWithNewerRulesAsksForAnUpdateOnceTheSheetHasClosed() async throws {
        let viewModel = makeViewModel()
        await setStanding(Self.rulesNotAccepted, on: viewModel)
        await viewModel.post()
        #expect(viewModel.context.isPresentingRules)
        service.acceptRulesVersionReturnValue = .failure(.rulesNotAccepted(currentVersion: "2099-01-01"))

        let closed = deferFulfillment(viewModel.context.observe(\.isPresentingRules)) { !$0 }
        viewModel.context.send(viewAction: .acceptRules)
        try await closed.fulfill()
        #expect(viewModel.context.alertInfo == nil)

        viewModel.context.send(viewAction: .rulesSheetDismissed)
        #expect(viewModel.context.alertInfo?.id == .updateRequired)
    }

    /// Rules the server refuses without naming newer ones are not the app's
    /// fault: "Update Spiral" would send the person to an update that changes nothing.
    /// `2026-10-27` is a server from before the app's rules, which refuses them and names its own.
    @Test(arguments: [String?.none, "2026-10-27", FeedRules.version])
    func aRefusedAgreeWithoutNewerRulesSaysPostingIsPaused(serverVersion: String?) async throws {
        let viewModel = makeViewModel()
        await setStanding(Self.rulesNotAccepted, on: viewModel)
        await viewModel.post()
        service.acceptRulesVersionReturnValue = .failure(.rulesNotAccepted(currentVersion: serverVersion))

        let closed = deferFulfillment(viewModel.context.observe(\.isPresentingRules)) { !$0 }
        viewModel.context.send(viewAction: .acceptRules)
        try await closed.fulfill()
        viewModel.context.send(viewAction: .rulesSheetDismissed)

        #expect(viewModel.context.alertInfo?.id == .postingPaused)
        #expect(viewModel.context.alertInfo?.title == UntranslatedL10n.screenFeedComposerErrorReadOnlyTitle)
        #expect(viewModel.context.alertInfo?.message == UntranslatedL10n.screenFeedComposerRulesPausedMessage)
        #expect(viewModel.context.text == "Hello feed")

        viewModel.stop()
        #expect(service.saveDraftReceivedDraft == FeedDraft(text: "Hello feed", idempotencyKey: viewModel.idempotencyKey))
    }

    @Test("A server that names the oldest rules shows the app's own sheet, and agreeing sends the app's version and the post")
    func agreeingWhileTheServerNamesOlderRules() async throws {
        let viewModel = makeViewModel()
        await setStanding(FeedStanding(rulesVersion: "2026-10-27", rulesAccepted: false, postsPerDay: 30, postsToday: 0, suspendedUntil: nil), on: viewModel)
        await viewModel.post()
        #expect(viewModel.context.isPresentingRules)
        #expect(viewModel.context.alertInfo == nil)

        service.acceptRulesVersionReturnValue = .success(FeedStanding(rulesVersion: "2026-10-27", rulesAccepted: true,
                                                                      postsPerDay: 30, postsToday: 0, suspendedUntil: nil))
        let posted = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .send(let text, let key) = action { text == "Hello feed" && key == viewModel.idempotencyKey } else { false }
        }
        viewModel.context.send(viewAction: .acceptRules)
        try await posted.fulfill()

        #expect(service.acceptRulesVersionReceivedVersion == "2026-12-20")
        #expect(viewModel.context.alertInfo == nil)
    }

    @Test("Someone who agreed to the oldest rules the server takes posts without seeing the sheet")
    func postingWithOlderRulesAccepted() async {
        let viewModel = makeViewModel()
        await setStanding(FeedStanding(rulesVersion: "2026-10-27", rulesAccepted: true, postsPerDay: 30, postsToday: 0, suspendedUntil: nil), on: viewModel)

        let sent = await sent(by: viewModel) { await viewModel.post() }

        #expect(sent?.text == "Hello feed")
        #expect(!viewModel.context.isPresentingRules)
        #expect(viewModel.context.alertInfo == nil)
    }

    private func setStanding(_ standing: FeedStanding, on viewModel: FeedComposerScreenViewModel) async {
        service.standingReturnValue = .success(standing)
        await viewModel.loadStanding()
    }

    /// Android's `rulesOutdated` vectors (`w12-feed.json`), with the app's date at 2026-12-20.
    @Test("The app's rules are outdated only when the server names newer ones",
          arguments: [(String?.none, false), ("2026-10-27", false), ("2026-12-19", false), ("2026-12-20", false), ("2026-12-21", true)])
    func rulesOutdated(serverVersion: String?, isOutdated: Bool) {
        #expect(FeedRules.version == "2026-12-20")
        #expect(FeedRules.isOutdated(serverVersion: serverVersion) == isOutdated)
    }

    // MARK: - Standing

    /// Decision 287: links from day one, for every tier; the composer neither warns nor holds one back.
    @Test
    func aNewAccountPostsALinkWithoutAWarning() async throws {
        service.standingReturnValue = .success(FeedStanding(rulesVersion: FeedRules.version, rulesAccepted: true,
                                                            postsPerDay: 30, postsToday: 0, suspendedUntil: nil))
        let viewModel = makeViewModel(text: "See https://example.org")
        await viewModel.loadStanding()

        #expect(viewModel.context.viewState.canPost)
        #expect(viewModel.context.viewState.standingNotice == nil)
        #expect(await sent(by: viewModel) { await viewModel.post() }?.text == "See https://example.org")
    }

    @Test
    func theStandingSaysWhenTheDailyCapIsReachedOrPostingIsSuspended() async throws {
        service.standingReturnValue = .success(FeedStanding(rulesVersion: FeedRules.version, rulesAccepted: true,
                                                            postsPerDay: 5, postsToday: 5, suspendedUntil: nil))
        let viewModel = makeViewModel()
        await viewModel.loadStanding()
        #expect(viewModel.context.viewState.standingNotice == UntranslatedL10n.screenFeedComposerDailyCapNotice(5))

        let until = Date.now.addingTimeInterval(3600)
        service.standingReturnValue = .success(FeedStanding(rulesVersion: FeedRules.version, rulesAccepted: true,
                                                            postsPerDay: 5, postsToday: 5, suspendedUntil: until))
        await viewModel.loadStanding()
        #expect(viewModel.context.viewState.standingNotice
            == UntranslatedL10n.screenFeedComposerSuspendedNotice(until.formatted(date: .abbreviated, time: .shortened)))

        service.standingReturnValue = .success(Self.trusted)
        await viewModel.loadStanding()
        #expect(viewModel.context.viewState.standingNotice == nil)
    }

    // MARK: - Counter

    @Test
    func theCounterShowsNearAndPastTheLimit() {
        let viewModel = makeViewModel(text: String(repeating: "a", count: 4000))
        #expect(viewModel.context.viewState.counter == nil)
        viewModel.context.text = String(repeating: "a", count: 4990)
        #expect(viewModel.context.viewState.counter == .remaining(10))
        viewModel.context.text = String(repeating: "a", count: 5003)
        #expect(viewModel.context.viewState.counter == .over(3))
    }

    @Test
    func theLengthIsCountedAsTheServerCountsIt() {
        // NFKC turns the ligature into two letters; trimming drops the spaces.
        #expect(FeedPostText.length(of: "  \u{FB01}  ") == 2)
        #expect(FeedPostText.length(of: "e\u{301}") == 1)
    }

    // MARK: - Cancel

    @Test
    func cancellingAnEmptyComposerClosesAndKeepsNothing() async throws {
        let viewModel = makeViewModel(text: " ")
        let dismissed = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .dismiss = action { true } else { false }
        }
        viewModel.context.send(viewAction: .cancel)
        try await dismissed.fulfill()

        #expect(service.deleteDraftCallsCount == 1)
    }

    @Test
    func cancellingWithTextAsksThenSavesTheDraftWithItsKey() async throws {
        let viewModel = makeViewModel()
        viewModel.context.send(viewAction: .cancel)
        let alert = try #require(viewModel.context.alertInfo)
        #expect(alert.id == .confirmCancel)

        let dismissed = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .dismiss = action { true } else { false }
        }
        alert.verticalButtons?.first?.action?()
        try await dismissed.fulfill()

        #expect(service.saveDraftReceivedDraft == FeedDraft(text: "Hello feed", idempotencyKey: viewModel.idempotencyKey))
        #expect(service.deleteDraftCallsCount == 0)
    }

    // MARK: - Draft

    @Test
    func typingKeepsTheDraftOnceTheTypingPauses() async throws {
        let viewModel = makeViewModel(text: "Hel")
        viewModel.context.send(viewAction: .textChanged)
        viewModel.context.text = "Hello"
        viewModel.context.send(viewAction: .textChanged)
        #expect(!service.saveDraftCalled)

        try await Task.sleep(for: Self.draftSaveDelay * 10)

        #expect(service.saveDraftCallsCount == 1)
        #expect(service.saveDraftReceivedDraft == FeedDraft(text: "Hello", idempotencyKey: viewModel.idempotencyKey))
    }

    @Test
    func textDeletedWhileTypingDeletesTheDraft() async throws {
        let viewModel = makeViewModel(text: " \n")
        viewModel.context.send(viewAction: .textChanged)

        try await Task.sleep(for: Self.draftSaveDelay * 10)

        #expect(!service.saveDraftCalled)
        #expect(service.deleteDraftCallsCount == 1)
    }

    /// A save still waiting when the post goes out must not bring the posted text back.
    @Test
    func aPostedTextIsNotKeptByASaveThatWasWaiting() async throws {
        let viewModel = makeViewModel()
        viewModel.context.send(viewAction: .textChanged)
        await viewModel.post()
        viewModel.stop()

        try await Task.sleep(for: Self.draftSaveDelay * 10)

        // The one kept before sending; the store deletes it once the server has the post.
        #expect(service.saveDraftCallsCount == 1)
        #expect(service.deleteDraftCallsCount == 0)
    }

    @Test
    func closingWithBlankTextDeletesTheDraft() {
        service.draftReturnValue = FeedDraft(text: "Old draft", idempotencyKey: UUID())
        let viewModel = makeViewModel(text: "  ")

        viewModel.stop()

        #expect(service.deleteDraftCallsCount == 1)
        #expect(!service.saveDraftCalled)
    }

    /// Closed from outside (a link, a tab change) before the pause: the text is kept anyway.
    @Test
    func closingWithTextKeepsItAtOnce() async throws {
        let viewModel = makeViewModel()
        viewModel.context.send(viewAction: .textChanged)

        viewModel.stop()
        #expect(service.saveDraftReceivedDraft == FeedDraft(text: "Hello feed", idempotencyKey: viewModel.idempotencyKey))

        try await Task.sleep(for: Self.draftSaveDelay * 10)
        #expect(service.saveDraftCallsCount == 1)
    }

    @Test
    func discardingDeletesTheDraft() async throws {
        let viewModel = makeViewModel()
        viewModel.context.send(viewAction: .cancel)
        let alert = try #require(viewModel.context.alertInfo)

        alert.verticalButtons?.last?.action?()
        viewModel.stop()

        #expect(service.deleteDraftCallsCount == 1)
        #expect(!service.saveDraftCalled)
    }
}

/// Defects 2026-11-25 # 31, W12 § 11.2: a post's and a comment's length are the server's `normalise_text`
/// (`matrix-agent-platform/src/domain/feed/post.rs`): `\r\n` and `\r` as `\n`, NFKC, control characters (`Cc`) other
/// than `\n` and `\t` dropped, Unicode `White_Space` trimmed, code points counted. U+200B is no white space there.
struct FeedTextLengthTests {
    @Test(arguments: [
        // The server's own vectors.
        ("a\u{0007}b\u{0000}c", 3),
        ("  \u{FB01}ne\r\n\u{FF21}\tok \n", 9),
        ("\u{0007}", 0),
        // Control characters are dropped anywhere, before the trim.
        ("a\u{0085}b", 2),
        ("a\u{000B}b\u{000C}c", 3),
        ("a\u{001F}\u{007F}\u{009F}b", 2),
        ("\u{0007} a \u{0007}", 1),
        // A zero-width space is kept and counted, at the ends too.
        ("\u{200B}", 1),
        ("\u{200B}a\u{200B}", 3),
        // What already matched the server stays so.
        ("a\tb", 3),
        ("a\r\nb\rc", 5),
        ("\u{00A0}a\u{3000}", 1),
        ("\u{2028}a\u{2029}", 1),
        ("\u{1680}a", 1),
        ("\u{0085}a", 1),
        ("\u{FEFF}a", 2),
        ("\u{180E}a", 2),
        ("e\u{301}", 1)
    ])
    func theLengthIsTheServersNormalisedLength(text: String, length: Int) {
        #expect(FeedPostText.length(of: text) == length)
        #expect(FeedCommentText.length(of: text) == length)
    }

    /// 5000 characters and a bell were 5001 and refused; the server stores 5000.
    @Test
    func aControlCharacterDoesNotPushAPostOverTheLimit() {
        #expect(FeedPostText.isPostable(String(repeating: "a", count: FeedPostText.maximumLength) + "\u{0007}"))
        #expect(FeedCommentText.isPostable(String(repeating: "a", count: FeedCommentText.maximumLength) + "\u{0007}"))
    }

    /// A bell alone was postable and the server refused it as empty.
    @Test
    func aTextOfControlCharactersOnlyIsNotPostable() {
        #expect(!FeedPostText.isPostable("\u{0007}"))
        #expect(!FeedPostText.isPostable("\u{0007}\u{0000}\r\n"))
        #expect(!FeedCommentText.isPostable("\u{0007}"))
    }

    /// A zero-width space alone was refused here and the server accepts it.
    @Test
    func aZeroWidthSpaceIsPostableAsTheServerAcceptsIt() {
        #expect(FeedPostText.isPostable("\u{200B}"))
        #expect(FeedCommentText.isPostable("\u{200B}"))
    }
}
