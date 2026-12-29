//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, step 6): the owner publishes a generated
// Interactive Post from a draft the agent wrote into their DM thread.
//

import Foundation
import MatrixRustSDK

extension TimelineViewModel {
    /// The room a draft publishes into: this one, or another the user is in.
    /// A room the user has since left is a failure, told as one.
    private func joinedDraftDestination(_ destinationID: String) async -> JoinedRoomProxyProtocol? {
        if destinationID == roomProxy.id {
            return roomProxy
        }
        guard case .joined(let target) = await userSession.clientProxy.roomForIdentifier(destinationID) else {
            MXLog.error("[SpiralApp] the draft's target room \(destinationID) is not one this user is in")
            userIndicatorController.submitIndicator(.init(id: "spiral-draft-target", type: .toast, title: L10n.errorUnknown))
            return nil
        }
        return target
    }

    // AGENT-PLATFORM (Brief 0066 step 6): publish a generated draft as a
    // post, in this room, as the owner.
    //
    // Pack the agent's manifest TEXT and source exactly as they came, and
    // refuse if the digest is not the agent's: a post published under a
    // digest other clients would reject is worse than no post. The bytes
    // are encrypted with a fresh attachment key and uploaded; the post
    // carries the `EncryptedFile`, which is what lets it be forwarded into
    // any room — receivers decrypt with the key IN the event, not the
    // room's — and what the SDK does for every photo in an encrypted room.
    func publishInteractiveDraft(itemID: TimelineItemIdentifier, asNew: Bool = false) async {
        guard let item = timelineController.timelineItems.firstUsingStableID(itemID) as? InteractiveDraftRoomTimelineItem else {
            return
        }
        let draft = item.draft
        // AGENT-PLATFORM (1.0.5, posts in clear): refused in the action too, as new as well: a draft sent in the clear,
        // or in a room whose encryption isn't known yet, would go out as the reader's own post.
        guard state.postOpening(cameInClear: item.cameInClear) == .opens else {
            MXLog.warning("[SpiralApp] a draft that isn't to be opened is not published")
            return
        }

        // AGENT-PLATFORM (1.0.5): Rust packs the draft and writes its post, as on Android (`SpiralAppPublisher.pack(draft:)`):
        // the runtime is the manifest's, `1.1` when it imports a name the runtime gained later, so an older app shows its
        // card with «update the app» instead of a blank row (§ 5.75). Refused before anything is read or encrypted when
        // no reader would open it, when the manifest names no `app_id`, `runtime` or `capabilities` (no fallback is
        // published), and when the bytes aren't the agent's digest.
        // AGENT-PLATFORM (1.0.5, large posts): a draft whose code is a file publishes the bytes its file was read as,
        // the ones its card previewed (`spiralPostFromDraft`), never packed anew.
        var read: Data?
        if case .file(let fileJSON) = draft.code {
            switch await state.spiralDraftFiles?.packed(fileJSON: fileJSON, sha256: draft.sha256) {
            case .success(let packed):
                read = packed
            case .failure(.tooLarge):
                userIndicatorController.submitIndicator(.init(id: "spiral-draft-upload", type: .toast, title: SpiralAppPublisher.tooLargeMessage))
                return
            case .failure(.refused):
                showSpiralDraftBadDigest()
                return
            case .failure, nil:
                userIndicatorController.submitIndicator(.init(id: "spiral-draft-upload", type: .toast, title: L10n.errorUnknown))
                return
            }
        }
        let packed: Data
        let post: InteractivePostContent
        switch SpiralAppPublisher.pack(draft: draft, read: read) {
        case .success(let draftPost):
            packed = draftPost.packed
            post = draftPost.post
        case .failure(.tooLarge):
            userIndicatorController.submitIndicator(.init(id: "spiral-draft-upload", type: .toast, title: SpiralAppPublisher.tooLargeMessage))
            return
        case .failure:
            showSpiralDraftBadDigest()
            return
        }
        // AGENT-PLATFORM (1.0.4, spiral.21): «Send» asks the server for the thread's live post first. «Publish as new»
        // waits for a read in flight: the post it makes would be the thread's, and the read's late answer would forget it.
        if asNew {
            guard !state.spiralDraftLivePost.isChecking else { return }
        } else {
            guard await isSpiralDraftReadyToPublish(item) else { return }
        }

        showSpiralDraftPublishing()
        defer { userIndicatorController.retractIndicatorWithId("spiral-draft-publish") }

        // Into the room the request named (the modal flow), else into this
        // one. The target is resolved here rather than remembered: a room
        // the owner has since left is a failure, not a post somewhere else.
        // A thread with a LIVE post updates that post instead (§ 5.55).
        //
        // The draft's own `target_room_id` is an agent's word only — one of
        // this server's: a draft card is built for those alone, and Rust says
        // so again, so nobody else can aim the owner's one tap elsewhere.
        // Rust decides the order (`spiralPostPublishDestination`, P3b), with the live post the server answered.
        let decided = state.spiralDraftDestination(hereRoomID: roomProxy.id, asNew: asNew, draftTargetRoomID: draft.targetRoomID,
                                                   draftSender: item.sender.id, ownUserID: roomProxy.ownUserID)
        let live = decided.update.map { SpiralLivePost(roomID: $0.roomId, eventID: $0.eventId, roomName: $0.roomName) }
        // An update edits the post where it is; `publishRoomId` is where a new post would go.
        let destinationID = live?.roomID ?? decided.publishRoomId
        guard let destination = await joinedDraftDestination(destinationID) else { return }
        let roomName = live?.roomName ?? userSession.clientProxy.roomSummaryForIdentifier(destinationID)?.name ?? destinationID

        // AGENT-PLATFORM (1.0.5, SDK spiral.34): a post, or an edit, that Rust refuses is told before the upload.
        if let live {
            if case .failure(let refusal) = await destination.spiralPostEditCheck(post: post, eventID: live.eventID) {
                await refuseUpdate(of: live, refusal, draft: item)
                return
            }
        } else if case .contentRefused(let refusal) = SpiralAppPublisher.contentRefusal(of: post) {
            showRefusedContent(refusal)
            return
        }
        guard case .success(let upload) = await SpiralAppPublisher.upload(packed, clientProxy: userSession.clientProxy) else {
            userIndicatorController.submitIndicator(.init(id: "spiral-draft-upload", type: .toast, title: L10n.errorUnknown))
            return
        }

        if let live {
            await updateLivePost(live, with: post, fileJSON: upload.fileJson, in: destination, draft: item, roomName: roomName)
            return
        }

        // A new post goes out raw, for its event id: the thread is told which
        // post it now edits, and a timeline send does not say.
        // AGENT-PLATFORM (1.0.4, post budget): its content is Rust's. One at the very bound is refused only here, once
        // the upload's file is known; nothing is sent.
        let raw: String
        switch SpiralAppPublisher.content(of: post, fileJSON: upload.fileJson) {
        case .success(let content):
            raw = content
        case .failure(let refusal):
            showRefusedContent(refusal)
            return
        }
        switch await sendSpiralPostRaw(raw, into: destination) {
        case .sent(let eventID):
            MXLog.info("[SpiralApp] published draft v\(draft.version) — \(draft.sha256.prefix(12)) into \(destinationID) as \(eventID)")
            let published = SpiralLivePost(roomID: destinationID, eventID: eventID, roomName: roomName)
            await noteInThread(published, action: "published", body: UntranslatedL10n.screenRoomInteractivePostMarkerPublished(roomName))
            // The thread's drafts now update this post, as the publish itself says: no read for it.
            if timelineController.timelineKind.isThread {
                state.spiralDraftLivePost = .live(published)
            }
            userIndicatorController.submitIndicator(.init(id: "spiral-draft-published", type: .toast, title: UntranslatedL10n.screenRoomInteractiveDraftPublished))
            actionsSubject.send(.interactivePostPublished(roomID: destinationID, outcome: .published))
            // Into this very timeline: the post lands at the bottom, as a sent
            // message does (§ 5.84). From a thread, or into another room, the
            // room's own flow scrolls when it is shown.
            if destinationID == roomProxy.id, case .thread = timelineController.timelineKind {
                // The thread's own bottom is not where the post went.
            } else if destinationID == roomProxy.id {
                context.send(viewAction: .scrollToBottom)
            }
        case .notNow:
            break // The user said «not now» on the resolve sheet.
        case .failed(let error):
            MXLog.error("[SpiralApp] publishing the draft failed: \(error)")
            userIndicatorController.submitIndicator(.init(id: "spiral-draft-send", type: .toast, title: L10n.errorUnknown))
        }
    }

