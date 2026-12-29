//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

// AGENT-PLATFORM (Brief 0083, question 401): what the Assistants sheet's root shows, and the words it uses.

@MainActor
struct NativeCallAssistantsSheetTests {
    // MARK: Layout

    /// Remark 2, the loading rule (operator, 2026-11-10): until the platform first answers, placeholders, even with agents
    /// already on the roster; never "Not in the call" that turns into "Translating" a moment later.
    @Test
    func placeholdersHoldTheSheetUntilThePlatformAnswers() {
        let fixture = NativeAgentCenterFixture()
        let viewModel = NativeCallAssistantsLabModel.make(.empty)
        viewModel.state.agentCenter = fixture.snapshot()
        #expect(NativeCallAssistantsLayout(viewModel.state).content == .placeholders)

        _ = fixture.center.reload(nowMs: fixture.now)
        viewModel.state.agentCenter = fixture.snapshot()
        #expect(NativeCallAssistantsLayout(viewModel.state).content == .placeholders)
        #expect(!NativeCallAssistantsLayout(viewModel.state).showsUnavailableCard)
        #expect(NativeCallOwnAssistantStage(viewModel.context) == .loading)
    }

    /// Checklist 1: a platform that never answered is the unavailable card, never an empty sheet's "no assistants".
    @Test
    func aPlatformThatNeverAnsweredIsUnavailable() {
        let layout = NativeCallAssistantsLayout(NativeCallAssistantsLabModel.make(.unavailable).state)

        #expect(layout.content == .nothing)
        #expect(layout.showsUnavailableCard)
    }

    /// Remark 5: a re-read keeps the content in place.
    @Test
    func aReReadKeepsTheContent() {
        let fixture = NativeAgentCenterFixture()
        fixture.load()
        _ = fixture.center.reload(nowMs: fixture.now)
        let viewModel = NativeCallAssistantsLabModel.make(.empty)
        viewModel.state.agentCenter = fixture.snapshot()

        #expect(viewModel.state.agentCenter.isLoading)
        #expect(NativeCallAssistantsLayout(viewModel.state).content == .ready)
        #expect(!NativeCallAssistantsLayout(viewModel.state).showsUnavailableCard)
    }

    /// Loading rule: while a join check is out and was never answered, whether the assistant can come is unknown.
    @Test
    func aJoinCheckNeverAnsweredIsPendingWhileItIsOut() {
        let fixture = NativeAgentCenterFixture()
        fixture.ownAgents = [.init(id: "a", mxid: "@assistant-alex:example.org", displayName: "Alex", avatarMxc: nil, lifecycleState: "active")]
        fixture.load()
        _ = fixture.center.refreshJoinChecks(nowMs: fixture.now)
        let checking = NativeCallAgentPresentation.Panel(center: fixture.center.snapshot())
        #expect(checking.candidates.map(checking.isJoinCheckPending) == [true])

        fixture.load()
        fixture.check()
        let checked = NativeCallAgentPresentation.Panel(center: NativeCallAssistantsLabModel.make(.empty).state.agentCenter.center)
        #expect(checked.candidates.map(checked.isJoinCheckPending) == [false])
    }

    // MARK: The private call (L11)

    /// S1: the private call's translation is the pocket interpreter, and both its sides show — «Я говорю» over
    /// «Человек рядом», never «Перевод на»; between people the one «Перевод на» row. The placeholders match the count.
    @Test
    func thePrivateCallsSheetShowsBothSidesOfThePair() {
        #expect(NativeCallTranslationSettingRow(isPrivateCall: true) == .pocketPair)
        #expect(NativeCallTranslationSettingRow(isPrivateCall: true).rowCount == 2)
        #expect(NativeCallTranslationSettingRow(isPrivateCall: false) == .translateInto)
        #expect(NativeCallTranslationSettingRow(isPrivateCall: false).rowCount == 1)
    }

