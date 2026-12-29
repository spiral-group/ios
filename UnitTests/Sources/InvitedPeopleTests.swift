//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): who came by a link without a limit, a page at a time.
//

import Foundation
@testable import Spiral
import SwiftUI
import Synchronization
import Testing

@MainActor
struct InvitedPeopleTests {
    private let service = AgentPlatformServiceMock()
    private let clientProxy = ClientProxyMock(.init(userID: "@emmm:spiral.md"))
    
    init() {
        clientProxy.profileForClosure = { .success(UserProfile(userID: $0, displayName: "Name of \($0)")) }
    }
    
    @Test("Pages add to the end in the server's order, somebody who is there already isn't added again, and the last page ends it")
    func pages() async throws {
        answer([nil: page(["c", "b"], total: 4, next: "1"), "1": page(["b", "a", "z"], total: 5, next: nil)])
        let people = makePeople()
        #expect(people.statePublisher.value.isWaiting)
        
        people.loadMore()
        try await settle(people)
        #expect(ids(people) == ["c", "b"])
        #expect(people.statePublisher.value.total == 4)
        #expect(people.statePublisher.value.hasMore)
        
        people.loadMore()
        try await settle(people)
        #expect(ids(people) == ["c", "b", "a", "z"])
        #expect(people.statePublisher.value.total == 4, "at the end the list is the count, whatever the server counted")
        #expect(!people.statePublisher.value.hasMore)
        
        people.loadMore()
        try await settle(people)
        #expect(askedCursors == [nil, "1"], "nothing is asked after the end")
    }
    
    @Test("Somebody who joins between two pages counts until the last one lands, which hasn't got them")
    func somebodyJoinsBetweenPages() async throws {
        answer([nil: page(["d", "c"], total: 4, next: "1"), "1": page(["b"], total: 5, next: "2"), "2": page(["a"], total: 5, next: nil)])
        let people = makePeople()
        var totals = [Int]()
        for _ in 0..<3 {
            people.loadMore()
            try await settle(people)
            totals.append(people.statePublisher.value.total)
        }
        #expect(totals == [4, 5, 4])
        #expect(ids(people) == ["d", "c", "b", "a"])
    }
    
    @Test("One page is asked for at a time")
    func onePageAtATime() async throws {
        let read = HeldRead(answer: .success(page(["a"], total: 2, next: "1")))
        service.fetchInviteJoinedPageAfterClosure = { _ in await read.answer() }
        let people = makePeople()
        
        people.loadMore()
        people.loadMore()
        await read.waitUntilAsked()
        people.loadMore()
        #expect(people.statePublisher.value.isLoading)
        read.release()
        try await settle(people)
        
        #expect(askedCursors == [nil])
        #expect(ids(people) == ["a"])
    }
    
    @Test("A failed page keeps who is shown and the count; scrolling doesn't ask again, Retry asks for the same page")
    func failedPage() async throws {
        answer([nil: page(["b"], total: 2, next: "1")])
        let people = makePeople()
        people.loadMore()
        try await settle(people)
        
        people.loadMore()
        try await settle(people)
        #expect(people.statePublisher.value.hasFailed)
        #expect(ids(people) == ["b"])
        #expect(people.statePublisher.value.total == 2)
        #expect(people.statePublisher.value.hasMore)
        
        people.appeared("@b:spiral.md")
        #expect(!people.statePublisher.value.isLoading)
        
        answer(["1": page(["a"], total: 2, next: nil)])
        people.loadMore()
        #expect(people.statePublisher.value.hasFailed, "Retry keeps its place while it works")
        #expect(people.statePublisher.value.isLoading)
        try await settle(people)
        #expect(ids(people) == ["b", "a"])
        #expect(!people.statePublisher.value.hasFailed)
        #expect(askedCursors == [nil, "1", "1"])
    }
    
