//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0063 closeout, 2026-09-03): THE ONLY thing any
// call surface may read about agents.
//
// Three bugs in two days — the recording capsule that said "Ready" on the
// peer's phone, the per-language picker, the "Leaving…" that never left —
// shared one root: a surface read a LIVE fact from the owner-scoped REST
// snapshot instead of from the sources every device sees the instant they
// change (the media ROSTER and the agent's published DOCUMENT). Each fix
// was per-site; this type makes the class impossible by construction.
//
// Two inputs, one pure derive, three named registers per agent:
//
//   `live`     read ONLY from the call's roster and documents (every
//              device), by Rust (`spiral_call_agent_live`)
//   `control`  populated ONLY from REST (owner-only); nil when REST does
//              not know this agent — a field that cannot lie about a
//              live fact because it holds none
//   `shown`    the verdict surfaces render, Rust's
//              (`spiral_call_agent_shown`): `live` ⊕ the owner's
//              time-bounded optimism
//
// A surface reads `shown` and `control`. It never sees the REST snapshot
// and never sees the raw documents; a lint rule and a test keep it that way.
// Rust decides, one rule for both apps (1.0.5, SDK spiral.10); names, words
// and the panel are the app's.

import Foundation
import MatrixRustSDK

struct NativeCallAgentPresentation: Equatable {
    /// The roster the agents were read from, for Rust's own rules over it; a surface reads `agents`.
    let roster: SpiralCallRoster
    /// Agents IN THE MEDIA ROSTER, in roster order. Nothing else is ever in
    /// this list: no REST session adds an entry, none removes one.
    let agents: [Agent]
    /// REST sessions whose agent has NOT reached the roster and is NOT
    /// ending — attach lag. Control only; there is no `live` to lie about.
    let joining: [Control]
    /// REST sessions still `ending` whose agent has already left the
    /// roster (walk F6): the removal is under way, so the agent is not
    /// offered again yet. Shown as "Removing…" rather than as nothing.
    let removing: [Control]
    /// Whose assistants are the person's own, in the call or not: from their own agents list, or a session they control
    /// (audit F7).
    let ownAgentMxids: Set<String>
    /// The bar's wave input: any agent audibly producing sound.
    let isAnyAgentSpeaking: Bool
    /// Everything REST-only the sheet needs that is not per-agent.
    let panel: Panel
    /// For the questions Rust answers over the roster: `ownStage`, `translationBlock`.
    private let center: NativeAgentCenterSnapshot
    /// The owner's own assistant stopped mid-call on the AI limit (D7, D10): the call screen's line, the owner's only.
    var limitStop: SpiralAgentCenterLimitStop?

    /// The user's own agents in the call. "Mine" comes from the person's own agents list, so a late or failed
    /// session read never draws one's own assistant as someone else's (audit F7).
    var ownAgents: [Agent] {
        agents.filter(\.isOwn)
    }

    /// Every other agent in the call, for the sheet's read-only rows.
    var foreignAgents: [Agent] {
        agents.filter { !$0.isOwn }
    }

    /// D3, as the critique reads it: some agent translates a person in the call other than `ownUserID` — a lane
    /// the local user would actually hear. The speaker never hears their own lane (ADR-0073).
    func translatesSomeone(otherThan ownUserID: String?, among people: [String]) -> Bool {
        agents.contains { agent in
            agent.shown.isTranslating && people.contains { person in
                person != ownUserID && agent.live.lanes.contains { $0.speaker == person }
            }
        }
    }

    /// The control register for a session the editor edits — present or
    /// still joining.
    func control(sessionID: String) -> Control? {
        agents.compactMap(\.control).first { $0.sessionID == sessionID }
            ?? joining.first { $0.sessionID == sessionID }
    }

    /// Where the person's own assistant stands: Rust's rule.
    func ownStage(pickedAgentID: String?) -> SpiralOwnAssistantStage {
        center.stage(roster: roster, ownAgents: ownAgentMxids.sorted(), pickedAgentID: pickedAgentID)
    }

    /// Why the person's own assistant can't translate now: Rust's rule.
    func translationBlock(pickedAgentID: String?) -> SpiralTranslationBlock? {
        center.translationBlock(roster: roster, ownAgents: ownAgentMxids.sorted(), ownShown: ownAgents.first?.shown, pickedAgentID: pickedAgentID)
    }

    struct Agent: Equatable, Identifiable {
        var id: String {
            mxid
        }

        let mxid: String
        /// Profile → REST candidate name → MXID rule. Identity, not status:
        /// the one cosmetic place both inputs are consulted, in that order.
        let displayName: String
        let live: SpiralAgentLive
        let control: Control?
        let shown: SpiralAgentShown
        /// One of the user's own agents: from their own agents list, or a session they control (audit F7).
        var isOwn = false
    }

    // MARK: Source (b) — REST. Never reads the roster or the document.

    /// One of the person's own assistants' sessions: what the EDITOR edits, never a status source.
    struct Control: Equatable {
        let session: SpiralAgentCenterSession

        var sessionID: String {
            session.sessionId
        }

        var agentMxid: String {
            session.agentMxid
        }

        /// The backend accepted the DELETE. A control affordance ONLY — a
        /// second DELETE is a no-op, so Remove goes inert — never presence:
        /// REST answering `ending` while the roster still lists the agent
        /// was the eternal "Leaving…"; presence comes from the document's
        /// `lifecycle`, the owner's bounded write, and the roster.
        var isEndRequested: Bool {
            session.isEnding
        }

        var recording: SpiralAgentCenterArtifact {
            session.recording
        }

        var summary: SpiralAgentCenterArtifact {
            session.summary
        }

        var translation: SpiralAgentCenterTranslation {
            session.translation
        }

