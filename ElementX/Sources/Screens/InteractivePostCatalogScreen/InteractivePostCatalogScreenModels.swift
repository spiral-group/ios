//
// Copyright 2025 Element Creations Ltd.
// Modified 2026 by the Spiral authors.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//
// AGENT-PLATFORM (Brief 0066, § 5.56, question 412 concept G): what «+ → Interactive post»
// opens. A light catalogue of stills with search and sections, a post page where a post
// is tried before it is sent, and yours: a new post described in words or one from before,
// each a generation thread in your DM with the agent, and the thread is the record.
//

import MatrixRustSDK
import SFSafeSymbols
import SwiftUI

/// What the catalogue knows of the viewer's agents (decision 129): the
/// assistant's paths show only for `.available`, and the other three say
/// different things under a template that has to be filled in.
nonisolated enum InteractivePostCatalogAssistant: Equatable {
    case available
    /// None, and none on the way: create one.
    case none
    /// None yet: a fresh account's agent is still being provisioned.
    case settingUp
    /// The agents couldn't be read — never reported as "none".
    case unknown
}

/// One of your earlier interactive posts: a generation thread in the DM.
struct InteractivePostThreadItem: Identifiable, Equatable {
    /// The thread's root event id.
    let id: String
    let dmRoomID: String
    /// The room it was made for, as the root says it.
    let madeForRoomName: String
    let lastActivity: Date
    /// The newest draft's title, when the thread's last word is a draft.
    let title: String?
    /// What the thread said last, otherwise.
    let lastMessage: String?
    let replies: UInt
}

enum InteractivePostCatalogScreenViewModelAction {
    /// A thread with the agent, opening with these words when there are any.
    case startNew(description: String?)
    case openThread(InteractivePostThreadItem)
    case publishTemplate(SpiralCatalogItem)
    case changeTemplate(SpiralCatalogItem)
    /// The Agents tab, where the person's agent is or will be (question 412).
    case showAgents
    /// The agents couldn't be read: read them again, with the catalogue left open.
    case retryAgents
    /// The post page, pushed over the catalogue.
    case showPost
    /// Yours, pushed over the catalogue.
    case showYours
    case cancel
}

/// The screens the one running post can show on. Named rather than counted: SwiftUI may
/// report an appearance twice, and a count that drifts keeps a web view running for ever.
enum InteractivePostCatalogScreenID: Hashable {
    case catalogue
    case post
    case yours
}

/// How reading a list went. A failure is never an empty list.
enum InteractivePostCatalogLoad: Equatable {
    case loading
    case loaded
    case failed
    /// `index.json` is in a format newer than this build (decision 96).
    case needsNewerApp
}

/// What the post page offers under a post (question 412, concept A1).
enum InteractivePostCatalogChoiceAction: Equatable {
    /// A plain template: Send. Changing it first needs an agent.
    case publish(canChange: Bool)
    /// A template that is only a shape until the agent fills it.
    case fillIn(ask: String)
    /// The same, for someone with no agent: the way to one.
    case createAgent
    /// The same, while the agent is still being set up: the way to one, waiting.
    case agentSettingUp
    /// The same, when the agents couldn't be read: never "create one" (decision 129).
    case agentUnknown
}

/// One line on a post's page: who it is for, or how it plays (question 412).
struct InteractivePostCatalogFact: Equatable, Identifiable {
    let id: String
    let symbol: SFSymbol
    let text: String

    /// A template's facts as the page shows them: who it is for, then how it plays. Rust picks them,
    /// orders them and keeps at most three; a catalogue packed before them has none. The ids are the
    /// ones the page had before (`players`, then each trait's name), so its identifiers stay put.
    static func facts(of template: SpiralCatalogItem) -> [InteractivePostCatalogFact] {
        template.facts.map(fact)
    }