    /// AGENT-PLATFORM (1.0.4, SDK spiral.29): the live post edited in place, so every vote and point already cast is
    /// still its own, and the room shows «edited» as for a text. Rust builds the edit (`Room.spiralPostEditContent`)
    /// and it goes out raw, as a new post does: a refusal for a verified user's devices or identity opens the resolve
    /// sheet, where a queued `timeline.edit` was left wedged with nothing to say. «Post updated» only once it is sent.
    private func updateLivePost(_ live: SpiralLivePost,
                                with post: InteractivePostContent,
                                fileJSON: String,
                                in destination: JoinedRoomProxyProtocol,
                                draft item: InteractiveDraftRoomTimelineItem,
                                roomName: String) async {
        let draft = item.draft
        let edit: String
        switch await destination.spiralPostEditContent(post: post, fileJSON: fileJSON, eventID: live.eventID) {
        case .success(let content):
            edit = content
        case .failure(let refusal):
            await refuseUpdate(of: live, refusal, draft: item)
            return
        }
        switch await sendSpiralPostRaw(edit, into: destination) {
        case .sent:
            MXLog.info("[SpiralApp] updated \(live.eventID) to draft v\(draft.version) — \(draft.sha256.prefix(12))")
            await noteInThread(live, action: "updated",
                               body: UntranslatedL10n.screenRoomInteractivePostMarkerUpdated(draft.title, roomName))
            userIndicatorController.submitIndicator(.init(id: "spiral-post-updated", type: .toast, title: UntranslatedL10n.screenRoomInteractivePostUpdated))
            actionsSubject.send(.interactivePostPublished(roomID: live.roomID, outcome: .updated))
        case .notNow:
            break // The user said «not now» on the resolve sheet.
        case .failed(let error):
            MXLog.error("[SpiralApp] updating the post failed: \(error)")
            userIndicatorController.submitIndicator(.init(id: "spiral-draft-send", type: .toast, title: L10n.errorUnknown))
        }
    }