        /// Brief 0080 — whether the switch is offered. Whether the agent talks is `shown`, never this.
        var conversation: SpiralAgentCenterConversation {
            session.conversation
        }

        /// A delivery the owner must act on — the ONE control fact allowed
        /// into the event ladder, because delivery has no document form.
        var hasDeliveryFailure: Bool {
            recording.delivery == .failed || summary.delivery == .failed
        }
    }

    /// Everything the sheet reads that is not per-agent.
    @dynamicMemberLookup
    struct Panel: Equatable {
        let center: SpiralAgentCenterSnapshot

        subscript<Value>(dynamicMember keyPath: KeyPath<SpiralAgentCenterSnapshot, Value>) -> Value {
            center[keyPath: keyPath]
        }

        var catalog: [SpiralCatalogLanguage] {
            center.availableLanguages
        }

        /// Candidates not already attached: what the backend would refuse to attach twice.
        var candidates: [SpiralAgentCenterCandidate] {
            let attached = Set(center.sessions.map(\.agentMxid))
            return center.candidates.filter { !attached.contains($0.mxid) }
        }

        /// The join check for this agent is out and was never answered: whether it can come is not known yet.
        func isJoinCheckPending(_ candidate: SpiralAgentCenterCandidate) -> Bool {
            center.isCheckingJoins && !center.joinChecksAsked.contains(candidate.id) && !candidate.isPaused
                && !center.joinFailures.contains { $0.agentId == candidate.id }
        }
    }

    // MARK: - Inputs

    /// The live half. Built by the view state from the derived call state.
    struct LiveInputs: Equatable {
        var callAgents = NativeCallAgents()
        /// Agents whose translation faltered for a speaker on the air
        /// (session lane memory): only THEIR block reads "Original voices".
        var falteredAgents: Set<String> = []
        var memberProfiles: [String: NativeCallMemberProfile] = [:]
        /// The local user, for "translates you" on a foreign agent.
        var ownUserID: String?
    }

    // MARK: - Derive

    /// Two fact inputs: what the call shows, and what the Agent Center knows.
    static func derive(live: LiveInputs, rest: NativeAgentCenterSnapshot) -> NativeCallAgentPresentation {
        let roster = live.callAgents.roster
        let ownAgentMxids = Set(rest.ownAgentMxids)
        let controls = Dictionary(rest.sessions.map { ($0.agentMxid, Control(session: $0)) }) { first, _ in first }

        let agents: [Agent] = roster.agents.map { mxid in
            let liveFacts = spiralCallAgentLive(roster: roster,
                                                agentMxid: mxid,
                                                isSpeaking: live.callAgents.speaking.contains(mxid),
                                                ownUserId: live.ownUserID)
            let control = controls[mxid]
            let shown = spiralCallAgentShown(roster: roster,
                                             live: liveFacts,
                                             overrides: rest.overrides[mxid] ?? .none,
                                             isAnswered: live.callAgents.isAnswered,
                                             isFaltered: live.falteredAgents.contains(mxid),
                                             hasDeliveryFailure: control?.hasDeliveryFailure == true)
            return Agent(mxid: mxid,
                         displayName: displayName(mxid, profiles: live.memberProfiles, rest: rest),
                         live: liveFacts,
                         control: control,
                         shown: shown,
                         isOwn: ownAgentMxids.contains(mxid) || control != nil)
        }

        // REST sessions with no roster presence: joining (attach lag) or
        // gone (teardown requested and already left) — never "Ready".
        let absent = rest.sessions.filter { !roster.agents.contains($0.agentMxid) }
        let joining = absent.filter { !$0.isEnding }.map(Control.init)
        let removing = absent.filter(\.isEnding).map(Control.init)

        return NativeCallAgentPresentation(roster: roster,
                                           agents: agents,
                                           joining: joining,
                                           removing: removing,
                                           ownAgentMxids: ownAgentMxids.union(rest.sessions.map(\.agentMxid)),
                                           isAnyAgentSpeaking: agents.contains { $0.live.isSpeaking },
                                           panel: Panel(center: rest.center),
                                           center: rest,
                                           limitStop: rest.limitStop ?? translationPause(rest))
    }

    /// The owner's own session goes on with its translation paused by the cap (question 395): the same line.
    private static func translationPause(_ rest: NativeAgentCenterSnapshot) -> SpiralAgentCenterLimitStop? {
        guard let pause = rest.sessions.lazy.compactMap(\.translation.pause).first else { return nil }
        if case .until(let atEpochMs) = pause {
            return .categoryPaused(category: "call_translation", untilEpochMs: atEpochMs)
        }
        return .categoryPaused(category: "call_translation", untilEpochMs: nil)
    }

    /// THE agent-name resolution: the room's own profile → the platform's
    /// candidate name → the MXID rule. Identity, not status.
    private static func displayName(_ mxid: String,
                                    profiles: [String: NativeCallMemberProfile],
                                    rest: NativeAgentCenterSnapshot) -> String {
        if let name = profiles[mxid]?.displayName, !name.isEmpty {
            return name
        }
        return rest.candidates.first { $0.mxid == mxid }?.name ?? NativeCallFallbackName.make(mxid: mxid)
    }
}

extension SpiralAgentCenterCandidate {
    /// The agent's name from its platform record; the MXID's rule for a record whose name is blank.
    var name: String {
        displayName.isEmpty ? NativeCallFallbackName.make(mxid: mxid) : displayName
    }

    var avatarURL: URL? {
        avatarMxc.flatMap(URL.init(string:))
    }
}

extension SpiralAgentOverrides {
    /// The document alone speaks.
    static var none: SpiralAgentOverrides {
        SpiralAgentOverrides(languages: nil, recording: nil, summary: nil, conversation: nil, isLeaving: false)
    }
}
