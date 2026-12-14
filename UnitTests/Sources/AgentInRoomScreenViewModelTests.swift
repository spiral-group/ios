//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM: Brief 0037 — agent-in-room screen (artboard 0037-E).
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import SwiftUI
import Testing

@MainActor
struct AgentInRoomScreenViewModelTests {
    private static let agent = AgentSpaceAgentCard(agentID: "agent-1",
                                                   matrixUserID: "@assistant-owner:spiral.md",
                                                   displayName: "Personal Assistant",
                                                   avatarMXC: nil,
                                                   kind: "personal_assistant",
                                                   visibility: "public",
                                                   lifecycleState: "active",
                                                   roomCount: 1,
                                                   activeToolCount: 1)
    
    private static let tool = AgentRoomToolSummary(toolID: "t1",
                                                   toolKind: "translate",
                                                   targetLanguages: ["en"])
    
    private static let room = AgentRoomEntry(roomID: "!dm:host",
                                             displayName: "Alice",
                                             kind: "dm",
                                             activeTools: [tool])
    
    private func makeViewModel(service: AgentPlatformServiceMock,
                               room: AgentRoomEntry = Self.room,
                               clientProxy: ClientProxyMock = ClientProxyMock(.init())) -> AgentInRoomScreenViewModel {
        // The screen reads the room's own tools for its rows on open; a test that doesn't set them reads nothing.
        if service.fetchRoomToolsRoomIDReturnValue == nil, service.fetchRoomToolsRoomIDClosure == nil {
            service.fetchRoomToolsRoomIDReturnValue = .failure(.forbidden)
        }
        if service.fetchToolsCatalogAgentIDRoomIDReturnValue == nil, service.fetchToolsCatalogAgentIDRoomIDClosure == nil {
            service.fetchToolsCatalogAgentIDRoomIDReturnValue = .failure(.forbidden)
        }
        return AgentInRoomScreenViewModel(agent: .init(card: Self.agent),
                                          room: room,
                                          agentPlatformService: service,
                                          clientProxy: clientProxy,
                                          mediaProvider: MediaProviderMock(.init()))
    }
    
    /// The owner's own chat with the agent is theirs with it (357 item 6).
    @Test
    func theOwnersOwnChatWithTheAgentHasNoRemove() {
        let clientProxy = ClientProxyMock(.init())
        clientProxy.directRoomForUserIDReturnValue = .success(Self.room.roomID)
        let service = AgentPlatformServiceMock()
        let viewModel = makeViewModel(service: service, clientProxy: clientProxy)
        
        #expect(!viewModel.context.viewState.canRemoveFromRoom)
        
        viewModel.context.send(viewAction: .removeTapped)
        viewModel.context.send(viewAction: .confirmRemove)
        
        #expect(viewModel.context.viewState.bindings.alertInfo == nil)
        #expect(service.leaveRoomAgentIDRoomIDCallsCount == 0)
    }
    
    @Test
    func anyOtherChatKeepsRemove() {
        let clientProxy = ClientProxyMock(.init())
        clientProxy.directRoomForUserIDReturnValue = .success("!another:host")
        
        #expect(makeViewModel(service: AgentPlatformServiceMock(), clientProxy: clientProxy).context.viewState.canRemoveFromRoom)
    }
    
    /// A DM the agent was added to reads as it does on this device, not as the server's «X and Y» (357 item 5).
    @Test
    func theChatReadsAsItDoesOnThisDevice() {
        let clientProxy = ClientProxyMock(.init())
        clientProxy.roomSummaryForIdentifierClosure = { .mock(id: $0, name: "Stage A") }
        let room = AgentRoomEntry(roomID: "!dm:host", displayName: "Personal Assistant and Stage A", kind: "group", activeTools: [])
        
        #expect(makeViewModel(service: AgentPlatformServiceMock(), room: room, clientProxy: clientProxy).context.viewState.roomTitle == "Stage A")
    }
    
    @Test
    func removeTapped_asksForConfirmationFirst() {
        let service = AgentPlatformServiceMock()
        let viewModel = makeViewModel(service: service)
        
        viewModel.context.send(viewAction: .removeTapped)
        
        #expect(viewModel.context.viewState.bindings.alertInfo?.id == .confirmRemove)
        #expect(service.leaveRoomAgentIDRoomIDCallsCount == 0)
    }
    
    @Test
    func confirmRemove_success_emitsRemoved() async throws {
        let service = AgentPlatformServiceMock()
        service.leaveRoomAgentIDRoomIDReturnValue = .success(())
        
        let viewModel = makeViewModel(service: service)
        
        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .removed = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .confirmRemove)
        try await deferred.fulfill()
        
