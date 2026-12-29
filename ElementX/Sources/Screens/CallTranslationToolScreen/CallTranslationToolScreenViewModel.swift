//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import MatrixRustSDK
import SwiftUI

typealias CallTranslationToolScreenViewModelType = StateStoreViewModelV2<CallTranslationToolScreenViewState, CallTranslationToolScreenViewAction>

/// What the screen of a chat's call translation shows and stores. Whether the assistant is armed, who is asked about AI, what
/// a refusal means and which reason stands after it is Rust's (`SpiralCallTranslationWrite`, `spiralCallTranslationReason`),
/// told only what the person changed.
class CallTranslationToolScreenViewModel: CallTranslationToolScreenViewModelType {
    /// The tool and the reason beside its row, as one thing to go back to when a store comes to nothing.
    private struct Shown: Equatable {
        var tool: NativeCallTranslationTool
        var blocked: SpiralCallTranslationBlock?
    }

    private let service: CallTranslationToolServiceProtocol
    private let myLanguageStore: NativeCallMyLanguageStore
    /// What is stored, as the last read or write left it; nil when the chat has no tool.
    private var stored: NativeCallTranslationTool?
    /// The tool was switched on on this screen: only that first switch-on chooses «translate if nobody does».
    private var hasSwitchedOn = false
    /// A change was made while a save was under way: what is shown then is stored right after it, as one store.
    private var waitingChange: NativeCallTranslationToolChange?
    /// The person's AI consent and its remembered «Not now»; nil where nothing can ask (the call lab).
    private let agentsStore: AgentsStore?
    private let accountSettings: AccountSettings?
    /// The assistant the screen was opened for; nil in the call, which names none.
    private let screenAgentName: String?
    private lazy var consentPrompter = agentsStore.map { store in
        ToolAIConsentPrompter(store: store) { [weak self] prompt in
            self?.state.bindings.aiConsentPrompt = prompt
        }
    }

    private lazy var consent: CallTranslationAIConsent? = {
        guard let agentsStore, let accountSettings, let consentPrompter else { return nil }
        return CallTranslationAIConsent(store: agentsStore, asker: consentPrompter, accountSettings: accountSettings)
    }()

    init(service: CallTranslationToolServiceProtocol,
         agentsStore: AgentsStore? = nil,
         accountSettings: AccountSettings? = nil,
         myLanguageStore: NativeCallMyLanguageStore,
         cachedCatalog: [SpiralCatalogLanguage] = NativeCallLanguageCatalogCache.standard.languages ?? [],
         agentDisplayName: String? = nil) {
        self.service = service
        self.agentsStore = agentsStore
        self.accountSettings = accountSettings
        self.myLanguageStore = myLanguageStore
        screenAgentName = agentDisplayName
        let myLanguage = myLanguageStore.resolved(catalog: cachedCatalog.map(\.code)) ?? myLanguageStore.displayLanguage
        super.init(initialViewState: CallTranslationToolScreenViewState(agentDisplayName: agentDisplayName,
                                                                        tool: NativeCallTranslationTool(language: myLanguage),
                                                                        catalog: cachedCatalog,
                                                                        myLanguage: myLanguage))
        Task { await load() }
    }

    // MARK: - Public

    override func process(viewAction: CallTranslationToolScreenViewAction) {
        switch viewAction {
        case .setEnabled(let isEnabled):
            // A first switch-on keeps the promise of the tool's name: the assistant translates if nobody does, also where
            // there is none, as Rust then says why it doesn't. Once only: switched on again before its save lands, the
            // person's own choice since stays.
            let isFirstSwitchOn = isEnabled && stored == nil && !hasSwitchedOn
            save(.main) { tool in
                tool.isEnabled = isEnabled
                if isFirstSwitchOn { tool.translatesIfNobodyDoes = true }
            }
            hasSwitchedOn = hasSwitchedOn || isEnabled
        case .setTranslatesIfNobodyDoes(let isOn):
            save(.assistantRow) { $0.translatesIfNobodyDoes = isOn }
        case .setLanguage(let language):
            let code = language ?? state.myLanguage
            save(.language) { $0.language = code }
        case .retry:
            Task { await load() }
        case .aiConsentPromptDismissed(let id):
            consentPrompter?.sheetDismissed(id: id)
        }
    }

