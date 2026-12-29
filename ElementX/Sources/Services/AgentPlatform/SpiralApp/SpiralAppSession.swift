//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 4.8): what an app may ask, and the one
// place that answers.
//
// The owner publishes, not the agent (design § 4.8), so an artifact has to run
// BEFORE it is a post — with nothing to relate actions to and nothing to send
// them to. That is a different place for state to live, and nothing else: the
// app must not be able to tell, or a preview would prove nothing about the post
// it becomes.
//
// So the bridge contract lives here, written once, over whichever session is
// underneath.
//
// AGENT-PLATFORM (1.0.4, I2 on iOS, W9 § 7): an operation travels as the JSON
// the app wrote, and the shared Rust crate reads it (`SpiralAppPostState`); a
// preview folds through the same crate.
// AGENT-PLATFORM (1.0.4, posts crate P5, SDK spiral.22): what a request asks
// is read by Rust too (`spiralPostBridgeRequest`): the grant on every call,
// the arguments' shapes, the refusals' words. This answers what it asked.
//

import Combine
import Foundation
import MatrixRustSDK

@MainActor
protocol SpiralAppSessionProtocol: AnyObject {
    /// State as this session believes it to be, published on every change.
    ///
    /// `SpiralAppInstance` forwards this into the running app. A preview
    /// publishes too, so an app behaves the same in one — which is the whole
    /// point of rehearsing in it.
    var snapshotPublisher: AnyPublisher<SpiralAppStateReader.Snapshot, Never> { get }
    /// Answers `app.context.read`.
    var context: [String: Any] { get }
    /// Answers `members.basic.read`.
    ///
    /// Async because a roster can be missing when an app mounts, and
    /// `useRoomMembers` asks once: answered `[]` too early, an app showed an
    /// empty room for good — which a list baked into the module used to hide.
    /// Throws when the people can't be read: the app is told so, not "nobody".
    func members() async throws -> [String: Any]
    /// The room's people, whenever they change while the app is mounted —
    /// pushed as `members.changed` (§ 5.67). A session with a fixed roster
    /// publishes nothing.
    var membersPublisher: AnyPublisher<[String: Any], Never> { get }
    /// Answers `state.shared.read`.
    var snapshot: SpiralAppStateReader.Snapshot { get }
    /// Answers `state.shared.write`.
    ///
    /// - Parameter operationJSON: the `op` object as Rust read it off the bridge.
    /// - Parameter summaryJSON: the `summary` object as Rust read it, if any.
    /// - Parameter touched: whether the reader touched the post recently
    ///   (`SpiralPostTouches.isRecent`). An untouched write may still ping,
    ///   but only whoever it answers (decision 235); a session with nobody to
    ///   push ignores it.
    func apply(operationJSON: String, summaryJSON: String?, touched: Bool) async -> Result<Void, SpiralAppPostError>
    /// The floor `time.read` answers with: the newest `origin_server_ts`
    /// this post has seen, in ms since the epoch.
    ///
    /// A countdown, a timer, a deadline: an app that reads its own clock
    /// shows two phones two different answers. `time.read` is the host's
    /// clock, which is at least never EARLIER than the room's newest event —
    /// a phone whose clock is behind cannot make a deadline that has passed
    /// look open. It is not server time; there is no such thing to ask for.
    var timeFloor: UInt64 { get }

    /// Called when the app asks for the whole screen (`ui.expand`).
    ///
    /// Set by whoever owns the row; nil where there is nowhere to expand to.
    var onExpandRequested: (() -> Void)? { get set }

    /// Answers `state.private.*` (§ 5.78): where this phone keeps what the
    /// post keeps only here. Nil keeps nothing, and says so to a writer.
    var privateCorner: SpiralAppPrivateCorner? { get }

    /// Waits for the first verdict on the state, and says whether there is
    /// anything to show. False is "couldn't read", never an empty post.
    func hasReadableState() async -> Bool
}

extension SpiralAppSessionProtocol {
    /// A session with nothing behind it — a preview — has its state already.
    func hasReadableState() async -> Bool {
        true
    }

