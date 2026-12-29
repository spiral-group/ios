//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
@testable import Spiral
import Testing

/// AGENT-PLATFORM (Brief 0066; 1.0.5, SDK spiral.10): Rust names every track's gain (`call-listening-vectors.json`, area
/// `gain`); the controller writes exactly those, once per track object.
@MainActor
struct NativeCallTrackGainsTests {
    @Test
    func theGainsAreWrittenAtOnceAndOnlyWhenTheyChange() {
        let media = FakeMedia()
        media.land("MIC_BOB")
        media.land("MIC_CAROL")
        media.land("LANE_BOB")
        let controller = NativeCallTrackGainController(media: media)

        controller.setGains(["MIC_BOB": 0.15, "MIC_CAROL": 1, "LANE_BOB": 1])
        #expect(media.volumes == ["MIC_BOB": 0.15, "MIC_CAROL": 1, "LANE_BOB": 1])

        let writes = media.writes
        controller.mediaDidChange()
        controller.setGains(["MIC_BOB": 0.15, "MIC_CAROL": 1, "LANE_BOB": 1])
        #expect(media.writes == writes, "unchanged gains are not rewritten")

        controller.setGains(["MIC_BOB": 1, "MIC_CAROL": 1, "LANE_BOB": 0])
        #expect(media.volumes == ["MIC_BOB": 1, "MIC_CAROL": 1, "LANE_BOB": 0])
    }

    /// LiveKit makes a new object for a resubscribed publication and can hand it a receiver left at another track's
    /// volume: the same SID and gain are written again, in one media change or over two.
    @Test
    func aNewTrackObjectIsWrittenAgainWhateverItsPredecessorHad() {
        let media = FakeMedia()
        media.land("MIC_BOB")
        let controller = NativeCallTrackGainController(media: media)
        controller.setGains(["MIC_BOB": 1])

        media.land("MIC_BOB")
        media.volumes["MIC_BOB"] = 0.15
        controller.mediaDidChange()
        #expect(media.volumes["MIC_BOB"] == 1)

        media.audio = []
        controller.mediaDidChange()
        media.land("MIC_BOB")
        media.volumes["MIC_BOB"] = 0
        controller.mediaDidChange()
        #expect(media.volumes["MIC_BOB"] == 1)
    }

    /// A track newer than the look has no gain yet: nothing is guessed for it, and the look its arrival causes names one.
    @Test
    func aTrackTheLookHasntSeenIsLeftUntilItsGainComes() {
        let media = FakeMedia()
        let controller = NativeCallTrackGainController(media: media)
        controller.setGains([:])

        media.land("LANE_BOB")
        controller.mediaDidChange()
        #expect(media.volumes.isEmpty)

        controller.setGains(["LANE_BOB": 1])
        #expect(media.volumes == ["LANE_BOB": 1])
    }

    /// A gain is logged by the track's SID alone, at any level: a lane's name carries its speaker and language.
    @Test
    func aGainIsLoggedByItsTrackAlone() async throws {
        let media = FakeMedia()
        media.land("MIC_SPEAKER")
        let controller = NativeCallTrackGainController(media: media)

        let log = try await LogCapture.text(level: .trace) {
            controller.setGains(["MIC_SPEAKER": 0.15])
        }

        #expect(log.contains("Call audio: track MIC_SPEAKER has gain 0.15"))
    }

    // MARK: - Helpers

    private final class FakeMedia: NativeCallRemoteAudioMedia {
        private final class Track { }

        var audio: [NativeCallRemoteAudio] = []
        var volumes: [String: Float] = [:]
        var writes = 0

        /// A publication's track object lands, in place of the one it had.
        func land(_ sid: String) {
            audio.removeAll { $0.sid == sid }
            audio.append(NativeCallRemoteAudio(sid: sid, track: Track()) { [weak self] in
                self?.volumes[sid] = $0
                self?.writes += 1
            })
        }

        func remoteAudio() -> [NativeCallRemoteAudio] {
            audio
        }
    }
}
