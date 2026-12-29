//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, docs/DESIGNS/age-signal-check.md): the age check around the SDK's rule: what it asks the store and
// when, what it keeps on the phone, what it logs, and what a closed app stops syncing and pushing.
//

import Combine
import DeclaredAgeRange
import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

/// A store that answers what the test says, and counts what it is asked.
final class FakeAgeStore: AgeStoreProtocol {
    var lawAnswer: SpiralAgeLaw
    var ageAnswer: SpiralAgeAnswer
    private(set) var lawQuestions = 0
    private(set) var ageQuestions = 0
    /// How long the person takes over the store's sheet.
    var ageDelay = Duration.zero
    
    init(law: SpiralAgeLaw = .applies, age: SpiralAgeAnswer = .shared(lowerBound: 18, upperBound: nil)) {
        lawAnswer = law
        ageAnswer = age
    }
    
    func law() async -> SpiralAgeLaw {
        lawQuestions += 1
        return lawAnswer
    }
    
    func age() async -> SpiralAgeAnswer {
        ageQuestions += 1
        if ageDelay > .zero {
            try? await Task.sleep(for: ageDelay)
        }
        return ageAnswer
    }
    
    static let adult = SpiralAgeAnswer.shared(lowerBound: 18, upperBound: nil)
    static let minor = SpiralAgeAnswer.shared(lowerBound: nil, upperBound: 18)
}

extension AgeRecordStore {
    /// A file of the test's own.
    static func temporary(_ record: SpiralAgeRecord? = nil) -> AgeRecordStore {
        let store = AgeRecordStore(fileURL: .temporaryDirectory.appending(components: UUID().uuidString, "notice.json"))
        store.keep(record)
        return store
    }
}

@MainActor
struct SpiralAgeCheckTests {
    private let store = FakeAgeStore()
    private let records = AgeRecordStore.temporary()
    
    // MARK: - When the store is asked
    
    @Test("No law: nobody is asked, nothing is kept, the app is open")
    func noLaw() async {
        store.lawAnswer = .doesNotApply
        let service = AgeCheckService(store: store, recordStore: records)
        
        #expect(await service.check(.createAccount) == .allow)
        #expect(store.ageQuestions == 0)
        #expect(records.read() == nil)
        #expect(!service.isClosed)
    }
    
    @Test("An adult passes once: the sign-in and the next start after it ask for no age")
    func adultPasses() async {
        let service = AgeCheckService(store: store, recordStore: records)
        var sheets = 0
        
        #expect(await service.check(.createAccount) { sheets += 1 } == .allow)
        #expect(await service.check(.signIn) { sheets += 1 } == .allow)
        await service.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
        
        #expect(store.ageQuestions == 1)
        #expect(sheets == 1)
        
        let nextLaunch = AgeCheckService(store: store, recordStore: records)
        await nextLaunch.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
        #expect(store.ageQuestions == 1)
        #expect(!nextLaunch.isClosed)
    }
    
    @Test("The start's check runs once, and not with nobody signed in unless the app is closed")
    func launchCheck() async {
        let service = AgeCheckService(store: store, recordStore: records)
        await service.checkAtLaunch(hasAccounts: false, isCallInProgress: false)
        await service.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
        #expect(store.lawQuestions == 0)
        
        let closed = AgeCheckService(store: store, recordStore: .temporary(.closed(reason: .refused)))
        await closed.checkAtLaunch(hasAccounts: false, isCallInProgress: false)
        #expect(store.lawQuestions == 1)
        #expect(store.ageQuestions == 0, "a refused person isn't asked again by the start, only by «Check again»")
    }
    
    @Test("A start with a call on doesn't count: the check runs at the next one without a call")
    func launchCheckWaitsForTheCall() async {
        store.ageAnswer = FakeAgeStore.minor
        let service = AgeCheckService(store: store, recordStore: records)
        await service.checkAtLaunch(hasAccounts: true, isCallInProgress: true)
        await service.checkAtLaunch(hasAccounts: true, isCallInProgress: true)
        #expect(store.lawQuestions == 0)
        #expect(!service.isClosed)
        
        await service.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
        #expect(store.ageQuestions == 1)
        #expect(service.isClosed)
        
        await service.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
        #expect(store.lawQuestions == 1, "once per process")
    }
    
