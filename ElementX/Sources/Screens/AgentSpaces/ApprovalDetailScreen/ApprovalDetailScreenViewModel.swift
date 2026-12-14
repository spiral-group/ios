//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

// AGENT-PLATFORM: Agent platform feature.
// The Spiral feature is built on Element's `TemplateScreenViewModel.swift`.

import Combine
import SwiftUI

typealias ApprovalDetailScreenViewModelType = StateStoreViewModelV2<ApprovalDetailScreenViewState, ApprovalDetailScreenViewAction>

/// Drives `ApprovalDetailScreen`. Fetches one approval on
/// `.appeared`, then handles the three decision verbs (approve /
/// reject / edit). The `send_failed` delivery outcome is treated
/// specially: backend has the decision logged but the wire send
/// didn't land, and the row is closed, so the UI says so in an alert
/// whose one button leaves the card (defects 2026-11-25 § 9).
///
/// A card that is not pending (Activity opens decided ones too) takes
/// no decision and opens no editor, and says how it ended (defects
/// 2026-11-25 § 12). A card can close while it is open: it is read again
/// quietly when it appears again, when the app returns to the foreground
/// and when the sync says this approval changed; a decide shows the card it
/// returns, and a 409 reads it again so it shows its real end. A card that
/// closes on screen is announced to VoiceOver.
///
/// Whether an approved message was sent is the platform's to say
/// (`approval.delivery`, `ApprovalDetail.messageDelivery`): the card shows the
/// value it read and reads again only on the triggers above, never on a timer.
///
/// The approval is the one consent record (ADR-0087): every
/// escalation the owner decides — a first contact's included —
/// arrives here by its approval id.
///
/// A block request (decision 38) sends nothing: approve or reject, no
/// edit; an `applied` approve keeps the card up reading "Blocked", and a
/// 500 leaves it pending to approve again.
///
/// An approve or edit of a cold-outreach card to someone the owner blocked
/// is refused (409 `/errors/target-blocked`) and the card closed: the owner
/// reads "Not sent — you blocked this person" and OK leaves the card.
class ApprovalDetailScreenViewModel: ApprovalDetailScreenViewModelType, ApprovalDetailScreenViewModelProtocol {
    private let approvalID: String
    private let agentPlatformService: any AgentPlatformServiceProtocol
    private let clientProxy: any ClientProxyProtocol
    private let announce: @MainActor (String) -> Void
    private let blockReadTimeout: TimeInterval
    /// 1.0.4 R1: the session's Agents store, whose core says when the card is read again (its `approval.changed`,
    /// a lost position, a resumed stream after a read of it failed).
    private let agentsStore: AgentsStore?

    /// The screen shows the card: only then is it read again.
    private var isShown = false
    /// The card was asked for once: a read the store's core asks for after that is a re-read.
    private var hasStartedLoading = false
    /// The blocks read that holds the top's placeholder: only it may end the hold.
    private var blockHold: UUID?
    /// Re-reads asked for while one is on its way make one more after it, not one each.
    private var isRefreshing = false
    private var refreshesAgain = false
    private var blockReadTimeoutTask: Task<Void, Never>?