    /// The screen went away: a save still out asks nobody when its answer lands.
    func stop() {
        consentPrompter?.close()
    }

    // MARK: - Private

    private func load() async {
        state.isLoading = true
        state.isLoadFailed = false
        if let catalog = await service.languages(), !catalog.isEmpty {
            state.catalog = catalog
            state.myLanguage = myLanguageStore.resolved(catalog: catalog.map(\.code)) ?? myLanguageStore.displayLanguage
        }
        switch await service.translationTool() {
        case .success(let tool):
            stored = tool
            show(tool, language: state.myLanguage, blocked: tool?.blocked)
        case .failure:
            // Couldn't read is no answer: nothing is offered to change, and the screen says so.
            state.isLoadFailed = true
        }
        state.isLoading = false
    }

    /// Every change is stored at once, as a chat tool's switch is; a refused one is put back. One made while a save is
    /// under way shows at once and is stored right after it.
    private func save(_ change: NativeCallTranslationToolChange, _ apply: (inout NativeCallTranslationTool) -> Void) {
        guard !state.isLoading, !state.isLoadFailed else { return }
        let before = Shown(tool: state.tool, blocked: state.blocked)
        var draft = before.tool
        apply(&draft)
        guard draft != before.tool else { return }
        state.tool = draft
        state.isSaveFailed = false
        if state.isSaving {
            waitingChange = NativeCallTranslationToolChange.first(change, waitingChange)
        } else {
            store(change, puttingBack: before)
        }
    }

    /// Stores the tool as shown when a change waits on the save that just ended as `shown`; false when none does.
    private func storeWaitingChange(after shown: Shown) -> Bool {
        guard let change = waitingChange else { return false }
        waitingChange = nil
        if change == .language {
            // It goes on from what the save before it came to.
            state.tool.translatesIfNobodyDoes = shown.tool.translatesIfNobodyDoes
        }
        state.blocked = shown.blocked
        store(change, puttingBack: shown)
        return true
    }

    /// Stores the whole tool as it is shown, so the one shown last is the one that counts.
    private func store(_ change: NativeCallTranslationToolChange, puttingBack before: Shown) {
        let draft = state.tool
        state.isSaving = true
        Task {
            let write = await service.storeTranslationTool(draft, change: change, consent: consent)
            let ended = Ended(write: write, change: change, shown: before.blocked)
            switch write {
            case .stored(let blocked):
                var tool = draft
                // Only listening: the assistant's row is off, and can be tapped again.
                if blocked != nil { tool.translatesIfNobodyDoes = false }
                stored = tool.isEnabled ? tool : nil
                // What waits goes on at once, with the room not read in between.
                guard !storeWaitingChange(after: Shown(tool: tool, blocked: ended.reason(chat: nil))) else { return }
                await settle(on: tool, after: ended)
            case .refused:
                giveUp()
                await settle(on: before.tool, after: ended)
            case .failed:
                giveUp()
                // It may have changed the room part way (turning off every own tool, the first went and the next didn't).
                await settle(on: before.tool, after: ended)
            }
        }
    }

    /// What waited goes with the save that came to nothing; with nothing stored yet, the next switch-on is the first again.
    private func giveUp() {
        waitingChange = nil
        if stored == nil { hasSwitchedOn = false }
    }

