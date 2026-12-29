//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0083, question 387): every state of the "Assistants" sheet on a real call view model, for the
// previews and the call motion lab (`-SpiralCallMotionLabAssistants <state>`). Fictional names only.

import Combine
import Foundation
import MatrixRustSDK

enum NativeCallAssistantsLabState: String, CaseIterable, Identifiable {
    case empty = "1 Empty"
    /// 1.0.3, B: Mira speaks French, so «Start translation» waits under «Translate into», whichever way the sheet opened.
    case startTranslation = "1b Start translation"
    /// 1.0.3, the call lab's pick C: Notes tapped — its question under the buttons, the button ringed.
    case notesAsked = "1c Notes asked"
    /// Nobody else in the call yet: «Start translation» disabled, saying it can start once someone joins (2026-12-07).
    case alone = "1d Alone in the call"
    case listeningNotesRecording = "2 Listening, notes, recording"
    case delivered = "2b Recording delivered, notes failed"
    case talks = "3 Talks with you"
    case translatingYou = "4 Translates you"
    /// 1.0.3, B: French picked in «Translate into» while it translates into English; «Translate into French» applies it.
    case languagePicked = "4b Another language picked"
    case twoAssistants = "5 Yours and someone else's"
    case moderator = "5b Someone else's, moderator"
    case removalRefused = "5c Removal from chat refused"
    case paused = "6a Paused"
    case consentOwner = "6b Own AI consent"
    case consentRoom = "6c Room AI consent"
    case askToJoin = "6d Ask-to-join chat"
    case budget = "6e Weekly limit"
    case categoryPaused = "6f Calls paused by the limit"
    case translationPaused = "6g Translation paused, notes go on"
    case joining = "7 Joining"
    case stillJoining = "8 Still joining"
    case joinFailed = "8b Couldn't join"
    case standby = "10 Standing by"
    case nothingToTranslate = "10b Nothing to translate"
    case syncing = "11 Starting the translation"
    case ownerLeft = "13 Someone else's, owner left"
    case pocketInterpreter = "12 Private call, pocket interpreter"
    case lateSessionList = "F7 Own, controls late"
    case unavailable = "Unavailable"

    var id: Self {
        self
    }
}

enum NativeCallAssistantsLabModel {
    static let me = "@alex:example.org"
    static let myAgent = "@assistant-alex:example.org"
    static let person = "@mira:example.org"
    static let personAgent = "@assistant-mira:example.org"
    static let sessionID = "lab-own-session"
    static let candidateID = "lab-own-agent"

    /// `myLanguageStore`: a test that picks an assistant or a language passes its own, so the device's choice isn't
    /// left behind for the tests after it.
    static func make(_ state: NativeCallAssistantsLabState, myLanguageStore: NativeCallMyLanguageStore = .onDevice(of: nil)) -> NativeCallScreenViewModel {
        let isPrivate = state == .pocketInterpreter
        let rtcSession = MatrixRTCSessionMock()
        rtcSession.underlyingOwnIdentity = "\(me):DEVICE"
        rtcSession.underlyingUpdates = Empty().eraseToAnyPublisher()
        let viewModel = NativeCallScreenViewModel(session: NativeCallSession(rtcSession: rtcSession,
                                                                             isRoomEncrypted: true,
                                                                             notifyRoom: false,
                                                                             configuration: .init(media: .audio, scope: isPrivate ? .assistant : .group,
                                                                                                  chat: .init(joined: [me, myAgent], hinted: [])),
                                                                             transport: NativeCallScreen_Previews.makePreviewTransport()),
                                                  callKitService: CallKitServiceMock(.init()),
                                                  agentCenter: NativeAgentCenterController(agentPlatformService: nil,
                                                                                           roomID: "!lab:example.org",
                                                                                           room: .none),
                                                  appMediator: AppMediatorMock(.init()),
                                                  audioRouting: .inert,
                                                  isVideoCall: false,
                                                  roomID: "!lab:example.org",
                                                  roomName: isPrivate ? "Alex Sample · assistant" : "Planning",
                                                  scope: isPrivate ? .assistant : .group,
                                                  myLanguageStore: myLanguageStore)
        var viewState = viewModel.state
        viewState.callState = .connected
        viewState.agentCenter = snapshot(state)
        viewState.participants = participants(state)
        viewState.memberProfiles = [me: .init(displayName: "Alex Sample"),
                                    myAgent: .init(displayName: "Alex Sample · assistant"),
                                    person: .init(displayName: "Mira Testova"),
                                    personAgent: .init(displayName: "Mira Testova · assistant")]
        viewState.setAgents(documents(state), languages: languages(state))
        if state == .nothingToTranslate {
            viewState.bindings.assistantConfirmation = .nothingToTranslate
        }
        if state == .languagePicked {
            viewState.pickedTranslationLanguage = "fr"
        }
        if state == .notesAsked {
            viewState.bindings.assistantConfirmation = .start(.summary)
        }
        if state == .startTranslation || state == .alone {
            // English as a catalog code, as once the catalog is read: only then can your assistant produce it.
            viewState.myLanguageCode = "en"
        }
        viewModel.state = viewState
        return viewModel
    }

