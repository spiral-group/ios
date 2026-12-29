//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0085, question 403): what an own assistant does in a call, as the Assistants sheet's four
// round buttons — Translation · Notes · Recording · Talk, the call dock's own circles (L5). Translation produces into
// "my language"; talking and translating exclude each other (ADR-0071 G1); nothing on is listening. In the private call
// one tap moves from one to the other (L11).

import Foundation
import MatrixRustSDK

nonisolated extension SpiralAssistantJob {
    /// The dock's order.
    static var allCases: [SpiralAssistantJob] {
        [.translation, .summary, .recording, .conversation]
    }

    /// The control a running write of this job belongs to: only it turns.
    var row: SpiralAgentCenterRow {
        switch self {
        case .translation: .translation
        case .summary: .summary
        case .recording: .recording
        case .conversation: .mainJob
        }
    }

    /// The attach that brings an assistant for this job alone (scenario 2.1).
    func attachParams(translation: SpiralVoiceTranslationParams?) -> SpiralAttachParams {
        SpiralAttachParams(translation: self == .translation ? translation : nil,
                           recording: self == .recording,
                           summary: self == .summary,
                           conversation: self == .conversation)
    }
}

/// What the four buttons read, for your own assistant (live, joining or not yet called) or someone else's read-only
/// page; Rust decides each button from it (`spiral_call_assistant_dock`).
nonisolated extension SpiralDockFacts {
    static var idle: SpiralDockFacts {
        SpiralDockFacts(isTranslating: false, isTakingNotes: false, isRecording: false, isTalking: false, isRecordingStopped: false,
                        busy: [], busyTakesTaps: false, refused: nil, pending: nil, block: nil, isTranslationSyncing: false,
                        isTalkUnavailable: false, isReadOnly: false, switchesTalkAndTranslation: false, recordingCover: nil)
    }

    var buttons: [SpiralDockButton] {
        spiralCallAssistantDock(facts: self)
    }
}

extension SpiralDockButton: @retroactive Identifiable {
    public var id: SpiralAssistantJob {
        job
    }

    /// Dimmed, yet a tap explains why (question 404).
    var isCovered: Bool {
        cover == .recording
    }

    /// What VoiceOver reads after the job's name: in progress while busy, else the covered recording's «Записує»
    /// or «Продовжити» (question 404), so the job keeps its name.
    var accessibilityValue: String {
        if isBusy { return L10n.commonPleaseWait }
        return cover == nil ? "" : NativeCallAssistantsCopy.title(self)
    }

    /// Whether the button takes a tap: an enabled one, the covered «Записує», which is dimmed and says who records
    /// (question 404), and a busy switch, whose tap replaces its write.
    func takesTaps(isInteractive: Bool) -> Bool {
        isInteractive && (isEnabled || isCovered) && (!isBusy || takesTapsWhileBusy)
    }
}

extension NativeCallAgentPresentation.Panel {
    /// No first read of your assistants is pending: they are read, there is no platform to read them from, or a read
    /// failed, its error cleared or not. A start can find one, or the sheet says why not (its unavailable card, a read
    /// again).
    var isAssistantsListRead: Bool {
        spiralAgentCenterAssistantsRead(isAvailable: center.isAvailable, isConfigured: center.isConfigured, hasFinishedRead: center.hasFinishedRead)
    }

    /// Why an own assistant can't come: the latest failed add first, then its pause, then the backend's join check (N4);
    /// Rust's rule.
    func startFailure(for candidate: SpiralAgentCenterCandidate) -> SpiralAgentCenterJoinFailure? {
        spiralAgentCenterStartFailure(candidate: candidate,
                                      joinFailure: center.joinFailures.first { $0.agentId == candidate.id }?.failure,
                                      joinCheck: center.joinChecks.first { $0.agentId == candidate.id }?.check)
    }
}

/// Critique item 5 — how someone else's assistant is named, in the viewer's language.
enum NativeCallForeignAssistantName: Equatable {
    /// A personal assistant under the platform's default name: "{owner} · assistant", built on the device.
    case personal(owner: String)
    /// A name of its own, with its owner when known.
    case custom(name: String, owner: String?)

    /// The owner is the room member whose whole localpart the assistant's carries (`@assistant-<owner>`); the platform
    /// names a personal assistant "{owner} · {role}", which `NativeCallAssistantTitle` splits.
    init(agentMxid: String, displayName: String, people: [String: String]) {
        let owner = spiralCallAssistantOwner(agent: agentMxid, people: people.keys.sorted()).flatMap { people[$0] }
        if let owner, NativeCallAssistantTitle(displayName: displayName).role != nil {
            self = .personal(owner: owner)
        } else {
            self = .custom(name: displayName, owner: owner)
        }
    }
}
