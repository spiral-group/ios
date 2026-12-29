//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

// AGENT-PLATFORM (Brief 0063 closeout): the one wording layer over the
// presentation. Pins the ORDER of the sheet head, and that every row
// phrases the SHOWN register — never REST's.

struct NativeCallAgentStatusCopyTests {
    private let agentMxid = "@assistant-alice:spiral.md"
    private let ownMxid = "@alice:spiral.md"

    private func participant(_ mxid: String, role: NativeCallParticipant.Role, isLocal: Bool = false) -> NativeCallParticipant {
        NativeCallParticipant(id: "\(mxid):DEVICE",
                              userID: mxid,
                              role: role,
                              mediaState: .connected,
                              isSpeaking: false,
                              isAudioEnabled: true,
                              isLocal: isLocal)
    }

    private func agent(document: SpiralAgentState? = nil,
                       session: NativeAgentCenterFixture.Session? = nil,
                       recordingTap: Bool? = nil) -> NativeCallAgentPresentation.Agent {
        let participants = [participant(ownMxid, role: .human, isLocal: true), participant(agentMxid, role: .agent)]
        let callAgents = NativeCallAgents.make(participants: participants, documents: document.map { [agentMxid: $0] } ?? [:])
        var rest = NativeCallScreen_Previews.agentCenter(ofSessions: session.map { [$0] } ?? [])
        if let recordingTap {
            rest.overrides = [agentMxid: .init(languages: nil, recording: recordingTap, summary: nil, conversation: nil, isLeaving: false)]
        }
        let presentation = NativeCallAgentPresentation.derive(live: .init(callAgents: callAgents, ownUserID: ownMxid), rest: rest)
        return presentation.agents[0]
    }

    private func session(recording: Bool = false, summary: Bool = false, isEnding: Bool = false) -> NativeAgentCenterFixture.Session {
        var session = NativeCallScreen_Previews.session("session-1", of: agentMxid, isRecording: recording)
        session.summary.isEnabled = summary
        session.state = isEnding ? "ending" : "active"
        return session
    }

    // MARK: - Head

    private func head(_ agent: NativeCallAgentPresentation.Agent) -> String {
        NativeCallAgentStatusCopy.headStatus(agent, ownUserID: ownMxid, profiles: [:], catalog: [])
    }

