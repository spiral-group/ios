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
    /// Why no assistant of the person's translates here, as far as a read of the room says: only that they have none in
    /// the chat. The other reasons come with a store (`NativeCallTranslationToolWrite`).
    var blocked: SpiralCallTranslationBlock?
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
                  isEditable: rust.isEditable,
                  blocked: rust.blocked)
    }

    var rustValue: SpiralCallTranslationTool {
        SpiralCallTranslationTool(isEnabled: isEnabled,
                                  language: language,
                                  translatesIfNobodyDoes: translatesIfNobodyDoes,
                                  toolId: toolID,
                                  agentId: agentID,
                                  isEditable: isEditable,
                                  blocked: blocked) // Rust ignores it in what is wanted.
    }

    /// A chat that has none.
    static var off: NativeCallTranslationTool {
        NativeCallTranslationTool(language: "")
    }
}

/// What the call learns about its translation beyond its roster.
nonisolated struct NativeCallTranslationFacts: Equatable {
    /// This chat's tool, nil when not set up.
    var tool: NativeCallTranslationTool?
}

nonisolated enum NativeCallTranslationPortError: Error {
    case unavailable
}

/// What the person changed about the chat's tool, which is all Rust asks of the app: whether the assistant is armed for it
/// and who is asked about AI is Rust's. Of several that one store is for, the first in this order.
nonisolated enum NativeCallTranslationToolChange: Int {
    /// The call translation itself, on or off.
    case main
    /// «If nobody translates, my assistant does», on or off.
    case assistantRow
    /// Another language, and nothing else.
    case language

    static func first(_ change: Self, _ other: Self?) -> Self {
        guard let other, other.rawValue < change.rawValue else { return change }
        return other
    }

    /// The same for Rust, on the chat's own page. `neverAnswered`: the person hasn't said yes or no to AI.
    func gesture(neverAnswered: Bool) -> SpiralCallTranslationGesture {
        switch self {
        case .main: .turnedOn(neverAnswered: neverAnswered)
        case .assistantRow: .assistantRow
        case .language: .language(neverAnswered: neverAnswered)
        }
    }
}

/// How a write of the chat's tool ended.
nonisolated enum NativeCallTranslationToolWrite: Equatable {
    /// With `blocked` the person only listens, and that is why their assistant doesn't translate.
    case stored(blocked: SpiralCallTranslationBlock?)
    /// The change of the tool was refused: it runs as it did, and nothing was stored.
    case refused(SpiralCallTranslationBlock)
    case failed

    /// The step it ended with, for `spiralCallTranslationReason`.
    var rustValue: SpiralCallTranslationStep {
        switch self {
        case .stored(let blocked): .store(listenLanguage: nil, blocked: blocked, remembersNotNow: false)
        case .refused(let block): .refused(block: block, remembersNotNow: false)
        case .failed: .failed(remembersNotNow: false)
        }
    }
}

/// The seam the backend contract (ADR-0094) is read and written through, beside the documents. Every method answers
/// on the main actor.
protocol NativeCallTranslationPortProtocol: AnyObject {
    /// The voice catalog (A.8), kept for a day. Nil when it was never read.
    func languages() async -> [SpiralCatalogLanguage]?
    /// Publishes "my language" with this person's call membership, so no assistant translates them into their own
    /// language (ADR-0031 LT6). False when it didn't reach the call.
    func publishMyLanguage(_ language: String, roomID: String) async -> Bool
    /// This chat's tool; `.success(nil)` when it isn't set up.
    func tool(roomID: String) async -> Result<NativeCallTranslationTool?, NativeCallTranslationPortError>
    /// Stores this chat's tool from the call, where nobody is asked about AI. `isLanguage`: only the language was changed.
    func setTool(_ tool: NativeCallTranslationTool, isLanguage: Bool, roomID: String) async -> NativeCallTranslationToolWrite
}

/// Production: the platform for the catalog and the tool, the call's own membership for "my language".
final class NativeCallTranslationPort: NativeCallTranslationPortProtocol {
    private let service: AgentPlatformServiceProtocol
    private let memberships: NativeCallMembershipLanguagesProtocol
    private let catalog: NativeCallLanguageCatalogCache
    private let myLanguageStore: NativeCallMyLanguageStore

    init(service: AgentPlatformServiceProtocol,
         memberships: NativeCallMembershipLanguagesProtocol,
         catalog: NativeCallLanguageCatalogCache = .standard,
         myLanguageStore: NativeCallMyLanguageStore) {
        self.service = service
        self.memberships = memberships
        self.catalog = catalog
        self.myLanguageStore = myLanguageStore
    }

    func languages() async -> [SpiralCatalogLanguage]? {
        await catalog.load { await service.voiceLanguages() }
    }

    func publishMyLanguage(_ language: String, roomID: String) async -> Bool {
        await memberships.publish(language)
    }

    func tool(roomID: String) async -> Result<NativeCallTranslationTool?, NativeCallTranslationPortError> {
        await NativeCallTranslationToolStore(service: service, myLanguageStore: myLanguageStore)
            .read(roomID: roomID, agentID: myLanguageStore.assistant(roomID: roomID))
    }