    /// Nowhere to expand to, which is the truth for a session nobody is
    /// showing in a row. Defaulted so a conformer only writes this when it
    /// has an answer — and so adding `ui.expand` did not break every double.
    var onExpandRequested: (() -> Void)? {
        get { nil }
        set { }
    }

    /// Nowhere to keep anything: a double that never seals.
    var privateCorner: SpiralAppPrivateCorner? {
        nil
    }

    /// The wall clock, with no room to clamp it to.
    var timeFloor: UInt64 {
        0
    }
}

extension SpiralAppSessionProtocol {
    /// Answer one bridge call from the app mounted on this session.
    ///
    /// One implementation for every kind of session, because an app that could
    /// tell a preview from a post would be proving the wrong thing when it ran
    /// in one.
    ///
    /// AGENT-PLATFORM (1.0.4, posts crate P5, SDK spiral.22): what the call
    /// asks is read by Rust (`spiralPostBridgeRequest`), the same words on
    /// both apps: the grant on every call (a method the manifest was not
    /// granted, or that no runtime knows, is refused there), a write's `op`
    /// and `summary`, a private state's size, a haptic's strength. The
    /// answering stays here.
    ///
    /// - Parameter argsJSON: the arguments as the frame wrote them, JSON text,
    ///   already capped by the transport (`SpiralAppBridge.handle`).
    /// - Parameter granted: what the post was granted at its mount.
    /// - Parameter activation: the reader's touches on this post, as the host
    ///   saw them. A shared write and `ui.expand` act in the reader's name and
    ///   need a recent one; the frame's own `userActivation` is never asked.
    func answer(method: String, argsJSON: String, granted: [SpiralPostCapability], activation: SpiralAppActivation) async -> String {
        switch spiralPostBridgeRequest(method: method, argsJson: argsJSON, granted: granted) {
        case .refused(let reply):
            return reply

        case .appContext:
            return SpiralAppBridge.ok(context)

        case .members:
            guard let people = try? await members() else {
                return spiralPostBridgeFailure(code: .unavailable, message: "the room this post is for could not be read")
            }
            return SpiralAppBridge.ok(people)

        case .sharedRead:
            // An app mounts alongside the read now, so this can come first.
            // Answered with the empty fold, the SDK would take `{}` for a
            // state the host vouched for, and the post would draw as untouched.
            // The shell asks this too, as the frame loads, and hands the answer
            // over in `spiral-init`: the app's first render draws it (1.0.4).
            guard await hasReadableState() else {
                return spiralPostBridgeFailure(code: .unavailable, message: "this post's state could not be read")
            }
            return SpiralAppBridge.ok(["state": snapshot.state,
                                       "seq": snapshot.seq])

        case .time:
            return SpiralAppBridge.time(floor: timeFloor)

        case .privateRead:
            return SpiralAppBridge.ok(["state": privateCorner?.state ?? [:]])

        case .privateWrite(let stateJSON):
            // Checked by Rust: an object of at most 8 KiB as a state is
            // measured. This is what writes to the phone's storage.
            guard let corner = privateCorner else {
                return spiralPostBridgeFailure(code: .unavailable, message: "this post keeps nothing on the phone")
            }
            guard let state = (try? JSONSerialization.jsonObject(with: Data(stateJSON.utf8))) as? [String: Any] else {
                return spiralPostBridgeFailure(code: .unavailable, message: "this post's state could not be kept")
            }
            corner.replace(with: state)
            return SpiralAppBridge.ok(nil)

        case .haptic(let strength):
            // Feel, not data: nothing is read and nothing is written, which
            // is why a post may have it without widening § 4.8. A phone with
            // no Taptic engine simply does nothing.
            // Bounded: a buzz that never stops is not feel any more (L3).
            if activation.allowsHaptic() {
                SpiralAppFeedback.play(strength)
            }
            return SpiralAppBridge.ok(nil)

        case .expand:
            // A REQUEST, not a transition: only the row knows whether a
            // viewer is already open, so the app is told it was heard and
            // the host decides. Without a handler (a preview, the lab) it is
            // heard and ignored, which is the honest answer.
            //
            // Only for a touch, and once per touch: an app that took the
            // screen unasked, or again the moment it was closed, is chrome
            // the reader never asked for (M2).
            guard activation.consumeForExpand() else {
                return spiralPostBridgeFailure(code: .rejected, message: Self.needsTouch)
            }
            onExpandRequested?()
            return SpiralAppBridge.ok(nil)

        case .sharedWrite(let operation, let summary):
            // Read by the shared crate as the app wrote it; what it can't read
            // as an operation is refused there (`notApplicable`).
            // A PING pushes people in the reader's name. With the reader's
            // touch it names whom it likes; without one it still goes, but
            // may push only whoever it answers (H2, decision 235) — a
            // defender's phone answering a shot by itself tells the shooter,
            // and nobody else. The token bucket bounds every write.
            switch await apply(operationJSON: operation, summaryJSON: summary, touched: activation.isRecent) {
            case .success:
                // AGENT-PLATFORM (1.0.4, the write path's costs): a drag writes
                // a stream, so the line for one that went through reads the
                // operation's start, not the operation.
                MXLog.info("[SpiralApp] write ok: \(SpiralAppWireJSON.brief(operationJSON: operation))")
                return SpiralAppBridge.ok(nil)
            case .failure(let error):
                // A refused write is the one thing an app cannot see from
                // inside its frame; without this line a tap that did nothing
                // left no trace anywhere (chess, 2026-09-18). It names the path.
                let described = SpiralAppWireJSON.describe(operationJSON: operation)
                MXLog.warning("[SpiralApp] write refused (\(error.bridgeCode)): \(described) — \(error)")
                return spiralPostBridgeFailure(code: error.bridgeCode, message: error.bridgeMessage)
            }
        }
    }
}

