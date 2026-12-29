//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, SDK spiral.10): the call's rules are Rust's (`spiral-platform::call`), one for both apps: who
// is effectively in the call, what this device hears and how loud, the translation, the assistants. Here are only the
// clock they are read on, the call's facts in their form, and the fresh memories a call starts with. Rust sleeps
// never: a fold that needs a later look says when, and the call looks again then.
//

import Foundation
import MatrixRustSDK

/// The one clock the call's rules read: monotonic, going on while the phone sleeps, in milliseconds. Never the wall
/// clock, which a person or the network may move in the middle of a call. A test passes its own.
nonisolated struct SpiralCallClock {
    static let real = SpiralCallClock {
        clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / NSEC_PER_MSEC
    } sleep: { time in
        let now = SpiralCallClock.now
        guard time > now else { return }
        try await Task.sleep(for: .milliseconds(time - now), tolerance: .zero)
    }

    private let read: @Sendable () -> UInt64
    private let sleep: @Sendable (_ time: UInt64) async throws -> Void

    /// - Parameters:
    ///   - read: The time now.
    ///   - sleep: Returns about when the clock reads the given time.
    init(read: @escaping @Sendable () -> UInt64, sleep: @escaping @Sendable (_ time: UInt64) async throws -> Void) {
        self.read = read
        self.sleep = sleep
    }

    static var now: UInt64 {
        real.now
    }

    var now: UInt64 {
        read()
    }

    static func wait(until time: UInt64) async -> Bool {
        await real.wait(until: time)
    }

    /// Returns at `time`, or at once when it has passed; false when the wait was cancelled.
    func wait(until time: UInt64) async -> Bool {
        // The sleep counts by another clock and may end a moment early: a look before its time finds nothing.
        while !Task.isCancelled, time > now {
            try? await sleep(time)
        }
        return !Task.isCancelled
    }

    /// The time a wait of `duration` that begins now ends at.
    func time(after duration: Duration) -> UInt64 {
        let (seconds, attoseconds) = duration.components
        return now + UInt64(seconds) * 1000 + UInt64(attoseconds / 1_000_000_000_000_000)
    }
}

/// The one look a rule asked for, at a time it named, in place of the one asked for before.
@MainActor
final class SpiralCallNextLook {
    private(set) var time: UInt64?
    private let clock: SpiralCallClock
    // periphery:ignore - auto cancels when reassigned
    @CancellableTask private var task: Task<Void, Never>?

    init(clock: SpiralCallClock = .real) {
        self.clock = clock
    }

    func set(_ time: UInt64?, _ look: @escaping @MainActor () -> Void) {
        self.time = time
        task = time.map { time in
            Task { [clock] in
                guard await clock.wait(until: time) else { return }
                look()
            }
        }
    }

    func cancel() {
        time = nil
        task = nil
    }
}

// MARK: - The call's facts, as Rust reads them

nonisolated extension MatrixRTCParticipant {
    var rustValue: MatrixRtcMembership {
        MatrixRtcMembership(userId: userID, deviceId: deviceID, identity: identity, language: language)
    }
}

nonisolated extension NativeCallTransportParticipant {
    var rustValue: SpiralCallParticipant {
        SpiralCallParticipant(identity: identity, isLivekitAgent: isAgent, agentState: agentState, isSpeaking: isSpeaking)
    }

    /// The agent document exactly as published. Also the change token that says an assistant's state moved, whatever
    /// this build reads of it.
    var agentState: String? {
        attributes[spiralAgentStateAttribute()]
    }
}

nonisolated extension NativeCallTransportTrack {
    /// Nil for video, which has no voice to play or to quiet.
    var rustAudioPublication: SpiralCallAudioPublication? {
        guard kind == .audio else { return nil }
        return SpiralCallAudioPublication(identity: identity,
                                          sid: trackID,
                                          name: name,
                                          isScreenShareAudio: source == .screenShareAudio,
                                          isSubscribed: isSubscribed,
                                          isMuted: isMuted,
                                          isEncrypted: isEncrypted)
    }
}

// MARK: - Fresh records, made anew for every call

nonisolated extension SpiralCallRosterMemory {
    static var fresh: SpiralCallRosterMemory {
        SpiralCallRosterMemory(nowMs: 0, agents: [], link: .connecting, keptUntilMs: nil)
    }
}

nonisolated extension SpiralCallPartyMemory {
    static var fresh: SpiralCallPartyMemory {
        SpiralCallPartyMemory(agents: [], areOwn: false, isSettled: false, seenAgents: [], hasSeenAPerson: false, people: [], isAnswered: false)
    }
}

