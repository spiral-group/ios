//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

/// The readers a call stands on, Rust's through the Swift binding: who is an agent (R1), languages (R2), the agent's
/// document (R3), track names and what plays (R4).
struct SpiralCallReadersVectorsTests {
    // MARK: - R1

    @Test
    func rustSaysWhoIsAnAgent() throws {
        try SpiralCallVectors("call-agents", sha256: "73b0a6950884b8ef04dd3be885c6dfaa8448d534650d6199ffcc11e6f3a6c2a3").run([
            ("isLocalAgent", 19, { spiralDiffers(spiralIsLocalAgent(userId: $0.text("user"), ownUserId: $0.text("me")), $0["ok"]) }),
            ("userOfIdentity", 18, { spiralDiffers(spiralCallUserOfIdentity(identity: $0.text("identity")), $0["user"]) }),
            ("callAgents", 13, { vector in
                let agents = spiralCallAgents(memberships: Self.memberships(vector),
                                              participants: vector.objects("participants").map {
                                                  SpiralCallParticipant(identity: $0.text("identity"),
                                                                        isLivekitAgent: $0.flag("is_livekit_agent"),
                                                                        agentState: $0.textOrNil("agent_state"),
                                                                        isSpeaking: false)
                                              },
                                              ownUserId: vector.text("me"))
                return spiralDiffers(agents, vector["agents"])
            })
        ])
    }

    /// The app's own names for the rule, one answer everywhere.
    @Test
    func theAppsAgentRuleIsRusts() {
        #expect(NativeCallConfiguration.isAgent("@Assistant-Alice:Spiral.md", ownUserID: "@alice:spiral.md"))
        #expect(!NativeCallConfiguration.isAgent("@assistant-alice:elsewhere.org", ownUserID: "@alice:spiral.md"))
    }

    // MARK: - R2

    @Test
    func rustPicksTheLanguages() throws {
        func closest(_ vector: SpiralVectorObject) -> String? {
            spiralDiffers(spiralLanguageClosest(identifier: vector.text("identifier"), catalog: vector.texts("catalog")), vector["out"])
        }
        try SpiralCallVectors("voice-language", sha256: "a5ee508e22b5293c2add4166ef732daa716ac896b57761e070cad19cef681bf2").run([
            ("parse", 9, { spiralDiffers(spiralVoiceLanguagesParse(body: $0.text("body")).map { $0.map { [$0.code, $0.displayName] } }, $0["out"]) }),
            ("closest", 14, closest),
            ("closestLikely", 17, closest),
            ("legacy", 10, closest),
            ("suggested", 7, { vector in
                let codes = SuggestedLanguages.codes(selected: vector.textOrNil("selected"), preferred: vector.texts("preferred"),
                                                     keyboards: vector.texts("keyboards"), catalog: vector.texts("catalog"), limit: Int(vector.time("limit")))
                return spiralDiffers(codes, vector["out"])
            }),
            ("resolved", 9, { vector in
                let code = spiralLanguageResolved(chosen: vector.textOrNil("chosen"), appLanguage: vector.text("app"),
                                                  deviceLanguages: vector.texts("device"), catalog: vector.texts("catalog"))
                return spiralDiffers(code, vector["out"])
            }),
            ("memberLanguages", 9, { vector in
                // Both ways: an absent user is a language nobody published.
                let languages = spiralCallMemberLanguages(memberships: Self.memberships(vector), ownIdentity: vector.text("own_identity"))
                return languages == vector["out"] as? [String: String] ? nil : "\(languages)"
            }),
            ("sameSpoken", 7, { spiralDiffers(spiralLanguageIsSameSpoken(a: $0.text("a"), b: $0.text("b")), $0["out"]) }),
            ("base", 7, { spiralDiffers(spiralLanguageBase(identifier: $0.text("identifier")), $0["out"]) })
        ])
    }

    // MARK: - R3

    @Test
    func rustReadsTheAgentsDocument() throws {
        func run(_ vector: SpiralVectorObject) -> String? {
            spiralDiffers(spiralAgentStateParse(raw: vector.text("raw")).map(Self.fields), vector["expect"])
        }
        try SpiralCallVectors("agent-state", sha256: "9f8e012cbdb3128d40e23d362ec88b13184872b4e574b98d301e690ac7d02c12").run([
            ("valid", 15, run), ("fields", 12, run), ("translation", 13, run), ("derived", 7, run), ("reasons", 13, run), ("forward", 5, run), ("backend", 3, run)
        ])
        #expect(spiralAgentStateAttribute() == "spiral.agent.state")
    }

