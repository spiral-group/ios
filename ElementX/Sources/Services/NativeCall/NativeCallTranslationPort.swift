//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0085, question 403): call translation for everyone. Each person picks the language they hear
// the call in; a (speaker × input × language) lane is produced by at most one assistant and anyone may listen to it for
// free. The lanes, their producers and owners, and why a lane stopped come from the agents' state documents (ADR-0094
// A.6), which every device has. The rest comes from the sources this port names, and the call lab answers them in
// memory: the voice catalog (A.8), the participants' languages on their call memberships (A.1), and the chat's
// personal tool (A.5) with the device's listen preference (Appendix C row 14).

import Foundation
import MatrixRustSDK

/// The personal per-chat tool "Перевод звонков" (ADR-0094 D9, A.5; Appendix C row 14): in calls here I listen in
/// `language`; if nobody translates, my assistant does. The language is concrete — resolved from my language when it
/// is saved and shown as it is — so there is no follow-my-language mode the server can't see.
nonisolated struct NativeCallTranslationTool: Equatable {
    /// "In calls here I listen in `language`".
    var isEnabled = false
    /// A catalog code.
    var language: String
    /// "If nobody translates, my assistant does": the personal `live_translate` Tool is armed. Off, only the device
    /// keeps the listen preference.
    var translatesIfNobodyDoes = false
    /// The armed Tool and its agent, for an edit (`replaces_tool_id`) and its removal.
    var toolID: String?
    var agentID: String?
    /// Whether the screen may change the armed tool (Rust's): not one set for some speakers only. One that isn't is
    /// shown on, and only turning it off is offered.
    var isEditable = true
    /// The name of `agentID` in the room's read, so a screen names the agent whose tool it shows and stores.
    var agentDisplayName: String?
}

nonisolated extension NativeCallTranslationTool {
    init(_ rust: SpiralCallTranslationTool) {
        self.init(isEnabled: rust.isEnabled,
                  language: rust.language,
                  translatesIfNobodyDoes: rust.translatesIfNobodyDoes,
                  toolID: rust.toolId,
                  agentID: rust.agentId,
                  isEditable: rust.isEditable)
    }

    var rustValue: SpiralCallTranslationTool {
        SpiralCallTranslationTool(isEnabled: isEnabled,
                                  language: language,
                                  translatesIfNobodyDoes: translatesIfNobodyDoes,
                                  toolId: toolID,
                                  agentId: agentID,
                                  isEditable: isEditable)
    }
}

/// What the call learns about its translation beyond the agents' documents.
nonisolated struct NativeCallTranslationFacts: Equatable {
    /// Each participant's published "my language" (A.1), by MXID, as catalog codes.
    var languages: [String: String] = [:]
    /// This chat's tool, nil when not set up.
    var tool: NativeCallTranslationTool?
}

nonisolated enum NativeCallTranslationPortError: Error {
    case unavailable
}

/// How a write of the chat's tool ended.
nonisolated enum NativeCallTranslationToolWrite: Equatable {
    case stored
    /// The tool needs AI and the person answered «Not now» (operator, 2026-12-03): nothing was stored.
    case aiNotAllowed
    case failed
}

/// The seam the backend contract (ADR-0094) is read and written through, beside the documents. Every method answers
/// on the main actor.
protocol NativeCallTranslationPortProtocol: AnyObject {
    /// The voice catalog (A.8), kept for a day. Nil when it was never read.
    func languages() async -> [VoiceControlsCatalogLanguage]?
    /// The participants' languages from their memberships (A.1). Nil when they couldn't be read: the last stay.
    func participantLanguages(roomID: String) async -> [String: String]?
    /// Publishes "my language" with this person's call membership, so no assistant translates them into their own
    /// language (ADR-0031 LT6). False when it didn't reach the call.
    func publishMyLanguage(_ language: String, roomID: String) async -> Bool
    /// This chat's tool; `.success(nil)` when it isn't set up.
    func tool(roomID: String) async -> Result<NativeCallTranslationTool?, NativeCallTranslationPortError>
    /// Stores this chat's tool. False when it wasn't stored.
    func setTool(_ tool: NativeCallTranslationTool, roomID: String) async -> Bool
}

/// Production: the platform for the catalog and the tool, the call's memberships for the languages.
final class NativeCallTranslationPort: NativeCallTranslationPortProtocol {
    private let service: AgentPlatformServiceProtocol
    private let memberships: NativeCallMembershipLanguagesProtocol
    private let catalog: NativeCallLanguageCatalogCache
    private let myLanguageStore: NativeCallMyLanguageStore

    init(service: AgentPlatformServiceProtocol,
         memberships: NativeCallMembershipLanguagesProtocol,
         catalog: NativeCallLanguageCatalogCache = .standard,
         myLanguageStore: NativeCallMyLanguageStore = .standard) {
        self.service = service
        self.memberships = memberships
        self.catalog = catalog
        self.myLanguageStore = myLanguageStore
    }

    func languages() async -> [VoiceControlsCatalogLanguage]? {
        await catalog.load { await service.voiceLanguages() }
    }

    func participantLanguages(roomID: String) async -> [String: String]? {
        await memberships.languages()
    }

    func publishMyLanguage(_ language: String, roomID: String) async -> Bool {
        await memberships.publish(language)
    }

