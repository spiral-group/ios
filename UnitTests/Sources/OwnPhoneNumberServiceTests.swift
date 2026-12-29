//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088, ADR-0100): the account's own number, as the platform's answers tell of it.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct OwnPhoneNumberServiceTests {
    private let storage = TemporaryContactMatchFiles()
    private let platform = FakePhonePlatform()
    private static let shown = OwnPhoneNumber(display: "+380 ••••••• 67", isFindable: true, isConfirmedInTelegram: true)
    
    @Test
    func aNumberIsReadAndOnlyThatThereIsOneIsKept() async {
        let service = makeService()
        #expect(service.statePublisher.value == .unknown)
        
        #expect(await service.refresh())
        #expect(service.lastStatus != nil, "a round starts from it")
        #expect(service.statePublisher.value == .added(Self.shown, canLookUp: true))
        #expect(makeService().statePublisher.value == .added(nil, canLookUp: true), "the next launch draws its row at once, without a digit")
    }
    
    @Test
    func aChannelThisBuildDoesNotKnowIsNotNamed() async {
        platform.verifiedVia = "carrier-pigeon"
        let service = makeService()
        await service.refresh()
        #expect(service.statePublisher.value == .added(OwnPhoneNumber(display: "+380 ••••••• 67", isFindable: true, isConfirmedInTelegram: false), canLookUp: true))
    }
    
    @Test
    func withoutANumberItSaysWhetherOneIsToBeConfirmedAgain() async {
        platform.hasNumber = false
        let service = makeService()
        await service.refresh()
        #expect(service.statePublisher.value == .missing(isReconfirmNeeded: false))
        
        platform.isReconfirmNeeded = true
        await service.refresh()
        #expect(service.statePublisher.value == .missing(isReconfirmNeeded: true))
        #expect(makeService().statePublisher.value == .missing(isReconfirmNeeded: true))
        
        #expect(await service.remove(), "the person doesn't want it back")
        #expect(platform.requests.last == .removeNumber)
        #expect(service.statePublisher.value == .missing(isReconfirmNeeded: false))
    }
    
    @Test
    func aServerWithoutPhoneNumbersHidesTheFeatureAndKeepsTheMatches() async throws {
        let store = storeWithAMatch()
        platform.isAvailable = false
        let service = makeService(store)
        await service.refresh()
        #expect(service.statePublisher.value == .unavailable)
        #expect(try store.contacts().matches.count == 1, "it may be a pause")
        
        platform.statusAnswer = FakePhonePlatform.problem(403, "phone-not-for-this-account")
        #expect(await service.refresh())
        #expect(service.statePublisher.value == .unavailable)
        #expect(try store.contacts().matches.isEmpty, "this account may look nobody up")
    }
    
    /// A read that failed says nothing of the number.
    @Test(arguments: [SpiralPhoneLookupAnswer.noAnswer(mayHaveBeenSent: false), .http(status: 404, body: "not found"), .http(status: 503, body: "<html>"),
                      .http(status: 200, body: "{"), .http(status: 200, body: #"{"available":true}"#), .http(status: 401, body: "")])
    func aFailedReadChangesNothing(answer: SpiralPhoneLookupAnswer) async throws {
        let store = storeWithAMatch()
        let service = makeService(store)
        platform.statusAnswer = answer
        #expect(await !service.refresh())
        #expect(service.statePublisher.value == .unknown)
        
        platform.statusAnswer = nil
        await service.refresh()
        platform.statusAnswer = answer
        #expect(await !service.refresh())
        #expect(service.statePublisher.value == .added(Self.shown, canLookUp: true))
        #expect(try store.contacts().matches.count == 1)
    }
    
    @Test
    func aNumberTakenByAnotherAccountTakesTheMatches() async throws {
        let store = storeWithAMatch()
        let service = makeService(store)
        await service.refresh()
        #expect(try store.contacts().matches.count == 1)
        
        platform.hasNumber = false
        await service.refresh()
        #expect(try store.contacts().matches.isEmpty)
    }
    
    @Test
    func hidingIsWhatThePlatformSaysAfter() async {
        let service = makeService()
        await service.refresh()
        #expect(await service.setFindable(false))
        #expect(service.statePublisher.value == .added(OwnPhoneNumber(display: "+380 ••••••• 67", isFindable: false, isConfirmedInTelegram: true), canLookUp: true))
        
        // The change was made and its answer lost.
        platform.isFindable = true
        platform.changeAnswer = .noAnswer(mayHaveBeenSent: true)
        #expect(await !service.setFindable(true))
        #expect(service.statePublisher.value == .added(Self.shown, canLookUp: true))
        
        // The number went to another account.
        platform.hasNumber = false
        platform.changeAnswer = FakePhonePlatform.problem(404, "phone-not-found")
        #expect(await !service.setFindable(false))
        #expect(service.statePublisher.value == .missing(isReconfirmNeeded: false))
    }
    
    @Test
    func removingTheNumberTakesTheMatchesAndAFailureTakesNothing() async throws {
        let store = storeWithAMatch()
        let service = makeService(store)
        await service.refresh()
        platform.changeAnswer = .noAnswer(mayHaveBeenSent: false)
        #expect(await !service.remove())
        #expect(service.statePublisher.value == .added(Self.shown, canLookUp: true))
        #expect(try store.contacts().matches.count == 1)
        
        platform.changeAnswer = nil
        #expect(await service.remove())
        #expect(service.lastStatus == nil)
        #expect(service.statePublisher.value == .missing(isReconfirmNeeded: false))
        #expect(try store.contacts().matches.isEmpty)
        #expect(try store.contacts().isPrivacyNoteAccepted)
    }
    
    /// Two requests at once could answer in the other order, and a read begun before the removal bring the number back.
    @Test
    func requestsAreMadeOneAtATime() async {
        let service = makeService()
        var isAnswering = false
        platform.willAnswer = { _ in
            #expect(!isAnswering)
            isAnswering = true
            try? await Task.sleep(for: .milliseconds(20))
            isAnswering = false
        }
        async let read = service.refresh()
        async let removal = service.remove()
        async let secondRead = service.refresh()
        _ = await (read, removal, secondRead)
        #expect(platform.requests.count == 3)
        #expect(service.statePublisher.value == .missing(isReconfirmNeeded: false))
    }
    
    @Test
    func anAnswerAfterTheSignOutWritesNothing() async {
        let store = ContactMatchStore(userID: "@alice:spiral.md", files: storage.files)
        let service = makeService(store)
        platform.willAnswer = { _ in
            service.end()
            store.end(removing: true)
        }
        #expect(await !service.refresh())
        #expect(service.statePublisher.value == .unknown)
        #expect(storage.names.isEmpty)
    }
    
    // MARK: - Helpers
    
    private func makeService(_ store: ContactMatchStore? = nil) -> OwnPhoneNumberService {
        OwnPhoneNumberService(store: store ?? ContactMatchStore(userID: "@alice:spiral.md", files: storage.files)) { [platform] in await platform.answer(to: $0) }
    }
    
    private func storeWithAMatch() -> ContactMatchStore {
        let store = ContactMatchStore(userID: "@alice:spiral.md", files: storage.files)
        store.update {
            $0.matches = [ContactMatch(id: "1", contactID: "olena", number: "+380501234567", userID: "@olena:spiral.md")]
            $0.isPrivacyNoteAccepted = true
        }
        return store
    }
}
