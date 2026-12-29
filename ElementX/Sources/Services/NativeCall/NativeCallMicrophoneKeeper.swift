//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation

// AGENT-PLATFORM (1.0.5): our microphone through a full reconnect.

/// Every change of our microphone, one at a time in order, and what becomes of it when LiveKit builds a new connection.
///
/// A full reconnect takes our publications down and puts back only the unmuted ones (client-sdk-swift 2.21.0,
/// `LocalParticipant.republishAllTracks`), past its own publish queue. Two things follow:
/// - a muted microphone has no track any more, so an assistant that counts people by it counts one less. The track is
///   kept here, still muted, and `restore` publishes that same one;
/// - an unmuted one is out of reach until it is back, which can take over ten seconds: with no publication LiveKit's mute
///   does nothing, and its unmute publishes a second microphone, which a later mute may miss. So until it is published,
///   or the connection ends, every change is made on that track, and no other microphone is made beside it.
///
/// After a hard drop LiveKit puts nothing back: `restore` publishes the same track into the new connection, muted or not
/// as it was last asked, and until then it is muted and unmuted here.
///
/// A new microphone is made here rather than by LiveKit's `setMicrophone`, which keeps the track to itself until it is
/// published and live: a mute in between then waited while the sound went out.
///
/// Whenever the microphone reads off, no track of it that is or may be published is unmuted.
@MainActor
final class NativeCallMicrophoneKeeper<Track: AnyObject> {
    struct Engine {
        var isConnected: @MainActor () -> Bool
        /// Whether every publication of our microphone is muted; nil when there is none.
        var isPublicationMuted: @MainActor () -> Bool?
        /// Mutes every publication there is, or unmutes the one there is.
        var setPublished: @MainActor (Bool) async throws -> Void
        /// A microphone as LiveKit's own `setMicrophone` makes it.
        var makeTrack: @MainActor () async -> Track
        var isMuted: @MainActor (Track) -> Bool
        /// Mutes or unmutes a track, published or not.
        var setMuted: @MainActor (Track, Bool) async throws -> Void
        /// A publish of the track has begun and has neither landed nor failed.
        var isBeingPublished: @MainActor (Track) -> Bool
        var publish: @MainActor (Track) async throws -> Void
        /// Publishes a track that is muted already, its capture starting muted. Waits for no first sound.
        var publishMuted: @MainActor (Track) async throws -> Void
    }

    private let engine: Engine
    /// How long before a look at what became of a microphone LiveKit is putting back.
    private let returnTimeout: Duration
    /// The microphone LiveKit didn't put back has been seen to.
    private let onReturnTimeout: @MainActor () -> Void

    /// The last thing asked of the microphone: a mute it had no publication to land on still counts.
    private var isWanted = false
    /// Moves on every mute: an unmute asked for before it does nothing any more.
    private var muteCount = 0
    /// The muted microphone a new connection left behind: LiveKit leaves a muted one out, so nobody else publishes it.
    private var lost: Track?
    /// The microphone that is on its way back, by LiveKit or by us.
    private var returning: Track?
    /// A new microphone while its publish is under way.
    private var building: Track?
    /// It is published muted: its engine is muted when that ends, so an unmute waits for it.
    private var isBuiltMuted = false
    /// The unmutes that wait for it.
    private var buildWaiters: [CheckedContinuation<Void, Error>] = []
    /// LiveKit puts it back: a full reconnect. Otherwise it waits for the next connection and `restore`.
    private var isLiveKitReturningIt = false
    @CancellableTask private var returnTimeoutTask: Task<Void, Never>?
    private var lastChange: Task<Void, Never>?

    /// LiveKit gives each of its steps 10 s, so the look comes between two of them.
    init(engine: Engine, returnTimeout: Duration = .seconds(12), onReturnTimeout: @escaping @MainActor () -> Void) {
        self.engine = engine
        self.returnTimeout = returnTimeout
        self.onReturnTimeout = onReturnTimeout
    }

    /// On, or on its way back unmuted: the control and a hold must not take the gap for a mute.
    var isEnabled: Bool {
        if let isPublicationMuted = engine.isPublicationMuted() {
            return !isPublicationMuted
        }
        return (returning ?? building).map { !engine.isMuted($0) } ?? false
    }