private extension SpiralAppSessionProtocol {
    /// The crate's window is 5 s (`SpiralPostTouches.isRecent`).
    static var needsTouch: String {
        "needs a tap on the post in the last 5 s"
    }
}

extension SpiralAppSessionProtocol {
    var membersPublisher: AnyPublisher<[String: Any], Never> {
        Empty().eraseToAnyPublisher()
    }
}

/// A session for an artifact that is not a post yet.
///
/// Its state lives in memory and goes nowhere: there is no event to relate an
/// action to, and publishing from a preview would put an app's rehearsal into
/// the room.
///
/// It folds through the SAME crate as a real post, with every write it took
/// still pending: the budget, the owner of `by.<userId>`, the number rule, the
/// action's size and the post's 2,000 actions. An app that only grows would
/// brick its post once published (§ 5.2); finding that out in the preview, on
/// the author's own screen, is the entire reason the preview is worth having
/// rather than a picture of one.
@MainActor
final class SpiralAppPreviewSession: SpiralAppSessionProtocol {
    /// A post nobody else writes on: what the preview's writes fold over.
    private let post: SpiralAppPostState
    /// Every write the preview took, oldest first, with the `seq` the crate gave it: the whole of its history.
    private var written: [SpiralPendingWrite] = []
    private var stateJSON = "{}"
    var onExpandRequested: (() -> Void)?
    /// In memory, like its state: a rehearsal's sealed move is gone with it.
    let privateCorner: SpiralAppPrivateCorner? = SpiralAppMemoryCorner()
    private var seq = 0
    private let snapshotSubject = PassthroughSubject<SpiralAppStateReader.Snapshot, Never>()

    var snapshotPublisher: AnyPublisher<SpiralAppStateReader.Snapshot, Never> {
        snapshotSubject.eraseToAnyPublisher()
    }

    private let userID: String
    private let fixedMembers: [String: Any]
    /// The room the post is for, read when the app asks — not the thread's,
    /// and not nobody. Nil where there is no room (the lab): `fixedMembers`.
    private let people: SpiralAppPreviewPeople?

    init(userID: String, members: [String: Any] = ["members": []], people: SpiralAppPreviewPeople? = nil) {
        self.userID = userID
        fixedMembers = members
        self.people = people
        post = SpiralAppPostState(postEventId: Self.postID, ownUserId: userID)
    }

    /// What the preview's actions would relate to. No event has this ID.
    private static let postID = "$preview"

