//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, RELEASE-1.0.3.md): two Rust SDK regressions, checked
// on the dev stack against the SDK the app is built with.
//
// RL1: blocking or unblocking anyone erased every room's last message and
// time on Chats until the room was opened, and the rooms sank below older
// ones (an ignore-list change clears every room's event cache).
// ID1: a new account's first sign-in sometimes stopped at «Confirm your
// digital identity» (two `/keys/upload` at once, the late unsigned one
// replacing the signed device keys).
// Both are fixed in `26.11.17-spiral.3`. The runner makes RL1's five people
// and ID1's fresh accounts only when the scenario is selected.
//

import XCTest

final class E6SDKRegressionTests: DevE2ETestCase {
    private var owner: DevE2EFixture.Person {
        fixture.owner
    }

    // MARK: ID1

    // The test plan allows a test 15 minutes, so the sign-ins are split in two.

    /// The first half of the run's fresh accounts, each signed in once.
    func testID1aFreshSignInsReachVerified() async throws {
        let people = fixture.freshSignIns
        try await signInFresh(Array(people.prefix(people.count / 2)), "ID1a")
    }

    /// The second half.
    func testID1bFreshSignInsReachVerified() async throws {
        let people = fixture.freshSignIns
        try await signInFresh(Array(people.dropFirst(people.count / 2)), "ID1b")
    }

    /// Each person is a password account with no cross-signing identity, as a
    /// new person is. Their first sign-in must reach Chats within 60 s with no
    /// tap on «Confirm your digital identity» (the onboarding passes it only
    /// once the session is verified), and the device keys Synapse holds must
    /// carry a valid signature by the account's self-signing key (the helper
    /// verifies it: a signature left from replaced keys doesn't count). A screen shown for a moment
    /// and gone by itself is noted, not failed.
    private func signInFresh(_ people: [DevE2EFixture.Person], _ label: String) async throws {
        guard !people.isEmpty else {
            throw DevE2EError.flow("the fixture has no fresh accounts: run-dev-e2e.sh makes them when ID1 is selected")
        }
        var failures: [String] = []
        try await ensureSignedOut()
        for (index, person) in people.enumerated() {
            try await signInWithPassword(person)
            let outcome = try await awaitVerifiedFirstSession(person)
            record("\(label) #\(index + 1) \(person.mxid): \(outcome.summary)")
            if let failure = outcome.failure {
                failures.append("\(person.mxid): \(failure)")
                // Out of the stuck screen, to sign out for the next one.
                let skip = element(A11yIdentifiers.identityConfirmationScreen.skip)
                if canTap(skip) { skip.tap() }
                try completeOnboarding(allowAI: true)
            }
            try signOut()
        }
        record("\(label): \(people.count - failures.count) of \(people.count) fresh sign-ins verified")
        XCTAssertTrue(failures.isEmpty, "\(failures.count) of \(people.count) fresh sign-ins not verified: \(failures.joined(separator: "; "))")
    }

    private struct FirstSessionOutcome {
        var chatsAfter: TimeInterval?
        var signedAfter: TimeInterval?
        var identityScreenAfter: TimeInterval?
        var identityScreenAtEnd = false
        var device = "?"

        var failure: String? {
            if identityScreenAtEnd { return "stopped at «Confirm your digital identity»" }
            if chatsAfter == nil { return "Chats not reached within 60 s" }
            if signedAfter == nil { return "device \(device) not signed by the self-signing key within 60 s" }
            return nil
        }

        var summary: String {
            func seconds(_ value: TimeInterval?) -> String {
                value.map { String(format: "%.0f s", $0) } ?? "never"
            }
            return "Chats \(seconds(chatsAfter)), device \(device) self-signed \(seconds(signedAfter)), identity screen \(identityScreenAfter.map { String(format: "shown at %.0f s", $0) } ?? "not shown")\(identityScreenAtEnd ? " and still up" : "")"
        }
    }

