//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0075 D7; 1.0.5, SDK spiral.10): how loud each remote audio track plays on this
// device. Rust's look at the call names a gain for every one of them (`spiral_call_listening`'s `track_gains`): in full,
// quiet under a translation this device hears, or silent for a track it doesn't play. The app writes exactly that and
// decides nothing. Nothing here touches subscriptions, and nothing reaches the server: LiveKit's per-track playout gain
// (`RemoteAudioTrack.volume`) is the whole mechanism.
//
// Two layers so the writing can be pinned without an audio engine: `NativeCallTrackGainController` writes the gains to
// an abstract `NativeCallRemoteAudioMedia`; `LiveKitRemoteAudio` is the one LiveKit adapter.

import Foundation
import LiveKit

/// One remote audio track object as the controller sees it: subscribed and started.
struct NativeCallRemoteAudio {
    let sid: String
    /// The media engine's own object: LiveKit makes a new one for every subscription of the same publication.
    let track: AnyObject
    let setVolume: (Float) -> Void
}

/// What the controller needs from a room: every remote audio track there is now. Kept tiny so a test can hand it a list.
@MainActor
protocol NativeCallRemoteAudioMedia: AnyObject {
    func remoteAudio() -> [NativeCallRemoteAudio]
}

/// The room-side controller. Main-actor like the transport that owns it.
@MainActor
final class NativeCallTrackGainController {
    private let media: NativeCallRemoteAudioMedia
    private var gains: [String: Float] = [:]
    /// The last gain written, by SID, and to which track object: a no-op is skipped, and a new object is written again
    /// whatever its predecessor had, since LiveKit can hand it the receiver of an earlier track with the volume that one
    /// was left at.
    private var written: [String: Written] = [:]

    private struct Written {
        weak var track: AnyObject?
        let gain: Float
    }

    init(media: NativeCallRemoteAudioMedia) {
        self.media = media
    }

    func setGains(_ gains: [String: Float]) {
        self.gains = gains
        write()
    }

    /// Any remote audio landed or left. Idempotent: a duplicate callback changes nothing.
    func mediaDidChange() {
        write()
    }

    /// Writes each track the gain the look named for it. A track newer than the look has none yet: the look its
    /// arrival causes names it.
    private func write() {
        let tracks = media.remoteAudio()
        written = written.filter { sid, _ in tracks.contains { $0.sid == sid } }

        for audio in tracks {
            guard let gain = gains[audio.sid] else { continue }
            if let last = written[audio.sid], last.track === audio.track, last.gain == gain { continue }
            audio.setVolume(gain)
            written[audio.sid] = Written(track: audio.track, gain: gain)
            // Never whose track: a lane's name carries its speaker and language.
            MXLog.info("Call audio: track \(audio.sid) has gain \(gain)")
        }
    }
}

/// The LiveKit adapter: publications → `NativeCallRemoteAudio`.
@MainActor
final class LiveKitRemoteAudio: NativeCallRemoteAudioMedia {
    private let room: Room

    init(room: Room) {
        self.room = room
    }

    func remoteAudio() -> [NativeCallRemoteAudio] {
        room.remoteParticipants.values.flatMap { participant in
            participant.trackPublications.values.compactMap { publication in
                guard publication.kind == .audio, let track = publication.track as? RemoteAudioTrack else { return nil }
                return NativeCallRemoteAudio(sid: publication.sid.stringValue, track: track) { track.volume = Double($0) }
            }
        }
    }
}
