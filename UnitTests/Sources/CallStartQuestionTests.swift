//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): a call started while the person is in another one asks first.
//

import Combine
@testable import Spiral
import SwiftUI
import Synchronization
import Testing

struct CallStartQuestionTests {
    private let person = PersonAsked()
    private let question: CallStartQuestion
    
    init() {
        question = CallStartQuestion(liveCallRoomIDs: { [person] in person.liveCalls },
                                     callKitChanges: Empty().eraseToAnyPublisher(),
                                     ask: { [person] in await person.ask($0, $1, $2) },
                                     takeAway: { [person] in person.takenAwayCount += 1 })
    }
    
    @Test("Nothing is asked in no call, nor for the call one is in or the one held", arguments: [[], ["!olena"], ["!team", "!olena"]])
    func noQuestion(liveCalls: [String]) {
        person.liveCalls = Set(liveCalls)
        question.start(in: "!olena", name: "Olena") { [person] in person.startedCount += 1 }
        #expect(person.startedCount == 1, "at once")
        #expect(person.asked.isEmpty)
    }
    
    @Test("Another call goes on until the person agrees", arguments: [true, false])
    func question(agrees: Bool) async throws {
        person.liveCalls = ["!team"]
        question.start(in: "!olena", name: "Olena Koval") { [person] in person.startedCount += 1 }
        try await waitFor { person.answer != nil }
        #expect(person.asked == ["End the current call?", "Calling Olena Koval ends the call you're in.", "End and call"])
        #expect(person.startedCount == 0)
        
        person.give(agrees)
        try await Task.sleep(for: .milliseconds(50))
        #expect(person.startedCount == (agrees ? 1 : 0))
    }
    
    @Test("One answered or one ended takes the question away; a yes in the same moment, or late, starts nothing", arguments: [["!team", "!taras"], []], [true, false])
    func callsChangeMeanwhile(liveCalls: [String], isYesFirst: Bool) async throws {
        person.liveCalls = ["!team"]
        question.start(in: "!olena", name: "Olena") { [person] in person.startedCount += 1 }
        try await waitFor { person.answer != nil }
        person.liveCalls = Set(liveCalls)
        if !isYesFirst { try await waitFor { person.takenAwayCount == 1 } }
        person.give(true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(person.startedCount == 0)
    }
    
    @Test("A change CallKit alone tells of is read too, and none is after the answer")
    func callKitChange() async throws {
        let changes = PassthroughSubject<Void, Never>()
        let calls = Mutex<Set<String>>(["!team"])
        let question = CallStartQuestion(liveCallRoomIDs: { calls.withLock { $0 } },
                                         callKitChanges: changes.eraseToAnyPublisher(),
                                         ask: { [person] in await person.ask($0, $1, $2) },
                                         takeAway: { [person] in person.takenAwayCount += 1 })
        question.start(in: "!olena", name: "Olena") { }
        try await waitFor { person.answer != nil }
        changes.send() // The same calls.
        try await Task.sleep(for: .milliseconds(50))
        #expect(person.takenAwayCount == 0)
        calls.withLock { $0 = [] }
        changes.send()
        try await waitFor { person.takenAwayCount == 1 }
        person.give(false)
        
        calls.withLock { $0 = ["!team"] }
        question.start(in: "!olena", name: "Olena") { }
        try await waitFor { person.answer != nil }
        person.give(false)
        try await Task.sleep(for: .milliseconds(50))
        calls.withLock { $0 = [] }
        changes.send()
        try await Task.sleep(for: .milliseconds(50))
        #expect(person.takenAwayCount == 1, "another question may be up by then")
    }
    
    @Test("On screen it is an alert over whatever is shown, taken away with the account, or with the call it is about", arguments: [true, false])
    func alert(isWithdrawn: Bool) async throws {
        let window = try UIWindow(windowScene: #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        let question = CallStartQuestion(window: { window }, liveCallRoomIDs: { [person] in person.liveCalls }, callKitChanges: Empty().eraseToAnyPublisher())
        person.liveCalls = ["!team"]
        
        question.start(in: "!olena", name: "Olena") { [person] in person.startedCount += 1 }
        try await waitFor { controller.presentedViewController is UIAlertController }
        let alert = try #require(controller.presentedViewController as? UIAlertController)
        #expect(alert.title == "End the current call?")
        #expect(alert.actions.map(\.title) == ["End and call", "Cancel"])
        
        if isWithdrawn { question.withdraw() } else { person.liveCalls = [] }
        try await waitFor { controller.presentedViewController == nil }
        #expect(person.startedCount == 0)
    }
    
    @Test("A call over before its question could show, as behind another alert or with the app away, leaves nothing to see")
    func alertThatCameTooLate() async throws {
        let window = try UIWindow(windowScene: #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        controller.present(UIAlertController(title: "Before it", message: nil, preferredStyle: .alert), animated: true)
        let question = CallStartQuestion(window: { window }, liveCallRoomIDs: { [person] in person.liveCalls }, callKitChanges: Empty().eraseToAnyPublisher())
        person.liveCalls = ["!team"]
        question.start(in: "!olena", name: "Olena") { [person] in person.startedCount += 1 }
        try await Task.sleep(for: .milliseconds(20))
        person.liveCalls = []
        try await Task.sleep(for: .milliseconds(800))
        #expect((controller.presentedViewController as? UIAlertController)?.title == "Before it")
        #expect(controller.presentedViewController?.presentedViewController == nil)
        #expect(person.startedCount == 0)
    }
    
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}

/// The person, and the calls they are in.
@Observable final class PersonAsked {
    var liveCalls = Set<String>()
    var startedCount = 0
    var takenAwayCount = 0
    private(set) var asked = [String]()
    private(set) var answer: CheckedContinuation<Bool, Never>?
    
    func ask(_ title: String, _ message: String, _ confirm: String) async -> Bool {
        asked = [title, message, confirm]
        return await withCheckedContinuation { answer = $0 }
    }
    
    func give(_ isAgreed: Bool) {
        answer.take()?.resume(returning: isAgreed)
    }
}
