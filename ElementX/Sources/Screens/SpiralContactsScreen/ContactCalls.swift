//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, operator 2026-12-22, «Спершу запитати»): from a person to a call in their direct chat.
//

import Foundation

/// What a call button came to, once the direct chat is known.
enum ContactCallEnd: Equatable {
    case call(roomID: String, isVoiceCall: Bool, person: ContactPerson)
    case openChat(roomID: String)
}

/// With a chat both are in the call starts at once. Without one the person is asked first, and then the new chat opens:
/// somebody only invited isn't rung (`rings(_:in:of:)`, the one place that decides it). The chat is the one «Message» on a profile
/// opens; one's own agent's is only the platform's to make.
///
/// Nothing starts or opens by itself once the person has looked away (`stop()`) or gone elsewhere (`leave()`).
final class ContactCalls {
    enum State {
        case idle
        /// It takes a moment: said so, with a way out.
        case starting
        /// Whether to start a chat with them, and what to say of them.
        case asking(UserToInvite, ContactPerson)
        case failed
    }
    
    private final class Attempt {
        let person: ContactPerson
        /// The person said yes to a new chat.
        let makesChat: Bool
        /// What they tapped last.
        var isVoiceCall: Bool
        var work: Task<Void, Never>?
        
        init(person: ContactPerson, makesChat: Bool, isVoiceCall: Bool) {
            self.person = person
            self.makesChat = makesChat
            self.isVoiceCall = isVoiceCall
        }
    }
    
    private enum Chat {
        case room(String)
        case none(UserToInvite)
        /// The person was told why.
        case nothing
        case failed
    }
    
    /// A chat that is there is found sooner, and shows no progress.
    static let progressDelay = Duration.milliseconds(300)
    
    private let userSession: UserSessionProtocol
    private let userIndicatorController: UserIndicatorControllerProtocol
    private let analytics: AnalyticsServiceProtocol
    private let progressDelay: Duration
    private let onChange: (State) -> Void
    private let onEnd: (ContactCallEnd) -> Void
    
    /// The one the person waits for.
    private var awaited: Attempt?
    /// The chats being made, by the person they are with, also those nobody waits for any more: another tap joins them and
    /// makes no second chat.
    private var chatsBeingMade = [String: Attempt]()
    
    private(set) var state = State.idle {
        didSet { onChange(state) }
    }
    
    private var clientProxy: ClientProxyProtocol {
        userSession.clientProxy
    }
    
    init(userSession: UserSessionProtocol,
         userIndicatorController: UserIndicatorControllerProtocol,
         analytics: AnalyticsServiceProtocol,
         progressDelay: Duration = ContactCalls.progressDelay,
         onChange: @escaping (State) -> Void,
         onEnd: @escaping (ContactCallEnd) -> Void) {
        self.userSession = userSession
        self.userIndicatorController = userIndicatorController
        self.analytics = analytics
        self.progressDelay = progressDelay
        self.onChange = onChange
        self.onEnd = onEnd
    }
    
    /// Nothing while another is on its way.
    func start(_ person: ContactPerson, isVoiceCall: Bool) {
        guard awaited == nil else { return }
        if let attempt = chatsBeingMade[person.userID] {
            attempt.isVoiceCall = isVoiceCall
            wait(for: attempt)
            return
        }
        run(Attempt(person: person, makesChat: false, isVoiceCall: isVoiceCall))
    }
    
    /// The person said yes: the chat is made, and they are invited.
    func createChat() {
        guard awaited == nil, case .asking(_, let person) = state else { return }
        run(Attempt(person: person, makesChat: true, isVoiceCall: true))
    }
    
    /// The person looked away, to another app or a locked phone: what was on its way starts nothing when they come back, an
    /// hour later perhaps. A question and an error stay, as they do nothing by themselves.
    func stop() {
        dropAwaited()
        if case .starting = state { state = .idle }
    }
    
    /// The person went to another half, tab or screen, or tapped Cancel. A chat that is being made is made.
    func leave() {
        dropAwaited()
        if case .idle = state { return }
        state = .idle
    }
    
    // MARK: - Private
    
    private func dropAwaited() {
        if let awaited, !awaited.makesChat {
            awaited.work?.cancel()
        }
        awaited = nil
    }
    
