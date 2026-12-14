//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4 multi-account iOS-1, items 2 and 3; DESIGNS/multi-account-ios.md § 2 rows 1, 2, 23, § 3.1
// option B; backend docs/API.md § "Push devices: `append`"): several accounts share one APNs key. Registering it
// without `append` takes it from every other owner; with `append: true` and the account's own `client_secret` the
// other owners keep it. So at each launch, at each new token and whenever the set of accounts changes, the first
// account (in an order that doesn't change) registers without `append`, clearing strangers' and signed-out accounts'
// rows, and every other account then registers with it, one after another, carrying the taker's `client_secret` as
// `taker_client_secret` (decision of 2026-12-01). A 409 (`push-client-secret-taken`, `push-key-owners-cap-reached`,
// `push-append-taker-mismatch`) redoes the round once, then the app stops. Signing one account out takes only that
// account off. The wire stub holds the backend's rule: an append whose taker's secret isn't the last take's is a 409.
//
// The tests drive the app-wide `NotificationManager` with each account's real `NotificationService` and
// `AgentPlatformService`, and read what reaches the wire.
//

import AgentPlatformClient
import Combine
import Foundation
import MatrixRustSDKMocks
@testable import Spiral
import Synchronization
import Testing
import UserNotifications

@MainActor
final class SpiralPushRegistrationRoundTests {
    private let testID = UUID().uuidString
    private let appSettings = AppSettings.volatile()
    private let notificationCenter = UserNotificationCenterMock()
    /// The app becoming active, which retries a round that failed.
    private let didBecomeActive = PassthroughSubject<Void, Never>()
    /// The manager's retry pauses, which end when the test says.
    private let pauses = PauseGate()
    /// Whether the app is in the foreground, for the paused retry.
    private var isAppActive = true
    private var manager: NotificationManager!

    init() {
        notificationCenter.authorizationStatusReturnValue = .authorized
        notificationCenter.deliveredNotificationsReturnValue = []
        notificationCenter.requestAuthorizationOptionsReturnValue = true // Notifications turned on ask for it.
        manager = Self.makeManager(notificationCenter: notificationCenter,
                                   appSettings: appSettings,
                                   pauses: pauses,
                                   didBecomeActive: didBecomeActive) { [weak self] in self?.isAppActive ?? false }
    }

    /// The pauses still held finish, so no manager task outlives the test waiting on one.
    isolated deinit {
        pauses.releaseAll()
    }

    // MARK: - One account

    /// With one account nothing visible changes: it takes the key, as before, now with its secret.
    @Test
    func theOnlyAccountRegistersWithItsSecretAndWithoutAppend() async throws {
        let alice = try makeAccount("alice")
        manager.add(alice.service)

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Alice should register", { !self.registrations.isEmpty }) else { return }

        let registration = try #require(registrations.last)
        #expect(registration.account == alice.userID)
        #expect(registration.pushkey == Self.deviceToken.base64EncodedString())
        #expect(registration.appID == appSettings.pusherAppID)
        #expect(registration.clientSecret == alice.secret, "the registration carries no client_secret")
        #expect(!registration.appends)
        #expect(registration.takerClientSecret == nil, "a take carries no taker's secret")
    }

    // MARK: - The round

    @Test
    func theFirstAccountRegistersWithoutAppendAndEveryOtherWithIt() async throws {
        let accounts = try ["alice", "bob", "carol"].map { try makeAccount($0) }
        accounts.forEach { manager.add($0.service) }

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Every account should register", { Set(self.registrations.map(\.account)).count == accounts.count }) else { return }

        let takers = Set(registrations.filter { !$0.appends }.map(\.account))
        #expect(takers.count == 1, "exactly one account takes the key, got \(takers.sorted())")
        let first = try #require(takers.first)
        #expect(registrations.first?.account == first, "the round starts with the account that takes the key")
        for account in accounts where account.userID != first {
            let appendsEveryTime = registrations.filter { $0.account == account.userID }.allSatisfy(\.appends)
            #expect(appendsEveryTime, "\(account.userID) took the key from the others")
        }
        for account in accounts {
            let carriesItsSecret = registrations.filter { $0.account == account.userID }.allSatisfy { $0.clientSecret == account.secret }
            #expect(carriesItsSecret, "\(account.userID) registered without its own secret")
        }
    }

    /// Every append carries the taker's secret, the take carries none (decision of 2026-12-01).
    @Test
    func everyAppendCarriesTheTakersSecret() async throws {
        let accounts = try ["alice", "bob", "carol"].map { try makeAccount($0) }
        accounts.forEach { manager.add($0.service) }

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Every account should register", { Set(self.registrations.map(\.account)).count == accounts.count }) else { return }
        try await settle()

        let alice = accounts[0]
        #expect(registrations.map(\.account) == accounts.map(\.userID))
        #expect(registrations.map(\.takerClientSecret) == [nil, alice.secret, alice.secret])
        #expect(!wire.wasRefused, "the platform refused an append")
    }

    /// One after another: an account's registration starts once the one before it has its answer, so the take
    /// without `append` never lands after another account's append and deletes it.
    @Test
    func theRoundRegistersOneAccountAfterAnother() async throws {
        let accounts = try ["alice", "bob", "carol"].map { try makeAccount($0) }
        accounts.forEach { manager.add($0.service) }

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Every account should register", { Set(self.registrations.map(\.account)).count == accounts.count }) else { return }

        var outstanding = 0
        for event in wire.events {
            switch event {
            case .started:
                #expect(outstanding == 0, "a registration started while another was on its way: \(wire.events)")
                outstanding += 1
            case .answered:
                outstanding -= 1
            }
        }
    }

