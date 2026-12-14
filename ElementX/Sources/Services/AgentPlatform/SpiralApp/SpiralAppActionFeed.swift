//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 5.16): one subscription per room.
//
// The SDK subscribes per ROOM, not per post, so a session that subscribed for
// itself received every action in the room and threw most away. With four posts
// mounted that was four subscriptions, four deliveries of each action, and four
// JSON parses of events belonging to someone else.
//
// `SpiralAppPostSession.start` had already written down that sharing was worth
// doing "when the timeline mounts them". This is that.
//
// The envelope is read once here and each batch goes only to the post it names,
// so adding a fifth post costs a dictionary lookup rather than another parse of
// everything.
//
// AGENT-PLATFORM (W9 § 6.8, 2026-12-02): except a redacted action, which names
// no post any more: still typed as an action it goes to every post, as the
// shared Rust fold counts it; a redacted `m.room.encrypted` goes to the post
// whose action this feed routed under that id, else to every post. Both are
// kept for posts that mount later, since `/relations` lists them no more.
//
// AGENT-PLATFORM (1.0.4, I2 on iOS, W9 § 7): which post an action is of, and
// whether an event is a redaction, are read by the shared Rust crate
// (`spiralActionPostId`, `spiralRedaction`), as every post's reader reads them.
//

import Foundation
import MatrixRustSDK

@MainActor
final class SpiralAppActionFeed {
    typealias Listener = ([SpiralObservedEvent]) -> Void

    private let roomProxy: JoinedRoomProxyProtocol
    private var listeners: [String: [UUID: Listener]] = [:]
    /// The post each action routed here belongs to, by event id: where its
    /// redaction goes. Bounded; past it a redaction goes to every post, which
    /// each reader judges for itself.
    private var postOfAction: [String: String] = [:]
    /// The room's redacted events heard so far, oldest first, for a post that
    /// mounts after they went by, with whether each is still typed as an
    /// action. Bounded like the actions a reader keeps.
    private var redactions: [(event: SpiralObservedEvent, isAction: Bool)] = []
    private var redactionIDs: Set<String> = []
    static let maxKeptRedactions = 2000
    private var subscription: TaskHandle?
    /// Whether this feed has taken responsibility for the room's subscription.
    ///
    /// Separate from `subscription` because a subscribe can FAIL and still
    /// count as done: retrying once per arriving listener would turn an SDK
    /// error into a request per post, and the reader's own refresh already
    /// gives a post its state without live updates.
    private var ownsRoomSubscription = false

    init(roomProxy: JoinedRoomProxyProtocol) {
        self.roomProxy = roomProxy
    }

    deinit {
        subscription?.cancel()
    }

    /// Hear about actions on one post.
    ///
    /// The first listener opens the room's subscription and the last one to
    /// leave closes it, so a room nobody is watching costs nothing.
    ///
    /// - Returns: a token to hand back to ``stopListening(_:)``.
    func listen(toPost postEventID: String, with listener: @escaping Listener) async -> Token {
        let token = Token(postEventID: postEventID, id: UUID())
        listeners[postEventID, default: [:]][token.id] = listener

        if !ownsRoomSubscription {
            ownsRoomSubscription = true
            await subscribe()
        }

        // What the room already said about redacted actions; the post's reader
        // takes only those it can attribute.
        if !redactions.isEmpty {
            listener(redactions.map(\.event))
        }

        return token
    }

    func stopListening(_ token: Token) {
        listeners[token.postEventID]?[token.id] = nil

        if listeners[token.postEventID]?.isEmpty == true {
            listeners[token.postEventID] = nil
        }

        if listeners.isEmpty {
            subscription?.cancel()
            subscription = nil
            ownsRoomSubscription = false
        }
    }

    /// Whether actions really are arriving as they happen. A failed subscribe
    /// still `isSubscribed`, and leaves a post with only what it reads.
    var isLive: Bool {
        subscription != nil
    }

    /// How many posts are being listened to. For tests.
    var listenedPostCount: Int {
        listeners.count
    }

    /// Whether this feed holds the room's subscription. For tests.
    var isSubscribed: Bool {
        ownsRoomSubscription
    }

    struct Token: Hashable {
        let postEventID: String
        let id: UUID
    }

    // MARK: - Private

    private func subscribe() async {
        let listener = SDKListener<[SpiralObservedEvent]>.onMainActor { [weak self] events in
            self?.route(events)
        }

        // `m.room.encrypted` too: a redacted action in an encrypted room keeps
        // that type for good, and a post must hear of it (see `route`).
        switch await roomProxy.subscribeToSpiralEvents(types: [SpiralAppPostSession.actionEventType, Self.encryptedEventType],
                                                       listener: listener) {
        case .success(let handle):
            subscription = handle
        case .failure(let error):
            // Not fatal: a post still reads and still writes, it just will not
            // update until something else asks it to.
            MXLog.error("[SpiralApp] no live updates for this room: \(error)")
        }
    }

    private func route(_ events: [SpiralObservedEvent]) {
        var byPost: [String: [SpiralObservedEvent]] = [:]
        var unattributed: [SpiralObservedEvent] = []

        for event in events {
            // Only what every reader takes as an action of the post it names:
            // anything else that post's reader would refuse anyway.
            if let postEventID = spiralActionPostId(rawEvent: event.eventJson) {
                byPost[postEventID, default: []].append(event)
                if postOfAction.count >= Self.maxKeptRedactions * 10 { postOfAction.removeAll() }
                postOfAction[event.eventId] = postEventID
            } else if let redaction = spiralRedaction(rawEvent: event.eventJson) {
                // Its relation went with its content, so it names no post, and
                // `/relations` lists it no more: this is the only way a post
                // hears that the hole it left is a deletion.
                keep(event, isAction: redaction.isAction)
                if !redaction.isAction, let postEventID = postOfAction[event.eventId] {
                    byPost[postEventID, default: []].append(event)
                } else {
                    // Still typed as an action, it counts for every post, as the
                    // shared Rust fold counts it, whoever was mounted when its
                    // action came by. A redacted `m.room.encrypted` whose action
                    // came by a relations read, or never: each reader counts it
                    // only against one of its own (`SpiralAppStateReader`).
                    unattributed.append(event)
                }
            }
        }

        for (postEventID, handlers) in listeners {
            let batch = (byPost[postEventID] ?? []) + unattributed
            guard !batch.isEmpty else { continue }
            for handler in handlers.values {
                handler(batch)
            }
        }
    }

    /// Keep a redaction for posts that mount later. When full, the oldest
    /// redacted `m.room.encrypted` goes first: it counts only for a post that
    /// knows its id, while one still typed as an action counts for every post.
    private func keep(_ redaction: SpiralObservedEvent, isAction: Bool) {
        guard redactionIDs.insert(redaction.eventId).inserted else { return }
        redactions.append((redaction, isAction))
        guard redactions.count > Self.maxKeptRedactions else { return }
        let evicted = redactions.firstIndex { !$0.isAction } ?? redactions.startIndex
        redactionIDs.remove(redactions.remove(at: evicted).event.eventId)
    }

    /// The type an action has in an encrypted room on a phone that never
    /// decrypted it, and keeps for good there once it is redacted.
    static let encryptedEventType = "m.room.encrypted"
}
