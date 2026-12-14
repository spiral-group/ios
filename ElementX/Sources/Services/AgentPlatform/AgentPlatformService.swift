//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: concrete `AgentPlatformServiceProtocol` impl
// that wraps the swift-openapi-generator-produced typed client.
//
// Wiring shape (called once during AppCoordinator boot, after
// UserSession is ready):
//
//   let bridge = MatrixSDKAuthBridge(clientProxy: clientProxy)
//   let client = try AgentPlatformClient(
//       serverURL: AppSettings.agentPlatformBaseURL,
//       authProvider: bridge
//   )
//   let service = AgentPlatformService(client: client)
//
// Then `service` is injected into ViewModels via the standard
// `Parameters` struct pattern. See
// `docs/project/DESIGNS/agent-platform-services.md` for the
// full target shape.
//
// At M2.3 close-out the service surface is intentionally narrow
// (2 endpoints — list personal agents + list pending approvals)
// — enough to wire end-to-end + add the first UI screens. Each
// new screen lands its own protocol-extension method as it ships.

import AgentPlatformClient
import Combine
import Foundation
import MatrixRustSDK
import OpenAPIRuntime

/// Concrete `AgentPlatformServiceProtocol` implementation.
///
/// Holds a strong reference to `AgentPlatformClient` (which
/// holds the URLSession transport + AuthMiddleware). One
/// instance per UserSession; recreate on logout / session swap.
///
/// ### Stale-token resilience
///
/// MAS access tokens have a fixed TTL (5 min by default). The
/// underlying matrix-rust-sdk performs background refreshes on
/// its own 401 responses and writes the new token back to the
/// shared keychain, but our REST client sits outside that loop —
/// `MatrixSDKAuthBridge.currentAccessToken()` reads whatever the
/// keychain contains *at request time*.
///
/// During session boot the keychain may still hold the about-to-
/// expire token until the SDK's first sync round-trip triggers a
/// refresh. Any REST call fired in that window (e.g. the
/// AppCoordinator smoke) sees a 401 even though the credentials
/// will be valid ~100-200 ms later.
///
/// The service therefore wraps every endpoint in
/// `withUnauthorizedRetry`: on the first 401 it sleeps briefly
/// (long enough for the SDK to land its refresh) and replays the
/// call once. Persistent 401 still surfaces as
/// `AgentPlatformError.unauthorized` to the caller.
@MainActor
final class AgentPlatformService: AgentPlatformServiceProtocol {
    let client: AgentPlatformClient

    /// Single retry window for stale-access-token races. 700 ms
    /// is comfortably longer than the observed matrix-rust-sdk
    /// refresh latency (~100-300 ms on Wi-Fi) but short enough
    /// that genuine permission failures still surface within
    /// human-perceptible time.
    nonisolated static let unauthorizedRetryDelay: Duration = .milliseconds(700)

    /// The wait a call-controls 503 carries back to a caller that retries it itself (the attach, the controls read):
    /// the contract's `Retry-After: 5`. A test passes a shorter one.
    let serviceUnavailableRetryDelay: Duration
    
    /// How many times, and how long by default, a `/tools` arm or catalog read, or a session-control write, answered
    /// 503 is tried again: the room has no kind for the agent yet (the app invited it a moment ago and it hasn't
    /// joined), or its member count, or the call's participants, couldn't be read (backend `980a367f` and
    /// `classify_room`, `docs/API.md` § "No kind, no arm"). The 503's `Retry-After` replaces a wait, up to 5 s; these
    /// apply when it sends none. The screen shows its loading or saving state meanwhile; after the last one the 503 is
    /// the answer. A test passes shorter ones.
    let roomKindRetryDelays: [Duration]
    
    /// 10 s in all when the 503 says nothing: an agent joins on the homeserver's next delivery.
    nonisolated static let defaultRoomKindRetryDelays: [Duration] = [.seconds(2), .seconds(3), .seconds(5)]
    
    /// The longest `Retry-After` a `/tools` retry follows: the contract's own value.
    nonisolated static let maximumRoomKindRetryAfter: Duration = .seconds(5)
    
    /// How the service waits before a `roomKindRetryDelays` retry: a sleep a cancellation ends early. A test holds or
    /// records it.
    let roomKindWait: @Sendable (Duration) async -> Void
    
    /// AGENT-PLATFORM (1.0.3): the host the one-time identity pages (New phrase, Add Sign in with Apple) must be
    /// on; `nil` when the platform URL belongs to no known environment, which leaves only the `https` check.
    let identityHost: String?

    // AGENT-PLATFORM (decision 98)
    private let ownerBlocksResyncSubject = PassthroughSubject<Void, Never>()
    var ownerBlocksResyncPublisher: AnyPublisher<Void, Never> {
        ownerBlocksResyncSubject.eraseToAnyPublisher()
    }

    // AGENT-PLATFORM (decision 136)
    let personalAssistantSightings: PersonalAssistantSightings

    // AGENT-PLATFORM: feed (Brief 0082)
    let feed: FeedServiceProtocol

    /// - Parameter feedCacheDirectory: where the feed keeps its first page for
    ///   the offline state; the session's cache directory, `nil` for none.
    init(client: AgentPlatformClient,
         feedCacheDirectory: URL? = nil,
         feedAccountSettings: AccountSettings? = nil,
         serviceUnavailableRetryDelay: Duration = .seconds(5),
         roomKindRetryDelays: [Duration] = AgentPlatformService.defaultRoomKindRetryDelays,
         roomKindWait: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         identityHost: String? = SpiralEnvironment.current.identityHost) {
        self.client = client
        self.serviceUnavailableRetryDelay = serviceUnavailableRetryDelay
        self.roomKindRetryDelays = roomKindRetryDelays
        self.roomKindWait = roomKindWait
        self.identityHost = identityHost
        personalAssistantSightings = PersonalAssistantSightings()
        feed = FeedService(client: client, cacheDirectory: feedCacheDirectory, accountSettings: feedAccountSettings)
    }

    /// The rows the owner's blocks live in were dropped or created.
    func ownerBlocksNeedResync() {
        ownerBlocksResyncSubject.send()
    }

    // MARK: - Personal agents

