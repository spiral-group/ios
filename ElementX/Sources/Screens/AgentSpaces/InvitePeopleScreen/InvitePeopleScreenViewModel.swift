//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM: invite links (Brief 0073 / ADR-0008).
//

import Combine
import SwiftUI

typealias InvitePeopleScreenViewModelType = StateStoreViewModelV2<InvitePeopleScreenViewState, InvitePeopleScreenViewAction>

/// The caller's personal invite link: share it, see the seats left, and
/// see who came through it. Ten seats, for good — no re-issue (the
/// operator, 2026-10-06) — but for the accounts whose link has no limit (1.0.5).
class InvitePeopleScreenViewModel: InvitePeopleScreenViewModelType, InvitePeopleScreenViewModelProtocol {
    private let userSession: UserSessionProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    /// Of an unlimited link (1.0.5).
    private var people: InvitedPeople?
    
    private let actionsSubject: PassthroughSubject<InvitePeopleScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<InvitePeopleScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(userSession: UserSessionProtocol, userIndicatorController: UserIndicatorControllerProtocol) {
        self.userSession = userSession
        self.userIndicatorController = userIndicatorController
        super.init(initialViewState: InvitePeopleScreenViewState(ownProfile: UserProfile(userID: userSession.clientProxy.userID)),
                   mediaProvider: userSession.mediaProvider)
        
        Task { await load() }
    }
    
    override func process(viewAction: InvitePeopleScreenViewAction) {
        switch viewAction {
        case .copyLink:
            guard let invite = state.invite else { return }
            UIPasteboard.general.url = invite.link.webURL
            userIndicatorController.submitIndicator(UserIndicator(title: L10n.commonCopiedToClipboard, icon: \.check))
        case .openUser(let user):
            actionsSubject.send(.openUser(userID: user.id))
        case .retry:
            Task { await load() }
        case .showEveryone:
            guard let people else { return }
            actionsSubject.send(.showEveryone(people))
        case .retryEveryone:
            people?.loadMore()
        }
    }
    
    // MARK: - Private
    
    private func load() async {
        guard let service = userSession.agentPlatformService else {
            state.isLoading = false
            return
        }
        state.isLoading = true
        defer { state.isLoading = false }
        // 1.0.3: who invited the caller, read alongside the link so the row comes with the page.
        let invitedBy = Task { @MainActor in await service.fetchInvitedBy() }
        let ownProfile = Task { @MainActor in await self.fetchProfile(userID: self.state.ownProfile.id) }
        
        let inviteRead = await service.fetchMyInvite()
        if case .success(let invite) = inviteRead {
            if invite.isUnlimited { readPeople(from: service) }
            state.invite = invite
        }
        
        state.ownProfile = await ownProfile.value
        // The chain's top comes with the page even when the link's read failed.
        if case .success(let found?) = await invitedBy.value {
            // A retry keeps the name already shown while the profile is read again.
            if state.invitedBy?.id != found.inviterUserID {
                state.invitedBy = UserProfile(userID: found.inviterUserID)
            }
            state.invitedBy = await fetchProfile(userID: found.inviterUserID)
        }
        
        if case .failure(let error) = inviteRead {
            MXLog.error("Failed loading the invite link: \(error)")
            state.bindings.alertInfo = AlertInfo(id: .loadFailed,
                                                 title: L10n.errorUnknown,
                                                 primaryButton: .init(title: L10n.actionRetry) { [weak self] in self?.process(viewAction: .retry) },
                                                 secondaryButton: .init(title: L10n.actionCancel, role: .cancel, action: nil))
            return
        }
        
        guard people == nil else { return }
        switch await service.fetchMyInviteJoined() {
        case .success(let joined):
            // The backend knows only MXIDs. Show them at once; names and
            // avatars come from the homeserver, all lookups in parallel —
            // one by one the list arrived seconds late (Brief 0073 re-run).
            state.joined = joined.map { UserProfile(userID: $0.userID) }
            let lookups = joined.map { entry in
                Task { await self.fetchProfile(userID: entry.userID) }
            }
            var profiles: [UserProfile] = []
            for lookup in lookups {
                profiles.append(await lookup.value)
            }
            state.joined = profiles
        case .failure(let error):
            MXLog.error("Failed loading who joined through the invite link: \(error)")
        }
    }
    
    /// 1.0.5: with an unlimited link anybody may have come, so they are read a page at a time, and only the faces shown here
    /// ask for their names.
    private func readPeople(from service: AgentPlatformServiceProtocol) {
        guard people == nil else { return }
        let people = InvitedPeople(service: service, clientProxy: userSession.clientProxy)
        self.people = people
        people.loadMore()
        people.statePublisher
            .sink { [weak self] in self?.state.everyone = $0 }
            .store(in: &cancellables)
        people.statePublisher
            .map { $0.people.prefix(InvitePeopleScreenViewState.newestFaces).map(\.id) }
            .removeDuplicates()
            .sink { [weak people] in people?.showFaces($0) }
            .store(in: &cancellables)
    }
    
    private func fetchProfile(userID: String) async -> UserProfile {
        switch await userSession.clientProxy.profile(for: userID) {
        case .success(let profile): profile
        case .failure: UserProfile(userID: userID)
        }
    }
}
