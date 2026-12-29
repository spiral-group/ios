//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

/// Whether starting a call rings the room or joins its call, Rust's one rule, and the screens' buttons that say it.
@MainActor
struct SpiralCallRingVectorsTests {
    @Test
    func rustSaysWhetherAStartRings() throws {
        let vectors = try SpiralCallVectors("call-ring", sha256: "9c48df47d0162be5c9e27df3225c04993b585c4b2d253a7531ecc7b8a8e167cf")
        #expect(vectors.cases.count == 12)
        for vector in vectors.cases {
            let participants = vector["participants"].map { _ in vector.texts("participants") }
            let rings = spiralCallStartRings(isAnswer: vector.flag("is_answer"), participantUserIds: participants, ownUserId: vector.text("me"))
            #expect(rings == vector.flag("rings"), "\(vector.text("id"))")
        }
    }

    /// The room's header and details offer Join only while a tap would join: with one's own other device or one's
    /// assistant left in the call, the ordinary call buttons (operator 2026-12-22 «Подзвонити завжди»).
    @Test(arguments: [(["@me:spiral.md"], false),
                      (["@me:spiral.md", "@assistant-me:spiral.md"], false),
                      ([], false),
                      (["@me:spiral.md", "@olena:spiral.md"], true),
                      (["@assistant-olena:elsewhere.org"], true)])
    func theScreensOfferJoinOnlyWhereATapJoins(participants: [String], isJoin: Bool) {
        let roomInfo = RoomInfoProxyMock(.init(hasOngoingCall: true))
        roomInfo.hasRoomCall = true
        roomInfo.activeRoomCallParticipants = participants
        #expect(roomInfo.hasCallToJoin(ownUserID: "@me:spiral.md") == isJoin)
    }
}