    @Test("A store's sheet that nobody answers is no answer: the next check isn't held up by it")
    func ageTimeout() async {
        store.ageDelay = .seconds(60)
        let service = AgeCheckService(store: store, recordStore: records, ageTimeout: .milliseconds(50))
        #expect(await service.check(.createAccount) == .askToTryAgain)
        #expect(records.read() == nil)
        
        store.ageDelay = .zero
        #expect(await service.check(.createAccount) == .allow)
    }
    
    // MARK: - What closes and opens the app
    
    @Test("Closing pauses the accounts' sync and updates this phone's pushes; opening brings both back")
    func closingAndOpeningMovesTheAccounts() async {
        let userSessionManager = UserSessionManagerMock(.init())
        let notificationManager = NotificationManagerMock()
        let service = AgeCheckService(store: store, recordStore: records)
        let cancellable = service.pauseAccountsWhileClosed(userSessionManager: userSessionManager, notificationManager: notificationManager)
        defer { cancellable.cancel() }
        
        func eventually(_ condition: () -> Bool) async {
            for _ in 0..<200 where !condition() {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        
        store.ageAnswer = FakeAgeStore.minor
        _ = await service.check(.signedIn)
        await eventually { userSessionManager.pauseServicesCalled && notificationManager.updateRegistrationsCalled }
        #expect(userSessionManager.pauseServicesCallsCount == 1)
        #expect(!userSessionManager.resumeServicesCalled)
        #expect(notificationManager.updateRegistrationsCallsCount == 1)
        
        // Another screen of the closed app moves nothing.
        store.ageAnswer = .notShared
        _ = await service.checkAgain()
        #expect(service.closedReasonPublisher.value == .notShared)
        
        store.ageAnswer = FakeAgeStore.adult
        _ = await service.checkAgain()
        await eventually { userSessionManager.resumeServicesCalled && notificationManager.updateRegistrationsCallsCount == 2 }
        #expect(userSessionManager.pauseServicesCallsCount == 1)
        #expect(userSessionManager.resumeServicesCallsCount == 1)
        #expect(notificationManager.updateRegistrationsCallsCount == 2)
    }
    
    @Test("A minor closes the app, and the next launch finds it closed before asking anything")
    func minorCloses() async {
        store.ageAnswer = FakeAgeStore.minor
        let service = AgeCheckService(store: store, recordStore: records)
        
        #expect(await service.check(.createAccount) == .refuse)
        #expect(service.closedReasonPublisher.value == .refused)
        
        let nextLaunch = AgeCheckService(store: store, recordStore: records)
        #expect(nextLaunch.closedReasonPublisher.value == .refused)
    }
    
    @Test("Declined closes it with the ask to share, and sharing opens it")
    func declinedThenShared() async {
        store.ageAnswer = .notShared
        let service = AgeCheckService(store: store, recordStore: records)
        #expect(await service.check(.createAccount) == .askToShare)
        #expect(service.closedReasonPublisher.value == .notShared)
        
        store.ageAnswer = FakeAgeStore.adult
        #expect(await service.checkAgain())
        #expect(!service.isClosed)
        #expect(AgeCheckService(store: store, recordStore: records).isClosed == false)
    }
    
    @Test("«Check again» without the store's answer keeps the app closed and says so", arguments: [SpiralAgeLaw.unknown, .applies])
    func checkAgainFails(law: SpiralAgeLaw) async {
        store.lawAnswer = law
        store.ageAnswer = .error
        let service = AgeCheckService(store: store, recordStore: .temporary(.closed(reason: .refused)))
        
        #expect(await service.checkAgain() == false)
        #expect(service.closedReasonPublisher.value == .refused)
    }
    
    @Test("«Check again» answered by a minor or by somebody declining isn't a failure: the screen says why")
    func checkAgainStillClosed() async {
        let service = AgeCheckService(store: store, recordStore: .temporary(.closed(reason: .refused)))
        store.ageAnswer = FakeAgeStore.minor
        #expect(await service.checkAgain())
        #expect(service.closedReasonPublisher.value == .refused)
        
        store.ageAnswer = .notShared
        #expect(await service.checkAgain())
        #expect(service.closedReasonPublisher.value == .notShared)
    }
    
    @Test("A network error neither closes an adult's app nor lets an account be created")
    func networkError() async {
        store.ageAnswer = .error
        let service = AgeCheckService(store: store, recordStore: records)
        #expect(await service.check(.createAccount) == .askToTryAgain)
        #expect(await service.check(.signIn) == .allowForNow)
        await service.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
        #expect(!service.isClosed)
        
        let dueAdult = AgeCheckService(store: store, recordStore: .temporary(.adult(checkedOn: 1, revision: 0)))
        await dueAdult.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
        #expect(!dueAdult.isClosed)
    }
    
    // MARK: - 1.0.5, a significant change
    
    /// An adult let in under the revision before, today: only the revision makes a new check due.
    private var letInBefore: AgeRecordStore {
        .temporary(.adult(checkedOn: UInt32(Date.now.timeIntervalSince1970 / 86400), revision: 1))
    }
    
    @Test("Where a law applies an adult let in before is asked once more, and no more after it")
    func significantChangeAsksOnce() async {
        let records = letInBefore
        for _ in 1...2 {
            let service = AgeCheckService(store: store, recordStore: records)
            await service.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
            #expect(store.ageQuestions == 1)
            #expect(!service.isClosed)
        }
    }
    
    @Test("Where no law applies, or the store doesn't say, nobody is asked for the new revision", arguments: [SpiralAgeLaw.doesNotApply, .unknown])
    func significantChangeWithoutALaw(law: SpiralAgeLaw) async {
        store.lawAnswer = law
        for records in [letInBefore, .temporary()] {
            let service = AgeCheckService(store: store, recordStore: records)
            await service.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
            #expect(!service.isClosed)
        }
        #expect(store.ageQuestions == 0)
    }
    
    @Test("An error shuts out nobody who was let in before: the next launch asks again")
    func significantChangeWithAnError() async {
        let records = letInBefore
        let mark = records.read()
        store.ageAnswer = .error
        let service = AgeCheckService(store: store, recordStore: records)
        await service.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
        #expect(store.ageQuestions == 1)
        #expect(!service.isClosed)
        #expect(records.read() == mark)
        
        store.ageAnswer = FakeAgeStore.adult
        let nextLaunch = AgeCheckService(store: store, recordStore: records)
        await nextLaunch.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
        #expect(store.ageQuestions == 2)
        #expect(!nextLaunch.isClosed)
    }
    
    // MARK: - What Apple's answers mean
    
    @Test("Either of Apple's questions answered yes is a law; no only when all of them answered")
    func lawFromReadings() {
        #expect(AppleAgeStore.law(from: [true, nil]) == .applies)
        #expect(AppleAgeStore.law(from: [false, true]) == .applies)
        #expect(AppleAgeStore.law(from: [false, false]) == .doesNotApply)
        #expect(AppleAgeStore.law(from: [false, nil]) == .unknown)
        #expect(AppleAgeStore.law(from: [nil, nil]) == .unknown)
    }
    
    @Test("The store's refusals are «not shared»; only a failure to reach it is an error")
    func answerFromErrors() {
        #expect(AppleAgeStore.answer(to: URLError(.timedOut), isConnected: true) == .error)
        var refusals = [Error]()
        if #available(iOS 26.0, *) {
            refusals += [AgeRangeService.Error.notAvailable, AgeRangeService.Error.invalidRequest]
        }
        if #available(iOS 27.0, *) {
            refusals += [AgeRangeService.Error.invalidAccount, AgeRangeService.Error.declinedOnboarding]
            #expect(AppleAgeStore.answer(to: AgeRangeService.Error.network, isConnected: true) == .error)
        }
        for refusal in refusals {
            #expect(AppleAgeStore.answer(to: refusal, isConnected: true) == .notShared, "\(refusal)")
            // Before iOS 27 a lost connection comes as one of these.
            #expect(AppleAgeStore.answer(to: refusal, isConnected: false) == .error, "\(refusal)")
        }
    }
    
