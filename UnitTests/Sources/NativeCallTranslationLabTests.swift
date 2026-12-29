//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

#if DEBUG || SPIRAL_STAGING

import AVFoundation
import Combine
import MatrixRustSDK
@testable import Spiral
import Testing

// AGENT-PLATFORM (Brief 0085): the live lab's call, end to end through the real view model and controller.

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NativeCallTranslationLabTests {
    @Test
    func theButtonShowsOnceThePlatformAnswersInACallWithAnotherLanguage() async {
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        let lab = NativeCallAssistantsLiveLab(backend: NativeCallAssistantsLabBackend(cast: .onePerson, role: .moderator, latency: .none))
        await waitUntil { lab.viewModel.context.viewState.agentCenter.isAvailable }
        await waitUntil { lab.viewModel.context.viewState.translation.isButtonVisible }

        #expect(lab.viewModel.context.viewState.callAgents.roster.languages[NativeCallAssistantsLabBackend.john] == "en")
        let state = lab.viewModel.context.viewState
        #expect(state.callAgents.roster.speakers.contains(NativeCallAssistantsLabBackend.john))
        #expect(state.translation.myLanguage == "uk")
        #expect(state.scope == .direct)
        #expect(state.translation.isButtonVisible)
    }

    /// Scenario 1.2 → 1.3: "Translate into Ukrainian" brings your assistant, and you hear it as soon as it runs.
    @Test(arguments: [NativeCallAssistantsLabBackend.Latency.none, .short])
    func translatingIntoYourLanguageBringsYourAssistantAndYouHearIt(latency: NativeCallAssistantsLabBackend.Latency) async {
        let lab = makeLab(.onePerson, latency: latency)
        await waitUntil { lab.viewModel.context.viewState.agentCenter.isAvailable }
        await waitUntil { lab.viewModel.context.viewState.translation.isButtonVisible }

        lab.viewModel.context.send(viewAction: .produceTranslation)
        await waitUntil(seconds: 8) { lab.viewModel.context.viewState.translation.listeningLanguage == "uk" }

        let state = lab.viewModel.context.viewState
        #expect(state.listeningChoice == .language("uk"))
        #expect(state.translation.ownLanguage == "uk")
        #expect(state.capsule.current == .ownTranslating(language: "uk", speakers: [NativeCallAssistantsLabBackend.john]))
    }

    /// Scenarios 3.1 and 4.1: someone else's lane brings "Listen"; when it stops, you are back on the original with
    /// "Continue".
    @Test
    func someoneElsesLaneOffersListenAndItsStopOffersContinue() async {
        let clock = CallTestClock()
        let lab = makeLab(.group, clock: clock)
        await waitUntil { lab.viewModel.context.viewState.agentCenter.isAvailable }

        lab.backend.startForeignTranslation()
        await waitUntil { lab.viewModel.context.viewState.capsule.current != nil }
        #expect(lab.viewModel.context.viewState.capsule.current
            == .available(language: "uk", producer: NativeCallAssistantsLabBackend.bohdanAgent, owner: NativeCallAssistantsLabBackend.bohdan))

        lab.viewModel.context.send(viewAction: .runCapsuleAction)
        #expect(lab.viewModel.context.viewState.translation.listeningLanguage == "uk")
        #expect(lab.viewModel.context.viewState.translation.badges == [NativeCallAssistantsLabBackend.mira: "uk"])

        lab.backend.stopForeignTranslation(reason: .aiLimit)
        await waitUntil { lab.viewModel.context.viewState.capsule.current != nil }
        // D10: the language holds for the takeover window first; nobody takes it over here.
        await runOutTheHold(of: lab, on: clock)
        await waitUntil { lab.viewModel.context.viewState.listeningChoice == .original }
        #expect(lab.viewModel.context.viewState.listeningChoice == .original)
        #expect(lab.viewModel.context.viewState.capsule.current
            == .stopped(language: "uk", producer: NativeCallAssistantsLabBackend.bohdanAgent,
                                   owner: NativeCallAssistantsLabBackend.bohdan, reason: .limit))
    }

    /// Row 6 (ADR-0094 D6): the owner of the lane you hear left the call; its assistant leaves too, and you are back on
    /// the original with "The owner left · Continue", from its last document.
    @Test
    func theOwnerLeavingStopsTheLaneYouHearWithItsReason() async {
        let clock = CallTestClock()
        let lab = makeLab(.group, clock: clock)
        await waitUntil { lab.viewModel.context.viewState.agentCenter.isAvailable }
        lab.backend.startForeignTranslation()
        await waitUntil { lab.viewModel.context.viewState.translation.options.contains { $0.language == "uk" } }
        lab.viewModel.context.send(viewAction: .setListeningChoice(.language("uk")))

        lab.backend.stopForeignTranslation(reason: .ownerLeft)
        await runOutTheHold(of: lab, on: clock)
        await waitUntil { lab.viewModel.context.viewState.listeningChoice == .original }
        await waitUntil { lab.viewModel.context.viewState.capsule.current?.action == .continueTranslation(language: "uk") }

        #expect(lab.viewModel.context.viewState.capsule.current
            == .stopped(language: "uk", producer: NativeCallAssistantsLabBackend.bohdanAgent,
                                   owner: NativeCallAssistantsLabBackend.bohdan, reason: .ownerLeft))
    }

    /// Scenario 5.2: the chat's tool switches translation on at the call's start, and says so with "Cancel".
    @Test
    func theChatsToolSwitchesTranslationOnAtTheStart() async {
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        let backend = NativeCallAssistantsLabBackend(cast: .onePerson, role: .moderator, latency: .none,
                                                     tool: NativeCallTranslationTool(isEnabled: true, language: "uk", translatesIfNobodyDoes: true),
                                                     joinDuration: .milliseconds(10))
        let lab = NativeCallAssistantsLiveLab(backend: backend)
        await waitUntil { lab.viewModel.context.viewState.capsule.current != nil }

        #expect(lab.viewModel.context.viewState.capsule.current == .toolSwitchedOn(language: "uk"))
        await waitUntil { lab.viewModel.context.viewState.translation.listeningLanguage == "uk" }
        #expect(lab.viewModel.context.viewState.translation.ownLanguage == "uk")
    }

    /// Agreed with Android, 2026-12-22: «Original» picked while the chat's tool waits for a translation ends the
    /// tool's say. One that comes is offered, and never starts playing by itself.
    @Test
    func pickingTheOriginalWithdrawsWhatTheChatsToolWaitsToPlay() async {
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        let backend = NativeCallAssistantsLabBackend(cast: .group, role: .moderator, latency: .none,
                                                     tool: NativeCallTranslationTool(isEnabled: true, language: "uk", translatesIfNobodyDoes: false))
        let lab = NativeCallAssistantsLiveLab(backend: backend)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.listeningFollow.pendingListen == "uk" }
        #expect(context.viewState.listeningFollow.pendingListen == "uk")

        context.send(viewAction: .setListeningChoice(.original))
        #expect(context.viewState.listeningFollow.pendingListen == nil)

        lab.backend.startForeignTranslation()
        await waitUntil { context.viewState.translation.options.contains { $0.language == "uk" } }
        #expect(context.viewState.translation.options.contains { $0.language == "uk" })
        #expect(context.viewState.listeningChoice == .original)
    }

    /// D10: the language you hear went before its stop was told: its speaker left the call first. The stop answers for it
    /// once: a later one mustn't.
    @Test
    func aStopToldLaterAnswersForTheLanguageYouHeardOnce() {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        let (speaker, owner) = (NativeCallAssistantsLabBackend.mira, NativeCallAssistantsLabBackend.bohdan)
        func look(_ translation: SpiralAgentTranslation, isSpeakerThere: Bool) {
            var agents = NativeCallAgents.make(participants: context.viewState.participants,
                                               documents: [NativeCallAssistantsLabBackend.bohdanAgent: .make(translation: translation)])
            if !isSpeakerThere { agents.roster.speakers.removeAll { $0 == speaker } }
            lab.viewModel.nativeCallSession(lab.session, didChangeAgents: agents)
        }
        let producing = SpiralAgentTranslation.producing("uk", speakers: [speaker], owner: owner)
        look(producing, isSpeakerThere: true)
        context.send(viewAction: .setListeningChoice(.language("uk")))
        look(producing, isSpeakerThere: true) // The look that follows a pick.
        #expect(context.viewState.translation.listeningLanguage == "uk")

        look(producing, isSpeakerThere: false)
        #expect(context.viewState.listeningFollow.droppedLanguage == "uk")
        #expect(context.viewState.stoppedTrackLanguages.isEmpty)

        look(.make(isActive: false, forLanguage: "uk", owner: owner, stoppedReason: .ownerStopped), isSpeakerThere: false)
        #expect(context.viewState.listeningFollow.droppedLanguage == nil)
        #expect(context.viewState.stoppedTrackLanguages == ["uk"])
    }

    /// 1.0.5 (SDK spiral.12): a language tapped just as its assistant stopped is held a moment for a standby, then goes back
    /// to the original; when somebody translates into it later, it is offered and never starts by itself.
    @Test
    func aLanguagePickedAsItStopsGoesBackToTheOriginal() async {
        let clock = CallTestClock()
        let lab = makeLab(.group, clock: clock)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        lab.backend.startForeignTranslation()
        await waitUntil { context.viewState.translation.options.contains { $0.language == "uk" } }
        lab.backend.stopForeignTranslation(reason: .ownerStopped)
        await waitUntil { !context.viewState.translation.options.contains { $0.language == "uk" } }

        context.send(viewAction: .setListeningChoice(.language("uk")))
        #expect(context.viewState.listeningChoice == .language("uk"))
        #expect(context.viewState.listeningFollow.takeoverLanguage == "uk")

        await runOutTheHold(of: lab, on: clock)
        await waitUntil { context.viewState.listeningChoice == .original }
        #expect(context.viewState.listeningChoice == .original)
        #expect(context.viewState.listeningFollow.pendingListen == nil)

        lab.backend.startForeignTranslation()
        await waitUntil { context.viewState.translation.options.contains { $0.language == "uk" } }
        #expect(context.viewState.listeningChoice == .original)
    }

    /// REC through a whole call: someone else's recorder lights it, and it goes when that one stops.
    @Test
    func recGoesWithTheRecorder() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.isRecording }
        #expect(context.viewState.isRecording)

        lab.backend.stopForeignRecording()
        await waitUntil { !context.viewState.isRecording }
        #expect(!context.viewState.isRecording)
    }

    /// L2: in a group, the capsule shows the assistant producing what you hear — Bohdan's Ukrainian, not Mira's English.
    @Test
    func theCapsuleShowsTheProducerOfWhatYouHear() async {
        let lab = makeLab(.group)
        await waitUntil { lab.viewModel.context.viewState.agentCenter.isAvailable }
        #expect(lab.viewModel.context.viewState.agentBlock?.agentUserID == NativeCallAssistantsLabBackend.miraAgent)

        lab.backend.startForeignTranslation()
        await waitUntil { lab.viewModel.context.viewState.translation.options.contains { $0.language == "uk" } }
        lab.viewModel.context.send(viewAction: .setListeningChoice(.language("uk")))

        #expect(lab.viewModel.context.viewState.agentBlock?.agentUserID == NativeCallAssistantsLabBackend.bohdanAgent)
    }

    /// L1: the language picked in the sheet is the one your assistant produces, and the one you hear.
    @Test
    func changingYourLanguageMovesYourTranslationToIt() async {
        let lab = makeLab(.onePerson)
        await waitForYourAssistant(lab.viewModel.context)
        lab.viewModel.context.send(viewAction: .produceTranslation)
        await waitUntil(seconds: 8) { lab.viewModel.context.viewState.translation.listeningLanguage == "uk" }

        lab.viewModel.context.send(viewAction: .setMyLanguage("de"))
        await waitUntil(seconds: 8) { lab.viewModel.context.viewState.translation.ownLanguage == "de" }

        #expect(lab.viewModel.context.viewState.translation.ownLanguage == "de")
        await waitUntil { lab.viewModel.context.viewState.translation.listeningLanguage == "de" }
        #expect(lab.viewModel.context.viewState.listeningChoice == .language("de"))
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// L4.3: a language someone else already translates everyone into is heard, free — your assistant isn't called.
    @Test
    func aLanguageAlreadyTranslatedIsHeardNotProducedAgain() async {
        let lab = makeLab(.group)
        await waitUntil { lab.viewModel.context.viewState.agentCenter.isAvailable }
        lab.viewModel.context.send(viewAction: .setMyLanguage("en"))
        #expect(lab.viewModel.context.viewState.translation.production == nil)

        lab.viewModel.context.send(viewAction: .produceTranslation)

        #expect(lab.viewModel.context.viewState.listeningChoice == .language("en"))
        #expect(lab.viewModel.context.viewState.attachesSent.isEmpty)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// Operator, 2026-11-15: Start in a 1:1 with someone who speaks the language «Translate into» names asks the platform
    /// for nothing — it would only stand by — and the sheet says why in the buttons' place. «Got it» brings the buttons
    /// back with translation off. Since 1.0.3 the Translation button itself only brings its question back: the card
    /// comes from Start (operator, 2026-11-21).
    @Test
    func translationIntoALanguageEveryoneSpeaksSendsNothingAndSaysWhy() async throws {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        // John speaks English.
        context.send(viewAction: .setMyLanguage("en"))
        context.send(viewAction: .showAgentCenter)

        context.send(viewAction: .tapAssistantJob(.translation))
        #expect(context.assistantConfirmation == .start(.translation))
        #expect(context.viewState.attachesSent.isEmpty)

        context.send(viewAction: .produceTranslation)

        #expect(context.assistantConfirmation == .nothingToTranslate)
        #expect(context.isAgentCenterPresented)
        #expect(context.viewState.attachesSent.isEmpty)
        #expect(lab.backend.ownSession == nil)
        let card = try #require(NativeCallAssistantsCopy.nothingToTranslateCard(context.viewState.translation, context: context))
        #expect(card.title == UntranslatedL10n.screenNativeCallAssistantsNothingToTranslateOne("John", NativeCallTranslationCopy.languageName("en")))
        #expect(card.detail == UntranslatedL10n.screenNativeCallAssistantsNothingToTranslateDetail)

        // «Got it».
        context.assistantConfirmation = nil
        #expect(context.viewState.agents.ownAgents.first?.shown.isTranslating != true)
        #expect(lab.backend.ownSession == nil)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// The card closes on its own once there is something to translate: here «Translate into» moved to Ukrainian.
    @Test
    func theNothingToTranslateCardClosesOnceSomeoneNeedsTheLanguage() async {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        context.send(viewAction: .setMyLanguage("en"))
        context.send(viewAction: .showAgentCenter)
        context.send(viewAction: .produceTranslation)
        #expect(context.assistantConfirmation == .nothingToTranslate)

        context.send(viewAction: .setMyLanguage("uk"))

        #expect(context.assistantConfirmation == nil)
        #expect(lab.backend.ownSession == nil)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// Someone else in the group speaks another language: the button only picks Translation (1.0.3, pick C), and its
    /// question's Start brings your assistant.
    @Test
    func translationIntoALanguageSomeoneLacksStartsFromItsQuestion() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        // Mira speaks English, Alex German, Bohdan Ukrainian.
        context.send(viewAction: .setMyLanguage("uk"))
        context.send(viewAction: .showAgentCenter)

        context.send(viewAction: .tapAssistantJob(.translation))
        #expect(context.assistantConfirmation == .start(.translation))
        #expect(context.viewState.attachesSent.isEmpty)

        context.send(viewAction: .produceTranslation)
        await waitUntil { lab.backend.ownSession != nil }
        #expect(lab.backend.ownSession != nil)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// D6 (dev walk, 403): once the five-second event about a stopped lane is gone, the 文A menu still offers it as a
    /// stopped track; its «Продолжить» brings your own assistant, and the track goes once its lane runs.
    @Test
    func aStoppedLaneStaysInTheMenuAfterTheEventAndContinues() async {
        let clock = CallTestClock()
        let lab = makeLab(.group, clock: clock)
        await waitUntil { lab.viewModel.context.viewState.agentCenter.isAvailable }
        lab.backend.startForeignTranslation()
        await waitUntil { lab.viewModel.context.viewState.translation.options.contains { $0.language == "uk" } }
        lab.viewModel.context.send(viewAction: .setListeningChoice(.language("uk")))
        clock.advance(by: NativeCallCapsuleQueue.duration)
        await waitUntil { lab.viewModel.context.viewState.capsule.current == nil }

        lab.backend.stopForeignTranslation(reason: .aiLimit)
        await waitUntil { lab.viewModel.context.viewState.capsule.current?.action == .continueTranslation(language: "uk") }
        clock.advance(by: NativeCallCapsuleQueue.duration)
        await waitUntil { lab.viewModel.context.viewState.capsule.current == nil }
        #expect(lab.viewModel.context.viewState.capsule.current == nil)
        #expect(lab.viewModel.context.viewState.translation.menu.contains(.stopped(language: "uk", canContinue: true)))

        lab.viewModel.context.send(viewAction: .continueTranslation(language: "uk"))
        await waitUntil(seconds: 8) { lab.viewModel.context.viewState.translation.ownLanguage == "uk" }
        let state = lab.viewModel.context.viewState
        #expect(state.translation.ownLanguage == "uk")
        #expect(state.stoppedTrackLanguages.isEmpty)
        #expect(!state.translation.menu.contains(.stopped(language: "uk", canContinue: true)))
    }

    /// D6 with 403 b (pre-merge review): «Продолжить» on a stopped track in a language that isn't yours produces THAT
    /// language — it becomes yours, as the language you choose to hear does — not yours, which may need no production
    /// at all (a dead tap). The track goes once acted on.
    @Test
    func continuingAStoppedTrackInAnotherLanguageProducesThatLanguage() async {
        let clock = CallTestClock()
        let lab = makeLab(.group, clock: clock)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        context.send(viewAction: .setMyLanguage("de"))
        await waitUntil { lab.backend.publishedLanguage == "de" }
        lab.backend.startForeignTranslation()
        await waitUntil { context.viewState.translation.options.contains { $0.language == "de" } }
        context.send(viewAction: .setListeningChoice(.language("de")))
        lab.backend.stopForeignTranslation(reason: .aiLimit)
        await waitUntil { context.viewState.stoppedTrackLanguages == ["de"] }
        await runOutTheHold(of: lab, on: clock)
        await waitUntil { context.viewState.listeningChoice == .original }
        context.send(viewAction: .setMyLanguage(nil))
        #expect(context.viewState.myLanguage == "uk")

        context.send(viewAction: .continueTranslation(language: "de"))
        #expect(context.viewState.stoppedTrackLanguages.isEmpty)
        #expect(context.viewState.myLanguage == "de")
        await waitUntil(seconds: 8) { context.viewState.translation.ownLanguage == "de" }

        #expect(context.viewState.translation.ownLanguage == "de")
        await waitUntil { context.viewState.listeningChoice == .language("de") }
        #expect(context.viewState.listeningChoice == .language("de"))
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// D10 (dev walk, 403): you stop your own translation while someone else's assistant stands by in that language. It
    /// takes over; you stay on the language throughout, the button keeps its code, and its lane is no "free" news.
    @Test
    func stoppingYourOwnTranslationKeepsTheLanguageWhileAStandbyTakesOver() async {
        let clock = CallTestClock()
        let lab = makeLab(.group, clock: clock)
        await waitUntil { lab.viewModel.context.viewState.agentCenter.isAvailable }
        lab.backend.takeoverDuration = .milliseconds(300)
        lab.backend.startForeignStandby()
        lab.viewModel.context.send(viewAction: .produceTranslation)
        await waitUntil(seconds: 8) { lab.viewModel.context.viewState.translation.ownLanguage == "uk" }
        await waitUntil { lab.viewModel.context.viewState.translation.listeningLanguage == "uk" }
        await waitUntil { lab.viewModel.context.viewState.capsule.current != nil }
        clock.advance(by: NativeCallCapsuleQueue.duration)
        await waitUntil { lab.viewModel.context.viewState.capsule.current == nil }

        lab.viewModel.context.send(viewAction: .toggleAssistantJob(.translation))
        await waitUntil { lab.viewModel.context.viewState.translation.ownLanguage == nil }
        // The gap: no lane in the language, and still the language chosen and shown.
        #expect(lab.viewModel.context.viewState.listeningChoice == .language("uk"))
        #expect(lab.viewModel.context.viewState.translation.listeningLanguage == "uk")

        await waitUntil { lab.viewModel.context.viewState.translation.options.first { $0.language == "uk" }?.producers == [NativeCallAssistantsLabBackend.bohdanAgent] }
        let state = lab.viewModel.context.viewState
        #expect(state.translation.options.first { $0.language == "uk" }?.producers == [NativeCallAssistantsLabBackend.bohdanAgent])
        #expect(state.listeningChoice == .language("uk"))
        #expect(state.translation.listeningLanguage == "uk")
        #expect(state.listeningFollow.takeoverLanguage == nil)
        #expect(state.capsule.current == nil)
        // Its lane is no news: you were already on the language (Mira's English is, never having been seen).
        #expect(state.translation.options.first { $0.language == "uk" }?.isNew == false)
    }

    /// D10 (pre-merge review): the lane you hear is someone else's and it stops; your own assistant stands by in that
    /// language and takes it over a moment later. You stay on the language throughout, and hear yours.
    @Test
    func yourStandbyTakingOverSomeoneElsesStoppedLaneKeepsYouOnTheLanguage() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        lab.backend.takeoverDuration = .milliseconds(300)
        lab.backend.startOwnStandby()
        await waitUntil { context.viewState.agents.ownAgents.first?.live.isStandby == true }
        await waitUntil { context.viewState.translation.options.contains { $0.language == "uk" } }
        context.send(viewAction: .setListeningChoice(.language("uk")))

        lab.backend.stopForeignTranslation(reason: .ownerStopped)
        await waitUntil { !context.viewState.translation.options.contains { $0.language == "uk" } }
        // The gap: nobody airs Ukrainian, and it is still the language chosen and shown.
        #expect(context.viewState.listeningChoice == .language("uk"))
        #expect(context.viewState.translation.listeningLanguage == "uk")

        await waitUntil { context.viewState.translation.ownLanguage == "uk" }
        #expect(context.viewState.translation.ownLanguage == "uk")
        #expect(context.viewState.listeningChoice == .language("uk"))
        #expect(context.viewState.translation.listeningLanguage == "uk")
    }

    /// D10: your standby takes the stopped lane over only after the takeover window (the sweeper's late case): you fall
    /// back to the original meanwhile, and its lanes bring you back to the language.
    @Test
    func yourStandbyTakingOverLateBringsYouBackToTheLanguage() async {
        let clock = CallTestClock()
        let lab = makeLab(.group, clock: clock)
        let context = lab.viewModel.context
        lab.backend.takeoverDuration = .seconds(1)
        await waitUntil { context.viewState.agentCenter.isAvailable }
        lab.backend.startOwnStandby()
        await waitUntil { context.viewState.agents.ownAgents.first?.live.isStandby == true }
        await waitUntil { context.viewState.translation.options.contains { $0.language == "uk" } }
        context.send(viewAction: .setListeningChoice(.language("uk")))

        lab.backend.stopForeignTranslation(reason: .ownerStopped)
        await runOutTheHold(of: lab, on: clock)
        await waitUntil { context.viewState.listeningChoice == .original }
        #expect(context.viewState.listeningChoice == .original)

        await waitUntil(seconds: 6) { context.viewState.listeningChoice == .language("uk") }
        #expect(context.viewState.translation.ownLanguage == "uk")
        #expect(context.viewState.listeningChoice == .language("uk"))
    }

    /// D10: with nobody to take over, your own stop falls back to the original once the takeover window runs out.
    @Test
    func stoppingYourOwnTranslationWithNobodyToTakeOverFallsBackToTheOriginal() async {
        let clock = CallTestClock()
        let lab = makeLab(.group, clock: clock)
        await waitUntil { lab.viewModel.context.viewState.agentCenter.isAvailable }
        lab.viewModel.context.send(viewAction: .produceTranslation)
        await waitUntil(seconds: 8) { lab.viewModel.context.viewState.translation.listeningLanguage == "uk" }

        lab.viewModel.context.send(viewAction: .toggleAssistantJob(.translation))
        await waitUntil { lab.viewModel.context.viewState.translation.ownLanguage == nil }
        #expect(lab.viewModel.context.viewState.listeningChoice == .language("uk"))

        await runOutTheHold(of: lab, on: clock)
        await waitUntil { lab.viewModel.context.viewState.listeningChoice == .original }
        #expect(lab.viewModel.context.viewState.listeningChoice == .original)
        #expect(lab.viewModel.context.viewState.translation.listeningLanguage == nil)
    }

    /// D10 (dev walk, 403): someone else's assistant on standby (`active: false`, `lanes: []`, `for_language` set) reads
    /// «В резерве · украинский» in «В звонке» and on its page, and no surface — its page's buttons, the capsule — shows it
    /// as translating.
    @Test
    func someoneElsesStandbyReadsAsStandbyNotTranslating() async {
        let lab = makeLab(.group)
        await waitUntil { lab.viewModel.context.viewState.agentCenter.isAvailable }
        lab.backend.startForeignStandby()
        await waitUntil { lab.viewModel.context.viewState.agents.agents.contains { $0.mxid == NativeCallAssistantsLabBackend.bohdanAgent } }

        let context = lab.viewModel.context
        guard let standby = context.viewState.agents.agents.first(where: { $0.mxid == NativeCallAssistantsLabBackend.bohdanAgent }) else {
            Issue.record("Bohdan's assistant isn't in the call")
            return
        }
        let ukrainian = NativeCallAgentStatusCopy.languageList(["uk"], catalog: context.viewState.agents.panel.catalog)
        #expect(standby.shown.isStandby)
        #expect(NativeCallAssistantsCopy.foreignStatus(standby, context: context) == UntranslatedL10n.screenNativeCallAssistantsForeignStandby(ukrainian))
        #expect(NativeCallAssistantsCopy.foreignRows(standby, context: context).map(\.title) == [UntranslatedL10n.screenNativeCallAssistantsForeignStandby(ukrainian)])
        #expect(standby.shown.event == .idle(role: nil, languages: []))
        #expect(NativeCallAgentPillContent(NativeCallAgentBlockState(standby, among: context.viewState.agents.agents)).chip == nil)
    }

    /// L11 (operator, 2026-11-11): in the private call «Перевод» while talking opens the neighbour's language, preselected;
    /// the pick turns the talk off, then the interpreter on — in that order. «Разговор» while interpreting turns the
    /// translation off, waits for the runtime to leave the interpreter, then turns the talk on.
    @Test
    func inThePrivateCallOneTapSwitchesBetweenTalkAndInterpreter() async {
        let lab = makeLab(.privateCall)
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        await waitUntil { context.viewState.agentCenter.isAvailable && own()?.shown.isConversationActive == true }
        #expect(own()?.shown.isConversationActive == true)

        context.send(viewAction: .toggleAssistantJob(.translation))
        #expect(context.viewState.bindings.isNeighbourLanguagePresented)
        #expect(lab.backend.writeLog.isEmpty)

        context.send(viewAction: .setNeighbourLanguage("fr"))
        #expect(context.viewState.switchingAssistantJob == .translation)
        await waitUntil(seconds: 8) { own()?.shown.languages == ["uk", "fr"] && own()?.control?.translation.isSyncing == false }
        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr"])
        #expect(own()?.shown.isConversationActive == false)
        #expect(context.viewState.switchingAssistantJob == nil)

        context.send(viewAction: .toggleAssistantJob(.conversation))
        #expect(context.viewState.switchingAssistantJob == .conversation)
        await waitUntil(seconds: 15) { own()?.shown.isConversationActive == true && lab.backend.writeLog.count == 4 }
        await waitUntil { context.viewState.switchingAssistantJob == nil }
        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr", "translation off", "conversation on"])
        #expect(own()?.shown.isConversationActive == true)
        #expect(own()?.shown.isTranslating == false)
        #expect(context.viewState.agentCenter.lastError == nil)
    }

    /// S1: «Я говорю» changed while the pocket interpreter runs re-sends the pair with the new side; picking the
    /// neighbour's language as yours swaps the two sides, so the pair is never one language twice.
    @Test
    func changingMyLanguageInThePrivateCallMovesThePairAndNeverDoublesIt() async {
        let lab = makeLab(.privateCall)
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        await waitUntil { context.viewState.agentCenter.isAvailable && own()?.shown.isConversationActive == true }
        context.send(viewAction: .setNeighbourLanguage("fr"))
        await waitUntil(seconds: 8) { own()?.shown.languages == ["uk", "fr"] && context.viewState.switchingAssistantJob == nil }
        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr"])

        context.send(viewAction: .setMyLanguage("de"))
        await waitUntil(seconds: 8) { own()?.shown.languages == ["de", "fr"] }
        #expect(lab.backend.writeLog.last == "translation pocket de fr")
        #expect(context.viewState.neighbourLanguage == "fr")

        context.send(viewAction: .setMyLanguage("fr"))
        await waitUntil(seconds: 8) { own()?.shown.languages == ["fr", "de"] }
        #expect(lab.backend.writeLog.last == "translation pocket fr de")
        #expect(context.viewState.myLanguageCode == "fr")
        #expect(context.viewState.neighbourLanguage == "de")
        #expect(context.viewState.agentCenter.lastError == nil)

        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        NativeCallAssistantsLiveLab.myLanguageStore.setNeighbourLanguage("fr")
    }

    /// DEBT B21: «Я говорю» picked while the talk→interpreter switch runs — the interpreter isn't on yet, so the pick
    /// sends nothing then — still ends with the pair the sheet shows: it is sent once the switch's pair lands.
    @Test
    func myLanguagePickedDuringTheSwitchToTheInterpreterIsSentAfterIt() async {
        let lab = makeLab(.privateCall, latency: .short)
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        await waitUntil { context.viewState.agentCenter.isAvailable && own()?.shown.isConversationActive == true }

        context.send(viewAction: .setNeighbourLanguage("fr"))
        #expect(context.viewState.switchingAssistantJob == .translation)
        context.send(viewAction: .setMyLanguage("de"))

        await waitUntil(seconds: 8) { own()?.shown.languages == ["de", "fr"] && own()?.control?.translation.isSyncing == false }
        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr", "translation pocket de fr"])
        #expect(context.viewState.myLanguageCode == "de")
        #expect(context.viewState.neighbourLanguage == "fr")
        #expect(context.viewState.agentCenter.lastError == nil)

        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        NativeCallAssistantsLiveLab.myLanguageStore.setNeighbourLanguage("fr")
    }

    /// The pair is told to the Agent Center while the sheet shows it, and taken back once a person ends the assistant's
    /// page: a write that lands later must not send it again. Not before the roster has told Rust of that person, or Rust
    /// would drop a pair it still owes; the session tells the participants first.
    @Test
    func thePairIsTakenBackWhenThePageEnds() async {
        let lab = makeLab(.privateCall)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable && context.viewState.agents.ownAgents.first?.control != nil }
        context.send(viewAction: .setNeighbourLanguage("fr"))
        #expect(lab.viewModel.toldPocketPair?.pair == ["uk", "fr"])

        let person = NativeCallParticipant(id: "@john:DEVICE", userID: NativeCallAssistantsLabBackend.john, role: .human, mediaState: .connected,
                                           isSpeaking: false, isAudioEnabled: true, isLocal: false)
        lab.viewModel.nativeCallSession(lab.session, didChangeParticipants: context.viewState.participants + [person])
        #expect(!context.viewState.isAssistantPage)
        #expect(lab.viewModel.toldPocketPair?.pair == ["uk", "fr"], "the roster hasn't told of them yet")

        lab.viewModel.nativeCallSession(lab.session, didChangeAgents: .make(participants: context.viewState.participants))
        #expect(lab.viewModel.toldPocketPair == nil)
        NativeCallAssistantsLiveLab.myLanguageStore.setNeighbourLanguage("fr")
    }

    /// What Rust is told, and in which order, when a person joins the assistant's page and leaves it: of them first, by
    /// `settle`, then once that the pair is gone; and the pair again when they left. In another order Rust drops a pair it
    /// still owes.
    @Test
    func rustHearsOfAPersonBeforeThePairIsGone() async {
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        let center = ListeningAgentCenter(config: .init(roomId: NativeCallAssistantsLabBackend.roomID, isConfigured: true))
        let lab = NativeCallAssistantsLiveLab(backend: NativeCallAssistantsLabBackend(cast: .privateCall, role: .moderator, latency: .none, joinDuration: .milliseconds(10)),
                                              center: center)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable && context.viewState.agents.ownAgents.first?.control != nil }
        context.send(viewAction: .setNeighbourLanguage("fr"))
        #expect(center.told.last == "pair uk fr")

        // From here nothing waits, so the lab's own roster doesn't come in between.
        let alone = context.viewState.participants
        let person = NativeCallParticipant(id: "@john:DEVICE", userID: NativeCallAssistantsLabBackend.john, role: .human, mediaState: .connected,
                                           isSpeaking: false, isAudioEnabled: true, isLocal: false)
        center.told = []
        lab.viewModel.nativeCallSession(lab.session, didChangeParticipants: alone + [person])
        #expect(center.told.isEmpty, "not before Rust has heard of them")
        lab.viewModel.nativeCallSession(lab.session, didChangeAgents: .make(participants: alone + [person]))
        #expect(center.told == ["settle", "pair none"])

        center.told = []
        lab.viewModel.nativeCallSession(lab.session, didChangeParticipants: alone)
        lab.viewModel.nativeCallSession(lab.session, didChangeAgents: .make(participants: alone))
        #expect(center.told == ["pair uk fr", "settle"], "told again, once")
        NativeCallAssistantsLiveLab.myLanguageStore.setNeighbourLanguage("fr")
    }

    /// DEBT B21: two quick «Я говорю» picks while the interpreter runs — the second arrives while the first is written,
    /// and the in-flight write takes no second one — end on the last pick, not the first.
    @Test
    func aSecondQuickPickOfMyLanguageIsNotLost() async {
        let lab = makeLab(.privateCall, latency: .short)
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        await waitUntil { context.viewState.agentCenter.isAvailable && own()?.shown.isConversationActive == true }
        context.send(viewAction: .setNeighbourLanguage("fr"))
        await waitUntil(seconds: 8) { own()?.shown.languages == ["uk", "fr"] && context.viewState.switchingAssistantJob == nil }

        context.send(viewAction: .setMyLanguage("de"))
        context.send(viewAction: .setMyLanguage("es"))

        await waitUntil(seconds: 8) { own()?.shown.languages == ["es", "fr"] && own()?.control?.translation.isSyncing == false }
        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr", "translation pocket de fr", "translation pocket es fr"])
        #expect(context.viewState.myLanguageCode == "es")
        #expect(context.viewState.agentCenter.lastError == nil)

        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        NativeCallAssistantsLiveLab.myLanguageStore.setNeighbourLanguage("fr")
    }

    /// A swipe-down closes the sheet on any page: the neighbour's language or the pick of an assistant. Opened again,
    /// it starts on its own page, not on the stale one.
    @Test
    func dismissingTheSheetClearsThePageItWasOn() async {
        let lab = makeLab(.privateCall)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable && context.viewState.agents.ownAgents.first?.shown.isConversationActive == true }
        context.send(viewAction: .toggleAssistantJob(.translation))
        #expect(context.viewState.bindings.isNeighbourLanguagePresented)

        context.send(viewAction: .dismissAgentCenter)
        #expect(!context.viewState.bindings.isNeighbourLanguagePresented)

        let several = makeLab(.onePerson)
        several.backend.hasSeveralAssistants = true
        await several.controller.reloaded()
        await waitUntil { several.viewModel.context.viewState.agents.panel.candidates.count > 1 }
        several.viewModel.context.send(viewAction: .toggleAssistantJob(.summary))
        #expect(several.viewModel.context.viewState.bindings.assistantPickerJob == .summary)

        several.viewModel.context.send(viewAction: .dismissAgentCenter)
        #expect(several.viewModel.context.viewState.bindings.assistantPickerJob == nil)
    }

    /// L11 (pre-merge review): while a one-tap switch runs its two writes, the other button can't race them — a tap on
    /// «Разговор» mid-switch to the interpreter (or on «Перевод» mid-switch to the talk) does nothing.
    @Test
    func theOtherButtonCantRaceASwitch() async {
        let lab = makeLab(.privateCall)
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        await waitUntil { context.viewState.agentCenter.isAvailable && own()?.shown.isConversationActive == true }

        context.send(viewAction: .setNeighbourLanguage("fr"))
        context.send(viewAction: .toggleAssistantJob(.conversation))
        await waitUntil(seconds: 8) { own()?.shown.languages == ["uk", "fr"] && context.viewState.switchingAssistantJob == nil }
        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr"])
        #expect(context.viewState.agentCenter.lastError == nil)

        context.send(viewAction: .toggleAssistantJob(.conversation))
        context.send(viewAction: .toggleAssistantJob(.translation))
        await waitUntil(seconds: 15) { own()?.shown.isConversationActive == true && context.viewState.switchingAssistantJob == nil }
        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr", "translation off", "conversation on"])
        #expect(context.viewState.agentCenter.lastError == nil)
    }

    /// L11 (pre-merge review): the switch to the talk waits up to ten seconds for the runtime; the call ending meanwhile
    /// ends the switch — no write lands after it.
    @Test
    func aSwitchDoesntOutliveTheCall() async {
        let lab = makeLab(.privateCall, syncDuration: .milliseconds(300))
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable && context.viewState.agents.ownAgents.first?.shown.isConversationActive == true }
        context.send(viewAction: .setNeighbourLanguage("fr"))
        await waitUntil(seconds: 8) {
            context.viewState.agents.ownAgents.first?.control?.translation.isSyncing == false && context.viewState.switchingAssistantJob == nil
        }

        context.send(viewAction: .toggleAssistantJob(.conversation))
        await waitUntil { lab.backend.writeLog.count == 3 }
        #expect(context.viewState.switchingAssistantJob == .conversation, "the switch waits for the runtime to leave the interpreter")
        lab.viewModel.stop()
        #expect(lab.backend.ownSession?.isModeTranslating == true, "the call ended first")
        // Once the runtime has left the interpreter, a switch still going would write the talk on.
        await waitUntil { lab.backend.ownSession?.isModeTranslating == false }
        try? await Task.sleep(for: .milliseconds(200))

        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr", "translation off"])
        #expect(context.viewState.switchingAssistantJob == nil)
    }

    /// L12 (operator's option A): while the pocket interpreter runs, the assistant's avatar carries «文 FR» — the
    /// neighbour's language only, ringed while its mode syncs — and the page says no "UA · FR" pair; it goes when the
    /// translation stops.
    @Test
    func thePrivateCallsAvatarCarriesTheNeighboursLanguageOnly() async {
        let lab = makeLab(.privateCall, syncDuration: .milliseconds(1200))
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable && context.viewState.agents.ownAgents.first?.shown.isConversationActive == true }
        #expect(context.viewState.interpreterBadge == nil)

        context.send(viewAction: .setNeighbourLanguage("fr"))
        await waitUntil(seconds: 6) { context.viewState.interpreterBadge != nil }
        #expect(context.viewState.interpreterBadge == NativeCallAvatarBadge(language: "fr", isPending: true))
        await waitUntil(seconds: 6) { context.viewState.interpreterBadge?.isPending == false }
        #expect(context.viewState.interpreterBadge == NativeCallAvatarBadge(language: "fr", isPending: false))
        #expect(context.viewState.agentBlock.flatMap { NativeCallAgentStatusCopy.assistantPageLine($0.event) } == nil)

        guard let control = context.viewState.agents.ownAgents.first?.control else {
            Issue.record("Your assistant isn't in the call")
            return
        }
        context.send(viewAction: .disableAgentTranslation(sessionID: control.sessionID))
        await waitUntil(seconds: 6) { context.viewState.interpreterBadge == nil }
        #expect(context.viewState.interpreterBadge == nil)
    }

    /// Question 407: the person beside you must hear the translation. Moved to the earpiece, the call goes back to
    /// the speaker once the pocket interpreter runs (1.0.5: not at the tap), and the translation running never moves it again.
    @Test
    func thePocketInterpreterMovesTheCallFromTheEarpieceToTheSpeakerOnce() async {
        let routing = NativeCallAudioRoutingRecorder()
        let lab = makeLab(.privateCall, audioRouting: routing)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable && context.viewState.agents.ownAgents.first?.shown.isConversationActive == true }
        #expect(context.viewState.isSpeakerEnabled, "the private call starts on the speaker")
        context.send(viewAction: .toggleSpeaker)
        #expect(!context.viewState.isSpeakerEnabled)

        context.send(viewAction: .setNeighbourLanguage("fr"))
        #expect(!context.viewState.isSpeakerEnabled, "asked for, it doesn't run yet")
        await waitUntil(seconds: 8) { context.viewState.isSpeakerEnabled && context.viewState.switchingAssistantJob == nil }

        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr"])
        #expect(routing.speakerRequests == [false, true])
        #expect(context.viewState.isSpeakerEnabled)
    }

    /// Question 407: the earpiece picked after the interpreter started is kept while it runs, another neighbour's
    /// language picked included.
    @Test
    func anEarpiecePickedAfterTheInterpreterStartsIsKept() async {
        let routing = NativeCallAudioRoutingRecorder()
        let lab = makeLab(.privateCall, audioRouting: routing)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable && context.viewState.agents.ownAgents.first?.shown.isConversationActive == true }
        context.send(viewAction: .toggleSpeaker)
        context.send(viewAction: .setNeighbourLanguage("fr"))
        await waitUntil(seconds: 8) { context.viewState.isSpeakerEnabled && context.viewState.switchingAssistantJob == nil }
        context.send(viewAction: .toggleSpeaker)
        #expect(!context.viewState.isSpeakerEnabled)

        context.send(viewAction: .setNeighbourLanguage("de"))
        await waitUntil(seconds: 8) {
            let own = context.viewState.agents.ownAgents.first
            return own?.live.languages == ["uk", "de"] && own?.control?.translation.isSyncing == false
        }

        #expect(context.viewState.agents.ownAgents.first?.shown.languages == ["uk", "de"])
        #expect(routing.speakerRequests == [false, true, false])
        #expect(!context.viewState.isSpeakerEnabled)
        NativeCallAssistantsLiveLab.myLanguageStore.setNeighbourLanguage("fr")
    }

    /// 1.0.5: the output picked while the interpreter is on its way stands, another neighbour's language picked after it
    /// included.
    @Test
    func anOutputPickedWhileTheInterpreterStartsStandsThroughAnotherPick() async {
        let routing = NativeCallAudioRoutingRecorder()
        let lab = makeLab(.privateCall, latency: .short, audioRouting: routing)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable && context.viewState.agents.ownAgents.first?.shown.isConversationActive == true }

        context.send(viewAction: .setNeighbourLanguage("fr"))
        context.send(viewAction: .toggleSpeaker)
        #expect(!context.viewState.isSpeakerEnabled, "the earpiece, picked meanwhile")
        context.send(viewAction: .setNeighbourLanguage("de"))
        await waitUntil(seconds: 8) {
            let own = context.viewState.agents.ownAgents.first
            return own?.live.languages == ["uk", "de"] && own?.control?.translation.isSyncing == false
        }

        #expect(context.viewState.agents.ownAgents.first?.live.languages == ["uk", "de"])
        #expect(routing.speakerRequests == [false])
        #expect(!context.viewState.isSpeakerEnabled)
        NativeCallAssistantsLiveLab.myLanguageStore.setNeighbourLanguage("fr")
    }

    /// 1.0.5: a start that is refused leaves the assistant talking, and the call at the ear.
    @Test
    func aRefusedInterpreterLeavesTheCallAtTheEar() async {
        let routing = NativeCallAudioRoutingRecorder()
        let lab = makeLab(.privateCall, audioRouting: routing)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable && context.viewState.agents.ownAgents.first?.shown.isConversationActive == true }
        context.send(viewAction: .toggleSpeaker)
        lab.backend.nextFailure = .network
        context.send(viewAction: .setNeighbourLanguage("fr"))
        await waitUntil { context.viewState.agentCenter.lastError != nil }

        #expect(context.viewState.agentCenter.lastError != nil)
        #expect(context.viewState.agents.ownAgents.first?.live.isConversationActive == true)
        #expect(routing.speakerRequests == [false])
        #expect(!context.viewState.isSpeakerEnabled)
    }

    /// Question 407: headphones, Bluetooth or a car keep the interpreter's sound; it never moves to the speaker.
    @Test
    func headphonesKeepThePocketInterpreterOffTheSpeaker() async {
        let routing = NativeCallAudioRoutingRecorder()
        routing.hasExternalOutput = true
        let lab = makeLab(.privateCall, audioRouting: routing)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable && context.viewState.agents.ownAgents.first?.shown.isConversationActive == true }
        #expect(!context.viewState.isSpeakerEnabled)

        context.send(viewAction: .setNeighbourLanguage("fr"))
        await waitUntil(seconds: 8) { context.viewState.agents.ownAgents.first?.shown.languages == ["uk", "fr"] && context.viewState.switchingAssistantJob == nil }

        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr"])
        #expect(routing.speakerRequests.isEmpty)
        #expect(!context.viewState.isSpeakerEnabled)
    }

    /// Question 407: a car kit that does hands-free only counts as connected — the interpreter's sound stays in the car.
    @Test
    func aHandsFreeCarKitKeepsThePocketInterpreterOffTheSpeaker() async {
        let routing = NativeCallAudioRoutingRecorder()
        routing.hasHandsFreeInput = true
        let lab = makeLab(.privateCall, audioRouting: routing)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable && context.viewState.agents.ownAgents.first?.shown.isConversationActive == true }

        context.send(viewAction: .setNeighbourLanguage("fr"))
        await waitUntil(seconds: 8) { context.viewState.agents.ownAgents.first?.shown.languages == ["uk", "fr"] && context.viewState.switchingAssistantJob == nil }

        #expect(routing.speakerRequests.isEmpty)
        #expect(!context.viewState.isSpeakerEnabled)
    }

    /// L12, one visual everywhere: listening in Ukrainian, a speaker your translation covers carries «文 UA» on their
    /// avatar (the stage's or a tile's), read as "You hear them in Ukrainian"; one it doesn't cover carries nothing.
    @Test
    func aCoveredSpeakersAvatarCarriesTheBadgeAndAnUncoveredOneDoesnt() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        lab.backend.startForeignTranslation()
        await waitUntil { context.viewState.translation.options.contains { $0.language == "uk" } }
        #expect(context.viewState.avatarBadge(for: NativeCallAssistantsLabBackend.mira) == nil)

        context.send(viewAction: .setListeningChoice(.language("uk")))
        let covered = context.viewState.avatarBadge(for: NativeCallAssistantsLabBackend.mira)
        #expect(covered == NativeCallAvatarBadge(language: "uk", isPending: false, kind: .heardIn))
        #expect(covered?.accessibilityLabel == UntranslatedL10n.a11yNativeCallParticipantHeardIn(NativeCallTranslationCopy.languageName("uk")))
        // Bohdan's assistant covers Mira only; Bohdan speaks Ukrainian.
        #expect(context.viewState.avatarBadge(for: NativeCallAssistantsLabBackend.alex) == nil)
        #expect(context.viewState.avatarBadge(for: NativeCallAssistantsLabBackend.bohdan) == nil)
        #expect(context.viewState.avatarBadge(for: NativeCallAssistantsLabBackend.me) == nil)
        #expect(context.viewState.interpreterBadge == nil)
    }

    /// Question 404: Mira's assistant records the group call, so yours shows as covered by her; when hers stops,
    /// «Продовжити».
    @Test
    func someoneElsesRecordingCoversYoursUntilItStops() async {
        let lab = makeLab(.group)
        await waitUntil { lab.viewModel.context.viewState.recordingCover != nil }
        #expect(lab.viewModel.context.viewState.recordingCover
            == SpiralRecordingCover(agent: NativeCallAssistantsLabBackend.miraAgent, owner: NativeCallAssistantsLabBackend.mira, phase: .recording))

        lab.backend.stopForeignRecording()
        await waitUntil { lab.viewModel.context.viewState.recordingCover?.phase == .stopped }

        #expect(lab.viewModel.context.viewState.recordingCover
            == SpiralRecordingCover(agent: NativeCallAssistantsLabBackend.miraAgent, owner: NativeCallAssistantsLabBackend.mira, phase: .stopped))
    }

    /// Question 404, layout C: a tap on the covered «Записує» puts the card in the buttons' place — Mira by name, as
    /// the subject — and «Зрозуміло» brings the buttons back for good: nothing the platform says next reopens it.
    @Test
    func aTapOnTheCoveredRecordingOpensTheCardUntilGotIt() async throws {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.recordingCover?.phase == .recording }
        context.send(viewAction: .showAgentCenter)

        context.send(viewAction: .tapAssistantJob(.recording))

        #expect(context.assistantConfirmation == .recordingCovered)
        #expect(lab.backend.ownSession == nil)
        let card = try #require(NativeCallAssistantsCopy.recordingCoveredCard(context.viewState.recordingCover, context: context))
        #expect(card.title == UntranslatedL10n.screenNativeCallAssistantsRecordingCovered("Mira"))
        #expect(card.detail == UntranslatedL10n.screenNativeCallAssistantsRecordingCoveredCardDetail)

        // «Зрозуміло».
        context.assistantConfirmation = nil
        lab.backend.startForeignTranslation()
        await waitUntil { context.viewState.translation.options.contains { $0.language == "uk" } }

        #expect(context.assistantConfirmation == nil)
        #expect(context.viewState.recordingCover?.phase == .recording)
    }

    /// Question 404, layout C: hers stops while the card is open — the buttons come back, «Продовжити» among them, and
    /// the card can't be opened on a recording that isn't there.
    @Test
    func theirRecordingStoppingClosesTheCard() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.recordingCover?.phase == .recording }
        context.send(viewAction: .showAgentCenter)
        context.send(viewAction: .tapAssistantJob(.recording))
        #expect(context.assistantConfirmation == .recordingCovered)

        lab.backend.stopForeignRecording()
        await waitUntil { context.viewState.recordingCover?.phase == .stopped }

        #expect(context.assistantConfirmation == nil)
        #expect(NativeCallAssistantsCopy.recordingCoveredCard(context.viewState.recordingCover, context: context) == nil)
        let button = dock(cover: context.viewState.recordingCover?.phase).first { $0.job == .recording }
        #expect(button?.cover == .stopped)
    }

    /// 1.0.4 («Four answers from the night's report»): a control turned on for an assistant that has left the room says
    /// so on the call screen, apart from the call that ended.
    @Test
    func theCallScreenSaysTheAssistantHasLeftTheChat() {
        let context = makeLab(.onePerson).viewModel.context

        #expect(NativeCallAssistantsCopy.errorTitle(.agentLeft, context: context) == UntranslatedL10n.screenNativeCallAgentCenterErrorAgentLeft)
        #expect(NativeCallAssistantsCopy.errorTitle(.gone, context: context) == UntranslatedL10n.screenNativeCallAssistantsErrorLeft)
    }

    /// The platform's 409 for an assistant that has left is final: its notice offers no «Try again», while a refusal a
    /// retry can help still does (review, 2026-11-30).
    @Test(arguments: [(SpiralAgentCenterError.agentLeft, false), (.conflict, true), (.gone, true), (.unavailable, true),
                      (.rejected(detail: "x"), true)])
    func onlyARefusalARetryCanHelpOffersTryAgain(error: SpiralAgentCenterError, offersRetry: Bool) {
        #expect(NativeCallAssistantsCopy.offersRetry(error) == offersRetry)
    }

    /// Question 404: «Продовжити» asks «Записувати дзвінок?» as any start does, its line saying Mira's stopped and
    /// yours is a file of its own; «Записувати» then starts yours.
    @Test
    func continueAsksWithTheStoppedRecordingsLine() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.recordingCover?.phase == .recording }
        lab.backend.stopForeignRecording()
        await waitUntil { context.viewState.recordingCover?.phase == .stopped }
        context.send(viewAction: .showAgentCenter)

        context.send(viewAction: .tapAssistantJob(.recording))

        #expect(context.assistantConfirmation == .start(.recording))
        #expect(NativeCallAssistantsCopy.recordingConfirmationDetail(context.viewState.recordingCover, context: context)
            == UntranslatedL10n.screenNativeCallAssistantsRecordConfirmMessageAfterOther("Mira"))

        // «Записувати».
        context.assistantConfirmation = nil
        context.send(viewAction: .toggleAssistantJob(.recording))
        await waitUntil { context.viewState.recordingCover == nil }
        #expect(lab.backend.ownSession != nil)
    }

    /// Question 404: the confirmation's line by the cover — the usual one with nobody else's recording, the owner's
    /// name once theirs stopped, "the previous recording" when the owner is unknown.
    @Test
    func theRecordingConfirmationsLineFollowsTheCover() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        let stopped = SpiralRecordingCover(agent: NativeCallAssistantsLabBackend.miraAgent, owner: nil, phase: .stopped)
        let covering = SpiralRecordingCover(agent: NativeCallAssistantsLabBackend.miraAgent, owner: nil, phase: .recording)

        #expect(NativeCallAssistantsCopy.recordingConfirmationDetail(nil, context: context) == UntranslatedL10n.screenNativeCallAssistantsRecordConfirmMessage)
        #expect(NativeCallAssistantsCopy.recordingConfirmationDetail(stopped, context: context) == UntranslatedL10n.screenNativeCallAssistantsRecordConfirmMessageAfterSomeone)
        #expect(NativeCallAssistantsCopy.recordingCoveredCard(covering, context: context)?.title == UntranslatedL10n.screenNativeCallAssistantsRecordingCoveredSomeone)
    }

    /// Question 404: a start the platform refuses as covered stays covered, with no reason on the add row; in the sheet
    /// that asked, the card says whose at once.
    @Test
    func aRecordingStartTheCallAlreadyHasIsRefusedAsCovered() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        context.send(viewAction: .showAgentCenter)

        context.send(viewAction: .toggleAssistantJob(.recording))
        await waitUntil { context.viewState.agentCenter.recordingRefusal != nil }

        let state = context.viewState
        #expect(state.agentCenter.recordingRefusal?.agent == NativeCallAssistantsLabBackend.miraAgent)
        #expect(state.agentCenter.recordingRefusal?.owner == NativeCallAssistantsLabBackend.mira)
        #expect(state.agentCenter.joinFailures.isEmpty)
        #expect(state.recordingCover?.phase == .recording)
        #expect(lab.backend.ownSession == nil)
        #expect(context.assistantConfirmation == .recordingCovered)
    }

    /// Question 404: a refusal with the sheet closed opens nothing — the next open starts on the buttons.
    @Test
    func aRefusalWithTheSheetClosedOpensNoCard() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }

        context.send(viewAction: .toggleAssistantJob(.recording))
        await waitUntil { context.viewState.agentCenter.recordingRefusal != nil }

        #expect(context.assistantConfirmation == nil)
    }

    // MARK: - Someone translates you (question 409)

    /// Mira's assistant starts translating you: the capsule says it with «Змінити», which opens the list «Моя мова» is
    /// picked in; a pick changes your language and the capsule confirms it without an action.
    @Test
    func someoneTranslatingYouIsSaidAndChangeConfirmsTheNewLanguage() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        #expect(context.viewState.capsule.current == nil)

        lab.backend.startTranslatingYou()
        await waitUntil { context.viewState.capsule.current != nil }
        #expect(context.viewState.capsule.current
            == .translatingYou(language: "uk", producer: NativeCallAssistantsLabBackend.miraAgent, owner: NativeCallAssistantsLabBackend.mira, isConfirmation: false))
        #expect(context.viewState.translation.menu.contains(.spokenLanguage(language: "uk")))

        context.send(viewAction: .runCapsuleAction)
        #expect(context.isAgentCenterPresented)
        #expect(context.agentCenterPage == .spokenLanguage)
        #expect(context.viewState.capsule.current == nil)

        context.send(viewAction: .setMyLanguage("ru"))
        #expect(context.viewState.capsule.current
            == .translatingYou(language: "ru", producer: NativeCallAssistantsLabBackend.miraAgent, owner: NativeCallAssistantsLabBackend.mira, isConfirmation: true))
        #expect(context.viewState.capsule.current?.action == nil)
        // The same membership republish as any change of «Моя мова».
        await waitUntil { lab.backend.membershipLanguages[NativeCallAssistantsLabBackend.me] == "ru" }
        #expect(lab.backend.membershipLanguages[NativeCallAssistantsLabBackend.me] == "ru")
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// Once per call: translating you again after a pause says nothing new.
    @Test
    func translatingYouIsSaidOncePerCall() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        lab.backend.startTranslatingYou()
        await waitUntil { context.viewState.capsule.current != nil }

        lab.backend.stopTranslatingYou()
        await waitUntil { context.viewState.translation.yourTranslator == nil }
        // Stale once nobody translates you.
        #expect(context.viewState.capsule.current == nil)

        lab.backend.startTranslatingYou()
        await waitUntil { context.viewState.translation.yourTranslator != nil }
        #expect(context.viewState.capsule.current == nil)
    }

    /// The menu's «Я говорю» opens the same list.
    @Test
    func theMenusISpeakOpensTheList() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }

        context.send(viewAction: .showSpokenLanguage)

        #expect(context.isAgentCenterPresented)
        #expect(context.agentCenterPage == .spokenLanguage)
    }

    /// A 1:1 with a person too: John's assistant starts translating you.
    @Test
    func aOneToOneCallSaysWhoTranslatesYou() async {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }

        lab.backend.startTranslatingYou()
        await waitUntil { context.viewState.capsule.current != nil }

        #expect(context.viewState.capsule.current
            == .translatingYou(language: "uk", producer: NativeCallAssistantsLabBackend.johnAgent, owner: NativeCallAssistantsLabBackend.john, isConfirmation: false))
    }

    /// A language you picked before is yours: nothing is asked, and the menu's «Я говорю» stays.
    @Test
    func aPickedLanguageIsNeverAskedAboutInTheCall() async {
        NativeCallAssistantsLiveLab.myLanguageStore.setChosen(nil)
        let lab = NativeCallAssistantsLiveLab(backend: NativeCallAssistantsLabBackend(cast: .onePerson, role: .moderator, latency: .none,
                                                                                      joinDuration: .milliseconds(10)),
                                              haptics: .none)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }

        lab.backend.startTranslatingYou()
        await waitUntil { context.viewState.translation.yourTranslator != nil }

        #expect(context.viewState.capsule.current == nil)
        #expect(context.viewState.translation.menu.contains(.spokenLanguage(language: "uk")))
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// Not in the private call with your own assistant (the pocket interpreter): its lanes carry your voice, and
    /// nothing is said.
    @Test
    func thePrivateCallNeverSaysWhoTranslatesYou() async {
        let lab = makeLab(.privateCall)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        context.send(viewAction: .setNeighbourLanguage("fr"))
        context.send(viewAction: .toggleAssistantJob(.translation))
        await waitUntil { context.viewState.agents.ownAgents.first?.shown.isTranslating == true }

        #expect(context.viewState.translation.yourTranslator == nil)
        #expect(context.viewState.capsule.current == nil)
        #expect(!context.viewState.translation.menu.contains { if case .spokenLanguage = $0 { true } else { false } })
    }

    // MARK: - The capsule's tap (operator, 2026-11-12)

    /// An event with an action for you taps the hand once as it shows; the action-less confirmation doesn't.
    @Test
    func anEventWithAnActionTapsOnceAndAConfirmationDoesnt() async {
        let taps = TapCounter()
        let lab = makeLab(.group, haptics: taps.haptics)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }

        lab.backend.startTranslatingYou()
        await waitUntil { context.viewState.capsule.current != nil }
        #expect(taps.count == 1)

        context.send(viewAction: .runCapsuleAction)
        context.send(viewAction: .setMyLanguage("ru"))
        #expect(context.viewState.capsule.current?.action == nil)
        #expect(taps.count == 1)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// The call through the earpiece: the phone is at the ear, no tap. The speaker and headphones let it through.
    @Test(arguments: [(AVAudioSession.Port.builtInReceiver, 0), (.builtInSpeaker, 1), (.headphones, 1)])
    func theTapFollowsTheRoute(output: AVAudioSession.Port, taps expected: Int) async {
        let taps = TapCounter()
        let lab = makeLab(.group, haptics: taps.haptics, output: output)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }

        lab.backend.startTranslatingYou()
        await waitUntil { context.viewState.capsule.current != nil }

        #expect(context.viewState.capsule.current?.action == .changeSpokenLanguage)
        #expect(taps.count == expected)
    }

    /// Review of 2026-11-12: an event dropped before it showed — the lane blinked — is said when the lane comes back.
    @Test
    func anEventDroppedUnshownIsSaidWhenTheLaneComesBack() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        lab.backend.startForeignTranslation()
        await waitUntil { context.viewState.capsule.current != nil }
        lab.backend.startTranslatingYou()
        await waitUntil { context.viewState.capsule.pending.count == 1 }

        lab.backend.stopTranslatingYou()
        await waitUntil { context.viewState.capsule.pending.isEmpty }
        context.send(viewAction: .runCapsuleAction)
        lab.backend.startTranslatingYou()
        await waitUntil { context.viewState.capsule.current != nil }

        #expect(context.viewState.capsule.current?.action == .changeSpokenLanguage)
    }

    /// Review of 2026-11-12: a change made while nobody translates you isn't confirmed when someone starts again.
    @Test
    func aChangeWhileNobodyTranslatesYouIsntConfirmedLater() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        lab.backend.startTranslatingYou()
        await waitUntil { context.viewState.capsule.current != nil }
        lab.backend.stopTranslatingYou()
        await waitUntil { context.viewState.translation.yourTranslator == nil }

        context.send(viewAction: .setMyLanguage("ru"))
        lab.backend.startTranslatingYou()
        await waitUntil { context.viewState.translation.yourTranslator != nil }

        #expect(context.viewState.capsule.current == nil)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// Review of 2026-11-12: «Я говорю»'s languages are there before the platform answers, from the kept catalog.
    @Test
    func theKeptCatalogServesTheListsBeforeThePlatformAnswers() {
        let backend = NativeCallAssistantsLabBackend(cast: .group, role: .moderator, latency: .none)
        backend.latencyOverride = .seconds(60)
        let lab = NativeCallAssistantsLiveLab(backend: backend, haptics: .none)

        #expect(!lab.viewModel.context.viewState.agentCenter.isAvailable)
        #expect(lab.viewModel.context.viewState.languageCodes.contains("uk"))
    }

    /// An event waiting its turn taps when it shows, not when it is queued.
    @Test
    func aQueuedEventTapsWhenItShows() async {
        let taps = TapCounter()
        let lab = makeLab(.group, haptics: taps.haptics)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }

        lab.backend.startForeignTranslation()
        await waitUntil { context.viewState.capsule.current != nil }
        lab.backend.startTranslatingYou()
        await waitUntil { context.viewState.translation.yourTranslator != nil }
        #expect(context.viewState.capsule.pending.count == 1)
        #expect(taps.count == 1)

        // «Слухати»: the next event shows.
        context.send(viewAction: .runCapsuleAction)
        #expect(context.viewState.capsule.current?.action == .changeSpokenLanguage)
        #expect(taps.count == 2)
    }
}

