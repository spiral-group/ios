//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, spiral.21; operator 2026-12-08, «У 1.0.4»): a draft's «Send» reads its thread's live post
// from the server (`Room.spiralPostLivePost`) before anything is published, so a marker this device never loaded
// can't turn «Update» into a second post. The rule for the answers is agreed with Android: only a marker found
// offers «Update the post»; none sends; every error says «Couldn't check», with Retry and «Publish as new», never Send.
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct SpiralDraftLivePostReadTests {
    // MARK: - The tap's outcomes

    @Test
    func aLivePostOnTheServerIsOfferedAndNothingIsPosted() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(Self.groupMarker)

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        let asked = try #require(thread.room.spiralPostLivePostThreadRootDraftEventIDReceivedArguments)
        #expect(asked.threadRoot == DraftThread.rootEventID)
        #expect(asked.draftEventID == DraftThread.draftEventID)
        #expect(thread.offer == .update, "«Update the post», with «Publish as new» beside it")
        #expect(thread.state.spiralDraftLivePost == .live(SpiralLivePost(Self.groupMarker)))
        #expect(thread.postsSent == 0, "a tap of Send never makes a second post")
        #expect(thread.edits(in: thread.group) == 0, "nor updates one the person didn't choose")
    }

    @Test
    func noLivePostOnTheServerSendsANewPost() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(nil)

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        #expect(thread.room.spiralPostLivePostThreadRootDraftEventIDCallsCount == 1)
        #expect(thread.postsSent == 1)
        #expect(thread.posts(in: thread.room) == 1, "into the thread's own room: no catalogue room, no target")
        // The thread knows its post from the publish itself, without reading again.
        #expect(thread.state.spiralDraftLivePost.livePost?.eventID == "$new-post")
        #expect(thread.offer == .update)
        #expect(thread.room.spiralPostLivePostThreadRootDraftEventIDCallsCount == 1)
    }

    @Test(arguments: [SpiralThreadReadError.Unavailable(msg: "M_FORBIDDEN"), .Undecryptable, .Incomplete, .TooLong])
    func aFailedReadSaysCouldntCheckAndNeverSends(error: SpiralThreadReadError) async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .failure(error)

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        #expect(thread.offer == .couldNotCheck, "Retry first, «Publish as new» beside it")
        #expect(thread.postsSent == 0, "a failure is not «no post»")

        // The primary button is Retry now: a publish that still arrives sends nothing and reads nothing.
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)
        #expect(thread.room.spiralPostLivePostThreadRootDraftEventIDCallsCount == 1)
        #expect(thread.postsSent == 0)

        // «Publish as new» is never a dead end.
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id, asNew: true)
        #expect(thread.postsSent == 1)
        #expect(thread.room.spiralPostLivePostThreadRootDraftEventIDCallsCount == 1, "a new post needs no read")
    }

    @Test
    func retryReadsAgainAndOffersWhatItFinds() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .failure(.Incomplete)
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)
        #expect(thread.offer == .couldNotCheck)

        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(Self.groupMarker)
        await thread.viewModel.retrySpiralLivePostCheck(itemID: thread.item.id)

        #expect(thread.room.spiralPostLivePostThreadRootDraftEventIDCallsCount == 2)
        #expect(thread.offer == .update)
        #expect(thread.postsSent == 0, "Retry only reads")

        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .failure(.TooLong)
        await thread.viewModel.retrySpiralLivePostCheck(itemID: thread.item.id)
        #expect(thread.offer == .couldNotCheck, "a failed retry forgets the answer before it")

        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(nil)
        await thread.viewModel.retrySpiralLivePostCheck(itemID: thread.item.id)
        #expect(thread.room.spiralPostLivePostThreadRootDraftEventIDCallsCount == 4)
        #expect(thread.offer == .send)
        #expect(thread.postsSent == 0)
    }

    @Test
    func theCardSaysItIsCheckingWhileTheReadRuns() async throws {
        let thread = try DraftThread()
        let seen = Seen()
        let marker = Self.groupMarker
        thread.room.spiralPostLivePostThreadRootDraftEventIDClosure = { [viewModel = thread.viewModel] _, _ in
            await MainActor.run {
                seen.offer = viewModel.context.viewState.spiralDraftOffer
                seen.row = TimelineRowContextInputs(viewModel.context.viewState).draftOffer
            }
            return .success(marker)
        }

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        #expect(seen.offer == .checking)
        #expect(seen.row == .checking, "the row draws the progress state, not a frozen Send")
        #expect(thread.offer == .update)
    }

    /// «Update the post» uses the answer it was offered on, and edits the post in its own room, not where a new post
    /// would go. The edit is Rust's, sent raw.
    @Test
    func updateEditsThePostInItsRoomWithoutAnotherRead() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(Self.groupMarker)
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)
        #expect(thread.offer == .update)

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        #expect(thread.room.spiralPostLivePostThreadRootDraftEventIDCallsCount == 1)
        let asked = try #require(thread.group.spiralPostEditContentPostFileJSONEventIDReceivedArguments)
        #expect(asked.eventID == "$post")
        #expect(asked.fileJSON == DraftThread.fileJSON, "the upload's file, as a new post carries it")
        #expect(asked.post.sha256 == thread.item.draft.sha256)
        #expect(thread.edits(in: thread.group) == 1)
        #expect(thread.group.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedArguments?.type == "m.room.message")
        #expect(thread.edits(in: thread.room) == 0, "not in the thread's own room")
        #expect(thread.room.spiralPostEditContentPostFileJSONEventIDCallsCount == 0)
        #expect(thread.postsSent == 0)
    }

    // MARK: - What the sheet says when it closes

    /// «Update the post» closes the sheet with «Updated in …»: it made no new post, and «Published in …» said it had.
    @Test
    func anUpdateSaysUpdatedAndANewPostSaysPublished() async throws {
        let thread = try DraftThread()
        var outcomes: [SpiralDraftPublishOutcome] = []
        let cancellable = thread.viewModel.actions.sink { action in
            if case .interactivePostPublished(_, let outcome) = action {
                outcomes.append(outcome)
            }
        }
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(Self.groupMarker)

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) // offers the update
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) // the update
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id, asNew: true)

        #expect(outcomes == [.updated, .published])
        #expect(SpiralDraftPublishOutcome.updated.toastTitle(roomName: "Група") == "Updated in Група")
        #expect(SpiralDraftPublishOutcome.published.toastTitle(roomName: "Група") == "Published in Група")
        cancellable.cancel()
    }

    // MARK: - The update's send (1.0.4, SDK spiral.29)

    /// An update refused for a verified user's devices opens the resolve sheet, as a new post does, and says «Post
    /// updated» only once the edit is sent after the person's answer: a queued edit was left wedged with nothing to say.
    @Test
    func anUpdateRefusedForASecurityChangeAsksAndSaysUpdatedOnlyAfterTheResend() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(Self.groupMarker)
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) // offers the update
        let refusal = TimelineItemSendFailure.VerifiedUser.hasUnsignedDevice(devices: ["@bob:spiral.md": ["BOBDEVICE"]])
        thread.group.sendSpiralRawEventReturningEventIDTypeContentTransactionIDClosure = { [group = thread.group] _, _, _ in
            group.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 1 ? .failure(.verifiedUser(refusal)) : .success("$edit")
        }
        let asked = Asked()
        let cancellable = thread.viewModel.actions.sink { action in
            switch action {
            case .displayResolveSendFailure(let failure, let resolver):
                asked.failure = failure
                asked.resolver = resolver
            case .interactivePostPublished(_, let outcome):
                asked.outcomes.append(outcome)
            default:
                break
            }
        }

        let update = Task { await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) }
        try await waitUntil { asked.resolver != nil }

        #expect(asked.failure == refusal)
        #expect(thread.edits(in: thread.group) == 1)
        #expect(asked.outcomes.isEmpty, "nothing is updated yet")
        #expect(!thread.toasts.contains(UntranslatedL10n.screenRoomInteractivePostUpdated))
        #expect(thread.room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0, "no «updated» note in the thread yet")

        let resolver = try #require(asked.resolver)
        let resolved = await resolver.resolve(refusal, refusal, true)
        #expect((try? resolved.get()) != nil)
        resolver.finished()
        await update.value

        #expect(thread.group.ignoreDeviceTrustDevicesReceivedDevices == ["@bob:spiral.md": ["BOBDEVICE"]])
        #expect(thread.edits(in: thread.group) == 2, "the same edit, sent again once the person agreed")
        #expect(asked.outcomes == [.updated])
        #expect(thread.toasts.contains(UntranslatedL10n.screenRoomInteractivePostUpdated))
        #expect(thread.notes == 1, "the thread is told once the edit is sent")
        #expect(thread.postsSent == 0)
        cancellable.cancel()
    }

    /// An update whose send fails for another reason says the generic error, and nothing claims it was updated.
    @Test
    func anUpdateWhoseSendFailsSaysTheErrorAndNotUpdated() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(Self.groupMarker)
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)
        thread.group.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .failure(.sdkError(RoomProxyMockError.generic))
        var outcomes: [SpiralDraftPublishOutcome] = []
        let cancellable = thread.viewModel.actions.sink { action in
            if case .interactivePostPublished(_, let outcome) = action {
                outcomes.append(outcome)
            }
        }

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        #expect(thread.edits(in: thread.group) == 1)
        #expect(thread.toasts == [L10n.errorUnknown])
        #expect(thread.room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0, "no «updated» note in the thread")
        #expect(outcomes.isEmpty)
        cancellable.cancel()
    }

    /// «Not now» on the sheet updates nothing and says nothing.
    @Test
    func anUpdateRefusedAndNotResolvedSaysNothing() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(Self.groupMarker)
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)
        thread.group.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .failure(.verifiedUser(.changedIdentity(users: ["@bob:spiral.md"])))
        let asked = Asked()
        let cancellable = thread.viewModel.actions.sink { action in
            switch action {
            case .displayResolveSendFailure(_, let resolver):
                asked.resolver = resolver
            case .interactivePostPublished(_, let outcome):
                asked.outcomes.append(outcome)
            default:
                break
            }
        }

        let update = Task { await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) }
        try await waitUntil { asked.resolver != nil }
        try #require(asked.resolver).finished()
        await update.value

        #expect(asked.outcomes.isEmpty)
        #expect(thread.toasts.isEmpty, "neither «Post updated» nor an error")
        cancellable.cancel()
    }

    /// Each reason Rust builds no edit says its own line, and nothing is sent.
    @Test(arguments: [(SpiralPostEditRefusal.TooLarge, UntranslatedL10n.screenRoomInteractivePostUpdateTooLarge),
                      (.Redacted, UntranslatedL10n.screenRoomInteractivePostUpdateDeleted),
                      (.NotFound, UntranslatedL10n.screenRoomInteractivePostUpdateDeleted),
                      (.NotAuthor, UntranslatedL10n.screenRoomInteractivePostUpdateNotPossible),
                      (.NotAPost, UntranslatedL10n.screenRoomInteractivePostUpdateNotPossible),
                      (.NotEditable, UntranslatedL10n.screenRoomInteractivePostUpdateNotPossible),
                      (.InvalidEventId, UntranslatedL10n.screenRoomInteractivePostUpdateNotPossible),
                      (.ReadFailed, L10n.commonSomethingWentWrongMessage)])
    func aRefusedEditSaysItsLineAndSendsNothing(refusal: SpiralPostEditRefusal, line: String) async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(Self.groupMarker)
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)
        thread.group.spiralPostEditContentPostFileJSONEventIDReturnValue = .failure(refusal)
        var outcomes: [SpiralDraftPublishOutcome] = []
        let cancellable = thread.viewModel.actions.sink { action in
            if case .interactivePostPublished(_, let outcome) = action {
                outcomes.append(outcome)
            }
        }

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        #expect(refusal.updateMessage == line)
        #expect(thread.toasts == [line])
        #expect(thread.group.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0)
        #expect(thread.room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0, "no «updated» note in the thread")
        #expect(outcomes.isEmpty)
        cancellable.cancel()
    }

    // MARK: - A new post's content (1.0.4, post budget)

    /// A new post's content is Rust's (`spiralPostContentJson`, as on Android), carrying the upload's own file.
    @Test
    func aNewPostsContentIsRustsWithTheUploadsFile() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(nil)

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        let sent = try #require(thread.room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedInvocations.first)
        let post = InteractivePostContent(body: "Табло", appId: "gen-abc", runtime: "1", title: "Табло", aspect: "1:1",
                                          stateChannel: "matrix", sha256: thread.item.draft.sha256, url: nil, fileJson: nil)
        #expect(sent.content == spiralPostContentJson(post: post, fileJson: DraftThread.fileJSON))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(sent.content.utf8)) as? [String: Any])
        let file = try #require(object["file"] as? [String: Any])
        let uploaded = try #require(try JSONSerialization.jsonObject(with: Data(DraftThread.fileJSON.utf8)) as? [String: Any])
        #expect(NSDictionary(dictionary: file).isEqual(to: uploaded), "the file the upload answered, as an object")
        #expect(thread.toasts == [UntranslatedL10n.screenRoomInteractiveDraftPublished])
    }

    /// Past the encrypted budget Rust builds no content: the person is told so and nothing is sent, where the server
    /// used to answer 413 to a post sent anyway and the person read «Something went wrong».
    @Test
    func aNewPostOverTheBudgetSaysSoAndSendsNothing() async throws {
        let thread = try DraftThread(title: String(repeating: "x", count: Int(spiralPostContentMaxBytes()) / 2 + 1))
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(nil)
        var outcomes: [SpiralDraftPublishOutcome] = []
        let cancellable = thread.viewModel.actions.sink { action in
            if case .interactivePostPublished(_, let outcome) = action {
                outcomes.append(outcome)
            }
        }

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        #expect(thread.clientProxy.uploadEncryptedMediaCallsCount == 1, "the content needs the upload's file")
        #expect(thread.toasts == [UntranslatedL10n.screenRoomInteractivePostPublishTooLarge])
        #expect(thread.room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0, "no post and no note")
        #expect(outcomes.isEmpty)
        cancellable.cancel()
    }

    // MARK: - The resolve sheet and the resend (1.0.4, agreed with Android)

    /// The sheet went before the person decided: «Not now», and nothing is sent again.
    @Test
    func aNewPostWhoseSheetGoesBeforeADecisionSendsNothingMore() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(nil)
        thread.room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .failure(.verifiedUser(.changedIdentity(users: ["@bob:spiral.md"])))
        let asked = Asked()
        let cancellable = thread.viewModel.actions.sink { action in
            if case .displayResolveSendFailure(_, let resolver) = action {
                asked.resolver = resolver
            }
        }

        let publish = Task { await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) }
        try await waitUntil { asked.resolver != nil }
        try #require(asked.resolver).finished()
        await publish.value

        #expect(thread.posts(in: thread.room) == 1, "the first try only")
        #expect(!thread.room.withdrawVerificationUserIDsCalled)
        #expect(thread.toasts.isEmpty)
        #expect(thread.notes == 0)
        cancellable.cancel()
    }

    /// «Send anyway», then the sheet's dismissal coming again while the resend runs (a swipe): the resend's own result
    /// is what the person is told. A swipe mid-resend used to answer «not sent», and the post then went out unsaid.
    @Test(arguments: [true, false])
    func aSheetDismissedDuringTheResendTellsTheResendsResult(resendSucceeds: Bool) async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(nil)
        let refusal = TimelineItemSendFailure.VerifiedUser.hasUnsignedDevice(devices: ["@bob:spiral.md": ["BOBDEVICE"]])
        let hold = Hold()
        thread.room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDClosure = { [room = thread.room] _, content, _ in
            guard !content.contains(SpiralLivePost.contentKey) else { return .success("$note") }
            if room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 1 {
                return .failure(.verifiedUser(refusal))
            }
            await hold.wait()
            return resendSucceeds ? .success("$new-post") : .failure(.sdkError(RoomProxyMockError.generic))
        }
        let asked = Asked()
        let cancellable = thread.viewModel.actions.sink { action in
            switch action {
            case .displayResolveSendFailure(_, let resolver):
                asked.resolver = resolver
            case .interactivePostPublished(_, let outcome):
                asked.outcomes.append(outcome)
            default:
                break
            }
        }

        let publish = Task { await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) }
        try await waitUntil { asked.resolver != nil }
        let resolver = try #require(asked.resolver)
        #expect(await (try? resolver.resolve(refusal, refusal, true).get()) != nil, "«Send anyway»")
        #expect(thread.posts(in: thread.room) == 1, "nothing is sent while the sheet is up")
        resolver.finished() // the sheet closes on the answer
        try await waitUntil { hold.isWaiting }
        resolver.finished() // a swipe, while the resend runs
        hold.release()
        await publish.value

        #expect(thread.posts(in: thread.room) == 2)
        if resendSucceeds {
            #expect(thread.toasts == [UntranslatedL10n.screenRoomInteractiveDraftPublished])
            #expect(thread.notes == 1, "the thread is told which post it now edits")
            #expect(asked.outcomes == [.published])
        } else {
            #expect(thread.toasts == [L10n.errorUnknown])
            #expect(thread.notes == 0)
            #expect(asked.outcomes.isEmpty)
        }
        cancellable.cancel()
    }

    /// After «Send anyway» the progress modal is shown again before the resend: nothing can be tapped or dismissed
    /// while it runs.
    @Test
    func theProgressIsBackBeforeTheResend() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(nil)
        let refusal = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@bob:spiral.md"])
        var events: [String] = []
        thread.indicators.submitIndicatorDelayClosure = { indicator, _ in events.append("show:\(indicator.id)") }
        thread.indicators.retractIndicatorWithIdClosure = { id in events.append("hide:\(id)") }
        thread.room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDClosure = { [room = thread.room] _, content, _ in
            guard !content.contains(SpiralLivePost.contentKey) else { return .success("$note") }
            events.append("send")
            return room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 1 ? .failure(.verifiedUser(refusal)) : .success("$new-post")
        }
        let asked = Asked()
        let cancellable = thread.viewModel.actions.sink { action in
            if case .displayResolveSendFailure(_, let resolver) = action {
                asked.resolver = resolver
            }
        }

        let publish = Task { await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) }
        try await waitUntil { asked.resolver != nil }
        let resolver = try #require(asked.resolver)
        _ = await resolver.resolve(refusal, refusal, true)
        resolver.finished()
        await publish.value

        let sends = events.indices.filter { events[$0] == "send" }
        try #require(sends.count == 2)
        #expect(events[..<sends[0]].last == "show:spiral-draft-publish")
        #expect(events[sends[0]...].contains("hide:spiral-draft-publish"), "taken away for the sheet")
        #expect(events[..<sends[1]].last == "show:spiral-draft-publish", "and back before the resend")
        cancellable.cancel()
    }

    /// Refused again after every «Send anyway»: asked three times, then one error line, and no «Published».
    @Test
    func aPostRefusedPastTheCapSaysOneErrorAndNotPublished() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(nil)
        let refusal = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@bob:spiral.md"])
        thread.room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .failure(.verifiedUser(refusal))
        let asked = Asked()
        var sheets = 0
        let cancellable = thread.viewModel.actions.sink { action in
            switch action {
            case .displayResolveSendFailure(let failure, let resolver):
                sheets += 1
                Task {
                    _ = await resolver.resolve(failure, failure, true)
                    resolver.finished()
                }
            case .interactivePostPublished(_, let outcome):
                asked.outcomes.append(outcome)
            default:
                break
            }
        }

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        #expect(sheets == 3)
        #expect(thread.posts(in: thread.room) == 4)
        #expect(thread.toasts == [L10n.errorUnknown])
        #expect(asked.outcomes.isEmpty)
        #expect(thread.notes == 0)
        cancellable.cancel()
    }

    /// A sheet that couldn't be shown (the room's state refused it, no host, or it never appeared in time) is a
    /// failure: the person decided nothing, so they are told, for a new post and for an update alike.
    @Test(arguments: [false, true])
    func aSheetThatCouldntBeShownSaysTheSendFailed(update: Bool) async throws {
        let thread = try DraftThread()
        let refusal = TimelineItemSendFailure.VerifiedUser.changedIdentity(users: ["@bob:spiral.md"])
        let target = update ? thread.group : thread.room
        if update {
            thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(Self.groupMarker)
            await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)
        } else {
            thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(nil)
        }
        target.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .failure(.verifiedUser(refusal))
        let asked = Asked()
        let cancellable = thread.viewModel.actions.sink { action in
            switch action {
            case .displayResolveSendFailure(_, let resolver):
                asked.resolver = resolver
            case .interactivePostPublished(_, let outcome):
                asked.outcomes.append(outcome)
            default:
                break
            }
        }

        let publish = Task { await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) }
        try await waitUntil { asked.resolver != nil }
        try #require(asked.resolver).notShown()
        await publish.value

        #expect(thread.toasts == [L10n.errorUnknown])
        #expect(asked.outcomes.isEmpty)
        #expect((update ? thread.edits(in: target) : thread.posts(in: target)) == 1, "the first try only")
        cancellable.cancel()
    }

    // MARK: - A read that comes back late

    /// The screen is left while «Checking…» runs: the answer, «no post», comes back to nobody and sends nothing.
    @Test
    func leavingTheScreenMidReadSendsNothing() async throws {
        let thread = try DraftThread()
        let hold = Hold()
        thread.room.spiralPostLivePostThreadRootDraftEventIDClosure = { _, _ in
            await hold.wait()
            return .success(nil)
        }

        let tap = Task { await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) }
        try await waitUntil { hold.isWaiting }
        thread.viewModel.stop()
        hold.release()
        await tap.value

        #expect(thread.postsSent == 0, "a read that comes back to a screen that was left sends nothing")
        #expect(thread.clientProxy.uploadEncryptedMediaCallsCount == 0)
    }

    @Test
    func twoTapsDuringOneReadMakeOneReadAndOnePost() async throws {
        let thread = try DraftThread()
        let hold = Hold()
        thread.room.spiralPostLivePostThreadRootDraftEventIDClosure = { _, _ in
            await hold.wait()
            return .success(nil)
        }

        let first = Task { await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) }
        try await waitUntil { hold.isWaiting }
        let second = Task { await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) }
        try await Task.sleep(for: .milliseconds(50))
        hold.release()
        await first.value
        hold.release() // a second read, if the second tap made one
        await second.value

        #expect(thread.room.spiralPostLivePostThreadRootDraftEventIDCallsCount == 1)
        #expect(thread.postsSent == 1)
    }

    /// «Publish as new» while a read runs is refused: the read's late answer would forget the post it made.
    @Test
    func publishAsNewWaitsForARunningRead() async throws {
        let thread = try DraftThread()
        let hold = Hold()
        let marker = Self.groupMarker
        thread.room.spiralPostLivePostThreadRootDraftEventIDClosure = { _, _ in
            await hold.wait()
            return .success(marker)
        }

        let tap = Task { await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id) }
        try await waitUntil { hold.isWaiting }
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id, asNew: true)
        #expect(thread.postsSent == 0, "nothing goes out while the read runs")
        hold.release()
        await tap.value

        #expect(thread.offer == .update)
        #expect(thread.postsSent == 0)
    }

    /// Retry reads while a «Publish as new» is on its way. The publish lands first, and the read's «no post» that comes
    /// after it must not make the thread forget the post it just made, or the next «Send» would make another.
    @Test
    func aReadThatAnswersAfterAPublishChangesNothing() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .failure(.Incomplete)
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)
        #expect(thread.offer == .couldNotCheck)

        let upload = Hold()
        let uploaded = try #require(thread.clientProxy.uploadEncryptedMediaReturnValue)
        thread.clientProxy.uploadEncryptedMediaClosure = { _ in
            await upload.wait()
            return uploaded
        }
        let read = Hold()
        thread.room.spiralPostLivePostThreadRootDraftEventIDClosure = { _, _ in
            await read.wait()
            return .success(nil)
        }

        let publish = Task { await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id, asNew: true) }
        try await waitUntil { upload.isWaiting }
        let retry = Task { await thread.viewModel.retrySpiralLivePostCheck(itemID: thread.item.id) }
        try await waitUntil { read.isWaiting }
        #expect(thread.offer == .rechecking, "«Publish as new» stays under the progress, off")

        upload.release()
        await publish.value
        #expect(thread.postsSent == 1)
        read.release()
        await retry.value

        #expect(thread.state.spiralDraftLivePost.livePost?.eventID == "$new-post", "the post just made is still the thread's")
        #expect(thread.offer == .update)
    }

    // MARK: - Where a read happens

    /// The first draft card on screen reads the live post, so a thread opened to change its post offers «Update the
    /// post» before any tap. Once per thread.
    @Test
    func theFirstCardReadsTheLivePostOnce() async throws {
        let thread = try DraftThread()
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(Self.groupMarker)

        await thread.viewModel.readSpiralLivePostForFirstCard(itemID: thread.item.id)
        #expect(thread.offer == .update)
        #expect(thread.state.spiralDraftPreviewRoomID(draftTargetRoomID: nil, draftSender: thread.item.sender.id) == DraftThread.groupRoomID,
                "the preview shows the people of the live post's room")
        #expect(thread.postsSent == 0)

        // A thread with no post: the next card to appear doesn't read again; «Send» will.
        let empty = try DraftThread()
        empty.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(nil)
        await empty.viewModel.readSpiralLivePostForFirstCard(itemID: empty.item.id)
        #expect(empty.offer == .send)
        await empty.viewModel.readSpiralLivePostForFirstCard(itemID: empty.item.id)
        #expect(empty.room.spiralPostLivePostThreadRootDraftEventIDCallsCount == 1)
        #expect(empty.postsSent == 0)
    }

    @Test
    func aDraftOutsideAThreadSendsWithoutARead() async throws {
        let thread = try DraftThread(timelineKind: .live)

        await thread.viewModel.readSpiralLivePostForFirstCard(itemID: thread.item.id)
        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        #expect(thread.room.spiralPostLivePostThreadRootDraftEventIDCallsCount == 0, "nothing marks a post outside a thread")
        #expect(thread.posts(in: thread.room) == 1)
    }

    @Test
    func aDraftWithNoEventIDCannotBeChecked() async throws {
        let thread = try DraftThread(draftEventID: nil)

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        #expect(thread.room.spiralPostLivePostThreadRootDraftEventIDCallsCount == 0)
        #expect(thread.offer == .couldNotCheck)
        #expect(thread.postsSent == 0)
    }

    /// The thread was opened from the catalogue in another room than the live post's: «Send» still reads, then makes a
    /// new post in the catalogue's room, and the live post is left alone.
    @Test
    func aLivePostInAnotherRoomThanTheCataloguesSendsANewPostToTheCatalogue() async throws {
        let thread = try DraftThread()
        thread.viewModel.setSpiralPublishRoom(SpiralPublishRoom(id: DraftThread.catalogueRoomID, name: "Каталог"))
        thread.room.spiralPostLivePostThreadRootDraftEventIDReturnValue = .success(Self.groupMarker)

        await thread.viewModel.publishInteractiveDraft(itemID: thread.item.id)

        #expect(thread.room.spiralPostLivePostThreadRootDraftEventIDCallsCount == 1)
        #expect(thread.posts(in: thread.catalogue) == 1)
        #expect(thread.posts(in: thread.group) == 0)
        #expect(thread.posts(in: thread.room) == 0)
        #expect(thread.group.spiralPostEditContentPostFileJSONEventIDCallsCount == 0)
        #expect(thread.edits(in: thread.group) == 0)
    }

    // MARK: - The card's buttons

    @Test
    func theRowsPrimaryButtonRetriesOnlyWhenItCouldntCheck() {
        let itemID = TimelineItemIdentifier.event(uniqueID: .init("draft"), eventOrTransactionID: .eventID(DraftThread.draftEventID))

        for offer in [SpiralDraftOffer.send, .update] {
            guard case .publishInteractiveDraft(let id) = offer.primaryViewAction(itemID: itemID) else {
                Issue.record("\(offer) publishes")
                continue
            }
            #expect(id == itemID)
        }
        guard case .retrySpiralLivePostCheck(let id) = SpiralDraftOffer.couldNotCheck.primaryViewAction(itemID: itemID) else {
            Issue.record("«Couldn't check» retries, never sends")
            return
        }
        #expect(id == itemID)
        #expect(SpiralDraftOffer.checking.primaryViewAction(itemID: itemID) == nil)
        #expect(SpiralDraftOffer.rechecking.primaryViewAction(itemID: itemID) == nil)

        for offer in [SpiralDraftOffer.update, .couldNotCheck, .rechecking] {
            #expect(offer.offersPublishAsNew, "«Publish as new» under \(offer)")
        }
        for offer in [SpiralDraftOffer.send, .checking] {
            #expect(!offer.offersPublishAsNew, "no «Publish as new» under \(offer)")
        }
    }

    // MARK: - Helpers

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    private static let groupMarker = SpiralLivePostMarker(roomId: DraftThread.groupRoomID, eventId: "$post", roomName: "Група")
}