    /// The neighbour's language page: the last neighbour first, and never my own language.
    @Test
    func theNeighbourListLeavesMyLanguageOut() {
        let catalog: [SpiralCatalogLanguage] = ["en", "uk", "fr", "de"].map { .init(code: $0, displayName: $0) }
        let languages = NativeCallLanguagePage.neighbourLanguages(catalog: catalog, neighbour: "fr", myLanguage: "uk")
        #expect(languages.first == "fr")
        #expect(!languages.contains("uk"))
        #expect(Set(languages) == ["en", "fr", "de"])
        // A neighbour stored as my own language isn't offered either.
        #expect(!NativeCallLanguagePage.neighbourLanguages(catalog: catalog, neighbour: "uk", myLanguage: "uk").contains("uk"))
    }

    // MARK: The translation badge (L12)

    /// One visual everywhere: the avatar badge «文 UA» is the call's only translation mark; no «文 → UA» pill under a
    /// name is left on the stage, the tiles or a 1:1 call.
    @Test
    func noUnderNamePillRemains() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ElementX/Sources/Screens/NativeCallScreen/View")
        let files = try FileManager.default.contentsOfDirectory(atPath: views.path).filter { $0.hasSuffix(".swift") }
        #expect(files.count > 5)
        for file in files {
            let text = try String(contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            #expect(!text.contains("文 →"), "\(file) still draws the under-name pill")
            #expect(!text.contains("NativeCallHeardInBadge"), "\(file) still uses the old pill")
        }
    }

    // MARK: Copy

    /// L6: the profile and your limit are always in the own assistant's menu; removing it only while it is in the call.
    @Test
    func theOwnAssistantsMenuDependsOnWhetherItIsInTheCall() {
        #expect(NativeCallOwnAssistantMenuItem.items(isRemovableFromCall: true) == [.profile, .limit, .removeFromCall])
        #expect(NativeCallOwnAssistantMenuItem.items(isRemovableFromCall: false) == [.profile, .limit])
    }

    /// L8: the resting height is the measured tallest root for the text size, the same for every root state (the
    /// state is no input), and at AX sizes never taller than `.medium`.
    @Test
    func theRestingHeightIsTheMeasuredRootWhateverTheState() {
        NativeCallAssistantsDetent.store(412, for: .xLarge)
        let translating = NativeCallAssistantsLabModel.make(.translatingYou)
        let notInCall = NativeCallAssistantsLabModel.make(.empty)
        #expect(translating.context.viewState.agents != notInCall.context.viewState.agents)

        let height = NativeCallAssistantsDetent.resting(measured: NativeCallAssistantsDetent.measured(for: .xLarge), maximum: 900, isAccessibilitySize: false)
        #expect(height == 412)
        // AX sizes: a root taller than half stays at about `.medium`, so the call stays in view.
        #expect(NativeCallAssistantsDetent.resting(measured: 700, maximum: 900, isAccessibilitySize: true) == 450)
        #expect(NativeCallAssistantsDetent.resting(measured: 700, maximum: 900, isAccessibilitySize: false) == 700)
        // Not measured yet: half, never a guess that jumps.
        #expect(NativeCallAssistantsDetent.resting(measured: nil, maximum: 900, isAccessibilitySize: false) == 450)
    }

    /// Remark 13: a removal names only what is still to be posted, and asks nothing when there is nothing.
    @Test
    func aRemovalNamesOnlyWhatIsStillToBePosted() {
        #expect(NativeCallAssistantsCopy.removeConfirmation(isRecording: true, isTakingNotes: true) == UntranslatedL10n.screenNativeCallAssistantsRemoveConfirmMessage)
        #expect(NativeCallAssistantsCopy.removeConfirmation(isRecording: true, isTakingNotes: false) == UntranslatedL10n.screenNativeCallAssistantsRemoveConfirmRecording)
        #expect(NativeCallAssistantsCopy.removeConfirmation(isRecording: false, isTakingNotes: true) == UntranslatedL10n.screenNativeCallAssistantsRemoveConfirmNotes)
        #expect(NativeCallAssistantsCopy.removeConfirmation(isRecording: false, isTakingNotes: false) == nil)
    }

