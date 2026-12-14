//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

// AGENT-PLATFORM: Agent platform feature.
// The Spiral feature is built on Element's `TemplateScreenModels.swift`.

import Foundation

enum ApprovalDetailScreenViewModelAction {
    /// Decision posted + delivery confirmed; coordinator should
    /// pop the screen and let the list re-render via the SSE
    /// `decided` event that's already in flight.
    case decisionFinalised
}

/// State of the underlying fetch + decide pipeline.
enum ApprovalDetailScreenLoadState: Equatable {
    case loading
    case loaded(ApprovalDetail)
    case failed(reason: String)
}

/// Tracks an in-flight decide call. Drives spinner + disables
/// the action buttons so the user can't double-tap.
enum ApprovalDetailScreenDecideState: Equatable {
    case idle
    case submitting(ApprovalDecision)
    /// Delivery succeeded — UI shows a brief success state
    /// before the coordinator pops. Carries the outcome so
    /// previews + tests can verify.
    case succeeded(ApprovalDecisionResult)
    /// Decision was recorded but the final Matrix send failed. The
    /// row is closed and nothing resends it (defects 2026-11-25 § 9),
    /// so the only way on is to leave the card.
    case sendFailed(reason: String)
}

struct ApprovalDetailScreenViewState: BindableState {
    var loadState: ApprovalDetailScreenLoadState = .loading
    var decideState: ApprovalDetailScreenDecideState = .idle
    var bindings: ApprovalDetailScreenViewStateBindings
    /// A block request's person by name, once this client has read their
    /// profile; the card shows the MXID until then, or without one.
    var blockTargetDisplayName: String?
    /// A block request's group by name, when the owner is in it.
    var blockRoomName: String?
    /// The room the draft goes to, as the owner reads it (`AgentRoomLabel`).
    var targetRoomName: String?
    /// Whether the card's agent blocks a closed block request's person now, by the platform's blocks (`GET /me/blocks`);
    /// `nil` until they were read, or when the read failed: never a guess. The owner may have unblocked them since the
    /// approve, and a request that closed unapproved may name someone another request blocked.
    var agentBlocksThemNow: Bool?
    /// A closed block card's first read of the blocks is on its way: its top and bar hold placeholders until it
    /// answers, so they don't change after they show.
    var isReadingBlocks = false

    /// Convenience: is any decide operation in flight? Disables
    /// the action buttons to prevent double-submission.
    var isDecideInFlight: Bool {
        if case .submitting = decideState { return true }
        return false
    }

    /// The card is no longer pending (Activity opens decided cards too, and a
    /// card can close while it is open): no decision bar, no Edit, a status row
    /// at the top of how it ended instead (defects 2026-11-25 § 12; 2026-11-28).
    /// Not read yet: not closed.
    var isClosed: Bool {
        closedOutcome != nil
    }

    /// How a card that is no longer pending ended; `nil` while it is pending or not read yet.
    var closedOutcome: ApprovalDetailScreenClosedOutcome? {
        guard case .loaded(let detail) = loadState else { return nil }
        switch detail.state {
        case .pending: return nil
        case .approved: return messageDelivery == .notSent ? .approvedNotSent : .approved
        case .edited: return messageDelivery == .notSent ? .approvedWithEditsNotSent : .approvedWithEdits
        case .rejected: return detail.isBlockRequest ? .notBlocked : .rejected
        // The platform stores every other close as expired too (an approved block closing the
        // person's other cards, a refused approve to someone blocked): nothing was sent in any.
        case .expired: return detail.isBlockRequest ? .closedNobodyBlocked : .closedUnsent
        }
    }

    /// The block request's person is blocked: approved in this session, or approved before the card opened and not
    /// unblocked since (read as blocked until the blocks say otherwise), or blocked by another request.
    var isBlocked: Bool {
        guard case .loaded(let detail) = loadState, detail.isBlockRequest else { return false }
        if case .succeeded(let result) = decideState, result.delivery == .applied { return true }
        switch detail.state {
        case .approved: return agentBlocksThemNow != false
        case .expired: return agentBlocksThemNow == true
        case .pending, .rejected, .edited: return false
        }
    }

    /// What the platform says of the card's message (`approval.delivery`), the only source of "sent" and "not sent":
    /// the phone's clock decides nothing. `sending`, a value newer than this build or none read as the plain outcome.
    /// Any kind of card is trusted (the platform says it only of a message), except a block request, which sends none.
    private var messageDelivery: ApprovalMessageDelivery? {
        guard case .loaded(let detail) = loadState, !detail.isBlockRequest else { return nil }
        return detail.messageDelivery
    }