// MARK: - How translation starts (1.0.3, the operator's pick B)

extension NativeCallTranslationLabTests {
    /// Off: a language picked in «Translate into» is yours at once, and «Start translation» starts it; then Stop.
    @Test
    func aLanguagePickedWhileOffIsStartedByStartThenStopShows() async {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        await waitForYourAssistant(context)
        context.send(viewAction: .showAgentCenter)
        #expect(translationAction(context) == .start(disabled: nil))

        context.send(viewAction: .pickTranslationLanguage("de"))
        #expect(context.viewState.myLanguage == "de")
        #expect(context.viewState.pickedTranslationLanguage == nil)
        #expect(translationAction(context) == .start(disabled: nil))

        context.send(viewAction: .produceTranslation)
        await waitUntil(seconds: 8) { context.viewState.translation.ownLanguage == "de" }
        await waitUntil { translationAction(context) == .stop }
        #expect(translationAction(context) == .stop)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// Running: a pick only offers «Translate into …»; nothing moves until it is tapped, then the button is Stop again.
    @Test
    func aLanguagePickedWhileRunningMovesOnlyOnTranslateInto() async {
        let lab = await makeLabTranslating()
        let context = lab.viewModel.context

        context.send(viewAction: .pickTranslationLanguage("de"))
        #expect(translationAction(context) == .translateInto(language: "de"))
        try? await Task.sleep(for: .milliseconds(300))
        #expect(context.viewState.myLanguage == "uk")
        #expect(context.viewState.translation.ownLanguage == "uk")
        #expect(!lab.backend.writeLog.contains { $0.contains("de") })

        context.send(viewAction: .applyPickedTranslationLanguage)
        #expect(context.viewState.pickedTranslationLanguage == nil)
        await waitUntil(seconds: 8) { context.viewState.translation.ownLanguage == "de" }
        #expect(context.viewState.myLanguage == "de")
        #expect(translationAction(context) == .stop)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// Picking the language it already translates into takes «Translate into …» away again.
    @Test
    func pickingTheRunningLanguageAgainLeavesStop() async {
        let lab = await makeLabTranslating()
        let context = lab.viewModel.context

        context.send(viewAction: .pickTranslationLanguage("de"))
        context.send(viewAction: .pickTranslationLanguage("uk"))

        #expect(translationAction(context) == .stop)
        #expect(context.viewState.pickedTranslationLanguage == nil)
    }

    /// A pick never applied is dropped with the sheet, and by the Translation button, which only turns it off.
    @Test
    func closingTheSheetOrTheTranslationButtonDropsThePick() async {
        let lab = await makeLabTranslating()
        let context = lab.viewModel.context

        context.send(viewAction: .pickTranslationLanguage("de"))
        context.send(viewAction: .dismissAgentCenter)
        #expect(context.viewState.pickedTranslationLanguage == nil)
        #expect(context.viewState.myLanguage == "uk")

        context.send(viewAction: .showAgentCenter)
        context.send(viewAction: .pickTranslationLanguage("de"))
        context.send(viewAction: .tapAssistantJob(.translation))
        #expect(context.viewState.pickedTranslationLanguage == nil)
        await waitUntil(seconds: 8) { context.viewState.translation.ownLanguage == nil }
        await waitUntil { translationAction(context) == .start(disabled: nil) }
        #expect(translationAction(context) == .start(disabled: nil))
        #expect(context.viewState.myLanguage == "uk")
    }

    /// A switch that fails leaves your language moved and the translation where it was: picking the language again
    /// offers «Translate into …», which retries it.
    @Test
    func aFailedSwitchIsRetriedByTranslateInto() async {
        let lab = await makeLabTranslating()
        let context = lab.viewModel.context
        context.send(viewAction: .pickTranslationLanguage("de"))
        lab.backend.nextFailure = .network
        context.send(viewAction: .applyPickedTranslationLanguage)
        await waitUntil { context.viewState.agentCenter.lastError != nil }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }
        #expect(context.viewState.myLanguage == "de")
        #expect(context.viewState.translation.ownLanguage == "uk")

        context.send(viewAction: .pickTranslationLanguage("de"))
        #expect(translationAction(context) == .translateInto(language: "de"))
        context.send(viewAction: .applyPickedTranslationLanguage)
        await waitUntil(seconds: 8) { context.viewState.translation.ownLanguage == "de" }

        #expect(context.viewState.translation.ownLanguage == "de")
        #expect(translationAction(context) == .stop)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// «Translate into …» tapped while a translation write is still out keeps the pick and sends nothing more.
    @Test
    func translateIntoWaitsForAWriteStillOut() async {
        let lab = await makeLabTranslating()
        let context = lab.viewModel.context
        lab.backend.latencyOverride = .milliseconds(100)
        lab.backend.latency = .short
        context.send(viewAction: .pickTranslationLanguage("de"))
        context.send(viewAction: .applyPickedTranslationLanguage)

        context.send(viewAction: .pickTranslationLanguage("fr"))
        context.send(viewAction: .applyPickedTranslationLanguage)

        #expect(context.viewState.pickedTranslationLanguage == "fr")
        #expect(context.viewState.myLanguage == "de")
        await waitUntil(seconds: 8) { context.viewState.translation.ownLanguage == "de" }
        #expect(translationAction(context) == .translateInto(language: "fr"))
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// A pick held for «Translate into …» goes when the translation stops on its own, here on your limit.
    @Test
    func aHeldPickGoesWhenTheTranslationStopsOnItsOwn() async {
        let lab = await makeLabTranslating()
        let context = lab.viewModel.context
        context.send(viewAction: .pickTranslationLanguage("de"))
        #expect(context.viewState.pickedTranslationLanguage == "de")

        lab.backend.exhaustOwnLimit()
        await waitUntil(seconds: 5) { context.viewState.pickedTranslationLanguage == nil }

        #expect(context.viewState.pickedTranslationLanguage == nil)
        #expect(context.viewState.myLanguage == "uk")
    }

    /// A start that fails leaves nothing waiting: the button is Start again, and translation is off.
    @Test
    func aFailedStartIsStartAgain() async {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        await waitForYourAssistant(context)
        context.send(viewAction: .showAgentCenter)
        // The assistant comes for notes first, so the start is a write on its session.
        context.send(viewAction: .toggleAssistantJob(.summary))
        await waitUntil(seconds: 8) { context.viewState.agents.ownAgents.first?.shown.isSummaryArmed == true }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }

        lab.backend.nextFailure = .network
        context.send(viewAction: .produceTranslation)
        await waitUntil { context.viewState.agentCenter.lastError != nil }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }

        #expect(context.viewState.agentCenter.lastError != nil)
        #expect(context.viewState.agentActionsInFlight.isEmpty)
        #expect(context.viewState.agents.ownAgents.first?.shown.isTranslating != true)
        #expect(translationAction(context) == .start(disabled: nil))
    }

    /// The private call's interpreter moves with «Я говорю» at once: nothing is held there (L11).
    @Test
    func thePrivateCallsPickIsNeverHeld() async {
        let lab = makeLab(.privateCall)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        context.send(viewAction: .setNeighbourLanguage("en"))
        await waitUntil(seconds: 8) { context.viewState.agents.ownAgents.first?.shown.isTranslating == true }

        context.send(viewAction: .pickTranslationLanguage("de"))

        #expect(context.viewState.pickedTranslationLanguage == nil)
        #expect(context.viewState.myLanguage == "de")
        #expect(translationAction(context) == nil)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    @MainActor
    private final class TapCounter {
        private(set) var count = 0

        var haptics: NativeCallHaptics {
            NativeCallHaptics(connected: { }, ended: { }, capsuleEvent: { self.count += 1 })
        }
    }

    private func makeLab(_ cast: NativeCallAssistantsLabBackend.Cast,
                         latency: NativeCallAssistantsLabBackend.Latency = .none,
                         audioRouting: NativeCallAudioRoutingRecorder? = nil,
                         haptics: NativeCallHaptics = .none,
                         output: AVAudioSession.Port? = nil,
                         syncDuration: Duration = .milliseconds(10),
                         clock: CallTestClock? = nil) -> NativeCallAssistantsLiveLab {
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        let routing = output.map { port in
            NativeCallAudioRouting(availableRoutes: {
                                       NativeCallAudioRoutes.build(activeOutputs: [NativeCallAudioPort(type: port, name: "Out", uid: "out")],
                                                                   availableInputs: [])
                                   },
                                   hasExternalRoute: { port == .headphones },
                                   setSpeakerEnabled: { _ in },
                                   selectRoute: { _ in },
                                   followRouteChange: { _ in },
                                   speakerChanges: Empty().eraseToAnyPublisher())
        }
        let backend = NativeCallAssistantsLabBackend(cast: cast, role: .moderator, latency: latency,
                                                     joinDuration: latency == .none ? .milliseconds(10) : .milliseconds(300))
        backend.syncDuration = syncDuration
        if latency != .none { backend.latencyOverride = .milliseconds(100) }
        return NativeCallAssistantsLiveLab(backend: backend,
                                           audioRouting: routing ?? audioRouting?.routing ?? .inert,
                                           haptics: haptics,
                                           clock: clock?.callClock ?? .real)
    }

    /// A 1:1 call with your assistant translating into Ukrainian, the sheet open.
    private func makeLabTranslating() async -> NativeCallAssistantsLiveLab {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        await waitForYourAssistant(context)
        context.send(viewAction: .showAgentCenter)
        context.send(viewAction: .produceTranslation)
        await waitUntil(seconds: 8) { context.viewState.translation.ownLanguage == "uk" }
        await waitUntil { context.viewState.agents.ownAgents.first?.shown.isTranslating == true }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }
        return lab
    }

    /// The same call with your assistant recording.
    private func makeLabRecording() async -> NativeCallAssistantsLiveLab {
        let lab = await makeLabTranslating()
        let context = lab.viewModel.context
        if let sessionID = context.viewState.agents.ownAgents.first?.control?.sessionID {
            context.send(viewAction: .setAgentSwitch(sessionID: sessionID, control: .recording, enabled: true))
        }
        await waitUntil { context.viewState.agents.ownAgents.first?.shown.isRecording == true && context.viewState.agentActionsInFlight.isEmpty }
        return lab
    }

    private func translationAction(_ context: NativeCallScreenViewModel.Context) -> SpiralTranslationAction? {
        NativeCallOwnAssistantStage(context).translationAction(viewState: context.viewState).action
    }

    private func dock(cover: SpiralRecordingCoverPhase?) -> [SpiralDockButton] {
        var facts = SpiralDockFacts.idle
        facts.recordingCover = cover
        return facts.buttons
    }

    /// The 文A button and your assistant offered: the button shows from the roster, the assistant once the agents are
    /// read, and a start before that has no one to ask, as the sheet's Start isn't there yet.
    private func waitForYourAssistant(_ context: NativeCallScreenViewModel.Context) async {
        await waitUntil { context.viewState.translation.isButtonVisible && context.viewState.agentCenter.isAvailable }
    }

    /// The language you hear is held for a standby (D10) for its whole window, and then no longer.
    private func runOutTheHold(of lab: NativeCallAssistantsLiveLab, on clock: CallTestClock) async {
        let context = lab.viewModel.context
        await waitUntil { context.viewState.listeningFollow.takeoverLanguage != nil }
        clock.advance(by: .milliseconds(2900))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(context.viewState.listeningChoice != .original)
        clock.advance(by: .milliseconds(200))
    }

    private func waitUntil(seconds: Int = 3, _ condition: () -> Bool) async {
        for _ in 0..<(seconds * 100) where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Rust's own Agent Center, which also notes what the call's screen tells it of the people, the pair and the languages.
private nonisolated final class ListeningAgentCenter: SpiralAgentCenter, @unchecked Sendable {
    var told: [String] = []
    var languages: [String] = []

    override func myLanguageChanged(language: String) {
        languages.append("changed \(language)")
        super.myLanguageChanged(language: language)
    }

    override func setTranslation(sessionId: String, params: SpiralVoiceTranslationParams, nowMs: UInt64) -> SpiralAgentCenterStep {
        if case .forLanguage(let language) = params { languages.append("translate \(language)") }
        return super.setTranslation(sessionId: sessionId, params: params, nowMs: nowMs)
    }

    override func settle(roster: SpiralCallRoster, nowMs: UInt64) -> SpiralAgentCenterStep {
        told.append("settle")
        return super.settle(roster: roster, nowMs: nowMs)
    }

    override func pocketPairChanged(sessionId: String, pair: [String]?) {
        told.append("pair \(pair?.joined(separator: " ") ?? "none")")
        super.pocketPairChanged(sessionId: sessionId, pair: pair)
    }
}

// MARK: - 1.0.3: each job asks before it starts

extension NativeCallTranslationLabTests {
    /// 1.0.3, the call lab's pick C: Notes and Talk ask before they start, under the buttons; a second tap on the ringed
    /// button takes the question back; the platform hears nothing until the question's action.
    @Test(arguments: [SpiralAssistantJob.summary, .conversation])
    func notesAndTalkAskBeforeTheyStart(job: SpiralAssistantJob) async {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        context.send(viewAction: .showAgentCenter)

        context.send(viewAction: .tapAssistantJob(job))
        #expect(context.assistantConfirmation == .start(job))
        #expect(context.viewState.attachesSent.isEmpty)

        context.send(viewAction: .tapAssistantJob(job))
        #expect(context.assistantConfirmation == nil)

        context.send(viewAction: .tapAssistantJob(job))
        // The question's action, as the sheet sends it.
        context.send(viewAction: .confirmAssistantJob(job))
        #expect(context.assistantConfirmation == nil)
        await waitUntil { lab.backend.ownSession != nil }
        #expect(lab.backend.ownSession != nil)
    }

    /// Another job's question gives way to Translation's when its button is tapped, and the platform hears nothing.
    @Test
    func theTranslationButtonBringsItsQuestionBack() async {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        context.send(viewAction: .showAgentCenter)
        context.send(viewAction: .tapAssistantJob(.summary))
        #expect(context.assistantConfirmation == .start(.summary))

        context.send(viewAction: .tapAssistantJob(.translation))

        #expect(context.assistantConfirmation == .start(.translation))
        #expect(context.viewState.attachesSent.isEmpty)
        #expect(lab.backend.ownSession == nil)
    }

    /// Follow-up review: Start answers Translation's question, so a refusal or a failed join after it shows its reason
    /// rather than the question again.
    @Test
    func startClearsTranslationsQuestion() async {
        let lab = makeLab(.group)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        context.send(viewAction: .setMyLanguage("uk"))
        context.send(viewAction: .showAgentCenter)
        context.send(viewAction: .tapAssistantJob(.translation))
        #expect(context.assistantConfirmation == .start(.translation))

        context.send(viewAction: .produceTranslation)

        #expect(context.assistantConfirmation == nil)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// Follow-up review: «Try again» after a refused turn-off retries the turn-off, not nothing.
    @Test
    func tryAgainRetriesARefusedTurnOff() async {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        context.send(viewAction: .confirmAssistantJob(.summary))
        await waitUntil(seconds: 8) { context.viewState.agents.ownAgents.first?.shown.isSummaryArmed == true }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }
        lab.backend.nextFailure = .network
        context.send(viewAction: .tapAssistantJob(.summary))
        await waitUntil { context.viewState.agentCenter.lastError != nil }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }
        #expect(context.viewState.agents.ownAgents.first?.shown.isSummaryArmed == true)

        context.send(viewAction: .retryAssistantJob(.summary))

        await waitUntil(seconds: 8) { context.viewState.agents.ownAgents.first?.shown.isSummaryArmed != true }
        #expect(context.viewState.agents.ownAgents.first?.shown.isSummaryArmed != true)
    }

    /// Follow-up review: «Try again» after a refused «Translate into …» moves the translation, not stops it.
    @Test
    func tryAgainRetriesARefusedLanguageSwitch() async {
        let lab = await makeLabTranslating()
        let context = lab.viewModel.context
        context.send(viewAction: .pickTranslationLanguage("de"))
        lab.backend.nextFailure = .network
        context.send(viewAction: .applyPickedTranslationLanguage)
        await waitUntil { context.viewState.agentCenter.lastError != nil }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }
        #expect(context.viewState.translation.ownLanguage == "uk")

        context.send(viewAction: .retryAssistantJob(.translation))

        await waitUntil(seconds: 8) { context.viewState.translation.ownLanguage == "de" }
        #expect(context.viewState.translation.ownLanguage == "de")
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// Review finding: a yes to a job that turned on meanwhile (another device, a room tool) never turns it off.
    @Test
    func aYesToAJobAlreadyOnLeavesItOn() async {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        context.send(viewAction: .showAgentCenter)
        context.send(viewAction: .tapAssistantJob(.summary))
        context.send(viewAction: .toggleAssistantJob(.summary))
        await waitUntil(seconds: 8) { context.viewState.agents.ownAgents.first?.shown.isSummaryArmed == true }

        context.send(viewAction: .confirmAssistantJob(.summary))

        #expect(context.assistantConfirmation == nil)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(context.viewState.agents.ownAgents.first?.shown.isSummaryArmed == true)
    }

    /// Review finding: a join that failed is no dead end — the tapped job's question comes again and its yes retries.
    @Test
    func aFailedJoinIsRetriedByTheQuestion() async {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        context.send(viewAction: .showAgentCenter)
        lab.backend.nextFailure = .network
        context.send(viewAction: .confirmAssistantJob(.summary))
        try? await Task.sleep(for: .milliseconds(200))
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }
        #expect(lab.backend.ownSession == nil)

        context.send(viewAction: .tapAssistantJob(.summary))
        #expect(context.assistantConfirmation == .start(.summary))
        context.send(viewAction: .confirmAssistantJob(.summary))

        await waitUntil(seconds: 8) { lab.backend.ownSession != nil }
        #expect(lab.backend.ownSession != nil)
    }

    /// A job already on turns off at once, without a question.
    @Test
    func aJobAlreadyOnTurnsOffWithoutAQuestion() async {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        await waitUntil { context.viewState.agentCenter.isAvailable }
        context.send(viewAction: .toggleAssistantJob(.summary))
        await waitUntil(seconds: 8) { context.viewState.agents.ownAgents.first?.shown.isSummaryArmed == true }
        context.send(viewAction: .showAgentCenter)

        context.send(viewAction: .tapAssistantJob(.summary))

        #expect(context.assistantConfirmation == nil)
        await waitUntil(seconds: 8) { context.viewState.agents.ownAgents.first?.shown.isSummaryArmed != true }
        #expect(context.viewState.agents.ownAgents.first?.shown.isSummaryArmed != true)
    }
}

// MARK: - Defect 10 (2026-11-25): a failed «Stop translation» stays on Translation

extension NativeCallTranslationLabTests {
    /// You tap «Stop translation» and the write fails. The reason shows on Translation (its button turns red, not Talk's),
    /// and «Try again» there stops translation again: never the talk turned on for everyone while translation goes on.
    @Test
    func aFailedStopTranslationShowsOnTranslationAndTryAgainStopsIt() async {
        let lab = makeLab(.onePerson)
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        await waitForYourAssistant(context)
        context.send(viewAction: .showAgentCenter)
        // Started from its button, so the last job write on record is Translation turned on.
        context.send(viewAction: .toggleAssistantJob(.translation))
        await waitUntil(seconds: 8) { own()?.shown.isTranslating == true }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }
        guard let sessionID = own()?.control?.sessionID else {
            Issue.record("Your assistant isn't translating")
            return
        }
        let writesBefore = lab.backend.writeLog.count

