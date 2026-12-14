//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Compound
import MatrixRustSDK
import SpiralComponents
import SwiftUI

struct AddToolScreen: View {
    @Bindable var context: AddToolScreenViewModel.Context
    
    var body: some View {
        Form {
            switch context.viewState.listState {
            case .loading:
                loadingSection
            case .joining:
                joiningSection
            case .loaded(let text, let calls):
                if text.isEmpty, calls.isEmpty {
                    nothingOfferedSection
                }
                kindsSection(text, header: L10n.commonText)
                kindsSection(calls, header: UntranslatedL10n.screenAgentUsageCategoryCalls)
            case .failed:
                AgentSpacesRetryErrorSection(title: UntranslatedL10n.screenAddToolLoadFailed) { context.send(viewAction: .retry) }
            }
        }
        .spiralGroupedList()
        .navigationTitle(UntranslatedL10n.screenAgentCapabilitiesTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                ToolScreenTitle(title: UntranslatedL10n.screenAgentCapabilitiesTitle, subtitle: context.viewState.agentDisplayName)
            }
        }
    }
    
    // Decision 330: the kinds' rows as placeholders, after a short delay.
    private var loadingSection: some View {
        Section {
            ListRow(kind: .custom {
                SpiralPreloader(label: L10n.commonLoading) {
                    kindPlaceholders
                }
            })
        } header: {
            headerPlace
        }
    }
    
    // 1.0.4 (operator 2026-12-07): while the agent joins the chat, a line with a spinner instead of the placeholders, in
    // their place, so neither the line coming nor the kinds after it move anything.
    private var joiningSection: some View {
        Section {
            ListRow(kind: .custom {
                AgentJoiningLine {
                    kindPlaceholders
                }
            })
        } header: {
            headerPlace
        }
    }
    
    private var kindPlaceholders: some View {
        SpiralPlaceholderRows(count: AgentToolKind.allCases.count, leading: .icon)
    }
    
    /// The kinds' first header's place, kept while loading or joining so the header coming doesn't move the rows.
    private var headerPlace: some View {
        Text(L10n.commonText)
            .compoundListSectionHeader()
            .hidden()
            .accessibilityHidden(true)
    }
    
    private var nothingOfferedSection: some View {
        Section {
            ListRow(label: .plain(title: UntranslatedL10n.screenArmToolErrorDoesNotFireHere), kind: .label)
        }
    }
    
    @ViewBuilder
    private func kindsSection(_ kinds: [AgentToolKind], header: String) -> some View {
        if !kinds.isEmpty {
            Section {
                ForEach(kinds) { kind in
                    ListRow(label: .default(title: kind.title, description: kind.explanation, icon: kind.icon),
                            kind: .navigationLink {
                                context.send(viewAction: .selectKind(kind))
                            })
                            .accessibilityIdentifier(A11yIdentifiers.addToolScreen.kind(kind.wire))
                }
            } header: {
                Text(header)
                    .compoundListSectionHeader()
            }
        }
    }
}

// MARK: - Previews

struct AddToolScreen_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static let groupViewModel = makeViewModel(AgentToolKind.allCases.map(\.wire))
    /// The owner's chat with their assistant: only the call tools fire there (ADR-0088).
    static let ownerDMViewModel = makeViewModel(["call_summary", "call_recording"])
    static let failedViewModel = makeViewModel(nil)
    static let loadingViewModel = makeViewModel([], isLoading: true)
    static let joiningViewModel = makeJoiningViewModel()
    
    static var previews: some View {
        ElementNavigationStack {
            AddToolScreen(context: groupViewModel.context)
        }
        .snapshotPreferences(expect: hasAnswered(groupViewModel))
        .previewDisplayName("Group chat")
        
        ElementNavigationStack {
            AddToolScreen(context: ownerDMViewModel.context)
        }
        .snapshotPreferences(expect: hasAnswered(ownerDMViewModel))
        .previewDisplayName("Owner's chat")
        
        ElementNavigationStack {
            AddToolScreen(context: failedViewModel.context)
        }
        .snapshotPreferences(expect: hasAnswered(failedViewModel))
        .previewDisplayName("Failed")
        
        ElementNavigationStack {
            AddToolScreen(context: loadingViewModel.context)
        }
        .environment(\.spiralPreloaderDelay, .zero)
        .previewDisplayName("Loading")
        
        ElementNavigationStack {
            AddToolScreen(context: joiningViewModel.context)
        }
        .environment(\.spiralPreloaderDelay, .zero)
        .snapshotPreferences(expect: joiningViewModel.context.observe(\.viewState.listState).map { if case .joining = $0 { true } else { false } })
        .previewDisplayName("Joining")
    }
    
    private static func hasAnswered(_ viewModel: AddToolScreenViewModel) -> some AsyncSequence<Bool, Never> {
        viewModel.context.observe(\.viewState.listState).map { if case .loading = $0 { false } else { true } }
    }
    
    /// The platform's answer while the agent hasn't joined, waited on for a day: what the screen shows meanwhile.
    private static func makeJoiningViewModel() -> AddToolScreenViewModel {
        let service = AgentPlatformServiceMock()
        service.fetchToolsCatalogAgentIDRoomIDClosure = { _, _ in
            RoomKindWait.current?.startWaiting()
            try? await Task.sleep(for: .seconds(24 * 3600))
            return .failure(.serverError(status: 503))
        }
        return AddToolScreenViewModel(roomID: "!room:example.com", agentID: "agent-1", agentDisplayName: "Your assistant", store: AgentsStore.standalone(service: service))
    }
    
    private static func makeViewModel(_ kinds: [String]?, isLoading: Bool = false) -> AddToolScreenViewModel {
        let service = AgentPlatformServiceMock()
        if isLoading {
            // The snapshot suites share this view model in one run, which can outlast a minute.
            service.fetchToolsCatalogAgentIDRoomIDClosure = { _, _ in
                try? await Task.sleep(for: .seconds(24 * 3600))
                return .failure(.serverError(status: 0))
            }
        } else if let kinds {
            service.fetchToolsCatalogAgentIDRoomIDReturnValue = .success(ToolsCatalogView(textTranslationLanguages: [],
                                                                                          voiceTranslationLanguages: [],
                                                                                          availableToolKinds: kinds))
        } else {
            service.fetchToolsCatalogAgentIDRoomIDReturnValue = .failure(.serverError(status: 500))
        }
        return AddToolScreenViewModel(roomID: "!room:example.com", agentID: "agent-1", agentDisplayName: "Your assistant", store: AgentsStore.standalone(service: service))
    }
}
