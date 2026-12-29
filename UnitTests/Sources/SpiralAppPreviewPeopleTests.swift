//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, agreed with Android): whose people a preview shows, and what it says when it can't read them.
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct SpiralAppPreviewPeopleTests {
    private let me = RoomMemberProxyMock(with: .init(userID: "@me:spiral.md", displayName: "Me", membership: .join))
    private let anya = RoomMemberProxyMock(with: .init(userID: "@anya:spiral.md", displayName: "Anya", membership: .join))
    private let room = JoinedRoomProxyMock(.init(id: "!target:spiral.md", name: "Target"))
    private let roster = CurrentValueSubject<[RoomMemberProxyProtocol], Never>([])

    init() {
        room.ownUserID = "@me:spiral.md"
        room.membersPublisher = roster.asCurrentValuePublisher()
    }

    /// The app is told the room couldn't be read, which an empty list wouldn't say.
    @Test
    func aRoomThatCantBeReadIsUnavailableNotEmpty() async {
        let notJoined = session(SpiralAppPreviewPeople(mediaProvider: nil) { nil })
        #expect(await read(notJoined).contains("unavailable"))

        roster.send([me]) // Only the person in hand, and the rest can't be loaded.
        room.updateMembersClosure = { .failure(.sdkError(ClientProxyError.invalidMedia)) }
        let answer = await read(session(people()))
        #expect(answer.contains("unavailable"))
        #expect(!answer.contains("members"))
    }

    @Test
    func aLoadedRoomIsAnswered() async {
        room.updateMembersClosure = { [roster, me, anya] in
            await MainActor.run { roster.send([me, anya]) }
            return .success(())
        }
        let people = people()

        #expect(await userIDs(people) == ["@me:spiral.md", "@anya:spiral.md"])
        #expect(await userIDs(people) == ["@me:spiral.md", "@anya:spiral.md"])
        #expect(room.updateMembersCallsCount == 1, "the room is held, and its roster loads once")
    }

    @Test
    func aRoomOfOneIsARoomOfOne() async {
        roster.send([me])

        #expect(await userIDs(people()) == ["@me:spiral.md"])
    }

    /// Offline, with the roster kept on the phone.
    @Test
    func aStoredRosterIsAnsweredWhenTheServersCantBeRead() async {
        room.updateMembersClosure = { [roster, me, anya] in
            await MainActor.run { roster.send([me, anya]) }
            return .failure(.sdkError(ClientProxyError.invalidMedia))
        }

        #expect(await userIDs(people()) == ["@me:spiral.md", "@anya:spiral.md"])
    }

    @Test
    func aFailedReadIsAskedForAgain() async {
        var isJoined = false
        let people = SpiralAppPreviewPeople(mediaProvider: nil) { [room] in isJoined ? room : nil }
        #expect(await userIDs(people) == nil)

        isJoined = true
        roster.send([me, anya])
        #expect(await userIDs(people) == ["@me:spiral.md", "@anya:spiral.md"])
    }

    /// A slow roster is unavailable to the read that asked, and reaches the app once it lands, as anyone who joins does.
    @Test
    func theRoomsPeopleReachThePreviewAsTheyChange() async throws {
        let (landed, land) = AsyncStream<Void>.makeStream()
        room.updateMembersClosure = { [roster, me, anya] in
            for await _ in landed { break }
            await MainActor.run { roster.send([me, anya]) }
            return .success(())
        }
        let session = session(people(loadTimeout: .milliseconds(50)))
        var pushed: [[String]] = []
        let cancellable = session.membersPublisher.sink { pushed.append(Self.userIDs($0)) }
        defer { cancellable.cancel() }

        #expect(await read(session).contains("unavailable"))
        #expect(pushed.isEmpty)
        land.yield()
        try await waitUntil { pushed.last == ["@me:spiral.md", "@anya:spiral.md"] }

        roster.send([me])
        try await waitUntil { pushed.last == ["@me:spiral.md"] }
    }

    /// The roster turns out to be the one in hand, so nobody «changed»: an app that took the failed answer for an empty
    /// room still hears who is there, once.
    @Test
    func peopleWhoLoadAfterAFailedAnswerArePublishedOnce() async throws {
        roster.send([me])
        let (landed, land) = AsyncStream<Void>.makeStream()
        room.updateMembersClosure = {
            for await _ in landed { break }
            return .success(())
        }
        let session = session(people(loadTimeout: .milliseconds(50)))
        var pushed: [[String]] = []
        let cancellable = session.membersPublisher.sink { pushed.append(Self.userIDs($0)) }
        defer { cancellable.cancel() }

        #expect(await read(session).contains("unavailable"))
        land.yield()
        try await waitUntil { pushed == [["@me:spiral.md"]] }

        #expect(await !read(session).contains("unavailable"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(pushed.count == 1)
    }

    // MARK: - Helpers

    private func people(loadTimeout: Duration = .seconds(2)) -> SpiralAppPreviewPeople {
        SpiralAppPreviewPeople(mediaProvider: nil, loadTimeout: loadTimeout) { [room] in room }
    }

    private func session(_ people: SpiralAppPreviewPeople) -> SpiralAppPreviewSession {
        SpiralAppPreviewSession(userID: "@me:spiral.md", people: people)
    }

    private func read(_ session: SpiralAppPreviewSession) async -> String {
        await session.answer(method: "members.basic.read", args: Data(), activation: .touched())
    }

    /// Nil for people that can't be read.
    private func userIDs(_ people: SpiralAppPreviewPeople) async -> [String]? {
        await (try? people.members()).map(Self.userIDs)
    }

    private static func userIDs(_ payload: [String: Any]) -> [String] {
        (payload["members"] as? [[String: Any]])?.compactMap { $0["userId"] as? String } ?? []
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}