    /// AGENT-PLATFORM (1.0.5, posts parity with Android): the refusal told, and when it says that the post can't be updated
    /// the thread's live post read again, as reopening the thread would. The read the cards offer «Update the post» from is
    /// older than the refusal: the post may have been deleted since, or its room turned encrypted, and Rust's read then no
    /// longer names it.
    private func refuseUpdate(of live: SpiralLivePost, _ refusal: SpiralPostEditRefusal, draft item: InteractiveDraftRoomTimelineItem) async {
        MXLog.error("[SpiralApp] the update of \(live.eventID) was refused before sending: \(refusal)")
        userIndicatorController.submitIndicator(.init(id: "spiral-draft-send", type: .toast, title: refusal.updateMessage))
        guard refusal.readsThePostAgain, !hasStopped else { return }
        // The card says it is checking meanwhile; «Publishing…» would sit over it for the whole read.
        userIndicatorController.retractIndicatorWithId("spiral-draft-publish")
        await checkSpiralLivePost(for: item)
    }

    /// AGENT-PLATFORM (1.0.5): each refusal in its own words (`SpiralAppPublisher.message(for:)`).
    private func showRefusedContent(_ refusal: SpiralPostContentRefusal) {
        userIndicatorController.submitIndicator(.init(id: "spiral-draft-send", type: .toast, title: SpiralAppPublisher.message(for: refusal)))
    }

    private func showSpiralDraftBadDigest() {
        userIndicatorController.submitIndicator(.init(id: "spiral-draft-digest", type: .toast, title: UntranslatedL10n.screenRoomInteractiveDraftBadDigest))
    }