    private func run(_ attempt: Attempt) {
        if attempt.makesChat {
            chatsBeingMade[attempt.person.userID] = attempt
        }
        wait(for: attempt)
        attempt.work = Task { [weak self] in
            guard let chat = await self?.chat(for: attempt) else { return }
            await self?.finish(attempt, with: chat)
        }
    }
    
    private func wait(for attempt: Attempt) {
        awaited = attempt
        state = attempt.makesChat ? .starting : .idle
        guard !attempt.makesChat else { return }
        Task { [weak self, progressDelay] in
            try? await Task.sleep(for: progressDelay)
            guard let self, awaited === attempt else { return }
            state = .starting
        }
    }
    
    private func finish(_ attempt: Attempt, with chat: Chat) async {
        if attempt.makesChat {
            chatsBeingMade[attempt.person.userID] = nil
        }
        guard awaited === attempt else { return }
        guard case .room(let roomID) = chat else {
            awaited = nil
            state = switch chat {
            case .none(let user): .asking(user, attempt.person)
            case .failed: .failed
            case .nothing, .room: .idle
            }
            return
        }
        let end = await end(of: attempt, in: roomID)
        guard awaited === attempt else { return }
        awaited = nil
        state = .idle
        onEnd(end)
    }
    
    /// Whether a call in the chat rings the person: only when both are known to have joined it. This very person is asked about,
    /// as numbers can't tell who is there (an assistant may have stayed where they left). Anything else would ring nobody: they
    /// are still invited, they left, it is an invite of one's own, or it can't be told.
    static func rings(_ personID: String, in roomID: String, of clientProxy: ClientProxyProtocol) async -> Bool {
        guard case .joined(let room) = await clientProxy.roomForIdentifier(roomID),
              case .success(let member) = await room.getUpdatedMember(userID: personID) else { return false }
        return member.membership == .join
    }
    
    /// Whether the chat is called or opened. One just made is opened: they are only invited.
    private func end(of attempt: Attempt, in roomID: String) async -> ContactCallEnd {
        guard !attempt.makesChat, await Self.rings(attempt.person.userID, in: roomID, of: clientProxy) else {
            return .openChat(roomID: roomID)
        }
        return .call(roomID: roomID, isVoiceCall: attempt.isVoiceCall, person: attempt.person)
    }
    
    private func chat(for attempt: Attempt) async -> Chat {
        let person = attempt.person
        guard !attempt.makesChat else {
            return await makeChat(with: person)
        }
        if person.kind != .person, let store = userSession.agentsStore, let service = userSession.agentPlatformService {
            switch await OwnAgentDM.choose(for: person.userID, store: store, service: service,
                                           clientProxy: clientProxy, userIndicatorController: userIndicatorController) {
            case .own(.open(let roomID)): return .room(roomID)
            case .own(.nothing): return .nothing
            case .own(.lookupFailed), nil: return .failed
            case .unknown:
                // It may be the person's own: only a chat that is there opens.
                guard case .success(let roomID?) = clientProxy.directRoomOrPendingInviteForUserID(person.userID) else { return .failed }
                return .room(roomID)
            case .someoneElses: break
            }
        }
        switch clientProxy.directRoomOrPendingInviteForUserID(person.userID) {
        case .success(let roomID?):
            return .room(roomID)
        case .success(nil):
            // As on a profile: somebody whose identity can't be read counts as unknown.
            let isUnknown = if case .success(let identity) = await clientProxy.userIdentity(for: person.userID, fallBackToServer: false) {
                identity == nil
            } else {
                true
            }
            // As the row names them; only their ID leaves the phone.
            return .none(UserToInvite(user: UserProfile(userID: person.userID, displayName: person.name, avatarURL: person.avatarURL), isUnknown: isUnknown))
        case .failure:
            return .failed
        }
    }
    
    private func makeChat(with person: ContactPerson) async -> Chat {
        // One may have come since the question: from the person asked about, or made on another device.
        if case .success(let roomID?) = clientProxy.directRoomOrPendingInviteForUserID(person.userID) {
            return .room(roomID)
        }
        switch await clientProxy.createRoom(userSession.userHooks.userProfileScreenHook.update(.directRoom(userID: person.userID))) {
        case .success(let roomID):
            analytics.trackCreatedRoom(isDM: true, joinRule: .Invite)
            return .room(roomID)
        case .failure:
            return .failed
        }
    }
}