    // MARK: - Pieces

    private static let catalog: [SpiralCatalogLanguage] = [.init(code: "en", displayName: "English"),
                                                                  .init(code: "fr", displayName: "French"),
                                                                  .init(code: "uk", displayName: "Ukrainian")]

    /// The Agent Center in that state, reached through Rust's own steps.
    private static func snapshot(_ state: NativeCallAssistantsLabState) -> NativeAgentCenterSnapshot {
        let fixture = NativeAgentCenterFixture()
        if state == .stillJoining {
            // Added 25 s ago. From the first read on: Rust's clock never goes back.
            fixture.now -= 25000
        }
        fixture.catalog = catalog
        fixture.ownAgents = [.init(id: candidateID, mxid: myAgent, displayName: "Alex Sample · assistant", avatarMxc: nil,
                                   lifecycleState: state == .paused ? "suspended" : "active")]
        fixture.canKick = state == .moderator || state == .removalRefused
        fixture.isReachable = state != .unavailable
        fixture.sessions = session(state).map { [$0] } ?? []
        fixture.joinCheck = switch state {
        case .consentOwner: "ai_consent_owner"
        case .consentRoom: "ai_consent_room"
        case .askToJoin: "ask_to_join"
        case .budget: "budget_reached"
        case .categoryPaused: "category_paused"
        default: "ok"
        }
        fixture.load()
        fixture.check()
        switch state {
        case .removalRefused:
            fixture.run(fixture.center.removeFromChat(agentMxid: personAgent, nowMs: fixture.now))
        case .stillJoining:
            fixture.sessions = [session(id: sessionID, state: "pending_join")]
            fixture.run(fixture.center.attach(agentId: candidateID, params: SpiralAssistantJob.summary.attachParams(translation: nil), job: nil, nowMs: fixture.now))
            fixture.now += 25000
        case .joinFailed:
            fixture.sessions = [session(id: sessionID, state: "pending_join")]
            fixture.run(fixture.center.attach(agentId: candidateID, params: SpiralAssistantJob.summary.attachParams(translation: nil), job: nil, nowMs: fixture.now))
            fixture.sessions = []
            fixture.endReason = "error"
            fixture.look(after: 2000)
        default:
            break
        }
        return fixture.snapshot()
    }

    /// Your assistant's session, in the states that have one read.
    private static func session(_ state: NativeCallAssistantsLabState) -> NativeAgentCenterFixture.Session? {
        var session = session(id: sessionID)
        switch state {
        case .delivered:
            session.recording = .init(isEnabled: true, isStopped: true, revision: 2, delivery: "delivered", target: "owner_dm")
            session.summary = .init(isEnabled: true, revision: 2, delivery: "failed")
        case .listeningNotesRecording:
            session.recording.isEnabled = true
            session.recording.delivery = "pending"
            session.summary.isEnabled = true
        case .translatingYou, .languagePicked:
            session.translation = NativeAgentCenterFixture.Session.translation(into: "en", lanes: [person])
        case .translationPaused:
            session.summary.isEnabled = true
            session.translation = NativeAgentCenterFixture.Session.translation(into: "en", isPaused: true)
        case .standby:
            session.translation = NativeAgentCenterFixture.Session.translation(into: "en", source: "room_tool", isStandby: true)
        case .syncing:
            session.translation = NativeAgentCenterFixture.Session.translation(into: "en", isSyncing: true)
        case .pocketInterpreter:
            session.translation = NativeAgentCenterFixture.Session.interpreter(["en", "fr"], of: me)
        case .joining:
            // Added on another device: this one doesn't know when, so «Joining…» never turns into «Still joining…» 20 s
            // after the fixture was made, however late a snapshot renders it.
            session.state = "pending_join"
        case .talks, .twoAssistants:
            break
        default:
            return nil
        }
        // Talking and translating exclude each other (ADR-0094 D11); a paused translation runs no more.
        session.isTalkAvailable = session.translation["source"] as? String == "off" || state == .translationPaused
        return session
    }