    /// Board A: someone else's assistant in one sentence from your side, the main thing first.
    @Test
    func someoneElsesAssistantIsOneSentenceFromYourSide() {
        typealias Copy = NativeCallAssistantsCopy

        #expect(Copy.foreignStatus(translatesYou: "English", translates: "English", talks: false, records: false, takesNotes: false)
            == UntranslatedL10n.screenNativeCallAssistantsForeignStatusTranslatesYou("English"))
        #expect(Copy.foreignStatus(translatesYou: "English", translates: "English", talks: false, records: true, takesNotes: false)
            == "\(UntranslatedL10n.screenNativeCallAssistantsForeignStatusTranslatesYou("English")) · \(UntranslatedL10n.screenNativeCallAssistantsForeignStatusAlsoRecords)")
        #expect(Copy.foreignStatus(translatesYou: nil, translates: nil, talks: false, records: true, takesNotes: false)
            == UntranslatedL10n.screenNativeCallAssistantsForeignStatusRecordsYou)
        #expect(Copy.foreignStatus(translatesYou: nil, translates: nil, talks: true, records: false, takesNotes: true)
            == "\(UntranslatedL10n.screenNativeCallAssistantsForeignTalks) · \(UntranslatedL10n.screenNativeCallAssistantsForeignStatusAlsoNotes)")
        #expect(Copy.foreignStatus(translatesYou: nil, translates: nil, talks: false, records: false, takesNotes: false)
            == UntranslatedL10n.screenNativeCallAssistantsForeignListening)
    }

    /// Board A: the add an own agent was sent with is kept by its MXID, so its group holds those rows while it joins.
    @Test
    func theAddSentIsKeptForTheJoiningRows() {
        let viewModel = NativeCallAssistantsLabModel.make(.empty)
        let params = SpiralAttachParams(translation: nil, recording: false, summary: true, conversation: true)

        viewModel.context.send(viewAction: .attachAgentConfigured(agentID: NativeCallAssistantsLabModel.candidateID, params: params, job: nil))

        #expect(viewModel.context.viewState.attachesSent[NativeCallAssistantsLabModel.myAgent] == params)
    }

    /// Board A: "My limit" opens the agent's weekly Limit page; without a platform there is none to open.
    @Test
    func myLimitOpensTheLimitPageOnlyWithAPlatform() {
        let viewModel = NativeCallAssistantsLabModel.make(.budget)

        viewModel.context.send(viewAction: .showAgentLimit(agentMxid: NativeCallAssistantsLabModel.myAgent))

        #expect(viewModel.context.agentLimitPage == nil)
    }

    /// L5 4.1: someone else's agent on the pill opens the sheet on "In the call"; the dock, and one's own agent, on
    /// your assistant.
    @Test(arguments: [(state: NativeCallAssistantsLabState.moderator, fromPill: true, opensInTheCall: true),
                      (.moderator, false, false),
                      (.twoAssistants, true, false)])
    func theSheetOpensOnThePageWithSomethingToDo(state: NativeCallAssistantsLabState, fromPill: Bool, opensInTheCall: Bool) {
        let viewModel = NativeCallAssistantsLabModel.make(state)

        viewModel.context.send(viewAction: fromPill ? .showAgentCenterFromPill : .showAgentCenter)

        #expect(viewModel.context.viewState.bindings.agentCenterPage == (opensInTheCall ? .inTheCall : nil))
        #expect(viewModel.context.isAgentCenterPresented)
    }

    /// "+ Add your translation" opens the sheet's root with nothing asked, where Translation's question rests — the same
    /// path as the Assistant button (1.0.3, operator: «щоб був один сценарій»).
    @Test
    func addingYourTranslationOpensTheSameRoot() {
        let viewModel = NativeCallAssistantsLabModel.make(.empty)
        viewModel.context.assistantConfirmation = .start(.summary)

        viewModel.context.send(viewAction: .addOwnTranslation)

        #expect(viewModel.context.isAgentCenterPresented)
        #expect(viewModel.context.viewState.bindings.agentCenterPage == nil)
        #expect(viewModel.context.assistantConfirmation == nil)
    }

    /// Brief 0085, scenario 9.3: with several own assistants and none picked for the chat, a tap asks which.
    @Test
    func severalAssistantsAskWhichFirst() {
        let viewModel = NativeCallAssistantsLabModel.make(.empty)
        var state = viewModel.state
        let fixture = NativeAgentCenterFixture()
        fixture.ownAgents = [.init(id: NativeCallAssistantsLabModel.candidateID, mxid: NativeCallAssistantsLabModel.myAgent, displayName: "Alex Sample · assistant",
                                   avatarMxc: nil, lifecycleState: "active"),
                             .init(id: "second", mxid: "@assistant-alex-2:example.org", displayName: "Work assistant", avatarMxc: nil, lifecycleState: "active")]
        fixture.load()
        state.agentCenter = fixture.snapshot()
        viewModel.state = state

        viewModel.context.send(viewAction: .toggleAssistantJob(.summary))

        #expect(viewModel.context.assistantPickerJob == .summary)
        #expect(viewModel.context.isAgentCenterPresented)
        #expect(viewModel.context.viewState.attachesSent.isEmpty)
    }

    /// Scenario 2.1: with one own assistant, a tap brings it for that job.
    @Test
    func aTapOnAJobBringsTheOnlyAssistant() {
        let viewModel = NativeCallAssistantsLabModel.make(.empty)

        viewModel.context.send(viewAction: .toggleAssistantJob(.summary))

        #expect(viewModel.context.viewState.attachesSent[NativeCallAssistantsLabModel.myAgent]?.summary == true)
    }

    /// Scenario 9.1: a blocked translation opens the sheet on its reason instead of trying.
    @Test
    func aBlockedTranslationOpensTheSheetOnItsReason() {
        let viewModel = NativeCallAssistantsLabModel.make(.consentOwner)

        viewModel.context.send(viewAction: .produceTranslation)

        #expect(viewModel.context.viewState.translation.block == .aiConsentOwner)
        #expect(viewModel.context.isAgentCenterPresented)
        #expect(viewModel.context.viewState.attachesSent.isEmpty)
    }

    // MARK: One recording per call (question 404)

    /// Someone else's assistant records: «Запис» is a dimmed «Записує» that still takes a tap (it says who), never red
    /// or ringed; a refusal of your start doesn't turn it red either.
    @Test
    func someoneElsesRecordingCoversYourRecordingButton() throws {
        var facts = SpiralDockFacts.idle
        facts.recordingCover = .recording
        facts.refused = .recording
        facts.pending = .recording
        let button = try #require(facts.buttons.first { $0.job == .recording })

        #expect(button.isCovered)
        #expect(!button.isEnabled)
        #expect(!button.isRefused)
        #expect(!button.isPending)
        Bundle.overrideLocalizations = ["uk"]
        defer { Bundle.overrideLocalizations = nil }
        #expect(NativeCallAssistantsCopy.title(button) == "Записує")
    }

    /// Once theirs stopped, yours is live again as «Продовжити»: a new recording, a new file.
    @Test
    func aStoppedRecordingOffersToContinueWithYours() throws {
        var facts = SpiralDockFacts.idle
        facts.recordingCover = .stopped
        let button = try #require(facts.buttons.first { $0.job == .recording })

        #expect(button.isEnabled)
        #expect(!button.isCovered)
        #expect(button.cover == .stopped)
        Bundle.overrideLocalizations = ["uk"]
        defer { Bundle.overrideLocalizations = nil }
        #expect(NativeCallAssistantsCopy.title(button) == "Продовжити")
    }

    // MARK: How translation starts (1.0.3, the operator's pick B)

    /// The platform has your translation on while its lanes start: the button is Stop, as the Translation button would
    /// stop it, and a pick is held for «Translate into …».
    @Test
    func aTranslationOnWhileItsLanesStartIsRunning() {
        let viewModel = NativeCallAssistantsLabModel.make(.translatingYou)
        var state = viewModel.state
        state.setAgents([NativeCallAssistantsLabModel.myAgent: .make()])
        viewModel.state = state
        #expect(viewModel.context.viewState.agents.ownAgents.first?.shown.isTranslating == false)

        #expect(translationAction(viewModel) == .stop)
        viewModel.context.send(viewAction: .pickTranslationLanguage("fr"))
        #expect(viewModel.context.viewState.pickedTranslationLanguage == "fr")
        #expect(translationAction(viewModel) == .translateInto(language: "fr"))
    }

    /// Your assistant is in the call but its session isn't read yet: the buttons are inert, so Start isn't offered.
    @Test
    func noStartOnAnAssistantWhoseSessionIsntRead() throws {
        let viewModel = NativeCallAssistantsLabModel.make(.lateSessionList)
        guard case .inCall(let agent) = NativeCallOwnAssistantStage(viewModel.context) else {
            Issue.record("Expected your assistant in the call")
            return
        }
        #expect(agent.control == nil)

        #expect(translationAction(viewModel) == nil)
    }

    // MARK: Alone in the call (operator, 2026-12-07)

    /// Nobody else in the call: Start is offered but disabled, with the line on why; a start that reaches the view model
    /// anyway opens the sheet on it rather than doing nothing.
    @Test
    func aloneStartIsDisabledWithItsLine() {
        let viewModel = NativeCallAssistantsLabModel.make(.alone)
        let translation = viewModel.context.viewState.translation

        #expect(translation.isAlone)
        #expect(NativeCallAssistantsCopy.startTranslationDisabledReason(translationAction(viewModel)) == UntranslatedL10n.screenNativeCallAssistantsStartTranslationAlone)

        viewModel.context.send(viewAction: .produceTranslation)

        expectSheetOnTheDisabledStart(viewModel)
        // The question the sheet rests on carries the reason under its title.
        let reason = NativeCallAssistantsCopy.startTranslationDisabledReason(translationAction(viewModel))
        #expect(NativeCallAssistantsCopy.translationQuestionDetail(disabledReason: reason, listenOption: nil,
                                                                   production: viewModel.context.viewState.translation.production) { $0 }
            == UntranslatedL10n.screenNativeCallAssistantsStartTranslationAlone)
    }

    /// The reason Start waits outranks every other line under Translation's question; without it, each shows as before.
    @Test
    func theAloneReasonOutranksTheOtherQuestionLines() {
        let reason = UntranslatedL10n.screenNativeCallAssistantsStartTranslationAlone
        let listen = SpiralTranslationOption(language: "en", covered: 1, needed: 1, producers: [NativeCallAssistantsLabModel.personAgent],
                                             producerOwners: ["Mira"], isYours: false, isNew: false, isPartial: false)
        let others = SpiralTranslationProduction(language: "en", speakers: ["Mira"])
        let mine = SpiralTranslationProduction(language: "en", speakers: nil)

        for (option, production) in [(listen, nil), (nil, others), (nil, mine), (nil, nil)] as [(SpiralTranslationOption?, SpiralTranslationProduction?)] {
            #expect(NativeCallAssistantsCopy.translationQuestionDetail(disabledReason: reason, listenOption: option, production: production) { $0 } == reason)
        }
        #expect(NativeCallAssistantsCopy.translationQuestionDetail(disabledReason: nil, listenOption: listen, production: nil) { $0 }
            == UntranslatedL10n.screenNativeCallAssistantsListenFreeBy("Mira"))
        #expect(NativeCallAssistantsCopy.translationQuestionDetail(disabledReason: nil, listenOption: nil, production: others) { $0 }
            == UntranslatedL10n.screenNativeCallAssistantsNewTranslationOthers(["Mira"].formatted(.list(type: .and))))
        #expect(NativeCallAssistantsCopy.translationQuestionDetail(disabledReason: nil, listenOption: nil, production: mine) { $0 }
            == UntranslatedL10n.screenNativeCallAssistantsStartTranslationDetail)
    }

    /// A start already on its way when the others leave goes through and ends in Stop: its spinner wins, with no grey
    /// and no reason. An add for another job (Notes) is no start of translation: alone, the reason shows, no spinner.
    @Test(arguments: [(SpiralAssistantJob.translation, true), (.summary, false)])
    func anAddInFlightWhileAloneSpinsOnlyForTranslation(job: SpiralAssistantJob, spins: Bool) {
        let viewModel = NativeCallAssistantsLabModel.make(.alone)
        viewModel.state.attachesSent[NativeCallAssistantsLabModel.myAgent] = job.attachParams(translation: job == .translation ? .forLanguage(language: "en") : nil)
        viewModel.state.agentCenter.center.actionsInFlight = [.attach(agentId: NativeCallAssistantsLabModel.candidateID)]
        let viewState = viewModel.context.viewState

        #expect(viewState.translation.isAlone)
        #expect(viewState.isStartingTranslation(ownSessionID: nil) == spins)
        #expect((NativeCallAssistantsCopy.startTranslationDisabledReason(translationAction(viewModel)) == nil) == spins)
    }

    /// Your assistant in the call, its translation being switched on as the others leave: the spinner, no reason.
    @Test
    func aTranslationSwitchInFlightWhileAloneKeepsItsSpinner() {
        let viewModel = NativeCallAssistantsLabModel.make(.talks)
        viewModel.state.participants.removeAll { $0.userID == NativeCallAssistantsLabModel.person }
        viewModel.state.setAgents([NativeCallAssistantsLabModel.myAgent: .make()])
        #expect(NativeCallAssistantsCopy.startTranslationDisabledReason(translationAction(viewModel)) != nil)

        viewModel.state.agentCenter.center.actionsInFlight = [.translation(sessionId: NativeCallAssistantsLabModel.sessionID)]
        #expect(viewModel.context.viewState.isStartingTranslation(ownSessionID: NativeCallAssistantsLabModel.sessionID))
        #expect(NativeCallAssistantsCopy.startTranslationDisabledReason(translationAction(viewModel)) == nil)
    }

    /// Every other way into a start, alone, opens the sheet on the disabled Start: the capsule's or the menu's
    /// «Continue», an assistant picked for Translation, and «Try again».
    @Test(arguments: AloneStartEntry.allCases)
    func everyStartAloneOpensTheSheetOnTheDisabledStart(entry: AloneStartEntry) {
        // Its own store: a picked assistant or language stays out of the device's, where other tests read it.
        let store = NativeCallMyLanguageStore(defaults: UserDefaults(suiteName: "NativeCallAssistantsSheetTests.\(UUID().uuidString)") ?? .standard) { "en" }
        let viewModel = NativeCallAssistantsLabModel.make(.alone, myLanguageStore: store)

        switch entry {
        case .continueStoppedTrack:
            viewModel.context.send(viewAction: .continueTranslation(language: "fr"))
        case .pickAssistant:
            viewModel.context.send(viewAction: .pickAssistant(agentID: NativeCallAssistantsLabModel.candidateID, job: .translation))
        case .retry:
            viewModel.context.send(viewAction: .retryAssistantJob(.translation))
        }

        expectSheetOnTheDisabledStart(viewModel)
    }

    enum AloneStartEntry: CaseIterable {
        case continueStoppedTrack
        case pickAssistant
        case retry
    }

    private func expectSheetOnTheDisabledStart(_ viewModel: NativeCallScreenViewModel, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(viewModel.context.isAgentCenterPresented, sourceLocation: sourceLocation)
        #expect(viewModel.context.agentCenterPage == nil, sourceLocation: sourceLocation)
        #expect(viewModel.context.assistantConfirmation == nil, sourceLocation: sourceLocation)
        #expect(translationAction(viewModel) == .start(disabled: .alone), sourceLocation: sourceLocation)
        #expect(viewModel.context.viewState.attachesSent.isEmpty, sourceLocation: sourceLocation)
        #expect(viewModel.context.viewState.agentActionsInFlight.isEmpty, sourceLocation: sourceLocation)
    }

    /// Assistants aren't people (G1): yours and someone else's in the call still leave you alone.
    @Test
    func assistantsInTheCallDontEndBeingAlone() {
        let viewModel = NativeCallAssistantsLabModel.make(.alone)
        viewModel.state.participants.append(participant(NativeCallAssistantsLabModel.personAgent, role: .agent))
        viewModel.state.setAgents()
        #expect(viewModel.context.viewState.translation.isAlone)
        #expect(NativeCallAssistantsCopy.startTranslationDisabledReason(translationAction(viewModel)) != nil)

        viewModel.state.participants.append(participant(NativeCallAssistantsLabModel.myAgent, role: .agent))
        viewModel.state.setAgents()
        #expect(viewModel.context.viewState.translation.isAlone)
    }

    /// Someone joins: Start is enabled and asks for your language; they leave: disabled again.
    @Test
    func startFollowsSomeoneJoiningAndLeaving() {
        let viewModel = NativeCallAssistantsLabModel.make(.alone)
        let alone = viewModel.state.participants

        viewModel.state.participants = alone + [participant(NativeCallAssistantsLabModel.person)]
        viewModel.state.setAgents()

        #expect(translationAction(viewModel) == .start(disabled: nil))
        #expect(!viewModel.context.viewState.translation.isAlone)
        #expect(NativeCallAssistantsCopy.startTranslationDisabledReason(translationAction(viewModel)) == nil)
        #expect(viewModel.context.viewState.translation.productionParams == .forLanguage(language: viewModel.context.viewState.myLanguage))

        viewModel.state.participants = alone
        viewModel.state.setAgents()

        #expect(translationAction(viewModel) == .start(disabled: .alone))
        #expect(viewModel.context.viewState.translation.isAlone)
        #expect(NativeCallAssistantsCopy.startTranslationDisabledReason(translationAction(viewModel)) != nil)
    }

    /// Your translation runs and everyone else leaves: it stays on, Stop stays, nothing is written.
    @Test
    func aRunningTranslationIsLeftAsItIsWhenTheOthersLeave() {
        let viewModel = NativeCallAssistantsLabModel.make(.translatingYou)
        #expect(translationAction(viewModel) == .stop)

        viewModel.state.participants.removeAll { $0.userID == NativeCallAssistantsLabModel.person }
        viewModel.state.setAgents([NativeCallAssistantsLabModel.myAgent: .make()])

        #expect(viewModel.context.viewState.translation.isAlone)
        #expect(translationAction(viewModel) == .stop)
        #expect(viewModel.context.viewState.agentCenter.sessions.first?.translation.isOn == true)
        #expect(viewModel.context.viewState.agentActionsInFlight.isEmpty)
    }

    // MARK: Helpers

    private func translationAction(_ viewModel: NativeCallScreenViewModel) -> SpiralTranslationAction? {
        NativeCallOwnAssistantStage(viewModel.context).translationAction(viewState: viewModel.context.viewState).action
    }

    private func participant(_ userID: String, role: NativeCallParticipant.Role = .human) -> NativeCallParticipant {
        NativeCallParticipant(id: "\(userID):DEVICE", userID: userID, role: role, mediaState: .connected,
                              isSpeaking: false, isAudioEnabled: true, isLocal: false)
    }
}
