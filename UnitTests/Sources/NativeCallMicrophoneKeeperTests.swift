//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import LiveKit
@testable import Spiral
import Testing

// AGENT-PLATFORM (1.0.5)

/// A full reconnect takes our microphone's publication down, and LiveKit puts back only an unmuted one, past its own
/// publish queue. What the keeper does about the muted one, and about a tap in the gap of the unmuted one.
@Suite(.timeLimit(.minutes(1)))
struct NativeCallMicrophoneKeeperTests {
    private let engine = FakeMicrophoneEngine()

    @Test("A muted microphone is published again: the same track, once, muted all the way")
    func mutedReconnect() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        try await keeper.setEnabled(false)
        let track = try #require(engine.published)

        let isLost = engine.takeDown(for: keeper)
        #expect(isLost)
        #expect(engine.published == nil)

        try await keeper.restore()
        engine.announcePublished(to: keeper)
        try await keeper.restore()

        #expect(engine.published === track)
        #expect(track.isMuted)
        #expect(engine.steps == ["publish 1", "mute 1", "publish 1 muted"])
        #expect(!keeper.isEnabled)
    }

    @Test("Several full reconnects in a row leave one muted track, whatever a publish between them did")
    func severalReconnects() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        try await keeper.setEnabled(false)
        let track = try #require(engine.published)

        #expect(engine.takeDown(for: keeper))
        try await keeper.restore()
        engine.announcePublished(to: keeper)
        #expect(engine.takeDown(for: keeper))
        // The link goes again under this one.
        engine.publishError = CancellationError()
        await #expect(throws: CancellationError.self) { try await keeper.restore() }
        engine.publishError = nil
        try await keeper.restore()

        #expect(engine.published === track)
        #expect(track.isMuted)
        #expect(engine.made == 1)
    }

    @Test("Without a microphone lost to a reconnect nothing is published")
    func nothingLost() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.restore()
        #expect(engine.steps.isEmpty)

        // A quick reconnect takes nothing down.
        try await keeper.setEnabled(true)
        try await keeper.setEnabled(false)
        try await keeper.restore()
        #expect(engine.steps == ["publish 1", "mute 1"])
    }

    @Test("An unmute that comes first publishes its own microphone, and the lost one stays away")
    func unmuteBeforeRestoring() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        try await keeper.setEnabled(false)
        #expect(engine.takeDown(for: keeper))

        async let unmute: Void = keeper.setEnabled(true)
        async let restore: Void = keeper.restore()
        try await unmute
        try await restore

        #expect(keeper.isEnabled)
        #expect(engine.steps.count { $0.hasPrefix("publish") } == 2, "the first of the call and one after the reconnect")
    }

    @Test("An unmute during the restoring waits for it and unmutes that track")
    func unmuteDuringRestoring() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        try await keeper.setEnabled(false)
        #expect(engine.takeDown(for: keeper))
        let gate = Gate()
        engine.publishGate = gate

        let restore = Task { try await keeper.restore() }
        try await waitUntil { engine.steps.last == "publish 1 muted" }
        let unmute = Task { try await keeper.setEnabled(true) }
        gate.open()
        try await restore.value
        try await unmute.value

        #expect(keeper.isEnabled)
        #expect(engine.steps == ["publish 1", "mute 1", "publish 1 muted", "unmute 1"])
    }

    @Test("A track that turns out unmuted is never published as a muted one")
    func lostTrackIsUnmuted() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        try await keeper.setEnabled(false)
        let track = try #require(engine.published)
        #expect(engine.takeDown(for: keeper))
        track.isMuted = false

        try await keeper.restore()

        #expect(engine.published == nil)
    }

    @Test("While LiveKit puts an unmuted microphone back it reads on, and a mute lands on that track")
    func muteInTheGap() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)

        let isLost = engine.takeDown(for: keeper)
        #expect(!isLost)
        #expect(keeper.isEnabled, "a hold in the gap must remember a microphone that was on")

        try await keeper.setEnabled(false)
        #expect(track.isMuted)
        #expect(!keeper.isEnabled)

        engine.putBack(track, for: keeper)
        #expect(!keeper.isEnabled, "published muted")
        #expect(engine.made == 1)
    }

    @Test("A mute that came before the word of the unpublish still lands")
    func muteBeforeTheWord() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)

        engine.published = nil
        try await keeper.setEnabled(false)
        #expect(!track.isMuted, "LiveKit has no publication to mute")
        _ = keeper.wasUnpublished(track, isConnected: true)

        try await waitUntil { track.isMuted }
    }

    @Test("An unmute in the gap doesn't publish a second microphone")
    func unmuteInTheGap() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)
        #expect(!engine.takeDown(for: keeper))

        try await keeper.setEnabled(false)
        try await keeper.setEnabled(true)
        engine.putBack(track, for: keeper)

        #expect(keeper.isEnabled)
        #expect(engine.made == 1)
    }

    @Test("Muted and unmuted in the gap, and left out by LiveKit: the same track is published in the end")
    func leftOutAfterAMuteAndAnUnmute() async throws {
        let keeper = engine.makeKeeper(returnTimeout: .milliseconds(20))
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)
        #expect(!engine.takeDown(for: keeper))
        try await keeper.setEnabled(false)
        try await keeper.setEnabled(true)

        try await waitUntil { engine.returnTimeouts == 1 }

        #expect(engine.published === track)
        #expect(!track.isMuted)
        #expect(keeper.isEnabled)
        #expect(engine.made == 1)
    }

    @Test("A slow return stays LiveKit's however long it takes: a tap makes no second microphone, and a mute reaches it")
    func lateReturn() async throws {
        let keeper = engine.makeKeeper(returnTimeout: .milliseconds(20))
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)
        #expect(!engine.takeDown(for: keeper))
        engine.inFlight = track

        try await Task.sleep(for: .milliseconds(200))
        #expect(keeper.isEnabled, "the control doesn't read off over a microphone that is about to be live")
        try await keeper.setEnabled(true)
        #expect(engine.made == 1)
        try await keeper.setEnabled(false)
        #expect(track.isMuted)

        engine.putBack(track, for: keeper)
        #expect(!keeper.isEnabled)
        #expect(engine.published === track)
        #expect(engine.steps == ["publish 1"])
    }

    @Test("A mute wins over an unmute queued before it")
    func muteOverAQueuedUnmute() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        try await keeper.setEnabled(false)
        let track = try #require(engine.published)
        #expect(engine.takeDown(for: keeper))
        let gate = Gate()
        engine.publishGate = gate

        let restore = Task { try await keeper.restore() }
        try await waitUntil { engine.steps.last == "publish 1 muted" }
        let unmute = Task { try await keeper.setEnabled(true) }
        try await Task.sleep(for: .milliseconds(20))
        let mute = Task { try await keeper.setEnabled(false) }
        try await Task.sleep(for: .milliseconds(20))
        gate.open()
        try await restore.value
        try await unmute.value
        try await mute.value

        #expect(track.isMuted)
        #expect(!engine.steps.contains("unmute 1"), "not even for a moment")
    }

    @Test("A microphone muted in the gap that LiveKit left out is said to be lost, and comes back muted")
    func leftOutAfterAMuteInTheGap() async throws {
        let keeper = engine.makeKeeper(returnTimeout: .milliseconds(20))
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)
        #expect(!engine.takeDown(for: keeper))
        try await keeper.setEnabled(false)

        try await waitUntil { engine.returnTimeouts == 1 }
        try await keeper.restore()

        #expect(engine.published === track)
        #expect(track.isMuted)
    }

    @Test("A microphone LiveKit never put back is put back by the keeper: the same one, so a late return is under the same mute")
    func neverPutBack() async throws {
        let keeper = engine.makeKeeper(returnTimeout: .milliseconds(20))
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)
        #expect(!engine.takeDown(for: keeper))

        try await waitUntil { engine.returnTimeouts == 1 }

        #expect(engine.published === track)
        #expect(keeper.isEnabled)
        #expect(engine.steps == ["publish 1", "publish 1 again"])
    }

    @Test("A publish that met LiveKit's own is tried once more")
    func neverPutBackAtFirst() async throws {
        let keeper = engine.makeKeeper(returnTimeout: .milliseconds(50))
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)
        #expect(!engine.takeDown(for: keeper))
        engine.publishError = CancellationError()

        try await waitUntil { engine.steps.last == "publish 1 again" }
        engine.publishError = nil
        #expect(keeper.isEnabled)
        try await waitUntil { engine.returnTimeouts == 1 }

        #expect(engine.published === track)
        #expect(keeper.isEnabled)
    }

    @Test("One that can't be put back reads off and is muted, so a late return isn't live behind the control")
    func neverPutBackAndRefused() async throws {
        let keeper = engine.makeKeeper(returnTimeout: .milliseconds(20))
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)
        #expect(!engine.takeDown(for: keeper))
        engine.publishError = CancellationError()

        try await waitUntil { engine.returnTimeouts == 1 }

        #expect(!keeper.isEnabled)
        #expect(track.isMuted)
        engine.publishError = nil
        try await keeper.setEnabled(true)
        #expect(keeper.isEnabled, "a tap publishes another")
        #expect(engine.published !== track)
        #expect(track.isMuted, "and the old one stays silent for good")
    }

    @Test("After a hard drop an unmuted microphone reads on, and the same one goes into the next connection unmuted")
    func hardDropUnmuted() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)
        engine.isConnected = false
        #expect(!engine.takeDown(for: keeper))
        #expect(keeper.isEnabled)

        keeper.connectionWillStart()
        engine.isConnected = true
        try await keeper.restore()
        engine.announcePublished(to: keeper)

        #expect(engine.published === track)
        #expect(keeper.isEnabled)
        #expect(engine.steps == ["publish 1", "publish 1 again"])
    }

    @Test("A mute before the next connection wins: the microphone goes into it muted")
    func muteBetweenConnections() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        engine.isConnected = false
        #expect(!engine.takeDown(for: keeper))

        try await keeper.setEnabled(false)
        #expect(!keeper.isEnabled)
        keeper.connectionWillStart()
        engine.isConnected = true
        try await keeper.restore()

        #expect(engine.published?.isMuted == true)
        #expect(engine.steps == ["publish 1", "publish 1 muted"])
    }

    @Test("A mute while it is published into the next connection doesn't wait for that")
    func muteDuringTheRejoinsPublish() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)
        engine.isConnected = false
        #expect(!engine.takeDown(for: keeper))
        keeper.connectionWillStart()
        engine.isConnected = true
        let gate = Gate()
        engine.publishGate = gate

        let restore = Task { try await keeper.restore() }
        try await waitUntil { engine.steps.last == "publish 1 again" }
        let mute = Task { try await keeper.setEnabled(false) }
        try await waitUntil { track.isMuted }
        #expect(engine.published == nil, "still on its way")
        gate.open()
        try await restore.value
        try await mute.value

        #expect(!keeper.isEnabled)
    }

    @Test("Muted before LiveKit heard a first sound of it, the rejoin's publish fails, and it goes in muted: the call goes on")
    func muteBeforeTheRejoinsFirstSound() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)
        engine.isConnected = false
        #expect(!engine.takeDown(for: keeper))
        keeper.connectionWillStart()
        engine.isConnected = true
        let gate = Gate()
        engine.publishGate = gate
        let restore = Task { try await keeper.restore() }
        try await waitUntil { engine.steps.last == "publish 1 again" }
        let mute = Task { try await keeper.setEnabled(false) }
        try await waitUntil { track.isMuted }

        engine.unmutedPublishError = CancellationError()
        gate.open()
        try await restore.value
        try await mute.value

        #expect(engine.published === track)
        #expect(!keeper.isEnabled)
    }

    @Test("A muted microphone stays muted through a hard drop, and an unmute before the next connection counts")
    func hardDropMuted() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        try await keeper.setEnabled(false)
        engine.isConnected = false
        #expect(engine.takeDown(for: keeper))
        #expect(!keeper.isEnabled)

        try await keeper.setEnabled(true)
        #expect(keeper.isEnabled)
        #expect(engine.made == 1)
        keeper.connectionWillStart()
        engine.isConnected = true
        try await keeper.restore()

        #expect(engine.published?.isMuted == false)
        #expect(engine.made == 1)
    }

    @Test("Held through a rejoin, the microphone comes back with the resume")
    func holdThroughARejoin() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        engine.isConnected = false
        #expect(!engine.takeDown(for: keeper))
        // The hold mutes, and the session asks for no restoring.
        try await keeper.setEnabled(false)
        keeper.connectionWillStart()
        engine.isConnected = true
        #expect(engine.published == nil)

        try await keeper.setEnabled(true)

        #expect(engine.published?.isMuted == false)
        #expect(engine.made == 1)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<5000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("condition not reached within the wait budget")
    }
}