    /// A post, or its edit, sent raw (§ 5.87): a refusal for a verified user's devices or identity asks the user
    /// through the resolve sheet, then sends again once it has gone. What the person is told is that send's own
    /// result (1.0.4, agreed with Android).
    private func sendSpiralPostRaw(_ content: String, into destination: JoinedRoomProxyProtocol) async -> RawSendOutcome<String> {
        await RawSendResolution.send(roomProxy: destination,
                                     present: { failure, resolver in
                                         // «Publishing…» takes no taps, and would sit over the sheet.
                                         userIndicatorController.retractIndicatorWithId("spiral-draft-publish")
                                         actionsSubject.send(.displayResolveSendFailure(failure: failure, resolver: resolver))
                                     },
                                     resending: showSpiralDraftPublishing,
                                     attempt: { await destination.sendSpiralRawEventReturningEventID(type: "m.room.message", content: content, transactionID: nil) })
    }

    /// «Publishing…», over the screen until the publish ends: no tap and no other sheet while its send runs.
    private func showSpiralDraftPublishing() {
        userIndicatorController.submitIndicator(.init(id: "spiral-draft-publish",
                                                      type: .modal(progress: .indeterminate, interactiveDismissDisabled: false, allowsInteraction: false),
                                                      title: UntranslatedL10n.screenRoomInteractiveDraftPublishing))
    }

    /// «📌 …» into this thread, carrying which post it now edits.
    private func noteInThread(_ live: SpiralLivePost, action: String, body: String) async {
        guard case .thread(let rootEventID) = timelineController.timelineKind,
              let marker = live.markerContent(action: action, body: body, threadRootEventID: rootEventID) else {
            return
        }
        if case .failure(let error) = await roomProxy.sendSpiralRawEventReturningEventID(type: "m.room.message", content: marker, transactionID: nil) {
            MXLog.error("[SpiralApp] could not note the live post in the thread: \(error)")
        }
    }

    // MARK: - People and the live post

    /// The catalogue opened this thread from another room, and its drafts
    /// publish there (§ 5.56).
    func setSpiralPublishRoom(_ room: SpiralPublishRoom?) {
        state.spiralPublishRoom = room
    }

    /// The people of a room, for a draft that previews with the room it is
    /// FOR (nil: this room).
    func installSpiralPreviewPeopleResolver() {
        state.spiralPreviewPeopleResolver = { [weak self] roomID in
            SpiralAppPreviewPeople(mediaProvider: self?.userSession.mediaProvider) { [weak self] in
                guard let self else { return nil }
                guard let roomID, roomID != roomProxy.id else { return roomProxy }
                guard case .joined(let target) = await userSession.clientProxy.roomForIdentifier(roomID) else { return nil }
                return target
            }
        }
    }

