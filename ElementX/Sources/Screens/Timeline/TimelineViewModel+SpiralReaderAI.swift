//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (decision 150): whether the reader allows third-party AI, for the notice that asks them to.
//

import Foundation

/// Whether the reader allows third-party AI, as the AI consent notice shows it.
enum SpiralReaderAI {
    /// Nothing read yet: the notice asks for nothing until it's known.
    case unknown
    case allowed
    /// Also after a failed read: the notice still offers the way.
    case notAllowed

    init(_ consent: AgentsReadState<AIConsent>?) {
        self = switch consent {
        case .loading: .unknown
        case .loaded(let consent) where consent.isGranted && !consent.needsDecision: .allowed
        case .loaded, .failed, nil: .notAllowed
        }
    }
}

/// Follows whether the reader allows third-party AI for a timeline's AI consent notices, read for as long as it has one:
/// a failed read is tried again, and a change in Settings reaches every card.
final class SpiralReaderAIWatch {
    private let store: AgentsStore?
    private let onChange: (SpiralReaderAI) -> Void
    private var newestNoticeID: String?

    init(store: AgentsStore?, newestNoticeID: String?, onChange: @escaping (SpiralReaderAI) -> Void) {
        self.store = store
        self.newestNoticeID = newestNoticeID
        self.onChange = onChange
        store?.show(.aiConsent, by: self)
        store?.refresh(.aiConsent) // Also when an answer is held: the room opens with a fresh one.
        store?.observe { [weak self] in
            self?.deliver()
            return self != nil
        }
        deliver()
    }

    isolated deinit {
        store?.stopShowing(.aiConsent, by: self)
    }

    /// A newer notice is the only word of a consent taken back on another device: no sync event names it.
    func update(newestNoticeID: String?) {
        guard newestNoticeID != self.newestNoticeID else { return }
        self.newestNoticeID = newestNoticeID
        store?.readOnceMore(.aiConsent)
    }

    private func deliver() {
        onChange(SpiralReaderAI(store?.readState(.aiConsent) { $0.aiConsent }))
    }
}

extension TimelineViewModel {
    /// Every AI consent notice here shows what the account's store holds, so a new row starts from the last answer.
    func updateSpiralReaderAI(_ items: [RoomTimelineItemProtocol]) {
        guard let newestNotice = items.last(where: Self.isAIConsentNotice) else { return }
        if let spiralReaderAIWatch {
            spiralReaderAIWatch.update(newestNoticeID: newestNotice.id.eventID)
        } else {
            spiralReaderAIWatch = SpiralReaderAIWatch(store: userSession.agentsStore, newestNoticeID: newestNotice.id.eventID) { [weak self] readerAI in
                guard let self, state.spiralReaderAI != readerAI else { return }
                state.spiralReaderAI = readerAI
            }
        }
    }
    
    private static func isAIConsentNotice(_ item: RoomTimelineItemProtocol) -> Bool {
        guard case .aiConsentNeeded = (item as? SpiralNoticeRoomTimelineItem)?.notice.kind else { return false }
        return true
    }
}