        #expect(service.leaveRoomAgentIDRoomIDReceivedArguments?.agentID == "agent-1")
        #expect(service.leaveRoomAgentIDRoomIDReceivedArguments?.roomID == "!dm:host")
    }
    
    @Test
    func confirmRemove_failure_showsAlertAndStops() async throws {
        let service = AgentPlatformServiceMock()
        service.leaveRoomAgentIDRoomIDReturnValue = .failure(.forbidden)
        
        let viewModel = makeViewModel(service: service)
        
        let deferred = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0?.id == .removeFailed }
        viewModel.context.send(viewAction: .confirmRemove)
        try await deferred.fulfill()
        
        #expect(viewModel.context.viewState.isRemoving == false)
    }

    /// Question 359, item 7: the chat itself, by the room this screen is about.
    @Test
    func openChat_asksForThisScreensRoom() async throws {
        let viewModel = makeViewModel(service: AgentPlatformServiceMock())
        
        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .openChat(let roomID) = action { return roomID == Self.room.roomID }
            return false
        }
        viewModel.context.send(viewAction: .openChat)
        try await deferred.fulfill()
    }

    @Test
    func addTool_emitsHandoffAction() async throws {
        let service = AgentPlatformServiceMock()
        let viewModel = makeViewModel(service: service)
        
        let deferred = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .addTool = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .addTool)
        try await deferred.fulfill()
    }

    @Test
    func translationSummary_usesStructuredCodesInsteadOfServerCopy() {
        let tool = AgentRoomToolSummary(toolID: "t1",
                                        toolKind: "live_translate",
                                        targetLanguages: ["zh-Hans", "pt-BR"])
        let names = ["zh-Hans", "pt-BR"]
            .map { TranslationLanguageDisplayName.localizedName(for: $0) }
            .joined(separator: ", ")

        #expect(tool.localizedTitle == UntranslatedL10n.screenAgentToolsListTitleTranslate(names))
        #expect(!tool.localizedTitle.contains("zh-Hans"))
        #expect(!tool.localizedTitle.contains("pt-BR"))
    }
    
    // MARK: - B3: the app's own words for every tool and trigger
    
    @Test
    func everyKindIsNamedAndTimedInTheAppsLanguage() {
        let textKinds = ["translate", "simplify", "correct", "rephrase", "summarize", "custom"]
        let callKinds = ["live_translate", "call_summary", "call_recording"]
        for kind in textKinds {
            let tool = AgentRoomToolSummary(toolID: kind, toolKind: kind, targetLanguages: [], firing: .onMessage)
            #expect(tool.localizedTitle == ToolDisplayName.name(forKind: kind))
            #expect(tool.localizedTrigger() == UntranslatedL10n.screenAgentRoomToolTriggerMessages)
        }
        for kind in callKinds {
            let tool = AgentRoomToolSummary(toolID: kind, toolKind: kind, targetLanguages: [], firing: .onVoiceCall)
            #expect(tool.localizedTitle == ToolDisplayName.name(forKind: kind))
            #expect(tool.localizedTrigger() == UntranslatedL10n.screenAgentRoomToolTriggerCalls)
        }
        // Every kind the app can arm is covered by one of the two lists.
        #expect(Set(AgentToolKind.allCases.map(\.wire)).isSubset(of: Set(textKinds + callKinds)))
    }
    
    @Test
    func aKindNewerThanTheAppGetsAGenericLabelAndNoTrigger() {
        let tool = AgentRoomToolSummary(toolID: "t9", toolKind: "teleport", targetLanguages: [])
        #expect(tool.localizedTitle == UntranslatedL10n.screenAgentToolsListTitleUnknown)
        #expect(tool.localizedTrigger() == nil)
    }
    
    // MARK: - B7: the owner DM's title
    
    @Test
    func theOwnerDMIsTitledAsTheOwnersChat() {
        let clientProxy = ClientProxyMock(.init())
        clientProxy.directRoomForUserIDReturnValue = .success(Self.room.roomID)
        let viewModel = makeViewModel(service: AgentPlatformServiceMock(), clientProxy: clientProxy)
        #expect(viewModel.context.viewState.roomTitle == UntranslatedL10n.screenAgentRoomOwnerDm)
        
        let other = makeViewModel(service: AgentPlatformServiceMock())
        #expect(other.context.viewState.roomTitle == "Alice")
    }
    
    // MARK: - Step B: a tool opens its form
    
    @Test
    func aToolOpensItsFormFromTheRoomsOwnRead() async throws {
        let service = Self.service(tool: Self.ownTool(params: .translate(targetLanguage: "en"), trigger: .onMessage(senderScope: .anyone)))
        let viewModel = makeViewModel(service: service)
        
        let opened = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .editTool(let detail) = action { return detail.toolID == "t1" && detail.params == .translate(targetLanguage: "en") }
            return false
        }
        viewModel.context.send(viewAction: .selectTool(id: "t1"))
        try await opened.fulfill()
    }
    
    /// AGENT-PLATFORM (1.0.4 round 2): a tool the form can't say gets the room list's words and only Turn off, which
    /// turns it off and reads the room again.
    @Test
    func aToolTheFormCantSayOffersOnlyTurningItOff() async throws {
        let service = Self.service(tool: Self.ownTool(params: .summarize, trigger: .onVoiceCall(speakerScope: .anyone)))
        service.disableToolAgentIDRoomIDToolIDReturnValue = .success(())
        service.fetchAgentRoomsAgentIDReturnValue = .success([Self.room])
        let viewModel = makeViewModel(service: service)
        
        let alert = try await Self.alert(.notEditableHere, on: viewModel)
        #expect(alert.title == UntranslatedL10n.screenAgentToolsListNotEditableTitle)
        #expect(alert.message == UntranslatedL10n.screenAgentToolsListNotEditableMessage)
        #expect(alert.secondaryButton?.title == UntranslatedL10n.screenArmToolTurnOff)
        
        alert.secondaryButton?.action?()
        try await Self.waitUntil { service.fetchAgentRoomsAgentIDCalled }
        #expect(service.disableToolAgentIDRoomIDToolIDReceivedArguments?.toolID == "t1")
        #expect(service.disableToolAgentIDRoomIDToolIDReceivedArguments?.agentID == Self.agent.agentID)
        #expect(service.disableToolAgentIDRoomIDToolIDReceivedArguments?.roomID == Self.room.roomID)
    }
    
    /// A kind newer than this build: «Update Spiral», and only off.
    @Test
    func aToolOfANewerKindAsksForAnUpdate() async throws {
        let service = Self.service(tool: Self.ownTool(params: .unknown(kind: "teleport"), trigger: .onMessage(senderScope: .anyone)),
                                   kinds: ["teleport"])
        let viewModel = makeViewModel(service: service)
        
        let alert = try await Self.alert(.needsUpdate, on: viewModel)
        #expect(alert.title == UntranslatedL10n.screenAgentToolsListNeedsUpdateTitle)
    }
    
    /// The catalogue says the kind can't fire here (a call tool on an agent that joins no calls): no form whose save
    /// would fail.
    @Test
    func aToolTheCatalogueLeavesOutIsUnavailable() async throws {
        let service = Self.service(tool: Self.ownTool(params: .callSummary, trigger: .onVoiceCall(speakerScope: .anyone)),
                                   kinds: ["translate"])
        let viewModel = makeViewModel(service: service)
        
        let alert = try await Self.alert(.unavailable, on: viewModel)
        #expect(alert.title == UntranslatedL10n.screenAgentCapabilitiesUnavailable)
        #expect(service.fetchToolsCatalogAgentIDRoomIDReceivedArguments?.agentID == Self.agent.agentID)
    }
    
    /// A catalogue not read says nothing: the form opens, for the server to refuse if it must.
    @Test
    func aFailedCatalogueReadStillOpensTheForm() async throws {
        let service = Self.service(tool: Self.ownTool(params: .callSummary, trigger: .onVoiceCall(speakerScope: .anyone)))
        service.fetchToolsCatalogAgentIDRoomIDReturnValue = .failure(.serverError(status: 503))
        let viewModel = makeViewModel(service: service)
        
        let opened = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .editTool(let detail) = action { return detail.toolID == "t1" }
            return false
        }
        viewModel.context.send(viewAction: .selectTool(id: "t1"))
        try await opened.fulfill()
    }
    
    /// AGENT-PLATFORM (1.0.4 round 3): a tool already gone refuses its turn-off; the error is said and the room read
    /// again, so the stale row goes.
    @Test
    func aFailedTurnOffSaysSoAndReadsTheRoomAgain() async throws {
        let service = Self.service(tool: Self.ownTool(params: .summarize, trigger: .onVoiceCall(speakerScope: .anyone)))
        service.disableToolAgentIDRoomIDToolIDReturnValue = .failure(.unknown)
        service.fetchAgentRoomsAgentIDReturnValue = .success([AgentRoomEntry(roomID: Self.room.roomID, displayName: "Alice", kind: "dm", activeTools: [])])
        let viewModel = makeViewModel(service: service)
        
        let alert = try await Self.alert(.notEditableHere, on: viewModel)
        let failed = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0?.id == .turnOffFailed }
        alert.secondaryButton?.action?()
        try await failed.fulfill()
        try await Self.waitUntil { viewModel.context.viewState.room.activeTools.isEmpty }
        
        #expect(service.fetchAgentRoomsAgentIDCallsCount == 1)
        #expect(viewModel.context.viewState.bindings.alertInfo?.message == SpiralToolWriteError.unknown.message)
    }
    
    /// An own tool the read carries without its settings has no form: it says so, never nothing.
    @Test
    func anOwnToolWithoutItsSettingsSaysItIsUnavailable() async throws {
        let tool = RoomToolView(toolID: "t1", toolKind: "summarize", triggerKind: "on_message", targetLanguage: nil,
                                params: nil, trigger: nil, safeSliceSalt: "s", appliesToViewer: .unknown)
        let service = Self.service(tool: tool)
        let viewModel = makeViewModel(service: service)
        
        let alert = try await Self.alert(.toolUnavailable, on: viewModel)
        #expect(alert.title == UntranslatedL10n.screenAgentInRoomToolUnavailable)
    }
    
    private static func ownTool(params: ToolParams, trigger: TriggerKind) -> RoomToolView {
        let triggerKind = if case .onVoiceCall = trigger { "on_voice_call" } else { "on_message" }
        return RoomToolView(toolID: "t1", toolKind: params.kind, triggerKind: triggerKind, targetLanguage: nil,
                            params: params, trigger: trigger, safeSliceSalt: "s", appliesToViewer: .yes)
    }
    
    /// The room's own read with the agent's one tool, and a catalogue offering `kinds`.
    private static func service(tool: RoomToolView, kinds: [String] = ["translate", "summarize", "call_summary"]) -> AgentPlatformServiceMock {
        let service = AgentPlatformServiceMock()
        service.fetchRoomToolsRoomIDReturnValue = .success(RoomToolsView(roomID: room.roomID,
                                                                         agents: [RoomToolAgentEntry(agentID: agent.agentID,
                                                                                                     matrixUserID: agent.matrixUserID,
                                                                                                     displayName: agent.displayName,
                                                                                                     ownerUserID: "@owner:host",
                                                                                                     isMine: true,
                                                                                                     tools: [tool])]))
        service.fetchToolsCatalogAgentIDRoomIDReturnValue = .success(ToolsCatalogView(textTranslationLanguages: [],
                                                                                      voiceTranslationLanguages: [],
                                                                                      availableToolKinds: kinds))
        return service
    }
    
    private static func alert(_ id: AgentInRoomScreenAlertType, on viewModel: AgentInRoomScreenViewModel) async throws -> AlertInfo<AgentInRoomScreenAlertType> {
        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0?.id == id }
        viewModel.context.send(viewAction: .selectTool(id: "t1"))
        try await alerted.fulfill()
        return try #require(viewModel.context.viewState.bindings.alertInfo)
    }
    
    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
    
    /// AGENT-PLATFORM (1.0.4 round 4): the catalogue is read beside the room's tools and both are done before the
    /// answer: an early «not available» comes with the spinner and the tap lock ended, no read left behind.
    @Test
    func anEarlyAnswerWaitsForTheCatalogueReadBesideIt() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchRoomToolsRoomIDReturnValue = .failure(.forbidden)
        var isCatalogueDone = false
        service.fetchToolsCatalogAgentIDRoomIDClosure = { _, _ in
            try? await Task.sleep(for: .milliseconds(200))
            isCatalogueDone = true
            return .failure(.serverError(status: 503))
        }
        let viewModel = makeViewModel(service: service)
        // The rows' own reads on open come first.
        try await Self.waitUntil { service.fetchToolsCatalogAgentIDRoomIDCallsCount == 1 && isCatalogueDone }
        isCatalogueDone = false
        
        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0?.id == .toolUnavailable }
        viewModel.context.send(viewAction: .selectTool(id: "t1"))
        try await alerted.fulfill()
        
        #expect(isCatalogueDone)
        #expect(service.fetchToolsCatalogAgentIDRoomIDCallsCount == 2)
        #expect(service.fetchRoomToolsRoomIDCallsCount == 2)
    }
    
    // MARK: - 1.0.4: a row says what the room's own tools list says
    
    /// A tool the form can't say reads «Can't be changed here» on this page too, from Rust's row as the room's tools
    /// list makes it.
    @Test
    func aToolTheFormCantSayReadsAsItDoesInTheRoomsList() async throws {
        let tool = Self.ownTool(params: .summarize, trigger: .onVoiceCall(speakerScope: .anyone))
        let service = Self.service(tool: tool)
        let viewModel = makeViewModel(service: service, room: Self.roomWith(Self.summary(kind: "summarize", firing: .onVoiceCall)))
        
        try await Self.waitForLines(on: viewModel)
        
        let sheetLine = AgentToolTrigger.line(spiralOwnToolRow(tool: tool.rustValue, availableToolKinds: Self.kinds).subtitle)
        #expect(Self.line(viewModel) == sheetLine)
        #expect(sheetLine == Self.joined(UntranslatedL10n.screenAgentRoomToolTriggerCalls,
                                         UntranslatedL10n.screenAgentRoomToolAudienceAnyone,
                                         UntranslatedL10n.screenAgentToolsListNotEditableSubtitle))
        #expect(service.fetchToolsCatalogAgentIDRoomIDReceivedArguments?.agentID == Self.agent.agentID)
    }
    
    /// A chat this device can't read keeps the agent's rooms' line.
    @Test
    func aRoomThatCantBeReadKeepsTheAgentsRoomsLine() async throws {
        let summary = Self.summary(kind: "translate", firing: .onMessage)
        let viewModel = makeViewModel(service: AgentPlatformServiceMock(), room: Self.roomWith(summary))
        
        try await Self.waitForLines(on: viewModel)
        
        #expect(viewModel.context.viewState.toolLines == .agentRooms)
        #expect(Self.line(viewModel) == summary.localizedTrigger())
    }
    
    /// A read that lists none of this agent's tools keeps the agent's rooms' line.
    @Test
    func anOwnAgentMissingFromTheReadKeepsTheAgentsRoomsLine() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchRoomToolsRoomIDReturnValue = .success(RoomToolsView(roomID: Self.room.roomID, agents: []))
        let summary = Self.summary(kind: "translate", firing: .onMessage)
        let viewModel = makeViewModel(service: service, room: Self.roomWith(summary))
        
        try await Self.waitForLines(on: viewModel)
        
        #expect(viewModel.context.viewState.toolLines == .agentRooms)
        #expect(Self.line(viewModel) == summary.localizedTrigger())
        #expect(viewModel.context.viewState.toolTitle(summary) == summary.localizedTitle)
    }
    
    /// Until the room's own read answers the rows are placeholders, never the agent's rooms' line.
    @Test
    func theRowsWaitForTheRoomsOwnRead() async throws {
        let service = Self.service(tool: Self.ownTool(params: .summarize, trigger: .onVoiceCall(speakerScope: .anyone)))
        let answer = Self.Gate()
        service.fetchRoomToolsRoomIDClosure = { _ in
            await answer.wait()
            return Self.read(Self.ownTool(params: .summarize, trigger: .onVoiceCall(speakerScope: .anyone)))
        }
        let viewModel = makeViewModel(service: service, room: Self.roomWith(Self.summary(kind: "summarize", firing: .onVoiceCall)))
        
        try await Self.waitUntil { service.fetchRoomToolsRoomIDCalled }
        #expect(viewModel.context.viewState.isLoadingTools)
        
        await answer.open()
        try await Self.waitForLines(on: viewModel)
        #expect(!viewModel.context.viewState.isLoadingTools)
        #expect(Self.line(viewModel)?.hasSuffix(UntranslatedL10n.screenAgentToolsListNotEditableSubtitle) == true)
    }
    
    /// The line drawn after open is drawn once: the people's names come in before the rows, even when they are slower.
    @Test
    func theLineIsDrawnOnceWithTheNames() async throws {
        let tool = Self.ownTool(params: .translate(targetLanguage: "en"), trigger: .onMessage(senderScope: .specificSenders(members: ["@bob:host"])))
        let service = Self.service(tool: tool)
        let summary = AgentRoomToolSummary(toolID: "t1", toolKind: "translate", targetLanguages: ["en"], firing: .onMessage,
                                           audience: .specificSenders(members: ["@bob:host"]))
        let bob = RoomMemberProxyMock(with: .init(userID: "@bob:host", displayName: "Bob", membership: .join))
        let roomProxy = JoinedRoomProxyMock(.init(id: Self.room.roomID, members: [bob]))
        let clientProxy = ClientProxyMock(.init())
        clientProxy.roomForIdentifierClosure = { _ in
            try? await Task.sleep(for: .milliseconds(150))
            return .joined(roomProxy)
        }
        let viewModel = makeViewModel(service: service, room: Self.roomWith(summary), clientProxy: clientProxy)
        
        let drawn = Self.Lines()
        let watch = Task { @MainActor in
            for await lines in viewModel.context.observe(\.viewState.toolLines) where lines != .loading {
                drawn.values.append(viewModel.context.viewState.toolLine(summary))
            }
        }
        try await Self.waitUntil { !drawn.values.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        watch.cancel()
        
        let named = Self.joined(UntranslatedL10n.screenAgentRoomToolTriggerMessages, UntranslatedL10n.screenAgentRoomToolAudienceSpecificNamed("Bob"))
        #expect(drawn.values == [named])
        #expect(Self.line(viewModel) == named)
    }
    
    /// A reload after a change reads the room again and the rows follow it.
    @Test
    func aReloadRefreshesTheRows() async throws {
        let service = Self.service(tool: Self.ownTool(params: .summarize, trigger: .onMessage(senderScope: .anyone)))
        let summary = Self.summary(kind: "summarize", firing: .onMessage)
        let viewModel = makeViewModel(service: service, room: Self.roomWith(summary))
        try await Self.waitForLines(on: viewModel)
        #expect(Self.line(viewModel) == Self.joined(UntranslatedL10n.screenAgentRoomToolTriggerMessages, UntranslatedL10n.screenAgentRoomToolAudienceAnyone))
        
        service.fetchRoomToolsRoomIDReturnValue = Self.read(Self.ownTool(params: .summarize, trigger: .onVoiceCall(speakerScope: .anyone)))
        service.fetchAgentRoomsAgentIDReturnValue = .success([Self.roomWith(Self.summary(kind: "summarize", firing: .onVoiceCall))])
        await viewModel.reloadRoom()
        
        #expect(Self.line(viewModel)?.hasSuffix(UntranslatedL10n.screenAgentToolsListNotEditableSubtitle) == true)
    }
    
    /// A tap reads the room for the form; the rows take that read too.
    @Test
    func aTapsReadRefreshesTheRows() async throws {
        let service = Self.service(tool: Self.ownTool(params: .summarize, trigger: .onMessage(senderScope: .anyone)))
        let viewModel = makeViewModel(service: service, room: Self.roomWith(Self.summary(kind: "summarize", firing: .onMessage)))
        try await Self.waitForLines(on: viewModel)
        
        service.fetchRoomToolsRoomIDReturnValue = Self.read(Self.ownTool(params: .summarize, trigger: .onVoiceCall(speakerScope: .anyone)))
        _ = try await Self.alert(.notEditableHere, on: viewModel)
        
        #expect(Self.line(viewModel)?.hasSuffix(UntranslatedL10n.screenAgentToolsListNotEditableSubtitle) == true)
    }
    
    /// A slow read started first can't put back what a newer read replaced.
    @Test
    func aSlowOlderReadCantOverwriteANewerOne() async throws {
        let service = Self.service(tool: Self.ownTool(params: .summarize, trigger: .onMessage(senderScope: .anyone)))
        let older = Self.Gate()
        let calls = Self.Lines()
        service.fetchRoomToolsRoomIDClosure = { _ in
            let isFirst = await MainActor.run {
                calls.values.append(nil)
                return calls.values.count == 1
            }
            if isFirst {
                await older.wait()
                return Self.read(Self.ownTool(params: .summarize, trigger: .onMessage(senderScope: .anyone)))
            }
            return Self.read(Self.ownTool(params: .summarize, trigger: .onVoiceCall(speakerScope: .anyone)))
        }
        service.fetchAgentRoomsAgentIDReturnValue = .success([Self.roomWith(Self.summary(kind: "summarize", firing: .onVoiceCall))])
        let viewModel = makeViewModel(service: service, room: Self.roomWith(Self.summary(kind: "summarize", firing: .onMessage)))
        try await Self.waitUntil { service.fetchRoomToolsRoomIDCallsCount == 1 }
        
        await viewModel.reloadRoom()
        let newer = Self.line(viewModel)
        #expect(newer?.hasSuffix(UntranslatedL10n.screenAgentToolsListNotEditableSubtitle) == true)
        
        await older.open()
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.line(viewModel) == newer)
    }
    
    /// The catalogue's last answer stays when a later read of it fails: «Not available here» doesn't turn back into the
    /// normal line.
    @Test
    func aCatalogueFailureAfterAGoodOneKeepsNotAvailableHere() async throws {
        let service = Self.service(tool: Self.ownTool(params: .callSummary, trigger: .onVoiceCall(speakerScope: .anyone)), kinds: ["translate"])
        service.fetchAgentRoomsAgentIDReturnValue = .success([Self.roomWith(Self.summary(kind: "call_summary", firing: .onVoiceCall))])
        let viewModel = makeViewModel(service: service, room: Self.roomWith(Self.summary(kind: "call_summary", firing: .onVoiceCall)))
        try await Self.waitForLines(on: viewModel)
        #expect(Self.line(viewModel) == UntranslatedL10n.screenAgentCapabilitiesUnavailableSubtitle)
        
        service.fetchToolsCatalogAgentIDRoomIDReturnValue = .failure(.serverError(status: 503))
        await viewModel.reloadRoom()
        #expect(Self.line(viewModel) == UntranslatedL10n.screenAgentCapabilitiesUnavailableSubtitle)
        
        // A tap keeps it too: «Not available here», not the form.
        _ = try await Self.alert(.unavailable, on: viewModel)
    }
    
    /// A kind or trigger this build doesn't know asks for an update, as in the room's list.
    @Test
    func aToolOfANewerScopeReadsUpdateSpiral() async throws {
        let service = Self.service(tool: Self.ownTool(params: .summarize, trigger: .onMessage(senderScope: .unknown(tag: "new", members: []))))
        let viewModel = makeViewModel(service: service, room: Self.roomWith(Self.summary(kind: "summarize", firing: .onMessage)))
        try await Self.waitForLines(on: viewModel)
        
        #expect(Self.line(viewModel) == UntranslatedL10n.screenAgentToolsListNeedsUpdateTitle)
    }
    
    /// The name is the room's list's too: a rephrase with its instruction.
    @Test
    func theTitleIsTheRoomsListsTitle() async throws {
        let tool = Self.ownTool(params: .rephrase(instruction: "Make it friendlier"), trigger: .onMessage(senderScope: .anyone))
        let summary = Self.summary(kind: "rephrase", firing: .onMessage)
        let viewModel = makeViewModel(service: Self.service(tool: tool, kinds: ["rephrase"]), room: Self.roomWith(summary))
        try await Self.waitForLines(on: viewModel)
        
        let sheetTitle = spiralOwnToolRow(tool: tool.rustValue, availableToolKinds: ["rephrase"]).title.title
        #expect(viewModel.context.viewState.toolTitle(summary) == sheetTitle)
        #expect(sheetTitle != summary.localizedTitle)
    }
    
    /// A room read that fails after the rows were drawn keeps them: no flip back to the agent's rooms' line.
    @Test
    func aFailedReadAfterTheRowsKeepsThem() async throws {
        let service = Self.service(tool: Self.ownTool(params: .summarize, trigger: .onVoiceCall(speakerScope: .anyone)))
        let room = Self.roomWith(Self.summary(kind: "summarize", firing: .onVoiceCall))
        service.fetchAgentRoomsAgentIDReturnValue = .success([room])
        let viewModel = makeViewModel(service: service, room: room)
        try await Self.waitForLines(on: viewModel)
        let drawn = viewModel.context.viewState.toolLines
        
        service.fetchRoomToolsRoomIDReturnValue = .failure(.serverError(status: 503))
        await viewModel.reloadRoom()
        
        #expect(viewModel.context.viewState.toolLines == drawn)
        #expect(Self.line(viewModel)?.hasSuffix(UntranslatedL10n.screenAgentToolsListNotEditableSubtitle) == true)
    }
    
    /// A catalogue answer from an older read never becomes the one kept: a later failed catalogue read uses the
    /// newest answer, not the older one that finished after it.
    @Test
    func anOlderReadNeverKeepsItsCatalogue() async throws {
        let service = Self.service(tool: Self.ownTool(params: .callSummary, trigger: .onVoiceCall(speakerScope: .anyone)))
        let room = Self.roomWith(Self.summary(kind: "call_summary", firing: .onVoiceCall))
        service.fetchAgentRoomsAgentIDReturnValue = .success([room])
        let older = Self.Gate()
        let calls = Self.Counter()
        service.fetchToolsCatalogAgentIDRoomIDClosure = { _, _ in
            switch await calls.next() {
            case 0, 2:
                return .success(Self.catalogue(Self.kinds))
            case 1:
                await older.wait()
                return .success(Self.catalogue(["translate"])) // call_summary unavailable
            default:
                return .failure(.serverError(status: 503))
            }
        }
        let viewModel = makeViewModel(service: service, room: room)
        try await Self.waitForLines(on: viewModel)
        let available = Self.joined(UntranslatedL10n.screenAgentRoomToolTriggerCalls, UntranslatedL10n.screenAgentRoomToolAudienceAnyone)
        
        let olderReload = Task { await viewModel.reloadRoom() }
        try await Self.waitUntil { service.fetchToolsCatalogAgentIDRoomIDCallsCount == 2 }
        await viewModel.reloadRoom()
        #expect(Self.line(viewModel) == available)
        
        await older.open()
        await olderReload.value
        #expect(Self.line(viewModel) == available)
        await viewModel.reloadRoom()
        
        #expect(service.fetchToolsCatalogAgentIDRoomIDCallsCount == 4)
        #expect(Self.line(viewModel) == available)
    }
    
    /// A tap's read started after a reload's is the newer one for the rows; the room is the reload's, as the tap reads
    /// no room: the reload finishing late sets its room and keeps the tap's rows.
    @Test
    func aTapRacingAReloadKeepsTheTapsRead() async throws {
        let service = Self.service(tool: Self.ownTool(params: .summarize, trigger: .onMessage(senderScope: .anyone)))
        let messages = Self.roomWith(Self.summary(kind: "summarize", firing: .onMessage))
        let reloaded = Self.roomWith(Self.summary(kind: "summarize", firing: .onVoiceCall))
        service.fetchAgentRoomsAgentIDReturnValue = .success([reloaded])
        let reload = Self.Gate()
        Self.reads([(nil, Self.ownTool(params: .summarize, trigger: .onMessage(senderScope: .anyone))),
                    (reload, Self.ownTool(params: .summarize, trigger: .onVoiceCall(speakerScope: .anyone))),
                    (nil, Self.ownTool(params: .summarize, trigger: .onMessage(senderScope: .anyone)))],
                   on: service)
        let viewModel = makeViewModel(service: service, room: messages)
        try await Self.waitForLines(on: viewModel)
        
        let reloading = Task { await viewModel.reloadRoom() }
        try await Self.waitUntil { service.fetchRoomToolsRoomIDCallsCount == 2 }
        let opened = deferFulfillment(viewModel.actionsPublisher) { action in
            if case .editTool = action { return true }
            return false
        }
        viewModel.context.send(viewAction: .selectTool(id: "t1"))
        try await opened.fulfill()
        let tapsLine = Self.joined(UntranslatedL10n.screenAgentRoomToolTriggerMessages, UntranslatedL10n.screenAgentRoomToolAudienceAnyone)
        #expect(Self.line(viewModel) == tapsLine)
        
        await reload.open()
        await reloading.value
        
        #expect(viewModel.context.viewState.room == reloaded)
        #expect(Self.line(viewModel) == tapsLine)
    }
    
    /// Two reloads: the older finishing last puts back neither its room nor its rows.
    @Test
    func anOlderReloadCantPutBackAnOldRoom() async throws {
        let service = Self.service(tool: Self.ownTool(params: .summarize, trigger: .onMessage(senderScope: .anyone)))
        let oldRoom = Self.roomWith(Self.summary(kind: "summarize", firing: .onMessage))
        let newRoom = Self.roomWith(Self.summary(kind: "summarize", firing: .onVoiceCall))
        let roomCalls = Self.Counter()
        service.fetchAgentRoomsAgentIDClosure = { _ in
            await roomCalls.next() == 0 ? .success([oldRoom]) : .success([newRoom])
        }
        let first = Self.Gate()
        Self.reads([(nil, Self.ownTool(params: .summarize, trigger: .onMessage(senderScope: .anyone))),
                    (first, Self.ownTool(params: .summarize, trigger: .onMessage(senderScope: .anyone))),
                    (nil, Self.ownTool(params: .summarize, trigger: .onVoiceCall(speakerScope: .anyone)))],
                   on: service)
        let viewModel = makeViewModel(service: service, room: oldRoom)
        try await Self.waitForLines(on: viewModel)
        
        let older = Task { await viewModel.reloadRoom() }
        try await Self.waitUntil { service.fetchRoomToolsRoomIDCallsCount == 2 && service.fetchAgentRoomsAgentIDCallsCount == 1 }
        await viewModel.reloadRoom()
        #expect(viewModel.context.viewState.room == newRoom)
        let newLine = Self.line(viewModel)
        #expect(newLine?.hasSuffix(UntranslatedL10n.screenAgentToolsListNotEditableSubtitle) == true)
        
        await first.open()
        await older.value
        
        #expect(viewModel.context.viewState.room == newRoom)
        #expect(Self.line(viewModel) == newLine)
    }
    
    private static let kinds = ["translate", "summarize", "call_summary"]
    
    private static func summary(kind: String, firing: AgentToolFiring) -> AgentRoomToolSummary {
        AgentRoomToolSummary(toolID: "t1", toolKind: kind, targetLanguages: [], firing: firing, audience: .anyone)
    }
    
    private static func roomWith(_ tool: AgentRoomToolSummary) -> AgentRoomEntry {
        AgentRoomEntry(roomID: room.roomID, displayName: "Alice", kind: "dm", activeTools: [tool])
    }
    
    private static func read(_ tool: RoomToolView) -> Result<RoomToolsView, AgentPlatformError> {
        .success(RoomToolsView(roomID: room.roomID,
                               agents: [RoomToolAgentEntry(agentID: agent.agentID, matrixUserID: agent.matrixUserID, displayName: agent.displayName,
                                                           ownerUserID: "@owner:host", isMine: true, tools: [tool])]))
    }
    
    private static func catalogue(_ kinds: [String]) -> ToolsCatalogView {
        ToolsCatalogView(textTranslationLanguages: [], voiceTranslationLanguages: [], availableToolKinds: kinds)
    }
    
    /// The room's own reads in call order, the last one repeated; one with a gate waits for it.
    private static func reads(_ answers: [(Gate?, RoomToolView)], on service: AgentPlatformServiceMock) {
        let calls = Counter()
        service.fetchRoomToolsRoomIDClosure = { _ in
            let (gate, tool) = await answers[min(calls.next(), answers.count - 1)]
            await gate?.wait()
            return read(tool)
        }
    }
    
    private static func line(_ viewModel: AgentInRoomScreenViewModel) -> String? {
        viewModel.context.viewState.room.activeTools.first.flatMap { viewModel.context.viewState.toolLine($0) }
    }
    
    private static func joined(_ parts: String...) -> String {
        parts.joined(separator: " · ")
    }
    
    private static func waitForLines(on viewModel: AgentInRoomScreenViewModel) async throws {
        try await waitUntil { viewModel.context.viewState.toolLines != .loading }
    }
    
    /// Holds a mocked read until the test lets it answer.
    private actor Gate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        
        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        
        func open() {
            isOpen = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
    }
    
    private actor Counter {
        private var count = 0
        
        /// This call's place, from 0.
        func next() -> Int {
            defer { count += 1 }
            return count
        }
    }
    
    @MainActor
    private final class Lines {
        var values: [String?] = []
    }
    
    /// A chat the owner isn't in can't be read for the tool: say so, open nothing.
    @Test
    func aToolThatCantBeReadSaysSo() async throws {
        let service = AgentPlatformServiceMock()
        service.fetchRoomToolsRoomIDReturnValue = .failure(.forbidden)
        service.fetchToolsCatalogAgentIDRoomIDReturnValue = .failure(.forbidden)
        let viewModel = makeViewModel(service: service)
        
        let alerted = deferFulfillment(viewModel.context.observe(\.viewState.bindings.alertInfo)) { $0?.id == .toolUnavailable }
        viewModel.context.send(viewAction: .selectTool(id: "t1"))
        try await alerted.fulfill()
        #expect(viewModel.context.viewState.openingToolID == nil)
    }
    
    /// The line is the server's trigger and audience in the app's words; a
    /// value this build doesn't know leaves its half out.
    @Test
    func theTriggerLineCarriesTheAudience() {
        let anyone = AgentRoomToolSummary(toolID: "t1", toolKind: "translate", targetLanguages: ["en"], firing: .onMessage, audience: .anyone)
        #expect(anyone.localizedTrigger() == "\(UntranslatedL10n.screenAgentRoomToolTriggerMessages) · \(UntranslatedL10n.screenAgentRoomToolAudienceAnyone)")
        let owner = AgentRoomToolSummary(toolID: "t2", toolKind: "call_summary", targetLanguages: [], firing: .onVoiceCall, audience: .ownerOnly)
        #expect(owner.localizedTrigger() == "\(UntranslatedL10n.screenAgentRoomToolTriggerCalls) · \(UntranslatedL10n.screenAgentRoomToolAudienceOwner)")
        let newer = AgentRoomToolSummary(toolID: "t3", toolKind: "translate", targetLanguages: ["en"], firing: nil,
                                         audience: .unknown(tag: "new", members: []))
        #expect(newer.localizedTrigger() == nil)
    }
    
    /// Chosen people are named when the chat's member list knows every one of
    /// them, else the general words.
    @Test
    func chosenPeopleAreNamedWhenKnown() {
        let specific = AgentRoomToolSummary(toolID: "t1", toolKind: "translate", targetLanguages: ["en"], firing: .onMessage,
                                            audience: .specificSenders(members: ["@bob:host", "@eve:host"]))
        let names = ["@bob:host": "Bob", "@eve:host": "Eve"]
        #expect(specific.localizedTrigger(memberNames: names)
            == "\(UntranslatedL10n.screenAgentRoomToolTriggerMessages) · \(UntranslatedL10n.screenAgentRoomToolAudienceSpecificNamed("Bob, Eve"))")
        #expect(specific.localizedTrigger(memberNames: ["@bob:host": "Bob"])
            == "\(UntranslatedL10n.screenAgentRoomToolTriggerMessages) · \(UntranslatedL10n.screenAgentRoomToolAudienceSpecific)")
        
        let except = AgentRoomToolSummary(toolID: "t2", toolKind: "live_translate", targetLanguages: ["en"], firing: .onVoiceCall,
                                          audience: .everyoneExcept(members: ["@bob:host"]))
        #expect(except.localizedTrigger(memberNames: names)
            == "\(UntranslatedL10n.screenAgentRoomToolTriggerCalls) · \(UntranslatedL10n.screenAgentRoomToolAudienceExceptNamed("Bob"))")
        #expect(except.localizedTrigger()
            == "\(UntranslatedL10n.screenAgentRoomToolTriggerCalls) · \(UntranslatedL10n.screenAgentRoomToolAudienceExcept)")
    }
    
    /// The screen reads the names from this device's copy of the chat.
    @Test
    func theScreenNamesTheChosenPeople() async throws {
        let tool = AgentRoomToolSummary(toolID: "t1", toolKind: "translate", targetLanguages: ["en"], firing: .onMessage,
                                        audience: .specificSenders(members: ["@bob:host"]))
        let bob = RoomMemberProxyMock(with: .init(userID: "@bob:host", displayName: "Bob", membership: .join))
        let roomProxy = JoinedRoomProxyMock(.init(id: Self.room.roomID, members: [bob]))
        let clientProxy = ClientProxyMock(.init())
        clientProxy.roomForIdentifierClosure = { _ in .joined(roomProxy) }
        
        let viewModel = makeViewModel(service: AgentPlatformServiceMock(),
                                      room: .init(roomID: Self.room.roomID, displayName: "Team", kind: "group", activeTools: [tool]),
                                      clientProxy: clientProxy)
        let named = deferFulfillment(viewModel.context.observe(\.viewState.memberNames)) { $0 == ["@bob:host": "Bob"] }
        try await named.fulfill()
    }
}