    /// From the web sheet's hand-back: the notification and AI prompts are
    /// answered, the identity screen is never skipped.
    private func awaitVerifiedFirstSession(_ person: DevE2EFixture.Person) async throws -> FirstSessionOutcome {
        let start = Date()
        let skip = element(A11yIdentifiers.identityConfirmationScreen.skip)
        let prompts = [element(A11yIdentifiers.notificationPermissionsScreen.notNow),
                       element(A11yIdentifiers.aiConsentPromptScreen.allow)]
        var outcome = FirstSessionOutcome()
        var lastCheck = Date.distantPast
        var quietSince: Date?
        while Date().timeIntervalSince(start) < 60 {
            let elapsed = Date().timeIntervalSince(start)
            if skip.exists, outcome.identityScreenAfter == nil {
                outcome.identityScreenAfter = elapsed
            }
            if let prompt = prompts.first(where: canTap) {
                prompt.tap()
                quietSince = nil
            } else if canTap(homeAvatar), !skip.exists {
                // The AI prompt comes asynchronously: Chats counts once it stayed quiet.
                if let quietSince, Date().timeIntervalSince(quietSince) > 3 {
                    outcome.chatsAfter = outcome.chatsAfter ?? quietSince.timeIntervalSince(start)
                }
                quietSince = quietSince ?? Date()
            } else {
                quietSince = nil
            }
            if outcome.signedAfter == nil, Date().timeIntervalSince(lastCheck) > 2 {
                lastCheck = Date()
                if let row = try await helper.check("device_keys_signed", ["mxid": person.mxid]).first {
                    outcome.device = row["device_id"] ?? "?"
                    if row["self_signed"] == "t" { outcome.signedAfter = Date().timeIntervalSince(start) }
                }
            }
            if outcome.chatsAfter != nil, outcome.signedAfter != nil { break }
            settle(0.5)
        }
        outcome.identityScreenAtEnd = skip.exists
        return outcome
    }

    // MARK: RL1

    /// Four DMs of the owner with a last message each, from four people; a
    /// fifth person shares no room with the owner. The owner blocks and
    /// unblocks the fifth (the reported case), then the sender of the newest
    /// room. Each room keeps (or regains within 30 s) its last message and the
    /// order by recency; the newest room hides its sender's message while that
    /// sender is blocked. Blocks go over the API as the owner, the way the app
    /// sets them (`m.ignored_user_list`, then `PUT /me/ignored-users`): the app
    /// learns of them from its sync, as it does of its own, and stays on Chats.
    func testRL1RoomPreviewsSurviveBlockAndUnblock() async throws {
        let people = fixture.listers
        guard people.count >= 5 else {
            throw DevE2EError.flow("the fixture has \(people.count) RL1 people, not 5: run-dev-e2e.sh makes them when RL1 is selected")
        }
        let helper: DevE2EHelper = helper, owner = owner
        let senderOfNewest = people[3], unrelated = people[4]
        addTeardownBlock {
            for person in [senderOfNewest, unrelated] {
                try await helper.peer("unignore", owner.localpart, person.mxid)
            }
        }
        try await ensureSignedIn(owner)

        // The rooms, oldest message first: A, B, C, then D (the owner wrote in D
        // before everyone, so D still has a message of its own while its sender is blocked).
        let run = fixture.runID
        var roomIDs: [String] = []
        for person in people.prefix(4) {
            let dm = try await helper.peer("dm", person.localpart, owner.mxid)
            let roomID = try XCTUnwrap(dm.first?["room_id"] as? String, "\(person.mxid)'s DM with the owner")
            _ = try await helper.peer("join", owner.localpart, roomID)
            roomIDs.append(roomID)
        }
        let ownerFirstInD = "rl1 owner first \(run)"
        try await helper.peer("send", owner.localpart, roomIDs[3], ownerFirstInD)
        let rooms = zip(people.prefix(4), ["rl1 a \(run)", "rl1 b \(run)", "rl1 c \(run)", "rl1 d \(run)"]).map { RoomRow(name: $0.displayName, token: $1) }
        for (index, room) in rooms.enumerated() {
            try await Task.sleep(for: .seconds(1.5)) // distinct origin_server_ts
            try await helper.peer("send", people[index].localpart, roomIDs[index], room.token)
        }
        let newestFirst = Array(rooms.reversed())
        let (a, b, c, d) = (rooms[0], rooms[1], rooms[2], rooms[3])

        try requireList(newestFirst, within: 60, "before any block")

        // 1. Someone who shares no room with the owner.
        try await helper.peer("ignore", owner.localpart, unrelated.mxid)
        settle(10) // a localhost sync brings the list in well under a second
        try requireList(newestFirst, within: 30, "with \(unrelated.mxid) blocked")
        try await helper.peer("unignore", owner.localpart, unrelated.mxid)
        settle(10)
        try requireList(newestFirst, within: 30, "with \(unrelated.mxid) unblocked")

        // 2. The sender of D's last message: D hides it, the others keep theirs.
        try await helper.peer("ignore", owner.localpart, senderOfNewest.mxid)
        settle(10)
        try requireList([c, b, a], within: 30, "with \(senderOfNewest.mxid) blocked", hiding: d)
        record("D while its sender is blocked: \((try? row(d).snapshot())?.label ?? "no row") (the owner's own message: \(ownerFirstInD))")
        try await helper.peer("unignore", owner.localpart, senderOfNewest.mxid)
        settle(10)
        try requireList(newestFirst, within: 30, "with \(senderOfNewest.mxid) unblocked")
    }

