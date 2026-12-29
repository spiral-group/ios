//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, the spiral.19 swap): the room list's line for a post's
// move (`room-list-line-vectors.json`, agreed with Android 2026-12-07 and
// written by hand from the rules), run through the Rust FFI's
// `spiralRoomListMoveLine`, which decides the line the room list shows. The
// sender before the line is the app's, drawn as a message's sender is drawn:
// `RoomEventStringBuilder.buildMoveAttributedString`, tested below.
//

import CryptoKit
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@Suite
struct SpiralRoomListMoveLineVectorsTests {
    @Test
    func everyCaseGivesTheAgreedLine() throws {
        let cases = try Self.cases.get()
        #expect(cases.count == 58)
        var failures: [String] = []
        for vector in cases {
            let name = vector["name"] as? String ?? "?"
            do {
                let language = try (vector["language"] as? String).orThrowMoveLine("\(name): no language")
                let raw: String = if let text = vector["event"] as? String {
                    text
                } else {
                    try String(decoding: JSONSerialization.data(withJSONObject: vector["event"] as Any, options: [.withoutEscapingSlashes]), as: UTF8.self)
                }
                let expected = vector["expect"] as? String
                if !(vector["expect"] is NSNull), expected == nil {
                    throw MoveLineFailure("\(name): expect is neither a string nor null")
                }
                let line = spiralRoomListMoveLine(rawEvent: raw, language: language)
                if line != expected {
                    failures.append("\(name): \(line ?? "nil") ≠ \(expected ?? "nil")")
                }
            } catch {
                failures.append("\(error)")
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    // MARK: - The sender, drawn by the app

    @Test
    func ownMoveIsDrawnAsYou() {
        let move = SpiralMoveLine(line: " Ann played X ", sender: SpiralMoveSender(userId: "@alice:matrix.org", displayName: "Alice", isOwn: true))
        let drawn = Self.builder.buildMoveAttributedString(move)
        #expect(String(drawn.characters) == "\(L10n.commonYou): Ann played X")
        #expect(Self.boldText(in: drawn) == "\(L10n.commonYou):", "the sender is bold as a message's sender is")
    }

    @Test
    func anotherMembersMoveIsDrawnWithTheirName() {
        let name = "\u{2068}Bob\u{2069}"
        let move = SpiralMoveLine(line: "Bob played O", sender: SpiralMoveSender(userId: "@bob:matrix.org", displayName: name, isOwn: false))
        let drawn = Self.builder.buildMoveAttributedString(move)
        #expect(String(drawn.characters) == "\(name): Bob played O", "the name is Rust's, kept as it is")
        #expect(Self.boldText(in: drawn) == "\(name):")
    }

    @Test
    func aMoveWithNoSenderIsTheLineAlone() {
        let drawn = Self.builder.buildMoveAttributedString(SpiralMoveLine(line: "Bob played O", sender: nil))
        #expect(String(drawn.characters) == "Bob played O")
        #expect(Self.boldText(in: drawn).isEmpty)
    }

    @Test
    func onlyAMoveAsksRustForItsLine() async {
        let message = TimelineItemContent.msgLike(content: .init(kind: .other(eventType: .roomMessage),
                                                                 inReplyTo: nil,
                                                                 threadRoot: nil,
                                                                 threadSummary: nil))
        var asked = false
        let drawn = await Self.builder.buildLatestMoveAttributedString(for: message) {
            asked = true
            return SpiralMoveLine(line: "x", sender: nil)
        }
        #expect(drawn == nil)
        #expect(!asked, "another event type never reads a move line")
    }

    // MARK: - Helpers

    /// `room-list-line-vectors.json` as it was agreed (`~/Projects/docs/DESIGNS/android/`).
    private static let vectorsSHA256 = "d064724dff0cceeeeda933ad7994d22aafdf50639df0eb40fa424fcd2f955573"

    private static let cases: Result<[[String: Any]], Error> = Result {
        let url = try Bundle(for: MoveLineVectorsBundleToken.self).url(forResource: "room-list-line-vectors", withExtension: "json")
            .orThrowMoveLine("room-list-line-vectors.json is not in the test bundle")
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == vectorsSHA256 else { throw MoveLineFailure("the vectors are not the agreed ones: \(digest)") }
        // `JSONDecoder`, as the posts runner reads: Darwin's `JSONSerialization` drops a string's leading U+FEFF.
        let file = try (JSONDecoder().decode(VectorJSON.self, from: data).value as? [String: Any]).orThrowMoveLine("the vectors are not an object")
        return try (file["cases"] as? [[String: Any]]).orThrowMoveLine("the vectors have no cases")
    }

    private static let builder = RoomEventStringBuilder(stateEventStringBuilder: RoomStateEventStringBuilder(userID: "@alice:matrix.org"),
                                                        messageEventStringBuilder: RoomMessageEventStringBuilder(attributedStringBuilder: AttributedStringBuilder(mentionBuilder: MentionBuilder(), permalinkBuilder: .mock),
                                                                                                                 style: .senderPrefixed,
                                                                                                                 ownUserID: "@alice:matrix.org"),
                                                        shouldPrefixSenderName: true)

    private static func boldText(in string: AttributedString) -> String {
        string.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
            .map { String(string[$0.range].characters) }
            .joined()
    }
}

private final class MoveLineVectorsBundleToken { }

private struct MoveLineFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) {
        self.description = description
    }
}

private extension Optional {
    func orThrowMoveLine(_ message: String) throws -> Wrapped {
        guard let self else { throw MoveLineFailure(message) }
        return self
    }
}