/// A new microphone, from the tap to its publication.
@Suite(.timeLimit(.minutes(1)))
struct NativeCallNewMicrophoneTests {
    private let engine = FakeMicrophoneEngine()

    @Test("A mute while a new microphone is being published silences its track then, and neither waits for the publish")
    func muteDuringTheFirstPublish() async throws {
        let keeper = engine.makeKeeper()
        let gate = Gate()
        engine.publishGate = gate
        let unmute = Task { try await keeper.setEnabled(true) }
        try await waitUntil { engine.steps == ["publish 1"] }
        #expect(keeper.isEnabled, "a hold and a hang-up must find a microphone to mute")

        try await keeper.setEnabled(false)
        try await unmute.value
        let track = try #require(engine.lastMade)
        #expect(track.isMuted)
        #expect(engine.published == nil, "still on its way")
        #expect(!keeper.isEnabled)

        gate.open()
        try await waitUntil { engine.published === track }
        #expect(track.isMuted)
        #expect(!keeper.isEnabled)
    }

    @Test("A mute while the microphone is still being made: it is published muted, never open")
    func muteWhileItIsMade() async throws {
        let keeper = engine.makeKeeper()
        let gate = Gate()
        engine.makeGate = gate
        let unmute = Task { try await keeper.setEnabled(true) }
        try await waitUntil { engine.made == 1 }
        let mute = Task { try await keeper.setEnabled(false) }
        try await Task.sleep(for: .milliseconds(20))
        gate.open()
        try await unmute.value
        try await mute.value

        try await waitUntil { engine.published != nil }
        #expect(engine.steps.first == "publish 1 muted")
        #expect(!engine.steps.contains("publish 1"))
        #expect(!keeper.isEnabled)
    }