    private let actionsSubject: PassthroughSubject<ApprovalDetailScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<ApprovalDetailScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }

    /// - Parameters:
    ///   - agentsStore: the card is shown there while it is on screen, and read again when its core says so.
    ///   - appReturns: the app came back to the foreground.
    ///   - announce: posts a VoiceOver announcement.
    ///   - blockReadTimeout: how long a closed block card's top waits for the blocks before it shows what it knows.
    init(approvalID: String,
         agentPlatformService: any AgentPlatformServiceProtocol,
         clientProxy: any ClientProxyProtocol,
         agentsStore: AgentsStore? = nil,
         appReturns: AnyPublisher<Void, Never> = NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
             .map { _ in () }
             .eraseToAnyPublisher(),
         announce: @escaping @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() },
         blockReadTimeout: TimeInterval = 2) {
        self.approvalID = approvalID
        self.agentPlatformService = agentPlatformService
        self.clientProxy = clientProxy
        self.announce = announce
        self.blockReadTimeout = blockReadTimeout
        self.agentsStore = agentsStore
        super.init(initialViewState: ApprovalDetailScreenViewState(bindings: ApprovalDetailScreenViewStateBindings()))

        appReturns
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else { return }
                // With the store, through its core: a read the foreground asked of it already answers.
                if let agentsStore, isShown {
                    agentsStore.refresh(.approval(approvalID: approvalID))
                } else {
                    refreshIfShown()
                }
            }
            .store(in: &cancellables)
    }

    isolated deinit {
        blockReadTimeoutTask?.cancel()
        if isShown {
            agentsStore?.stopShowingApproval(approvalID, by: self)
        }
    }

    // MARK: - Public

    override func process(viewAction: ApprovalDetailScreenViewAction) {
        MXLog.info("ApprovalDetailScreenViewModel received view action: \(viewAction)")

        switch viewAction {
        case .appeared:
            if let agentsStore {
                // The store's core reads the card: its first read is the load (the placeholder, an error, Retry), a
                // later one quiet. Coming into view reads it, unless a read is on its way (one `show` asked for).
                let resource = AgentsResource.approval(approvalID: approvalID)
                if !isShown {
                    isShown = true
                    // A read on its way left for another card of this approval and may not read this one: one more
                    // after it does, so this card ends loaded or failed (review O1).
                    let isReadOnItsWay = agentsStore.isReading(resource)
                    agentsStore.showApproval(approvalID, by: self) { [weak self] in
                        await self?.readForTheStore() ?? true
                    }
                    if isReadOnItsWay {
                        agentsStore.readOnceMore(resource)
                        return
                    }
                }
                agentsStore.refresh(resource)
                return
            }
            isShown = true
            // A card on screen is read again quietly: it may have been decided on another
            // device or expired while the owner was away from it.
            if case .loaded = state.loadState {
                refreshIfShown()
                return
            }
            Task { await loadApproval() }
        case .disappeared:
            // Covered or gone: read again when it shows again.
            if isShown {
                agentsStore?.stopShowingApproval(approvalID, by: self)
            }
            isShown = false
        case .retryFetch:
            Task { await loadApproval() }
        case .approve:
            Task { await submitDecision(.approve) }
        case .reject:
            Task { await submitDecision(.reject) }
        case .beginEdit:
            // The platform refuses to edit a block request (400): there is no message.
            guard case .loaded(let detail) = state.loadState, !detail.isBlockRequest, !state.isClosed else { return }
            state.bindings.editBuffer = detail.draftBody
            state.bindings.isEditing = true
        case .cancelEdit:
            state.bindings.isEditing = false
            state.bindings.editBuffer = ""
        case .commitEdit:
            let body = state.bindings.editBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return }
            Task { await submitDecision(.edit(newBody: body)) }
        case .dismissAfterSendFailure, .done:
            actionsSubject.send(.decisionFinalised)
        }
    }

    // MARK: - Private

    private func loadApproval() async {
        hasStartedLoading = true
        state.loadState = .loading
        switch await agentPlatformService.fetchApproval(id: approvalID) {
        case .success(let detail):
            show(detail)
            if case .blockSender(let request) = detail.context {
                // The names don't wait for the blocks.
                async let names: Void = resolveNames(of: request)
                await readBlock(of: request, for: detail, holdingTheTop: true)
                await names
            }
        case .failure(let error):
            MXLog.error("ApprovalDetailScreenViewModel: fetch failed: \(error)")
            state.loadState = .failed(reason: error.description)
            if case .approvalNotFound = error {
                // Opened after it was deleted (a push, a stale list): nothing to retry.
                showCardGoneAlert()
                return
            }
            state.bindings.alertInfo = AlertInfo(id: .fetchFailed,
                                                 title: L10n.commonError,
                                                 message: L10n.errorUnknown,
                                                 primaryButton: .init(title: L10n.actionRetry) { [weak self] in
                                                     Task { await self?.loadApproval() }
                                                 },
                                                 secondaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil))
        }
    }

    /// A card on screen is read again quietly: it may have been decided on another device, or expired. Asked again
    /// while a read is on its way, it reads once more after that one.
    private func refreshIfShown() {
        guard isShown, case .loaded = state.loadState else { return }
        guard !isRefreshing else {
            refreshesAgain = true
            return
        }
        isRefreshing = true
        Task {
            repeat {
                refreshesAgain = false
                await refreshApproval()
            } while refreshesAgain
            isRefreshing = false
        }
    }

    /// The store's core asks for the card: `false` when a re-read failed, which the core reads again later (a resumed
    /// stream). Its first read is the load, which shows its own error and Retry; a card loading or failed meanwhile is
    /// left to that, and one off screen is read when it shows again.
    private func readForTheStore() async -> Bool {
        guard isShown else { return true }
        guard hasStartedLoading else {
            await loadApproval()
            return true
        }
        guard case .loaded = state.loadState else { return true }
        return await refreshApproval()
    }

    /// The card on screen read again without its placeholder. A decide that answered meanwhile, or is on its way,
    /// carries a newer card than this read, so the read is dropped then.
    /// - Parameter afterConflict: the read a 409 makes while its decide still holds the bar.
    /// - Returns: `false` when the read failed and the card shows what it read before.
    @discardableResult
    private func refreshApproval(afterConflict: Bool = false) async -> Bool {
        guard case .loaded(let shown) = state.loadState, afterConflict || !state.isDecideInFlight else { return true }
        let result = await agentPlatformService.fetchApproval(id: approvalID)
        guard state.loadState == .loaded(shown), afterConflict || !state.isDecideInFlight else { return true }
        switch result {
        case .success(let detail):
            let before = state.closedAnnouncement
            let wasSent = state.isMessageSent
            show(detail)
            if case .blockSender(let request) = detail.context {
                await readBlock(of: request, for: detail)
            }
            // What the top says changed on screen: the card closed, or how it ended became known. The 409's alert
            // says it for itself.
            if !afterConflict, let announcement = state.closedAnnouncement, announcement != before {
                announce(announcement)
            } else if !afterConflict, state.isMessageSent, !wasSent {
                // The top stays "You approved this."; the heading over the message turned "Message sent".
                announce(UntranslatedL10n.screenApprovalDetailSentSectionTitle)
            }
        case .failure(.approvalNotFound):
            state.loadState = .failed(reason: AgentPlatformError.approvalNotFound.description)
            showCardGoneAlert()
        case .failure(let error):
            // The card stays as it was read; the next sync change, the stream's resume, the foreground or its
            // appearance reads it again.
            MXLog.warning("ApprovalDetailScreenViewModel: re-read failed: \(error)")
            return false
        }
        return true
    }

    /// The card as the platform last returned it. A card that closed takes no edit.
    private func show(_ detail: ApprovalDetail) {
        state.targetRoomName = AgentRoomLabel.text(for: detail.targetRoomID, clientProxy: clientProxy)
        state.loadState = .loaded(detail)
        if state.isClosed, state.bindings.isEditing {
            state.bindings.isEditing = false
            state.bindings.editBuffer = ""
        }
    }

    private func submitDecision(_ decision: ApprovalDecision) async {
        // AGENT-PLATFORM (Brief 0083, question 359): a decision is made on a card that was read, never on its placeholder,
        // and only while it is pending (defects 2026-11-25 § 12), once: a second tap while one is on its way sends nothing.
        guard case .loaded = state.loadState, !state.isClosed, !state.isDecideInFlight else { return }
        state.decideState = .submitting(decision)
        // Reset edit-mode if we're approving an edit; the
        // editor sheet collapses while the spinner spins.
        if case .edit = decision { state.bindings.isEditing = false }

        switch await agentPlatformService.decideApproval(id: approvalID, decision: decision) {
        case .success(let result):
            // The card as the decision left it: closed, unless a block was rolled back.
            show(result.approval)
            switch result.delivery {
            case .sent, .notSent, .deferred:
                state.decideState = .succeeded(result)
                actionsSubject.send(.decisionFinalised)
            case .applied:
                state.decideState = .succeeded(result)
                // The block card reads "Blocked" until the owner leaves it; any other
                // card (a block request without its person) has no such state.
                if !isBlockRequest {
                    actionsSubject.send(.decisionFinalised)
                }
            case .sendFailed(let reason):
                MXLog.warning("ApprovalDetailScreenViewModel: send_failed: \(reason)")
                state.decideState = .sendFailed(reason: reason)
                // The row is closed and nothing resends it (operator, 2026-11-28): no Retry,
                // and the text promises none. OK leaves the card.
                state.bindings.alertInfo = AlertInfo(id: .sendFailed,
                                                     title: UntranslatedL10n.screenApprovalDetailSendFailedTitle,
                                                     message: sendFailedMessage(for: result.approval),
                                                     primaryButton: .init(title: L10n.actionOk) { [weak self] in
                                                         self?.process(viewAction: .dismissAfterSendFailure)
                                                     })
            }
        case .failure(let error):
            MXLog.error("ApprovalDetailScreenViewModel: decide failed: \(error)")
            if case .conflict = error {
                // Already decided: it expired, or another device answered it. The card is read again to show how
                // it ended, the bar held until then; OK stays on it then, and leaves a card that couldn't be read.
                await refreshApproval(afterConflict: true)
                state.decideState = .idle
                // Read again as gone: that alert says so and leaves.
                if case .failed = state.loadState { return }
                state.bindings.alertInfo = AlertInfo(id: .alreadyClosed,
                                                     title: UntranslatedL10n.screenApprovalDetailAlreadyClosedTitle,
                                                     message: UntranslatedL10n.screenApprovalDetailAlreadyClosedMessage,
                                                     primaryButton: .init(title: L10n.actionOk) { [weak self] in
                                                         guard let self, !state.isClosed else {
                                                             return
                                                         }
                                                         actionsSubject.send(.decisionFinalised)
                                                     })
                return
            }
            state.decideState = .idle
            if decision == .approve, isBlockRequest, case .serverError(status: 500) = error {
                // The platform rolled the block back; the request is still pending.
                state.bindings.alertInfo = AlertInfo(id: .blockFailed,
                                                     title: UntranslatedL10n.screenApprovalDetailBlockFailedTitle,
                                                     message: UntranslatedL10n.screenApprovalDetailBlockFailedMessage,
                                                     primaryButton: .init(title: L10n.actionRetry) { [weak self] in
                                                         self?.process(viewAction: .approve)
                                                     },
                                                     secondaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil))
                return
            }
            if case .targetBlocked = error {
                // The platform closed the card instead (expired, nothing sent): OK leaves it.
                state.bindings.alertInfo = AlertInfo(id: .targetBlocked,
                                                     title: UntranslatedL10n.screenApprovalDetailTargetBlockedTitle,
                                                     message: UntranslatedL10n.screenApprovalDetailTargetBlockedMessage,
                                                     primaryButton: .init(title: L10n.actionOk) { [weak self] in
                                                         self?.actionsSubject.send(.decisionFinalised)
                                                     })
                return
            }
            if case .approvalNotFound = error {
                // A bare 404 says nothing about the card and keeps the generic error.
                showCardGoneAlert()
                return
            }
            if case .agentPaused = error {
                // Nothing was decided: the card stays, to approve after the resume.
                state.bindings.alertInfo = AlertInfo(id: .agentPaused,
                                                     title: UntranslatedL10n.screenApprovalDetailAgentPausedTitle,
                                                     message: UntranslatedL10n.screenApprovalDetailAgentPausedMessage)
                return
            }
            // The wire's own text («transport: …») is English and for the log, not the person (1.0.4 low #15).
            state.bindings.alertInfo = AlertInfo(id: .decideFailed,
                                                 title: L10n.commonError,
                                                 message: L10n.errorUnknown)
        }
    }

    /// The card is gone (its person was erased, so it was deleted; nothing was
    /// sent): OK leaves it.
    private func showCardGoneAlert() {
        state.bindings.alertInfo = AlertInfo(id: .notFound,
                                             title: UntranslatedL10n.screenApprovalDetailNotFoundTitle,
                                             message: UntranslatedL10n.screenApprovalDetailNotFoundMessage,
                                             primaryButton: .init(title: L10n.actionOk) { [weak self] in
                                                 self?.actionsSubject.send(.decisionFinalised)
                                             })
    }

    /// "Write it again in the chat" only where the owner is: not a cold outreach (the DM may never have
    /// opened) nor a first contact (the agent's DM with a visitor), nor any room the owner hasn't joined.
    private func sendFailedMessage(for detail: ApprovalDetail) -> String {
        switch detail.context {
        case .coldOutreach, .personalAgentFirstContact, .blockSender:
            return UntranslatedL10n.screenApprovalDetailSendFailedMessageNotInChat
        case .generic, .unknown:
            guard clientProxy.roomSummaryForIdentifier(detail.targetRoomID)?.isJoined == true else {
                return UntranslatedL10n.screenApprovalDetailSendFailedMessageNotInChat
            }
            return UntranslatedL10n.screenApprovalDetailSendFailedMessage
        }
    }

    /// Whether the card's agent blocks a closed block request's person now: the owner may have unblocked them since
    /// the approve, and another request may have blocked them. A failed read leaves what was known.
    /// - Parameter holdingTheTop: the card's first read: its top waits for the answer, up to `blockReadTimeout`, so it
    ///   doesn't change after it shows.
    private func readBlock(of request: ApprovalBlockRequest, for detail: ApprovalDetail, holdingTheTop: Bool = false) async {
        switch detail.state {
        case .approved, .expired: break
        case .pending, .rejected, .edited: return
        }
        // This session's approve just blocked them.
        if case .succeeded(let result) = state.decideState, result.delivery == .applied { return }
        var hold: UUID?
        if holdingTheTop, state.agentBlocksThemNow == nil {
            let token = UUID()
            hold = token
            blockHold = token
            state.isReadingBlocks = true
            blockReadTimeoutTask?.cancel()
            blockReadTimeoutTask = Task { [weak self, blockReadTimeout] in
                try? await Task.sleep(for: .seconds(blockReadTimeout))
                guard !Task.isCancelled, let self, blockHold == token else { return }
                blockHold = nil
                state.isReadingBlocks = false
            }
        }
        let result = await agentPlatformService.listAgentBlocks(ofContact: request.targetMXID)
        switch result {
        case .success(let blocks):
            if state.loadState == .loaded(detail) {
                state.agentBlocksThemNow = blocks.contains { $0.agentID == detail.agentID }
            }
        case .failure(let error):
            MXLog.warning("ApprovalDetailScreenViewModel: reading the blocks failed: \(error)")
        }
        // Only the read that holds the placeholder ends the hold: another read failing meanwhile would show the guess.
        if let hold, blockHold == hold {
            blockHold = nil
            blockReadTimeoutTask?.cancel()
            blockReadTimeoutTask = nil
            state.isReadingBlocks = false
        }
    }

    private var isBlockRequest: Bool {
        guard case .loaded(let detail) = state.loadState else { return false }
        return detail.isBlockRequest
    }

    /// The snapshot names the person and the room by ID only. The person's
    /// profile is public on the homeserver; the room has a name here only
    /// when the owner is in it, which a visitor's DM with the agent never is.
    private func resolveNames(of request: ApprovalBlockRequest) async {
        if !request.isDirectMessage {
            state.blockRoomName = AgentRoomLabel.name(for: request.roomID, clientProxy: clientProxy)
        }
        guard case .success(let profile) = await clientProxy.profile(for: request.targetMXID),
              let name = profile.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name != request.targetMXID else {
            return
        }
        state.blockTargetDisplayName = name
    }
}
