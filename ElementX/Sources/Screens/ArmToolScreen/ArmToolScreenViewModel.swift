//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM: Agent Platform feature (Brief 0036 / ADR-0048).
// The Spiral feature is built on Element's `TemplateScreenViewModel.swift`.
//

import Combine
import MatrixRustSDK
import SwiftUI

typealias ArmToolScreenViewModelType = StateStoreViewModelV2<ArmToolScreenViewState, ArmToolScreenViewAction>

/// Drives `ArmToolScreen`. Builds a typed `ToolParams` (WHAT) + typed
/// `TriggerKind` (WHEN) from the form bindings and arms them through the
/// gate via `armTool`, or turns the edited tool off via `disableTool`. The
/// screen under it reads the tools again, so this only reports success.
class ArmToolScreenViewModel: ArmToolScreenViewModelType, ArmToolScreenViewModelProtocol {
    private let roomID: String
    private let agentID: String
    private let agentPlatformService: any RoomToolsServiceProtocol
    private let store: AgentsStore
    /// Set when editing an existing tool — the arm carries it and the backend
    /// turns it off in the same transaction (ADR-0088). `nil` when creating.
    private let replacingToolID: String?
    /// Asks to allow AI when the arm needs it (operator, 2026-12-03), through the sheet in this screen's state.
    private lazy var consentPrompter = ToolAIConsentPrompter(store: store) { [weak self] prompt in
        self?.state.bindings.aiConsentPrompt = prompt
    }

