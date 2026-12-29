//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, agreed with Android): the people a preview shows.
//

import Combine
import Foundation

/// The people of the room a previewed post will land in, as the post itself will read them. A room that can't be read
/// is an error, not an empty list. A post that reads with `useRoomMembers` still starts from an empty one, as the SDK
/// catches the error, so people who load after such an answer are published in `changes`.
@MainActor
final class SpiralAppPreviewPeople {
    struct RoomUnread: Error { }

    private let mediaProvider: MediaProviderProtocol?
    private let loadTimeout: Duration
    private let findRoom: () async -> JoinedRoomProxyProtocol?

    /// The landing room, once found. Held, so its roster loads once and its changes arrive.
    private let roomSubject = CurrentValueSubject<JoinedRoomProxyProtocol?, Never>(nil)
    /// One at a time; a failed one is forgotten, so the next read asks again.
    private var load: Task<Void, Never>?
    /// The whole roster is known to be in hand.
    private var isLoaded = false
    /// A read was answered with an error since, and the app may hold an empty list.
    private var owesPeople = false
    private let lateSubject = PassthroughSubject<[String: Any], Never>()

    /// - Parameter loadTimeout: how long a read waits for the room. A slower load still lands, and `changes` tells.
    init(mediaProvider: MediaProviderProtocol?, loadTimeout: Duration = .seconds(2), findRoom: @escaping () async -> JoinedRoomProxyProtocol?) {
        self.mediaProvider = mediaProvider
        self.loadTimeout = loadTimeout
        self.findRoom = findRoom
    }

    /// What `members.basic.read` answers.
    func members() async throws -> [String: Any] {
        let load = load ?? startLoad()
        try? await ExpiringTaskRunner { await load.value }.run(timeout: loadTimeout)
        guard let room = roomSubject.value, isLoaded || hasOthers(in: room) else {
            owesPeople = true
            throw RoomUnread()
        }
        return await payload(of: room)
    }

    /// The same, each time the room's people change after the first read, and once when they load after a failed answer.
    var changes: AnyPublisher<[String: Any], Never> {
        roomSubject
            .compactMap(\.self)
            .map { [mediaProvider] in SpiralAppPostSession.peopleChanges(in: $0, mediaProvider: mediaProvider) }
            .switchToLatest()
            .merge(with: lateSubject)
            .eraseToAnyPublisher()
    }

    // MARK: - Private

    private func startLoad() -> Task<Void, Never> {
        let task = Task {
            isLoaded = await loadRoom()
            if isLoaded { publishOwedPeople() } else { load = nil }
        }
        load = task
        return task
    }

    private func publishOwedPeople() {
        guard owesPeople, let room = roomSubject.value else { return }
        owesPeople = false
        Task { await lateSubject.send(payload(of: room)) }
    }

    private func payload(of room: JoinedRoomProxyProtocol) async -> [String: Any] {
        await SpiralAppPostSession.membersPayload(room.membersPublisher.value, ownUserID: room.ownUserID, mediaProvider: mediaProvider)
    }

    private func loadRoom() async -> Bool {
        if roomSubject.value == nil, let room = await findRoom() {
            room.subscribeToRoomInfoUpdates() // A room no screen has opened hears of joins and leaves only then.
            roomSubject.send(room)
        }
        guard let room = roomSubject.value else { return false }
        guard !hasOthers(in: room) else { return true }
        if case .success = await room.updateMembers() { return true }
        return hasOthers(in: room) // Its stored roster, when the server's couldn't be read.
    }

    /// Whether the roster in hand has more than the person: one of only them may not have loaded yet.
    private func hasOthers(in room: JoinedRoomProxyProtocol) -> Bool {
        SpiralAppPostSession.people(in: room.membersPublisher.value, ownUserID: room.ownUserID).count > 1
    }
}
