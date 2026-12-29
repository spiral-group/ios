//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (operator, 2026-12-03: «Питати перед увімкненням»): arming a room tool asks to allow AI first. The
// room tools form arms through `ToolArmingConsent` (call translation asks by Rust's rule, in
// `CallTranslationLanguageAndToolTests`); the backend's `409 /errors/ai-consent-required` (backend 3c195159) asks too.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

private let roomID = "!room:example.com"
private let agentID = "agent-1"
private let version = "2026-10-10"

@MainActor
struct ToolArmingConsentTests {
    // MARK: - The room tools form

    /// The safety net: the app didn't know the consent was off, the arm's 409 brings up the sheet.
    @Test
    func theArmsConsentRefusalShowsTheSheet() async throws {
        let service = Self.service(armResults: [.failure(.aiConsentRequired)])
        let viewModel = try await Self.armForm(service: service, consent: nil)

        let sheet = deferFulfillment(viewModel.context.observe(\.viewState.bindings.aiConsentPrompt)) { $0 != nil }
        viewModel.context.send(viewAction: .submit)
        try await sheet.fulfill()

        let prompt = try #require(viewModel.context.viewState.bindings.aiConsentPrompt)
        #expect(prompt.viewModel.context.viewState.toolContext == UntranslatedL10n.screenAiConsentPromptToolContext(AgentToolKind.translate.title))
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1)
        #expect(viewModel.context.viewState.bindings.alertInfo == nil)
    }

    /// «Allow» records the grant, then the arm goes out once more and the form closes.
    @Test
    func allowGrantsAndArmsAgainOnce() async throws {
        let service = Self.service(armResults: [.failure(.aiConsentRequired), .success(())])
        let viewModel = try await Self.armForm(service: service, consent: nil)

        let finished = deferFulfillment(viewModel.actionsPublisher) { if case .finished = $0 { true } else { false } }
        try await Self.answer(.allow, on: viewModel)
        try await finished.fulfill()

        #expect(service.setAIConsentGrantedReceivedInvocations == [true])
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 2)
        #expect(viewModel.context.viewState.bindings.aiConsentPrompt == nil)
    }

    /// Refused again after «Allow»: the form's usual error, and neither a second sheet nor a third arm.
    @Test
    func aSecondRefusalAfterAllowIsTheErrorNotALoop() async throws {
        let service = Self.service(armResults: [.failure(.aiConsentRequired), .failure(.aiConsentRequired)])
        let viewModel = try await Self.armForm(service: service, consent: nil)

        let alert = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        try await Self.answer(.allow, on: viewModel)
        try await alert.fulfill()

        #expect(viewModel.context.viewState.bindings.alertInfo?.id == .armFailed)
        #expect(viewModel.context.viewState.bindings.alertInfo?.message == L10n.errorUnknown)
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 2)
        #expect(service.setAIConsentGrantedCallsCount == 1)
        #expect(viewModel.context.viewState.bindings.aiConsentPrompt == nil)
    }

    /// «Not now»: nothing armed, nothing recorded, no error, and the form as the person left it.
    @Test
    func notNowArmsNothing() async throws {
        let service = Self.service(armResults: [.success(())])
        let viewModel = try await Self.armForm(service: service, consent: false)

        let noFinish = deferFailure(viewModel.actionsPublisher, timeout: .milliseconds(500)) { if case .finished = $0 { true } else { false } }
        try await Self.answer(.notNow, on: viewModel)
        try await noFinish.fulfill()

        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 0)
        #expect(!service.setAIConsentGrantedCalled)
        #expect(viewModel.context.viewState.bindings.alertInfo == nil)
        #expect(viewModel.context.viewState.bindings.aiConsentPrompt == nil)
        #expect(viewModel.context.language == "en")
        #expect(!viewModel.context.viewState.isSubmitting)
    }

    /// The pre-check: consent known off and the kind needs it, so the sheet comes up before any request.
    @Test
    func consentKnownOffAsksBeforeTheRequest() async throws {
        let service = Self.service(armResults: [.success(())])
        let viewModel = try await Self.armForm(service: service, consent: false)

        let sheet = deferFulfillment(viewModel.context.observe(\.viewState.bindings.aiConsentPrompt)) { $0 != nil }
        viewModel.context.send(viewAction: .submit)
        try await sheet.fulfill()
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 0)

        let finished = deferFulfillment(viewModel.actionsPublisher) { if case .finished = $0 { true } else { false } }
        let prompt = try #require(viewModel.context.viewState.bindings.aiConsentPrompt)
        prompt.viewModel.context.send(viewAction: .allow)
        try await finished.fulfill()
        #expect(service.setAIConsentGrantedReceivedInvocations == [true])
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1)
    }

    /// A grant made elsewhere (in a call, on another device) isn't in what the store holds: the consent is read again
    /// before asking, and the arm goes out without a sheet.
    @Test
    func aGrantMadeElsewhereIsReadBeforeAsking() async throws {
        let service = Self.service(armResults: [.success(())])
        let viewModel = try await Self.armForm(service: service, consent: false)
        service.fetchAIConsentReturnValue = .success(AIConsent(isGranted: true, currentVersion: version, decidedVersion: version))

        let noSheet = deferFailure(viewModel.context.observe(\.viewState.bindings.aiConsentPrompt), timeout: .milliseconds(500)) { $0 != nil }
        let finished = deferFulfillment(viewModel.actionsPublisher) { if case .finished = $0 { true } else { false } }
        viewModel.context.send(viewAction: .submit)
        try await finished.fulfill()
        try await noSheet.fulfill()

        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1)
        #expect(!service.setAIConsentGrantedCalled)
    }

    /// «Allow» whose save fails keeps the sheet with its error and arms nothing; «Not now» then leaves the tool off.
    @Test
    func aGrantThatFailsToSaveArmsNothing() async throws {
        let service = Self.service(armResults: [.success(())])
        service.setAIConsentGrantedClosure = { _ in .failure(.serverError(status: 500)) }
        let viewModel = try await Self.armForm(service: service, consent: false)

        let sheet = deferFulfillment(viewModel.context.observe(\.viewState.bindings.aiConsentPrompt)) { $0 != nil }
        viewModel.context.send(viewAction: .submit)
        try await sheet.fulfill()
        let prompt = try #require(viewModel.context.viewState.bindings.aiConsentPrompt)
        let saveFailed = deferFulfillment(prompt.viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0?.id == .saveFailed }
        prompt.viewModel.context.send(viewAction: .allow)
        try await saveFailed.fulfill()
        #expect(viewModel.context.viewState.bindings.aiConsentPrompt != nil)

        let closed = deferFulfillment(viewModel.context.observe(\.viewState.bindings.aiConsentPrompt)) { $0 == nil }
        prompt.viewModel.context.send(viewAction: .notNow)
        try await closed.fulfill()

        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 0)
        #expect(service.setAIConsentGrantedCallsCount == 1)
        #expect(viewModel.context.viewState.bindings.alertInfo == nil)
    }

    // MARK: - The sheet's prompter

    /// The sheet that went away was never answered; a late dismissal of an earlier sheet answers nothing; a second ask
    /// while one waits isn't put.
    @Test
    func thePrompterAnswersOnlyForTheSheetUp() async throws {
        let seen = PrompterSeen()
        let prompter = ToolAIConsentPrompter(store: AgentsStore.standalone(service: AgentPlatformServiceMock()),
                                             privacyURL: "https://spiral.md/brand/privacy") { seen.shown = $0 }
        let ask = Task { await prompter.askToAllowAI(toolName: "Translate") }
        try await Self.waitUntil { seen.shown != nil }
        let current = try #require(seen.shown)

        #expect(await prompter.askToAllowAI(toolName: "Simplify") == .notAsked, "a second ask while one waits")
        prompter.sheetDismissed(id: UUID())
        #expect(seen.shown?.id == current.id, "an earlier sheet's dismissal answers nothing")

        prompter.sheetDismissed(id: current.id)
        #expect(await ask.value == .notAsked, "nobody answered: a route or a call took it down")
        #expect(seen.shown == nil)
    }

    /// The screen went away: the sheet up comes down unanswered, which is no «Not now», and nothing is put up for an ask
    /// after that — a 409 landing after the screen closed must not leave an ask waiting for good.
    @Test("A closed prompter leaves the sheet up and every later ask unanswered")
    func aClosedPrompterAsksNothing() async throws {
        let seen = PrompterSeen()
        let prompter = ToolAIConsentPrompter(store: AgentsStore.standalone(service: AgentPlatformServiceMock()),
                                             privacyURL: "https://spiral.md/brand/privacy") { seen.shown = $0 }
        let ask = Task { await prompter.askToAllowAI(toolName: "Translate") }
        try await Self.waitUntil { seen.shown != nil }

        prompter.close()
        #expect(await ask.value == .notAsked)
        #expect(seen.shown == nil)

        #expect(await prompter.askToAllowAI(toolName: "Simplify") == .notAsked)
        #expect(seen.shown == nil, "nothing is put up once closed")
    }

    /// The form closed while its arm was out: the 409 that lands after it asks nobody and arms nothing.
    @Test("A form closed before the 409 lands asks nobody")
    func aFormClosedBeforeThe409AsksNobody() async throws {
        let service = Self.service(armResults: [.failure(.aiConsentRequired)])
        let gate = ArmGate()
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDClosure = { _, _, _, _, _ in
            await gate.passage()
            return .failure(.aiConsentRequired)
        }
        let viewModel = try await Self.armForm(service: service, consent: nil)

        let noSheet = deferFailure(viewModel.context.observe(\.viewState.bindings.aiConsentPrompt), timeout: .milliseconds(500)) { $0 != nil }
        viewModel.context.send(viewAction: .submit)
        try await Self.waitUntil { service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1 }
        viewModel.stop()
        gate.isOpen = true
        try await noSheet.fulfill()
        try await Self.waitUntil { !viewModel.context.viewState.isSubmitting }

        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1)
        #expect(!service.setAIConsentGrantedCalled)
        #expect(viewModel.context.viewState.bindings.alertInfo == nil)
    }

    /// A kind the catalog says needs no consent never asks, whatever the consent.
    @Test
    func aKindThatNeedsNoConsentNeverAsks() async throws {
        let service = Self.service(armResults: [.success(())])
        let viewModel = try await Self.armForm(service: service, consent: false, needsAIConsent: false)

        let noSheet = deferFailure(viewModel.context.observe(\.viewState.bindings.aiConsentPrompt), timeout: .milliseconds(500)) { $0 != nil }
        let finished = deferFulfillment(viewModel.actionsPublisher) { if case .finished = $0 { true } else { false } }
        viewModel.context.send(viewAction: .submit)
        try await finished.fulfill()
        try await noSheet.fulfill()

        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1)
        #expect(!service.setAIConsentGrantedCalled)
    }

    /// Consent given: the arm goes out with no sheet.
    @Test
    func consentGivenArmsWithoutAsking() async throws {
        let service = Self.service(armResults: [.success(())])
        let viewModel = try await Self.armForm(service: service, consent: true)

        let finished = deferFulfillment(viewModel.actionsPublisher) { if case .finished = $0 { true } else { false } }
        viewModel.context.send(viewAction: .submit)
        try await finished.fulfill()

        #expect(viewModel.context.viewState.bindings.aiConsentPrompt == nil)
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1)
    }

    // MARK: - The one path

    /// An edit asks the same way, and the retry still replaces the edited tool.
    @Test
    func anEditAsksAndRetriesTheSameReplacement() async {
        let service = Self.service(armResults: [.failure(.aiConsentRequired), .success(())])
        let asker = ToolAIConsentAskerStub(answer: .allowed)
        let consent = ToolArmingConsent(store: AgentsStore.standalone(service: service), asker: asker)

        let result = await consent.arm(service: service, agentID: agentID, roomID: roomID, params: .simplify,
                                       trigger: .onMessage(senderScope: .anyone), replacesToolID: "old-1", toolName: "Simplify")

        #expect((try? result.get()) != nil)
        #expect(asker.asked == ["Simplify"])
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedArguments?.replacesToolID == "old-1")
        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 2)
    }

    /// Any other refusal is returned as it is, with no sheet.
    @Test
    func anotherRefusalNeverAsks() async {
        let service = Self.service(armResults: [.failure(.server)])
        let asker = ToolAIConsentAskerStub(answer: .allowed)
        let consent = ToolArmingConsent(store: AgentsStore.standalone(service: service), asker: asker)

        let result = await consent.arm(service: service, agentID: agentID, roomID: roomID, params: .simplify,
                                       trigger: .onMessage(senderScope: .anyone), replacesToolID: nil, toolName: "Simplify")

        guard case .failure(.write(.server)) = result else {
            Issue.record("A 503 should come back as it is")
            return
        }
        #expect(asker.asked.isEmpty)
    }

    // MARK: - Helpers

    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }

    /// A mock whose arms answer `armResults` in turn (the last one again after that), and whose consent write lands.
    private static func service(armResults: [Result<Void, SpiralToolWriteError>]) -> AgentPlatformServiceMock {
        let service = AgentPlatformServiceMock()
        var results = armResults
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDClosure = { _, _, _, _, _ in
            results.count > 1 ? results.removeFirst() : results[0]
        }
        service.setAIConsentGrantedClosure = { granted in
            .success(AIConsent(isGranted: granted, currentVersion: version, decidedVersion: version))
        }
        return service
    }

    /// The Translate form, its catalogue read and the person's consent read (`nil`: never read).
    private static func armForm(service: AgentPlatformServiceMock,
                                consent isGranted: Bool?,
                                needsAIConsent: Bool = true) async throws -> ArmToolScreenViewModel {
        service.fetchToolsCatalogAgentIDRoomIDReturnValue = .success(ToolsCatalogView(textTranslationLanguages: [.init(code: "en", displayName: "English")],
                                                                                      voiceTranslationLanguages: [],
                                                                                      availableToolKinds: ["translate"],
                                                                                      aiConsentKinds: needsAIConsent ? ["translate"] : []))
        let store = AgentsStore.standalone(service: service)
        if let isGranted {
            service.fetchAIConsentReturnValue = .success(AIConsent(isGranted: isGranted, currentVersion: version,
                                                                   decidedVersion: isGranted ? version : nil))
            await store.reread(.aiConsent)
        }
        let viewModel = ArmToolScreenViewModel(roomID: roomID, agentID: agentID, agentDisplayName: "Aria", kind: .translate,
                                               agentPlatformService: service, store: store)
        let read = deferFulfillment(viewModel.context.observe(\.viewState.isLoadingLanguages)) { !$0 }
        try await read.fulfill()
        viewModel.context.language = "en"
        return viewModel
    }

    /// Submits the form and answers the sheet it brings up.
    private static func answer(_ action: AIConsentPromptScreenViewAction, on viewModel: ArmToolScreenViewModel) async throws {
        let sheet = deferFulfillment(viewModel.context.observe(\.viewState.bindings.aiConsentPrompt)) { $0 != nil }
        viewModel.context.send(viewAction: .submit)
        try await sheet.fulfill()
        let prompt = try #require(viewModel.context.viewState.bindings.aiConsentPrompt)
        prompt.viewModel.context.send(viewAction: action)
    }
}

/// What the prompter put up.
@MainActor
private final class PrompterSeen {
    var shown: ToolAIConsentPrompt?
}

/// Holds an arm's answer until the test opens it.
@MainActor
private final class ArmGate {
    var isOpen = false

    func passage() async {
        while !isOpen {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Answers every ask with `answer`, and keeps the tool names it was asked for.
@MainActor
final class ToolAIConsentAskerStub: ToolAIConsentAsking {
    let answer: ToolAIConsentAnswer
    private(set) var asked: [String] = []

    init(answer: ToolAIConsentAnswer) {
        self.answer = answer
    }

    func askToAllowAI(toolName: String) async -> ToolAIConsentAnswer {
        asked.append(toolName)
        return answer
    }
}