    func tool(roomID: String) async -> Result<NativeCallTranslationTool?, NativeCallTranslationPortError> {
        await NativeCallTranslationToolStore(service: service, myLanguageStore: myLanguageStore)
            .read(roomID: roomID, agentID: myLanguageStore.assistant(roomID: roomID))
    }

    func setTool(_ tool: NativeCallTranslationTool, roomID: String) async -> Bool {
        // A tool shown off names no agent: the write is for the chat's pick, which Rust reads as the read does (a pick
        // not among the room's own agents, or none, is the first own agent in the room).
        var tool = tool
        if tool.agentID == nil {
            tool.agentID = myLanguageStore.assistant(roomID: roomID)
        }
        return await NativeCallTranslationToolStore(service: service, myLanguageStore: myLanguageStore).write(tool, roomID: roomID) == .stored
    }
}

/// The chat's tool on the wire and on the device (A.5, row 14), shared by the call and the chat's Tools. What it is and
/// how a store goes are Rust's (A13: `spiralCallTranslationRead`, `SpiralCallTranslationWrite`); the store performs the
/// steps.
struct NativeCallTranslationToolStore {
    let service: RoomToolsServiceProtocol
    let myLanguageStore: NativeCallMyLanguageStore

    /// The chat's tool as Rust reads the room for the pick `agentID` and the device's listen preference; nil when
    /// Rust reads it off. A failed room read is no answer: it isn't "no tool".
    func read(roomID: String, agentID: String?) async -> Result<NativeCallTranslationTool?, NativeCallTranslationPortError> {
        switch await service.fetchRoomTools(roomID: roomID) {
        case .success(let room):
            let read = spiralCallTranslationRead(roomTools: room.rustValue,
                                                 agentId: agentID,
                                                 listenLanguage: myLanguageStore.listenLanguage(roomID: roomID))
            guard read.isEnabled else { return .success(nil) }
            var tool = NativeCallTranslationTool(read)
            tool.agentDisplayName = room.agents.first { $0.agentID == read.agentId }?.displayName
            return .success(tool)
        case .failure(let error):
            MXLog.warning("Call translation tool: the room's tools couldn't be read: \(error)")
            return .failure(.unavailable)
        }
    }

    /// Arms, edits or removes the Tool so it says what `tool` says, then keeps the listen preference on the device, one
    /// step at a time as Rust's store says. With `consent`, an arm that needs AI asks for it first, once per store
    /// (operator, 2026-12-03); without, its refusal is a failure.
    func write(_ tool: NativeCallTranslationTool, roomID: String, consent: ToolArmingConsent? = nil) async -> NativeCallTranslationToolWrite {
        let write = SpiralCallTranslationWrite(wanted: tool.rustValue)
        var step = write.start()
        while true {
            switch step {
            case .readRoom:
                var room: SpiralRoomTools?
                switch await service.fetchRoomTools(roomID: roomID) {
                case .success(let read): room = read.rustValue
                case .failure(let error): MXLog.warning("Call translation tool: the room's tools couldn't be read: \(error)")
                }
                step = write.roomRead(roomTools: room, listenLanguage: myLanguageStore.listenLanguage(roomID: roomID))
            case .arm(let agentID, let language, let replacesToolID):
                step = await write.armed(arm: arm(language: language, agentID: agentID, roomID: roomID, replacing: replacesToolID, consent: consent))
            case .disable(let agentID, let toolID):
                // Rust reads the answer as it came: which answers mean off is its to say.
                let answer = await service.disableToolAnswer(agentID: agentID, roomID: roomID, toolID: toolID)
                MXLog.info("Call translation tool: turning \(toolID) off answered HTTP \(answer.status)")
                step = write.disabled(status: answer.status, body: answer.body)
            case .store(let listenLanguage):
                myLanguageStore.setListenLanguage(listenLanguage, roomID: roomID)
                return .stored
            case .aiNotAllowed:
                MXLog.info("Call translation tool: left off, AI not allowed")
                return .aiNotAllowed
            case .failed:
                return .failed
            }
        }
    }

    /// One arm of the store. The person is asked about AI at most once per store: `consent` asks once.
    private func arm(language: String, agentID: String, roomID: String, replacing toolID: String?,
                     consent: ToolArmingConsent?) async -> SpiralCallTranslationArm {
        var form = spiralToolFormNew(kind: .liveTranslate)
        form.language = language
        let params = spiralToolFormParams(form: form)
        let trigger = spiralToolFormTrigger(form: form)
        let result: Result<Void, RoomToolArmError> = if let consent {
            await consent.arm(service: service, agentID: agentID, roomID: roomID, params: params, trigger: trigger,
                              replacesToolID: toolID, toolName: UntranslatedL10n.screenNativeCallTranslationToolTitle)
        } else {
            await service.armTool(agentID: agentID, roomID: roomID, params: params, trigger: trigger, replacesToolID: toolID)
                .mapError(RoomToolArmError.write)
        }
        switch result {
        case .success:
            return .armed
        case .failure(.aiConsentNotGiven):
            return .aiNotAllowed
        case .failure(.write(let error)):
            MXLog.error("Call translation tool: arming it failed: \(error)")
            return .failed(error: error)
        }
    }
}