    @Test("Muted before LiveKit heard a first sound, the publish fails, and the same track is published muted")
    func muteBeforeTheFirstSound() async throws {
        let keeper = engine.makeKeeper()
        let gate = Gate()
        engine.publishGate = gate
        let unmute = Task { try await keeper.setEnabled(true) }
        try await waitUntil { engine.steps == ["publish 1"] }
        try await keeper.setEnabled(false)
        try await unmute.value

        engine.unmutedPublishError = CancellationError()
        gate.open()

        try await waitUntil { engine.published != nil }
        #expect(engine.published?.isMuted == true)
        #expect(engine.steps == ["publish 1", "publish 1 muted"])
        #expect(engine.made == 1)
    }

    @Test("Muted and unmuted during the first publish: the same microphone, on")
    func muteAndUnmuteDuringTheFirstPublish() async throws {
        let keeper = engine.makeKeeper()
        let gate = Gate()
        engine.publishGate = gate
        let first = Task { try await keeper.setEnabled(true) }
        try await waitUntil { engine.steps == ["publish 1"] }
        try await keeper.setEnabled(false)
        try await first.value
        let second = Task { try await keeper.setEnabled(true) }
        try await waitUntil { engine.lastMade?.isMuted == false }
        gate.open()
        try await second.value

        #expect(keeper.isEnabled)
        #expect(engine.made == 1)
    }

