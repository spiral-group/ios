//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//

// AGENT-PLATFORM: Agent platform feature.
// The Spiral feature is built on Element's `TemplateScreenViewModelTests.swift`.

import Combine
import Foundation
@testable import Spiral
import Testing

@MainActor
@Suite(.streamedStores)
struct ApprovalDetailScreenViewModelTests {
    @Test
    func appearedAction_fetchesAndSettlesToLoaded() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.genericFixture)

        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1",
                                                      agentPlatformService: service,
                                                      clientProxy: ClientProxyMock(.init()))

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.loadState)) {
            if case .loaded = $0 { return true }
            return false
        }
        viewModel.context.send(viewAction: .appeared)
        try await deferred.fulfill()

        if case .loaded(let detail) = viewModel.context.viewState.loadState {
            #expect(detail.id == "appr-1")
        } else {
            Issue.record("Expected .loaded state, got \(viewModel.context.viewState.loadState)")
        }
    }

    /// Coverage walk F9: the card names the room the draft goes to, never its ID.
    @Test
    func theTargetRoomIsNamedNotShownByID() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.genericFixture)
        let clientProxy = ClientProxyMock(.init())
        clientProxy.roomSummaryForIdentifierClosure = { .mock(id: $0, name: "Book club") }
        
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1",
                                                      agentPlatformService: service,
                                                      clientProxy: clientProxy)
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.loadState)) {
            if case .loaded = $0 { return true }
            return false
        }
        viewModel.context.send(viewAction: .appeared)
        try await deferred.fulfill()
        
        #expect(viewModel.context.viewState.targetRoomName == "Book club")
    }
    
    /// Brief 0083, question 359: the decision bar holds its place during the read, and a tap there decides nothing.
    @Test
    func aDecisionWaitsForTheCard() async throws {
        let service = AgentPlatformServiceMock()
        let (gate, continuation) = AsyncStream<Void>.makeStream()
        service.fetchApprovalIdClosure = { _ in
            for await _ in gate { }
            return .success(Self.genericFixture)
        }
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.genericFixture, delivery: .sent(eventID: "$event-1")))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        
        viewModel.context.send(viewAction: .approve)
        viewModel.context.send(viewAction: .reject)
        try await Task.sleep(for: .milliseconds(20))
        #expect(viewModel.context.viewState.loadState == .loading)
        #expect(viewModel.context.viewState.decideState == .idle)
        
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.loadState)) { $0 == .loaded(Self.genericFixture) }
        continuation.finish()
        try await loaded.fulfill()
        #expect(!service.decideApprovalIdDecisionCalled)
    }
    
    @Test
    func aFailedReadDecidesNothing() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .failure(.serverError(status: 503))
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.genericFixture, delivery: .sent(eventID: "$event-1")))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        let failed = deferFulfillment(viewModel.context.observe(\.viewState.loadState)) { if case .failed = $0 { true } else { false } }
        viewModel.context.send(viewAction: .appeared)
        try await failed.fulfill()
        
        viewModel.context.send(viewAction: .approve)
        try await Task.sleep(for: .milliseconds(20))
        #expect(!service.decideApprovalIdDecisionCalled)
    }
    
    @Test
    func approveAction_finalisesOnSuccess() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.genericFixture)
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.genericFixture, delivery: .sent(eventID: "$event-1")))

        let viewModel: ApprovalDetailScreenViewModelProtocol =
            ApprovalDetailScreenViewModel(approvalID: "appr-1",
                                          agentPlatformService: service,
                                          clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        // Wait for fetch.
        try await Task.sleep(for: .milliseconds(20))

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .decisionFinalised = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .approve)
        try await deferred.fulfill()

        #expect(service.decideApprovalIdDecisionCallsCount == 1)
    }

    @Test
    func rejectAction_finalisesOnNotSent() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.genericFixture)
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.genericFixture, delivery: .notSent))

        let viewModel: ApprovalDetailScreenViewModelProtocol =
            ApprovalDetailScreenViewModel(approvalID: "appr-1",
                                          agentPlatformService: service,
                                          clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .decisionFinalised = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .reject)
        try await deferred.fulfill()
    }

    /// Defects 2026-11-25 § 9 (operator, 2026-11-28: no resend, change the text): the decision is recorded and
    /// the row is closed, so a second decide can only answer 409, and nothing resends it. The alert keeps
    /// the screen open with one button that leaves the card, and it no longer promises a retry.
    @Test
    func aSendFailureSaysSoWithOneButtonThatLeavesTheCard() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.genericFixture)
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.fixture("generic", state: .approved, delivery: .notSent,
                                                                                                             decidedAt: Date()),
                                                                                      delivery: .sendFailed(reason: "homeserver down")))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1",
                                                      agentPlatformService: service,
                                                      clientProxy: ClientProxyMock(.init()))
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.loadState)) {
            if case .loaded = $0 { return true }
            return false
        }
        viewModel.context.send(viewAction: .appeared)
        try await loaded.fulfill()

        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .sendFailed }
        viewModel.context.send(viewAction: .approve)
        try await alerted.fulfill()

        let alert = try #require(viewModel.context.viewState.bindings.alertInfo)
        #expect(alert.secondaryButton == nil, "Only one button: there is nothing to retry")
        #expect(alert.verticalButtons == nil)
        #expect(alert.primaryButton.title != L10n.actionRetry)
        #expect(!(alert.message ?? "").localizedCaseInsensitiveContains("retry"), "Nothing retries the send; the text must not promise it")
        #expect(viewModel.context.viewState.isClosed, "The decision stands: the card behind the alert is closed")
        #expect(viewModel.context.viewState.closedOutcome == .approvedNotSent)

        let finalised = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .decisionFinalised = action { return true }
            return false
        }
        alert.primaryButton.action?()
        try await finalised.fulfill()
        #expect(service.decideApprovalIdDecisionCallsCount == 1, "The one button decides nothing again")
    }

    @Test
    func beginEdit_seedsBufferFromDraftBody() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.genericFixture)

        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1",
                                                      agentPlatformService: service,
                                                      clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))

        viewModel.context.send(viewAction: .beginEdit)
        #expect(viewModel.context.viewState.bindings.isEditing)
        #expect(viewModel.context.viewState.bindings.editBuffer == Self.genericFixture.draftBody)
    }

    @Test
    func commitEdit_rejectsEmptyBody() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.genericFixture)
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.genericFixture, delivery: .sent(eventID: "$e")))

        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1",
                                                      agentPlatformService: service,
                                                      clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))

        viewModel.context.send(viewAction: .beginEdit)
        viewModel.context.editBuffer = "   "
        viewModel.context.send(viewAction: .commitEdit)
        try await Task.sleep(for: .milliseconds(20))

        // No decide call should have fired for whitespace-only.
        #expect(service.decideApprovalIdDecisionCallsCount == 0)
    }

    @Test
    func commitEdit_submitsTrimmedBody() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.genericFixture)
        var capturedDecision: ApprovalDecision?
        service.decideApprovalIdDecisionClosure = { _, decision in
            capturedDecision = decision
            return .success(ApprovalDecisionResult(approval: Self.genericFixture,
                                                   delivery: .sent(eventID: "$edit-event")))
        }

        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1",
                                                      agentPlatformService: service,
                                                      clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))

        viewModel.context.send(viewAction: .beginEdit)
        viewModel.context.editBuffer = "  Edited body  "
        viewModel.context.send(viewAction: .commitEdit)
        try await Task.sleep(for: .milliseconds(50))

        if case .edit(let body) = capturedDecision {
            #expect(body == "Edited body")
        } else {
            Issue.record("Expected .edit decision, got \(String(describing: capturedDecision))")
        }
    }

    // MARK: - A refused approve (backend audit A16)

    /// The owner blocked the person this card would write to: the platform
    /// refused the approve and closed the card. The owner reads why, with no
    /// retry, and OK leaves the card.
    @Test
    func anApproveToABlockedPersonSaysNotSentAndLeavesTheCard() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.coldOutreachFixture)
        service.decideApprovalIdDecisionReturnValue = .failure(.targetBlocked)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-outreach", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))

        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .targetBlocked }
        viewModel.context.send(viewAction: .approve)
        try await alerted.fulfill()

        let alert = viewModel.context.viewState.bindings.alertInfo
        #expect(alert?.title == UntranslatedL10n.screenApprovalDetailTargetBlockedTitle)
        #expect(alert?.message == UntranslatedL10n.screenApprovalDetailTargetBlockedMessage)
        #expect(alert?.secondaryButton == nil)
        #expect(!viewModel.context.viewState.isDecideInFlight)

        let finalised = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .decisionFinalised = action { return true }
            return false
        }
        alert?.primaryButton.action?()
        try await finalised.fulfill()
        #expect(service.decideApprovalIdDecisionCallsCount == 1)
    }

    /// Decision 194: an approve of a paused agent's card is refused and the
    /// card stays — the owner hears why and how, not a generic error.
    @Test
    func anApproveWhilePausedSaysToResumeAndKeepsTheCard() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.coldOutreachFixture)
        service.decideApprovalIdDecisionReturnValue = .failure(.agentPaused)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-outreach", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))

        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .agentPaused }
        viewModel.context.send(viewAction: .approve)
        try await alerted.fulfill()

        let alert = viewModel.context.viewState.bindings.alertInfo
        #expect(alert?.title == UntranslatedL10n.screenApprovalDetailAgentPausedTitle)
        #expect(alert?.message == UntranslatedL10n.screenApprovalDetailAgentPausedMessage)
        #expect(!viewModel.context.viewState.isDecideInFlight)
    }

    /// A 404 `/errors/approval-not-found` on decide means the card is gone (its
    /// person was erased, so the platform deleted it; nothing was sent). It
    /// showed a generic error and kept the card open. It is final, for an
    /// approve, an edit or a reject.
    @Test(arguments: [ApprovalDecision.approve, .edit(newBody: "Edited"), .reject])
    func aDecideOfACardThatIsGoneSaysSoAndLeavesTheCard(decision: ApprovalDecision) async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.genericFixture)
        service.decideApprovalIdDecisionReturnValue = .failure(.approvalNotFound)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.loadState)) {
            if case .loaded = $0 { return true }
            return false
        }
        viewModel.context.send(viewAction: .appeared)
        try await loaded.fulfill()

        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 != nil }
        switch decision {
        case .approve: viewModel.context.send(viewAction: .approve)
        case .reject: viewModel.context.send(viewAction: .reject)
        case .edit(let body):
            viewModel.context.send(viewAction: .beginEdit)
            viewModel.context.editBuffer = body
            viewModel.context.send(viewAction: .commitEdit)
        }
        try await alerted.fulfill()

        let alert = viewModel.context.viewState.bindings.alertInfo
        #expect(alert?.id == .notFound)
        #expect(alert?.title == UntranslatedL10n.screenApprovalDetailNotFoundTitle)
        #expect(alert?.message == UntranslatedL10n.screenApprovalDetailNotFoundMessage)
        #expect(alert?.secondaryButton == nil)
        let finalised = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .decisionFinalised = action { return true }
            return false
        }
        alert?.primaryButton.action?()
        try await finalised.fulfill()
    }

    /// A 409 `/errors/conflict` on decide means the card was already decided: it
    /// expired, or another device answered it. It showed a generic error and kept
    /// the card open; now it says so, and OK leaves it.
    @Test(arguments: [ApprovalDecision.approve, .reject])
    func aDecideOfAClosedCardSaysSoAndLeavesTheCard(decision: ApprovalDecision) async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.genericFixture)
        service.decideApprovalIdDecisionReturnValue = .failure(.conflict(detail: "already decided"))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.loadState)) {
            if case .loaded = $0 { return true }
            return false
        }
        viewModel.context.send(viewAction: .appeared)
        try await loaded.fulfill()

        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 != nil }
        viewModel.context.send(viewAction: decision == .approve ? .approve : .reject)
        try await alerted.fulfill()

        let alert = viewModel.context.viewState.bindings.alertInfo
        #expect(alert?.id == .alreadyClosed)
        #expect(alert?.title == UntranslatedL10n.screenApprovalDetailAlreadyClosedTitle)
        let finalised = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .decisionFinalised = action { return true }
            return false
        }
        alert?.primaryButton.action?()
        try await finalised.fulfill()
    }

    /// A card opened after it was deleted (its person erased; a push, a stale
    /// list) has nothing to retry: it says so, and OK leaves it.
    @Test
    func aCardThatIsGoneWhenItOpensSaysSoAndOKLeavesIt() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .failure(.approvalNotFound)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))

        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 != nil }
        viewModel.context.send(viewAction: .appeared)
        try await alerted.fulfill()

        let alert = viewModel.context.viewState.bindings.alertInfo
        #expect(alert?.id == .notFound)
        #expect(alert?.title == UntranslatedL10n.screenApprovalDetailNotFoundTitle)
        #expect(alert?.message == UntranslatedL10n.screenApprovalDetailNotFoundMessage)
        #expect(alert?.secondaryButton == nil, "no retry")
        let finalised = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .decisionFinalised = action { return true }
            return false
        }
        alert?.primaryButton.action?()
        try await finalised.fulfill()
        #expect(service.fetchApprovalIdCallsCount == 1)
    }

    /// A bare 404 on the fetch keeps the generic error with its retry.
    @Test
    func aBareNotFoundWhenTheCardOpensOffersARetry() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .failure(.notFound)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))

        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 != nil }
        viewModel.context.send(viewAction: .appeared)
        try await alerted.fulfill()

        #expect(viewModel.context.viewState.bindings.alertInfo?.id == .fetchFailed)
    }

    /// A bare `/errors/not-found` says nothing about the card (a route the
    /// platform does not serve answers it too): the generic error, the card stays.
    @Test
    func aBareNotFoundOnDecideKeepsTheGenericError() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.genericFixture)
        service.decideApprovalIdDecisionReturnValue = .failure(.notFound)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.loadState)) {
            if case .loaded = $0 { return true }
            return false
        }
        viewModel.context.send(viewAction: .appeared)
        try await loaded.fulfill()

        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 != nil }
        viewModel.context.send(viewAction: .approve)
        try await alerted.fulfill()

        #expect(viewModel.context.viewState.bindings.alertInfo?.id == .decideFailed)
    }

    /// 1.0.4 low #15: a decide that failed for a reason the card has no words of its own for says so in the
    /// person's language, never the wire's English («transport: …», «unauthorized — token may have rotated»).
    @Test(arguments: [AgentPlatformError.transport(underlying: URLError(.notConnectedToInternet)),
                      .unauthorized,
                      .forbidden,
                      .notFound,
                      .serverError(status: 503),
                      .validation(detail: "decision: unknown variant")])
    func aFailedDecideSaysSomethingWentWrongNotTheWireError(_ error: AgentPlatformError) async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.genericFixture)
        service.decideApprovalIdDecisionReturnValue = .failure(error)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 != nil }
        viewModel.context.send(viewAction: .approve)
        try await alerted.fulfill()

        let alert = try #require(viewModel.context.viewState.bindings.alertInfo)
        #expect(alert.id == .decideFailed)
        #expect(alert.message == L10n.errorUnknown)
        #expect(alert.message != error.description)
    }

    // MARK: - Block requests (decision 38)

    /// The card names the person and their group, which the snapshot carries by ID only.
    @Test
    func aBlockRequestNamesThePersonAndTheGroup() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.blockRequest(isDirectMessage: false))
        let clientProxy = ClientProxyMock(.init())
        clientProxy.profileForReturnValue = .success(.init(userID: "@spam:example.com", displayName: " Spam Bot "))
        clientProxy.roomSummaryForIdentifierReturnValue = .mock(id: "!group:example.com", name: "Book club")
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: clientProxy)

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.blockTargetDisplayName)) { $0 != nil }
        viewModel.context.send(viewAction: .appeared)
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.blockTargetDisplayName == "Spam Bot")
        #expect(viewModel.context.viewState.blockRoomName == "Book club")
        #expect(clientProxy.profileForReceivedUserID == "@spam:example.com")
        #expect(clientProxy.roomSummaryForIdentifierReceivedIdentifier == "!group:example.com")
    }

    /// Coverage review: the block card's group goes through the same room label,
    /// so a group named only by its ID falls back to the card's own wording.
    @Test
    func aBlockRequestsGroupNamedByItsIDIsNotNamedByIt() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.blockRequest(isDirectMessage: false))
        let clientProxy = ClientProxyMock(.init())
        clientProxy.profileForReturnValue = .success(.init(userID: "@spam:example.com", displayName: "Spam Bot"))
        clientProxy.roomSummaryForIdentifierClosure = { .mock(id: $0, name: $0) }
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: clientProxy)
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.blockTargetDisplayName)) { $0 != nil }
        viewModel.context.send(viewAction: .appeared)
        try await deferred.fulfill()
        
        #expect(viewModel.context.viewState.blockRoomName == nil)
    }
    
    /// A visitor's DM with the agent is not the owner's room; a profile
    /// without a name leaves the MXID to speak for itself.
    @Test
    func aBlockRequestInADirectChatLooksUpNoRoom() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.blockRequest(isDirectMessage: true))
        let clientProxy = ClientProxyMock(.init())
        clientProxy.profileForReturnValue = .success(.init(userID: "@spam:example.com", displayName: nil))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: clientProxy)

        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(50))

        #expect(clientProxy.profileForCalled)
        // Only the card's target-room label asks (coverage walk F9); the block names no room.
        #expect(clientProxy.roomSummaryForIdentifierCallsCount == 1)
        #expect(viewModel.context.viewState.targetRoomName == UntranslatedL10n.commonAConversation)
        #expect(viewModel.context.viewState.blockTargetDisplayName == nil)
        #expect(viewModel.context.viewState.blockRoomName == nil)
    }

    /// `applied` keeps the card up reading "Blocked"; Done leaves it.
    @Test
    func approvingABlockRequestShowsItBlocked() async throws {
        let service = AgentPlatformServiceMock()
        let detail = Self.blockRequest(isDirectMessage: true)
        service.fetchApprovalIdReturnValue = .success(detail)
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: detail, delivery: .applied))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))

        let blocked = deferFulfillment(viewModel.context.observe(\.viewState.isBlocked)) { $0 }
        let staysOpen = deferFailure(viewModel.actionsPublisher, timeout: .milliseconds(100)) { _ in true }
        viewModel.context.send(viewAction: .approve)
        try await blocked.fulfill()
        try await staysOpen.fulfill()

        #expect(service.decideApprovalIdDecisionReceivedArguments?.decision == .approve)

        let finalised = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .decisionFinalised = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .done)
        try await finalised.fulfill()
    }

    /// A 500 means the block was not saved: the card stays actionable and
    /// the alert's Retry approves again.
    @Test
    func aBlockThatWasNotSavedLeavesTheCardActionable() async throws {
        let service = AgentPlatformServiceMock()
        let detail = Self.blockRequest(isDirectMessage: true)
        service.fetchApprovalIdReturnValue = .success(detail)
        service.decideApprovalIdDecisionReturnValue = .failure(.serverError(status: 500))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))

        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .blockFailed }
        viewModel.context.send(viewAction: .approve)
        try await alerted.fulfill()

        #expect(viewModel.context.viewState.decideState == .idle)
        #expect(!viewModel.context.viewState.isDecideInFlight)
        #expect(!viewModel.context.viewState.isBlocked)
        #expect(viewModel.context.viewState.loadState == .loaded(detail))

        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: detail, delivery: .applied))
        let blocked = deferFulfillment(viewModel.context.observe(\.viewState.isBlocked)) { $0 }
        viewModel.context.viewState.bindings.alertInfo?.primaryButton.action?()
        try await blocked.fulfill()
        #expect(service.decideApprovalIdDecisionCallsCount == 2)
    }

    /// Rejecting blocks nobody and finishes like any other rejection.
    @Test
    func rejectingABlockRequestFinalises() async throws {
        let service = AgentPlatformServiceMock()
        let detail = Self.blockRequest(isDirectMessage: true)
        service.fetchApprovalIdReturnValue = .success(detail)
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: detail, delivery: .notSent))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))

        let finalised = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .decisionFinalised = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .reject)
        try await finalised.fulfill()

        #expect(service.decideApprovalIdDecisionReceivedArguments?.decision == .reject)
        #expect(!viewModel.context.viewState.isBlocked)
    }

    /// A block request without its person falls back to the generic card,
    /// which has no "Blocked" state: `applied` finishes it like any decision.
    @Test
    func anAppliedGenericCardFinalises() async throws {
        let service = AgentPlatformServiceMock()
        let detail = ApprovalDetail(id: "appr-block",
                                    agentID: "agent-1",
                                    ownerUserID: "@alice:example.com",
                                    draftBody: "Sends the same advert again and again.",
                                    targetRoomID: "!visitor:example.com",
                                    state: .pending,
                                    context: .unknown(rawKind: "block_sender"),
                                    createdAt: Date(),
                                    updatedAt: Date(),
                                    expiresAt: nil,
                                    decidedAt: nil,
                                    decidedBy: nil,
                                    escalationReason: "block_sender")
        service.fetchApprovalIdReturnValue = .success(detail)
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: detail, delivery: .applied))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))

        let finalised = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .decisionFinalised = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .approve)
        try await finalised.fulfill()
    }

    /// The platform refuses to edit a block request; the card offers no edit.
    @Test
    func aBlockRequestCannotBeEdited() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.blockRequest(isDirectMessage: true))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))

        viewModel.context.send(viewAction: .beginEdit)
        viewModel.context.send(viewAction: .commitEdit)
        try await Task.sleep(for: .milliseconds(20))

        #expect(!viewModel.context.viewState.bindings.isEditing)
        #expect(service.decideApprovalIdDecisionCallsCount == 0)
    }

    // MARK: - A card decided before it opened (defects 2026-11-25 § 12)

    nonisolated static let decidedStates: [ApprovalState] = [.approved, .rejected, .edited(newBody: "Sent like this"), .expired]
    nonisolated static let openness: [(ApprovalState, Bool)] = [(.pending, false)] + decidedStates.map { ($0, true) }

    /// Activity opens decided cards too. Their Approve, Reject and Edit used to stay live and every tap
    /// ended in "already closed"; a card that is not pending takes no decision and opens no editor.
    @Test(arguments: decidedStates, ["generic", "coldOutreach", "blockRequest"])
    func aDecidedCardTakesNoDecision(state: ApprovalState, kind: String) async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture(kind, state: state))
        service.listAgentBlocksOfContactReturnValue = Self.blocks(byTheAgent: false)
        // What the platform answers a decide of a closed card.
        service.decideApprovalIdDecisionReturnValue = .failure(.conflict(detail: "already decided"))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.loadState)) {
            if case .loaded = $0 { return true }
            return false
        }
        viewModel.context.send(viewAction: .appeared)
        try await loaded.fulfill()

        viewModel.context.send(viewAction: .beginEdit)
        #expect(!viewModel.context.viewState.bindings.isEditing, "A decided card opens no editor")
        viewModel.context.send(viewAction: .approve)
        viewModel.context.send(viewAction: .reject)
        viewModel.context.editBuffer = "Changed my mind"
        viewModel.context.send(viewAction: .commitEdit)
        try await Task.sleep(for: .milliseconds(50))

        #expect(service.decideApprovalIdDecisionCallsCount == 0, "A decided card sends no decision")
        #expect(viewModel.context.viewState.decideState == .idle)
    }

    /// What the screen draws from: a pending card has the decision bar and Edit; any other state has
    /// neither, and the "already closed" line in their place.
    @Test(arguments: openness)
    func theCardSaysWhetherItIsStillOpen(state: ApprovalState, isClosed: Bool) async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: state))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        #expect(viewModel.context.viewState.isClosed == false, "Not read yet: the bar holds its place")

        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.loadState)) {
            if case .loaded = $0 { return true }
            return false
        }
        viewModel.context.send(viewAction: .appeared)
        try await loaded.fulfill()

        #expect(viewModel.context.viewState.isClosed == isClosed)
    }

    /// A pending card still decides: the § 12 fix must not close it.
    @Test
    func aPendingCardStillTakesItsDecision() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.genericFixture, delivery: .sent(eventID: "$event-1")))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.loadState)) {
            if case .loaded = $0 { return true }
            return false
        }
        viewModel.context.send(viewAction: .appeared)
        try await loaded.fulfill()

        viewModel.context.send(viewAction: .beginEdit)
        #expect(viewModel.context.viewState.bindings.isEditing)
        viewModel.context.send(viewAction: .cancelEdit)

        let finalised = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .decisionFinalised = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .approve)
        try await finalised.fulfill()
        #expect(service.decideApprovalIdDecisionCallsCount == 1)
    }

    // MARK: - Review of the § 9 / § 12 fixes

    /// "You can write it again in the chat" holds only where the owner is in that chat: not for a cold outreach
    /// (the DM may never have opened), nor a first contact (the agent's DM with a visitor), nor a room the owner
    /// hasn't joined.
    @Test(arguments: [("coldOutreach", true, false), ("firstContact", false, false), ("generic", true, true), ("generic", false, false)])
    func aSendFailureSaysOnlyWhatIsTrueForWhereItWasGoing(kind: String, ownerIsInTheRoom: Bool, offersTheChat: Bool) async throws {
        let detail = Self.fixture(kind, state: .pending)
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(detail)
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.fixture(kind, state: .approved, delivery: .notSent),
                                                                                      delivery: .sendFailed(reason: "homeserver down")))
        let clientProxy = ClientProxyMock(.init())
        clientProxy.roomSummaryForIdentifierClosure = { ownerIsInTheRoom ? .mock(id: $0, name: "A chat") : nil }
        let viewModel = ApprovalDetailScreenViewModel(approvalID: detail.id, agentPlatformService: service, clientProxy: clientProxy)
        try await load(viewModel)

        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .sendFailed }
        viewModel.context.send(viewAction: .approve)
        try await alerted.fulfill()

        let expected = offersTheChat ? UntranslatedL10n.screenApprovalDetailSendFailedMessage : UntranslatedL10n.screenApprovalDetailSendFailedMessageNotInChat
        #expect(viewModel.context.viewState.bindings.alertInfo?.message == expected)
        #expect(viewModel.context.viewState.closedOutcome == .approvedNotSent, "The decision stands, the send didn't: the card says both")
    }

    struct Ending: CustomTestStringConvertible {
        let state: ApprovalState
        let kind: String
        let outcome: ApprovalDetailScreenClosedOutcome?

        var testDescription: String {
            "\(kind) \(state)"
        }
    }

    nonisolated static let endings: [Ending] = [
        .init(state: .pending, kind: "generic", outcome: nil),
        .init(state: .approved, kind: "generic", outcome: .approved),
        .init(state: .edited(newBody: "Sent like this"), kind: "generic", outcome: .approvedWithEdits),
        .init(state: .rejected, kind: "generic", outcome: .rejected),
        .init(state: .expired, kind: "generic", outcome: .closedUnsent),
        .init(state: .approved, kind: "coldOutreach", outcome: .approved),
        .init(state: .expired, kind: "coldOutreach", outcome: .closedUnsent),
        .init(state: .rejected, kind: "blockRequest", outcome: .notBlocked),
        .init(state: .expired, kind: "blockRequest", outcome: .closedNobodyBlocked)
    ]

    /// A closed card said "already closed — it expired or was already answered" whatever happened; it says how it ended.
    @Test(arguments: endings)
    func aClosedCardSaysHowItEnded(ending: Ending) async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture(ending.kind, state: ending.state))
        service.listAgentBlocksOfContactReturnValue = Self.blocks(byTheAgent: false)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        #expect(viewModel.context.viewState.closedOutcome == ending.outcome)
        #expect(viewModel.context.viewState.isClosed == (ending.outcome != nil))
    }

    /// The endings read differently, and none is the generic "already closed".
    @Test
    func everyEndingHasItsOwnLine() {
        let outcomes: [ApprovalDetailScreenClosedOutcome] = [.approved, .approvedWithEdits, .approvedNotSent, .approvedWithEditsNotSent,
                                                             .rejected, .notBlocked, .closedUnsent, .closedNobodyBlocked]
        let lines = outcomes.map(\.text)
        #expect(Set(lines).count == outcomes.count)
        #expect(!lines.contains(UntranslatedL10n.screenApprovalDetailAlreadyClosedTitle))
        #expect(!lines.contains(UntranslatedL10n.screenApprovalDetailAlreadyClosedMessage))
    }

    /// An approved block request opened later read "Block this person?": it reads blocked, with Done.
    @Test
    func aBlockRequestApprovedBeforeItOpenedReadsBlocked() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: .approved))
        service.listAgentBlocksOfContactReturnValue = Self.blocks(byTheAgent: true)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        let read = deferFulfillment(viewModel.context.observe(\.viewState.agentBlocksThemNow)) { $0 != nil }
        try await load(viewModel)
        try await read.fulfill()

        #expect(viewModel.context.viewState.isBlocked)
        #expect(viewModel.context.viewState.isClosed)
    }

    /// One the owner answered "Don't block", or that expired, blocked nobody.
    @Test(arguments: [ApprovalState.rejected, .expired, .pending])
    func aBlockRequestNotApprovedDoesNotReadBlocked(state: ApprovalState) async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: state))
        service.listAgentBlocksOfContactReturnValue = Self.blocks(byTheAgent: false)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        #expect(!viewModel.context.viewState.isBlocked)
    }

    /// A block request closed without a block doesn't ask "Block this person?": its status row says how it ended.
    /// A pending one asks, an approved one reads "Blocked".
    @Test(arguments: [(ApprovalState.rejected, false), (.expired, false), (.pending, true), (.approved, true)])
    func aBlockRequestShowsItsBannerOnlyWhileOpenOrBlocked(state: ApprovalState, showsBanner: Bool) async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: state))
        service.listAgentBlocksOfContactReturnValue = Self.blocks(byTheAgent: state == .approved)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)
        try await Task.sleep(for: .milliseconds(20)) // The blocks' read.

        #expect(viewModel.context.viewState.showsBlockBanner == showsBanner)
    }

    /// A card answered on another device while it was open stayed live: it is read again when it shows again,
    /// and an open editor closes.
    @Test
    func aCardThatClosedWhileOpenShowsItWhenItAppearsAgain() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)
        viewModel.context.send(viewAction: .beginEdit)
        #expect(viewModel.context.viewState.bindings.isEditing)

        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .rejected))
        let closed = deferFulfillment(viewModel.context.observe(\.viewState.isClosed)) { $0 }
        let noPlaceholder = deferFailure(viewModel.context.observe(\.viewState.loadState), timeout: .milliseconds(100)) { $0 == .loading }
        viewModel.context.send(viewAction: .appeared)
        try await closed.fulfill()
        try await noPlaceholder.fulfill()

        #expect(service.fetchApprovalIdCallsCount == 2)
        #expect(viewModel.context.viewState.closedOutcome == .rejected)
        #expect(!viewModel.context.viewState.bindings.isEditing)
    }

    /// A 409 reads the card again, so it shows how it really ended; OK then stays on it.
    @Test
    func aConflictReadsTheCardAgainAndShowsHowItEnded() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        service.decideApprovalIdDecisionReturnValue = .failure(.conflict(detail: "already decided"))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .expired))
        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .alreadyClosed }
        viewModel.context.send(viewAction: .approve)
        try await alerted.fulfill()

        #expect(viewModel.context.viewState.closedOutcome == .closedUnsent)
        let staysOpen = deferFailure(viewModel.actionsPublisher, timeout: .milliseconds(100)) { _ in true }
        viewModel.context.viewState.bindings.alertInfo?.primaryButton.action?()
        try await staysOpen.fulfill()
    }

    /// A decide's answer carries the card as it left it; the screen shows that one, not the pending read.
    @Test
    func aDecisionShowsTheCardItReturns() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: .pending))
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.fixture("blockRequest", state: .approved),
                                                                                      delivery: .applied))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        let closed = deferFulfillment(viewModel.context.observe(\.viewState.isClosed)) { $0 }
        viewModel.context.send(viewAction: .approve)
        try await closed.fulfill()
        #expect(viewModel.context.viewState.isBlocked, "An approved block keeps its Done, not the status row")
    }

    /// A second tap while the first decide is on its way sent a second decide.
    @Test
    func aDoubleTapSendsOneDecision() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        service.decideApprovalIdDecisionClosure = { _, _ in
            try? await Task.sleep(for: .milliseconds(100))
            return .success(ApprovalDecisionResult(approval: Self.fixture("generic", state: .approved), delivery: .sent(eventID: "$event-1")))
        }
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        let finalised = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .decisionFinalised = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .approve)
        viewModel.context.send(viewAction: .approve)
        viewModel.context.send(viewAction: .reject)
        try await finalised.fulfill()
        #expect(service.decideApprovalIdDecisionCallsCount == 1)
    }

    private func load(_ viewModel: ApprovalDetailScreenViewModel) async throws {
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.loadState)) {
            if case .loaded = $0 { return true }
            return false
        }
        viewModel.context.send(viewAction: .appeared)
        try await loaded.fulfill()
    }

    // MARK: - Fixtures

    /// One of the fixtures below in `state`.
    /// - Parameter delivery: what the platform says of an approved or edited message (`approval.delivery`); `sent`
    ///   unless given. Left out of any other card, as the platform leaves it out.
    /// - Parameter decidedAt: when it was decided, if it was; a minute after it was drafted unless given.
    static func fixture(_ kind: String, state: ApprovalState, delivery: ApprovalMessageDelivery? = .sent, decidedAt: Date? = nil) -> ApprovalDetail {
        let base = switch kind {
        case "coldOutreach": coldOutreachFixture
        case "firstContact": firstContactFixture
        case "blockRequest": blockRequest(isDirectMessage: true)
        default: genericFixture
        }
        let isDecided = state != .pending
        var detail = ApprovalDetail(id: base.id,
                                    agentID: base.agentID,
                                    ownerUserID: base.ownerUserID,
                                    draftBody: base.draftBody,
                                    targetRoomID: base.targetRoomID,
                                    state: state,
                                    context: base.context,
                                    createdAt: base.createdAt,
                                    updatedAt: base.updatedAt,
                                    expiresAt: base.expiresAt,
                                    decidedAt: isDecided ? decidedAt ?? base.createdAt.addingTimeInterval(60) : nil,
                                    decidedBy: isDecided && state != .expired ? base.ownerUserID : nil,
                                    escalationReason: base.escalationReason)
        detail.messageDelivery = isMessage(state) && !base.isBlockRequest ? delivery : nil
        return detail
    }


    private static func isMessage(_ state: ApprovalState) -> Bool {
        switch state {
        case .approved, .edited: true
        case .pending, .rejected, .expired: false
        }
    }

    /// The platform's blocks of a block request's person: by the fixtures' agent, or by nobody.
    static func blocks(byTheAgent: Bool) -> Result<[AgentContactBlock], AgentPlatformError> {
        .success(byTheAgent ? [AgentContactBlock(agentID: "agent-1", agentMXID: "@assistant-1:example.com", agentName: "Assistant", blockedAt: Date())] : [])
    }

    static let genericFixture = ApprovalDetail(id: "appr-1",
                                               agentID: "agent-1",
                                               ownerUserID: "@alice:example.com",
                                               draftBody: "Hi, the original draft body.",
                                               targetRoomID: "!room:example.com",
                                               state: .pending,
                                               context: .generic(senderMXID: nil),
                                               createdAt: Date(),
                                               updatedAt: Date(),
                                               expiresAt: nil,
                                               decidedAt: nil,
                                               decidedBy: nil,
                                               escalationReason: nil)

    static let coldOutreachFixture = ApprovalDetail(id: "appr-outreach",
                                                    agentID: "agent-1",
                                                    ownerUserID: "@alice:example.com",
                                                    draftBody: "Hi Carol, Alice asked me to get in touch.",
                                                    targetRoomID: "!outreach:example.com",
                                                    state: .pending,
                                                    context: .coldOutreach(targetMXID: "@carol:example.com", warnings: []),
                                                    createdAt: Date(),
                                                    updatedAt: Date(),
                                                    expiresAt: nil,
                                                    decidedAt: nil,
                                                    decidedBy: nil,
                                                    escalationReason: "cold_outreach")

    static let firstContactFixture = ApprovalDetail(id: "appr-visitor",
                                                    agentID: "agent-1",
                                                    ownerUserID: "@alice:example.com",
                                                    draftBody: "Hi! Alice is away; I can pass a message.",
                                                    targetRoomID: "!visitor-dm:example.com",
                                                    state: .pending,
                                                    context: .personalAgentFirstContact(visitorMXID: "@stranger:example.com"),
                                                    createdAt: Date(),
                                                    updatedAt: Date(),
                                                    expiresAt: nil,
                                                    decidedAt: nil,
                                                    decidedBy: nil,
                                                    escalationReason: "personal_agent_first_contact")

    static func blockRequest(isDirectMessage: Bool) -> ApprovalDetail {
        let roomID = isDirectMessage ? "!visitor:example.com" : "!group:example.com"
        return ApprovalDetail(id: "appr-block",
                              agentID: "agent-1",
                              ownerUserID: "@alice:example.com",
                              draftBody: "Sends the same advert again and again.",
                              targetRoomID: roomID,
                              state: .pending,
                              context: .blockSender(.init(targetMXID: "@spam:example.com",
                                                          roomID: roomID,
                                                          isDirectMessage: isDirectMessage,
                                                          reason: "Sends the same advert again and again.",
                                                          userMessage: "BUY NOW")),
                              createdAt: Date(),
                              updatedAt: Date(),
                              expiresAt: nil,
                              decidedAt: nil,
                              decidedBy: nil,
                              escalationReason: "block_sender")
    }
}

