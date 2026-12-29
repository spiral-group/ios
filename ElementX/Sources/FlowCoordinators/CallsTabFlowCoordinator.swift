//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): the Calls tab, third after Chats and Feed, in the split shell of the Feed and Agents tabs. A chat
// or a call bubbles up: the chat opens in Chats, the call over the tabs; a profile opened from Contacts and an invitation stay
// here, by the rule of `TabColumns`. What the tab owes the calls' history is in one place here: whether the person really sees
// the list, which marks missed calls seen on all their devices.
//

import Combine
import SwiftUI

enum CallsTabFlowCoordinatorAction: Equatable {
    case callBack(roomID: String, isVoiceCall: Bool, name: String)
    case openRunningCall(roomID: String, callID: String, isVoiceCall: Bool)
    /// The chat at one of its events, a person's chat, or a page of Settings: the app's own routes, shown in their tabs.
    case open(AppRoute)
    case fromProfile(PushedProfileAction)
}

class CallsTabFlowCoordinator: FlowCoordinatorProtocol {
    typealias HomeTab = UserSessionFlowCoordinator.HomeTab
    
    let tab: NavigationTabCoordinator<HomeTab>.Tab
    
    private let callHistory: CallHistoryService
    private let flowParameters: CommonFlowParameters
    private let navigationSplitCoordinator: NavigationSplitCoordinator
    private let columns: TabColumns
    
    private weak var callsScreenCoordinator: CallsScreenCoordinator?
    private var onTopObserver: ChatOnTopObserver?
    private var appInFrontObserver: AppInFrontObserver?
    /// The profiles opened from Contacts. Readable, so a test can send what a chat of an agent's page would.
    private(set) lazy var profiles = PushedProfiles(navigationStackCoordinator: columns.pageStack,
                                                    flowParameters: flowParameters) { [weak self] in
        self?.actionsSubject.send(.fromProfile($0))
    }

    private var invitePeopleFlow: InvitePeopleFlow?
    /// The person's page opened last, and whose it is.
    private weak var lastProfilePage: UserProfileScreenCoordinator?
    private var lastProfileUserID: String?
    private var cancellables = Set<AnyCancellable>()
    
    private let actionsSubject: PassthroughSubject<CallsTabFlowCoordinatorAction, Never> = .init()
    var actionsPublisher: AnyPublisher<CallsTabFlowCoordinatorAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    /// Nil without a call history (`SpiralFeatures.callsTab`): then there is no tab.
    init?(flowParameters: CommonFlowParameters) {
        guard let callHistory = flowParameters.userSession.callHistory else { return nil }
        self.callHistory = callHistory
        self.flowParameters = flowParameters
        
        let hideBrandChrome = flowParameters.userSession.userSettings.app.hideBrandChrome
        navigationSplitCoordinator = NavigationSplitCoordinator(placeholderCoordinator: PlaceholderScreenCoordinator(hideBrandChrome: hideBrandChrome))
        columns = TabColumns(navigationSplitCoordinator: navigationSplitCoordinator)
        
        let details = NavigationTabCoordinator<HomeTab>.TabDetails(tag: .calls,
                                                                   title: UntranslatedL10n.screenHomeTabCalls,
                                                                   symbol: SpiralTabSymbol.calls,
                                                                   accessibilityIdentifier: A11yIdentifiers.callsScreen.tab)
        details.badgeAccessibilityDescription = { "\(UntranslatedL10n.screenCallsFilterMissed): \($0.formatted())" }
        tab = .init(coordinator: navigationSplitCoordinator, details: details)
    }
    