nonisolated extension SpiralCallPartyFold {
    /// Before the first look: nothing is known.
    static var unknown: SpiralCallPartyFold {
        SpiralCallPartyFold(memory: .fresh, agents: [], areOwn: false, isHere: false, mayBeHere: false, isAnswered: false, isOver: false, overAtMs: nil)
    }
}

nonisolated extension SpiralCallListeningMemory {
    static var fresh: SpiralCallListeningMemory {
        SpiralCallListeningMemory(nowMs: 0, lanesSeen: [], coverage: [])
    }
}

nonisolated extension SpiralCallRoster {
    /// Nobody, before the call was up.
    static var empty: SpiralCallRoster {
        SpiralCallRoster(link: .connecting, agents: [], documents: [], speakers: [], languages: [:])
    }

    /// An agent's document, while it has a valid one.
    func document(of agent: String) -> SpiralAgentState? {
        documents.first { $0.userId == agent }?.state
    }
}

nonisolated extension SpiralCallListening {
    /// The original voices, with nobody translated.
    static var original: SpiralCallListening {
        SpiralCallListening(memory: .fresh, channel: nil, producedLanguages: [], covered: [:], falteredSpeakers: [], falteredAgents: [],
                            unairedSpeakers: [], duckedSpeakers: [], duckedIdentities: [], trackGains: [], nextLookAtMs: nil)
    }
}

// MARK: - One look at the call

/// What one look at the call's facts answers: who is effectively in it, for everything it shows, whom it is with, and what
/// this device hears, decided from the live facts.
nonisolated struct NativeCallLook: Equatable {
    var roster = SpiralCallRoster.empty
    /// Whom the call is with, whether they are here, have answered and are gone. Without its memory and the time it looks
    /// again at, which `NativeCallFolds` keeps.
    var party = SpiralCallPartyFold.unknown
    /// Without its memory, which `NativeCallFolds` keeps.
    var listening = SpiralCallListening.original
}

/// The memories Rust's rules hand back, for one call: never persisted, and nobody's to read.
nonisolated struct NativeCallFolds {
    private var roster = SpiralCallRosterMemory.fresh
    private var party = SpiralCallPartyMemory.fresh
    private var listening = SpiralCallListeningMemory.fresh

    /// Looks at `inputs`, on every change of them and at the time the last look named. The answer's second half is that
    /// time: the earliest a rule changes its mind with nothing new to read, nil when none waits.
    mutating func look(at inputs: NativeCallDerivationInputs, now: UInt64) -> (look: NativeCallLook, nextLookAt: UInt64?) {
        let memberships = inputs.memberships.map(\.rustValue)
        let participants = inputs.transportParticipants.filter { !inputs.departedIdentities.contains($0.identity) }.map(\.rustValue)
        let ownUserID = inputs.ownUserID

        let present = spiralCallRoster(memory: roster,
                                       inputs: .init(ownUserId: ownUserID,
                                                     link: inputs.link,
                                                     memberships: memberships,
                                                     participants: participants),
                                       nowMs: now)
        roster = present.memory

        var party = spiralCallParty(memory: party,
                                    inputs: .init(ownUserId: ownUserID,
                                                  isJoined: inputs.isJoined ?? false,
                                                  chat: inputs.chat,
                                                  ownAgents: inputs.ownAgents,
                                                  connections: inputs.connections,
                                                  isKeepingTheMissing: present.isKeepingTheMissing),
                                    roster: present.roster,
                                    nowMs: now)
        // Until the start knows whether it joins a call or begins one, this says only whom the call would be with.
        if inputs.isJoined != nil { self.party = party.memory }

        var heard = spiralCallListening(inputs: .init(ownUserId: ownUserID,
                                                      choice: inputs.listeningChoice.language,
                                                      isCallEncrypted: inputs.isRoomEncrypted,
                                                      memberships: memberships,
                                                      participants: participants,
                                                      tracks: inputs.transportTracks
                                                          .filter { !inputs.departedIdentities.contains($0.identity) }
                                                          .compactMap(\.rustAudioPublication)),
                                        roster: present.roster,
                                        memory: listening,
                                        nowMs: now)
        listening = heard.memory
        heard.memory = .fresh
        let nextLookAt = [present.nextLookAtMs, present.keepsTheMissingUntilMs, party.overAtMs, heard.nextLookAtMs].compactMap(\.self).min()
        heard.nextLookAtMs = nil
        party.memory = .fresh
        party.overAtMs = nil
        return (NativeCallLook(roster: present.roster, party: party, listening: heard), nextLookAt)
    }
}