    /// A person's name from their profile, for a notice naming someone outside
    /// this room (decision 38's relayed note). Remembered for the timeline: a
    /// recycled row asks again each time it appears.
    func installSpiralDisplayNameResolver() {
        let names = SpiralDisplayNames()
        state.spiralDisplayNameResolver = { [weak self] userID in
            if let name = names.byUserID[userID] { return name }
            guard let self, case .success(let profile) = await userSession.clientProxy.profile(for: userID),
                  let name = profile.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                return nil
            }
            names.byUserID[userID] = name
            return name
        }
    }

    // MARK: - The thread's live post, read from the server (1.0.4, spiral.21)

    /// Whether a tap's publish goes ahead. «Update the post» knows its post, and «Publish as new» needs none; «Send»
    /// reads the thread's live post from the server first and goes ahead only when there is none to update here.
    /// A live post found is offered instead of a second post, and a failed read says «Couldn't check»: never «Send».
    /// A read whose answer was dropped — the screen was left, or a newer answer came meanwhile — sends nothing.
    private func isSpiralDraftReadyToPublish(_ item: InteractiveDraftRoomTimelineItem) async -> Bool {
        switch state.spiralDraftOffer {
        case .update:
            // No second read, as agreed with Android (2026-12-08): the post was read from the server, or made by this
            // screen's own publish, and an edit of a post since gone fails as an edit, not as a second post.
            return true
        case .checking, .rechecking, .couldNotCheck:
            return false
        case .send:
            guard await checkSpiralLivePost(for: item) else { return false }
            return state.spiralDraftOffer == .send
        }
    }

    /// «Retry» under «Couldn't check»: read again, and offer what the answer allows. Nothing is published.
    func retrySpiralLivePostCheck(itemID: TimelineItemIdentifier) async {
        guard !state.spiralDraftLivePost.isChecking,
              let item = timelineController.timelineItems.firstUsingStableID(itemID) as? InteractiveDraftRoomTimelineItem else {
            return
        }
        await checkSpiralLivePost(for: item)
    }

    /// The first draft card of a thread on screen: read the live post now, so a thread opened to change its post shows
    /// «Update the post» (and previews with its room) before anyone taps. Once per thread; «Send» still reads while none
    /// is known.
    func readSpiralLivePostForFirstCard(itemID: TimelineItemIdentifier) async {
        guard !hasReadSpiralLivePostForFirstCard, timelineController.timelineKind.isThread,
              state.spiralDraftLivePost == .unread,
              let item = timelineController.timelineItems.firstUsingStableID(itemID) as? InteractiveDraftRoomTimelineItem else {
            return
        }
        hasReadSpiralLivePostForFirstCard = true
        await checkSpiralLivePost(for: item)
    }

    /// The thread's newest `com.spiral.live_post` marker, from the server (`Room.spiralPostLivePost`, ordered in Rust).
    /// The card shows that it is checking meanwhile: a thread with no marker is read whole, up to 50 pages.
    ///
    /// Returns whether the answer was taken. It is dropped when the screen was left meanwhile, or when the thread's
    /// state is no longer the check this read started (this screen's publish, say): a read that comes back late changes
    /// nothing and sends nothing.
    @discardableResult
    private func checkSpiralLivePost(for item: InteractiveDraftRoomTimelineItem) async -> Bool {
        // Outside a thread nothing marks a post as this draft's.
        guard case .thread(let rootEventID) = timelineController.timelineKind else {
            state.spiralDraftLivePost = .unread
            return true
        }
        guard let draftEventID = item.id.eventID else {
            state.spiralDraftLivePost = .couldNotCheck
            return true
        }
        let read = SpiralLivePostRead(isRetry: state.spiralDraftLivePost == .couldNotCheck, keeping: state.spiralDraftLivePost.livePost)
        state.spiralDraftLivePost = .checking(read)
        let answer = await roomProxy.spiralPostLivePost(threadRoot: rootEventID, draftEventID: draftEventID)
        guard !hasStopped, state.spiralDraftLivePost == .checking(read) else {
            MXLog.info("[SpiralApp] dropped a live-post read that came back to a screen that moved on")
            return false
        }
        switch answer {
        case .success(let marker?):
            state.spiralDraftLivePost = .live(SpiralLivePost(marker))
        case .success(nil):
            state.spiralDraftLivePost = .unread
        case .failure:
            // Every error alike (agreed with Android, 2026-12-08): none of them is «no post».
            state.spiralDraftLivePost = .couldNotCheck
        }
        return true
    }
}

/// The names `installSpiralDisplayNameResolver` has read, by user ID.
private final class SpiralDisplayNames {
    var byUserID: [String: String] = [:]
}

/// AGENT-PLATFORM (1.0.4, spiral.21): what a generation thread's drafts know of its live post (§ 5.55).
enum SpiralDraftLivePost: Equatable {
    /// Not read yet, or read and none: «Send», which reads first.
    case unread
    /// The read runs. The read is its own, so an answer that comes back after something newer is dropped.
    case checking(SpiralLivePostRead)
    /// The thread's newest marker, as the server answered or this screen's publish made it.
    case live(SpiralLivePost)
    /// The read failed, whichever way: «Couldn't check», with Retry and «Publish as new», never «Send».
    case couldNotCheck

    /// The post the thread's drafts update: the one read, or the one a read again keeps until its answer.
    var livePost: SpiralLivePost? {
        switch self {
        case .live(let post):
            post
        case .checking(let read):
            read.keeping
        case .unread, .couldNotCheck:
            nil
        }
    }

    var isChecking: Bool {
        guard case .checking = self else { return false }
        return true
    }
}