    /// The closed card's message went out, as the platform says.
    var isMessageSent: Bool {
        isClosed && messageDelivery == .sent
    }

    /// The message's heading: "Message sent" over one that went out, "Draft message" over any other.
    var draftSectionTitle: String {
        isMessageSent ? UntranslatedL10n.screenApprovalDetailSentSectionTitle : UntranslatedL10n.screenApprovalDetailDraftSectionTitle
    }

    /// What the top of a closed card says, for VoiceOver to read when the card closes on screen.
    var closedAnnouncement: String? {
        if isBlocked { return UntranslatedL10n.screenApprovalDetailBlockBlockedTitle }
        return closedOutcome?.text
    }
}

extension ApprovalDetailScreenViewState {
    /// A block request asks "Block this person?" only while it is pending, and reads "Blocked" once
    /// approved; one that closed otherwise has no banner, its status row says how it ended.
    var showsBlockBanner: Bool {
        !isClosed || isBlocked
    }
}

/// The status row a closed card shows first, above its draft (defects 2026-11-25 § 12; operator, 2026-11-28).
nonisolated enum ApprovalDetailScreenClosedOutcome: Equatable {
    case approved
    case approvedWithEdits
    /// Approved, and the send failed: the decision stands, nothing resends it.
    case approvedNotSent
    case approvedWithEditsNotSent
    case rejected
    /// A block request the owner answered "Don't block".
    case notBlocked
    /// Expired, or closed by the platform; nothing was sent.
    case closedUnsent
    /// A block request that closed unapproved, its person not blocked (one blocked by another request reads "Blocked").
    case closedNobodyBlocked

    var text: String {
        switch self {
        case .approved: UntranslatedL10n.screenApprovalDetailClosedApproved
        case .approvedWithEdits: UntranslatedL10n.screenApprovalDetailClosedEdited
        case .approvedNotSent: UntranslatedL10n.screenApprovalDetailClosedApprovedNotSent
        case .approvedWithEditsNotSent: UntranslatedL10n.screenApprovalDetailClosedEditedNotSent
        case .rejected: UntranslatedL10n.screenApprovalDetailClosedRejected
        case .notBlocked: UntranslatedL10n.screenApprovalDetailClosedNotBlocked
        case .closedUnsent: UntranslatedL10n.screenApprovalDetailClosedExpired
        case .closedNobodyBlocked: UntranslatedL10n.screenApprovalDetailClosedExpiredBlock
        }
    }
}

struct ApprovalDetailScreenViewStateBindings {
    var alertInfo: AlertInfo<ApprovalDetailScreenAlertType>?
    /// Edit-mode draft text. Populated from the loaded
    /// approval's `draftBody` when the user enters edit mode;
    /// committed back via `.commitEdit`.
    var editBuffer = ""
    /// `true` while the user is editing the draft text. The
    /// view swaps the "Edit" CTA for "Save changes" + a
    /// "Cancel" button when this is set.
    var isEditing = false
}

enum ApprovalDetailScreenAlertType: Hashable {
    case fetchFailed
    case decideFailed
    /// The decision is recorded; the Matrix send did not land.
    case sendFailed
    /// The block was not saved (500); the request is still pending.
    case blockFailed
    /// The approve was refused: the owner blocked the person, and the
    /// platform closed the card (expired). Nothing was sent.
    case targetBlocked
    /// The card is gone (404): its person was erased, so it was deleted and
    /// nothing was sent.
    case notFound
    /// The approve or edit was refused: the agent is paused. The card stays pending.
    case agentPaused
    /// 409: already decided — it expired, or another device answered it.
    case alreadyClosed
}

enum ApprovalDetailScreenViewAction {
    /// SwiftUI `.onAppear`. Triggers the initial fetch.
    case appeared
    /// SwiftUI `.onDisappear`: no re-read is pending while the card isn't shown.
    case disappeared
    case retryFetch
    case approve
    case reject
    /// Toggle from read-only into edit mode. Pre-fills
    /// `editBuffer` from the current draft.
    case beginEdit
    case cancelEdit
    /// Submit the current `editBuffer` as an `edit` decision.
    case commitEdit
    /// Leave the card after a `send_failed`: the decision is
    /// recorded and the row closed, so there is nothing to retry.
    case dismissAfterSendFailure
    /// Leave a block request once it reads "Blocked".
    case done
}
