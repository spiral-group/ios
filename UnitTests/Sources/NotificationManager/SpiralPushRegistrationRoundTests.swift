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
// 1.0.5 (RELEASE-1.0.5 «The push round takes the key at every launch»): once the phone knows the key's taker, a round
// keeps the key. The taker refreshes its row with `append` and its own secret as the taker's, the others append beside
// it, and only a 409 takes the key. So a round cut short (the app suspended, the network gone) leaves every account's
// row where it was. The stub keeps each key's rows to show it.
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
    /// The secrets of the accounts signed in on the phone, as the keychain holds them for the manager.
    private let keychain = TestKeychain()
    private var manager: NotificationManager!

    init() {
        notificationCenter.authorizationStatusReturnValue = .authorized
        notificationCenter.deliveredNotificationsReturnValue = []
        notificationCenter.requestAuthorizationOptionsReturnValue = true // Notifications turned on ask for it.
        manager = Self.makeManager(notificationCenter: notificationCenter,
                                   appSettings: appSettings,
                                   pauses: pauses,
                                   keychain: keychain,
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
                                           keychain: keychain,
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
        try await settle() // Bob's answer.

        let round = Array(registrations.dropFirst(before).prefix(2))
        #expect(round.map(\.appends) == [true, true], "a new round: the taker keeps the key, then the other appends")
        #expect(round.map(\.account) == [alice.userID, bob.userID])
        #expect(round.map(\.takerClientSecret) == [alice.secret, alice.secret], "the added account appends with the taker's secret")
        #expect(!wire.wasRefused, "the platform refused an append")
        #expect(wire.owners(of: Self.pushkey) == [alice.userID, bob.userID])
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
        #expect(!wire.wasRefused, "the account left tried to keep a key it didn't take")
        #expect(wire.owners(of: Self.pushkey) == [staying.userID])
        #expect(!appSettings.spiralPushTakers.values.contains { $0.userID == leaving.userID }, "the phone still names an account signed out")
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

        // A retry starts with the taker keeping the key (refused), then takes it and appends (refused): three each.
        pauses.releaseOldest()
        guard await waitUntil("The paused retry should run the round again", { self.registrations.count == 7 }) else { return }
        await expectStill("one retry after the pause") { self.registrations.count == 7 && self.pauses.waitingCount == 0 }
        #expect(registrations[4...].map(\.appends) == [true, false, true])

        didBecomeActive.send()
        guard await waitUntil("The activation should retry", { self.registrations.count == 10 }) else { return }
        await expectStill("one retry per activation") { self.registrations.count == 10 }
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

        // One registry after the other.
        #expect(registrations.map(\.account) == [alice.userID, carol.userID, bob.userID, dave.userID])
        #expect(registrations.map(\.appends) == [false, true, false, true])
        #expect(registrations.map(\.takerClientSecret) == [nil, alice.secret, nil, bob.secret])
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
        #expect(round.map(\.appends) == [true, true], "the taker keeps the key")
        #expect(round.map(\.takerClientSecret) == [alice.secret, alice.secret])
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

    /// A secret the keychain couldn't read is a failure to retry: the next account takes the key meanwhile, and keeps
    /// it in the retry, which appends the other beside it.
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
        try await settle() // Aaron's answer.

        #expect(registrations.dropFirst().map(\.account) == [bob.userID, aaron.userID])
        #expect(registrations.dropFirst().map(\.appends) == [true, true])
        #expect(registrations.dropFirst().map(\.takerClientSecret) == [bob.secret, bob.secret])
        #expect(wire.owners(of: Self.pushkey) == [aaron.userID, bob.userID])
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

    // MARK: - The known taker keeps the key (1.0.5)

    /// At the next launch the account that took the key refreshes it with `append` and its own secret, and the others
    /// append beside it: no row comes off, and nothing is refused.
    @Test
    func aRelaunchKeepsTheKeyWithTheKnownTaker() async throws {
        try await registerEveryone(["alice", "bob", "carol"])
        let before = registrations.count

        let accounts = try await relaunch(["alice", "bob", "carol"])
        guard await waitUntil("Every account should register again", { self.registrations.count == before + 3 }) else { return }
        try await settle()

        let round = Array(registrations.dropFirst(before))
        #expect(round.map(\.account) == accounts.map(\.userID))
        #expect(round.map(\.appends) == [true, true, true], "a launch took the key from the phone's other accounts")
        #expect(round.map(\.takerClientSecret) == Array(repeating: accounts[0].secret, count: 3))
        #expect(round.map(\.clientSecret) == accounts.map(\.secret))
        #expect(!wire.wasRefused, "the platform refused an append")
        #expect(wire.owners(of: Self.pushkey) == Set(accounts.map(\.userID)))
    }

    /// The app is suspended or goes offline right after the taker's registration: the other accounts keep their rows,
    /// and a retry is left for the next activation.
    @Test
    func aRoundCutShortAfterTheTakerLeavesTheOtherAccountsOnTheKey() async throws {
        try await registerEveryone(["alice", "bob", "carol"])
        let before = registrations.count
        wire.answerRegistrations(with: [.registry, .offline, .offline])

        let accounts = try await relaunch(["alice", "bob", "carol"])
        guard await waitUntil("Every account should try", { self.registrations.count == before + 3 }) else { return }
        try await settle()

        #expect(wire.owners(of: Self.pushkey) == Set(accounts.map(\.userID)), "a round cut short left accounts without a row")
        #expect(manager.isSpiralPushRetryPending)

        didBecomeActive.send()
        guard await waitUntil("The activation should register them", { self.registrations.count == before + 6 }) else { return }
        let retryAppends = registrations.suffix(3).allSatisfy(\.appends)
        #expect(retryAppends)
        #expect(!wire.wasRefused)
    }

    /// The known taker's own registration fails (a 5xx, the network): nobody takes the key in its place, so no row
    /// comes off, and the round is retried.
    @Test(arguments: ["5xx", "offline"])
    func aKnownTakerThatFailsLeavesTheKeyAsItWas(failure: String) async throws {
        try await registerEveryone(["alice", "bob", "carol"])
        let before = registrations.count
        wire.answerRegistrations(with: [failure == "offline" ? .offline : .status(503)])

        let accounts = try await relaunch(["alice", "bob", "carol"])
        guard await waitUntil("The taker should try", { self.manager.isSpiralPushRetryPending }) else { return }
        try await settle()

        #expect(registrations.dropFirst(before).map(\.account) == [accounts[0].userID], "another account took the key from the taker")
        #expect(wire.owners(of: Self.pushkey) == Set(accounts.map(\.userID)))
        #expect(manager.isSpiralPushRetryPending)

        didBecomeActive.send()
        guard await waitUntil("The activation should register them", { self.registrations.count == before + 4 }) else { return }
        #expect(registrations.suffix(3).map(\.appends) == [true, true, true])
        #expect(wire.owners(of: Self.pushkey) == Set(accounts.map(\.userID)))
    }

    /// A known taker that keeps failing doesn't hold its registry for good: at its third failure in a row the phone
    /// forgets it and the next account takes the key, so an account added meanwhile is registered (review, 2026-12-19).
    @Test
    func aKnownTakerThatKeepsFailingLeavesTheKeyToTheNextAtItsThirdFailure() async throws {
        let first = try await registerEveryone(["alice", "bob"])
        let (alice, bob) = (first[0], first[1])
        let before = registrations.count
        wire.answerRegistrations(with: [.status(503), .status(503), .status(503)])

        _ = try await relaunch(["alice", "bob"])
        guard await waitUntil("Alice should fail once", { self.registrations.count == before + 1 && self.manager.isSpiralPushRetryPending }) else { return }
        try await settle()
        let carol = try makeAccount("carol")
        manager.add(carol.service) // A second round: Alice fails again.
        guard await waitUntil("Alice should fail twice", { self.registrations.count == before + 2 }) else { return }
        try await settle()
        #expect(registrations.dropFirst(before).map(\.account) == [alice.userID, alice.userID])

        didBecomeActive.send() // A third: Alice fails again, Bob takes the key, Carol appends.
        guard await waitUntil("Carol should register", { self.wire.owners(of: Self.pushkey).contains(carol.userID) }) else { return }
        try await settle()

        let third = Array(registrations.dropFirst(before + 2))
        #expect(third.map(\.account) == [alice.userID, bob.userID, carol.userID])
        #expect(third.map(\.appends) == [true, false, true])
        #expect(third.map(\.takerClientSecret) == [alice.secret, nil, bob.secret])
        #expect(appSettings.spiralPushTakers.values.map(\.userID) == [bob.userID])
    }

    /// The known taker's secret can't be read, so it can't prove it holds the key: the next account takes it, as
    /// when no taker is known, and keeps it in the retry (review, 2026-12-19).
    @Test
    func aKnownTakerWhoseSecretIsUnreadableLeavesTheKeyToTheNext() async throws {
        try await registerEveryone(["alice", "bob", "carol"])
        let before = registrations.count
        let aliceReads = Mutex(0)

        let accounts = try await relaunch(["alice", "bob", "carol"]) { name in
            // Alice's keychain refuses her secret once.
            guard name == "alice" else { return true }
            return aliceReads.withLock { $0 += 1; return $0 > 1 }
        }
        let (alice, bob, carol) = (accounts[0], accounts[1], accounts[2])
        guard await waitUntil("Bob and Carol should register", { self.registrations.count == before + 2 }) else { return }
        try await settle()
        #expect(registrations.dropFirst(before).map(\.account) == [bob.userID, carol.userID])
        #expect(registrations.dropFirst(before).map(\.appends) == [false, true])
        #expect(manager.isSpiralPushRetryPending)

        didBecomeActive.send()
        guard await waitUntil("Every account should register", { self.registrations.count == before + 5 }) else { return }
        try await settle()
        #expect(registrations.suffix(3).map(\.account) == [bob.userID, alice.userID, carol.userID])
        #expect(registrations.suffix(3).map(\.appends) == [true, true, true])
        #expect(wire.owners(of: Self.pushkey) == Set(accounts.map(\.userID)))
    }

    /// Accounts are restored one at a time: a round can run while the known taker is signed in but not restored yet.
    /// The others append with its secret from the keychain instead of taking the key from it, and its own round
    /// follows when it is added (review, 2026-12-19).
    @Test
    func aRoundBeforeTheTakerIsRestoredAppendsBesideIt() async throws {
        let first = try await registerEveryone(["alice", "bob", "carol"])
        let alice = first[0]
        let before = registrations.count

        let restored = try await relaunch(["bob", "carol"]) // Alice is still restoring.
        guard await waitUntil("Bob and Carol should register", { self.registrations.count == before + 2 }) else { return }
        try await settle()

        let round = Array(registrations.dropFirst(before))
        #expect(round.map(\.account) == restored.map(\.userID))
        #expect(round.map(\.appends) == [true, true], "a round took the key from the taker still restoring")
        #expect(round.map(\.takerClientSecret) == [alice.secret, alice.secret])
        #expect(!wire.wasRefused)
        #expect(wire.owners(of: Self.pushkey) == Set(first.map(\.userID)))

        let restoredAlice = try makeAccount("alice")
        manager.add(restoredAlice.service)
        guard await waitUntil("Alice's round should follow", { self.registrations.count == before + 5 }) else { return }
        try await settle()
        #expect(registrations.suffix(3).map(\.account) == first.map(\.userID))
        #expect(registrations.suffix(3).map(\.appends) == [true, true, true])
        #expect(!wire.wasRefused)
        #expect(wire.owners(of: Self.pushkey) == Set(first.map(\.userID)))
    }

    /// The record names an account that isn't on the phone and has no secret in the keychain (its sign-out wasn't seen
    /// by the manager): the round takes the key without asking the registry first (recheck, 2026-12-19).
    @Test
    func aTakerNoLongerSignedInLeavesTheKeyToTheNextWithoutA409() async throws {
        let first = try await registerEveryone(["alice", "bob"])
        keychain.remove(first[0].userID) // Signed out, unseen by the manager.
        let before = registrations.count

        let accounts = try await relaunch(["bob"])
        guard await waitUntil("Bob should register", { self.registrations.count == before + 1 }) else { return }
        try await settle()

        #expect(registrations.dropFirst(before).map(\.appends) == [false], "Bob didn't take the key")
        #expect(!wire.wasRefused, "the round appended beside an account no longer signed in")
        #expect(appSettings.spiralPushTakers.values.map(\.userID) == [accounts[0].userID])
    }

    /// Beside a taker not restored yet, the append is refused (its row is gone): the phone forgets it, and the redo
    /// takes the key; when that fails too, nobody is named the taker (recheck, 2026-12-19).
    @Test
    func aRefusedAppendBesideATakerNotRestoredForgetsIt() async throws {
        let first = try await registerEveryone(["alice", "bob", "carol"])
        let (bob, carol) = (first[1], first[2])
        wire.takerRemovesTheKey(Self.pushkey)
        wire.answerRegistrations(with: [.registry, .status(503), .status(503)])
        let before = registrations.count

        _ = try await relaunch(["bob", "carol"])
        guard await waitUntil("The round and its redo", { self.registrations.count == before + 3 && self.manager.isSpiralPushRetryPending }) else { return }
        try await settle()

        let round = Array(registrations.dropFirst(before))
        #expect(round.map(\.account) == [bob.userID, bob.userID, carol.userID])
        #expect(round.map(\.appends) == [true, false, false])
        #expect(wire.refusedAppends == 1)
        #expect(appSettings.spiralPushTakers.isEmpty, "the phone still names a taker the registry refused")
    }

    /// The failures counted are in a row: a refresh that goes through between them starts the count again, so two
    /// failures, a success and two more failures take nobody's key (recheck, 2026-12-19).
    @Test
    func aSuccessBetweenFailuresStartsTheCountAgain() async throws {
        let first = try await registerEveryone(["alice", "bob"])
        let (alice, bob) = (first[0], first[1])
        wire.answerRegistrations(with: [.status(503), .status(503), .registry, .registry, .status(503), .status(503)])
        let before = registrations.count

        _ = try await relaunch(["alice", "bob"])
        guard await waitUntil("A first failure", { self.registrations.count == before + 1 && self.manager.isSpiralPushRetryPending }) else { return }
        try await settle()
        didBecomeActive.send()
        guard await waitUntil("A second failure", { self.registrations.count == before + 2 }) else { return }
        try await settle()
        didBecomeActive.send()
        guard await waitUntil("A success", { self.registrations.count == before + 4 && !self.manager.isSpiralPushRetryPending }) else { return }
        try await settle()
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("A third failure", { self.registrations.count == before + 5 && self.manager.isSpiralPushRetryPending }) else { return }
        try await settle()
        didBecomeActive.send()
        guard await waitUntil("A fourth failure", { self.registrations.count == before + 6 }) else { return }
        try await settle()

        let rounds = Array(registrations.dropFirst(before))
        #expect(rounds.map(\.account) == [alice.userID, alice.userID, alice.userID, bob.userID, alice.userID, alice.userID])
        let everyRegistrationAppends = rounds.allSatisfy(\.appends)
        #expect(everyRegistrationAppends, "the key was taken from the taker after failures that weren't in a row")
        #expect(appSettings.spiralPushTakers.values.map(\.userID) == [alice.userID])
        #expect(wire.owners(of: Self.pushkey) == [alice.userID, bob.userID])
    }

    /// The taker's restore fails, so it is never added: its removal still drops it from the record, and the next round
    /// takes the key without a 409 (recheck, 2026-12-19).
    @Test
    func aTakerWhoseRestoreFailsIsForgotten() async throws {
        let first = try await registerEveryone(["alice", "bob"])
        let alice = first[0]
        let before = registrations.count
        _ = try await relaunch(["bob"])
        guard await waitUntil("Bob should register beside Alice", { self.registrations.count == before + 1 }) else { return }
        try await settle()

        // As `UserSessionManager.restoreUserSession(userID:)` when the store fails: its data and secret go.
        keychain.remove(alice.userID)
        manager.remove(userID: alice.userID)

        #expect(!appSettings.spiralPushTakers.values.contains { $0.userID == alice.userID }, "the phone still names an account whose restore failed")
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Bob should take the key", { self.registrations.count == before + 2 }) else { return }
        try await settle()
        #expect(registrations.last?.appends == false)
        #expect(!wire.wasRefused)
    }

    /// The known taker turned its notifications off, so its row came off: the round takes the key without asking the
    /// registry first, the phone knows the new taker, and the old one appends beside it when it turns them on again
    /// (review, 2026-12-19).
    @Test
    func aTakerWithItsNotificationsOffLeavesTheKeyToTheNext() async throws {
        let first = try await registerEveryone(["alice", "bob"])
        first[0].userSettings.account.enableNotifications = false
        guard await waitUntil("Alice's row should come off", { self.wire.owners(of: Self.pushkey) == [first[1].userID] }) else { return }
        try await settle()
        #expect(appSettings.spiralPushTakers.values.map(\.userID) == [first[0].userID], "the phone forgot the taker")
        let before = registrations.count

        let accounts = try await relaunch(["alice", "bob"], turnedOff: ["alice"])
        let (alice, bob) = (accounts[0], accounts[1])
        guard await waitUntil("Bob should register", { self.registrations.count == before + 1 }) else { return }
        try await settle()
        #expect(registrations.dropFirst(before).map(\.account) == [bob.userID])
        #expect(registrations.dropFirst(before).map(\.appends) == [false], "Bob didn't take the key")
        #expect(!wire.wasRefused, "the round appended beside a taker whose row was gone")
        #expect(appSettings.spiralPushTakers.values.map(\.userID) == [bob.userID])

        alice.userSettings.account.enableNotifications = true
        guard await waitUntil("Both should register", { self.registrations.count == before + 3 }) else { return }
        try await settle()
        #expect(registrations.suffix(2).map(\.account) == [bob.userID, alice.userID])
        #expect(registrations.suffix(2).map(\.appends) == [true, true])
        #expect(appSettings.spiralPushTakers.values.map(\.userID) == [bob.userID])
        #expect(wire.owners(of: Self.pushkey) == [alice.userID, bob.userID])
    }

    /// The registry no longer has the phone's taker (its session ended and the sweep took its row, or another phone
    /// took the key): its refresh is refused, so the round takes the key and appends the others.
    @Test(arguments: [false, true])
    func aStaleTakerTakesTheKeyAfterA409(strangerTookTheKey: Bool) async throws {
        try await registerEveryone(["alice", "bob", "carol"])
        let before = registrations.count
        if strangerTookTheKey {
            wire.strangerTakesTheKey(Self.pushkey)
        } else {
            wire.takerRemovesTheKey(Self.pushkey)
        }

        let accounts = try await relaunch(["alice", "bob", "carol"])
        guard await waitUntil("The round should take the key and register everyone", { self.registrations.count == before + 4 }) else { return }
        try await settle()

        let round = Array(registrations.dropFirst(before))
        let (alice, bob, carol) = (accounts[0], accounts[1], accounts[2])
        #expect(round.map(\.account) == [alice.userID, alice.userID, bob.userID, carol.userID])
        #expect(round.map(\.appends) == [true, false, true, true], "a refused refresh, then the take")
        #expect(round.map(\.takerClientSecret) == [alice.secret, nil, alice.secret, alice.secret])
        #expect(wire.refusedAppends == 1)
        #expect(wire.owners(of: Self.pushkey) == Set(accounts.map(\.userID)), "the stranger's row stays, or an account has none")
    }

    /// Rounds asked for at once (a token, an account added) run one after another, and none takes the key.
    @Test
    func roundsAskedForAtOnceRunOneAfterAnotherAndKeepTheKey() async throws {
        let accounts = try await registerEveryone(["alice", "bob"])
        let before = registrations.count
        let carol = try makeAccount("carol")

        let token = Task { await manager.register(with: Self.deviceToken) }
        manager.add(carol.service)
        await token.value
        guard await waitUntil("Carol should register", { self.wire.owners(of: Self.pushkey).contains(carol.userID) }) else { return }
        try await settle()

        let later = registrations.dropFirst(before)
        let laterAppends = later.allSatisfy(\.appends)
        let laterCarryTheTakersSecret = later.allSatisfy { $0.takerClientSecret == accounts[0].secret }
        #expect(laterAppends, "a round took the key")
        #expect(laterCarryTheTakersSecret)
        #expect(!wire.wasRefused)
        #expect(wire.owners(of: Self.pushkey) == Set((accounts + [carol]).map(\.userID)))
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

    /// Signing out an account that isn't the taker: the taker keeps the key, and the others keep their rows.
    @Test
    func signingOutAnotherAccountKeepsTheKeyWithItsTaker() async throws {
        let accounts = try await registerEveryone(["alice", "bob", "carol"])
        let (alice, bob, carol) = (accounts[0], accounts[1], accounts[2])
        let before = registrations.count

        await signOut(bob)
        guard await waitUntil("Alice and Carol should register again", { self.registrations.count == before + 2 }) else { return }
        try await settle()

        let round = Array(registrations.dropFirst(before))
        #expect(round.map(\.account) == [alice.userID, carol.userID])
        #expect(round.map(\.appends) == [true, true], "signing out an account took the key")
        #expect(wire.owners(of: Self.pushkey) == [alice.userID, carol.userID])
    }

    /// The taker signs out: the next account takes the key, and the phone knows it as the taker from then on, so the
    /// next launch keeps the key with it.
    @Test
    func theAccountThatTakesTheKeyAfterTheTakerSignsOutKeepsIt() async throws {
        let accounts = try await registerEveryone(["alice", "bob", "carol"])
        let (alice, bob, carol) = (accounts[0], accounts[1], accounts[2])
        await signOut(alice)
        guard await waitUntil("Bob and Carol should register", { self.wire.owners(of: Self.pushkey) == [bob.userID, carol.userID] && self.registrations.count == 5 }) else { return }
        try await settle()
        #expect(registrations.suffix(2).map(\.appends) == [false, true])
        let before = registrations.count

        _ = try await relaunch(["bob", "carol"])
        guard await waitUntil("Bob and Carol should register again", { self.registrations.count == before + 2 }) else { return }
        try await settle()

        #expect(registrations.dropFirst(before).map(\.account) == [bob.userID, carol.userID])
        #expect(registrations.dropFirst(before).map(\.appends) == [true, true])
        #expect(!wire.wasRefused)
        #expect(wire.owners(of: Self.pushkey) == [bob.userID, carol.userID])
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
    private static let pushkey = deviceToken.base64EncodedString()

    private struct NotRegistered: Error { }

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
                                    keychain: TestKeychain,
                                    didBecomeActive: PassthroughSubject<Void, Never>,
                                    isApplicationActive: @escaping () -> Bool) -> NotificationManager {
        NotificationManager(notificationCenter: notificationCenter,
                            appSettings: appSettings,
                            spiralPushRetryPause: { await pauses.wait() },
                            didBecomeActive: didBecomeActive.eraseToAnyPublisher(),
                            isApplicationActive: isApplicationActive,
                            storedSpiralPushSecret: { keychain.secret(of: $0) })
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
        if let secret {
            keychain.store(secret, of: userID) // Signed in.
        }
        let userSettings = appSettings.userSettings(for: userID)
        userSettings.account.enableNotifications = isEnabled
        let service = NotificationService(clientProxy: ClientProxyMock(.init(userID: userID)),
                                          userSettings: userSettings,
                                          agentPlatformService: AgentPlatformService(client: client),
                                          spiralPushSecret: { (readsSecret?() ?? true) ? secret : nil })
        return Account(userID: userID, secret: secret, userSettings: userSettings, service: service)
    }

    /// Signs the accounts in and waits until each has its row on the key.
    @discardableResult
    private func registerEveryone(_ names: [String]) async throws -> [Account] {
        let accounts = try names.map { try makeAccount($0) }
        accounts.forEach { manager.add($0.service) }
        await manager.register(with: Self.deviceToken)
        guard await waitUntil("Every account should register", { self.wire.owners(of: Self.pushkey) == Set(accounts.map(\.userID)) }) else {
            throw NotRegistered()
        }
        try await settle()
        return accounts
    }

    /// As the next launch: a new manager and new services for the same accounts, with what the phone keeps (the
    /// settings, the secrets) and the platform's registry as they were.
    /// `names` are the accounts restored so far; `turnedOff` the ones with their notifications off.
    private func relaunch(_ names: [String], turnedOff: Set<String> = [], readsSecret: ((String) -> Bool)? = nil) async throws -> [Account] {
        manager = Self.makeManager(notificationCenter: notificationCenter,
                                   appSettings: appSettings,
                                   pauses: pauses,
                                   keychain: keychain,
                                   didBecomeActive: didBecomeActive) { [weak self] in self?.isAppActive ?? false }
        let accounts = try names.map { name in
            try makeAccount(name, isEnabled: !turnedOff.contains(name), readsSecret: readsSecret.map { reads in { reads(name) } })
        }
        accounts.forEach { manager.add($0.service) }
        await manager.register(with: Self.deviceToken)
        return accounts
    }

    /// As `UserSessionManager.logout(userID:)`: the account's teardown, then its removal from the manager.
    private func signOut(_ account: Account) async {
        await account.service.tearDown()
        keychain.remove(account.userID) // As `UserSessionStore.logout(userID:)`.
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
            try? await Task.sleep(for: .milliseconds(5))
        }
        Issue.record(comment)
        return false
    }

    /// Checks `condition` holds for a while: something the manager would do happens within milliseconds.
    private func expectStill(_ comment: Comment, _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(300)
        while ContinuousClock.now < deadline {
            guard condition() else {
                Issue.record(comment)
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Room for a request that shouldn't come: the wire has been quiet for a while, longer when an answer is still out
    /// (on its way, or held by the test). A round's own requests follow each other within milliseconds.
    private func settle() async throws {
        var (events, quietSince) = (wire.events, ContinuousClock.now)
        while ContinuousClock.now - quietSince < .milliseconds(events.count.isMultiple(of: 2) ? 150 : 500) {
            try await Task.sleep(for: .milliseconds(10))
            if wire.events != events {
                (events, quietSince) = (wire.events, .now)
            }
        }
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

    /// The key's taker's row is gone (turned off, signed out, its session ended), on every registry: the key has no
    /// taker.
    func takerRemovesTheKey(_ pushkey: String) {
        RoundURLProtocol.state.withLock { state in
            guard var test = state[testID] else { return }
            for (key, taker) in test.takers where key.hasSuffix("|\(pushkey)") {
                test.rows[key]?.remove(taker.account)
                test.takers[key] = nil
            }
            state[testID] = test
        }
    }
    
    /// Another phone takes the key now, on every registry the phone registered it with.
    func strangerTakesTheKey(_ pushkey: String) {
        RoundURLProtocol.state.withLock { state in
            guard var test = state[testID] else { return }
            for key in test.rows.keys where key.hasSuffix("|\(pushkey)") {
                test.takeAsStranger(key)
            }
            state[testID] = test
        }
    }
    
    /// The answers the next registrations get, takes and appends alike; `.registry` for the registry's rule.
    func answerRegistrations(with answers: [RoundURLProtocol.Answer]) {
        RoundURLProtocol.state.withLock { $0[testID, default: .init()].registrationAnswers = answers }
    }
    
    /// The accounts the platform pushes to on the key, on every registry.
    func owners(of pushkey: String) -> Set<String> {
        RoundURLProtocol.state.withLock { state in
            (state[testID]?.rows ?? [:]).filter { $0.key.hasSuffix("|\(pushkey)") }.values.reduce(into: Set<String>()) { $0.formUnion($1) }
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
/// registration with `append: true`. It holds each answer a moment (20 ms), so requests made at once overlap on the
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
        /// The connection drops: no answer reaches the app.
        case offline
        /// What the registry's rule answers (`TestState.answer`).
        case registry
    }

    struct TestState {
        var requests: [Request] = []
        var events: [Event] = []
        var appendAnswers: [Answer] = []
        var takeAnswers: [Answer] = []
        /// The answers the next registrations get, takes and appends alike, before the two queues above.
        var registrationAnswers: [Answer] = []
        /// Each push key's rows, by registry and key: the accounts the platform pushes to.
        var rows: [String: Set<String>] = [:]
        /// Set: each answer waits for the test to release it.
        var answerGate: DispatchSemaphore?
        /// Each push key's taker, by registry and key: its account and `client_secret`. A fresh key has none.
        var takers: [String: (account: String, clientSecret: String?)] = [:]
        var strangerTakesLeft = 0
        var takerMismatches = 0

        /// The backend's rule: a take makes its account the key's taker and deletes every other row of the key; an
        /// append is refused unless its `taker_client_secret` (at least 32 characters) is the taker's, and keeps the
        /// other rows (the taker refreshes its own row so); the taker removing its row leaves the key none.
        mutating func answer(_ request: Request, key: String) -> Answer {
            let answer = nextAnswer(for: request, key: key)
            if case .conflict(RoundURLProtocol.takerMismatch) = answer {
                takerMismatches += 1
            }
            if case .status(204) = answer {
                apply(request, key: key)
            }
            return answer
        }
        
        /// The test's queued answer, else the registry's rule.
        private mutating func nextAnswer(for request: Request, key: String) -> Answer {
            let isAppend = request.registration?.appends == true
            let isTake = request.registration?.appends == false
            let queued: Answer? = if request.registration != nil, !registrationAnswers.isEmpty {
                registrationAnswers.removeFirst()
            } else if isAppend, !appendAnswers.isEmpty {
                appendAnswers.removeFirst()
            } else if isTake, !takeAnswers.isEmpty {
                takeAnswers.removeFirst()
            } else {
                nil
            }
            if let queued, !isRegistry(queued) {
                return queued
            }
            return isAppend && !isTakers(request.registration?.takerClientSecret, of: key) ? .conflict(RoundURLProtocol.takerMismatch) : .status(204)
        }
        
        private func isRegistry(_ answer: Answer) -> Bool {
            if case .registry = answer { true } else { false }
        }
        
        /// A request the platform answered with a 204, applied to the key's rows and taker.
        private mutating func apply(_ request: Request, key: String) {
            guard let registration = request.registration else {
                if request.isRemoval {
                    rows[key]?.remove(request.account)
                    if takers[key]?.account == request.account {
                        takers[key] = nil
                    }
                }
                return
            }
            guard !registration.appends else {
                rows[key, default: []].insert(request.account)
                return
            }
            takers[key] = (request.account, registration.clientSecret)
            rows[key] = [request.account]
            if strangerTakesLeft > 0 {
                strangerTakesLeft -= 1
                takeAsStranger(key)
            }
        }
        
        /// Another phone takes the key: its rows go, and the taker is the stranger.
        mutating func takeAsStranger(_ key: String) {
            takers[key] = (RoundURLProtocol.stranger, "stranger-spiral-push-secret-\(String(repeating: "x", count: 32))")
            rows[key] = [RoundURLProtocol.stranger]
        }

        private func isTakers(_ secret: String?, of key: String) -> Bool {
            guard let secret, secret.count >= 32, let taker = takers[key] else { return false }
            return taker.clientSecret == secret
        }
    }

    static let takerMismatch = "/errors/push-append-taker-mismatch"
    static let stranger = "@stranger:example.com"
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
            Thread.sleep(forTimeInterval: 0.02)
        }

        // Decided once the answer is let through, against the registry as it is then.
        let answer = Self.state.withLock { state in
            var test = state[testID, default: .init()]
            let answer = test.answer(recorded, key: "\(url.host() ?? "")|\(recorded.pushkey ?? "")")
            state[testID] = test
            return answer
        }

        let (status, body): (Int, Data)
        switch answer {
        case .status(let answered):
            (status, body) = (answered, answered == 204 ? Data() : Self.problem(type: "/errors/x", status: answered))
        case .conflict(let type):
            (status, body) = (409, Self.problem(type: type, status: 409))
        case .offline, .registry:
            Self.state.withLock { $0[testID]?.events.append(.answered(index)) }
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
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

// MARK: - The keychain

/// The secrets of the accounts signed in on the phone, as the manager reads them (never making one).
private final nonisolated class TestKeychain: Sendable {
    private let secrets = Mutex<[String: String]>([:])

    func store(_ secret: String, of userID: String) {
        secrets.withLock { $0[userID] = secret }
    }

    func remove(_ userID: String) {
        secrets.withLock { $0[userID] = nil }
    }

    func secret(of userID: String) -> String? {
        secrets.withLock { $0[userID] }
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