    @Test("Unmuted between two connections it is ours to publish, whatever LiveKit was putting back before")
    func unmuteBetweenConnectionsAfterAReturn() async throws {
        let keeper = engine.makeKeeper()
        try await keeper.setEnabled(true)
        let track = try #require(engine.published)
        // A full reconnect puts it back, and it is muted then.
        #expect(!engine.takeDown(for: keeper))
        engine.putBack(track, for: keeper)
        try await keeper.setEnabled(false)
        engine.isConnected = false
        #expect(engine.takeDown(for: keeper))

        try await keeper.setEnabled(true)
        engine.isConnected = true
        try await keeper.restore()

        #expect(engine.published === track)
        #expect(!track.isMuted)
    }

    @Test("A microphone that can't be published says so to whoever turned it on")
    func refused() async throws {
        let keeper = engine.makeKeeper()
        engine.publishError = CancellationError()

        await #expect(throws: CancellationError.self) { try await keeper.setEnabled(true) }

        #expect(!keeper.isEnabled)
        engine.publishError = nil
        try await keeper.setEnabled(true)
        #expect(keeper.isEnabled)
    }

    @Test("A call that starts muted publishes a muted microphone, once, and an unmute turns that one on")
    func startMuted() async throws {
        let keeper = engine.makeKeeper()

        try await keeper.startMuted()
        #expect(engine.steps == ["publish 1 muted"])
        #expect(engine.published?.isMuted == true)
        #expect(!keeper.isEnabled)
        try await keeper.startMuted()
        #expect(engine.made == 1)

        try await keeper.setEnabled(true)
        #expect(keeper.isEnabled)
        #expect(engine.made == 1)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<5000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("condition not reached within the wait budget")
    }
}