    @Test("A first page that fails isn't nobody")
    func failedFirstPage() async throws {
        answer([:])
        let people = makePeople()
        people.loadMore()
        try await settle(people)
        #expect(!people.statePublisher.value.isRead)
        #expect(!people.statePublisher.value.isWaiting)
        #expect(people.statePublisher.value.hasFailed)
    }
    
    @Test("A page of people who are there already is followed by the next one; pages that lead back to themselves fail")
    func pagesWithNobodyNew() async throws {
        answer([nil: page(["a"], total: 2, next: "1"), "1": page(["a"], total: 2, next: "2"), "2": page(["b"], total: 2, next: nil)])
        let people = makePeople()
        people.loadMore()
        try await settle(people)
        people.loadMore()
        try await settle(people)
        #expect(ids(people) == ["a", "b"])
        #expect(askedCursors == [nil, "1", "2"])
        
        answer([nil: page(["a"], total: 2, next: "1"), "1": page(["a"], total: 2, next: "2"), "2": page(["a"], total: 2, next: "1")])
        let circle = makePeople()
        circle.loadMore()
        try await settle(circle)
        circle.loadMore()
        try await settle(circle)
        #expect(circle.statePublisher.value.hasFailed)
    }
    
    @Test("The next page is asked for by a row near the end only")
    func nextPageNearTheEnd() async throws {
        answer([nil: page((0..<30).map(String.init), total: 31, next: "1"), "1": page(["last"], total: 31, next: nil)])
        let people = makePeople()
        people.loadMore()
        try await settle(people)
        
        people.appeared("@19:spiral.md")
        #expect(!people.statePublisher.value.isLoading)
        people.appeared("@20:spiral.md")
        #expect(people.statePublisher.value.isLoading)
        try await settle(people)
        #expect(ids(people).last == "last")
    }
    