        lab.backend.nextFailure = .network
        context.send(viewAction: .disableAgentTranslation(sessionID: sessionID))
        await waitUntil { context.viewState.agentCenter.lastError != nil }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }

        #expect(context.viewState.agents.panel.lastErrorScope == .session(sessionId: sessionID, row: .translation))
        let refused = refusedJob(context)
        #expect(refused == .translation, "the sheet shows the reason and «Try again» on Translation, not on Talk")
        #expect(own()?.isTranslationOn == true, "nothing was stopped yet")

        context.send(viewAction: .retryAssistantJob(refused ?? .translation))
        await waitUntil(seconds: 8) { own()?.isTranslationOn == false && context.viewState.agentActionsInFlight.isEmpty }

        #expect(Array(lab.backend.writeLog.dropFirst(writesBefore)) == ["translation off"], "«Try again» repeats the stop, and only it")
        #expect(!lab.backend.writeLog.contains("conversation on"))
        #expect(own()?.isTranslationOn == false)
        #expect(own()?.shown.isConversationActive != true)
    }

    /// The private call: «Try again» after a failed «Stop translation» stops the interpreter; it never switches to the
    /// talk (L11's «Разговор» path), which would turn the talk on.
    @Test
    func inThePrivateCallTryAgainAfterAFailedStopNeverSwitchesToTalk() async {
        let lab = makeLab(.privateCall)
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        await waitUntil { context.viewState.agentCenter.isAvailable && own()?.shown.isConversationActive == true }
        context.send(viewAction: .setNeighbourLanguage("fr"))
        await waitUntil(seconds: 8) {
            own()?.shown.languages == ["uk", "fr"] && own()?.control?.translation.isSyncing == false && context.viewState.switchingAssistantJob == nil
        }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }
        guard let sessionID = own()?.control?.sessionID else {
            Issue.record("Your assistant isn't interpreting")
            return
        }
        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr"])

        lab.backend.nextFailure = .network
        context.send(viewAction: .disableAgentTranslation(sessionID: sessionID))
        await waitUntil { context.viewState.agentCenter.lastError != nil }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }

        #expect(context.viewState.agents.panel.lastErrorScope == .session(sessionId: sessionID, row: .translation))
        let refused = refusedJob(context)
        #expect(refused == .translation, "on Translation, not on Talk")

        context.send(viewAction: .retryAssistantJob(refused ?? .translation))
        await waitUntil(seconds: 8) { own()?.isTranslationOn == false && context.viewState.switchingAssistantJob == nil }
        // Once the runtime has left the interpreter, a wrongly started switch would write the talk on.
        await waitUntil { lab.backend.ownSession?.isModeTranslating == false }
        try? await Task.sleep(for: .milliseconds(200))

        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr", "translation off"])
        #expect(own()?.isTranslationOn == false)
        #expect(own()?.shown.isConversationActive != true)
    }

    /// The private call: a language picked while the interpreter runs, on either side, whose write fails. «Try again» sends
    /// the pair the sheet shows, and never a one-way translation: the person beside you is translated too.
    @Test(arguments: [(NativeCallScreenViewAction.setMyLanguage("de"), "de fr"), (.setNeighbourLanguage("de"), "uk de")])
    func inThePrivateCallTryAgainOnAFailedLanguageMoveKeepsThePair(pick: NativeCallScreenViewAction, pair: String) async {
        let lab = makeLab(.privateCall)
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        await waitUntil { context.viewState.agentCenter.isAvailable && own()?.shown.isConversationActive == true }
        context.send(viewAction: .setNeighbourLanguage("fr"))
        await waitUntil(seconds: 8) {
            own()?.shown.languages == ["uk", "fr"] && own()?.control?.translation.isSyncing == false && context.viewState.switchingAssistantJob == nil
        }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }

        lab.backend.nextFailure = .network
        context.send(viewAction: pick)
        await waitUntil { context.viewState.agentCenter.lastError != nil }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }
        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr"])
        #expect(refusedJob(context) == .translation)

        context.send(viewAction: .retryAssistantJob(.translation))
        await waitUntil(seconds: 8) { lab.backend.writeLog.count == 3 && context.viewState.agentActionsInFlight.isEmpty }

        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr", "translation pocket \(pair)"])
        #expect(own()?.isTranslationOn == true)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        NativeCallAssistantsLiveLab.myLanguageStore.setNeighbourLanguage("fr")
    }

    /// The trap (guard): in the private call «Разговор» while interpreting first stops the interpreter; when that stop
    /// fails, the reason belongs to Talk, the button tapped, and its «Try again» runs the switch again.
    @Test
    func aFailedSwitchToTalkStillShowsOnTalkAndItsTryAgainSwitches() async {
        let lab = makeLab(.privateCall)
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        await waitUntil { context.viewState.agentCenter.isAvailable && own()?.shown.isConversationActive == true }
        context.send(viewAction: .setNeighbourLanguage("fr"))
        await waitUntil(seconds: 8) {
            own()?.shown.languages == ["uk", "fr"] && own()?.control?.translation.isSyncing == false && context.viewState.switchingAssistantJob == nil
        }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }
        guard let sessionID = own()?.control?.sessionID else {
            Issue.record("Your assistant isn't interpreting")
            return
        }

        lab.backend.nextFailure = .network
        context.send(viewAction: .toggleAssistantJob(.conversation))
        await waitUntil { context.viewState.agentCenter.lastError != nil && context.viewState.switchingAssistantJob == nil }

        #expect(context.viewState.agents.panel.lastErrorScope == .session(sessionId: sessionID, row: .mainJob))
        #expect(refusedJob(context) == .conversation, "the switch's failure is Talk's")
        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr"])
        #expect(own()?.shown.isConversationActive != true)

        context.send(viewAction: .retryAssistantJob(.conversation))
        await waitUntil(seconds: 15) { own()?.shown.isConversationActive == true && context.viewState.switchingAssistantJob == nil }

        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr", "translation off", "conversation on"])
        #expect(own()?.shown.isConversationActive == true)
    }

    /// The race (review): a slow «Stop translation» is still out when you pick another language in «Я говорю». The
    /// language move is dropped behind the stop, so it is not the write on record: the stop then fails, and «Try again»
    /// stops translation — it doesn't follow the language and keep translating.
    @Test
    func aLanguageMoveDroppedBehindAFailingStopLeavesTryAgainAStop() async {
        let lab = await makeLabTranslating()
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        guard let sessionID = own()?.control?.sessionID else {
            Issue.record("Your assistant isn't translating")
            return
        }
        let writesBefore = lab.backend.writeLog.count
        lab.backend.latency = .short
        lab.backend.latencyOverride = .milliseconds(100)

        lab.backend.nextFailure = .network
        context.send(viewAction: .disableAgentTranslation(sessionID: sessionID))
        #expect(context.viewState.agentActionsInFlight.contains(.session(sessionID, .translation)))
        context.send(viewAction: .setMyLanguage("de"))
        await waitUntil { context.viewState.agentCenter.lastError != nil }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }

        #expect(context.viewState.myLanguage == "de")
        #expect(lab.backend.writeLog.count == writesBefore, "the stop failed and the language move was dropped behind it")
        #expect(refusedJob(context) == .translation)
        #expect(own()?.isTranslationOn == true)

        context.send(viewAction: .retryAssistantJob(.translation))
        await waitUntil(seconds: 8) { own()?.isTranslationOn == false && context.viewState.agentActionsInFlight.isEmpty }

        #expect(Array(lab.backend.writeLog.dropFirst(writesBefore)) == ["translation off"], "«Try again» stops, it never moves the language")
        #expect(own()?.isTranslationOn == false)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// review, 2026-11-30: the latest tap wins. Off, sent while On is still out, isn't dropped: it is the last write and
    /// what the button shows.
    @Test
    func aSwitchTappedAgainWhileItsWriteIsOutEndsOnTheLatestTap() async {
        let lab = await makeLabTranslating()
        let context = lab.viewModel.context
        guard let sessionID = context.viewState.agents.ownAgents.first?.control?.sessionID else {
            Issue.record("Your assistant isn't in the call")
            return
        }
        let writesBefore = lab.backend.writeLog.count
        lab.backend.latency = .short
        lab.backend.latencyOverride = .milliseconds(100)

        context.send(viewAction: .setAgentSwitch(sessionID: sessionID, control: .recording, enabled: true))
        #expect(context.viewState.agentActionsInFlight.contains(.session(sessionID, .recording)))
        context.send(viewAction: .setAgentSwitch(sessionID: sessionID, control: .recording, enabled: false))
        await waitUntil(seconds: 5) { context.viewState.agentActionsInFlight.isEmpty }

        #expect(lab.backend.writeLog.dropFirst(writesBefore).last == "recording off")
        #expect(context.viewState.agents.ownAgents.first?.shown.isRecording == false)
        #expect(context.viewState.agentCenter.lastError == nil)
    }

    /// review round 2: a second tap for the state already being written is dropped without freeing the button: «Stop
    /// recording» tapped twice keeps its progress until the one write ends.
    @Test
    func aSecondStopTapKeepsTheProgressUntilTheWriteEnds() async {
        let lab = await makeLabRecording()
        let context = lab.viewModel.context
        guard let sessionID = context.viewState.agents.ownAgents.first?.control?.sessionID else {
            Issue.record("Your assistant isn't in the call")
            return
        }
        let writesBefore = lab.backend.writeLog.count
        lab.backend.latency = .short
        lab.backend.latencyOverride = .milliseconds(600)

        context.send(viewAction: .setAgentSwitch(sessionID: sessionID, control: .recording, enabled: false))
        context.send(viewAction: .setAgentSwitch(sessionID: sessionID, control: .recording, enabled: false))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(context.viewState.agentActionsInFlight.contains(.session(sessionID, .recording)), "the write is still out")
        await waitUntil(seconds: 5) { context.viewState.agentActionsInFlight.isEmpty }

        #expect(Array(lab.backend.writeLog.dropFirst(writesBefore)) == ["recording off"])
        #expect(context.viewState.agents.ownAgents.first?.shown.isRecording == false)
    }

    /// Off, then On, then On again: the third tap is the second's state, so the button stays busy until On is written,
    /// and On is what's sent last and what shows.
    @Test
    func offThenOnThenOnEndsOnOnWithOneOnWrite() async {
        let lab = await makeLabRecording()
        let context = lab.viewModel.context
        guard let sessionID = context.viewState.agents.ownAgents.first?.control?.sessionID else {
            Issue.record("Your assistant isn't in the call")
            return
        }
        let writesBefore = lab.backend.writeLog.count
        lab.backend.latency = .short
        lab.backend.latencyOverride = .milliseconds(600)

        context.send(viewAction: .setAgentSwitch(sessionID: sessionID, control: .recording, enabled: false))
        context.send(viewAction: .setAgentSwitch(sessionID: sessionID, control: .recording, enabled: true))
        context.send(viewAction: .setAgentSwitch(sessionID: sessionID, control: .recording, enabled: true))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(context.viewState.agentActionsInFlight.contains(.session(sessionID, .recording)), "On is still out")
        await waitUntil(seconds: 5) { context.viewState.agentActionsInFlight.isEmpty }

        let writes = Array(lab.backend.writeLog.dropFirst(writesBefore))
        #expect(writes.last == "recording on")
        #expect(writes.filter { $0 == "recording on" }.count == 1)
        #expect(context.viewState.agents.ownAgents.first?.shown.isRecording == true)
        #expect(context.viewState.agentCenter.lastError == nil)
    }

    /// The same race with Notes (review): a Notes write taken while the stop is out has its own record, so once the stop
    /// fails «Try again» still stops translation — it doesn't follow the language dropped behind the stop.
    @Test
    func aNotesWriteDuringAFailingStopLeavesTryAgainAStop() async {
        let lab = await makeLabTranslating()
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        guard let sessionID = own()?.control?.sessionID else {
            Issue.record("Your assistant isn't translating")
            return
        }
        let writesBefore = lab.backend.writeLog.count
        lab.backend.latency = .short
        lab.backend.latencyOverride = .milliseconds(500)
        // The stop and Notes are held at the backend until the test lets each through, whatever the load.
        let stop = HeldLabWrite()
        let notes = HeldLabWrite()
        lab.backend.holds = [.disableTranslation: stop.wait, .voiceSwitch(.summary): notes.wait]

        lab.backend.nextFailure = .network
        context.send(viewAction: .disableAgentTranslation(sessionID: sessionID))
        context.send(viewAction: .setMyLanguage("de"))
        context.send(viewAction: .toggleAssistantJob(.summary))
        await waitUntil { stop.hasArrived && notes.hasArrived }
        #expect(stop.hasArrived && notes.hasArrived, "both writes are out")
        stop.release()
        await waitUntil { context.viewState.agentCenter.lastError != nil }
        await waitUntil { !context.viewState.agentActionsInFlight.contains(.session(sessionID, .translation)) }

        #expect(context.viewState.agentActionsInFlight.contains(.session(sessionID, .summary)), "the Notes write is still out")
        #expect(context.viewState.myLanguage == "de")
        #expect(refusedJob(context) == .translation)
        #expect(own()?.isTranslationOn == true)

        context.send(viewAction: .retryAssistantJob(.translation))
        // Notes answers after the retried stop has gone through.
        await waitUntil { lab.backend.writeLog.dropFirst(writesBefore).contains("translation off") }
        #expect(context.viewState.agentActionsInFlight.contains(.session(sessionID, .summary)), "Notes is still out after the retried stop")
        notes.release()
        await waitUntil(seconds: 8) { own()?.isTranslationOn == false && context.viewState.agentActionsInFlight.isEmpty }

        let writes = Array(lab.backend.writeLog.dropFirst(writesBefore))
        #expect(writes.contains("translation off"), "«Try again» stops")
        #expect(!writes.contains { $0.hasPrefix("translation ") && $0 != "translation off" }, "it never moves the language")
        #expect(own()?.isTranslationOn == false)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// A stop that went through is not the write on record once translation starts again: a later language move that
    /// fails is retried as that move, never as a stop.
    @Test
    func afterAStopAndARestartTryAgainOnAFailedLanguageMoveMovesIt() async {
        let lab = await makeLabTranslating()
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        guard let sessionID = own()?.control?.sessionID else {
            Issue.record("Your assistant isn't translating")
            return
        }
        context.send(viewAction: .disableAgentTranslation(sessionID: sessionID))
        await waitUntil(seconds: 8) { own()?.isTranslationOn == false && context.viewState.agentActionsInFlight.isEmpty }
        context.send(viewAction: .produceTranslation)
        await waitUntil(seconds: 8) { own()?.isTranslationOn == true && context.viewState.translation.ownLanguage == "uk" }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }
        let writesBefore = lab.backend.writeLog.count

        lab.backend.nextFailure = .network
        context.send(viewAction: .setMyLanguage("de"))
        await waitUntil { context.viewState.agentCenter.lastError != nil }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }
        #expect(refusedJob(context) == .translation)
        #expect(lab.backend.writeLog.count == writesBefore)

        context.send(viewAction: .retryAssistantJob(.translation))
        await waitUntil(seconds: 8) { context.viewState.translation.ownLanguage == "de" && context.viewState.agentActionsInFlight.isEmpty }

        #expect(Array(lab.backend.writeLog.dropFirst(writesBefore)) == ["translation for_language de"], "«Try again» moves the language")
        #expect(own()?.isTranslationOn == true)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// The capsule's «Отменить» (D9) is a stop too: refused, it shows on Translation, and «Try again» stops again.
    @Test
    func aFailedCapsuleCancelShowsOnTranslationAndTryAgainStops() async {
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        let backend = NativeCallAssistantsLabBackend(cast: .onePerson, role: .moderator, latency: .none,
                                                     tool: NativeCallTranslationTool(isEnabled: true, language: "uk", translatesIfNobodyDoes: true),
                                                     joinDuration: .milliseconds(10))
        let lab = NativeCallAssistantsLiveLab(backend: backend)
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        await waitUntil(seconds: 5) {
            context.viewState.capsule.current?.action == .cancelTool && own()?.control != nil && own()?.isTranslationOn == true
        }
        guard let sessionID = own()?.control?.sessionID, context.viewState.capsule.current?.action == .cancelTool else {
            Issue.record("The chat's tool didn't switch translation on with «Отменить»")
            return
        }
        let writesBefore = backend.writeLog.count

        backend.nextFailure = .network
        context.send(viewAction: .runCapsuleAction)
        await waitUntil { context.viewState.agentCenter.lastError != nil }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }

        #expect(context.viewState.agents.panel.lastErrorScope == .session(sessionId: sessionID, row: .translation))
        #expect(refusedJob(context) == .translation)
        #expect(own()?.isTranslationOn == true)
        // It runs on, on the person's limit: said again where they tapped (agreed with Android, 2026-12-23).
        let capsule = context.viewState.capsule
        #expect(([capsule.current].compactMap(\.self) + capsule.pending).contains { $0.action == .cancelTool })

        context.send(viewAction: .retryAssistantJob(.translation))
        await waitUntil(seconds: 8) { own()?.isTranslationOn == false && context.viewState.agentActionsInFlight.isEmpty }

        #expect(Array(backend.writeLog.dropFirst(writesBefore)) == ["translation off"])
        #expect(own()?.shown.isConversationActive != true)
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// «Отменить» tapped before the assistant's session is known: the wish is kept, and what the tool turned on goes off as
    /// soon as it is. The capsule doesn't come back meanwhile.
    @Test
    func aCapsuleCancelBeforeTheSessionIsKnownIsKept() async {
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        let backend = NativeCallAssistantsLabBackend(cast: .onePerson, role: .moderator, latency: .none,
                                                     tool: NativeCallTranslationTool(isEnabled: true, language: "uk", translatesIfNobodyDoes: true),
                                                     joinDuration: .milliseconds(10))
        backend.isSessionsReadFailing = true
        let lab = NativeCallAssistantsLiveLab(backend: backend)
        let context = lab.viewModel.context
        await waitUntil(seconds: 5) { context.viewState.capsule.current?.action == .cancelTool }
        #expect(context.viewState.capsule.current?.action == .cancelTool)
        #expect(context.viewState.agentCenter.sessions.isEmpty)

        context.send(viewAction: .runCapsuleAction)
        await waitUntil { !context.viewState.agentCenter.isLoading }
        #expect(backend.writeLog.isEmpty)
        #expect(context.viewState.capsule.current?.action != .cancelTool)

        // Any read that names the session will do; Rust's own comes after its pause (its vectors, `undo`).
        backend.isSessionsReadFailing = false
        await lab.controller.reloaded()
        await waitUntil { !backend.writeLog.isEmpty }
        #expect(backend.writeLog == ["translation off"])
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// Every change of the person's language is told, before a translation that runs is moved to it: an assistant still being
    /// added for the one before gets this one.
    @Test
    func everyChangeOfMyLanguageIsToldBeforeItsTranslationMoves() async {
        let center = ListeningAgentCenter(config: .init(roomId: NativeCallAssistantsLabBackend.roomID, isConfigured: true))
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        let lab = NativeCallAssistantsLiveLab(backend: NativeCallAssistantsLabBackend(cast: .onePerson, role: .moderator, latency: .none,
                                                                                      joinDuration: .milliseconds(10)),
                                              haptics: .none,
                                              center: center)
        let context = lab.viewModel.context
        await waitForYourAssistant(context)
        context.send(viewAction: .produceTranslation)
        await waitUntil(seconds: 8) { context.viewState.agents.ownAgents.first?.shown.isTranslating == true }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }

        center.languages = []
        context.send(viewAction: .setMyLanguage("de"))
        #expect(center.languages == ["changed de", "translate de"])
        context.send(viewAction: .setMyLanguage("de"))
        #expect(center.languages.count == 2, "no change")
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
    }

    /// The private call: a refused switch from the talk to the interpreter is tried again as that switch, its pair not asked
    /// for a second time.
    @Test
    func inThePrivateCallTryAgainOnAFailedSwitchToTheInterpreterSwitches() async {
        let lab = makeLab(.privateCall)
        let context = lab.viewModel.context
        func own() -> NativeCallAgentPresentation.Agent? {
            context.viewState.agents.ownAgents.first
        }
        await waitUntil { context.viewState.agentCenter.isAvailable && own()?.shown.isConversationActive == true }
        await waitUntil { context.viewState.agentActionsInFlight.isEmpty }

        lab.backend.nextFailure = .network
        context.send(viewAction: .setNeighbourLanguage("fr"))
        await waitUntil { context.viewState.agentCenter.lastError != nil && context.viewState.switchingAssistantJob == nil }
        #expect(lab.backend.writeLog.isEmpty)
        guard let refused = refusedJob(context) else {
            Issue.record("Nothing says that the switch was refused")
            return
        }

        context.send(viewAction: .retryAssistantJob(refused))
        #expect(!context.isNeighbourLanguagePresented)
        await waitUntil(seconds: 15) { lab.backend.writeLog.count == 2 && context.viewState.switchingAssistantJob == nil }
        #expect(lab.backend.writeLog == ["conversation off", "translation pocket uk fr"])
        NativeCallAssistantsLiveLab.myLanguageStore.setNeighbourLanguage("fr")
    }

    /// The job whose row carries the sheet's error: the rule `NativeCallAssistantGroups.refusal(_:)` shows the reason,
    /// the red button and «Try again» by.
    private func refusedJob(_ context: NativeCallScreenViewModel.Context) -> SpiralAssistantJob? {
        let panel = context.viewState.agents.panel
        guard panel.lastError != nil, let control = context.viewState.agents.ownAgents.first?.control else { return nil }
        return SpiralAssistantJob.allCases.first { panel.lastErrorScope == .session(sessionId: control.sessionID, row: $0.row) }
    }
}