    func setEnabled(_ enabled: Bool) async throws {
        let wasWanted = isWanted
        isWanted = enabled
        if !enabled { muteCount += 1 }
        let muteCountAtRequest = muteCount
        do {
            if !enabled {
                // The unmutes before it give way, whatever they wait for.
                wakeBuildWaiters(with: .success(()))
                // Not behind the queue: a publish under way there would carry sound meanwhile.
                if let track = returning ?? building {
                    let step = enqueue { [self] in
                        guard muteCount == muteCountAtRequest else { return }
                        try await mute()
                    }
                    try await engine.setMuted(track, true)
                    // It lands muted. The step still takes its turn, but nothing is left to wait for.
                    if engine.isPublicationMuted() ?? true { return }
                    try await step.value
                    return
                }
            }
            try await inOrder { [self] in
                guard muteCount == muteCountAtRequest else { return }
                guard enabled else { return try await mute() }
                if engine.isPublicationMuted() == nil, let returning {
                    try await engine.setMuted(returning, false)
                    if !isLiveKitReturningIt, engine.isConnected() { try await engine.publish(returning) }
                    return
                }
                if let lost, !engine.isConnected() {
                    // Turned on between two connections: it goes into the next one unmuted.
                    try await engine.setMuted(lost, false)
                    returning = lost
                    isLiveKitReturningIt = false
                    self.lost = nil
                    return
                }
                if let building {
                    // Muted a moment ago, while it was being published.
                    if !isBuiltMuted { try await engine.setMuted(building, false) }
                    try await waitForBuild()
                    guard muteCount == muteCountAtRequest else { return }
                }
                if engine.isPublicationMuted() != nil {
                    try await engine.setPublished(true)
                } else {
                    try await build(isMuted: false, muteCountAtRequest: muteCountAtRequest)
                }
                // A new microphone took the lost one's place.
                lost = nil
            }
        } catch {
            if isWanted == enabled { isWanted = wasWanted }
            throw error
        }
    }

    /// A mute whose turn has come: what is published, and what is on its way.
    private func mute() async throws {
        if engine.isPublicationMuted() == nil, let track = returning ?? building {
            try await engine.setMuted(track, true)
        } else {
            try await engine.setPublished(false)
        }
    }

    /// A call whose microphone was muted before there was one: publishes a muted one, silent from its first frame.
    func startMuted() async throws {
        try await inOrder { [self] in
            guard engine.isPublicationMuted() == nil, building == nil, returning == nil, lost == nil else { return }
            try await build(isMuted: true, muteCountAtRequest: muteCount)
        }
    }

    /// Makes a microphone, starts publishing it and waits, for as long as nobody mutes it: the publish then goes on alone.
    private func build(isMuted: Bool, muteCountAtRequest: Int) async throws {
        let track = await engine.makeTrack()
        // Muted while it was made: published all the same, an assistant counts people by it.
        if isMuted || muteCount != muteCountAtRequest { try await engine.setMuted(track, true) }
        publishBuilt(track)
        guard isMuted || muteCount == muteCountAtRequest else { return }
        try await waitForBuild()
    }

    private func publishBuilt(_ track: Track) {
        building = track
        isBuiltMuted = engine.isMuted(track)
        Task {
            var failure: Error?
            do {
                try await isBuiltMuted ? engine.publishMuted(track) : engine.publish(track)
            } catch {
                failure = error
            }
            if failure != nil, !isBuiltMuted, engine.isMuted(track), engine.isConnected() {
                // LiveKit's publish waits for a first sound, and the mute silenced that too.
                isBuiltMuted = true
                do {
                    try await engine.publishMuted(track)
                    failure = nil
                } catch {
                    failure = error
                }
            }
            if let failure, engine.isMuted(track), engine.isPublicationMuted() == nil {
                MXLog.warning("Couldn't publish the muted microphone: \(failure)")
                lost = track
            }
            building = nil
            wakeBuildWaiters(with: failure.map { .failure($0) } ?? .success(()))
        }
    }

    private func waitForBuild() async throws {
        guard building != nil else { return }
        try await withCheckedThrowingContinuation { buildWaiters.append($0) }
    }

    private func wakeBuildWaiters(with result: Result<Void, Error>) {
        let waiters = buildWaiters
        buildWaiters = []
        waiters.forEach { $0.resume(with: result) }
    }