    private static func fact(_ fact: SpiralCatalogFact) -> InteractivePostCatalogFact {
        let (id, symbol, text): (String, SFSymbol, String) = switch fact {
        case .playersSolo: ("players", .person, UntranslatedL10n.screenInteractiveCatalogFactPlayersSolo)
        case .playersTwo: ("players", .person2, UntranslatedL10n.screenInteractiveCatalogFactPlayersTwo)
        case .playersGroup: ("players", .person3, UntranslatedL10n.screenInteractiveCatalogFactPlayersGroup)
        case .sealed: ("sealed", .eyeSlash, UntranslatedL10n.screenInteractiveCatalogFactSealed)
        case .sealedTwo: ("sealed", .eyeSlash, UntranslatedL10n.screenInteractiveCatalogFactSealedTwo)
        case .secret: ("secret", .lock, UntranslatedL10n.screenInteractiveCatalogFactSecret)
        case .turns: ("turns", .arrowLeftArrowRight, UntranslatedL10n.screenInteractiveCatalogFactTurns)
        case .live: ("live", .dotRadiowavesLeftAndRight, UntranslatedL10n.screenInteractiveCatalogFactLive)
        case .sameForAll: ("sameForAll", .equalCircle, UntranslatedL10n.screenInteractiveCatalogFactSameForAll)
        case .score: ("score", .trophy, UntranslatedL10n.screenInteractiveCatalogFactScore)
        case .names: ("names", .personTextRectangle, UntranslatedL10n.screenInteractiveCatalogFactNames)
        case .agentFills: ("agentFills", .sparkles, UntranslatedL10n.screenInteractiveCatalogFactAgentFills)
        case .shown: ("shown", .eye, UntranslatedL10n.screenInteractiveCatalogFactShown)
        case .together: ("together", .plusCircle, UntranslatedL10n.screenInteractiveCatalogFactTogether)
        }
        return .init(id: id, symbol: symbol, text: text)
    }
}

/// What the catalogue shows under its chips.
enum InteractivePostCatalogContent: Equatable {
    /// Every section, a shelf each.
    case shelves([SpiralCatalogSection])
    /// One section, or what a search found, as a grid.
    case grid([SpiralCatalogItem])
    /// A search that found nothing.
    case noResults(query: String)
}

/// The post page: the posts it swipes through, one section's, and the one on screen.
struct InteractivePostCatalogPage: Equatable {
    let section: SpiralCatalogSection
    var currentID: String

    var position: Int {
        (section.items.firstIndex { $0.id == currentID } ?? 0) + 1
    }

    /// The template the page is on, from the page's own section.
    var current: SpiralCatalogItem? {
        section.items.first { $0.id == currentID }
    }
}

struct InteractivePostCatalogScreenViewState: BindableState {
    /// Where a post from here goes: the room «+» was pressed in.
    let roomName: String
    /// Where the catalogue's files are (`index.json`, stills).
    let catalogURL: URL
    /// Who is looking: the preview runs as them, as the post will.
    let ownUserID: String
    /// Whether the viewer has an agent to make posts with. A catalogue link
    /// opens for anyone (decision 129): without one, only browse and Send.
    var assistant = InteractivePostCatalogAssistant.available
    /// Retry is reading the agents again: it spins and can't be pressed.
    var isReadingAgents = false
    /// The screen's one running post, on the post page.
    let livePreview: DraftPreview

    /// The one-time introduction is over, or was never wanted (a link).
    var hasSeenIntroduction = true
    var catalog: SpiralCatalog?
    var catalogLoad = InteractivePostCatalogLoad.loading
    /// The catalogue's sections as this room shows them, ordered once, as the
    /// catalogue arrives: shelves never move under a reader.
    var shelves: [SpiralCatalogSection] = []
    /// The room's people the shelves were ordered for: a search goes through
    /// the shelves in the same order. Nil when they weren't known.
    var shelvesPeople: UInt32?
    /// The introduction's fan and the «New» slider, read with the shelves.
    var introduction: [SpiralCatalogItem] = []
    var newTemplates: [SpiralCatalogItem] = []
    /// Every template packed as the room would receive it, by id — read once
    /// the catalogue arrives, so the page runs the template itself (§ 5.61).
    /// AGENT-PLATFORM (1.0.5): Rust's packing (`SpiralAppCatalog.artifact(of:)`), a post past the limit included.
    var artifacts: [String: SpiralAppTemplatePacking] = [:]
    var threads: [InteractivePostThreadItem] = []
    var threadsLoad = InteractivePostCatalogLoad.loading

    /// The post page, while it is pushed or on its way.
    var page: InteractivePostCatalogPage?
    /// The template holding the running post right now.
    var runningTemplateID: String?
    /// What each post that has run last looked like.
    var stills: [String: UIImage] = [:]
    /// Each template at rest: the catalogue's own still (question 376), in
    /// the app's language — uk, ru, or English for everyone else (question 412).
    var catalogueStills: [String: UIImage] = [:]

    var bindings = InteractivePostCatalogScreenViewStateBindings() {
        didSet {
            if bindings != oldValue { updateContent() }
        }
    }

    /// The chips' sections, then the search, decide what shows: found once per change of the words, the chip or the
    /// catalogue, as every redraw reads it.
    private(set) var content = InteractivePostCatalogContent.shelves([])
}

struct InteractivePostCatalogScreenViewStateBindings: Equatable {
    var searchQuery = ""
    /// The section chip chosen, nil for «All».
    var sectionID: String?
}

extension InteractivePostCatalogScreenViewState {
    /// Only someone with an agent has anything of their own to open.
    var hasYours: Bool {
        assistant == .available
    }

