//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, lane AU): every client builder makes the agents'
// «Not translated» marker silent — the sign-in client (which becomes the
// session's), the app's restored client and the NSE's. Room names need no
// builder setting: the agents are left out by the room's member hint
// (`io.element.functional_members`, lane AZ).
//

import Foundation
import MatrixRustSDK
import MatrixRustSDKMocks
@testable import Spiral
import Testing

@MainActor
struct ClientFactorySilentEventTypesTests {
    /// The agents' «Not translated» marker is never news, on every client: the sign-in one (which becomes the session's), the
    /// app's restored one and the notification extension's, whose notification client must filter it out.
    @Test
    func everyBuilderMakesTheNotTranslatedMarkerSilent() async throws {
        let signIn = ClientBuilderSDKMock(.init())
        _ = try await ClientFactory(clientBuilderFactory: builderFactory(signIn))
            .makeAuthenticationClient(serverNameOrBaseURL: "https://matrix.spiral.md",
                                      sessionDirectories: .init(),
                                      passphrase: RestorationTokenFixtures.passphrase,
                                      clientSessionDelegate: NoKeychain(),
                                      appSettings: AppSettings.volatile(),
                                      appHooks: AppHooks())
        
        let app = ClientBuilderSDKMock(.init())
        _ = try await ClientFactory(clientBuilderFactory: builderFactory(app))
            .makeAppClient(credentials: credentials(userID: "@me:spiral.md"),
                           clientSessionDelegate: NoKeychain(),
                           appSettings: AppSettings.volatile(),
                           appHooks: AppHooks())
        
        let notificationExtension = ClientBuilderSDKMock(.init())
        _ = try await ClientFactory(clientBuilderFactory: builderFactory(notificationExtension))
            .makeNSEClient(credentials: credentials(userID: "@me:spiral.md"),
                           roomID: "!room:spiral.md",
                           clientSessionDelegate: NoKeychain(),
                           userSettings: AppSettings.volatile().userSettings(for: "@me:spiral.md"),
                           appHooks: AppHooks(),
                           lockHolder: .notification)
        
        for builder in [signIn, app, notificationExtension] {
            #expect(builder.silentEventTypesEventTypesReceivedInvocations == [["com.spiral.tool.skipped"]])
        }
    }
    
    @Test
    func theSilentTypeIsTheMarkerTheTimelineReads() {
        #expect(ClientFactory.silentEventTypes == [SpiralSkippedTranslation.eventType])
    }
    
    @Test
    func aUserIDsServerNameIsEverythingAfterItsFirstColon() {
        #expect(SpiralAgentID.serverName(ofUserID: "@me:spiral.md") == "spiral.md")
        #expect(SpiralAgentID.serverName(ofUserID: "@me:localhost:8008") == "localhost:8008")
        #expect(SpiralAgentID.serverName(ofUserID: "@me:") == nil)
        #expect(SpiralAgentID.serverName(ofUserID: "me:spiral.md") == nil)
    }

    // MARK: - Helpers

    private func builderFactory(_ builder: ClientBuilderSDKMock) -> ClientBuilderFactoryMock {
        let factory = ClientBuilderFactoryMock()
        factory.makeBuilderReturnValue = builder
        return factory
    }

    private func credentials(userID: String) -> KeychainCredentials {
        let session = Session(accessToken: "access",
                              refreshToken: "refresh",
                              userId: userID,
                              deviceId: "DEVICE",
                              homeserverUrl: "http://localhost:8008",
                              oauthData: nil,
                              slidingSyncVersion: .native)
        return KeychainCredentials(userID: userID,
                                   restorationToken: RestorationToken(session: session,
                                                                      sessionDirectories: .init(),
                                                                      passphrase: RestorationTokenFixtures.passphrase,
                                                                      pusherNotificationClientIdentifier: "pusher"))
    }
}

private final class NoKeychain: ClientSessionDelegate {
    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        throw ClientError.Generic(msg: "no session", details: nil)
    }

    func saveSessionInKeychain(session: Session) { }
}
