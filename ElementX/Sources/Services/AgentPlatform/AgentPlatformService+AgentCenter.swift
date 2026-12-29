//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, R8, SDK spiral.10): the call's session controls over the wire, as Rust's Agent Center asks for
// them. Rust writes the bodies and reads the answers (`SpiralAgentCenter`); here a request gets its path, its token and
// its retries, and its answer goes back as it came. The voice-translation catalog is read here too.
//

import AgentPlatformClient
import Foundation
import MatrixRustSDK

nonisolated extension AgentPlatformService {
    /// The answer to one of the Agent Center's requests: the status, `0` when none came, the body and the `Retry-After`.
    ///
    /// A control's write waits out the platform's own 503, which wrote nothing, as `/tools`' do
    /// (`retryingUntilTheRoomHasAKind`); the reads' and the attach's 503 are Rust's to wait for.
    func agentCenterAnswer(to request: SpiralAgentCenterRequest, roomID: String) async -> PlatformAnswer {
        guard let call = Self.agentCenterCall(request, roomID: roomID) else { return PlatformAnswer(status: 0, body: "") }
        func send() async -> Result<PlatformAnswer, PlatformAnswer> {
            await answerWithUnauthorizedRetry("Agent Center") { [client] in
                try await PlatformAnswer(client.answer(to: call.method, at: call.path, json: call.json))
            }
        }
        guard case .putControl = request else { return await send().answer }
        return await retryingUntilTheRoomHasAKind("Agent Center: a control's write", isUnread: { $0.status == 503 }, send).answer
    }

    /// Nil for what isn't one HTTP request (`listOwnAgents`, `readCatalog`, `resume`): the controller answers those.
    private static func agentCenterCall(_ request: SpiralAgentCenterRequest, roomID: String) -> (method: String, path: String, json: String?)? {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func escaped(_ id: String) -> String {
            // Everything but the unreserved characters, so an ID can end neither its path segment nor its query item.
            id.addingPercentEncoding(withAllowedCharacters: unreserved) ?? id
        }
        return switch request {
        case .listSessions: ("GET", "/api/v1/voice-sessions?limit=50", nil)
        case .readControls(let sessionID): ("GET", "/api/v1/voice-sessions/\(escaped(sessionID))/controls", nil)
        case .putControl(let sessionID, let control, let body): ("PUT", "/api/v1/voice-sessions/\(escaped(sessionID))/controls/\(escaped(control))", body)
        case .readProgress(let sessionID): ("GET", "/api/v1/voice-sessions/\(escaped(sessionID))", nil)
        case .joinCheck(let agentID): ("GET", "/api/v1/agents/\(escaped(agentID))/voice-sessions/join-check?room_id=\(escaped(roomID))", nil)
        case .attach(let agentID, let body): ("POST", "/api/v1/agents/\(escaped(agentID))/voice-sessions", body)
        case .end(let sessionID): ("DELETE", "/api/v1/voice-sessions/\(escaped(sessionID))", nil)
        case .readUsage(let agentID): ("GET", "/api/v1/agents/\(escaped(agentID))/usage", nil)
        case .listOwnAgents, .readCatalog, .resume: nil
        }
    }

    /// ADR-0094 A.8: the voice-translation catalog for any signed-in user, independent of any agent; Rust reads it.
    func voiceLanguages() async -> Result<[SpiralCatalogLanguage], AgentPlatformError> {
        let answer = await answerWithUnauthorizedRetry("Voice languages") { [client] in
            try await PlatformAnswer(client.answer(to: "GET", at: "/api/v1/voice/languages"))
        }.answer
        guard answer.status == 200 else { return .failure(Self.mapUndocumented(Int(answer.status))) }
        guard let languages = spiralVoiceLanguagesParse(body: answer.body) else {
            return .failure(.transport(underlying: URLError(.cannotParseResponse)))
        }
        return .success(languages)
    }
}

private nonisolated extension PlatformAnswer {
    init(_ answer: AgentPlatformClient.RawAnswer) {
        self.init(status: UInt16(clamping: answer.status),
                  body: String(decoding: answer.body, as: UTF8.self),
                  retryAfterSeconds: answer.retryAfterSeconds.map { UInt32(clamping: $0) })
    }
}