    var trimmedQuery: String {
        bindings.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The catalogue as this room shows it, read once as it arrives: the shelves
    /// ordered for the room's people, the introduction and what is new.
    mutating func show(_ catalog: SpiralCatalog, peopleInRoom: Int?) {
        let people = peopleInRoom.map { UInt32(clamping: $0) }
        self.catalog = catalog
        shelves = catalog.sections(people: people)
        shelvesPeople = people
        introduction = catalog.introduction()
        newTemplates = catalog.newItems()
        updateContent()
    }

    private mutating func updateContent() {
        content = findContent()
    }

    /// Rust searches (`SpiralCatalog.search`): nil is no search, an empty list found nothing.
    private func findContent() -> InteractivePostCatalogContent {
        guard let catalog else {
            return trimmedQuery.isEmpty ? .shelves(shelves) : .noResults(query: trimmedQuery)
        }
        guard let found = catalog.search(query: bindings.searchQuery, people: shelvesPeople, sectionId: bindings.sectionID) else {
            return bindings.sectionID.flatMap(section).map { .grid($0.items) } ?? .shelves(shelves)
        }
        return found.isEmpty ? .noResults(query: trimmedQuery) : .grid(found)
    }

    func templates(of section: SpiralCatalogSection) -> [SpiralCatalogItem] {
        section.items
    }

    func section(_ id: String) -> SpiralCatalogSection? {
        shelves.first { $0.id == id }
    }

    /// A template a shelf holds.
    func template(_ id: String) -> SpiralCatalogItem? {
        shelves.lazy.flatMap(\.items).first { $0.id == id }
    }

    /// The first section on screen that holds a template: the one its page swipes through.
    func homeSection(of templateID: String) -> SpiralCatalogSection? {
        if let chosen = bindings.sectionID.flatMap(section), chosen.holds(templateID) {
            return chosen
        }
        return shelves.first { $0.holds(templateID) }
    }

    /// The still a post shows when it isn't the running one: as it was left, or the catalogue's.
    func still(of templateID: String) -> UIImage? {
        stills[templateID] ?? catalogueStills[templateID]
    }

    /// The introduction's fan, left, middle, right (question 412, introduction C): three real posts
    /// with little text — dots and boxes, the who's-it wheel, sea battle; Rust takes the next template
    /// the shelves hold for one the catalogue lacks.
    var introductionTemplateIDs: [String] {
        introduction.map(\.id)
    }

    /// The catalogue's «New» slider: every new template in the catalogue's order, over the
    /// shelves only — a chosen section or a search shows what was asked for. Whether the
    /// shelves show is `content`'s, so Rust alone says what a search is: a query it folds
    /// to nothing shows the shelves, and «New» with them.
    var newCardTemplates: [SpiralCatalogItem] {
        guard case .shelves = content else { return [] }
        return newTemplates
    }

    func choiceAction(for template: SpiralCatalogItem) -> InteractivePostCatalogChoiceAction {
        guard let ask = template.ask else {
            return .publish(canChange: assistant == .available)
        }
        switch assistant {
        case .available: return .fillIn(ask: ask)
        case .none: return .createAgent
        case .settingUp: return .agentSettingUp
        case .unknown: return .agentUnknown
        }
    }

    /// Send goes once the template's files are here and every reader would open the post (the posts crate's limit).
    func canSend(_ template: SpiralCatalogItem) -> Bool {
        if case .ready = artifacts[template.id] { true } else { false }
    }

    /// What a Send that is off says because the post is past what readers open, nil otherwise. Files on their way
    /// are no refusal: Send waits without a line.
    func sendRefusal(for template: SpiralCatalogItem) -> String? {
        guard artifacts[template.id] == .tooLarge else { return nil }
        return SpiralAppPublisher.tooLargeToSendMessage
    }

    /// Send's whole sentence for VoiceOver: the button itself only says «Send» (question 412, A1).
    var sendAccessibilityLabel: String {
        UntranslatedL10n.a11yInteractivePostSendToChat(roomName)
    }
}

enum InteractivePostCatalogScreenViewAction {
    case finishIntroduction
    case selectSection(String?)
    case openPost(templateID: String)
    /// The page swiped to another post of its section.
    case showPage(templateID: String)
    case showYours
    case startNew(description: String?)
    case openThread(InteractivePostThreadItem)
    case publishTemplate(SpiralCatalogItem)
    case changeTemplate(SpiralCatalogItem)
    case showAgents
    case retryAgents
    case retryCatalog
    case retryThreads
    case screenAppeared(InteractivePostCatalogScreenID)
    case screenDisappeared(InteractivePostCatalogScreenID)
    case cancel
}