/// A call held until the test lets it go.
@MainActor
private final class Hold {
    private var continuations: [CheckedContinuation<Void, Never>] = []

    var isWaiting: Bool {
        !continuations.isEmpty
    }

    func wait() async {
        await withCheckedContinuation { continuations.append($0) }
    }

    /// Lets every held call go.
    func release() {
        continuations.forEach { $0.resume() }
        continuations = []
    }
}

/// What the resolve sheet was asked, and what the screen said happened.
@MainActor
private final class Asked {
    var failure: TimelineItemSendFailure.VerifiedUser?
    var resolver: VerifiedUserSendFailureResolver?
    var outcomes: [SpiralDraftPublishOutcome] = []
}

/// What the card offered while the read ran.
@MainActor
private final class Seen {
    var offer: SpiralDraftOffer?
    var row: SpiralDraftOffer?
}

/// A generation thread in the DM with a draft whose digest is honest, and the group room its live post is in.
@MainActor
private struct DraftThread {
    static let rootEventID = "$root"
    static let draftEventID = "$draft"
    static let groupRoomID = "!group:spiral.md"
    static let catalogueRoomID = "!catalogue:spiral.md"
    static let fileJSON = #"{"url":"mxc://spiral.md/x","key":{"k":"secret"},"iv":"i","hashes":{"sha256":"h"},"v":"v2"}"#
    /// What Rust answers for an edit of the live post: the test only follows it to the send.
    static let editContent = #"{"m.relates_to":{"event_id":"$post","rel_type":"m.replace"}}"#