    private static func session(id: String, state: String = "active") -> NativeAgentCenterFixture.Session {
        NativeAgentCenterFixture.Session(id: id, agent: myAgent, state: state,
                                         recording: .init(revision: 1), summary: .init(revision: 1), translationRevision: 1, talkRevision: 1)
    }

    private static func participants(_ state: NativeCallAssistantsLabState) -> [NativeCallParticipant] {
        var people = [participant(me, isLocal: true)]
        if state != .pocketInterpreter, state != .alone {
            people.append(participant(person))
        }
        switch state {
        case .empty, .startTranslation, .notesAsked, .alone, .paused, .consentOwner, .consentRoom, .askToJoin, .budget, .categoryPaused, .joining, .stillJoining, .joinFailed, .unavailable,
             .nothingToTranslate:
            break
        case .twoAssistants:
            people += [participant(myAgent, role: .agent), participant(personAgent, role: .agent)]
        case .moderator, .removalRefused, .ownerLeft:
            people.append(participant(personAgent, role: .agent))
        default:
            people.append(participant(myAgent, role: .agent, isSpeaking: state == .talks))
        }
        return people
    }

    private static func documents(_ state: NativeCallAssistantsLabState) -> [String: SpiralAgentState] {
        switch state {
        case .listeningNotesRecording: [myAgent: .make(recording: true, summaryArmed: true)]
        case .talks: [myAgent: .make(conversation: true)]
        case .delivered: [myAgent: .make()]
        case .translatingYou, .languagePicked: [myAgent: .make(translation: live(for: "en", owner: me, lanes: [.init(speaker: person, language: "en")]))]
        case .standby: [myAgent: .make(translation: standby(for: "en", owner: me))]
        case .syncing: [myAgent: .make(translation: standby(for: "en", owner: me))]
        case .pocketInterpreter:
            [myAgent: .make(translation: .make(isActive: true, style: .consecutive, source: .override, pocket: ["en", "fr"],
                                               owner: me, lanes: [.init(speaker: me, language: "en"), .init(speaker: me, language: "fr")]))]
        case .twoAssistants:
            [myAgent: .make(),
             personAgent: .make(translation: live(for: "en", owner: person, lanes: [.init(speaker: me, language: "en")]), recording: true)]
        case .moderator, .removalRefused:
            // Translates you into English: a lane Mira hears.
            [personAgent: .make(translation: live(for: "en", owner: person, lanes: [.init(speaker: me, language: "en")]), recording: true)]
        case .ownerLeft:
            [personAgent: .make(translation: .make(isActive: false, source: .override, forLanguage: "en",
                                                   owner: person, lanes: [], stoppedReason: .ownerLeft),
                                recording: true)]
        case .lateSessionList: [myAgent: .make()]
        case .translationPaused:
            [myAgent: .make(translation: .make(isActive: false, source: .override, forLanguage: "en",
                                               owner: me, lanes: [], stoppedReason: .translationPaused),
                            summaryArmed: true)]
        default: [:]
        }
    }

    /// What the people in the call publish as theirs.
    private static func languages(_ state: NativeCallAssistantsLabState) -> [String: String] {
        switch state {
        case .startTranslation, .notesAsked: [person: "fr"]
        // Mira speaks English too: «Translate into English» would translate nobody.
        case .nothingToTranslate: [person: "en"]
        default: [:]
        }
    }

    private static func live(for language: String, owner: String, lanes: [SpiralTranslationLane]) -> SpiralAgentTranslation {
        .make(isActive: true, style: .simultaneous, source: .override, forLanguage: language, owner: owner, lanes: lanes)
    }

    private static func standby(for language: String, owner: String) -> SpiralAgentTranslation {
        .make(isActive: false, style: .simultaneous, source: .roomTool, forLanguage: language, owner: owner)
    }

    private static func participant(_ userID: String,
                                    role: NativeCallParticipant.Role = .human,
                                    isLocal: Bool = false,
                                    isSpeaking: Bool = false) -> NativeCallParticipant {
        NativeCallParticipant(id: "\(userID):DEVICE",
                              userID: userID,
                              role: role,
                              mediaState: .connected,
                              isSpeaking: isSpeaking,
                              isAudioEnabled: true,
                              isLocal: isLocal)
    }
}