/// While the tools load, VoiceOver reads one «Loading» for the card, not one per row, and none of the redacted rows;
/// once loaded, each row reads its own words. No element is a stop without a name.
@MainActor
@Suite(AccessibilityTree())
struct AgentInRoomScreenAccessibilityTests {
    @Test
    func theLoadingToolsReadLoadingOnce() async throws {
        let host = try await Self.host(AgentInRoomScreen_Previews.makeViewModel(isLoading: true))
        let labels = Self.labels(in: host.view)
        
        #expect(labels.filter { $0 == L10n.commonLoading }.count == 1, "\(labels)")
        #expect(!labels.contains(""), "\(labels)")
    }
    
    @Test
    func theLoadedToolsReadTheirOwnWords() async throws {
        let viewModel = AgentInRoomScreen_Previews.makeViewModel()
        let loaded = deferFulfillment(viewModel.context.observe(\.viewState.toolLines)) { $0 != .loading }
        try await loaded.fulfill()
        let host = try await Self.host(viewModel)
        let labels = Self.labels(in: host.view)
        let titles = viewModel.context.viewState.room.activeTools.map { viewModel.context.viewState.toolTitle($0) }
        
        #expect(titles.count == 2)
        for title in titles {
            #expect(labels.contains { $0.contains(title) }, "\(title) in \(labels)")
        }
        #expect(!labels.contains(L10n.commonLoading), "\(labels)")
        #expect(!labels.contains(""), "\(labels)")
    }
    
    private static func host(_ viewModel: AgentInRoomScreenViewModel) async throws -> UIViewController {
        let view = ElementNavigationStack { AgentInRoomScreen(context: viewModel.context) }
            .environment(\.spiralPreloaderDelay, .zero)
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 900))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300)) // The tree is built on a later pass of the run loop.
        return host
    }
    
    /// The labels VoiceOver can reach, in order: hidden elements and their children are left out.
    private static func labels(in object: NSObject) -> [String] {
        if object.accessibilityElementsHidden || (object as? UIView)?.isHidden == true {
            return []
        }
        if object.isAccessibilityElement {
            return [object.accessibilityLabel ?? ""]
        }
        let count = object.accessibilityElementCount()
        let elements = count == NSNotFound || count == 0 ? nil : (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
        return (elements ?? (object as? UIView)?.subviews ?? []).flatMap(labels)
    }
}