    /// The order is the accounts', not the order they happened to be restored or added in: the same account takes
    /// the key at every launch.
    @Test
    func theSameAccountTakesTheKeyWhicheverOrderTheAccountsArrive() async throws {
        let names = ["alice", "bob", "carol", "dave", "erin", "frank"]
        var takers: [String] = []

        for (index, order) in [names, names.reversed(), [names[2], names[5], names[0], names[4], names[1], names[3]]].enumerated() {
            let scope = "\(testID)-\(index)"
            let manager = Self.makeManager(notificationCenter: notificationCenter,
                                           appSettings: appSettings,
                                           pauses: pauses,
                                           didBecomeActive: didBecomeActive) { true }
            let accounts = try order.map { try makeAccount($0, scope: scope) }
            accounts.forEach { manager.add($0.service) }

            await manager.register(with: Self.deviceToken)
            guard await waitUntil("Every account should register", { Set(self.registrations(in: scope).map(\.account)).count == names.count }) else { return }

            let roundTakers = Set(registrations(in: scope).filter { !$0.appends }.map(\.account))
            try takers.append(#require(roundTakers.count == 1 ? roundTakers.first : nil, "exactly one account takes the key, got \(roundTakers.sorted())"))
        }

        #expect(Set(takers).count == 1, "the key was taken by \(takers)")
    }

    // MARK: - When a round runs

    @Test
    func anAccountSignedInLaterStartsANewRound() async throws {
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Alice should register", { !self.registrations.isEmpty }) else { return }
        let before = registrations.count

        manager.add(bob.service)
        guard await waitUntil("Both accounts should register again", { Set(self.registrations.dropFirst(before).map(\.account)).count == 2 }) else { return }

        let round = Array(registrations.dropFirst(before).prefix(2))
        #expect(round.map(\.appends) == [false, true], "a new round: one account takes the key, then the other appends")
        #expect(round.map(\.account) == [alice.userID, bob.userID])
        #expect(round.map(\.takerClientSecret) == [nil, alice.secret], "the added account appends with the taker's secret")
        #expect(!wire.wasRefused, "the platform refused an append")
    }

    @Test
    func aNewPushTokenStartsANewRound() async throws {
        let accounts = try ["alice", "bob", "carol"].map { try makeAccount($0) }
        accounts.forEach { manager.add($0.service) }
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Every account should register", { Set(self.registrations.map(\.account)).count == 3 }) else { return }
        let newToken = Data("new-device-token".utf8)

        await manager.register(with: newToken)
        let isNew: (Registration) -> Bool = { $0.pushkey == newToken.base64EncodedString() }
        guard await waitUntil("Every account should register the new token", { Set(self.registrations.filter(isNew).map(\.account)).count == 3 }) else { return }
        try await settle()

        // The new key has no taker until its take: an append reaching it first is refused.
        let round = registrations.filter(isNew)
        #expect(round.map(\.appends) == [false, true, true])
        #expect(round.map(\.takerClientSecret) == [nil, accounts[0].secret, accounts[0].secret])
        #expect(!wire.wasRefused, "an append reached a key before its take")
        // Each account's row on the old key comes off (review, 2026-12-01, Low 3).
        let oldKeyRemovals = wire.requests.filter { $0.isRemoval && $0.pushkey == Self.deviceToken.base64EncodedString() }
        #expect(Set(oldKeyRemovals.map(\.account)) == Set(accounts.map(\.userID)))
    }

    /// The account that took the key signs out: the next one takes it now, clearing the rows left behind.
    @Test
    func signingOutTheAccountThatTookTheKeyHandsItToTheNext() async throws {
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob")
        manager.add(alice.service)
        manager.add(bob.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Both accounts should register", { Set(self.registrations.map(\.account)).count == 2 }) else { return }
        let takers = Set(registrations.filter { !$0.appends }.map(\.account))
        let first = try #require(takers.count == 1 ? takers.first : nil, "exactly one account takes the key, got \(takers.sorted())")
        let (leaving, staying) = first == alice.userID ? (alice, bob) : (bob, alice)
        let before = registrations.count

        await signOut(leaving)
        guard await waitUntil("\(staying.userID) should register again", { self.registrations.dropFirst(before).contains { $0.account == staying.userID } }) else { return }

        let next = try #require(registrations.dropFirst(before).first)
        #expect(next.account == staying.userID)
        #expect(!next.appends, "the account left takes the key")
        #expect(next.clientSecret == staying.secret)
    }

    // MARK: - Conflicts

    /// The key's other owners hold this secret, or ten others hold the key: the round is done once more, which takes
    /// the key back and appends again, and then the app stops whatever the answer.
    @Test(arguments: ["/errors/push-client-secret-taken", "/errors/push-key-owners-cap-reached", "/errors/push-append-taker-mismatch"])
    func aConflictRedoesTheRoundOnce(problemType: String) async throws {
        wire.answerAppends(with: [.conflict(problemType)])
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob")
        manager.add(alice.service)
        manager.add(bob.service)

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The round should be done again", { self.registrations.count >= 4 }) else { return }
        try await settle()

        #expect(registrations.map(\.appends) == [false, true, false, true])
        #expect(Set(registrations.map(\.account)) == [alice.userID, bob.userID])
        #expect(registrations[0].account == registrations[2].account, "the same account takes the key both times")
        #expect(registrations[3].takerClientSecret == alice.secret, "the redo appends with its own take's secret")
    }

    @Test(arguments: ["/errors/push-client-secret-taken", "/errors/push-key-owners-cap-reached", "/errors/push-append-taker-mismatch"])
    func aConflictThatPersistsStopsAfterOneRedo(problemType: String) async throws {
        wire.answerAppends(with: Array(repeating: .conflict(problemType), count: 10))
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob")
        manager.add(alice.service)
        manager.add(bob.service)

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The round should be done again", { self.registrations.count >= 4 }) else { return }
        try await settle()

        #expect(registrations.map(\.appends) == [false, true, false, true], "once more, then stop")
    }

    /// Not a conflict: no redo. The next launch registers again.
    @Test
    func aServerErrorDoesNotRedoTheRound() async throws {
        wire.answerAppends(with: [.status(503)])
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob")
        manager.add(alice.service)
        manager.add(bob.service)

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Both accounts should register", { Set(self.registrations.map(\.account)).count == 2 }) else { return }
        try await settle()

        #expect(registrations.map(\.appends) == [false, true])
    }

    // MARK: - Who takes the key (review, 2026-11-29)

    /// The taker's registration failed (a network drop, a 5xx): the key isn't taken, so the next account takes it, and
    /// the appends after carry its secret.
    @Test
    func aFailedTakerLeavesTheKeyToTheNext() async throws {
        wire.answerTakes(with: [.status(503)])
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob")
        let carol = try makeAccount("carol")
        [alice, bob, carol].forEach { manager.add($0.service) }

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Every account should register", { Set(self.registrations.map(\.account)).count == 3 }) else { return }
        try await settle()

        #expect(registrations.map(\.account) == [alice.userID, bob.userID, carol.userID])
        #expect(registrations.map(\.appends) == [false, false, true], "the account after a failed taker takes the key")
        #expect(registrations.map(\.takerClientSecret) == [nil, nil, bob.secret], "the append carries the new taker's secret")
        #expect(!wire.wasRefused, "the platform refused an append")
    }

    // MARK: - The taker's secret (decision of 2026-12-01)

    /// Another phone took the key between the take and the append: the append is refused, and the redo takes the key
    /// back and appends with the new take's secret.
    @Test
    func aKeyTakenMeanwhileConvergesInTheRedo() async throws {
        wire.strangerTakesAfterTakes(1)
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob")
        manager.add(alice.service)
        manager.add(bob.service)

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The round should be done again", { self.registrations.count >= 4 }) else { return }
        try await settle()

        #expect(registrations.map(\.appends) == [false, true, false, true])
        #expect(registrations.map(\.takerClientSecret) == [nil, alice.secret, nil, alice.secret])
        #expect(wire.refusedAppends == 1, "only the first append is refused")
    }

    /// The key keeps being taken by another phone: the round is done once more, then the app stops.
    @Test
    func aKeyTakenMeanwhileEveryTimeStopsAfterOneRedo() async throws {
        wire.strangerTakesAfterTakes(10)
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob")
        manager.add(alice.service)
        manager.add(bob.service)

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The round should be done again", { self.registrations.count >= 4 }) else { return }

        await expectStill("once more, then stop") { self.registrations.count == 4 }
        #expect(wire.refusedAppends == 2)
    }

    /// The taker is turned off between its take and the next account's append, and its removal reaches the platform
    /// first: the append is refused, and the redo takes the key with the next account (review, 2026-12-01).
    @Test
    func aTakerTurnedOffMidRoundHandsTheKeyToTheNextInTheRedo() async throws {
        wire.answerOnRelease()
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob")
        let carol = try makeAccount("carol")
        [alice, bob, carol].forEach { manager.add($0.service) }

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Alice should take the key", { self.wire.requests.count == 1 }) else { return }
        wire.releaseAnswer()
        guard await waitUntil("Bob's append should be on its way", { self.wire.requests.count == 2 }) else { return }
        // The stub answers one request at a time, so the platform is told of Alice's removal directly; her own
        // request comes after Bob's answer and changes nothing then.
        alice.userSettings.account.enableNotifications = false
        wire.takerRemovesTheKey(Self.deviceToken.base64EncodedString())
        wire.releaseAnswer()
        wire.stopHoldingAnswers() // Before Bob's answer reaches the round: the main actor is the test's until it waits.
        guard await waitUntil("The redo should register Bob and Carol", { self.registrations.count == 4 }) else { return }
        try await settle()

        #expect(registrations.map(\.account) == [alice.userID, bob.userID, bob.userID, carol.userID])
        #expect(registrations.map(\.appends) == [false, true, false, true])
        #expect(registrations.map(\.takerClientSecret) == [nil, alice.secret, nil, bob.secret])
        #expect(wire.refusedAppends == 1)
    }

    /// A 409 that ends the round leaves the accounts after it without a row: they are registered again once after the
    /// pause and at the next activation, not only at the next launch, and never in a loop (review, 2026-12-01).
    @Test
    func aConflictThatPersistsIsRetriedLater() async throws {
        wire.answerAppends(with: Array(repeating: .conflict("/errors/push-append-taker-mismatch"), count: 20))
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob")
        manager.add(alice.service)
        manager.add(bob.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The refused round should pause", { self.registrations.count == 4 && self.pauses.waitingCount == 1 }) else { return }

        pauses.releaseOldest()
        guard await waitUntil("The paused retry should run the round again", { self.registrations.count == 8 }) else { return }
        await expectStill("one retry after the pause") { self.registrations.count == 8 && self.pauses.waitingCount == 0 }

        didBecomeActive.send()
        guard await waitUntil("The activation should retry", { self.registrations.count == 12 }) else { return }
        await expectStill("one retry per activation") { self.registrations.count == 12 }
    }

    #if DEBUG
    /// Two registries in one round: each append carries its own registry's taker's secret.
    @Test
    func eachAppendCarriesItsOwnRegistrysTakerSecret() async throws {
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob", server: "localhost")
        let carol = try makeAccount("carol")
        let dave = try makeAccount("dave", server: "localhost")
        [alice, bob, carol, dave].forEach { manager.add($0.service) }

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Every account should register", { Set(self.registrations.map(\.account)).count == 4 }) else { return }
        try await settle()

        #expect(registrations.map(\.account) == [alice.userID, bob.userID, carol.userID, dave.userID])
        #expect(registrations.map(\.appends) == [false, false, true, true])
        #expect(registrations.map(\.takerClientSecret) == [nil, nil, alice.secret, bob.secret])
        #expect(!wire.wasRefused, "the platform refused an append")
    }
    #endif

    /// An account that sends nothing (its secret couldn't be read) leaves the key to the next one.
    @Test
    func aSkippedFirstAccountLeavesTheKeyToTheNext() async throws {
        let aaron = try makeAccount("aaron", hasSecret: false)
        let bob = try makeAccount("bob")
        manager.add(aaron.service)
        manager.add(bob.service)

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Bob should register", { !self.registrations.isEmpty }) else { return }
        try await settle()

        #expect(registrations.map(\.account) == [bob.userID])
        #expect(registrations.map(\.appends) == [false])
    }

    #if DEBUG
    /// Each platform has its own registry (a Debug build's dev-stack account talks to the dev stack): one account
    /// takes the key on each.
    @Test
    func eachPlatformHasItsOwnTaker() async throws {
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob")
        let carol = try makeAccount("carol", server: "localhost")
        [alice, bob, carol].forEach { manager.add($0.service) }

        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Every account should register", { Set(self.registrations.map(\.account)).count == 3 }) else { return }

        #expect(registrations.map(\.account) == [alice.userID, bob.userID, carol.userID])
        #expect(registrations.map(\.appends) == [false, true, false])
        #expect(registrations.map(\.takerClientSecret) == [nil, alice.secret, nil])
    }
    #endif

    /// Notifications coming on for an account put it on the key through the manager's round, beside the others.
    @Test
    func turningNotificationsOnStartsARound() async throws {
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob", isEnabled: false)
        manager.add(alice.service)
        manager.add(bob.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Alice should register", { !self.registrations.isEmpty }) else { return }
        try await settle()
        #expect(registrations.map(\.account) == [alice.userID], "an account turned off isn't registered")
        let before = registrations.count

        bob.userSettings.account.enableNotifications = true
        guard await waitUntil("Both accounts should register again", { Set(self.registrations.dropFirst(before).map(\.account)).count == 2 }) else { return }

        let round = Array(registrations.dropFirst(before))
        #expect(round.map(\.account) == [alice.userID, bob.userID])
        #expect(round.map(\.appends) == [false, true])
        #expect(round.map(\.takerClientSecret) == [nil, alice.secret])
    }

    // MARK: - Retrying a failed round (review, 2026-11-29)

    /// A registration that failed is tried again when the app next becomes active, once.
    @Test
    func aFailedRoundIsRetriedWhenTheAppBecomesActive() async throws {
        wire.answerTakes(with: [.status(503)])
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Alice should register", { !self.registrations.isEmpty }) else { return }
        try await settle() // The round ends with the answer.

        didBecomeActive.send()
        guard await waitUntil("Alice should register again", { self.registrations.count == 2 }) else { return }
        try await settle()
        // That round succeeded: becoming active again registers nothing more.
        didBecomeActive.send()
        try await settle()

        #expect(registrations.map(\.appends) == [false, false])
    }

    @Test
    func aRoundThatSucceededIsNotRetriedWhenTheAppBecomesActive() async throws {
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Alice should register", { !self.registrations.isEmpty }) else { return }
        try await settle()

        didBecomeActive.send()
        try await settle()

        #expect(registrations.count == 1)
    }

    // The pauses below end when the test releases them (`pauses`), never by the clock; "nothing more happens" is
    // checked for a whole second, far longer than the manager takes to act.

    /// While the app stays active, a failed round is tried once more after a pause, and never again on its own.
    @Test
    func aFailedRoundIsRetriedOnceAfterAPause() async throws {
        wire.answerTakes(with: Array(repeating: .status(503), count: 10))
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The failed round should pause", { self.pauses.waitingCount == 1 }) else { return }

        pauses.releaseOldest()

        guard await waitUntil("Alice should register again after the pause", { self.registrations.count == 2 }) else { return }
        await expectStill("one retry after the pause, then the next activation") {
            self.registrations.count == 2 && self.pauses.waitingCount == 0
        }
    }

    @Test
    func thePausedRetryWaitsForTheAppToBeActive() async throws {
        wire.answerTakes(with: [.status(503)])
        isAppActive = false
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The failed round should pause", { self.pauses.waitingCount == 1 }) else { return }

        pauses.releaseOldest() // In the background.
        await expectStill("in the background the retry waits for the app to become active") { self.registrations.count == 1 }

        isAppActive = true
        didBecomeActive.send()
        guard await waitUntil("The next activation should retry", { self.registrations.count == 2 }) else { return }
    }

    /// A wake in the background doesn't use up the paused retry: when the activation's retry fails again, the pause
    /// still follows it (review, round 2).
    @Test
    func aPausedRetrySurvivesABackgroundWake() async throws {
        wire.answerTakes(with: [.status(503), .status(503)])
        isAppActive = false
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The failed round should pause", { self.pauses.waitingCount == 1 }) else { return }
        pauses.releaseOldest() // In the background.
        await expectStill("the pause retried in the background") { self.registrations.count == 1 }

        isAppActive = true
        didBecomeActive.send() // Fails again.

        guard await waitUntil("The activation's failure should pause again", { self.pauses.waitingCount == 1 }) else { return }
        pauses.releaseOldest()
        guard await waitUntil("The paused retry should follow", { self.registrations.count == 3 }) else { return }
    }

    /// A round that succeeded before the pause ended leaves nothing to retry.
    @Test
    func aPausedRetryDoesNotFireAfterARoundSucceeded() async throws {
        wire.answerTakes(with: [.status(503)])
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The failed round should pause", { self.pauses.waitingCount == 1 }) else { return }

        didBecomeActive.send() // Retries, and succeeds.
        guard await waitUntil("The retry should succeed", { self.registrations.count == 2 && !self.manager.isSpiralPushRetryPending }) else { return }
        pauses.releaseOldest()

        await expectStill("the pause fired after a round had succeeded") { self.registrations.count == 2 }
    }

    /// A newer failure moves the pause: the older one's end must not retry early.
    @Test
    func aNewerFailureReplacesThePausedRetry() async throws {
        wire.answerTakes(with: [.status(503), .status(503)])
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The failed round should pause", { self.pauses.waitingCount == 1 }) else { return }
        didBecomeActive.send() // Fails again, and pauses anew.
        guard await waitUntil("The second failure should pause too", { self.pauses.waitingCount == 2 }) else { return }

        pauses.releaseOldest() // The first pause ends.
        await expectStill("the first pause's end retried early") { self.registrations.count == 2 }

        pauses.releaseOldest()
        guard await waitUntil("The newer pause should retry", { self.registrations.count == 3 }) else { return }
    }

    /// The last account signing out forgets what was to retry; an account signed in after it starts afresh.
    @Test
    func signingOutTheLastAccountResetsTheRetry() async throws {
        wire.answerTakes(with: [.status(503), .status(503), .status(503)])
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The failed round should pause", { self.pauses.waitingCount == 1 }) else { return }
        // The paused retry fails too, and is used up.
        pauses.releaseOldest()
        guard await waitUntil("Alice should register twice", { self.registrations.count == 2 && self.manager.isSpiralPushRetryPending }) else { return }
        await expectStill("a used-up pause paused again") { self.pauses.waitingCount == 0 }

        await signOut(alice)
        didBecomeActive.send()
        await expectStill("activation registered something with nobody signed in") { self.registrations.count == 2 }

        let bob = try makeAccount("bob")
        manager.add(bob.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Bob's failed round should pause", { self.pauses.waitingCount == 1 }) else { return }
        pauses.releaseOldest()
        guard await waitUntil("Bob's paused retry", { self.registrations.filter { $0.account == bob.userID }.count == 2 }) else { return }
    }

    /// The redo after a conflict decides the retry: a failure that persists in it is retried later.
    @Test
    func aFailureThatPersistsInTheRedoIsRetried() async throws {
        wire.answerAppends(with: [.status(503), .conflict("/errors/push-client-secret-taken"), .status(503), .conflict("/errors/push-client-secret-taken")])
        let accounts = try ["alice", "bob", "carol"].map { try makeAccount($0) }
        accounts.forEach { manager.add($0.service) }
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The round and its redo", { self.registrations.count == 6 }) else { return }
        try await settle()

        didBecomeActive.send()

        guard await waitUntil("The activation should retry", { self.registrations.count == 9 }) else { return }
    }

    /// A failure the redo got past isn't retried (review, round 3).
    @Test
    func aFailureTheRedoGotPastIsNotRetried() async throws {
        // The redo registers everyone: a 409 ending it would be retried (`aConflictThatPersistsIsRetriedLater`).
        wire.answerAppends(with: [.status(503), .conflict("/errors/push-client-secret-taken"), .status(204), .status(204)])
        let accounts = try ["alice", "bob", "carol"].map { try makeAccount($0) }
        accounts.forEach { manager.add($0.service) }
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The round and its redo", { self.registrations.count == 6 }) else { return }
        try await settle()

        didBecomeActive.send()
        try await settle()

        #expect(registrations.count == 6)
    }

    /// The last account signed out while its round was on the way: nothing is left to retry (review, round 3).
    @Test
    func aRoundThatEndsWithNobodySignedInLeavesNothingToRetry() async throws {
        wire.answerTakes(with: [.status(503)])
        wire.answerOnRelease()
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Alice should register", { !self.registrations.isEmpty }) else { return }

        manager.remove(userID: alice.userID) // Before the answer.
        wire.releaseAnswer()

        await expectStill("a retry was left for nobody") { !self.manager.isSpiralPushRetryPending && self.pauses.waitingCount == 0 }
    }

    /// The pause ends while another round is on its way: it isn't spent on nothing, and follows that round's failure.
    @Test
    func aPauseThatEndsDuringARoundFollowsIt() async throws {
        wire.answerTakes(with: [.status(503), .status(503), .status(503)])
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("The failed round should pause", { self.pauses.waitingCount == 1 }) else { return }
        wire.answerOnRelease()
        didBecomeActive.send() // A second round, its answer held.
        guard await waitUntil("Alice should register again", { self.registrations.count == 2 }) else { return }

        pauses.releaseOldest() // The pause ends during that round.
        guard await waitUntil("The pause's end should be handled", { !self.manager.isSpiralPushRetryPaused }) else { return }
        wire.releaseAnswer() // The round fails.

        // Either the pause follows the second round's failure, or (wrongly) it queued a third round behind it.
        guard await waitUntil("The pause should arm again", { self.pauses.waitingCount == 1 || self.registrations.count == 3 }) else { return }
        #expect(registrations.count == 2, "the pause fired into the round on its way")
        #expect(pauses.waitingCount == 1)

        pauses.releaseOldest()
        guard await waitUntil("The pause should retry after the second round", { self.registrations.count == 3 }) else { return }
        wire.releaseAnswer()
    }

    /// A secret the keychain couldn't read is a failure to retry: the next account takes the key meanwhile, and the
    /// retry puts the order back.
    @Test
    func aRoundWithAnUnreadableSecretIsRetried() async throws {
        let reads = Mutex(0)
        let aaron = try makeAccount("aaron") { reads.withLock { $0 += 1; return $0 > 1 } }
        let bob = try makeAccount("bob")
        manager.add(aaron.service)
        manager.add(bob.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Bob should register", { !self.registrations.isEmpty }) else { return }
        try await settle()
        #expect(registrations.map(\.account) == [bob.userID])
        #expect(registrations.map(\.appends) == [false])

        didBecomeActive.send()
        guard await waitUntil("Both should register", { self.registrations.count == 3 }) else { return }

        #expect(registrations.dropFirst().map(\.account) == [aaron.userID, bob.userID])
        #expect(registrations.dropFirst().map(\.appends) == [false, true])
    }

    /// The platform refused the registration for good (400, 403, 422): the activation doesn't retry it.
    @Test(arguments: [400, 403, 422])
    func aPermanentRefusalIsNotRetried(status: Int) async throws {
        wire.answerTakes(with: [.status(status)])
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Alice should register", { !self.registrations.isEmpty }) else { return }
        try await settle()

        didBecomeActive.send()
        try await settle()

        #expect(registrations.count == 1)
    }

    /// A 401 can outlast the token's refresh, and a 404 is what a deploy answers: both are retried (review, round 3).
    /// A 401 is sent twice by the platform client, as the SDK may be landing a refresh.
    @Test(arguments: [(401, 2), (404, 1)])
    func aTransientRefusalIsRetried(status: Int, requestsPerRound: Int) async throws {
        wire.answerTakes(with: Array(repeating: .status(status), count: requestsPerRound))
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Alice should register", { self.registrations.count == requestsPerRound }) else { return }
        try await settle()

        didBecomeActive.send()

        guard await waitUntil("Alice should register again", { self.registrations.count == requestsPerRound + 1 }) else { return }
    }

    /// A 429 is worth a retry.
    @Test
    func aRateLimitIsRetried() async throws {
        wire.answerTakes(with: [.status(429)])
        let alice = try makeAccount("alice")
        manager.add(alice.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Alice should register", { !self.registrations.isEmpty }) else { return }
        try await settle()

        didBecomeActive.send()

        guard await waitUntil("Alice should register again", { self.registrations.count == 2 }) else { return }
    }

    // MARK: - Sign-out

    /// Signing one account out calls `/remove` for that account only: the other stays on the key.
    @Test
    func signingOutOneAccountTakesOnlyThatAccountOff() async throws {
        let alice = try makeAccount("alice")
        let bob = try makeAccount("bob")
        manager.add(alice.service)
        manager.add(bob.service)
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Both accounts should register", { Set(self.registrations.map(\.account)).count == 2 }) else { return }

        await signOut(alice)
        try await settle()

        #expect(removals == [alice.userID])
        let removesThisPhonesKey = wire.requests.filter(\.isRemoval).allSatisfy { $0.pushkey == Self.deviceToken.base64EncodedString() }
        #expect(removesThisPhonesKey)
    }

    // MARK: - Helpers

    private static let deviceToken = Data("device-token".utf8)

    private struct Account {
        let userID: String
        let secret: String?
        let userSettings: UserSettings
        let service: NotificationService
    }

    /// A manager whose retry pauses end when the test releases them.
    private static func makeManager(notificationCenter: UserNotificationCenterMock,
                                    appSettings: AppSettings,
                                    pauses: PauseGate,
                                    didBecomeActive: PassthroughSubject<Void, Never>,
                                    isApplicationActive: @escaping () -> Bool) -> NotificationManager {
        NotificationManager(notificationCenter: notificationCenter,
                            appSettings: appSettings,
                            spiralPushRetryPause: { await pauses.wait() },
                            didBecomeActive: didBecomeActive.eraseToAnyPublisher(),
                            isApplicationActive: isApplicationActive)
    }

    /// An account whose platform requests reach the wire stub, told apart by headers. Without a secret, or when
    /// `readsSecret` says no: the keychain couldn't read it.
    private func makeAccount(_ name: String,
                             server: String = "example.com",
                             scope: String? = nil,
                             isEnabled: Bool = true,
                             hasSecret: Bool = true,
                             readsSecret: (() -> Bool)? = nil) throws -> Account {
        let userID = "@\(name):\(server)"
        let secret = hasSecret ? "\(name)-spiral-push-secret-\(String(repeating: "s", count: 32))" : nil
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoundURLProtocol.self]
        configuration.httpAdditionalHeaders = [RoundURLProtocol.testIDHeader: scope ?? testID,
                                               RoundURLProtocol.accountHeader: userID]
        // Each platform its own host, as each has its own registry.
        let client = try AgentPlatformClient(serverURL: #require(URL(string: "https://platform.\(server).test")),
                                             authProvider: StaticAuthTokenProvider(token: "mat_\(name)"),
                                             urlSession: URLSession(configuration: configuration))
        let userSettings = appSettings.userSettings(for: userID)
        userSettings.account.enableNotifications = isEnabled
        let service = NotificationService(clientProxy: ClientProxyMock(.init(userID: userID)),
                                          userSettings: userSettings,
                                          agentPlatformService: AgentPlatformService(client: client),
                                          spiralPushSecret: { (readsSecret?() ?? true) ? secret : nil })
        return Account(userID: userID, secret: secret, userSettings: userSettings, service: service)
    }

    /// As `UserSessionManager.logout(userID:)`: the account's teardown, then its removal from the manager.
    private func signOut(_ account: Account) async {
        await account.service.tearDown()
        manager.remove(userID: account.userID)
    }

    private var wire: RoundWire {
        RoundWire(testID: testID)
    }

    private var registrations: [Registration] {
        registrations(in: testID)
    }

    private func registrations(in scope: String) -> [Registration] {
        RoundWire(testID: scope).requests.compactMap(\.registration)
    }

    private var removals: [String] {
        wire.requests.filter(\.isRemoval).map(\.account)
    }

    /// Polls `condition`, recording an issue when it isn't met in time.
    private func waitUntil(_ comment: Comment, timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        Issue.record(comment)
        return false
    }

    /// Checks `condition` holds for a whole second: something the manager would do happens within milliseconds.
    private func expectStill(_ comment: Comment, _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < deadline {
            guard condition() else {
                Issue.record(comment)
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Room for a request that shouldn't come.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(500))
    }
}

// MARK: - The wire

/// A `POST /me/push-devices` as it reached the wire.
private nonisolated struct Registration {
    let account: String
    let pushkey: String?
    let appID: String?
    let clientSecret: String?
    /// `append: true`; absent or `false` takes the key.
    let appends: Bool
    let takerClientSecret: String?
}

/// One test's view of the stub's record.
private nonisolated struct RoundWire {
    let testID: String

    var requests: [RoundURLProtocol.Request] {
        RoundURLProtocol.state.withLock { $0[testID]?.requests ?? [] }
    }

    var events: [RoundURLProtocol.Event] {
        RoundURLProtocol.state.withLock { $0[testID]?.events ?? [] }
    }

    /// The answers the next appended registrations get, in order; every other request gets a 204.
    func answerAppends(with answers: [RoundURLProtocol.Answer]) {
        RoundURLProtocol.state.withLock { $0[testID, default: .init()].appendAnswers = answers }
    }

    /// From now on each answer waits for `releaseAnswer()`, instead of the stub's short hold.
    func answerOnRelease() {
        let gate = DispatchSemaphore(value: 0)
        RoundURLProtocol.state.withLock { $0[testID, default: .init()].answerGate = gate }
    }

    /// Lets the oldest held answer through.
    func releaseAnswer() {
        RoundURLProtocol.state.withLock { $0[testID]?.answerGate }?.signal()
    }

    /// The answers the next registrations without `append` get, in order.
    func answerTakes(with answers: [RoundURLProtocol.Answer]) {
        RoundURLProtocol.state.withLock { $0[testID, default: .init()].takeAnswers = answers }
    }

    /// Requests made from now on are answered at once; the one held stays held until `releaseAnswer()`.
    func stopHoldingAnswers() {
        RoundURLProtocol.state.withLock { $0[testID]?.answerGate = nil }
    }

    /// The key's taker removed its row (turned off, signed out), on every registry: the key has no taker.
    func takerRemovesTheKey(_ pushkey: String) {
        RoundURLProtocol.state.withLock { state in
            guard var test = state[testID] else { return }
            test.takers = test.takers.filter { !$0.key.hasSuffix("|\(pushkey)") }
            state[testID] = test
        }
    }

    /// Another phone takes the key right after each of the next `count` takes.
    func strangerTakesAfterTakes(_ count: Int) {
        RoundURLProtocol.state.withLock { $0[testID, default: .init()].strangerTakesLeft = count }
    }

    /// The appends the stub refused for a taker's secret that isn't the last take's.
    var refusedAppends: Int {
        RoundURLProtocol.state.withLock { $0[testID]?.takerMismatches ?? 0 }
    }

    var wasRefused: Bool {
        refusedAppends > 0
    }
}

/// Records every request of a test, told apart by headers, and answers it: a 204, or the next queued answer for a
/// registration with `append: true`. It holds each answer a moment (50 ms), so requests made at once overlap on the
/// record, or until the test releases it (`RoundWire.answerOnRelease()`). Like the backend, it remembers the key's
/// taker (the last take answered 204, forgotten when that account removes the key) and refuses an append whose
/// `taker_client_secret` isn't the taker's with `409 /errors/push-append-taker-mismatch`.
private nonisolated class RoundURLProtocol: URLProtocol {
    struct Request {
        let account: String
        let path: String
        let body: Data

        var json: [String: Any] {
            (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        }

        var isRemoval: Bool {
            path == "/api/v1/me/push-devices/remove"
        }

        var pushkey: String? {
            json["pushkey"] as? String
        }

        var registration: Registration? {
            guard path == "/api/v1/me/push-devices" else { return nil }
            let json = json
            return Registration(account: account,
                                pushkey: json["pushkey"] as? String,
                                appID: json["app_id"] as? String,
                                clientSecret: json["client_secret"] as? String,
                                appends: json["append"] as? Bool == true,
                                takerClientSecret: json["taker_client_secret"] as? String)
        }
    }

    enum Event: Equatable {
        case started(Int)
        case answered(Int)
    }

    enum Answer {
        case status(Int)
        case conflict(String)
    }

    struct TestState {
        var requests: [Request] = []
        var events: [Event] = []
        var appendAnswers: [Answer] = []
        var takeAnswers: [Answer] = []
        /// Set: each answer waits for the test to release it.
        var answerGate: DispatchSemaphore?
        /// Each push key's taker, by registry and key: its account and `client_secret`. A fresh key has none.
        var takers: [String: (account: String, clientSecret: String?)] = [:]
        var strangerTakesLeft = 0
        var takerMismatches = 0

        /// The backend's rule: a take makes its account the key's taker; an append is refused unless its
        /// `taker_client_secret` (at least 32 characters) is the taker's; the taker removing the key leaves it none.
        mutating func answer(_ request: Request, key: String) -> Answer {
            let isAppend = request.registration?.appends == true
            let isTake = request.registration?.appends == false
            let answer: Answer = if isAppend, !appendAnswers.isEmpty {
                appendAnswers.removeFirst()
            } else if isTake, !takeAnswers.isEmpty {
                takeAnswers.removeFirst()
            } else if isAppend, !isTakers(request.registration?.takerClientSecret, of: key) {
                .conflict(RoundURLProtocol.takerMismatch)
            } else {
                .status(204)
            }
            if case .conflict(RoundURLProtocol.takerMismatch) = answer {
                takerMismatches += 1
            }
            if isTake, case .status(204) = answer {
                takers[key] = (request.account, request.registration?.clientSecret)
                if strangerTakesLeft > 0 {
                    strangerTakesLeft -= 1
                    takers[key] = ("@stranger:example.com", "stranger-spiral-push-secret-\(String(repeating: "x", count: 32))")
                }
            } else if request.isRemoval, takers[key]?.account == request.account {
                takers[key] = nil
            }
            return answer
        }

        private func isTakers(_ secret: String?, of key: String) -> Bool {
            guard let secret, secret.count >= 32, let taker = takers[key] else { return false }
            return taker.clientSecret == secret
        }
    }

    static let takerMismatch = "/errors/push-append-taker-mismatch"
    static let testIDHeader = "X-Test-ID"
    static let accountHeader = "X-Test-Account"
    static let state = Mutex<[String: TestState]>([:])

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let testID = request.value(forHTTPHeaderField: Self.testIDHeader) ?? ""
        let recorded = Request(account: request.value(forHTTPHeaderField: Self.accountHeader) ?? "",
                               path: url.path(),
                               body: Self.bodyData(of: request))
        let (index, gate) = Self.state.withLock { state in
            var test = state[testID, default: .init()]
            let index = test.requests.count
            test.requests.append(recorded)
            test.events.append(.started(index))
            state[testID] = test
            return (index, test.answerGate)
        }

        if let gate {
            _ = gate.wait(timeout: .now() + 10)
        } else {
            Thread.sleep(forTimeInterval: 0.05)
        }

        // Decided once the answer is let through, against the registry as it is then.
        let answer = Self.state.withLock { state in
            var test = state[testID, default: .init()]
            let answer = test.answer(recorded, key: "\(url.host() ?? "")|\(recorded.pushkey ?? "")")
            state[testID] = test
            return answer
        }

        let (status, body): (Int, Data) = switch answer {
        case .status(let status):
            (status, status == 204 ? Data() : Self.problem(type: "/errors/x", status: status))
        case .conflict(let type):
            (409, Self.problem(type: type, status: 409))
        }
        var headers: [String: String] = [:]
        if !body.isEmpty {
            headers["Content-Type"] = "application/problem+json"
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        Self.state.withLock { $0[testID]?.events.append(.answered(index)) }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { }

    private static func problem(type: String, status: Int) -> Data {
        Data(#"{"type":"\#(type)","title":"x","status":\#(status),"detail":"x"}"#.utf8)
    }

    /// URLSession hands a protocol the body as a stream, not as `httpBody`; read it to the end.
    private static func bodyData(of request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

// MARK: - The pauses

/// Stands in for the manager's retry pause: each one ends when the test releases it, oldest first.
@MainActor
private final class PauseGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// The pauses that haven't ended, the manager's cancelled ones included.
    var waitingCount: Int {
        waiters.count
    }

    func wait() async {
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Ends every pause still held, at the test's end.
    func releaseAll() {
        let held = waiters
        waiters.removeAll()
        held.forEach { $0.resume() }
    }

    func releaseOldest() {
        guard !waiters.isEmpty else {
            Issue.record("No pause to release")
            return
        }
        waiters.removeFirst().resume()
    }
}
