//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): the people of Contacts, for previews and tests: those of the calls beside them (`CallHistoryFixture`).
//

import Foundation

enum ContactsFixture {
    /// Direct chats with two people, with somebody who is in the phone book too, and with somebody else's assistant.
    static let rooms = CallHistoryFixture.rooms.filter { ["!team", "!maria", "!maksym", "!olena", "!assistant-olena"].contains($0.id) }
    
    static let matches = [
        match("olena"),
        match("sofia"),
        match("anastasiia"),
        match("kateryna")
    ]
    
    /// The phone book's. Kateryna's entry has none.
    static let names = ["olena": "Olena Koval", "sofia": "Sofia Hrytsenko", "anastasiia": "Anastasiia-Oleksandra from the climbing club"]
    
    static let assistant = AgentSpaceAgentCard(agentID: "agent-1", matrixUserID: "@assistant-me:spiral.md", displayName: "Nova",
                                               avatarMXC: nil, kind: "personal_assistant", visibility: "private", lifecycleState: "active",
                                               roomCount: 3, activeToolCount: 0)
    
    static let number = OwnPhoneNumberState.added(nil, canLookUp: true)
    
    static func match(_ name: String) -> ContactMatch {
        ContactMatch(id: name, contactID: name, number: "", userID: "@\(name):spiral.md")
    }
    
    static func userSession(rooms: [RoomSummary]? = rooms, agents: [AgentSpaceAgentCard] = [assistant]) -> UserSessionMock {
        let clientProxy = ClientProxyMock(.init(userID: "@me:spiral.md"))
        clientProxy.staticRoomSummaryProvider = RoomSummaryProviderMock(.init(state: rooms.map { .loaded($0) } ?? .loading))
        clientProxy.profileForClosure = { .success(UserProfile(userID: $0)) }
        let session = UserSessionMock(.init(clientProxy: clientProxy))
        let service = AgentPlatformServiceMock()
        service.listMyAgentSpacesReturnValue = .success(.init(spaces: [.init(orgID: "org-1", name: "Personal", kind: .solo, avatarMXC: nil, agentCount: agents.count)],
                                                              provisioningStatus: .ready))
        service.fetchAgentSpaceOrgIDReturnValue = .success(.init(orgID: "org-1", name: "Personal", kind: .solo, avatarMXC: nil,
                                                                 industry: nil, website: nil, agents: agents))
        session.agentPlatformService = service
        session.agentsStore = AgentsStore.standalone(service: service)
        return session
    }
}