/// The engine's side of a microphone published muted.
@Suite(.timeLimit(.minutes(1)))
struct NativeCallMutedInputTests {
    @Test("The input stays out of the engine during a muted publish, whatever the call asks meanwhile, and comes in muted")
    func inputComesInMuted() async throws {
        let owner = NativeCallAudio.prepareForCallKit(media: .audio, scope: .group)
        defer { NativeCallAudio.releaseAfterCallKit(owner: owner) }
        NativeCallAudio.callKitDidActivate()
        AudioManager.shared.isMicrophoneMuted = false
        #expect(AudioManager.shared.engineAvailability.isInputAvailable)

        try await NativeCallAudio.startingInputMuted {
            #expect(!AudioManager.shared.engineAvailability.isInputAvailable)
            #expect(AudioManager.shared.engineAvailability.isOutputAvailable, "the call is still heard")
            NativeCallAudio.callKitDidActivate()
            #expect(!AudioManager.shared.engineAvailability.isInputAvailable)
        }

        #expect(AudioManager.shared.engineAvailability.isInputAvailable)
        #expect(AudioManager.shared.isMicrophoneMuted)
    }

    @Test("A failed publish and a call that parked its engine meanwhile leave the engine as the call wants it")
    func failedPublish() async throws {
        let owner = NativeCallAudio.prepareForCallKit(media: .audio, scope: .group)
        defer { NativeCallAudio.releaseAfterCallKit(owner: owner) }
        NativeCallAudio.callKitDidActivate()
        AudioManager.shared.isMicrophoneMuted = false

        await #expect(throws: CancellationError.self) {
            try await NativeCallAudio.startingInputMuted {
                NativeCallAudio.parkEngineForHangUp()
                throw CancellationError()
            }
        }

