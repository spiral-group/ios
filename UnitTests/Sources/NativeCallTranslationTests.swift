//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import MatrixRustSDK
@testable import Spiral
import Testing

// AGENT-PLATFORM (Brief 0085, question 403): the app's part of the call's translation — the capsule's queue and what a tap
// on its events does, and the languages the lists suggest. The rest is Rust's (`SpiralCallTranslationVectorsTests`).

struct NativeCallTranslationTests {
    // MARK: - The capsule

    @Test
    func theQueueShowsOneEventAtATimeInOrderWithoutRepeats() {
        var queue = NativeCallCapsuleQueue()
        let tool = SpiralCapsuleEvent.toolSwitchedOn(language: "uk")
        let listen = SpiralCapsuleEvent.available(language: "uk", producer: "@a:x", owner: nil)
        let shown = [queue.enqueue(tool), queue.enqueue(listen), queue.enqueue(tool), queue.enqueue(listen)]
        #expect(shown == [true, false, false, false])
        #expect(queue.current == tool)
        #expect(queue.pending == [listen])

        queue.advance()
        #expect(queue.current == listen)
        queue.advance()
        #expect(queue.current == nil)
    }

    @Test
    func aStaleEventIsDroppedFromTheQueue() {
        var queue = NativeCallCapsuleQueue()
        let listen = SpiralCapsuleEvent.available(language: "uk", producer: "@a:x", owner: nil)
        queue.enqueue(.toolSwitchedOn(language: "uk"))
        queue.enqueue(listen)
        queue.drop { $0 == listen }
        #expect(queue.pending.isEmpty)
        queue.drop { _ in true }
        #expect(queue.current == nil)
    }

    /// What a tap on the capsule does, and whose avatar it shows: the app's, over Rust's event.
    @Test
    func theCapsulesEventNamesItsActionAndItsAgent() {
        let mine = "@assistant-me:example.org"
        let theirs = "@assistant-mira:example.org"
        let cases: [(event: SpiralCapsuleEvent, action: SpiralCapsuleEvent.Action?, agent: String?)] = [
            (.available(language: "uk", producer: theirs, owner: nil), .listen(language: "uk"), theirs),
            (.stopped(language: "uk", producer: theirs, owner: nil, reason: .limit), .continueTranslation(language: "uk"), theirs),
            (.ownTranslating(language: "uk", speakers: ["@john:example.org"]), nil, mine),
            (.translatingYou(language: "uk", producer: theirs, owner: nil, isConfirmation: false), .changeSpokenLanguage, theirs),
            (.translatingYou(language: "uk", producer: theirs, owner: nil, isConfirmation: true), nil, theirs)
        ]
        for item in cases {
            #expect(item.event.action == item.action, "\(item.event)")
            #expect(item.event.agent(ownAgent: mine) == item.agent, "\(item.event)")
        }
    }

    // MARK: - Every language list's suggestions (operator, 2026-11-12)

    /// The call's language pages: the free languages, or my own for the neighbour, aren't suggested again.
    @Test
    func theCallsLanguagePagesSuggestWithoutTheirExclusions() {
        let catalog: [SpiralCatalogLanguage] = ["en", "uk", "ru", "de"].map { .init(code: $0, displayName: $0) }
        #expect(NativeCallLanguagePage.suggested(selected: "uk", catalog: catalog, excluding: ["en"], preferred: ["en-US", "ru-RU"], keyboards: ["de-DE"])
            == ["uk", "ru", "de"])
        #expect(NativeCallLanguagePage.suggested(selected: nil, catalog: catalog, excluding: ["uk"], preferred: ["uk-UA", "en-US"], keyboards: [])
            == ["en"])
    }

    /// The chat tool's list: the suggestions without a search, none with one.
    @Test
    func theChatToolsListSuggestsUntilASearch() {
        let languages = ["en", "uk", "de"]
        #expect(CallTranslationLanguageList.suggested(selected: "de", languages: languages, query: "", preferred: ["uk-UA"], keyboards: ["en-US"])
            == ["de", "uk", "en"])
        #expect(CallTranslationLanguageList.suggested(selected: "de", languages: languages, query: "укр", preferred: ["uk-UA"], keyboards: []).isEmpty)
    }
}