    func setTool(_ tool: NativeCallTranslationTool, isLanguage: Bool, roomID: String) async -> NativeCallTranslationToolWrite {
        // A tool shown off names no agent: the write is for the chat's pick, which Rust reads as the read does (a pick
        // not among the room's own agents, or none, is the first own agent in the room).
        var tool = tool
        if tool.agentID == nil {
            tool.agentID = myLanguageStore.assistant(roomID: roomID)
        }
        return await NativeCallTranslationToolStore(service: service, myLanguageStore: myLanguageStore)
            .write(tool, gesture: .inCall(isLanguage: isLanguage), roomID: roomID)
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
    /// step at a time as Rust's store says. `gesture`: what the person did, by which alone Rust arms the assistant and says
    /// whether they may be asked about AI. `consent` asks them, at most once per store; without it nobody can be asked.
    func write(_ tool: NativeCallTranslationTool,
               gesture: SpiralCallTranslationGesture,
               roomID: String,
               consent: CallTranslationAIConsent? = nil) async -> NativeCallTranslationToolWrite {
        let write = SpiralCallTranslationWrite(wanted: tool.rustValue, gesture: gesture)
        var hasAsked = false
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
            case .arm(let agentID, let language, let replacesToolID, let asksForAi):
                var answer = await arm(language: language, agentID: agentID, roomID: roomID, replacing: replacesToolID)
                if asksForAi, !hasAsked, answer == .failed(error: .aiConsentRequired) {
                    hasAsked = true
                    MXLog.info("Call translation tool: arming it needs AI consent, asking")
                    switch await consent?.ask() ?? .notAsked {
                    case .allowed: answer = await arm(language: language, agentID: agentID, roomID: roomID, replacing: replacesToolID)
                    case .notNow: answer = .notNow
                    case .notAsked: answer = .notAsked
                    }
                }
                step = write.armed(arm: answer)
            case .disable(let agentID, let toolID):
                // Rust reads the answer as it came: which answers mean off is its to say.
                let answer = await service.disableToolAnswer(agentID: agentID, roomID: roomID, toolID: toolID)
                MXLog.info("Call translation tool: turning \(toolID) off answered HTTP \(answer.status)")
                step = write.disabled(status: answer.status, body: answer.body)
            case .store(let listenLanguage, let blocked, let remembersNotNow):
                if remembersNotNow { consent?.rememberNotNow() }
                myLanguageStore.setListenLanguage(listenLanguage, roomID: roomID)
                return .stored(blocked: blocked)
            case .refused(let block, let remembersNotNow):
                if remembersNotNow { consent?.rememberNotNow() }
                return .refused(block)
            case .failed(let remembersNotNow):
                if remembersNotNow { consent?.rememberNotNow() }
                return .failed
            }
        }
    }

    private func arm(language: String, agentID: String, roomID: String, replacing toolID: String?) async -> SpiralCallTranslationArm {
        var form = spiralToolFormNew(kind: .liveTranslate)
        form.language = language
        switch await service.armTool(agentID: agentID, roomID: roomID, params: spiralToolFormParams(form: form), trigger: spiralToolFormTrigger(form: form),
                                     replacesToolID: toolID) {
        case .success:
            return .armed
        case .failure(let error):
            MXLog.warning("Call translation tool: arming it was refused: \(error)")
            return .failed(error: error)
        }
    }
}

/// The person's word on AI, as a store of the chat's call translation needs it (operator, 2026-12-22, «Лише один раз»):
/// turning it on, or another language, asks only somebody who never answered; a tap on the assistant's row may always ask.
@MainActor
final class CallTranslationAIConsent {
    private let store: AgentsStore
    private let asker: any ToolAIConsentAsking
    /// Holds the «Not now» said here, which records nothing on the server.
    private let accountSettings: AccountSettings

    init(store: AgentsStore, asker: any ToolAIConsentAsking, accountSettings: AccountSettings) {
        self.store = store
        self.asker = asker
        self.accountSettings = accountSettings
    }

    /// Neither the server has a decision of theirs on the text in force nor this device a «Not now» to it; false when that
    /// isn't known. Worked out as each store begins: «undecided» is read again, since they may have answered elsewhere.
    func neverAnswered() async -> Bool {
        if store.aiConsent?.needsDecision != false {
            await store.reread(.aiConsent)
            guard store.failures[.aiConsent] == nil else { return false }
        }
        guard let consent = store.aiConsent, consent.needsDecision else { return false }
        return accountSettings.callTranslationNotNowVersion != consent.currentVersion
    }

    func ask() async -> ToolAIConsentAnswer {
        await asker.askToAllowAI(toolName: UntranslatedL10n.screenNativeCallTranslationToolTitle)
    }

    func rememberNotNow() {
        guard !accountSettings.isReset, let version = store.aiConsent?.currentVersion else { return }
        accountSettings.callTranslationNotNowVersion = version
    }
}