    @Test
    func theHeadOrdersLeavingOverTranslationOverTalkingOverRecordingOverSummaryOverReady() {
        #expect(head(agent(document: .make(languages: ["en"], recording: true, lifecycle: .leaving)))
            == UntranslatedL10n.screenNativeCallAgentCenterLeaving)
        #expect(head(agent(document: .make(languages: ["en"], recording: true)))
            == UntranslatedL10n.screenNativeCallAgentCenterTranslationOn(NativeCallAgentStatusCopy.languageName("en")))
        #expect(head(agent(document: .make(languages: ["en"], conversation: true)))
            == UntranslatedL10n.screenNativeCallAgentCenterTranslationOn(NativeCallAgentStatusCopy.languageName("en")))
        #expect(head(agent(document: .make(recording: true, conversation: true)))
            == UntranslatedL10n.screenNativeCallAgentCenterTalking)
        #expect(head(agent(document: .make(recording: true, summaryArmed: true)))
            == UntranslatedL10n.screenNativeCallAgentCenterRecordingLive)
        #expect(head(agent(document: .make(summaryArmed: true)))
            == UntranslatedL10n.screenNativeCallAgentCenterSummaryOn)
        #expect(head(agent()) == UntranslatedL10n.screenNativeCallAgentBlockIdle)
    }

    /// The head phrases WHO its lanes carry — only your voice is
    /// "you into Russian", never "everyone" (operator, 2026-09-04).
    @Test
    func theHeadNamesWhoTheLanesCarry() {
        let me = agent(document: .make(languages: ["ru"], speakers: [ownMxid]))
        #expect(head(me) == UntranslatedL10n.screenNativeCallAgentCenterTranslationOn(UntranslatedL10n.screenNativeCallAgentCenterBoothYou(NativeCallAgentStatusCopy.languageName("ru"))))
    }

    /// The user's locale names the language; the tenant catalog's English
    /// label is only the fallback ("вас на Russian" in a Russian UI).
    @Test
    func languagesAreNamedByTheLocaleNotTheCatalog() {
        let catalog: [SpiralCatalogLanguage] = [.init(code: "ru", displayName: "Russian"), .init(code: "zz", displayName: "Zed")]
        #expect(NativeCallAgentStatusCopy.languageName("ru", catalog: catalog) == Locale.current.localizedString(forLanguageCode: "ru"))
        #expect(NativeCallAgentStatusCopy.languageName("zz", catalog: catalog) == (Locale.current.localizedString(forLanguageCode: "zz") ?? "Zed"))
    }

    /// REST's flags alone word nothing on the head — the split-screen bug.
    @Test
    func theHeadIgnoresRestFlagsWithoutADocumentOrAWrite() {
        #expect(head(agent(session: session(recording: true, summary: true))) == UntranslatedL10n.screenNativeCallAgentBlockIdle)
        #expect(head(agent(session: session(isEnding: true))) == UntranslatedL10n.screenNativeCallAgentBlockIdle)
    }

    /// «Recording» is what the document says, as REC beside it: one's own tap, on or off, waits for the recorder.
    @Test
    func theHeadSaysRecordingByTheDocumentNotByOnesOwnTap() {
        #expect(head(agent(document: .make(), recordingTap: true)) == UntranslatedL10n.screenNativeCallAgentBlockIdle)
        #expect(head(agent(document: .make(recording: true), recordingTap: false)) == UntranslatedL10n.screenNativeCallAgentCenterRecordingLive)
    }

    /// The speakers its lanes carry, by profile name, MXID rule as the fallback; a lane language at a time.
    @Test
    func theLanesPhraseNamesItsSpeakersPerLanguage() {
        let catalog: [SpiralCatalogLanguage] = [.init(code: "en", displayName: "English")]
        let others = agent(document: .make(languages: ["en"], speakers: ["@marta:spiral.md"]))
        #expect(NativeCallAgentStatusCopy.lanesPhrase(others,
                                                      ownUserID: ownMxid,
                                                      profiles: ["@marta:spiral.md": .init(displayName: "Marta")],
                                                      catalog: catalog)
                == UntranslatedL10n.screenNativeCallAgentCenterBoothMembers("Marta", NativeCallAgentStatusCopy.languageName("en", catalog: catalog)))
        // Standing by, it airs nothing yet: its language alone.
        let standby = agent(document: .make(languages: ["en"]))
        #expect(NativeCallAgentStatusCopy.lanesPhrase(standby, ownUserID: ownMxid, profiles: [:], catalog: catalog)
            == NativeCallAgentStatusCopy.languageName("en", catalog: catalog))
    }

    /// Two languages' lanes join with the language's list separator: beside Persian digits a «·» reads as a zero.
    @Test
    func theLanesOfTwoLanguagesJoinByTheLanguagesSeparator() {
        defer { Bundle.overrideLocalizations = nil }
        let pocket = agent(document: .make(languages: ["de", "en"], speakers: ["@marta:spiral.md"]))
        let profiles: [String: NativeCallMemberProfile] = ["@marta:spiral.md": .init(displayName: "Marta 2")]
        let booths = {
            ["de", "en"].map { UntranslatedL10n.screenNativeCallAgentCenterBoothMembers("Marta 2", NativeCallAgentStatusCopy.languageName($0)) }
        }

        Bundle.overrideLocalizations = ["fa"]
        #expect(NativeCallAgentStatusCopy.lanesPhrase(pocket, ownUserID: ownMxid, profiles: profiles, catalog: [])
            == booths().joined(separator: "\u{060C} "))

        Bundle.overrideLocalizations = ["en"]
        #expect(NativeCallAgentStatusCopy.lanesPhrase(pocket, ownUserID: ownMxid, profiles: profiles, catalog: [])
            == booths().joined(separator: " \u{00B7} "))
    }
}