    @Test("Names are read for who is seen, four at once and each once; a name that comes moves nobody, a failed one is asked again")
    func profiles() async throws {
        let homeserver = Homeserver()
        clientProxy.profileForClosure = { await homeserver.profile($0) }
        answer([nil: page((0..<30).map(String.init), total: 30, next: nil)])
        let people = makePeople()
        people.loadMore()
        try await settle(people)
        #expect(clientProxy.profileForCallsCount == 0, "nobody is seen yet")
        
        let seen = (0..<12).map { "@\($0):spiral.md" }
        people.showFaces(seen)
        people.showFaces(seen)
        try await waitFor { homeserver.asked.withLock { $0.count } == 4 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(homeserver.asked.withLock { $0 }.sorted() == seen.prefix(4).sorted(), "the first of those in sight first")
        
        homeserver.open()
        try await waitFor { people.statePublisher.value.people.prefix(12).count { $0.name != nil } == 11 }
        #expect(homeserver.most.withLock { $0 } == 4)
        #expect(homeserver.asked.withLock { $0 }.sorted() == seen.sorted())
        #expect(ids(people) == (0..<30).map(String.init))
        #expect(people.statePublisher.value.people[Homeserver.failing].title == "@7")
        
        people.appeared("@7:spiral.md")
        try await waitFor { homeserver.asked.withLock { $0.count } == 13 }
        #expect(homeserver.asked.withLock { $0.last } == "@7:spiral.md")
    }
    
    @Test("Names that failed before a page did are read once more when Retry brings it, for whoever is on the screen, faces too")
    func namesAfterAFailure() async throws {
        let homeserver = Homeserver()
        homeserver.open()
        homeserver.isDown.withLock { $0 = true }
        clientProxy.profileForClosure = { await homeserver.profile($0) }
        answer([nil: page(["face", "row", "gone"], total: 4, next: "1")])
        let people = makePeople()
        people.loadMore()
        try await settle(people)
        people.showFaces(["@face:spiral.md"])
        people.appeared("@row:spiral.md")
        people.appeared("@gone:spiral.md")
        people.disappeared("@gone:spiral.md")
        try await waitFor { homeserver.asked.withLock { $0.count } == 3 && people.statePublisher.value.hasFailed }
        try await Task.sleep(for: .milliseconds(50))
        #expect(homeserver.asked.withLock { $0.count } == 3, "a failure alone asks nobody again")
        
        homeserver.isDown.withLock { $0 = false }
        answer(["1": page(["last"], total: 4, next: nil)])
        people.loadMore()
        try await waitFor { people.statePublisher.value.people.count { $0.name != nil } == 2 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(homeserver.asked.withLock { $0.suffix(2).sorted() } == ["@face:spiral.md", "@row:spiral.md"])
        #expect(homeserver.asked.withLock { $0.count } == 5)
    }
    
    @Test("A name still out while Retry works gets its other try when it fails, one only")
    func aNameThatFailsAfterRetryWorked() async throws {
        let homeserver = Homeserver()
        homeserver.isDown.withLock { $0 = true }
        clientProxy.profileForClosure = { await homeserver.profile($0) }
        answer([nil: page(["a"], total: 2, next: "1")])
        let people = makePeople()
        people.loadMore()
        try await settle(people)
        people.appeared("@a:spiral.md")
        try await waitFor { homeserver.asked.withLock { $0.count } == 1 && people.statePublisher.value.hasFailed }
        
        answer(["1": page(["b"], total: 2, next: nil)])
        people.loadMore()
        try await settle(people)
        homeserver.open()
        try await waitFor { homeserver.asked.withLock { $0.count } == 2 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(homeserver.asked.withLock { $0 } == ["@a:spiral.md", "@a:spiral.md"])
    }
    
    // MARK: - The day
    
    @Test("Today and yesterday by the phone's calendar day, then the day and month, the year only of another one", arguments: [
        ("2026-12-26T21:59:00Z", "Сьогодні", "Today"), // 23:59 in Kyiv
        ("2026-12-25T22:00:00Z", "Сьогодні", "Today"), // 00:00 in Kyiv
        ("2026-12-27T10:00:00Z", "Сьогодні", "Today"), // a server's clock ahead
        ("2026-12-25T21:59:00Z", "Учора", "Yesterday"), // 23:59 in Kyiv
        ("2026-12-24T22:00:00Z", "Учора", "Yesterday"),
        ("2026-12-24T21:59:00Z", "24 грудня", "24 December"),
        ("2026-01-01T10:00:00Z", "1 січня", "1 January"),
        ("2025-12-31T21:59:00Z", "31 грудня 2025\u{202F}р.", "31 December 2025")
    ])
    func day(joined: String, uk: String, en: String) throws {
        let person = try InvitedPerson(profile: .init(userID: "@a:spiral.md"), joinedAt: Date(joined, strategy: .iso8601))
        let now = try Date("2026-12-26T08:00:00Z", strategy: .iso8601)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Kyiv"))
        #expect(person.day(now: now, calendar: calendar, locale: Locale(identifier: "uk_UA")) == uk)
        #expect(person.day(now: now, calendar: calendar, locale: Locale(identifier: "en_GB")) == en)
    }
    
    @Test("The day turns where the phone is")
    func dayInAnotherTimeZone() throws {
        let person = try InvitedPerson(profile: .init(userID: "@a:spiral.md"), joinedAt: Date("2026-12-25T22:30:00Z", strategy: .iso8601))
        let now = try Date("2026-12-26T08:00:00Z", strategy: .iso8601)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        #expect(person.day(now: now, calendar: calendar, locale: Locale(identifier: "en_GB")) == "Yesterday")
    }
    
    // MARK: - Lifetime
    
    @Test("The list goes with its screens while a page and a name are out")
    func release() async throws {
        let nextPage = HeldRead(answer: .success(page(["b"], total: 2, next: nil)))
        let firstPage = page(["a"], total: 2, next: "1")
        service.fetchInviteJoinedPageAfterClosure = { $0 == nil ? .success(firstPage) : await nextPage.answer() }
        service.fetchMyInviteReturnValue = try .success(MyInvite(link: #require(SpiralInviteLink(token: "Qz8Hf72Kd91")), maxUses: 10, used: 1, expiresAt: nil, isUnlimited: true))
        service.fetchInvitedByReturnValue = .success(nil)
        let homeserver = Homeserver()
        clientProxy.profileForClosure = { $0 == "@a:spiral.md" ? await homeserver.profile($0) : .success(UserProfile(userID: $0)) }
        let userSession = UserSessionMock(.init(clientProxy: clientProxy))
        userSession.agentPlatformService = service
        
        var inviteScreen: InvitePeopleScreenViewModel? = InvitePeopleScreenViewModel(userSession: userSession, userIndicatorController: UserIndicatorControllerMock())
        weak var people: InvitedPeople?
        var listScreen: InvitedPeopleScreenViewModel?
        let given = inviteScreen?.actionsPublisher.sink { action in
            guard case .showEveryone(let list) = action else { return }
            people = list
            listScreen = InvitedPeopleScreenViewModel(people: list, mediaProvider: nil)
        }
        try await waitFor { inviteScreen?.context.viewState.everyone?.isRead == true && inviteScreen?.context.viewState.isLoading == false }
        inviteScreen?.context.send(viewAction: .showEveryone)
        listScreen?.context.send(viewAction: .appeared(userID: "@a:spiral.md"))
        await nextPage.waitUntilAsked()
        try await waitFor { homeserver.asked.withLock { $0.count } == 1 }
        #expect(people != nil)
        
        inviteScreen = nil
        #expect(people != nil, "the page of everyone still shows it")
        listScreen = nil
        given?.cancel()
        try await waitFor { people == nil }
        nextPage.release()
        homeserver.open()
    }
    
    // MARK: - The page of everyone
    
    @Test("The page shows the list it is given, asks for its next page and opens a profile")
    func screen() async throws {
        answer([nil: page(["b"], total: 2, next: "1"), "1": page(["a"], total: 2, next: nil)])
        let people = makePeople()
        people.loadMore()
        try await settle(people)
        let viewModel = InvitedPeopleScreenViewModel(people: people, mediaProvider: nil)
        #expect(viewModel.context.viewState.everyone.people.map(\.id) == ["@b:spiral.md"])
        
        viewModel.context.send(viewAction: .appeared(userID: "@b:spiral.md"))
        try await waitFor { viewModel.context.viewState.everyone.people.map(\.id) == ["@b:spiral.md", "@a:spiral.md"] }
        try await waitFor { viewModel.context.viewState.everyone.people[0].name != nil }
        
        let opened = deferFulfillment(viewModel.actionsPublisher) { $0 == .openProfile(userID: "@a:spiral.md") }
        viewModel.context.send(viewAction: .openProfile(userID: "@a:spiral.md"))
        try await opened.fulfill()
    }
    
    // MARK: - Private
    
    private func makePeople() -> InvitedPeople {
        InvitedPeople(service: service, clientProxy: clientProxy)
    }
    
    private nonisolated func page(_ names: [String], total: Int, next: String?) -> InviteJoinedPage {
        .init(joined: names.map { .init(userID: "@\($0):spiral.md", joinedAt: .now) }, total: total, nextCursor: next)
    }
    
    /// Any other page fails.
    private func answer(_ pages: [String?: InviteJoinedPage]) {
        service.fetchInviteJoinedPageAfterClosure = { cursor in
            pages[cursor].map { .success($0) } ?? .failure(.serverError(status: 500))
        }
    }
    
    private var askedCursors: [String?] {
        service.fetchInviteJoinedPageAfterReceivedInvocations
    }
    
    private func ids(_ people: InvitedPeople) -> [String] {
        people.statePublisher.value.people.map { String($0.id.dropFirst().prefix { $0 != ":" }) }
    }
    
    private func settle(_ people: InvitedPeople) async throws {
        try await waitFor { !people.statePublisher.value.isLoading }
    }
    
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for the expected state")
    }
}

/// The end of the page of everyone: either the page on its way or the way to ask for it again, for VoiceOver as for the eye.
@MainActor
@Suite(AccessibilityTree())
struct InvitedPeopleNextPageAccessibilityTests {
    @Test
    func oneOfTheTwo() async throws {
        let read = HeldRead<InviteJoinedPage>(answer: .failure(.serverError(status: 500)))
        let service = AgentPlatformServiceMock()
        service.fetchInviteJoinedPageAfterClosure = { cursor in
            if cursor != nil { return await read.answer() }
            return await InvitedPeopleFixture.page(nil, count: 128, pageSize: 5, failsFrom: .max, waitsFrom: .max)
        }
        let clientProxy = ClientProxyMock(.init(userID: "@emmm:spiral.md"))
        clientProxy.profileForClosure = { .success(InvitedPeopleFixture.profile($0)) }
        let people = InvitedPeople(service: service, clientProxy: clientProxy)
        people.loadMore()
        let viewModel = InvitedPeopleScreen_Previews.makeViewModel(people)
        let host = UIHostingController(rootView: ElementNavigationStack { InvitedPeopleScreen(context: viewModel.context) })
        // Only a window in a scene fills a list's rows.
        let window = try UIWindow(windowScene: #require(UIApplication.shared.connectedScenes.first { $0 is UIWindowScene } as? UIWindowScene))
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 900)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        defer { window.isHidden = true }
        
        await read.waitUntilAsked()
        // The list draws when it draws: a busy Mac takes its time.
        for _ in 0..<500 where !Self.hasSpinner(host.view) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(Self.hasSpinner(host.view))
        let loading = Self.read(host.view).compactMap(\.accessibilityLabel)
        #expect(loading.contains(L10n.commonLoading) && !loading.contains(L10n.actionRetry), "\(loading)")
        
        read.release()
        for _ in 0..<300 where !people.statePublisher.value.hasFailed {
            try await Task.sleep(for: .milliseconds(10))
        }
        for _ in 0..<500 where Self.hasSpinner(host.view) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let failed = Self.read(host.view).compactMap(\.accessibilityLabel)
        #expect(failed.contains(L10n.actionRetry) && !failed.contains(L10n.commonLoading), "\(failed)")
        // The system's spinner is a view of its own: one that is only see-through stays there for VoiceOver.
        #expect(!Self.hasSpinner(host.view))
    }
    
    private static func hasSpinner(_ view: UIView) -> Bool {
        AccessibilityElements.all(in: view).contains { $0 is UIActivityIndicatorView }
    }
    
    /// What VoiceOver stops at: nothing hidden from it, and not the views a container's elements stand for.
    private static func read(_ object: NSObject) -> [NSObject] {
        if object.accessibilityElementsHidden { return [] }
        if object.isAccessibilityElement { return [object] }
        let count = object.accessibilityElementCount()
        if count != NSNotFound, count > 0 {
            return (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }.flatMap(read)
        }
        return ((object as? UIView)?.subviews ?? []).filter { !$0.isHidden }.flatMap(read)
    }
}

/// Holds every answer until it opens, and knows how many were out at once.
private final class Homeserver: Sendable {
    static let failing = 7
    
    let asked = Mutex<[String]>([])
    let most = Mutex(0)
    private let out = Mutex(0)
    private let isOpen = Mutex(false)
    /// Nobody's name can be read.
    let isDown = Mutex(false)
    
    func open() {
        isOpen.withLock { $0 = true }
    }
    
    func profile(_ userID: String) async -> Result<UserProfile, ClientProxyError> {
        asked.withLock { $0.append(userID) }
        let isDown = isDown.withLock { $0 }
        let count = out.withLock { $0 += 1; return $0 }
        most.withLock { $0 = max($0, count) }
        while !isOpen.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(5))
        out.withLock { $0 -= 1 }
        return isDown || userID == "@\(Self.failing):spiral.md" ? .failure(.sdkError(ClientProxyMockError.generic)) : .success(UserProfile(userID: userID, displayName: "Somebody"))
    }
}
