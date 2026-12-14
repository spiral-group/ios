//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM: Agent Platform feature (Brief 0036 / ADR-0048).
// The Spiral feature is built on Element's `TemplateScreenViewModelTests.swift`.
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct ArmToolScreenViewModelTests {
    @Test
    func submitTranslate_armsTypedParamsAndTrigger() async throws {
        let service = AgentPlatformServiceMock()
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .success(())

        let viewModel = Self.makeViewModel(service: service, kind: .translate)
        viewModel.context.language = "English"
        viewModel.context.scope = .anyone

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .finished = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .submit)
        try await deferred.fulfill()

        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1)
        let received = try #require(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedArguments)
        #expect(received.params == .translate(targetLanguage: "English"))
        #expect(received.trigger == .onMessage(senderScope: .anyone))
    }

    @Test(arguments: [(AgentToolKind.callSummary, ToolParams.callSummary),
                      (.callRecording, .callRecording)])
    func submitCallTool_usesFixedVoiceTrigger(kind: AgentToolKind, params: ToolParams) async throws {
        let service = AgentPlatformServiceMock()
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .success(())
        let viewModel = Self.makeViewModel(service: service, kind: kind)

        #expect(!viewModel.context.viewState.showsScopeSelector)
        #expect(viewModel.context.viewState.canSubmit)

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .finished = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .submit)
        try await deferred.fulfill()

        let received = try #require(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedArguments)
        #expect(received.params == params)
        #expect(received.trigger == .onVoiceCall(speakerScope: .anyone))
    }

    @Test
    func submitSpecificSenders_carriesMembersInScope() async throws {
        let service = AgentPlatformServiceMock()
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .success(())

        let viewModel = Self.makeViewModel(service: service, kind: .translate)
        viewModel.context.language = "English"
        viewModel.context.scope = .specificSenders
        viewModel.applyMemberSelection(["@bob:host"])

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .finished = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .submit)
        try await deferred.fulfill()

        let received = try #require(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedArguments)
        #expect(received.trigger == .onMessage(senderScope: .specificSenders(members: ["@bob:host"])))
    }

    @Test
    func submitBlocked_whenTranslateLanguageEmpty() {
        let viewModel = Self.makeViewModel(service: AgentPlatformServiceMock(), kind: .translate)
        viewModel.context.scope = .anyone
        // No language typed.
        #expect(!viewModel.context.viewState.canSubmit)
    }

    @Test
    func submitBlocked_whenSpecificSendersHasNoMembers() {
        let viewModel = Self.makeViewModel(service: AgentPlatformServiceMock(), kind: .translate)
        viewModel.context.language = "English"
        viewModel.context.scope = .specificSenders
        #expect(!viewModel.context.viewState.canSubmit)
    }

    @Test
    func simplify_needsNoParamsAndCanSubmit() {
        let viewModel = Self.makeViewModel(service: AgentPlatformServiceMock(), kind: .simplify)
        viewModel.context.scope = .anyone
        #expect(viewModel.context.viewState.canSubmit)
    }

    /// Board 2: a new tool opens the same form without "Turn off", which an edit has.
    @Test
    func aNewToolHasNoTurnOff() {
        let viewModel = Self.makeViewModel(service: AgentPlatformServiceMock(), kind: .translate)
        #expect(!viewModel.context.viewState.isEditing)

        let edit = Self.editViewModel(params: .translate(targetLanguage: "German"),
                                      trigger: .onMessage(senderScope: .anyone),
                                      service: AgentPlatformServiceMock())
        #expect(edit.context.viewState.isEditing)
    }

    @Test
    func turnOff_disablesTheEditedTool() async throws {
        let service = AgentPlatformServiceMock()
        service.disableToolAgentIDRoomIDToolIDReturnValue = .success(())
        let viewModel = Self.editViewModel(params: .translate(targetLanguage: "German"),
                                           trigger: .onMessage(senderScope: .anyone),
                                           service: service)

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .finished = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .turnOff)
        try Self.confirmTurnOff(viewModel)
        try await deferred.fulfill()

        #expect(service.disableToolAgentIDRoomIDToolIDCallsCount == 1)
        #expect(service.disableToolAgentIDRoomIDToolIDReceivedArguments?.toolID == "old-1")
    }

    /// Re-walk R5: a mistap on "Turn off" turned the room's tool off at once.
    /// It asks first, and cancelling leaves the tool on.
    @Test
    func turnOff_asksFirstAndCancelLeavesToolsOn() async throws {
        let service = AgentPlatformServiceMock()
        service.disableToolAgentIDRoomIDToolIDReturnValue = .success(())
        let viewModel = Self.editViewModel(params: .translate(targetLanguage: "German"),
                                           trigger: .onMessage(senderScope: .anyone),
                                           service: service)

        viewModel.context.send(viewAction: .turnOff)

        let alert = try #require(viewModel.context.viewState.bindings.alertInfo)
        #expect(alert.id == .confirmTurnOff)
        #expect(alert.secondaryButton?.role == .destructive)
        alert.primaryButton.action?()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!service.disableToolAgentIDRoomIDToolIDCalled)
    }

    private static func confirmTurnOff(_ viewModel: ArmToolScreenViewModel) throws {
        let alert = try #require(viewModel.context.viewState.bindings.alertInfo)
        #expect(alert.id == .confirmTurnOff)
        let turnOff = try #require(alert.secondaryButton?.action)
        turnOff()
    }

    @Test
    func armFailure_showsAlertAndDoesNotFinish() async throws {
        let service = AgentPlatformServiceMock()
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .failure(.unknown)

        let viewModel = Self.makeViewModel(service: service, kind: .translate)
        viewModel.context.language = "English"

        var finished = false
        let cancellable = viewModel.actionsPublisher.sink { action in
            if case .finished = action { finished = true }
        }
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.send(viewAction: .submit)
        try await deferred.fulfill()
        cancellable.cancel()

        #expect(viewModel.context.viewState.bindings.alertInfo?.id == .armFailed)
        #expect(viewModel.context.viewState.bindings.alertInfo?.message == L10n.errorUnknown)
        #expect(!finished)
    }

    /// Review: a failure whose cause is known says so; only the rest stay generic.
    @Test(arguments: [(SpiralToolWriteError.forbidden, UntranslatedL10n.screenArmToolErrorForbidden),
                      (.server, UntranslatedL10n.screenArmToolErrorServer),
                      (.unknown, L10n.errorUnknown)])
    func armFailure_saysWhatIsKnown(error: SpiralToolWriteError, message: String) async throws {
        let service = AgentPlatformServiceMock()
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .failure(error)

        let viewModel = Self.makeViewModel(service: service, kind: .translate)
        viewModel.context.language = "English"

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.send(viewAction: .submit)
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.bindings.alertInfo?.message == message)
    }

    @Test
    func turnOffFailure_saysWhatIsKnown() async throws {
        let service = AgentPlatformServiceMock()
        service.disableToolAgentIDRoomIDToolIDReturnValue = .failure(.forbidden)

        let viewModel = Self.editViewModel(params: .translate(targetLanguage: "German"),
                                           trigger: .onMessage(senderScope: .anyone),
                                           service: service)

        viewModel.context.send(viewAction: .turnOff)
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0?.id == .disableFailed }
        try Self.confirmTurnOff(viewModel)
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.bindings.alertInfo?.id == .disableFailed)
        #expect(viewModel.context.viewState.bindings.alertInfo?.message == UntranslatedL10n.screenArmToolErrorForbidden)
    }

    /// ADR-0088: each refusal the owner can act on says what to do, not
    /// "something went wrong".
    @Test(arguments: [(SpiralToolWriteError.capReached, UntranslatedL10n.screenArmToolErrorCapReached),
                      (.duplicate, UntranslatedL10n.screenArmToolErrorDuplicate),
                      (.doesNotFireHere, UntranslatedL10n.screenArmToolErrorDoesNotFireHere),
                      (.agentDoesNotJoinCalls, UntranslatedL10n.screenArmToolErrorAgentDoesNotJoinCalls)])
    func armRefusal_showsItsOwnMessage(refusal: SpiralToolWriteError, message: String) async throws {
        let service = AgentPlatformServiceMock()
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .failure(refusal)

        let viewModel = Self.makeViewModel(service: service, kind: .translate)
        viewModel.context.language = "English"

        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.send(viewAction: .submit)
        try await deferred.fulfill()

        #expect(viewModel.context.viewState.bindings.alertInfo?.id == .armFailed)
        #expect(viewModel.context.viewState.bindings.alertInfo?.message == message)
    }

    /// Review #4: the form holds the id of a tool that was turned off
    /// elsewhere. It says so, and on OK closes so the list reloads, rather
    /// than leaving the owner retrying a stale edit.
    @Test
    func editOfAToolTurnedOffElsewhere_saysSoThenClosesAndReloads() async throws {
        let service = AgentPlatformServiceMock()
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .failure(.replacedGone)

        let viewModel = Self.editViewModel(params: .translate(targetLanguage: "German"),
                                           trigger: .onMessage(senderScope: .anyone),
                                           service: service)
        viewModel.context.language = "French"

        var finished = false
        let cancellable = viewModel.actionsPublisher.sink { action in
            if case .finished = action { finished = true }
        }
        let alertShown = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0 != nil }
        viewModel.context.send(viewAction: .submit)
        try await alertShown.fulfill()

        let alert = try #require(viewModel.context.viewState.bindings.alertInfo)
        #expect(alert.message == UntranslatedL10n.screenArmToolErrorReplacedGone)
        #expect(!finished, "the owner reads why before the form goes")

        alert.primaryButton.action?()
        #expect(finished)
        cancellable.cancel()
    }

    @Test
    func selectMembers_emitsActionWithCurrentSelection() async throws {
        let viewModel = Self.makeViewModel(service: AgentPlatformServiceMock(), kind: .translate)
        viewModel.context.scope = .everyoneExcept
        viewModel.applyMemberSelection(["@a:host"])

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .selectMembers(let current) = action { return current == ["@a:host"] }
            return false
        }
        viewModel.context.send(viewAction: .selectMembers)
        try await deferred.fulfill()
    }

    @Test
    func selectLanguage_emitsActionWithTextCatalogAndCurrentCode() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchToolsCatalogAgentIDRoomIDReturnValue = .success(Self.catalog)

        let viewModel = Self.makeViewModel(service: service, kind: .translate)
        // The catalog fetch is fired at init; wait until the text set lands.
        try await Self.waitForLanguages(viewModel, expected: Self.textLanguages)
        viewModel.applyLanguageSelection("uk")

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            // A translate (text) tool offers the TEXT catalog set, never the
            // device ISO catalogue nor the voice set.
            if case .selectLanguage(let languages, let current) = action {
                return current == "uk" && languages == Self.textLanguages
            }
            return false
        }
        viewModel.context.send(viewAction: .selectLanguage)
        try await deferred.fulfill()
    }

    /// A failed read of the catalogue says so and reads again: an empty picker would read as "no languages".
    @Test
    func selectLanguage_catalogFailure_saysSoAndReadsAgain() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchToolsCatalogAgentIDRoomIDReturnValue = .failure(.serverError(status: 500))

        let viewModel = Self.makeViewModel(service: service, kind: .translate)
        let read = deferFulfillment(viewModel.context.observe(\.viewState.isLoadingLanguages)) { !$0 }
        try await read.fulfill()

        var opened = false
        let cancellable = viewModel.actionsPublisher.sink { action in
            if case .selectLanguage = action { opened = true }
        }
        defer { cancellable.cancel() }
        viewModel.context.send(viewAction: .selectLanguage)

        #expect(viewModel.context.viewState.bindings.alertInfo?.id == .languagesFailed)
        #expect(!opened)
        for _ in 0..<100 where service.fetchToolsCatalogAgentIDRoomIDCallsCount < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(service.fetchToolsCatalogAgentIDRoomIDCallsCount >= 2)
    }

    @Test
    func applyLanguageSelection_armsThatCode() async throws {
        let service = AgentPlatformServiceMock()
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .success(())

        let viewModel = Self.makeViewModel(service: service, kind: .translate)
        viewModel.applyLanguageSelection("de")
        viewModel.context.scope = .anyone

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .finished = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .submit)
        try await deferred.fulfill()

        let received = try #require(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedArguments)
        #expect(received.params == .translate(targetLanguage: "de"))
    }

    // MARK: - The people row (1.0.4 low defect #25)

    /// The row under «Specific people» names the people, not their MXIDs; an MXID shows only for someone whose name
    /// isn't known (or is blank), so nobody silently drops out of the list.
    @Test
    func thePeopleRowShowsNamesAndAnMXIDOnlyWhenTheNameIsUnknown() {
        var state = ArmToolScreenViewState(kind: .translate,
                                           isEditing: false,
                                           agentDisplayName: "Aria",
                                           bindings: .init(scope: .specificSenders, members: ["@bob:host", "@carol:host", "@dan:host"]))
        state.memberDisplayNames = ["@bob:host": "Bob", "@dan:host": ""]

        #expect(state.membersDescription == "Bob, @carol:host, @dan:host")
    }

    @Test
    func thePeopleRowSaysNobodyWhenNobodyIsPicked() {
        let state = ArmToolScreenViewState(kind: .translate, isEditing: false, agentDisplayName: "Aria",
                                           bindings: .init(scope: .specificSenders))

        #expect(state.membersDescription == UntranslatedL10n.screenArmToolMembersNone)
    }

    /// The picker knows the names of the people it offers: they come back with the selection, and the arm still
    /// carries the MXIDs.
    @Test
    func peoplePickedByNameAreShownByNameAndArmedByMXID() async throws {
        let service = AgentPlatformServiceMock()
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .success(())
        let viewModel = Self.makeViewModel(service: service, kind: .translate)
        viewModel.context.language = "English"
        viewModel.context.scope = .specificSenders

        viewModel.applyMemberSelection(["@bob:host", "@carol:host"], displayNames: ["@bob:host": "Bob", "@carol:host": "Carol"])

        #expect(viewModel.context.viewState.membersDescription == "Bob, Carol")
        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .finished = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .submit)
        try await deferred.fulfill()
        let received = try #require(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedArguments)
        #expect(received.trigger == .onMessage(senderScope: .specificSenders(members: ["@bob:host", "@carol:host"])))
    }

    /// Two people with one name are told apart by their MXIDs; a name nobody else has stays bare.
    @Test
    func aNameTwoPeopleShareCarriesTheirMXIDs() {
        var state = ArmToolScreenViewState(kind: .translate, isEditing: false, agentDisplayName: "Aria",
                                           bindings: .init(scope: .specificSenders, members: ["@alex1:host", "@bob:host", "@alex2:host"]))
        state.memberDisplayNames = ["@alex1:host": "Alex", "@bob:host": "Bob", "@alex2:host": "Alex"]

        #expect(state.membersDescription == "Alex (@alex1:host), Bob, Alex (@alex2:host)")
    }

    /// The names come from the room's members; a member with no display name has none to give.
    @Test
    func theRoomsMembersGiveTheirNames() {
        let members = [RoomMemberProxyMock(with: .init(userID: "@bob:host", displayName: "Bob", membership: .join)),
                       RoomMemberProxyMock(with: .init(userID: "@carol:host", displayName: nil, membership: .join))]

        #expect(ArmToolScreenViewState.displayNames(of: members) == ["@bob:host": "Bob"])
    }

    /// Editing a tool scoped to people shows them by their names in the room, which follow the room's members.
    @Test
    func anEditedToolsPeopleShowByTheirNamesInTheRoom() async throws {
        let viewModel = Self.editViewModel(params: .translate(targetLanguage: "English"),
                                           trigger: .onMessage(senderScope: .specificSenders(members: ["@bob:host", "@carol:host"])),
                                           service: AgentPlatformServiceMock())
        #expect(viewModel.context.viewState.membersDescription == "@bob:host, @carol:host", "no names before the room's")
        let members = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([RoomMemberProxyMock(with: .init(userID: "@bob:host", displayName: "Bob", membership: .join))])
        let roomProxy = JoinedRoomProxyMock(.init())
        roomProxy.membersPublisher = members.asCurrentValuePublisher()

        viewModel.showMemberNames(from: roomProxy)
        try await Self.eventually { viewModel.context.viewState.membersDescription == "Bob, @carol:host" }

        members.send(members.value + [RoomMemberProxyMock(with: .init(userID: "@carol:host", displayName: "Carol", membership: .join))])
        try await Self.eventually { viewModel.context.viewState.membersDescription == "Bob, Carol" }
    }

    private static func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition(), sourceLocation: sourceLocation)
    }

    // MARK: - Edit mode (F3c)

    @Test
    func editInit_seedsFormFromExistingTool() {
        let viewModel = Self.editViewModel(params: .rephrase(instruction: "more polite"),
                                           trigger: .onMessage(senderScope: .everyoneExcept(members: ["@bob:host"])),
                                           service: AgentPlatformServiceMock())
        #expect(viewModel.context.viewState.isEditing)
        #expect(viewModel.context.viewState.kind == .rephrase)
        #expect(viewModel.context.instruction == "more polite")
        #expect(viewModel.context.scope == .everyoneExcept)
        #expect(viewModel.context.viewState.bindings.members == ["@bob:host"])
    }

    @Test
    func editInit_seedsTranslateLanguage() {
        let viewModel = Self.editViewModel(params: .translate(targetLanguage: "German"),
                                           trigger: .onMessage(senderScope: .anyone),
                                           service: AgentPlatformServiceMock())
        #expect(viewModel.context.viewState.kind == .translate)
        #expect(viewModel.context.language == "German")
        #expect(viewModel.context.scope == .anyone)
    }

    /// Rust's form says what an edit may hold (`spiralToolFormForEdit`, vectors forEdit-08, 09): a text tool on a
    /// call's trigger, or a call tool for some speakers only, isn't opened, so a save can't rewrite what was never shown.
    @Test(arguments: [(ToolParams.translate(targetLanguage: "uk"), TriggerKind.onVoiceCall(speakerScope: .anyone)),
                      (.callSummary, .onVoiceCall(speakerScope: .ownerOnly))])
    func anEditTheFormCantHoldDoesNotOpen(params: ToolParams, trigger: TriggerKind) throws {
        let service = AgentPlatformServiceMock()
        Self.withDefaultCatalog(service)
        let tool = RoomToolView(toolID: "old-1", toolKind: params.kind, triggerKind: "on_voice_call", targetLanguage: nil,
                                params: params, trigger: trigger, appliesToViewer: .yes)
        let detail = try #require(ActiveToolDetail(tool))
        #expect(ArmToolScreenViewModel(roomID: "!room:example.com",
                                       agentID: "agent-1",
                                       agentDisplayName: "Aria",
                                       editing: detail,
                                       agentPlatformService: service,
                                       store: AgentsStore.standalone(service: service)) == nil)
    }

    /// ADR-0088: an edit is ONE arm carrying the replaced id; the backend
    /// turns the old tool off in the same transaction, so a separate disable
    /// would only fail (the tool is already off) or race the arm.
    @Test
    func editSubmit_replacesInOneArmCall() async throws {
        let service = AgentPlatformServiceMock()
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .success(())
        service.disableToolAgentIDRoomIDToolIDReturnValue = .success(())

        let viewModel = Self.editViewModel(params: .translate(targetLanguage: "German"),
                                           trigger: .onMessage(senderScope: .anyone),
                                           service: service)
        viewModel.context.language = "French"

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .finished = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .submit)
        try await deferred.fulfill()

        #expect(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDCallsCount == 1)
        let armed = try #require(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedArguments)
        #expect(armed.params == .translate(targetLanguage: "French"))
        #expect(armed.replacesToolID == "old-1")
        #expect(!service.disableToolAgentIDRoomIDToolIDCalled)
    }

    @Test
    func createSubmit_replacesNothing() async throws {
        let service = AgentPlatformServiceMock()
        service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReturnValue = .success(())

        let viewModel = Self.makeViewModel(service: service, kind: .translate)
        viewModel.context.language = "French"

        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .finished = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .submit)
        try await deferred.fulfill()

        // A new tool stands next to the others: several tools of a kind may be on.
        let armed = try #require(service.armToolAgentIDRoomIDParamsTriggerReplacesToolIDReceivedArguments)
        #expect(armed.replacesToolID == nil)
        #expect(!service.disableToolAgentIDRoomIDToolIDCalled)
    }

    /// ADR-0094 D9: Call translation is personal and has its own screen; this form never opens for it, new or edited,
    /// whichever flow asks.
    @Test
    func theFormNeverOpensForCallTranslation() {
        let service = AgentPlatformServiceMock()
        Self.withDefaultCatalog(service)
        let trigger = TriggerKind.onVoiceCall(speakerScope: .anyone)
        let tool = RoomToolView(toolID: "old-1", toolKind: "live_translate", triggerKind: "on_voice_call", targetLanguage: nil,
                                params: .liveTranslate(language: "uk"), trigger: trigger, safeSliceSalt: "t", appliesToViewer: .yes)
        func coordinator(_ mode: ArmToolScreenCoordinatorParameters.Mode) -> ArmToolScreenCoordinator? {
            ArmToolScreenCoordinator(parameters: .init(roomID: "!room:example.com",
                                                       agentID: "agent-1",
                                                       agentDisplayName: "Aria",
                                                       mode: mode,
                                                       agentPlatformService: service,
                                                       store: AgentsStore.standalone(service: service)))
        }

        #expect(coordinator(.create(.liveTranslate)) == nil)
        #expect(ActiveToolDetail(tool).flatMap { coordinator(.edit($0)) } == nil)
        #expect(coordinator(.create(.translate)) != nil)
    }

    // MARK: - Helpers

    private static let textLanguages = [AgentLanguage(code: "en", displayName: "English"),
                                        AgentLanguage(code: "uk", displayName: "Ukrainian"),
                                        AgentLanguage(code: "fr", displayName: "French")]
    private static let voiceLanguages = [AgentLanguage(code: "en", displayName: "English"),
                                         AgentLanguage(code: "de", displayName: "German")]

    private static var catalog: ToolsCatalogView {
        ToolsCatalogView(textTranslationLanguages: textLanguages,
                         voiceTranslationLanguages: voiceLanguages,
                         availableToolKinds: [])
    }

    /// Poll until the store's read of the catalog has landed, by the emitted
    /// `selectLanguage` action; a bounded retry avoids racing the read.
    private static func waitForLanguages(_ viewModel: ArmToolScreenViewModel,
                                         expected: [AgentLanguage]) async throws {
        for _ in 0..<50 {
            var emitted: [AgentLanguage]?
            let cancellable = viewModel.actionsPublisher.sink { action in
                if case .selectLanguage(let languages, _) = action { emitted = languages }
            }
            viewModel.context.send(viewAction: .selectLanguage)
            cancellable.cancel()
            if emitted == expected { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Give any mock a default catalog so the store's read resolves instead of
    /// hitting the mock's un-configured-method crash. Tests that assert on the
    /// catalog set override this before constructing the view model.
    private static func withDefaultCatalog(_ service: AgentPlatformServiceMock) {
        if service.fetchToolsCatalogAgentIDRoomIDReturnValue == nil {
            service.fetchToolsCatalogAgentIDRoomIDReturnValue = .success(catalog)
        }
    }

    private static func editViewModel(params: ToolParams,
                                      trigger: TriggerKind,
                                      service: AgentPlatformServiceMock) -> ArmToolScreenViewModel {
        withDefaultCatalog(service)
        let triggerKind = if case .onVoiceCall = trigger { "on_voice_call" } else { "on_message" }
        let tool = RoomToolView(toolID: "old-1", toolKind: params.kind, triggerKind: triggerKind, targetLanguage: nil,
                                params: params, trigger: trigger, safeSliceSalt: "t", appliesToViewer: .yes)
        guard let detail = ActiveToolDetail(tool),
              let viewModel = ArmToolScreenViewModel(roomID: "!room:example.com",
                                                     agentID: "agent-1",
                                                     agentDisplayName: "Aria",
                                                     editing: detail,
                                                     agentPlatformService: service,
                                                     store: AgentsStore.standalone(service: service)) else {
            fatalError("The test's tool is an own tool of a known kind")
        }
        return viewModel
    }

    private static func makeViewModel(service: AgentPlatformServiceMock, kind: AgentToolKind) -> ArmToolScreenViewModel {
        withDefaultCatalog(service)
        return ArmToolScreenViewModel(roomID: "!room:example.com",
                                      agentID: "agent-1",
                                      agentDisplayName: "Aria",
                                      kind: kind,
                                      agentPlatformService: service,
                                      store: AgentsStore.standalone(service: service))
    }
}