    @Test("With no connection the store isn't asked, on any iOS")
    func noConnection() async {
        var isConnected = false
        var sheets = 0
        let store = AppleAgeStore(isConnected: { isConnected }, presentingViewController: {
            sheets += 1
            return nil // Nothing to ask over, so the real store isn't reached here either.
        })
        #expect(await store.age() == .error)
        #expect(sheets == 0)
        
        isConnected = true
        _ = await store.age()
        if #available(iOS 26.2, *) {
            #expect(sheets == 1)
        }
    }
    
    // MARK: - What stays on the phone, and in the log
    
    @Test("The file keeps the mark or the screen, names no age, and stays out of backups")
    func recordFile() throws {
        for record in [SpiralAgeRecord.adult(checkedOn: 20802, revision: 1), .closed(reason: .refused), .closed(reason: .notShared), .closed(reason: .verificationNeeded)] {
            let records = AgeRecordStore.temporary(record)
            #expect(records.read() == record)
            
            let text = try String(contentsOf: records.fileURL, encoding: .utf8)
            for word in ["age", "adult", "minor", "18", "refus", "birth"] {
                // «page» would be a false alarm; the file has no such word either.
                #expect(!text.localizedCaseInsensitiveContains(word), "\(text)")
            }
            #expect(try records.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
            
            records.keep(nil)
            #expect(!FileManager.default.fileExists(atPath: records.fileURL.path(percentEncoded: false)))
        }
    }
    
    @Test("A file that can't be read is no mark")
    func unreadableFile() throws {
        let records = AgeRecordStore.temporary(.closed(reason: .refused))
        try Data("{".utf8).write(to: records.fileURL)
        #expect(records.read() == nil)
        #expect(!AgeCheckService(store: store, recordStore: records).isClosed)
    }
    
    @Test("The check writes nothing in the log, whatever the store says")
    func logsNothing() async throws {
        let log = try await LogCapture.text {
            for answer in [FakeAgeStore.adult, FakeAgeStore.minor, .notShared, .error] {
                store.ageAnswer = answer
                let service = AgeCheckService(store: store, recordStore: .temporary())
                _ = await service.check(.createAccount)
                _ = await service.checkAgain()
                await service.checkAtLaunch(hasAccounts: true, isCallInProgress: false)
            }
        }
        #expect(log.split(separator: "\n").count == 1, "only the capture's own marker: \(log)")
    }
    
    // MARK: - On hold
    
    @Test("On hold an account's sync doesn't start, whoever asks; off hold it does")
    func syncOnHold() async throws {
        let client = ClientSDKMock(.init(userID: "@alice:matrix.org"))
        let syncService = try #require(await client.syncService().finish() as? SyncServiceSDKMock)
        let clientProxy = try await ClientProxy(client: client,
                                                networkMonitor: NetworkMonitorMock(.init()), // Reachable: it asks by itself.
                                                userSettings: AppSettings.volatile().userSettings(for: "@alice:matrix.org"),
                                                analyticsService: AnalyticsServiceMock(.init()),
                                                isOnHold: { [hold] in hold.isOn })
        hold.isOn = true
        await clientProxy.resumeServices()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!syncService.startCalled)
        
        hold.isOn = false
        await clientProxy.resumeServices()
        #expect(syncService.startCalled)
    }
    
    private let hold = Hold()
    private final class Hold { var isOn = true }
    
    @Test("On hold this phone comes off the account's pushes, and goes back on after it")
    func pushesOnHold() async {
        hold.isOn = false
        let clientProxy = ClientProxyMock(.init(userID: "@alice:matrix.org"))
        let platform = AgentPlatformServiceMock()
        platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretReturnValue = .success(())
        platform.removePushDevicePushkeyReturnValue = .success(())
        let notificationCenter = UserNotificationCenterMock()
        notificationCenter.authorizationStatusReturnValue = .authorized
        let manager = NotificationManager(notificationCenter: notificationCenter, appSettings: .volatile())
        let service = NotificationService(clientProxy: clientProxy,
                                          userSettings: AppSettings.volatile().userSettings(for: "@alice:matrix.org"),
                                          agentPlatformService: platform,
                                          spiralPushSecret: { "secret" },
                                          isOnHold: { [hold] in hold.isOn })
        manager.add(service)
        
        func eventually(_ condition: () -> Bool) async {
            for _ in 0..<200 where !condition() {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        
        await manager.register(with: Data("1234".utf8))
        await eventually { platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCallsCount == 1 }
        #expect(clientProxy.setPusherWithCallsCount == 1)
        #expect(platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCallsCount == 1)
        
        hold.isOn = true
        await manager.updateRegistrations()
        #expect(clientProxy.deletePusherWithCallsCount == 1)
        #expect(platform.removePushDevicePushkeyCallsCount == 1)
        
        hold.isOn = false
        await manager.updateRegistrations()
        // The round queued while on hold may run only now, and register too.
        await eventually { platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCallsCount > 1 }
        #expect(clientProxy.setPusherWithCallsCount == 2)
        #expect(platform.registerPushDevicePushkeyAppIDClientSecretTakerClientSecretCallsCount > 1)
    }
}