    /// The documents our previews and tests make are ones a runtime could publish: Rust reads back what was asked for.
    @Test
    func aMadeUpDocumentReadsBack() {
        let state = SpiralAgentState.make(translation: .producing("uk", speakers: ["@bob:h"], owner: "@me:h"),
                                          recording: true, summaryArmed: true, conversation: true,
                                          lifecycle: .leaving, leavingReason: .ownerLeft, callGate: .waiting)
        #expect(state.lifecycle == .leaving && state.leavingReason == .ownerLeft && state.callGate == .waiting)
        #expect(state.isRecording && state.holdsRecording && state.isSummaryArmed && state.isConversationActive)
        #expect(state.translation.languages == ["uk"] && state.translation.producedLanguages == ["uk"])
        #expect(state.translation.lanes == [.init(speaker: "@bob:h", language: "uk")] && state.translation.owner == "@me:h")
    }

    // MARK: - R4

    @Test
    func rustSaysWhatATrackIsAndWhetherItPlays() throws {
        try SpiralCallVectors("call-tracks", sha256: "2efe452a1c89ebb19c2906bdeb150abad67c567f1ea704a112e6392b2bcde013").run([
            ("name", 14, { vector in
                let name = spiralCallTrackName(name: vector.text("track"))
                let got: [String: Any?] = ["is_translation": name.isTranslation, "is_reserved": name.isReserved, "language": name.language, "speaker": name.speaker]
                return spiralDiffers(got, vector.fields.filter { got.keys.contains($0.key) })
            }),
            ("audio", 39, { vector in
                let verdict = try spiralCallAudioTrack(name: vector.text("track"),
                                                       isScreenShareAudio: vector.flag("screen_share_audio"),
                                                       publisher: vector["publisher"].map { _ in try Self.publisher(vector.object("publisher")) },
                                                       channel: vector.textOrNil("channel"),
                                                       ownUserId: vector.text("me"),
                                                       isCallEncrypted: vector.flag("call_encrypted"),
                                                       isTrackEncrypted: vector.flag("track_encrypted", default: true))
                return spiralDiffers("\(verdict)", vector["out"])
            }),
            ("channel", 8, { vector in
                try spiralDiffers(spiralCallListeningChannel(choice: vector.textOrNil("choice"), participants: vector.objects("translations").map(Self.publisher)), vector["out"])
            }),
            ("media", 4, { spiralDiffers(spiralCallMediaIsUnencrypted(isCallEncrypted: $0.flag("call_encrypted"), isTrackEncrypted: $0.flag("track_encrypted")), $0["out"]) })
        ])
    }

    // MARK: - Helpers

    private static func memberships(_ vector: SpiralVectorObject) -> [MatrixRtcMembership] {
        vector.objects("memberships").map {
            MatrixRtcMembership(userId: $0.text("user_id"), deviceId: "", identity: $0.text("identity"), language: $0.textOrNil("language"))
        }
    }

    /// The live participant whose document says the translation the case gives.
    private static func publisher(_ translation: SpiralVectorObject) throws -> SpiralCallParticipant {
        let state = SpiralAgentState.make(translation: .make(isActive: translation.flag("active"),
                                                             style: .simultaneous,
                                                             source: .override,
                                                             forLanguage: translation.textOrNil("for_language"),
                                                             lanes: translation.rows("lanes").map { .init(speaker: $0[0] ?? "", language: $0[1] ?? "") }))
        return SpiralCallParticipant(identity: "@assistant-x:h:A", isLivekitAgent: true, agentState: state.rawDocument, isSpeaking: false)
    }

    private static func fields(_ state: SpiralAgentState) -> [String: Any?] {
        let translation = state.translation
        let source: String? = switch translation.source {
        case .override: "override"
        case .roomTool: "room_tool"
        case nil: nil
        }
        let fields: [String: Any?] = ["active": translation.isActive,
                                      "style": translation.style.map { "\($0)" },
                                      "source": source,
                                      "for_language": translation.forLanguage,
                                      "pocket": translation.pocket,
                                      "owner": translation.owner,
                                      "lanes": translation.lanes.map { [$0.speaker, $0.language] },
                                      "stopped": translation.stoppedReason?.wire,
                                      "languages": translation.languages,
                                      "produced": translation.producedLanguages,
                                      "standby": translation.isStandby,
                                      "limit": translation.isStoppedByLimit]
        return ["lifecycle": "\(state.lifecycle)",
                "leaving_reason": state.leavingReason?.wire,
                "mode_epoch": state.modeEpoch,
                "call": state.callGate.map { "\($0)" },
                "recording": state.isRecording,
                "holds_recording": state.holdsRecording,
                "summary": state.isSummaryArmed,
                "conversation": state.isConversationActive,
                "translation": fields]
    }
}