    func listMyPersonalAgents() async -> Result<MyPersonalAgentsView, AgentPlatformError> {
        // Brief 0038: GET /me/personal-agents is gone — walk the canonical
        // surface: directory (carries provisioning_status) -> the solo
        // space's detail -> its personal_assistant cards.
        let result = await withUnauthorizedRetry { [client] () async throws -> Result<MyPersonalAgentsView, AgentPlatformError> in
            let dirResponse = try await client.underlying.listMyAgentSpaces(.init())
            let directory: Components.Schemas.ListAgentSpacesResponse
            switch dirResponse {
            case .ok(let ok):
                directory = try ok.body.json
            case .unauthorized:
                return .failure(.unauthorized)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }

            let status = MyPersonalAgentsView.ProvisioningStatus(rawValue: directory.provisioningStatus) ?? .idle
            guard let solo = directory.spaces.first(where: { $0.kind == "solo" }) else {
                // Personal space not reconciled yet — same shape the old
                // endpoint answered pre-reconcile.
                return .success(.init(agents: [], provisioningStatus: status))
            }

            let detailResponse = try await client.underlying.fetchMyAgentSpace(.init(path: .init(orgId: solo.orgId)))
            switch detailResponse {
            case .ok(let ok):
                let body = try ok.body.json
                let agents = body.agents
                    .filter { $0.kind == "personal_assistant" }
                    .map {
                        PersonalAgentSummary(id: $0.agentId,
                                             matrixUserID: $0.matrixUserId,
                                             displayName: $0.displayName,
                                             avatarMXC: $0.avatarMxc,
                                             visibility: $0.visibility,
                                             lifecycleState: $0.lifecycleState)
                    }
                return .success(.init(agents: agents, provisioningStatus: status))
            case .unauthorized:
                return .failure(.unauthorized)
            case .forbidden:
                return .failure(.forbidden)
            case .notFound:
                return .failure(.notFound)
            case .badRequest:
                return .failure(.validation(detail: "bad request"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
        if case .success(let view) = result {
            personalAssistantSeen(view.agents.first?.id)
        }
        return result
    }

    // MARK: - Notifications hub (Brief 0041 D3, ADR-0054)

    func fetchNotifications(activityCursor: String?,
                            limit: Int) async -> Result<NotificationsSnapshot, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.getNotifications(.init(query: .init(limit: Int64(max(1, min(limit, 100))),
                                                                                           cursor: activityCursor)))
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                return .success(Self.mapNotifications(body))
            case .badRequest(let bad):
                let detail = (try? bad.body.applicationProblemJson.detail) ?? "bad request"
                return .failure(.validation(detail: detail))
            case .unauthorized:
                return .failure(.unauthorized)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    func dismissVisitorMessage(id: String) async -> Result<Void, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            switch try await client.underlying.dismissVisitorMessage(.init(path: .init(id: id))) {
            case .noContent:
                return .success(())
            case .badRequest(let bad):
                return .failure(.validation(detail: (try? bad.body.applicationProblemJson.detail) ?? "id"))
            case .unauthorized:
                return .failure(.unauthorized)
            case .notFound:
                return .failure(.notFound)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    func markNotificationsSeen() async -> Result<Date, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            // Omit `last_seen_at` — the server clock is the marker
            // (avoids client-clock skew rewinding the badge; the
            // upsert is monotonic server-side anyway).
            let response = try await client.underlying.putLastSeen(.init(body: .json(.init(lastSeenAt: nil))))
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                return .success(body.lastSeenAt)
            case .unauthorized:
                return .failure(.unauthorized)
            case .badRequest:
                return .failure(.validation(detail: "bad request"))
            case .unprocessableContent:
                return .failure(.validation(detail: "unprocessable"))
            case .unsupportedMediaType:
                return .failure(.validation(detail: "unsupported media type"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    private nonisolated static func mapNotifications(_ body: Components.Schemas.NotificationsResponse) -> NotificationsSnapshot {
        let approvals = body.needsAction.approvals.map {
            NeedsActionItem.approval(ApprovalSummary(id: $0.id,
                                                     agentID: $0.agentId,
                                                     draftBody: $0.draftBody,
                                                     targetRoomID: $0.targetRoomId,
                                                     createdAt: $0.createdAt,
                                                     counterpartMXID: mapContext($0.contextSnapshot,
                                                                                 draftBody: $0.draftBody,
                                                                                 targetRoomID: $0.targetRoomId).counterpartMXID))
        }
        let verifications = body.needsAction.verifications.compactMap(Self.mapVerificationSummary).map {
            NeedsActionItem.verification($0)
        }
        // Interleave the two families newest-first — the wire keeps
        // them separate (each family already has a wire type), the
        // pinned section renders one chronological list.
        let needsAction = (approvals + verifications)
            .sorted { $0.createdAt > $1.createdAt }
        return NotificationsSnapshot(needsAction: needsAction,
                                     activity: body.activity.map(Self.mapActivityEntry),
                                     nextActivityCursor: body.nextActivityCursor,
                                     lastSeenAt: body.lastSeenAt,
                                     unseenCount: Int(body.unseenCount),
                                     visitorMessages: body.visitorMessages.map {
                                         VisitorMessage(id: $0.id,
                                                        kind: .init(serverValue: $0.kind),
                                                        agentID: $0.agentId,
                                                        visitorMXID: $0.visitorMxid,
                                                        roomID: $0.roomId,
                                                        body: $0.body,
                                                        createdAt: $0.createdAt)
                                     })
    }

    func fetchApproval(id: String) async -> Result<ApprovalDetail, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.fetchApproval(.init(path: .init(id: id)))
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                guard let detail = Self.mapApprovalDetail(body) else {
                    return .failure(.validation(detail: "approval payload unparseable"))
                }
                return .success(detail)
            case .unauthorized:
                return .failure(.unauthorized)
            case .forbidden:
                return .failure(.forbidden)
            case .notFound(let notFound):
                return .failure(Self.mapApprovalNotFound(type: (try? notFound.body.applicationProblemJson)?._type))
            case .badRequest:
                return .failure(.validation(detail: "bad request"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    func decideApproval(id: String, decision: ApprovalDecision) async -> Result<ApprovalDecisionResult, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let requestBody: Components.Schemas.DecideRequest
            switch decision {
            case .approve:
                requestBody = .approve(.init(action: .approve))
            case .reject:
                requestBody = .reject(.init(action: .reject))
            case .edit(let newBody):
                requestBody = .edit(.init(action: .edit, newBody: newBody))
            }
            let response = try await client.underlying.decideHandler(.init(path: .init(id: id),
                                                                           body: .json(requestBody)))
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                guard let approval = Self.mapApprovalDetail(body.approval) else {
                    return .failure(.validation(detail: "approval payload unparseable"))
                }
                let delivery = Self.mapDelivery(body.delivery)
                return .success(.init(approval: approval, delivery: delivery))
            case .badRequest(let bad):
                let detail = (try? bad.body.applicationProblemJson.detail) ?? "bad request"
                return .failure(.validation(detail: detail))
            case .unauthorized:
                return .failure(.unauthorized)
            case .forbidden:
                return .failure(.forbidden)
            case .notFound(let notFound):
                return .failure(Self.mapApprovalNotFound(type: (try? notFound.body.applicationProblemJson)?._type))
            case .conflict(let conflict):
                // Two 409s, told apart by `type`: the platform refused an
                // approve to a person the owner blocked (the card is closed),
                // or the approval was already decided.
                let problem = try? conflict.body.applicationProblemJson
                if problem?._type == AgentPlatformError.targetBlockedTypeURI {
                    return .failure(.targetBlocked)
                }
                if problem?._type == AgentPlatformError.agentPausedTypeURI {
                    return .failure(.agentPaused)
                }
                return .failure(.conflict(detail: problem?.detail ?? "already decided"))
            case .unprocessableContent:
                return .failure(.validation(detail: "unprocessable"))
            case .unsupportedMediaType:
                return .failure(.validation(detail: "unsupported media type"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    // MARK: - Verifications (S156)

    func listVerificationsForAgent(agentID: String) async -> Result<[VerificationSummary], AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.listForAgent(.init(path: .init(agentId: agentID)))
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                let items = body.items.compactMap(Self.mapVerificationSummary)
                return .success(items)
            case .unauthorized:
                return .failure(.unauthorized)
            case .forbidden:
                return .failure(.forbidden)
            case .notFound:
                return .failure(.notFound)
            case .badRequest:
                return .failure(.validation(detail: "bad request"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    func fetchVerification(id: String) async -> Result<VerificationDetail, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.fetchDetail(.init(path: .init(id: id)))
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                return .success(Self.mapVerificationDetail(body))
            case .unauthorized:
                return .failure(.unauthorized)
            case .forbidden:
                return .failure(.forbidden)
            case .notFound:
                return .failure(.notFound)
            case .badRequest:
                return .failure(.validation(detail: "bad request"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    func confirmVerification(id: String) async -> Result<VerificationDetail, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            // The UI gates this call behind a strict-SAS checkbox,
            // so by the time we POST, the owner has acknowledged.
            // The backend rejects `comparison_acknowledged != true`
            // with 422 — we never send anything but `true`.
            let requestBody = Components.Schemas.ConfirmRequest(comparisonAcknowledged: true)
            let response = try await client.underlying.confirmHandler(.init(path: .init(id: id),
                                                                            body: .json(requestBody)))
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                return .success(Self.mapVerificationDetail(body))
            case .unauthorized:
                return .failure(.unauthorized)
            case .forbidden:
                return .failure(.forbidden)
            case .notFound:
                return .failure(.notFound)
            case .conflict(let conflict):
                // 409 = the matrix-sdk-crypto OlmMachine no longer
                // tracks this VerificationRequest (orchestrator
                // restart, remote cancelled, deadline elapsed).
                // The DB row gets marked cancelled silently on the
                // server; the UI surfaces a "request expired"
                // message so the owner can move on.
                let detail = (try? conflict.body.applicationProblemJson.detail) ?? "verification request no longer active"
                return .failure(.conflict(detail: detail))
            case .unprocessableContent(let unprocessable):
                // 422 = wrong state (not pending_owner — UI
                // shouldn't have shown the Confirm button) or SAS
                // not yet ready (race: emojis arrived after the
                // user opened the screen but cleared before tap).
                let detail = (try? unprocessable.body.applicationProblemJson.detail) ?? "verification not actionable"
                return .failure(.validation(detail: detail))
            case .badRequest:
                return .failure(.validation(detail: "bad request"))
            case .unsupportedMediaType:
                return .failure(.validation(detail: "unsupported media type"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    func rejectVerification(id: String) async -> Result<VerificationDetail, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.rejectHandler(.init(path: .init(id: id)))
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                return .success(Self.mapVerificationDetail(body))
            case .unauthorized:
                return .failure(.unauthorized)
            case .forbidden:
                return .failure(.forbidden)
            case .notFound:
                return .failure(.notFound)
            case .unprocessableContent(let unprocessable):
                let detail = (try? unprocessable.body.applicationProblemJson.detail) ?? "verification not actionable"
                return .failure(.validation(detail: detail))
            case .badRequest:
                return .failure(.validation(detail: "bad request"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    // MARK: - Agent activity (Phase R3.5 E1)

    func listAgentActivity(agentID: String,
                           filter: ActionOutcomeFilter,
                           cursor: String?,
                           limit: Int) async -> Result<AgentActivityPage, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            // Server clamps `[1, 100]` but mirroring the bound
            // here gives a faster failure mode for typo'd callers
            // + lets the generated `Int64` cast safely.
            let clampedLimit = Int64(max(1, min(limit, 100)))
            let response = try await client.underlying.listAgentActivity(.init(path: .init(id: agentID),
                                                                               query: .init(state: filter.wireValue,
                                                                                            limit: clampedLimit,
                                                                                            cursor: cursor)))
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                let items = body.items.map(Self.mapActivityEntry)
                return .success(.init(items: items, nextCursor: body.nextCursor))
            case .badRequest(let bad):
                let detail = (try? bad.body.applicationProblemJson.detail) ?? "bad request"
                return .failure(.validation(detail: detail))
            case .unauthorized:
                return .failure(.unauthorized)
            case .forbidden:
                return .failure(.forbidden)
            case .notFound:
                return .failure(.notFound)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    // MARK: - Outreach queue (S159)

    func enqueueOutreachTargets(agentID: String,
                                mxids: [String]) async -> Result<EnqueueOutreachResult, AgentPlatformError> {
        // Backend hard-caps the batch at 200; iOS clamps here
        // too so a paste of 5000 doesn't get a generic 400
        // back. We only surface the cap; the editor's Save
        // button enforces the upper bound visually too.
        if mxids.isEmpty {
            return .failure(.validation(detail: "at least one MXID required"))
        }
        if mxids.count > 200 {
            return .failure(.validation(detail: "batch size capped at 200"))
        }

        return await withUnauthorizedRetry { [client] in
            let requestBody = Components.Schemas.EnqueueRequest(mxids: mxids)
            let response = try await client.underlying.enqueue(.init(path: .init(id: agentID),
                                                                     body: .json(requestBody)))
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                return .success(Self.mapEnqueueResponse(body))
            case .badRequest(let bad):
                let detail = (try? bad.body.applicationProblemJson.detail) ?? "bad request"
                return .failure(.validation(detail: detail))
            case .unauthorized:
                return .failure(.unauthorized)
            case .forbidden:
                return .failure(.forbidden)
            case .notFound:
                return .failure(.notFound)
            case .conflict(let conflict):
                let detail = (try? conflict.body.applicationProblemJson.detail) ?? "agent behaviour is not Outreach"
                return .failure(.conflict(detail: detail))
            case .unprocessableContent:
                return .failure(.validation(detail: "unprocessable"))
            case .unsupportedMediaType:
                return .failure(.validation(detail: "unsupported media type"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    func listOutreachQueue(agentID: String,
                           status: OutreachTargetStatus?,
                           limit: Int) async -> Result<[OutreachQueueEntry], AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let clampedLimit = Int64(max(1, min(limit, 500)))
            let response = try await client.underlying.listQueue(.init(path: .init(id: agentID),
                                                                       query: .init(status: status?.wireValue,
                                                                                    limit: clampedLimit)))
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                return .success(body.items.map(Self.mapOutreachQueueEntry))
            case .badRequest(let bad):
                let detail = (try? bad.body.applicationProblemJson.detail) ?? "unknown status filter"
                return .failure(.validation(detail: detail))
            case .unauthorized:
                return .failure(.unauthorized)
            case .forbidden:
                return .failure(.forbidden)
            case .notFound:
                return .failure(.notFound)
            case .conflict(let conflict):
                let detail = (try? conflict.body.applicationProblemJson.detail) ?? "agent behaviour is not Outreach"
                return .failure(.conflict(detail: detail))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    private nonisolated static func mapOutreachQueueEntry(_ wire: Components.Schemas.OutreachQueueEntry) -> OutreachQueueEntry {
        OutreachQueueEntry(id: wire.id,
                           targetMXID: wire.targetMxid,
                           status: OutreachTargetStatus(wire: wire.status),
                           approvalID: wire.approvalId,
                           draftBody: wire.draftBody,
                           errorMessage: wire.errorMessage,
                           createdAt: wire.createdAt,
                           updatedAt: wire.updatedAt)
    }

    private nonisolated static func mapEnqueueResponse(_ wire: Components.Schemas.EnqueueResponse) -> EnqueueOutreachResult {
        EnqueueOutreachResult(items: wire.items.map(mapEnqueueResponseItem),
                              accepted: Int(wire.accepted),
                              rejected: Int(wire.rejected))
    }

    /// Map wire `EnqueueResponseItem` (allOf of a per-MXID
    /// envelope + the discriminated `EnqueueItemOutcome` enum)
    /// into our display DTO. The generated type's `value2`
    /// holds the per-item `target_mxid`; the outcome is `value1`, discriminated
    /// by its `status`.
    private nonisolated static func mapEnqueueResponseItem(_ wire: Components.Schemas.EnqueueResponseItem) -> EnqueueOutreachItem {
        let mxid = wire.value2.targetMxid
        let outcome: EnqueueOutreachOutcome
        switch wire.value1 {
        case .queued(let queued):
            outcome = .queued(id: queued.id)
        case .duplicate:
            outcome = .duplicate
        case .invalid(let invalid):
            outcome = .invalid(reason: invalid.reason)
        }
        return EnqueueOutreachItem(targetMXID: mxid, outcome: outcome)
    }

    // MARK: - Public user profile (S157)

    func fetchUserProfile(mxid: String) async -> Result<UserProfileView, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.getUserProfile(.init(path: .init(mxid: mxid)))
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                return .success(Self.mapUserProfile(body))
            case .unauthorized:
                return .failure(.unauthorized)
            case .notFound:
                return .failure(.notFound)
            case .badRequest:
                return .failure(.validation(detail: "bad request"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    // MARK: - Invite links (Brief 0073 / ADR-0008)
    
    func fetchMyInvite() async -> Result<MyInvite, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.getMyInvite()
            switch response {
            case .ok(let ok):
                return try Self.mapMyInvite(ok.body.json)
            case .unauthorized:
                return .failure(.unauthorized)
            case .notFound:
                return .failure(.notFound)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
    
    func createPhraseReset() async -> Result<IdentityPageLink, AgentPlatformError> {
        await withUnauthorizedRetry { [client, identityHost] in
            let response = try await client.underlying.createPhraseReset()
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                return Self.identityPageLink(body.url, returnNonce: body.returnNonce, identityHost: identityHost)
            case .unauthorized:
                return .failure(.unauthorized)
            case .notFound:
                return .failure(.notFound)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
    
    func deleteAccount() async -> Result<Void, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            switch try await client.underlying.deleteMe() {
            case .ok:
                return .success(())
            case .unauthorized:
                return .failure(.unauthorized)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .serviceUnavailable:
                return .failure(.serverError(status: 503))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
    
    func fetchAIConsent() async -> Result<AIConsent, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            switch try await client.underlying.getAiConsent() {
            case .ok(let ok):
                return try .success(Self.mapAIConsent(ok.body.json))
            case .unauthorized:
                return .failure(.unauthorized)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
    
    func setAIConsent(granted: Bool) async -> Result<AIConsent, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            switch try await client.underlying.putAiConsent(.init(body: .json(.init(granted: granted)))) {
            case .ok(let ok):
                return try .success(Self.mapAIConsent(ok.body.json))
            case .unauthorized:
                return .failure(.unauthorized)
            case .badRequest:
                return .failure(.validation(detail: "bad request"))
            case .unprocessableContent:
                return .failure(.validation(detail: "unprocessable"))
            case .unsupportedMediaType:
                return .failure(.validation(detail: "unsupported media type"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
    
    private nonisolated static func mapAIConsent(_ wire: Components.Schemas.AiConsentResponse) -> AIConsent {
        AIConsent(isGranted: wire.granted,
                  currentVersion: wire.currentVersion,
                  decidedVersion: wire.decidedVersion)
    }
    
    func fetchMyInviteJoined() async -> Result<[InviteJoinedEntry], AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.listJoined()
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                return .success(body.joined.map { InviteJoinedEntry(userID: $0.userId, joinedAt: $0.joinedAt) })
            case .unauthorized:
                return .failure(.unauthorized)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
    
    private nonisolated static func mapMyInvite(_ wire: Components.Schemas.InviteResponse) -> Result<MyInvite, AgentPlatformError> {
        guard let link = SpiralInviteLink(token: wire.token) else {
            MXLog.error("Invite token from the server does not fit the link grammar")
            return .failure(.validation(detail: "invite token"))
        }
        return .success(MyInvite(link: link,
                                 maxUses: Int(wire.maxUses),
                                 used: Int(wire.used),
                                 expiresAt: wire.expiresAt))
    }
    
    /// Map wire `UserProfileResponse` → display DTO.
    private nonisolated static func mapUserProfile(_ wire: Components.Schemas.UserProfileResponse) -> UserProfileView {
        UserProfileView(mxid: wire.mxid,
                        displayName: wire.displayName,
                        publicAgents: wire.publicAgents.map(mapPublicAgentSummary))
    }

    /// Map wire `PublicAgentSummary` → display DTO. Optional
    /// persona fields stay optional — the UI falls back to the
    /// MXID localpart when `displayName` is absent.
    private nonisolated static func mapPublicAgentSummary(_ wire: Components.Schemas.PublicAgentSummary) -> PublicAgentSummary {
        PublicAgentSummary(id: wire.id,
                           matrixUserID: wire.matrixUserId,
                           displayName: wire.displayName,
                           tone: wire.tone,
                           greeting: wire.greeting,
                           visitorGreeting: wire.visitorGreeting,
                           createdAt: wire.createdAt)
    }

    /// Map wire `AgentActivityEntry` → display DTO. Currently
    /// 1:1 — the wire shape was designed to be UI-ready
    /// (Brief 0002 § API contract / AgentActivityEntry). We
    /// still funnel through this helper so a future enrichment
    /// (e.g. local-cache room display name lookup) has a single
    /// site to land in.
    private nonisolated static func mapActivityEntry(_ wire: Components.Schemas.AgentActivityEntry) -> AgentActivityEntry {
        // The generator emits the open-content `input_redacted`
        // as `OpenAPIObjectContainer.value: [String: (any Sendable)?]`.
        // Narrow to `[String: Any]` (dropping the optional inner
        // type) for downstream UI — pretty-printing + lookups by
        // string key are the only operations we run on it.
        let inputDict: [String: Any] = wire.inputRedacted.value.compactMapValues { $0 }
        return AgentActivityEntry(id: wire.id,
                                  agentID: wire.agentId,
                                  roomID: wire.roomId,
                                  capabilityName: wire.capabilityName,
                                  inputRedacted: inputDict,
                                  reasoningSummary: wire.reasoningSummary,
                                  policyDecision: AgentActionPolicyDecision(wire: wire.policyDecision),
                                  policyReason: wire.policyReason,
                                  approvalID: wire.approvalId,
                                  longFlowID: wire.longFlowId,
                                  outcome: AgentActionOutcome(wire: wire.outcome),
                                  outcomeEventID: wire.outcomeEventId,
                                  createdAt: wire.createdAt,
                                  resolvedAt: wire.resolvedAt)
    }

    // MARK: - Mapping helpers

    /// Maps `Components.Schemas.ApprovalResponse` → `ApprovalDetail`.
    /// Returns nil if a required field is missing (shouldn't
    /// happen — the generated type enforces the required set —
    /// but defensive coding here insulates us from a future spec
    /// regression).
    private nonisolated static func mapApprovalDetail(_ body: Components.Schemas.ApprovalResponse) -> ApprovalDetail? {
        ApprovalDetail(id: body.id,
                       agentID: body.agentId,
                       ownerUserID: body.ownerUserId,
                       draftBody: body.draftBody,
                       targetRoomID: body.targetRoomId,
                       state: mapState(body.state),
                       context: mapContext(body.contextSnapshot, draftBody: body.draftBody, targetRoomID: body.targetRoomId),
                       createdAt: body.createdAt,
                       updatedAt: body.updatedAt,
                       expiresAt: body.expiresAt,
                       decidedAt: body.decidedAt,
                       decidedBy: body.decidedBy,
                       escalationReason: body.escalationReason,
                       messageDelivery: body.delivery.map(ApprovalMessageDelivery.init(wire:)))
    }

    private nonisolated static func mapState(_ state: Components.Schemas.ApprovalStateResponse) -> ApprovalState {
        switch state {
        case .pending: return .pending
        case .approved: return .approved
        case .rejected: return .rejected
        case .edited(let edited): return .edited(newBody: edited.newBody)
        case .expired: return .expired
        }
    }

    /// Tell the card types apart from the free-form
    /// `context_snapshot`. A personal agent's first contact carries
    /// no `kind`: it is the approval whose snapshot names the
    /// visitor under `visitor_mxid` (the platform's own test,
    /// `worker/reply/consent.rs`). Other cards say `kind`; an
    /// unknown one bubbles up as `.unknown(rawKind:)` so the UI
    /// falls back to the generic card instead of crashing.
    private nonisolated static func mapContext(_ snapshot: OpenAPIRuntime.OpenAPIObjectContainer,
                                               draftBody: String,
                                               targetRoomID: String) -> ApprovalContext {
        let dict = snapshot.value
        guard let kind = dict["kind"] as? String else {
            if let visitor = dict["visitor_mxid"] as? String, !visitor.isEmpty {
                return .personalAgentFirstContact(visitorMXID: visitor)
            }
            return .generic(senderMXID: nonBlank(dict["sender_mxid"]).flatMap { $0.hasPrefix("@") ? $0 : nil })
        }
        switch kind {
        case "cold_outreach":
            // The platform writes the target under `target_mxid`
            // (`domain/services/outbound_open_dm.rs`).
            let target = (dict["target_mxid"] as? String) ?? ""
            let warnings = (dict["warnings"] as? [Any])?.compactMap { $0 as? String } ?? []
            return .coldOutreach(targetMXID: target, warnings: warnings)
        case "block_sender":
            // Without the person it names, the card could not say whom it blocks.
            guard let target = nonBlank(dict["target_mxid"]), target.hasPrefix("@") else {
                return .unknown(rawKind: kind)
            }
            // `draft_body` and `target_room_id` carry the reason and the room too.
            return .blockSender(ApprovalBlockRequest(targetMXID: target,
                                                     roomID: nonBlank(dict["room_id"]) ?? targetRoomID,
                                                     isDirectMessage: dict["room_kind"] as? String == "direct_message",
                                                     reason: nonBlank(dict["reason"]) ?? draftBody,
                                                     userMessage: nonBlank(dict["user_message"])))
        default:
            return .unknown(rawKind: kind)
        }
    }

    private nonisolated static func nonBlank(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    // MARK: - Read-model mapping

    /// `GET /agents/{id}/read-model` and the `PATCH /agents/{id}` answer
    /// share one shape (Brief 0038).
    nonisolated static func mapAgentReadModel(_ body: Components.Schemas.AgentDetailResponse) -> AgentReadModel {
        AgentReadModel(agentID: body.agentId,
                       matrixUserID: body.matrixUserId,
                       displayName: body.displayName,
                       avatarMXC: body.avatarMxc,
                       kind: body.kind,
                       visibility: body.visibility,
                       lifecycleState: body.lifecycleState,
                       organizationID: body.organizationId,
                       roomCount: Int(body.roomCount),
                       activeToolCount: Int(body.activeToolCount),
                       configVersionNumber: Int(body.configVersionNumber),
                       persona: mapPersonaFromReadModel(body),
                       roleBrief: body.roleBrief,
                       // A value this build doesn't know reads as not set (decision 96).
                       voiceLanguage: body.voiceLanguage.flatMap(AgentVoiceLanguage.init(rawValue:)),
                       visitorPolicy: body.persona.flatMap { AgentVisitorPolicy(rawValue: $0.visitorPolicy) },
                       paused: body.paused,
                       ownerDMReachable: body.ownerDmReachable,
                       ownerDMRoomID: body.ownerDmRoomId)
    }

    /// `nil` when the agent kind carries no editable persona (company roles).
    private nonisolated static func mapPersonaFromReadModel(_ body: Components.Schemas.AgentDetailResponse) -> PersonaView? {
        guard let persona = body.persona else { return nil }
        return PersonaView(agentID: body.agentId,
                           ownerDisplayName: persona.ownerDisplayName,
                           tone: persona.tone,
                           greeting: persona.greeting,
                           visitorGreeting: persona.visitorGreeting,
                           toolUseEnabled: persona.toolUseEnabled,
                           model: persona.model,
                           configVersionID: body.configVersionId,
                           versionNumber: Int(body.configVersionNumber))
    }

    // MARK: - Verifications mapping

    /// Map wire `VerificationApprovalResponse` → display
    /// `VerificationSummary`. Returns nil if the row is in a
    /// terminal state that the list never renders (defensive —
    /// backend's `list_pending_for_agent` already filters to
    /// non-terminal, but a forward-compat row from a newer
    /// backend version could leak through and we'd rather skip
    /// silently than crash).
    private nonisolated static func mapVerificationSummary(_ wire: Components.Schemas.VerificationApprovalResponse) -> VerificationSummary? {
        let state = parseVerificationState(wire.state)
        switch state {
        case .confirmed, .cancelled:
            return nil
        default:
            return VerificationSummary(id: wire.id,
                                       requesterUserID: wire.requesterUserId,
                                       requesterDeviceID: wire.requesterDeviceId,
                                       state: state,
                                       createdAt: wire.createdAt,
                                       deadlineAt: wire.deadlineAt)
        }
    }

    /// Map wire `VerificationApprovalResponse` → full
    /// `VerificationDetail`. Never returns nil — even terminal
    /// states (`confirmed`, `cancelled`) are legitimate on detail
    /// open (e.g. the owner taps a row, then the remote side
    /// finalises before the GET completes).
    private nonisolated static func mapVerificationDetail(_ wire: Components.Schemas.VerificationApprovalResponse) -> VerificationDetail {
        let emojis = wire.emojis?.map { VerificationEmoji(symbol: $0.glyph, description: $0.description) }
        return VerificationDetail(id: wire.id,
                                  agentID: wire.agentId,
                                  ownerUserID: wire.ownerUserId,
                                  requesterUserID: wire.requesterUserId,
                                  requesterDeviceID: wire.requesterDeviceId,
                                  state: parseVerificationState(wire.state),
                                  emojis: emojis,
                                  cancelCode: wire.cancelCode,
                                  createdAt: wire.createdAt,
                                  deadlineAt: wire.deadlineAt,
                                  decidedAt: wire.decidedAt,
                                  decidedBy: wire.decidedBy)
    }

    /// Wire-string → typed `AgentVerificationState`. Unknown
    /// strings bubble up as `.unknown(rawValue:)` so the UI
    /// degrades to "no actions available" instead of crashing
    /// on a future backend variant.
    private nonisolated static func parseVerificationState(_ raw: String) -> AgentVerificationState {
        switch raw {
        case "pending_dh_exchange": return .pendingDhExchange
        case "pending_owner": return .pendingOwner
        case "awaiting_remote_done": return .awaitingRemoteDone
        case "confirmed": return .confirmed
        case "cancelled": return .cancelled
        default: return .unknown(rawValue: raw)
        }
    }

    /// Discriminated by `kind`: a kind the spec lacks fails the whole decide response.
    private nonisolated static func mapDelivery(_ delivery: Components.Schemas.DeliveryResponse) -> ApprovalDeliveryOutcome {
        switch delivery {
        case .notSent: return .notSent
        case .sent(let sent): return .sent(eventID: sent.eventId)
        case .sendFailed(let failed): return .sendFailed(reason: failed.reason)
        case .deferred(let deferred): return .deferred(deferredKind: deferred.deferredKind)
        case .applied: return .applied
        }
    }

    // MARK: - Unified Tool + Trigger control (Brief 0036 / ADR-0048)

    func fetchRoomTools(roomID: String) async -> Result<RoomToolsView, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.getRoomTools(.init(path: .init(roomId: roomID)))
            switch response {
            case .ok(let ok):
                // Rust reads the body (A1); the generated client only carries it.
                guard let tools = try spiralRoomToolsParse(body: Self.wireJSON(ok.body.json)) else {
                    return .failure(.validation(detail: "room tools body unreadable"))
                }
                return .success(RoomToolsView(tools))
            case .unauthorized:
                return .failure(.unauthorized)
            case .badRequest:
                return .failure(.validation(detail: "bad request"))
            case .forbidden:
                return .failure(.forbidden)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    func fetchToolsCatalog(agentID: String,
                           roomID: String) async -> Result<ToolsCatalogView, AgentPlatformError> {
        await retryingUntilTheRoomHasAKind("Tools catalog", isUnread: Self.isRoomKindUnread) {
            await fetchToolsCatalogOnce(agentID: agentID, roomID: roomID)
        }
    }

    private func fetchToolsCatalogOnce(agentID: String,
                                       roomID: String) async -> Result<ToolsCatalogView, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.getToolsCatalog(.init(path: .init(id: agentID, roomId: roomID)))
            switch response {
            case .ok(let ok):
                // Rust reads the body (A2).
                guard let catalog = try spiralToolsCatalogParse(body: Self.wireJSON(ok.body.json)) else {
                    return .failure(.validation(detail: "tools catalog body unreadable"))
                }
                return .success(ToolsCatalogView(catalog))
            case .unauthorized:
                return .failure(.unauthorized)
            case .forbidden:
                return .failure(.forbidden)
            case .badRequest:
                return .failure(.validation(detail: "bad request"))
            case .notFound:
                return .failure(.notFound)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            // The room's kind isn't known yet (the agent joins a moment after the invite): worth a retry.
            case .serviceUnavailable:
                return .failure(.serverError(status: 503))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    func armTool(agentID: String,
                 roomID: String,
                 params: ToolParams,
                 trigger: TriggerKind,
                 replacesToolID: String?) async -> Result<Void, SpiralToolWriteError> {
        // Rust writes the body (A3); the generated client sends it.
        let body = spiralToolArmBody(params: params, trigger: trigger, replacesToolId: replacesToolID)
        guard let request = try? JSONDecoder().decode(Components.Schemas.ArmToolRequest.self, from: Data(body.utf8)) else {
            MXLog.error("Tool arm: the arm body doesn't decode as the request")
            return .failure(.unknown)
        }
        let input = Operations.PostTool.Input(path: .init(id: agentID, roomId: roomID), body: .json(request))
        let answer = await retryingUntilTheRoomHasAKind("Tool arm", isUnread: Self.isRoomKindUnread) {
            await toolWriteWithUnauthorizedRetry { [client] in
                try await Self.toolWriteAnswer(client.underlying.postTool(input))
            }
        }
        return Self.toolWriteResult(answer.answer, kind: spiralToolKindFromWire(wire: params.kind))
    }

    func disableTool(agentID: String,
                     roomID: String,
                     toolID: String) async -> Result<Void, SpiralToolWriteError> {
        await Self.toolWriteResult(disableToolAnswer(agentID: agentID, roomID: roomID, toolID: toolID), kind: nil)
    }

    /// `withUnauthorizedRetry` for a tool write, whose answer Rust reads: one more send after a `401`, none after
    /// another answer. An answer the generated client couldn't read goes to Rust as it came; no answer at all is
    /// status `0`.
    private func toolWriteWithUnauthorizedRetry(_ operation: () async throws -> ToolWriteAnswer) async -> Result<ToolWriteAnswer, ToolWriteAnswer> {
        func send() async -> Result<ToolWriteAnswer, ToolWriteAnswer> {
            let answer: ToolWriteAnswer
            do {
                answer = try await operation()
            } catch {
                guard let unread = await Self.toolWriteAnswer(unreadIn: error) else {
                    MXLog.error("Tool write: no answer: \(error)")
                    return .failure(ToolWriteAnswer(status: 0, body: ""))
                }
                MXLog.warning("Tool write: HTTP \(unread.status) the client couldn't read: \(error)")
                answer = unread
            }
            return answer.isSuccess ? .success(answer) : .failure(answer)
        }

        let first = await send()
        guard case .failure(let answer) = first, answer.status == 401 else { return first }
        try? await Task.sleep(for: Self.unauthorizedRetryDelay)
        return await send()
    }

    // MARK: - Helpers

    /// Runs `operation` again, once per `roomKindRetryDelays`, while it fails with the platform's own 503
    /// (`/errors/service-unavailable`, which `isUnread` matches in the result), which changed nothing; a proxy's bare
    /// 503, any other answer, the last 503, or the 503 held when the task is cancelled is returned as it is. Each wait
    /// is the 503's `Retry-After` up to 5 s, else the delay's own: 15 s at most in all with the contract's
    /// `Retry-After: 5`, 10 s without. The one retry of that 503 for `/tools` and the session controls; `label` names
    /// the call in the log.
    nonisolated func retryingUntilTheRoomHasAKind<Value, Failure: Error>(_ label: String,
                                                                         isUnread: (Failure) -> Bool,
                                                                         _ operation: () async -> Result<Value, Failure>) async -> Result<Value, Failure> {
        let recorder = RetryAfterRecorder()
        var result = await RetryAfterRecorder.$current.withValue(recorder) { await operation() }
        for fallback in roomKindRetryDelays {
            guard case .failure(let error) = result, isUnread(error), recorder.isServiceUnavailableProblem, !Task.isCancelled else { break }
            let delay = Self.roomKindRetryDelay(retryAfterSeconds: recorder.seconds.map { Int(clamping: $0) }, fallback: fallback)
            MXLog.info("\(label): the platform can't act for the agent in the room yet, retrying in \(delay)")
            await waitForTheRoomKind(delay)
            guard !Task.isCancelled else { break }
            result = await RetryAfterRecorder.$current.withValue(recorder) { await operation() }
        }
        return result
    }

    /// 1.0.4 (dev walk 2026-12-07): with a `RoomKindWait` around the call, the screen is told the agent is joining, and
    /// the agent's join ends the wait early, after `roomKindJoinGrace` for the platform to hear of it too. Without one,
    /// `delay` as before.
    private nonisolated func waitForTheRoomKind(_ delay: Duration) async {
        guard let joinWait = RoomKindWait.current else {
            await roomKindWait(delay)
            return
        }
        await joinWait.startWaiting()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [roomKindWait] in await roomKindWait(delay) }
            group.addTask { [roomKindWait] in
                await joinWait.untilTheAgentJoins()
                guard !Task.isCancelled else { return }
                await roomKindWait(min(delay, Self.roomKindJoinGrace))
            }
            await group.next()
            group.cancelAll()
        }
    }
    
    /// How long after the agent's join a retry goes: the platform hears of it from the homeserver as the app does.
    nonisolated static let roomKindJoinGrace: Duration = .milliseconds(500)
    
    /// The 503's `Retry-After`, up to `maximumRoomKindRetryAfter`; `fallback` when it sent none, or `0`, which would
    /// spend a retry at once.
    nonisolated static func roomKindRetryDelay(retryAfterSeconds: Int?, fallback: Duration) -> Duration {
        guard let retryAfterSeconds, retryAfterSeconds > 0 else { return fallback }
        return min(.seconds(retryAfterSeconds), maximumRoomKindRetryAfter)
    }

    /// `/tools`' 503: the room has no kind for the agent yet, and nothing changed.
    nonisolated static func isRoomKindUnread(_ error: AgentPlatformError) -> Bool {
        if case .serverError(status: 503) = error { true } else { false }
    }

    private nonisolated static func isRoomKindUnread(_ answer: ToolWriteAnswer) -> Bool {
        answer.status == 503
    }

    /// Runs `operation` once; if it yields `.unauthorized`, waits
    /// `unauthorizedRetryDelay` (giving matrix-rust-sdk's refresh
    /// loop time to land a fresh access token in the keychain)
    /// and replays it. Transport errors during the first attempt
    /// short-circuit immediately — only `unauthorized` is treated
    /// as retriable.
    ///
    /// The operation closure runs on the caller's (main) actor — it lost
    /// its `@Sendable` in the Swift 6.2 migration because the annotation
    /// forced call-site closures onto `@concurrent`, demanding Sendable
    /// DTOs for no benefit: both invocations happen sequentially in this
    /// method and share the same `AgentPlatformClient`.
    func withUnauthorizedRetry<Value>(_ operation: () async throws -> Result<Value, AgentPlatformError>) async -> Result<Value, AgentPlatformError> {
        do {
            let first = try await operation()
            if case .failure(.unauthorized) = first {
                try? await Task.sleep(for: Self.unauthorizedRetryDelay)
                do {
                    return try await operation()
                } catch {
                    return .failure(.transport(underlying: error))
                }
            }
            return first
        } catch {
            return .failure(.transport(underlying: error))
        }
    }

    /// Two 404s on an approval, told apart by `type`: the approval is gone, or
    /// the platform does not serve the route (`/errors/not-found`), which says
    /// nothing about the approval.
    nonisolated static func mapApprovalNotFound(type: String?) -> AgentPlatformError {
        type == AgentPlatformError.approvalNotFoundTypeURI ? .approvalNotFound : .notFound
    }

    nonisolated static func mapUndocumented(_ status: Int) -> AgentPlatformError {
        switch status {
        case 401: return .unauthorized
        case 403: return .forbidden
        case 404: return .notFound
        case 409: return .conflict(detail: "HTTP 409")
        case 500...: return .serverError(status: status)
        default: return .serverError(status: status)
        }
    }
}

// MARK: - The tools' wire (out of the class body, which is at its length limit)

/// A tool write's answer as it came: the HTTP status (`0` when none came) and the body Rust reads.
nonisolated struct ToolWriteAnswer: Error {
    let status: UInt16
    let body: String

    var isSuccess: Bool {
        status == 200 || status == 202
    }
}

extension Result where Success == ToolWriteAnswer, Failure == ToolWriteAnswer {
    /// The answer as it came, whether the write went through or not.
    nonisolated var answer: ToolWriteAnswer {
        switch self {
        case .success(let answer), .failure(let answer): answer
        }
    }
}

extension AgentPlatformService {
    /// A generated body back in its wire JSON, for Rust to read.
    nonisolated static func wireJSON(_ value: some Encodable) throws -> String {
        try String(bytes: JSONEncoder().encode(value), encoding: .utf8) ?? ""
    }

    func disableToolAnswer(agentID: String, roomID: String, toolID: String) async -> ToolWriteAnswer {
        await toolWriteWithUnauthorizedRetry { [client] in
            try await Self.toolWriteAnswer(client.underlying.deleteTool(.init(path: .init(id: agentID, roomId: roomID, toolId: toolID))))
        }.answer
    }

    /// What Rust reads of an answer, after the app's retries (A3, A4).
    nonisolated static func toolWriteResult(_ answer: ToolWriteAnswer, kind: SpiralToolKind?) -> Result<Void, SpiralToolWriteError> {
        switch spiralToolWriteResult(status: answer.status, body: answer.body, kind: kind) {
        // A 202 awaiting the owner's consent is a success here: the owner's approval card settles it, and the list's
        // re-read shows the real state.
        case .applied, .awaitingConsent, .other:
            return .success(())
        case .failed(let error):
            MXLog.info("Tool write refused: \(error) (HTTP \(answer.status))")
            return .failure(error)
        }
    }

    /// The arm's answer. Only a success's body and a refusal's problem are read by Rust; the other answers are their
    /// status.
    nonisolated static func toolWriteAnswer(_ output: Operations.PostTool.Output) throws -> ToolWriteAnswer {
        switch output {
        case .ok(let ok): try ToolWriteAnswer(status: 200, body: wireJSON(ok.body.json))
        case .accepted(let accepted): try ToolWriteAnswer(status: 202, body: wireJSON(accepted.body.json))
        case .conflict(let conflict): ToolWriteAnswer(status: 409, body: (try? wireJSON(conflict.body.applicationProblemJson)) ?? "")
        case .unprocessableContent(let rejection): ToolWriteAnswer(status: 422, body: (try? wireJSON(rejection.body.applicationProblemJson)) ?? "")
        case .badRequest: ToolWriteAnswer(status: 400, body: "")
        case .unauthorized: ToolWriteAnswer(status: 401, body: "")
        case .forbidden: ToolWriteAnswer(status: 403, body: "")
        case .notFound: ToolWriteAnswer(status: 404, body: "")
        case .unsupportedMediaType: ToolWriteAnswer(status: 415, body: "")
        case .internalServerError: ToolWriteAnswer(status: 500, body: "")
        // The room's kind isn't known yet (the agent joins a moment after the invite): nothing armed, worth a retry.
        case .serviceUnavailable: ToolWriteAnswer(status: 503, body: "")
        case .undocumented(let status, _): ToolWriteAnswer(status: UInt16(clamping: status), body: "")
        }
    }

    /// A body as it came, at most 64 KiB; empty when none came or it can't be read.
    nonisolated static func text(of body: HTTPBody?) async -> String {
        guard let body else { return "" }
        return await (try? String(collecting: body, upTo: 64 * 1024)) ?? ""
    }

    /// The HTTP answer the generated client failed to read, such as a `200` whose body isn't the backend's: status and
    /// body as they came (`RereadableBodyMiddleware` keeps the body readable after the decoder). Nil when no answer
    /// came.
    nonisolated static func toolWriteAnswer(unreadIn error: any Error) async -> ToolWriteAnswer? {
        guard let error = error as? OpenAPIRuntime.ClientError, let response = error.response else { return nil }
        return await ToolWriteAnswer(status: UInt16(clamping: response.status.code), body: text(of: error.responseBody))
    }

    /// The turn-off's answer. One the contract doesn't name (a proxy's 502) keeps its body.
    nonisolated static func toolWriteAnswer(_ output: Operations.DeleteTool.Output) async throws -> ToolWriteAnswer {
        switch output {
        case .ok(let ok): try ToolWriteAnswer(status: 200, body: wireJSON(ok.body.json))
        case .badRequest: ToolWriteAnswer(status: 400, body: "")
        case .unauthorized: ToolWriteAnswer(status: 401, body: "")
        case .forbidden: ToolWriteAnswer(status: 403, body: "")
        case .notFound: ToolWriteAnswer(status: 404, body: "")
        case .unprocessableContent: ToolWriteAnswer(status: 422, body: "")
        case .internalServerError: ToolWriteAnswer(status: 500, body: "")
        case .undocumented(let status, let payload):
            await ToolWriteAnswer(status: UInt16(clamping: status), body: text(of: payload.body))
        }
    }
}

// MARK: - 1.0.3: the invite welcome (out of the class body, which is at its length limit)

extension AgentPlatformService {
    func fetchInvitedBy() async -> Result<InvitedBy?, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.getInvitedBy()
            switch response {
            case .ok(let ok):
                let body = try ok.body.json
                return .success(body.inviterUserId.map { InvitedBy(inviterUserID: $0, isWelcomeOwed: body.welcomeOwed) })
            case .unauthorized:
                return .failure(.unauthorized)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
    
    func markInviteWelcomed() async -> Result<Void, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.markInviteWelcomed()
            switch response {
            case .noContent:
                return .success(())
            case .unauthorized:
                return .failure(.unauthorized)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
}

// MARK: - Spiral push registry

// AGENT-PLATFORM (1.0.4): out of the class body, which SwiftLint caps at 1000 lines.
extension AgentPlatformService {
    func registerPushDevice(pushkey: String, appID: String, clientSecret: String, takerClientSecret: String?) async -> Result<Void, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            // An append always carries the taker's secret: the one can't be sent without the other.
            let response = try await client.underlying.registerPushDevice(.init(body: .json(.init(appId: appID,
                                                                                                  append: takerClientSecret != nil,
                                                                                                  clientSecret: clientSecret,
                                                                                                  pushkey: pushkey,
                                                                                                  takerClientSecret: takerClientSecret))))
            switch response {
            case .noContent:
                return .success(())
            case .badRequest(let bad):
                let detail = (try? bad.body.applicationProblemJson.detail) ?? "bad request"
                return .failure(.validation(detail: detail))
            case .unauthorized:
                return .failure(.unauthorized)
            // AGENT-PLATFORM (1.0.4): an `append` refused, nothing changed; every 409 is answered by a new round.
            case .conflict(let conflict):
                let problem = try? conflict.body.applicationProblemJson
                return .failure(.pushKeyConflict(type: problem?._type ?? "HTTP 409"))
            case .unprocessableContent:
                return .failure(.validation(detail: "unprocessable"))
            case .unsupportedMediaType:
                return .failure(.validation(detail: "unsupported media type"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }

    func removePushDevice(pushkey: String) async -> Result<Void, AgentPlatformError> {
        await withUnauthorizedRetry { [client] in
            let response = try await client.underlying.removePushDevice(.init(body: .json(.init(pushkey: pushkey))))
            switch response {
            case .noContent:
                return .success(())
            case .badRequest(let bad):
                let detail = (try? bad.body.applicationProblemJson.detail) ?? "bad request"
                return .failure(.validation(detail: detail))
            case .unauthorized:
                return .failure(.unauthorized)
            case .unprocessableContent:
                return .failure(.validation(detail: "unprocessable"))
            case .unsupportedMediaType:
                return .failure(.validation(detail: "unsupported media type"))
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
}

/// AGENT-PLATFORM (1.0.4, dev walk 2026-12-07): a read that waits for an agent to join the room. Bound around the read
/// (`$current`), it tells the screen the agent is joining when the platform answers so, and the agent's join, which the
/// room sees, ends the wait instead of the 503's `Retry-After` alone.
@MainActor
final class RoomKindWait {
    @TaskLocal nonisolated static var current: RoomKindWait?
    
    private let onWaiting: @MainActor () -> Void
    private let isAgentJoined: @MainActor () -> Bool
    /// A join came since the last wait began: the next wait ends at once.
    private var hasJoinedSinceLastWait = false
    /// A join ends one wait of a read. The waits after it are the server's own: the platform heard of a join the room saw
    /// and still says no, and quick rounds would only spend the retries before it catches up.
    private var hasEndedAWait = false
    private var sleepers: [UUID: CheckedContinuation<Void, Never>] = [:]
    
    /// - Parameters:
    ///   - onWaiting: called each time the read waits for the agent's join.
    ///   - isAgentJoined: whether the room already has the agent joined, asked when a wait begins: a join the room
    ///     saw before the read began ends the wait too, not only one that comes during it.
    init(onWaiting: @escaping @MainActor () -> Void, isAgentJoined: @escaping @MainActor () -> Bool = { false }) {
        self.onWaiting = onWaiting
        self.isAgentJoined = isAgentJoined
    }
    
    /// The agent joined the room: a wait on its way ends, or else the next one.
    func agentJoined() {
        guard !hasEndedAWait else { return }
        guard sleepers.isEmpty else {
            hasEndedAWait = true
            let waiting = sleepers.values
            sleepers = [:]
            waiting.forEach { $0.resume() }
            return
        }
        hasJoinedSinceLastWait = true
    }
    
    /// Tells the screen the agent is joining, unless the room already shows it joined: then the 503 is the platform
    /// catching up, or the room's kind it couldn't read, and «joining» would be untrue for an agent there for weeks.
    func startWaiting() {
        guard !isAgentJoined() else {
            if !hasEndedAWait {
                hasJoinedSinceLastWait = true
            }
            return
        }
        onWaiting()
    }
    
    /// Returns when the agent joins, at once when it joined since the last wait, or when the task is cancelled.
    func untilTheAgentJoins() async {
        if hasJoinedSinceLastWait {
            hasJoinedSinceLastWait = false
            hasEndedAWait = true
            return
        }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    sleepers[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in self.sleepers.removeValue(forKey: id)?.resume() }
        }
    }
}