    let room = JoinedRoomProxyMock(.init(id: "!dm:spiral.md", name: "Aria"))
    let group = JoinedRoomProxyMock(.init(id: DraftThread.groupRoomID, name: "Група"))
    let catalogue = JoinedRoomProxyMock(.init(id: DraftThread.catalogueRoomID, name: "Каталог"))
    let clientProxy = ClientProxyMock(.init())
    let indicators = UserIndicatorControllerMock()
    let item: InteractiveDraftRoomTimelineItem
    let viewModel: TimelineViewModel

    var state: TimelineViewState {
        viewModel.context.viewState
    }

    var offer: SpiralDraftOffer {
        state.spiralDraftOffer
    }

    /// The posts sent raw into a room: the post, not the thread's marker note nor an edit.
    var postsSent: Int {
        [room, group, catalogue].map(posts(in:)).reduce(0, +)
    }

    func posts(in room: JoinedRoomProxyMock) -> Int {
        room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedInvocations
            .filter { !$0.content.contains(SpiralLivePost.contentKey) && $0.content != Self.editContent }
            .count
    }

    /// The «📌» notes sent into the thread's own room.
    var notes: Int {
        room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedInvocations
            .filter { $0.content.contains(SpiralLivePost.contentKey) }
            .count
    }

    /// The edits Rust built that went out raw into a room.
    func edits(in room: JoinedRoomProxyMock) -> Int {
        room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedInvocations
            .filter { $0.content == Self.editContent }
            .count
    }

