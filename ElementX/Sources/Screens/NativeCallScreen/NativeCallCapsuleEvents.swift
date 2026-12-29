//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0085, question 403, critique item 7): an event briefly expands the agent capsule, Dynamic
// Island-like, with its one action, then it collapses back into what the assistant does. Events wait their turn; the
// same action always stays in the 文A menu, so one missed is never lost. Question 409: to a person who never picked
// their language, the capsule also says when someone's assistant starts translating them, from which language, with
// «Змінити».

import Foundation
import MatrixRustSDK

/// The events are Rust's (`spiral_call_capsule_events`, `spiral_call_spoken_language_event`), one rule for both apps; what
/// a tap on one does, and its words, are the app's.
extension SpiralCapsuleEvent {
    enum Action: Equatable {
        case listen(language: String)
        case continueTranslation(language: String)
        case cancelTool
        /// The language list, the one «Моя мова» is picked in.
        case changeSpokenLanguage
    }

    var action: Action? {
        switch self {
        case .available(let language, _, _): .listen(language: language)
        case .stopped(let language, _, _, _): .continueTranslation(language: language)
        case .toolSwitchedOn: .cancelTool
        case .ownTranslating: nil
        case .translatingYou(_, _, _, let isConfirmation): isConfirmation ? nil : .changeSpokenLanguage
        }
    }

    /// The assistant the capsule shows while the event lasts.
    func agent(ownAgent: String?) -> String? {
        switch self {
        case .available(_, let producer, _), .stopped(_, let producer, _, _), .translatingYou(_, let producer, _, _): producer
        case .toolSwitchedOn, .ownTranslating: ownAgent
        }
    }
}

/// One event at a time, each for `duration`, in the order they came; an event already shown or waiting isn't queued
/// twice.
struct NativeCallCapsuleQueue: Equatable {
    static let duration: Duration = .seconds(5)

    private(set) var current: SpiralCapsuleEvent?
    private(set) var pending: [SpiralCapsuleEvent] = []

    /// True when `event` shows at once.
    @discardableResult
    mutating func enqueue(_ event: SpiralCapsuleEvent) -> Bool {
        guard current != event, !pending.contains(event) else { return false }
        if current == nil {
            current = event
            return true
        }
        pending.append(event)
        return false
    }

    /// The current event is done (its time ran out, or its action ran): the next one shows.
    mutating func advance() {
        current = pending.isEmpty ? nil : pending.removeFirst()
    }

    /// Drops the events that no longer hold (the language is already heard, the call ended).
    mutating func drop(where isStale: (SpiralCapsuleEvent) -> Bool) {
        pending.removeAll(where: isStale)
        if let current, isStale(current) {
            advance()
        }
    }
}

/// An event's words: whose assistant on the small line, what happened, and its action.
struct NativeCallCapsuleEventCopy: Equatable {
    let who: String
    let line: String
    let action: String?
    /// The action can act now: «Продолжить» waits, disabled, until your assistants are read.
    let isActionEnabled: Bool
    /// The assistant whose avatar the capsule shows.
    let agentUserID: String?

    /// What VoiceOver reads as the capsule expands.
    var announcement: String {
        "\(who). \(line)"
    }

    init(_ event: SpiralCapsuleEvent, viewState: NativeCallScreenViewState) {
        func person(_ userID: String) -> String {
            let name = viewState.memberProfiles[userID]?.displayName ?? NativeCallFallbackName.make(mxid: userID)
            return name.split(separator: " ").first.map(String.init) ?? name
        }
        /// "Bohdan · assistant" from its owner; its own name without one (a backend that doesn't say).
        func assistant(_ agent: String, owner: String?) -> String {
            if let owner { return UntranslatedL10n.screenNativeCallAssistantsOwnerAssistant(person(owner)) }
            return viewState.memberProfiles[agent]?.displayName ?? NativeCallFallbackName.make(mxid: agent)
        }
        let agents = viewState.agents
        let ownAgent = agents.ownAgents.first?.mxid
            ?? agents.joining.first?.agentMxid
            ?? agents.panel.candidates.first?.mxid
        agentUserID = event.agent(ownAgent: ownAgent)
        isActionEnabled = if case .continueTranslation = event.action { agents.panel.isAssistantsListRead } else { true }

        switch event {
        case .available(let language, let producer, let owner):
            who = assistant(producer, owner: owner)
            line = UntranslatedL10n.screenNativeCallCapsuleAvailable(NativeCallTranslationCopy.languageName(language))
            action = UntranslatedL10n.screenNativeCallCapsuleListen
        case .stopped(_, let producer, let owner, let reason):
            let whose = owner.map(person) ?? assistant(producer, owner: nil)
            // ADR-0094 D6: an unknown reason is "ended", never "the owner turned it off".
            who = switch reason {
            case .limit: UntranslatedL10n.screenNativeCallCapsuleStoppedLimit(whose)
            case .owner: UntranslatedL10n.screenNativeCallCapsuleStoppedOwner(whose)
            case .ownerLeft: UntranslatedL10n.screenNativeCallCapsuleStoppedOwnerLeft(whose)
            case .ended: assistant(producer, owner: owner)
            }
            line = UntranslatedL10n.screenNativeCallCapsuleStopped
            action = UntranslatedL10n.screenNativeCallCapsuleContinue
        case .toolSwitchedOn:
            who = UntranslatedL10n.screenNativeCallAgentPillYourAssistant
            line = UntranslatedL10n.screenNativeCallCapsuleTool
            action = UntranslatedL10n.screenNativeCallCapsuleUndo
        case .ownTranslating(let language, let speakers):
            who = UntranslatedL10n.screenNativeCallAgentPillYourAssistant
            line = UntranslatedL10n.screenNativeCallCapsuleOwnTranslating(speakers.map(person).formatted(.list(type: .and)),
                                                                          NativeCallTranslationCopy.languageName(language))
            action = nil
        case .translatingYou(let language, let producer, let owner, let isConfirmation):
            who = assistant(producer, owner: owner)
            line = UntranslatedL10n.screenNativeCallCapsuleTranslatingYou(NativeCallTranslationCopy.languageName(language))
            action = isConfirmation ? nil : UntranslatedL10n.screenNativeCallCapsuleChange
        }
    }
}
