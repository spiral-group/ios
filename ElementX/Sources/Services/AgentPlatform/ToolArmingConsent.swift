//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (operator, 2026-12-03: «Питати перед увімкненням»): a room tool is armed only once its owner has
// allowed third-party AI. The backend refuses such an arm with `409 /errors/ai-consent-required` (backend 3c195159);
// the app asks first, with the AI consent sheet, and the 409 asks too when the app's own idea of the consent was stale.

import Foundation

/// What came of asking somebody to allow AI for a tool.
nonisolated enum ToolAIConsentAnswer {
    /// The grant is recorded on the server.
    case allowed
    /// «Not now». Nothing is recorded.
    case notNow
    /// The question couldn't be put, or was taken down before an answer.
    case notAsked
}

/// Asks the person to allow third-party AI for one tool.
@MainActor
protocol ToolAIConsentAsking: AnyObject {
    /// Shows the consent sheet naming `toolName`.
    func askToAllowAI(toolName: String) async -> ToolAIConsentAnswer
}

/// The path every arm or edit through the room tools form takes, from a chat's Tools and from the assistant's page. It asks
/// at most once. Call translation has rules of its own, Rust's (`NativeCallTranslationToolStore`).
@MainActor
final class ToolArmingConsent {
    /// The person's AI consent as last read or written, and the tools catalog the form read.
    private let store: AgentsStore
    private let asker: any ToolAIConsentAsking

    init(store: AgentsStore, asker: any ToolAIConsentAsking) {
        self.store = store
        self.asker = asker
    }

    /// Arms `params` (an edit with `replacesToolID`). Asks before the request when the kind needs AI consent and the
    /// person's consent is known to be off; asks after a `409 /errors/ai-consent-required` otherwise, then arms once
    /// more. Never asks twice: a refusal after the person allowed AI is returned as it is. «Not now» is
    /// `.aiConsentNotGiven`, with nothing armed.
    func arm(service: any RoomToolsServiceProtocol,
             agentID: String,
             roomID: String,
             params: ToolParams,
             trigger: TriggerKind,
             replacesToolID: String?,
             toolName: String) async -> Result<Void, RoomToolArmError> {
        func send() async -> Result<Void, RoomToolArmError> {
            await service.armTool(agentID: agentID, roomID: roomID, params: params, trigger: trigger, replacesToolID: replacesToolID)
                .mapError(RoomToolArmError.write)
        }

        if await asksFirst(kind: params.kind, agentID: agentID, roomID: roomID) {
            MXLog.info("Tool arm: AI consent is off, asking before arming \(params.kind)")
            guard await asker.askToAllowAI(toolName: toolName) == .allowed else { return .failure(.aiConsentNotGiven) }
            return await send()
        }

        let result = await send()
        guard case .failure(.write(.aiConsentRequired)) = result else { return result }
        MXLog.info("Tool arm: \(params.kind) needs AI consent, asking")
        guard await asker.askToAllowAI(toolName: toolName) == .allowed else { return .failure(.aiConsentNotGiven) }
        return await send()
    }

    /// The consent is known to be off and the catalog for this agent and room says the kind needs it. The catalog is
    /// read when the form's own read of it failed; the consent is read again before asking, since a grant made
    /// elsewhere (in a call, on another device) doesn't reach what is held. A read that fails keeps what is held, and
    /// either answer unknown sends the arm, whose 409 asks.
    private func asksFirst(kind: String, agentID: String, roomID: String) async -> Bool {
        guard isConsentKnownOff else { return false }
        let catalogResource = AgentsResource.toolsCatalog(agentID: agentID, roomID: roomID)
        if store.value(catalogResource)?.toolsCatalog == nil {
            await store.reread(catalogResource)
        }
        guard store.value(catalogResource)?.toolsCatalog?.aiConsentKinds.contains(kind) == true else { return false }
        await store.reread(.aiConsent)
        return isConsentKnownOff
    }

    private var isConsentKnownOff: Bool {
        store.aiConsent.map { !$0.isGranted } ?? false
    }
}