    var context: [String: Any] {
        // The instance id is honestly not an event id. An app that persisted
        // anything under it would be storing it against a post that does not
        // exist, which is exactly what should not survive the preview.
        ["instanceId": "preview", "userId": userID, "isPreview": true]
    }

    func members() async throws -> [String: Any] {
        guard let people else { return fixedMembers }
        return try await people.members()
    }

    var membersPublisher: AnyPublisher<[String: Any], Never> {
        people?.changes ?? Empty().eraseToAnyPublisher()
    }

    var snapshot: SpiralAppStateReader.Snapshot {
        // Always ready: there is no history to be incomplete about.
        .init(stateJSON: stateJSON, seq: seq, readiness: .ready, summary: nil)
    }

    func apply(operationJSON: String, summaryJSON: String?,
               touched: Bool = true) async -> Result<Void, SpiralAppPostError> {
        let prepared: SpiralPreparedWrite
        let summary: SpiralWriteSummary
        do {
            // The summary, the write, then the action's size, in the order a
            // post takes them (P6), so a write wrong in both ways is refused
            // for its summary here too. Nobody joined to push, so it mentions
            // no one.
            summary = try post.writeSummary(summaryJson: summaryJSON, touched: touched, joined: [], pending: written)
            prepared = try post.prepareWrite(opJson: operationJSON, pending: written)
            _ = try spiralBuildAction(postId: Self.postID, opJson: operationJSON, seq: prepared.seq,
                                      summaryJson: summary.summaryJson, mentions: summary.mentions)
        } catch {
            return .failure(SpiralAppPostError(refusal: error))
        }

        written.append(SpiralPendingWrite(opJson: operationJSON, seq: prepared.seq, isResend: false,
                                           transactionId: prepared.transactionId, mentions: summary.mentions, answers: summary.answers))
        stateJSON = prepared.echoStateJson
        seq = Int(prepared.seq)
        snapshotSubject.send(snapshot)
        return .success(())
    }
}

/// JSON for the bridge, written as text.
enum SpiralAppWireJSON {
    /// The text of an object or a list the host answers with; nil for one JSON
    /// can't hold. `JSONSerialization` raises — `try?` doesn't catch it — when
    /// asked to write a number that isn't finite, and it reads `1e400` as
    /// infinity.
    static func text(_ value: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The line for a write that went through, read without parsing: the
    /// operation's kind as its text starts (`{"set":…` → `set`), and its size.
    /// The kind is the first key when it is a plain word of at most 16 ASCII
    /// letters, and `?` otherwise, so no value is ever logged.
    static func brief(operationJSON: String) -> String {
        "\(kind(operationJSON: operationJSON)) (\(operationJSON.utf8.count) B)"
    }

    private static func kind(operationJSON: String) -> String {
        let text = operationJSON.utf8
        var index = text.startIndex
        func skipSpace() {
            while index < text.endIndex, [0x20, 0x09, 0x0A, 0x0D].contains(text[index]) {
                text.formIndex(after: &index)
            }
        }
        func take(_ byte: UInt8) -> Bool {
            guard index < text.endIndex, text[index] == byte else { return false }
            text.formIndex(after: &index)
            return true
        }
        skipSpace()
        guard take(UInt8(ascii: "{")) else { return "?" }
        skipSpace()
        guard take(UInt8(ascii: "\"")) else { return "?" }
        var kind: [UInt8] = []
        while index < text.endIndex, kind.count <= 16 {
            let byte = text[index]
            if byte == UInt8(ascii: "\"") {
                return kind.isEmpty ? "?" : String(bytes: kind, encoding: .ascii) ?? "?"
            }
            guard (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) else {
                return "?"
            }
            kind.append(byte)
            text.formIndex(after: &index)
        }
        return "?"
    }

    /// One line for a log: the operation's kind and its path, never a value.
    static func describe(operationJSON: String) -> String {
        guard let operation = (try? JSONSerialization.jsonObject(with: Data(operationJSON.utf8))) as? [String: Any],
              operation.count == 1, let (kind, body) = operation.first else { return "?" }
        let path: String = switch (body as? [String: Any])?["path"] {
        case let dotted as String: dotted
        case let components as [String]: components.joined(separator: ".")
        default: ""
        }
        return "\(kind) \(path)"
    }
}