    private let actionsSubject: PassthroughSubject<ArmToolScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<ArmToolScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }

    private var catalogResource: AgentsResource {
        .toolsCatalog(agentID: agentID, roomID: roomID)
    }

    /// A new tool: the same form without "Turn off".
    convenience init(roomID: String,
                     agentID: String,
                     agentDisplayName: String,
                     kind: AgentToolKind,
                     agentPlatformService: any RoomToolsServiceProtocol,
                     store: AgentsStore) {
        self.init(roomID: roomID,
                  agentID: agentID,
                  agentDisplayName: agentDisplayName,
                  kind: kind,
                  editing: nil,
                  agentPlatformService: agentPlatformService,
                  store: store)
    }

    /// Edit an existing tool — the form is seeded from its typed params / trigger and submit replaces it. `nil` for a
    /// tool Rust's form can't hold (`spiralToolFormForEdit`): a kind, trigger or scope this build doesn't know, a
    /// trigger of the other moment, a call tool for some speakers only.
    convenience init?(roomID: String,
                      agentID: String,
                      agentDisplayName: String,
                      editing tool: ActiveToolDetail,
                      agentPlatformService: any RoomToolsServiceProtocol,
                      store: AgentsStore) {
        guard let form = spiralToolFormForEdit(params: tool.params, trigger: tool.trigger) else { return nil }
        self.init(roomID: roomID,
                  agentID: agentID,
                  agentDisplayName: agentDisplayName,
                  kind: form.kind,
                  editing: (tool.toolID, form),
                  agentPlatformService: agentPlatformService,
                  store: store)
    }

    private init(roomID: String,
                 agentID: String,
                 agentDisplayName: String,
                 kind: AgentToolKind,
                 editing: (toolID: String, form: SpiralToolForm)?,
                 agentPlatformService: any RoomToolsServiceProtocol,
                 store: AgentsStore) {
        self.roomID = roomID
        self.agentID = agentID
        self.agentPlatformService = agentPlatformService
        self.store = store
        replacingToolID = editing?.toolID

        var bindings = ArmToolScreenViewStateBindings()
        if let form = editing?.form {
            bindings.language = form.language
            bindings.instruction = form.instruction
            bindings.scope = form.scope
            bindings.members = form.members
        }
        super.init(initialViewState: ArmToolScreenViewState(kind: kind,
                                                            isEditing: editing != nil,
                                                            agentDisplayName: agentDisplayName,
                                                            bindings: bindings))

        render()
        store.observe { [weak self] in
            guard let self else { return false }
            render()
            return true
        }
        store.show(catalogResource, by: self)
    }

    isolated deinit {
        store.stopShowing(catalogResource, by: self)
    }

    /// The form went away: an arm still out asks nobody when its answer lands.
    func stop() {
        consentPrompter.close()
    }

    // MARK: - Public

    override func process(viewAction: ArmToolScreenViewAction) {
        MXLog.info("ArmToolScreenViewModel received view action: \(viewAction)")

        switch viewAction {
        case .submit:
            Task { await arm() }
        case .turnOff:
            confirmTurnOff()
        case .selectMembers:
            actionsSubject.send(.selectMembers(current: state.bindings.members))
        case .selectLanguage:
            selectLanguage()
        case .aiConsentPromptDismissed(let id):
            consentPrompter.sheetDismissed(id: id)
        }
    }

    func applyMemberSelection(_ members: [String], displayNames: [String: String] = [:]) {
        applyMemberDisplayNames(displayNames)
        state.bindings.members = members
    }

    /// 1.0.4 low defect #25: follows the room's members for as long as the form is up, so an edited tool's people show
    /// by name; a list not loaded yet is asked for, as the picker does.
    func showMemberNames(from roomProxy: JoinedRoomProxyProtocol) {
        roomProxy.membersPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] members in
                self?.applyMemberDisplayNames(ArmToolScreenViewState.displayNames(of: members))
            }
            .store(in: &cancellables)
        if roomProxy.membersPublisher.value.isEmpty {
            Task { await roomProxy.updateMembers() }
        }
    }

    func applyMemberDisplayNames(_ displayNames: [String: String]) {
        let names = state.memberDisplayNames.merging(displayNames) { _, new in new }
        if names != state.memberDisplayNames {
            state.memberDisplayNames = names
        }
    }

    func applyLanguageSelection(_ code: String) {
        state.bindings.language = code
    }

    // MARK: - Private

    /// The languages come only from the catalogue: an off-list code crashes a call's session (Brief 0047 / ADR-0062).
    /// So a catalogue that can't be read says so and reads again, rather than opening an empty picker.
    private func selectLanguage() {
        switch store.readState(catalogResource, \.toolsCatalog) {
        case .loading:
            break
        case .failed:
            state.bindings.alertInfo = AlertInfo(id: .languagesFailed, title: L10n.commonError, message: L10n.errorUnknown)
            store.refresh(catalogResource)
        case .loaded(let catalog):
            actionsSubject.send(.selectLanguage(languages: catalog.textTranslationLanguages, current: state.bindings.language))
        }
    }

    private func render() {
        let isLoadingLanguages = if case .loading = store.readState(catalogResource, \.toolsCatalog) { true } else { false }
        if state.isLoadingLanguages != isLoadingLanguages {
            state.isLoadingLanguages = isLoadingLanguages
        }
    }

    private func arm() async {
        guard state.canSubmit else { return }
        state.isSubmitting = true
        defer { state.isSubmitting = false }

        let form = state.form
        let params = spiralToolFormParams(form: form)
        let trigger = spiralToolFormTrigger(form: form)

        let consent = ToolArmingConsent(store: store, asker: consentPrompter)
        switch await consent.arm(service: agentPlatformService, agentID: agentID, roomID: roomID, params: params, trigger: trigger,
                                 replacesToolID: replacingToolID, toolName: state.kind.title) {
        case .success:
            MXLog.info("Armed tool \(params.kind), replacing \(replacingToolID ?? "nothing")")
            actionsSubject.send(.finished)
        case .failure(.write(.replacedGone)):
            // The edited tool was turned off elsewhere: this form's id is stale
            // and a retry can't land. Say so, then close so the list reloads.
            MXLog.info("Edit of \(replacingToolID ?? "nothing") refused: the tool is gone")
            state.bindings.alertInfo = AlertInfo(id: .armFailed,
                                                 title: L10n.commonError,
                                                 message: SpiralToolWriteError.replacedGone.message,
                                                 primaryButton: .init(title: L10n.actionOk) { [weak self] in
                                                     self?.actionsSubject.send(.finished)
                                                 })
        case .failure(.aiConsentNotGiven):
            // «Not now»: nothing armed, and the form stays as the person left it.
            MXLog.info("Arm of \(params.kind) left off: AI not allowed")
        case .failure(.write(let error)):
            MXLog.error("Failed to arm tool: \(error)")
            state.bindings.alertInfo = AlertInfo(id: .armFailed,
                                                 title: L10n.commonError,
                                                 message: error.message)
        }
    }

    /// Re-walk R5: one tap on "Turn off" used to turn the room's tool off for
    /// everyone, and it could land there by mistake.
    private func confirmTurnOff() {
        state.bindings.alertInfo = AlertInfo(id: .confirmTurnOff,
                                             title: UntranslatedL10n.screenArmToolTurnOffConfirmTitle,
                                             message: UntranslatedL10n.screenArmToolTurnOffConfirmMessage,
                                             primaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil),
                                             secondaryButton: .init(title: UntranslatedL10n.screenArmToolTurnOff, role: .destructive) { [weak self] in
                                                 Task { await self?.turnOff() }
                                             })
    }

    private func turnOff() async {
        guard let replacingToolID else { return }
        state.isSubmitting = true
        defer { state.isSubmitting = false }

        switch await agentPlatformService.disableTool(agentID: agentID, roomID: roomID, toolID: replacingToolID) {
        case .success:
            MXLog.info("Disabled tool \(replacingToolID)")
            actionsSubject.send(.finished)
        case .failure(let error):
            MXLog.error("Failed to disable tool \(replacingToolID): \(error)")
            state.bindings.alertInfo = AlertInfo(id: .disableFailed,
                                                 title: L10n.commonError,
                                                 message: error.message)
        }
    }
}