        #expect(!AudioManager.shared.engineAvailability.isInputAvailable)
        #expect(!AudioManager.shared.engineAvailability.isOutputAvailable)
        #expect(!AudioManager.shared.isMicrophoneMuted)
    }

    @Test("A call that took the audio during the publish keeps its own microphone")
    func anotherCallTookTheAudio() async throws {
        let owner = NativeCallAudio.prepareForCallKit(media: .audio, scope: .group)
        NativeCallAudio.callKitDidActivate()
        AudioManager.shared.isMicrophoneMuted = false
        var newOwner: NativeCallAudioOwner?

        try await NativeCallAudio.startingInputMuted {
            newOwner = NativeCallAudio.prepareForCallKit(media: .audio, scope: .group)
            #expect(AudioManager.shared.engineAvailability.isInputAvailable, "the other call doesn't wait for this publish")
        }

        #expect(!AudioManager.shared.isMicrophoneMuted)
        #expect(AudioManager.shared.engineAvailability.isInputAvailable)
        NativeCallAudio.releaseAfterCallKit(owner: owner)
        if let newOwner { NativeCallAudio.releaseAfterCallKit(owner: newOwner) }
    }
}

private final class FakeMicrophone {
    let number: Int
    var isMuted = false

    init(number: Int) {
        self.number = number
    }
}

/// LiveKit as the keeper meets it: a mute without a publication does nothing.
private final class FakeMicrophoneEngine {
    var published: FakeMicrophone?
    var isConnected = true
    var publishGate: Gate?
    var publishError: Error?
    /// A publish that waits for a first sound and gets none.
    var unmutedPublishError: Error?
    var makeGate: Gate?
    private(set) var lastMade: FakeMicrophone?
    /// LiveKit has begun to publish it.
    var inFlight: FakeMicrophone?
    private(set) var steps: [String] = []
    private(set) var made = 0
    private(set) var returnTimeouts = 0

    func makeKeeper(returnTimeout: Duration = .seconds(30)) -> NativeCallMicrophoneKeeper<FakeMicrophone> {
        NativeCallMicrophoneKeeper(engine: .init(isConnected: { [self] in isConnected },
                                                 isPublicationMuted: { [self] in published?.isMuted },
                                                 setPublished: { [self] enabled in
                                                     if let published {
                                                         steps.append("\(enabled ? "unmute" : "mute") \(published.number)")
                                                         published.isMuted = !enabled
                                                     }
                                                 },
                                                 makeTrack: { [self] in
                                                     made += 1
                                                     let track = FakeMicrophone(number: made)
                                                     lastMade = track
                                                     await makeGate?.wait()
                                                     return track
                                                 },
                                                 isMuted: { $0.isMuted },
                                                 setMuted: { track, isMuted in track.isMuted = isMuted },
                                                 isBeingPublished: { [self] in $0 === inFlight },
                                                 publish: { [self] track in
                                                     let isFirst = !steps.contains { $0.hasPrefix("publish \(track.number)") }
                                                     steps.append("publish \(track.number)\(isFirst ? "" : " again")")
                                                     await publishGate?.wait()
                                                     if let unmutedPublishError { throw unmutedPublishError }
                                                     if let publishError { throw publishError }
                                                     published = track
                                                 },
                                                 publishMuted: { [self] track in
                                                     steps.append("publish \(track.number) muted")
                                                     #expect(track.isMuted, "never published unmuted")
                                                     await publishGate?.wait()
                                                     if let publishError { throw publishError }
                                                     published = track
                                                 }),
                                   returnTimeout: returnTimeout,
                                   onReturnTimeout: { [self] in returnTimeouts += 1 })
    }

    /// A new connection's first step. Returns whether the microphone was muted.
    func takeDown(for keeper: NativeCallMicrophoneKeeper<FakeMicrophone>) -> Bool {
        guard let track = published else { return false }
        published = nil
        return keeper.wasUnpublished(track, isConnected: isConnected)
    }

    /// LiveKit's own second step, for an unmuted track.
    func putBack(_ track: FakeMicrophone, for keeper: NativeCallMicrophoneKeeper<FakeMicrophone>) {
        published = track
        inFlight = nil
        keeper.wasPublished(track)
    }

    func announcePublished(to keeper: NativeCallMicrophoneKeeper<FakeMicrophone>) {
        guard let published else { return }
        keeper.wasPublished(published)
    }
}

private final class Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