// MARK: - 1.0.5

extension NativeCallTranslationLabTests {
    /// 1.0.5 (review): your assistants' read failed, so «Продолжить» finds none to bring. It opens the sheet on
    /// its unavailable card, which reads again, rather than doing nothing.
    @Test
    func continuingAfterAFailedReadOpensTheSheet() async {
        NativeCallAssistantsLiveLab.myLanguageStore.clearChoice()
        let backend = NativeCallAssistantsLabBackend(cast: .group, role: .moderator, latency: .none)
        backend.isSessionsReadFailing = true
        let lab = NativeCallAssistantsLiveLab(backend: backend)
        let context = lab.viewModel.context
        await waitUntil { !context.viewState.agentCenter.isLoading && context.viewState.agentCenter.lastError != nil }
        #expect(!context.viewState.agentCenter.isAvailable)
        #expect(!context.isAgentCenterPresented)

        context.send(viewAction: .continueTranslation(language: "uk"))
        #expect(context.isAgentCenterPresented)

        // The sheet's own read fails too, and closing the sheet clears the error: «Continue» stays enabled.
        await lab.controller.reloaded() // Waits for the sheet's read, then reads once more.
        await waitUntil { context.viewState.agentCenter.lastError != nil && !context.viewState.agentCenter.isLoading }
        #expect(context.viewState.agentCenter.lastError != nil)
        context.send(viewAction: .dismissAgentCenter)
        await waitUntil { context.viewState.agentCenter.lastError == nil }
        #expect(context.viewState.agentCenter.lastError == nil)
        #expect(!context.viewState.agentCenter.isAvailable)
        #expect(context.viewState.translation.canContinueStoppedTracks)
    }
}

/// A write the lab's backend holds (`NativeCallAssistantsLabBackend.holds`) until the test releases it.
private final class HeldLabWrite {
    private(set) var hasArrived = false
    private let gate = AsyncStream<Void>.makeStream()

    func wait() async {
        hasArrived = true
        for await _ in gate.stream { }
    }

    func release() {
        gate.continuation.finish()
    }
}

#endif