    /// Publishes the microphone a new connection left behind, muted or not as it is. Does nothing when there is none,
    /// LiveKit is putting it back, or another is there: an unmute that went first has published its own, one that comes
    /// later waits for this.
    func restore() async throws {
        try await inOrder { [self] in
            guard engine.isPublicationMuted() == nil, building == nil else { return }
            if let returning, !isLiveKitReturningIt {
                guard engine.isMuted(returning) else {
                    // Still `returning` meanwhile: a mute reaches it at once.
                    do {
                        try await engine.publish(returning)
                        return
                    } catch where engine.isMuted(returning) && engine.isConnected() {
                        // LiveKit's publish waits for a first sound, and the mute silenced that too: it goes in muted.
                    }
                    lost = returning
                    stopWaitingForReturn()
                    return try await publishLost()
                }
                lost = returning
                stopWaitingForReturn()
            }
            try await publishLost()
        }
    }

    private func publishLost() async throws {
        guard let lost, returning == nil else { return }
        // Published as it is, so muted has to be the truth here and now.
        guard engine.isMuted(lost) else {
            self.lost = nil
            return
        }
        try await engine.publishMuted(lost)
        // Another reconnect may have taken it down again already.
        if engine.isPublicationMuted() != nil { self.lost = nil }
    }

    /// LiveKit took our microphone's publication down. While connected that is a full reconnect putting the tracks
    /// back; otherwise the connection is going. True when it was muted: nobody will put it back but `restore`.
    func wasUnpublished(_ track: Track, isConnected: Bool) -> Bool {
        if engine.isMuted(track) {
            // A newer microphone is there already: an unmute published it before this word came.
            guard engine.isPublicationMuted() == nil else { return false }
            lost = track
            return true
        }
        returning = track
        isLiveKitReturningIt = isConnected
        if isConnected { waitForReturn() }
        if !isWanted {
            // Muted between LiveKit's unpublish and this word of it.
            Task { try? await engine.setMuted(track, true) }
        }
        return false
    }

    /// Our microphone is published.
    func wasPublished(_ track: Track) {
        lost = nil
        if returning === track { stopWaitingForReturn() }
        guard !isWanted, !engine.isMuted(track) else { return }
        Task { try? await engine.setMuted(track, true) }
    }

    /// A new connection starts: LiveKit puts nothing back into it, `restore` does.
    func connectionWillStart() {
        returnTimeoutTask = nil
        isLiveKitReturningIt = false
    }

    /// The call is over.
    func connectionEnded() {
        stopWaitingForReturn()
    }

    private func waitForReturn(isRetry: Bool = false) {
        let delay = isRetry ? min(returnTimeout, .seconds(1)) : returnTimeout
        returnTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.lookAtTheReturn(isRetry: isRetry)
        }
    }

    /// It still isn't back. LiveKit is slow with it, and it stays LiveKit's; or LiveKit failed, left it out because it
    /// was muted at that moment, or hasn't come to it yet. Then the same track is published here, and LiveKit, coming to
    /// it after that, finds it published and leaves it.
    private func lookAtTheReturn(isRetry: Bool) async {
        guard let track = returning else { return }
        if engine.isBeingPublished(track) {
            waitForReturn()
            return
        }
        do {
            try await inOrder { [self] in
                guard returning === track, engine.isPublicationMuted() == nil else { return }
                if engine.isMuted(track) {
                    lost = track
                    stopWaitingForReturn()
                } else {
                    try await engine.publish(track)
                }
            }
        } catch where !isRetry && returning === track {
            // LiveKit came to it at the same moment: two publishes of one track cancel each other.
            waitForReturn(isRetry: true)
            return
        } catch {
            MXLog.warning("Couldn't put the microphone back after a reconnect; it is off: \(error)")
            isWanted = false
            try? await engine.setMuted(track, true)
            if returning === track {
                lost = track
                stopWaitingForReturn()
            }
        }
        onReturnTimeout()
    }

    private func stopWaitingForReturn() {
        returning = nil
        returnTimeoutTask = nil
    }

    private func inOrder(_ work: @escaping @MainActor () async throws -> Void) async throws {
        try await enqueue(work).value
    }

    private func enqueue(_ work: @escaping @MainActor () async throws -> Void) -> Task<Void, Error> {
        let previous = lastChange
        let change = Task { @MainActor in
            await previous?.value
            try await work()
        }
        lastChange = Task { _ = try? await change.value }
        return change
    }
}