    /// Reads the room after a save and shows it as it is, else as `shown`. A change made meanwhile wins over the read,
    /// which would put its switch back: it is stored next.
    private func settle(on shown: NativeCallTranslationTool, after ended: Ended) async {
        let read = await service.translationTool()
        if case .success(let tool) = read {
            stored = tool
        }
        let blocked = ended.reason(chat: try? read.get() ?? .off)
        guard !storeWaitingChange(after: Shown(tool: shown, blocked: blocked)) else { return }
        if case .success(let tool) = read {
            show(tool, language: shown.language, blocked: blocked)
        } else {
            state.tool = shown
            state.blocked = blocked
        }
        if ended.gaveAReason, blocked != nil { state.reasonsGiven += 1 }
        state.isSaveFailed = ended.write == .failed
        state.isSaving = false
    }

    /// Shows what a read says, off as `language` when there is no tool. The screen names the agent whose tool it shows,
    /// which Rust's read may have found on another own agent than the one it was opened for: the store acts on that agent
    /// too.
    private func show(_ tool: NativeCallTranslationTool?, language: String, blocked: SpiralCallTranslationBlock?) {
        state.tool = tool ?? NativeCallTranslationTool(language: language)
        state.blocked = blocked
        if screenAgentName != nil {
            state.agentDisplayName = tool?.agentDisplayName ?? screenAgentName
        }
    }

    /// A store that ended, with what Rust reads of it to say which reason stands beside the assistant's row since.
    private struct Ended {
        let write: NativeCallTranslationToolWrite
        let change: NativeCallTranslationToolChange
        /// The reason shown before it.
        let shown: SpiralCallTranslationBlock?

        /// It says itself why the assistant doesn't translate, or why the change wasn't made.
        var gaveAReason: Bool {
            switch write {
            case .stored(let blocked): blocked != nil
            case .refused: true
            case .failed: false
            }
        }

        /// `chat`: the tool as the room was read after the store; nil when it wasn't.
        func reason(chat: NativeCallTranslationTool?) -> SpiralCallTranslationBlock? {
            spiralCallTranslationReason(step: write.rustValue,
                                        shown: shown,
                                        gesture: change.gesture(neverAnswered: false), // The reason doesn't read it.
                                        chat: chat?.rustValue)
        }
    }
}

/// The chat's Tools: the platform, for one assistant in one chat.
final class CallTranslationToolService: CallTranslationToolServiceProtocol {
    private let roomID: String
    private let agentID: String
    private let service: AgentPlatformServiceProtocol
    private let catalog: NativeCallLanguageCatalogCache
    private let store: NativeCallTranslationToolStore

    init(roomID: String,
         agentID: String,
         service: AgentPlatformServiceProtocol,
         catalog: NativeCallLanguageCatalogCache = .standard,
         myLanguageStore: NativeCallMyLanguageStore) {
        self.roomID = roomID
        self.agentID = agentID
        self.service = service
        self.catalog = catalog
        store = NativeCallTranslationToolStore(service: service, myLanguageStore: myLanguageStore)
    }

    func languages() async -> [SpiralCatalogLanguage]? {
        await catalog.load { await service.voiceLanguages() }
    }

    func translationTool() async -> Result<NativeCallTranslationTool?, NativeCallTranslationPortError> {
        await store.read(roomID: roomID, agentID: agentID)
    }

    func storeTranslationTool(_ tool: NativeCallTranslationTool,
                              change: NativeCallTranslationToolChange,
                              consent: CallTranslationAIConsent?) async -> NativeCallTranslationToolWrite {
        // A tool read names the agent Rust read it for, which may be another own one with the chat's translation
        // armed; a tool shown off names none, and the write is for this screen's.
        var tool = tool
        if tool.agentID == nil {
            tool.agentID = agentID
        }
        var neverAnswered = false
        // Turned off, nobody is asked, whatever the gesture; a tap on the assistant's row may always ask.
        if tool.isEnabled, change != .assistantRow, let consent {
            neverAnswered = await consent.neverAnswered()
        }
        return await store.write(tool, gesture: change.gesture(neverAnswered: neverAnswered), roomID: roomID, consent: consent)
    }
}