/// AGENT-PLATFORM (1.0.4, spiral.21): one read of a thread's live post.
struct SpiralLivePostRead: Equatable {
    let id = UUID()
    /// A Retry after «Couldn't check»: the card keeps «Publish as new» where it was, off, so it doesn't change height.
    let isRetry: Bool
    /// The live post a read again keeps until its answer (1.0.5, after a refused update): the card keeps its room, so a
    /// running preview isn't restarted, and «Publish as new» stays, off. Nil for a first read and a Retry.
    var keeping: SpiralLivePost?
}

/// AGENT-PLATFORM (1.0.4, spiral.21): what a draft's card offers.
enum SpiralDraftOffer: Equatable {
    /// «Send»: a new post.
    case send
    /// A progress state in the primary button while the thread's live post is read.
    case checking
    /// The same, after Retry or while a refused update reads its post again: «Publish as new» stays under it, off,
    /// where «Couldn't check» or «Update the post» had it.
    case rechecking
    /// «Update the post», and «Publish as new» beside it.
    case update
    /// «Couldn't check»: Retry first, «Publish as new» beside it.
    case couldNotCheck
}

/// AGENT-PLATFORM (1.0.4): what a draft's publish did — a new post, or the live post updated in place.
enum SpiralDraftPublishOutcome: Equatable {
    case published
    case updated

    /// The toast once the generation sheet closes: «Published in …», or «Updated in …» for an update, which made no
    /// new post.
    func toastTitle(roomName: String) -> String {
        switch self {
        case .published:
            UntranslatedL10n.screenRoomInteractiveDraftPublishedInto(roomName)
        case .updated:
            UntranslatedL10n.screenRoomInteractiveDraftUpdatedInto(roomName)
        }
    }
}

extension SpiralDraftOffer {
    /// A read is in flight: the primary button shows progress and takes no tap.
    var isChecking: Bool {
        self == .checking || self == .rechecking
    }

    /// «Publish as new» under the primary button: beside «Update the post» and Retry, and kept, off, while Retry reads.
    var offersPublishAsNew: Bool {
        self == .update || self == .couldNotCheck || self == .rechecking
    }

    /// What the primary button sends: Retry under «Couldn't check», nothing while a read runs, else the publish.
    func primaryViewAction(itemID: TimelineItemIdentifier) -> TimelineViewAction? {
        switch self {
        case .couldNotCheck:
            .retrySpiralLivePostCheck(itemID: itemID)
        case .checking, .rechecking:
            nil
        case .send, .update:
            .publishInteractiveDraft(itemID: itemID)
        }
    }
}

extension SpiralThreadReadError {
    /// The case alone, for a log: `Unavailable`'s message may carry the server's words about the room.
    var spiralLogName: String {
        switch self {
        case .Unavailable: "unavailable"
        case .Undecryptable: "undecryptable"
        case .Incomplete: "incomplete"
        case .TooLong: "tooLong"
        }
    }
}

// AGENT-PLATFORM (1.0.4, SDK spiral.29)
extension SpiralPostEditRefusal {
    /// What the person is told when Rust built no edit of their post.
    var updateMessage: String {
        switch self {
        case .TooLarge:
            UntranslatedL10n.screenRoomInteractivePostUpdateTooLarge
        case .Redacted, .NotFound:
            UntranslatedL10n.screenRoomInteractivePostUpdateDeleted
        case .NotAuthor, .NotAPost, .NotEditable, .InvalidEventId:
            UntranslatedL10n.screenRoomInteractivePostUpdateNotPossible
        case .ReadFailed:
            L10n.commonSomethingWentWrongMessage
        }
    }

    /// Whether the thread's live post is read again after this refusal (1.0.5): Rust's read goes by the rule that refused
    /// the edit and names no post that can't be updated, a deleted one among them. After the other two it would name the
    /// same post: one says nothing of it, the other is about the new content.
    var readsThePostAgain: Bool {
        switch self {
        case .Redacted, .NotFound, .NotAuthor, .NotAPost, .NotEditable, .InvalidEventId:
            true
        case .TooLarge, .ReadFailed:
            false
        }
    }
}