    func start(animated: Bool) {
        callHistory.start()
        callHistory.missedCountPublisher
            .weakAssign(to: \.badgeCount, on: tab.details)
            .store(in: &cancellables)
        
        let coordinator = CallsScreenCoordinator(parameters: .init(callHistory: callHistory,
                                                                   clientProxy: flowParameters.userSession.clientProxy,
                                                                   mediaProvider: flowParameters.userSession.mediaProvider,
                                                                   contacts: makeContacts()))
        coordinator.actionsPublisher
            .sink { [weak self] action in
                switch action {
                case .callBack(let roomID, let isVoiceCall, let name):
                    self?.actionsSubject.send(.callBack(roomID: roomID, isVoiceCall: isVoiceCall, name: name))
                case .openRunningCall(let roomID, let callID, let isVoiceCall):
                    self?.actionsSubject.send(.openRunningCall(roomID: roomID, callID: callID, isVoiceCall: isVoiceCall))
                case .openChat(let roomID, let callID):
                    self?.actionsSubject.send(.open(.event(eventID: callID, roomID: roomID, via: [])))
                }
            }
            .store(in: &cancellables)
        // A call's row opens nothing beside the list: it calls, or goes to the chat.
        columns.setList(coordinator) { [weak coordinator] in coordinator?.contacts?.setOpenProfile(userID: $0) }
        callsScreenCoordinator = coordinator
        
        let appInFrontObserver = AppInFrontObserver(windowManager: flowParameters.windowManager) { [weak coordinator] in
            coordinator?.setAppInFront($0)
        }
        coordinator.setAppInFront(appInFrontObserver.isInFront)
        self.appInFrontObserver = appInFrontObserver
        
        onTopObserver = ChatOnTopObserver(stack: columns.listStack,
                                          screen: coordinator,
                                          isShowing: { [weak navigationSplitCoordinator, columns] in
                                              // Both are read every time, so a change to either is heard whatever the other says.
                                              let isListInSight = columns.isListInSight
                                              return navigationSplitCoordinator?.isShowing() == true && isListInSight
                                          },
                                          onChange: { [weak coordinator] in coordinator?.setTabShown($0) })
    }
    
    /// The account's flow has ended. Its screens stay up until the root replaces them: their calls aren't seen any more.
    func stop() {
        onTopObserver = nil
        appInFrontObserver = nil
        callsScreenCoordinator?.stop()
    }
    
    /// No route leads here yet.
    func handleAppRoute(_ appRoute: AppRoute, animated: Bool) { }
    
    func clearRoute(animated: Bool) {
        columns.closeAll(animated: animated)
    }
}

// MARK: - Contacts

private extension CallsTabFlowCoordinator {
    /// The tab's second half; nil without the platform, which knows of phone numbers and agents.
    func makeContacts() -> ContactsScreenCoordinator? {
        let userSession = flowParameters.userSession
        guard let contacts = userSession.contacts else { return nil }
        let coordinator = ContactsScreenCoordinator(parameters: .init(contacts: contacts,
                                                                      userSession: userSession,
                                                                      userIndicatorController: flowParameters.userIndicatorController,
                                                                      analytics: flowParameters.analytics))
        coordinator.actionsPublisher
            .sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .call(let roomID, let isVoiceCall, let name):
                    actionsSubject.send(.callBack(roomID: roomID, isVoiceCall: isVoiceCall, name: name))
                case .openChat(let roomID):
                    openChat(roomID: roomID)
                case .openProfile(let userID):
                    openProfile(userID: userID, from: callsScreenCoordinator)
                case .addNumber:
                    actionsSubject.send(.open(.phoneNumberSettings))
                case .openSystemSettings:
                    flowParameters.appMediator.openAppSettings()
                case .invite:
                    openInvitePeople()
                }
            }
            .store(in: &cancellables)
        return coordinator
    }
    
    func openChat(roomID: String) {
        actionsSubject.send(.open(.room(roomID: roomID, via: [])))
    }
    
    /// A second ask for the person whose page is on top is dropped.
    func openProfile(userID: String, from opener: (any CoordinatorProtocol)?) {
        guard !columns.isInFront(from: opener, where: { $0 === lastProfilePage && userID == lastProfileUserID }) else { return }
        lastProfilePage = columns.open(profiles.page(userID: userID), from: opener, itemID: userID)
        lastProfileUserID = userID
    }
    
    /// A second ask while the invitation is on top is dropped.
    func openInvitePeople() {
        guard !columns.isInFront(from: callsScreenCoordinator, where: { $0 is InvitePeopleScreenCoordinator }) else { return }
        let flow = InvitePeopleFlow(navigationStackCoordinator: columns.pageStack, flowParameters: flowParameters) { [weak self] action in
            switch action {
            case .openUser(let userID): self?.openProfile(userID: userID, from: self?.columns.topPage)
            case .fromProfile(let action): self?.actionsSubject.send(.fromProfile(action))
            }
        }
        invitePeopleFlow = flow
        columns.open(flow.page(), from: callsScreenCoordinator)
    }
}