// MARK: - Review of the closed-card fixes (review, 2026-11-28)

extension ApprovalDetailScreenViewModelTests {
    /// A re-read that answers after a decide succeeded carries an older card: it doesn't put the card back to pending.
    @Test
    func aRereadAnsweringAfterADecideDoesNotReopenTheCard() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.fixture("generic", state: .approved),
                                                                                      delivery: .sent(eventID: "$sent:example.com")))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        let (gate, release) = AsyncStream<Void>.makeStream()
        service.fetchApprovalIdClosure = { _ in
            for await _ in gate { }
            return .success(Self.fixture("generic", state: .pending))
        }
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))
        #expect(service.fetchApprovalIdCallsCount == 2, "The re-read is on its way")

        let closed = deferFulfillment(viewModel.context.observe(\.viewState.isClosed)) { $0 }
        viewModel.context.send(viewAction: .approve)
        try await closed.fulfill()
        release.finish()
        try await Task.sleep(for: .milliseconds(50))

        #expect(viewModel.context.viewState.closedOutcome == .approved, "The older read is dropped")
    }

    /// A re-read that answers while a decide is on its way is dropped too: the decide's answer is newer.
    @Test
    func aRereadAnsweringDuringADecideIsDropped() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        let (readGate, releaseRead) = AsyncStream<Void>.makeStream()
        service.fetchApprovalIdClosure = { _ in
            for await _ in readGate { }
            return .success(Self.fixture("generic", state: .expired))
        }
        let (decideGate, releaseDecide) = AsyncStream<Void>.makeStream()
        service.decideApprovalIdDecisionClosure = { _, _ in
            for await _ in decideGate { }
            return .success(ApprovalDecisionResult(approval: Self.fixture("generic", state: .approved), delivery: .sent(eventID: "$sent:example.com")))
        }
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(20))
        viewModel.context.send(viewAction: .approve)
        try await Task.sleep(for: .milliseconds(20))
        #expect(viewModel.context.viewState.isDecideInFlight)

        releaseRead.finish()
        try await Task.sleep(for: .milliseconds(50))
        #expect(viewModel.context.viewState.closedOutcome == nil, "The read answered during the decide and is dropped")

        let closed = deferFulfillment(viewModel.context.observe(\.viewState.closedOutcome)) { $0 == .approved }
        releaseDecide.finish()
        try await closed.fulfill()
    }

    /// A re-read that fails on the network keeps the card as it was read.
    @Test
    func aRereadThatFailsKeepsTheCard() async throws {
        let service = AgentPlatformServiceMock()
        let pending = Self.fixture("generic", state: .pending)
        service.fetchApprovalIdReturnValue = .success(pending)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        service.fetchApprovalIdReturnValue = .failure(.transport(underlying: URLError(.notConnectedToInternet)))
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(50))

        #expect(service.fetchApprovalIdCallsCount == 2)
        #expect(viewModel.context.viewState.loadState == .loaded(pending))
        #expect(viewModel.context.viewState.bindings.alertInfo == nil)
    }

    /// A re-read that finds the card gone says so, and OK leaves it.
    @Test
    func aRereadThatFindsTheCardGoneSaysSo() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        service.fetchApprovalIdReturnValue = .failure(.approvalNotFound)
        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .notFound }
        viewModel.context.send(viewAction: .appeared)
        try await alerted.fulfill()

        if case .failed = viewModel.context.viewState.loadState { } else { Issue.record("The card is gone: \(viewModel.context.viewState.loadState)") }
        let finalised = deferFulfillment(viewModel.actionsPublisher) { _ in true }
        viewModel.context.viewState.bindings.alertInfo?.primaryButton.action?()
        try await finalised.fulfill()
    }

    // MARK: - The message's delivery, as the platform says it (1.0.4, operator: «Бекенд каже статус»)

    // The closed card reads only `approval.delivery` (`ApprovalDetail.messageDelivery`), which the platform decides
    // with its own clock and announces with `approval.changed`. The phone's clock decides nothing and nothing re-reads
    // the card on a timer.

    struct Delivery: CustomTestStringConvertible {
        let state: ApprovalState
        let kind: String
        let delivery: ApprovalMessageDelivery?
        let outcome: ApprovalDetailScreenClosedOutcome
        let sentHeading: Bool

        var testDescription: String {
            "\(kind) \(state) delivery \(String(describing: delivery))"
        }
    }

    nonisolated static let deliveries: [Delivery] = [
        // `sent`: "Message sent" over the plain outcome.
        .init(state: .approved, kind: "generic", delivery: .sent, outcome: .approved, sentHeading: true),
        .init(state: .edited(newBody: "Sent like this"), kind: "coldOutreach", delivery: .sent, outcome: .approvedWithEdits, sentHeading: true),
        .init(state: .approved, kind: "firstContact", delivery: .sent, outcome: .approved, sentHeading: true),
        // `not_sent`: the outcome says the message wasn't sent, under "Draft message".
        .init(state: .approved, kind: "generic", delivery: .notSent, outcome: .approvedNotSent, sentHeading: false),
        .init(state: .edited(newBody: "Sent like this"), kind: "generic", delivery: .notSent, outcome: .approvedWithEditsNotSent, sentHeading: false),
        .init(state: .approved, kind: "coldOutreach", delivery: .notSent, outcome: .approvedNotSent, sentHeading: false),
        .init(state: .edited(newBody: "Sent like this"), kind: "firstContact", delivery: .notSent, outcome: .approvedWithEditsNotSent, sentHeading: false),
        // `sending`: neutral, it claims nothing.
        .init(state: .approved, kind: "generic", delivery: .sending, outcome: .approved, sentHeading: false),
        .init(state: .edited(newBody: "Sent like this"), kind: "generic", delivery: .sending, outcome: .approvedWithEdits, sentHeading: false),
        // Left out, or a value newer than this build (decision 96): the plain outcome.
        .init(state: .approved, kind: "generic", delivery: nil, outcome: .approved, sentHeading: false),
        .init(state: .edited(newBody: "Sent like this"), kind: "generic", delivery: nil, outcome: .approvedWithEdits, sentHeading: false),
        .init(state: .approved, kind: "generic", delivery: .unknown("delivered_by_owl"), outcome: .approved, sentHeading: false),
        .init(state: .edited(newBody: "Sent like this"), kind: "coldOutreach", delivery: .unknown("delivered_by_owl"), outcome: .approvedWithEdits,
              sentHeading: false),
        // Nothing to send: neither.
        .init(state: .rejected, kind: "generic", delivery: nil, outcome: .rejected, sentHeading: false),
        .init(state: .expired, kind: "generic", delivery: nil, outcome: .closedUnsent, sentHeading: false)
    ]

    /// The closed card's top and heading say what the platform says of its message: sent, not sent, or nothing yet.
    @Test(arguments: deliveries)
    func aClosedCardSaysWhatThePlatformSaysOfItsMessage(delivery: Delivery) async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture(delivery.kind, state: delivery.state, delivery: delivery.delivery))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        #expect(viewModel.context.viewState.closedOutcome == delivery.outcome)
        let heading = delivery.sentHeading ? UntranslatedL10n.screenApprovalDetailSentSectionTitle : UntranslatedL10n.screenApprovalDetailDraftSectionTitle
        #expect(viewModel.context.viewState.draftSectionTitle == heading)
    }

    /// The texts the operator approved for each delivery.
    @Test
    func theDeliveryTextsReadAsApproved() {
        #expect(ApprovalDetailScreenClosedOutcome.approved.text == "You approved this.")
        #expect(ApprovalDetailScreenClosedOutcome.approvedNotSent.text == "You approved this, but the message wasn't sent.")
        #expect(ApprovalDetailScreenClosedOutcome.approvedWithEditsNotSent.text == "You approved it with your edits, but the message wasn't sent.")
        #expect(UntranslatedL10n.screenApprovalDetailSentSectionTitle == "Message sent")
        #expect(UntranslatedL10n.screenApprovalDetailDraftSectionTitle == "Draft message")
    }

    /// The phone's clock decides nothing: a card decided hours ago (or with no decision time at all) that the platform
    /// still calls `sending` stays neutral, and one decided a second ago that it calls `not_sent` says so at once.
    @Test
    func thePhonesClockDecidesNothing() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .approved, delivery: .sending,
                                                                   decidedAt: Date().addingTimeInterval(-3 * 3600)))
        let hoursAgo = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(hoursAgo)
        #expect(hoursAgo.context.viewState.closedOutcome == .approved, "Hours old by the phone, still sending by the platform")
        #expect(hoursAgo.context.viewState.draftSectionTitle == UntranslatedL10n.screenApprovalDetailDraftSectionTitle)

        let base = Self.genericFixture
        var undated = ApprovalDetail(id: base.id, agentID: base.agentID, ownerUserID: base.ownerUserID, draftBody: base.draftBody,
                                     targetRoomID: base.targetRoomID, state: .approved, context: base.context, createdAt: base.createdAt,
                                     updatedAt: base.updatedAt, expiresAt: nil, decidedAt: nil, decidedBy: nil, escalationReason: nil)
        undated.messageDelivery = .notSent
        service.fetchApprovalIdReturnValue = .success(undated)
        let noTime = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(noTime)
        #expect(noTime.context.viewState.closedOutcome == .approvedNotSent, "No decision time to count from, and none needed")

        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .approved, delivery: .notSent, decidedAt: Date()))
        let justNow = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(justNow)
        #expect(justNow.context.viewState.closedOutcome == .approvedNotSent, "Decided a second ago: no grace on the phone")
    }

    /// Nothing re-reads the card on a timer: no quick look after the first read, no backoff after a failed re-read.
    /// The next read comes from the sync (`approval.changed`), the foreground or the card appearing again.
    /// (Today's quick look and first backoff are both 3 s; the wait is longer than either.)
    @Test
    func nothingReadsTheCardAgainOnATimer() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .approved, delivery: .sending))
        let store = try await AgentsStore.streamed(service: service)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      agentsStore: store)
        try await load(viewModel)

        service.fetchApprovalIdReturnValue = .failure(.transport(underlying: URLError(.notConnectedToInternet)))
        try await store.apply([.approvalChanged(approvalID: "appr-1")])
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.fetchApprovalIdCallsCount == 2, "The sync's change is read")

        try await Task.sleep(for: .seconds(3.5))
        #expect(service.fetchApprovalIdCallsCount == 2, "No look armed by the first read, and no retry after the failed one")
        #expect(viewModel.context.viewState.closedOutcome == .approved, "A failed re-read keeps the card as it was")
    }

    /// An approved block request sends no message: it never reads "not sent", whatever the field says.
    @Test(arguments: [nil, ApprovalMessageDelivery.notSent])
    func anApprovedBlockRequestIsNeverNotSent(delivery: ApprovalMessageDelivery?) async throws {
        var detail = Self.fixture("blockRequest", state: .approved, decidedAt: Date().addingTimeInterval(-3600))
        detail.messageDelivery = delivery
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(detail)
        service.listAgentBlocksOfContactReturnValue = Self.blocks(byTheAgent: false)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        let read = deferFulfillment(viewModel.context.observe(\.viewState.agentBlocksThemNow)) { $0 != nil }
        try await load(viewModel)
        try await read.fulfill()

        #expect(viewModel.context.viewState.closedOutcome == .approved)
    }

    /// A card of a kind newer than this build is trusted like any other: the platform says `not_sent` only of a
    /// message, so the card says it wasn't sent.
    @Test(arguments: [(ApprovalState.approved, ApprovalDetailScreenClosedOutcome.approvedNotSent),
                      (.edited(newBody: "Sent like this"), .approvedWithEditsNotSent)])
    func aCardOfAnUnknownKindSaysNotSentWhenThePlatformDoes(state: ApprovalState, outcome: ApprovalDetailScreenClosedOutcome) async throws {
        let base = Self.genericFixture
        var detail = ApprovalDetail(id: base.id, agentID: base.agentID, ownerUserID: base.ownerUserID, draftBody: base.draftBody,
                                    targetRoomID: base.targetRoomID, state: state, context: .unknown(rawKind: "carrier_pigeon"),
                                    createdAt: base.createdAt, updatedAt: base.updatedAt, expiresAt: nil,
                                    decidedAt: base.createdAt.addingTimeInterval(60), decidedBy: base.ownerUserID, escalationReason: nil)
        detail.messageDelivery = .notSent
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(detail)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        #expect(viewModel.context.viewState.closedOutcome == outcome)
        #expect(viewModel.context.viewState.draftSectionTitle == UntranslatedL10n.screenApprovalDetailDraftSectionTitle)
    }

    /// The decide's own `delivery.kind` is what that one decide did, not the card's state: the card a decide returns
    /// reads its `approval.delivery`, here still `sending`, though the decide answered `sent`.
    @Test
    func aDecidesAnswerDoesNotDecideWhatTheCardSays() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.fixture("generic", state: .approved, delivery: .sending),
                                                                                      delivery: .sent(eventID: "$sent:example.com")))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        let closed = deferFulfillment(viewModel.context.observe(\.viewState.isClosed)) { $0 }
        viewModel.context.send(viewAction: .approve)
        try await closed.fulfill()
        #expect(viewModel.context.viewState.closedOutcome == .approved)
        #expect(viewModel.context.viewState.draftSectionTitle == UntranslatedL10n.screenApprovalDetailDraftSectionTitle)
    }

    /// The card a decide returns with `approval.delivery = sent` reads "Message sent".
    @Test
    func aDecideWhoseCardSaysSentReadsSent() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: Self.fixture("generic", state: .approved, delivery: .sent),
                                                                                      delivery: .sent(eventID: "$sent:example.com")))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        let closed = deferFulfillment(viewModel.context.observe(\.viewState.isClosed)) { $0 }
        viewModel.context.send(viewAction: .approve)
        try await closed.fulfill()
        #expect(viewModel.context.viewState.closedOutcome == .approved)
        #expect(viewModel.context.viewState.draftSectionTitle == UntranslatedL10n.screenApprovalDetailSentSectionTitle)
    }

    /// The bar stayed live during a 409's re-read, so a second tap could go out: it holds until the read answers,
    /// and the alert shows over the closed card.
    @Test
    func aConflictHoldsTheBarUntilTheCardIsReadAgain() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        service.decideApprovalIdDecisionReturnValue = .failure(.conflict(detail: "already decided"))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)

        let (gate, release) = AsyncStream<Void>.makeStream()
        service.fetchApprovalIdClosure = { _ in
            for await _ in gate { }
            return .success(Self.fixture("generic", state: .rejected))
        }
        viewModel.context.send(viewAction: .approve)
        try await Task.sleep(for: .milliseconds(30))
        #expect(service.fetchApprovalIdCallsCount == 2, "The 409 reads the card again")
        #expect(viewModel.context.viewState.decideState == .submitting(.approve), "The bar holds during the read")
        viewModel.context.send(viewAction: .approve)
        viewModel.context.send(viewAction: .reject)

        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .alreadyClosed }
        release.finish()
        try await alerted.fulfill()
        #expect(viewModel.context.viewState.decideState == .idle)
        #expect(viewModel.context.viewState.closedOutcome == .rejected)
        #expect(service.decideApprovalIdDecisionCallsCount == 1, "No tap went out during the read")
    }

    /// An open card stayed live when another device answered it: it reads itself again when the sync says this
    /// approval changed, or anything may have, and when the app returns to the foreground.
    @Test
    func anOpenCardReadsItselfAgainWhenItChanges() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        let store = try await AgentsStore.streamed(service: service)
        let returns = PassthroughSubject<Void, Never>()
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      agentsStore: store,
                                                      appReturns: returns.eraseToAnyPublisher())
        try await store.apply([.approvalChanged(approvalID: "appr-1")])
        returns.send(())
        try await Task.sleep(for: .milliseconds(20))
        #expect(service.fetchApprovalIdCallsCount == 0, "Nothing is read before the screen reads it")

        try await load(viewModel)
        try await store.apply([.approvalChanged(approvalID: "appr-other")])
        try await Task.sleep(for: .milliseconds(20))
        #expect(service.fetchApprovalIdCallsCount == 1, "Another approval's change reads nothing")

        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .rejected))
        let closed = deferFulfillment(viewModel.context.observe(\.viewState.closedOutcome)) { $0 == .rejected }
        try await store.apply([.approvalChanged(approvalID: "appr-1")])
        try await closed.fulfill()
        #expect(service.fetchApprovalIdCallsCount == 2)

        try await store.markEverythingStale()
        try await Task.sleep(for: .milliseconds(20))
        #expect(service.fetchApprovalIdCallsCount == 3, "The stream lost its place: any approval may have changed")

        returns.send(())
        try await Task.sleep(for: .milliseconds(20))
        #expect(service.fetchApprovalIdCallsCount == 4, "Back in the foreground")
    }

    /// An expired block request said "Nothing was sent", which it never would have: it blocked nobody.
    @Test
    func anExpiredBlockRequestSaysNobodyWasBlocked() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: .expired))
        service.listAgentBlocksOfContactReturnValue = Self.blocks(byTheAgent: false)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        let read = deferFulfillment(viewModel.context.observe(\.viewState.agentBlocksThemNow)) { $0 != nil }
        try await load(viewModel)
        try await read.fulfill()

        #expect(viewModel.context.viewState.closedOutcome?.text == UntranslatedL10n.screenApprovalDetailClosedExpiredBlock)
        #expect(!viewModel.context.viewState.showsBlockBanner)
    }

    /// One another request blocked them (an approved block closes the person's other cards) reads "Blocked".
    @Test
    func anExpiredBlockRequestWhosePersonIsBlockedReadsBlocked() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: .expired))
        service.listAgentBlocksOfContactReturnValue = Self.blocks(byTheAgent: true)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        let blocked = deferFulfillment(viewModel.context.observe(\.viewState.isBlocked)) { $0 }
        try await load(viewModel)
        try await blocked.fulfill()

        #expect(viewModel.context.viewState.showsBlockBanner)
        #expect(service.listAgentBlocksOfContactReceivedContactMXID == "@spam:example.com")
    }

    /// An approved block opened after the owner unblocked the person still read "Your agent ignores their messages
    /// from now on": the banner shows only while the agent still blocks them.
    @Test
    func anApprovedBlockLiftedSinceDoesNotReadBlocked() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: .approved))
        service.listAgentBlocksOfContactReturnValue = Self.blocks(byTheAgent: false)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        let lifted = deferFulfillment(viewModel.context.observe(\.viewState.isBlocked)) { !$0 }
        try await load(viewModel)
        try await lifted.fulfill()

        #expect(!viewModel.context.viewState.showsBlockBanner)
        #expect(viewModel.context.viewState.closedOutcome == .approved)
    }

    /// A failed read of the blocks is never taken for "not blocked".
    @Test
    func aFailedReadOfTheBlocksKeepsTheBlock() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: .approved))
        service.listAgentBlocksOfContactReturnValue = .failure(.transport(underlying: URLError(.notConnectedToInternet)))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)
        try await Task.sleep(for: .milliseconds(30))

        #expect(service.listAgentBlocksOfContactCalled)
        #expect(viewModel.context.viewState.isBlocked)
        #expect(viewModel.context.viewState.showsBlockBanner)
    }

    /// The bar went away under VoiceOver without a word: a card that closes on screen says how it ended.
    @Test
    func aCardThatClosesOnScreenIsAnnounced() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        var announcements: [String] = []
        let announce: @MainActor (String) -> Void = { announcements.append($0) }
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      announce: announce)
        try await load(viewModel)
        #expect(announcements.isEmpty, "A card read pending says nothing")

        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .rejected))
        let closed = deferFulfillment(viewModel.context.observe(\.viewState.isClosed)) { $0 }
        viewModel.context.send(viewAction: .appeared)
        try await closed.fulfill()
        #expect(announcements == [UntranslatedL10n.screenApprovalDetailClosedRejected])

        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(30))
        #expect(announcements.count == 1, "A card already closed isn't announced again")
    }

    /// A 409's alert says it for itself: no announcement on top of it.
    @Test
    func aConflictIsNotAnnouncedOverItsAlert() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        service.decideApprovalIdDecisionReturnValue = .failure(.conflict(detail: "already decided"))
        var announcements: [String] = []
        let announce: @MainActor (String) -> Void = { announcements.append($0) }
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      announce: announce)
        try await load(viewModel)

        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .expired))
        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .alreadyClosed }
        viewModel.context.send(viewAction: .approve)
        try await alerted.fulfill()
        #expect(announcements.isEmpty)
    }

    // MARK: Round 2 (review, 2026-11-28)

    /// A quiet re-read after this session's decide answered `send_failed` keeps "not sent": the platform's card says so.
    @Test
    func aRereadAfterASendFailureKeepsNotSent() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        let unsent = Self.fixture("generic", state: .approved, delivery: .notSent, decidedAt: Date())
        service.decideApprovalIdDecisionReturnValue = .success(ApprovalDecisionResult(approval: unsent, delivery: .sendFailed(reason: "homeserver down")))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)
        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo?.id)) { $0 == .sendFailed }
        viewModel.context.send(viewAction: .approve)
        try await alerted.fulfill()

        service.fetchApprovalIdReturnValue = .success(unsent)
        viewModel.context.send(viewAction: .appeared)
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.fetchApprovalIdCallsCount == 2)
        #expect(viewModel.context.viewState.closedOutcome == .approvedNotSent)
    }

    /// A card open while its message is `sending` follows the sync: the `approval.changed` that brings `sent` turns the
    /// heading to "Message sent", and VoiceOver hears it (the top, "You approved this.", doesn't change).
    @Test(arguments: [(ApprovalState.approved, ApprovalDetailScreenClosedOutcome.approved),
                      (.edited(newBody: "Sent like this"), .approvedWithEdits)])
    func aSendingCardTurnsSentWhenTheSyncSaysItChanged(state: ApprovalState, outcome: ApprovalDetailScreenClosedOutcome) async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: state, delivery: .sending))
        let store = try await AgentsStore.streamed(service: service)
        var announcements: [String] = []
        let announce: @MainActor (String) -> Void = { announcements.append($0) }
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      agentsStore: store, announce: announce)
        try await load(viewModel)
        #expect(viewModel.context.viewState.closedOutcome == outcome)
        #expect(viewModel.context.viewState.draftSectionTitle == UntranslatedL10n.screenApprovalDetailDraftSectionTitle)

        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: state, delivery: .sent))
        let sent = deferFulfillment(viewModel.context.observe(\.viewState.draftSectionTitle)) { $0 == UntranslatedL10n.screenApprovalDetailSentSectionTitle }
        try await store.apply([.approvalChanged(approvalID: "appr-1")])
        try await sent.fulfill()
        #expect(viewModel.context.viewState.closedOutcome == outcome)
        #expect(service.fetchApprovalIdCallsCount == 2)
        #expect(announcements == [UntranslatedL10n.screenApprovalDetailSentSectionTitle], "The changed heading is announced")

        try await store.apply([.approvalChanged(approvalID: "appr-1")])
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.fetchApprovalIdCallsCount == 3)
        #expect(announcements.count == 1, "Read again unchanged: nothing more is announced")
    }

    /// A re-read after `approval.changed` that failed isn't asked for again by that change: the resumed stream reads the
    /// card once more, with no timer.
    @Test
    func aFailedRereadIsReadAgainWhenTheStreamResumes() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .approved, delivery: .sending))
        let store = try await AgentsStore.streamed(service: service)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      agentsStore: store)
        try await load(viewModel)

        service.fetchApprovalIdReturnValue = .failure(.transport(underlying: URLError(.notConnectedToInternet)))
        try await store.apply([.approvalChanged(approvalID: "appr-1")])
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.fetchApprovalIdCallsCount == 2)

        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .approved, delivery: .notSent))
        let unsent = deferFulfillment(viewModel.context.observe(\.viewState.closedOutcome)) { $0 == .approvedNotSent }
        try await store.resumeStream()
        try await unsent.fulfill()
        #expect(service.fetchApprovalIdCallsCount == 3, "Read once more on the resume")

        try await store.resumeStream()
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.fetchApprovalIdCallsCount == 3, "A resume after a read that answered reads nothing")
    }

    /// A resume reads nothing while the card isn't shown, even after a failed read: showing it again reads it.
    @Test
    func aResumeDoesNotReadACoveredCard() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .approved, delivery: .sending))
        let store = try await AgentsStore.streamed(service: service)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      agentsStore: store)
        try await load(viewModel)
        service.fetchApprovalIdReturnValue = .failure(.transport(underlying: URLError(.notConnectedToInternet)))
        try await store.apply([.approvalChanged(approvalID: "appr-1")])
        try await Task.sleep(for: .milliseconds(50))

        viewModel.context.send(viewAction: .disappeared)
        try await store.resumeStream()
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.fetchApprovalIdCallsCount == 2, "Covered: nothing read")
    }

    /// The `approval.changed` that brings `not_sent` to a card open while `sending` turns its top to "not sent", and
    /// VoiceOver hears the changed top.
    @Test(arguments: [(ApprovalState.approved, ApprovalDetailScreenClosedOutcome.approvedNotSent),
                      (.edited(newBody: "Sent like this"), .approvedWithEditsNotSent)])
    func aSendingCardTurnsNotSentWhenTheSyncSaysItChanged(state: ApprovalState, outcome: ApprovalDetailScreenClosedOutcome) async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: state, delivery: .sending))
        let store = try await AgentsStore.streamed(service: service)
        var announcements: [String] = []
        let announce: @MainActor (String) -> Void = { announcements.append($0) }
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      agentsStore: store, announce: announce)
        try await load(viewModel)
        #expect(viewModel.context.viewState.closedOutcome != outcome)

        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: state, delivery: .notSent))
        let unsent = deferFulfillment(viewModel.context.observe(\.viewState.closedOutcome)) { $0 == outcome }
        try await store.apply([.approvalChanged(approvalID: "appr-1")])
        try await unsent.fulfill()
        #expect(viewModel.context.viewState.draftSectionTitle == UntranslatedL10n.screenApprovalDetailDraftSectionTitle)
        #expect(announcements == [outcome.text], "The changed top is announced")
    }

    /// Another approval's change doesn't read this card, however long it has been `sending`.
    @Test
    func anotherApprovalsChangeDoesNotReadASendingCard() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .approved, delivery: .sending))
        let store = try await AgentsStore.streamed(service: service)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      agentsStore: store)
        try await load(viewModel)

        try await store.apply([.approvalChanged(approvalID: "appr-other")])
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.fetchApprovalIdCallsCount == 1)
    }

    /// A block card's names waited for the blocks.
    @Test
    func aBlockCardsNamesDoNotWaitForTheBlocks() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: .approved))
        let (gate, release) = AsyncStream<Void>.makeStream()
        service.listAgentBlocksOfContactClosure = { _ in
            for await _ in gate { }
            return Self.blocks(byTheAgent: true)
        }
        let clientProxy = ClientProxyMock(.init())
        clientProxy.profileForReturnValue = .success(.init(userID: "@spam:example.com", displayName: "Spam Bot"))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: clientProxy)
        let named = deferFulfillment(viewModel.context.observe(\.viewState.blockTargetDisplayName)) { $0 == "Spam Bot" }
        viewModel.context.send(viewAction: .appeared)
        try await named.fulfill()
        #expect(viewModel.context.viewState.agentBlocksThemNow == nil, "The blocks are still on their way")
        release.finish()
    }

    /// A closed block card's top changed after it showed ("Blocked" to a status row, "nobody was blocked" to
    /// "Blocked"): it holds placeholders until the blocks answer.
    @Test(arguments: [ApprovalState.approved, .expired])
    func aClosedBlockCardHoldsItsTopUntilTheBlocksAnswer(state: ApprovalState) async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: state))
        let (gate, release) = AsyncStream<Void>.makeStream()
        service.listAgentBlocksOfContactClosure = { _ in
            for await _ in gate { }
            return Self.blocks(byTheAgent: false)
        }
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      blockReadTimeout: 60)
        try await load(viewModel)
        try await Task.sleep(for: .milliseconds(20))
        #expect(viewModel.context.viewState.isReadingBlocks)

        let shown = deferFulfillment(viewModel.context.observe(\.viewState.isReadingBlocks)) { !$0 }
        release.finish()
        try await shown.fulfill()
        #expect(viewModel.context.viewState.agentBlocksThemNow == false)
        #expect(!viewModel.context.viewState.isBlocked)
    }

    /// Blocks that don't answer in time leave the top as it would read without them.
    @Test
    func aSlowReadOfTheBlocksStopsHoldingTheTop() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: .approved))
        let (gate, release) = AsyncStream<Void>.makeStream()
        service.listAgentBlocksOfContactClosure = { _ in
            for await _ in gate { }
            return Self.blocks(byTheAgent: true)
        }
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      blockReadTimeout: 0.3)
        let reading = deferFulfillment(viewModel.context.observe(\.viewState.isReadingBlocks)) { $0 }
        viewModel.context.send(viewAction: .appeared)
        try await reading.fulfill()
        let shown = deferFulfillment(viewModel.context.observe(\.viewState.isReadingBlocks)) { !$0 }
        try await shown.fulfill()
        #expect(viewModel.context.viewState.agentBlocksThemNow == nil, "The blocks never answered")
        #expect(viewModel.context.viewState.isBlocked, "As it read without the blocks")
        release.finish()
    }

    /// A pending block card has nothing to wait for.
    @Test
    func aPendingBlockCardHoldsNothing() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: .pending))
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()))
        try await load(viewModel)
        try await Task.sleep(for: .milliseconds(20))
        #expect(!viewModel.context.viewState.isReadingBlocks)
        #expect(!service.listAgentBlocksOfContactCalled)
    }

    /// Re-reads asked for while one is on its way make one more after it, not one each.
    @Test
    func rereadsAskedForMeanwhileAreReadOnce() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .pending))
        let store = try await AgentsStore.streamed(service: service)
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      agentsStore: store)
        try await load(viewModel)
        // A value held but not shown: only the lost position marks it stale, so it says when that frame has landed.
        let usage = AgentsResource.usage(agentID: "agent-1")
        let usageScreen = NSObject()
        service.fetchAgentUsageAgentIDReturnValue = .success(AgentUsage(current: .init(period: .week, startsAt: .distantPast, resetsAt: .distantFuture,
                                                                                       usedPercent: 12, limitReached: false, categories: []),
                                                                        days: []))
        store.show(usage, by: usageScreen)
        await store.settle()
        store.stopShowing(usage, by: usageScreen)
        #expect(!store.isStale(usage))

        let (gate, release) = AsyncStream<Void>.makeStream()
        service.fetchApprovalIdClosure = { _ in
            for await _ in gate { }
            return .success(Self.fixture("generic", state: .rejected))
        }
        viewModel.context.send(viewAction: .appeared)
        try await syncEventually("the re-read leaves") { service.fetchApprovalIdCallsCount == 2 }
        viewModel.context.send(viewAction: .appeared)
        try await store.send([.approvalChanged(approvalID: "appr-1")])
        try await store.markEverythingStale(settling: false)
        // The lost position reached the core, and the change sent before it on the stream did too.
        try await syncEventually("the stream's asks arrive") { store.isStale(usage) && store.isStale(.approval(approvalID: "appr-1")) }
        #expect(service.fetchApprovalIdCallsCount == 2, "One read on its way")

        release.finish()
        try await syncEventually("one more read after it") { service.fetchApprovalIdCallsCount >= 3 }
        await store.settle()
        #expect(service.fetchApprovalIdCallsCount == 3, "And one more after it")
    }

    /// Review O1: two cards of one approval (back, then open again while the first read is slow). The read on its way
    /// left for the first card; the second still ends loaded, not on its placeholder with no Retry.
    @Test
    func aSecondCardOpenedWhileTheFirstReadRunsLoadsToo() async throws {
        let service = AgentPlatformServiceMock()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let isFirstRead = FirstReadFlag()
        service.fetchApprovalIdClosure = { _ in
            if isFirstRead.take() {
                for await _ in gate { }
            }
            return .success(Self.fixture("generic", state: .pending))
        }
        let store = try await AgentsStore.streamed(service: service)
        let first = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                  agentsStore: store)
        first.context.send(viewAction: .appeared)
        try await syncEventually("the first card's read leaves") { service.fetchApprovalIdCallsCount == 1 }

        let second = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                   agentsStore: store)
        second.context.send(viewAction: .appeared)
        release.finish()

        try await syncEventually("both cards load") {
            if case .loaded = first.context.viewState.loadState, case .loaded = second.context.viewState.loadState { true } else { false }
        }
    }

    // MARK: Round 3 (review, 2026-11-28)

    /// A covered card was read again by a sync change or the foreground: nothing is read while it isn't shown, and
    /// showing it again reads it.
    @Test
    func aCoveredCardIsNotReadUntilItShowsAgain() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .approved, delivery: .sending))
        let store = try await AgentsStore.streamed(service: service)
        let returns = PassthroughSubject<Void, Never>()
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-1", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      agentsStore: store, appReturns: returns.eraseToAnyPublisher())
        try await load(viewModel)

        viewModel.context.send(viewAction: .disappeared)
        try await store.apply([.approvalChanged(approvalID: "appr-1")])
        returns.send(())
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.fetchApprovalIdCallsCount == 1, "Covered: nothing read")

        service.fetchApprovalIdReturnValue = .success(Self.fixture("generic", state: .approved, delivery: .notSent))
        let unsent = deferFulfillment(viewModel.context.observe(\.viewState.closedOutcome)) { $0 == .approvedNotSent }
        viewModel.context.send(viewAction: .appeared)
        try await unsent.fulfill()
        #expect(service.fetchApprovalIdCallsCount == 2, "Shown again: read")
    }

    /// A second read of the blocks that failed ended the first read's hold, and the top showed the guess, then changed.
    @Test
    func onlyTheReadHoldingTheTopEndsTheHold() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchApprovalIdReturnValue = .success(Self.fixture("blockRequest", state: .approved))
        let reads = ReadCounter()
        let (gate, release) = AsyncStream<Void>.makeStream()
        service.listAgentBlocksOfContactClosure = { _ in
            guard reads.next() == 1 else { return .failure(.transport(underlying: URLError(.notConnectedToInternet))) }
            for await _ in gate { }
            return Self.blocks(byTheAgent: true)
        }
        let viewModel = ApprovalDetailScreenViewModel(approvalID: "appr-block", agentPlatformService: service, clientProxy: ClientProxyMock(.init()),
                                                      blockReadTimeout: 60)
        try await load(viewModel)
        try await syncEventually("the first read holds the top") { reads.count == 1 }
        #expect(viewModel.context.viewState.isReadingBlocks)

        viewModel.context.send(viewAction: .appeared)
        try await syncEventually("a second read, which fails") { reads.count == 2 }
        // Re-reads run one after another: a third one leaves only once the second has ended, its failure handled.
        viewModel.context.send(viewAction: .appeared)
        try await syncEventually("the second read has ended") { service.fetchApprovalIdCallsCount == 3 }
        #expect(viewModel.context.viewState.isReadingBlocks, "Still held by the first")

        let shown = deferFulfillment(viewModel.context.observe(\.viewState.isReadingBlocks)) { !$0 }
        release.finish()
        try await shown.fulfill()
        #expect(viewModel.context.viewState.isBlocked)
    }
}

/// Counts the calls made to a mock.
private nonisolated final class ReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var count: Int {
        lock.withLock { calls }
    }

    func next() -> Int {
        lock.withLock {
            calls += 1
            return calls
        }
    }
}

/// True once: the first read of a test, held.
private nonisolated final class FirstReadFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isFirst = true

    func take() -> Bool {
        lock.withLock {
            defer { isFirst = false }
            return isFirst
        }
    }
}
