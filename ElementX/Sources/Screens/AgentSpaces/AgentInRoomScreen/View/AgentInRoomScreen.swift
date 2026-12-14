//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Compound
import MatrixRustSDK
import SpiralComponents
import SwiftUI

/// The agent in one chat (step B.4): the chat's name with the agent under it,
/// each tool with its own icon, name and when it runs; a tool opens its form;
/// «Убрать агента из чата» at the bottom, like Element's "Leave space".
struct AgentInRoomScreen: View {
    @Bindable var context: AgentInRoomScreenViewModel.Context
    
    var body: some View {
        Form {
            openChatSection
            toolsSection
            if context.viewState.canRemoveFromRoom {
                removeSection
            }
        }
        .compoundList()
        .navigationTitle(context.viewState.roomTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(context.viewState.roomTitle)
                        .font(.compound.bodyLGSemibold)
                        .foregroundStyle(.compound.textPrimary)
                        .lineLimit(1)
                    Text(context.viewState.agent.displayName)
                        .font(.compound.bodySM)
                        .foregroundStyle(.compound.textSecondary)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .background(Color.compound.bgCanvasDefault.ignoresSafeArea())
        .alert(item: $context.alertInfo)
    }
    
    /// The first action: from here the chat itself is one tap away.
    private var openChatSection: some View {
        Section {
            ListRow(label: .default(title: UntranslatedL10n.screenAgentInRoomOpenChat, icon: \.chat),
                    kind: .navigationLink {
                        context.send(viewAction: .openChat)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.agentInRoomScreen.openChat)
        }
    }
    
    private var toolsSection: some View {
        Section {
            if context.viewState.room.activeTools.isEmpty {
                ListRow(label: .plain(title: UntranslatedL10n.screenAgentInRoomNoTools), kind: .label)
            } else {
                // AGENT-PLATFORM (1.0.4): until the room's own read gives the rows their final words, they are the real
                // rows, redacted, with the agent's rooms' words (decision 330): the same rows, chevrons and separators,
                // so the card keeps its size. The one change left is a «· Can't be changed here» that the read adds,
                // which may wrap the line once more; accepted, as no placeholder can know it.
                ForEach(context.viewState.room.activeTools) { tool in
                    ListRow(label: .default(title: context.viewState.toolTitle(tool),
                                            description: context.viewState.toolLine(tool),
                                            icon: ToolDisplayName.icon(forKind: tool.toolKind)),
                            details: context.viewState.openingToolID == tool.toolID ? .isWaiting(true) : nil,
                            kind: .navigationLink {
                                context.send(viewAction: .selectTool(id: tool.toolID))
                            })
                            .disabled(context.viewState.openingToolID != nil)
                            .spiralLoadingSlot(context.viewState.isLoadingTools, label: L10n.commonLoading)
                            .modifier(LoadingToolRowAccessibility(isLoading: context.viewState.isLoadingTools,
                                                                  isFirst: tool.id == context.viewState.room.activeTools.first?.id))
                }
            }
            
            ListRow(label: .action(title: UntranslatedL10n.screenAgentInRoomAddTool,
                                   icon: \.plus),
                    kind: .button {
                        context.send(viewAction: .addTool)
                    })
                    .accessibilityIdentifier(A11yIdentifiers.agentInRoomScreen.addTool)
        } header: {
            Text(UntranslatedL10n.screenAgentInRoomSectionTitle)
                .compoundListSectionHeader()
        }
    }
    
    private var removeSection: some View {
        Section {
            ListRow(label: .action(title: UntranslatedL10n.screenAgentInRoomRemove,
                                   icon: \.leave,
                                   role: .destructive),
                    details: .isWaiting(context.viewState.isRemoving),
                    kind: .button {
                        context.send(viewAction: .removeTapped)
                    })
                    .disabled(context.viewState.isRemoving)
                    .accessibilityIdentifier(A11yIdentifiers.agentInRoomScreen.remove)
        }
    }
}

/// AGENT-PLATFORM (1.0.4): VoiceOver reads one «Loading» for the loading tools card, the first row's. Each row is a
/// slot of its own, as one slot around the ForEach would land on every row of a List all the same. Hiding a row alone
/// leaves the List's button for it, a VoiceOver stop with no name (the accessibility audit fails it), so each loading
/// row is first one element without its children: the first is «Loading», the others are hidden.
private struct LoadingToolRowAccessibility: ViewModifier {
    let isLoading: Bool
    let isFirst: Bool
    
    func body(content: Content) -> some View {
        if isLoading {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.commonLoading)
                .accessibilityHidden(!isFirst)
        } else {
            content
        }
    }
}

// MARK: - Previews

struct AgentInRoomScreen_Previews: PreviewProvider, TestablePreview {
    static let viewModel = makeViewModel()
    static let emptyViewModel = makeViewModel(hasTools: false)
    static let ownerDMViewModel = makeViewModel(isOwnerDM: true)
    static let loadingViewModel = makeViewModel(isLoading: true)
    