    private struct RoomRow {
        let name: String
        let token: String
    }

    private func row(_ room: RoomRow) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: A11yIdentifiers.homeScreen.roomName(room.name)).firstMatch
    }

    /// Within the time, each row of `rooms` shows its last message and they run
    /// top to bottom in this order; `hiding`'s row, if any, doesn't show its own.
    /// Then it must go on holding for `stableFor` seconds: a list wiped in a
    /// later update must not pass in between.
    private func requireList(_ rooms: [RoomRow], within timeout: TimeInterval, _ when: String, hiding hidden: RoomRow? = nil,
                             stableFor: TimeInterval = 5) throws {
        let start = Date()
        var state = ""
        // Snapshots, which throw for a row gone mid-read (`frame` and `label`
        // on the element would fail the test instead).
        let holds = { [self] in
            let rows = rooms.map { (room: $0, shot: try? row($0).snapshot()) }
            let frames = rows.map { $0.shot?.frame.minY ?? -1 }
            state = rows.map { "\($0.room.token): \($0.shot.map { "'\($0.label.prefix(90))'" } ?? "no row")" }.joined(separator: " | ")
            let previews = rows.allSatisfy { $0.shot?.label.contains($0.room.token) == true }
            let ordered = zip(frames, frames.dropFirst()).allSatisfy { $0 >= 0 && $0 < $1 }
            var hides = true
            if let hidden {
                let shot = try? row(hidden).snapshot()
                hides = shot?.label.contains(hidden.token) != true
                state += " | hidden \(hidden.token): \(shot.map { "'\($0.label.prefix(90))'" } ?? "no row")"
            }
            return previews && ordered && hides
        }
        guard waitUntil(timeout, holds) else {
            throw DevE2EError.flow("Chats \(when): the rooms' last messages or their order did not hold within \(Int(timeout)) s: \(state)")
        }
        let heldAfter = Date().timeIntervalSince(start)
        let stableUntil = Date().addingTimeInterval(stableFor)
        while Date() < stableUntil {
            guard holds() else {
                throw DevE2EError.flow("Chats \(when): held after \(String(format: "%.1f", heldAfter)) s, then broke: \(state)")
            }
            settle(0.5)
        }
        record("Chats \(when), held after \(String(format: "%.1f", heldAfter)) s and for \(Int(stableFor)) s more: \(state)")
    }
}