    /// The toasts the screen showed, by title.
    var toasts: [String] {
        indicators.submitIndicatorDelayReceivedInvocations
            .filter { $0.indicator.type == .toast }
            .map(\.indicator.title)
    }

    init(timelineKind: TimelineKind = .thread(rootEventID: DraftThread.rootEventID),
         draftEventID: String? = DraftThread.draftEventID,
         title: String = "Табло") throws {
        let manifestJSON = #"{"app_id":"gen-abc","runtime":"1","entry":"app.jsx","capabilities":[]}"#
        let source = "export default () => null;"
        let packed = SpiralAppContainer.pack(manifestJSON: manifestJSON, entry: "app.jsx", source: source)
        let content = InteractiveDraftContent(body: title, title: title, aspect: "1:1",
                                              manifestJson: manifestJSON, source: source,
                                              sha256: SpiralAppArtifact.digest(of: packed),
                                              version: 2, generatedByAgentId: nil, targetRoomId: nil)
        item = InteractiveDraftRoomTimelineItem(id: .event(uniqueID: .init("draft"),
                                                           eventOrTransactionID: draftEventID.map { .eventID($0) } ?? .transactionID("txn-draft")),
                                                body: title,
                                                timestamp: .mock,
                                                isOutgoing: false,
                                                isEditable: false,
                                                canBeRepliedTo: false,
                                                sender: .init(id: "@assistant-aria:spiral.md"),
                                                draft: SpiralAppDraft(content))
        try #require(item.draft.artifact != nil, "the draft packs to its own digest")

        room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .success("$new-post")
        group.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .success("$group-post")
        catalogue.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .success("$catalogue-post")
        group.spiralPostEditContentPostFileJSONEventIDReturnValue = .success(Self.editContent)

        clientProxy.uploadEncryptedMediaReturnValue = .success(EncryptedUpload(mxcUri: "mxc://spiral.md/x", fileJson: Self.fileJSON))
        let rooms = [Self.groupRoomID: group, Self.catalogueRoomID: catalogue]
        clientProxy.roomForIdentifierClosure = { identifier in
            rooms[identifier].map { .joined($0) }
        }

        viewModel = TimelineViewModel(roomProxy: room,
                                      timelineController: TimelineControllerMock(.init(timelineKind: timelineKind, timelineItems: [item])),
                                      userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                                      mediaPlayerProvider: MediaPlayerProviderMock(),
                                      userIndicatorController: indicators,
                                      appMediator: AppMediatorMock(.init()),
                                      analyticsService: AnalyticsServiceMock(.init()),
                                      emojiProvider: EmojiProvider(userSettings: .mock()),
                                      linkMetadataProvider: LinkMetadataProvider(),
                                      timelineControllerFactory: TimelineControllerFactoryMock(.init()))
    }
}