    static var previews: some View {
        ElementNavigationStack {
            AgentInRoomScreen(context: viewModel.context)
        }
        .snapshotPreferences(expect: hasLoaded(viewModel))
        
        ElementNavigationStack {
            AgentInRoomScreen(context: emptyViewModel.context)
        }
        .previewDisplayName("No tools")
        
        ElementNavigationStack {
            AgentInRoomScreen(context: ownerDMViewModel.context)
        }
        .snapshotPreferences(expect: hasLoaded(ownerDMViewModel))
        .previewDisplayName("The owner's own chat")
        
        ElementNavigationStack {
            AgentInRoomScreen(context: loadingViewModel.context)
        }
        .environment(\.spiralPreloaderDelay, .zero)
        .previewDisplayName("Loading")
    }
    
    private static func hasLoaded(_ viewModel: AgentInRoomScreenViewModel) -> some AsyncSequence<Bool, Never> {
        viewModel.context.observe(\.viewState.toolLines).map { $0 != .loading }
    }
    
    static func makeViewModel(hasTools: Bool = true, isOwnerDM: Bool = false, isLoading: Bool = false) -> AgentInRoomScreenViewModel {
        let agent = AgentInRoomScreenAgent(agentID: "agent-1",
                                           matrixUserID: "@assistant-owner:spiral.md",
                                           displayName: "Personal Assistant")
        
        let room = AgentRoomEntry(roomID: "!group:spiral.md",
                                  displayName: "Team chat",
                                  kind: "group",
                                  activeTools: hasTools
                                      ? [.init(toolID: "t1", toolKind: "translate", targetLanguages: ["en"], firing: .onMessage, audience: .nonSelfNonOwner),
                                         .init(toolID: "t2", toolKind: "call_summary", targetLanguages: [], firing: .onVoiceCall,
                                               audience: .specificSenders(members: ["@bob:spiral.md"]))]
                                      : [])
        
        let clientProxy = ClientProxyMock(.init())
        if isOwnerDM {
            clientProxy.directRoomForUserIDReturnValue = .success(room.roomID)
        }
        
        // The room's own read: the call summary is for one speaker only, which the form can't say.
        let service = AgentPlatformServiceMock()
        let tools = [RoomToolView(toolID: "t1", toolKind: "translate", triggerKind: "on_message", targetLanguage: "en",
                                  params: .translate(targetLanguage: "en"), trigger: .onMessage(senderScope: .nonSelfNonOwner),
                                  appliesToViewer: .no),
                     RoomToolView(toolID: "t2", toolKind: "call_summary", triggerKind: "on_voice_call", targetLanguage: nil,
                                  params: .callSummary, trigger: .onVoiceCall(speakerScope: .specificSenders(members: ["@bob:spiral.md"])),
                                  appliesToViewer: .no)]
        service.fetchRoomToolsRoomIDReturnValue = .success(RoomToolsView(roomID: room.roomID,
                                                                         agents: [RoomToolAgentEntry(agentID: agent.agentID,
                                                                                                     matrixUserID: agent.matrixUserID,
                                                                                                     displayName: agent.displayName,
                                                                                                     ownerUserID: "@owner:spiral.md",
                                                                                                     isMine: true,
                                                                                                     tools: hasTools ? tools : [])]))
        service.fetchToolsCatalogAgentIDRoomIDReturnValue = .success(ToolsCatalogView(textTranslationLanguages: [],
                                                                                      voiceTranslationLanguages: [],
                                                                                      availableToolKinds: ["translate", "call_summary"]))
        if isLoading {
            // The snapshot suites share this view model in one run, which can outlast a minute.
            service.fetchRoomToolsRoomIDClosure = { _ in
                try? await Task.sleep(for: .seconds(24 * 3600))
                return .failure(.serverError(status: 0))
            }
        }
        
        return AgentInRoomScreenViewModel(agent: agent,
                                          room: room,
                                          agentPlatformService: service,
                                          clientProxy: clientProxy,
                                          mediaProvider: MediaProviderMock(.init()))
    }
}
