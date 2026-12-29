//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (§ 5.55): a published post knows its thread, and the thread
// knows which post it now edits.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct SpiralLivePostTests {
    @Test
    func aManifestNamesTheThreadItWasMadeIn() throws {
        let json = #"{"app_id":"gen-abc","runtime":"1","entry":"app.jsx","aspect":"1:1","state_channel":"matrix","capabilities":[],"limits":{"max_state_bytes":16384},"origin":{"room_id":"!dm:spiral.md","thread_root":"$root"}}"#
        let artifact = try #require(SpiralAppArtifact.packedHere(manifestJSON: json, source: "")?.artifact)

        #expect(artifact.origin == SpiralAppOrigin(roomID: "!dm:spiral.md", threadRootEventID: "$root"))
    }

    @Test
    func aManifestFromBeforeHasNoOrigin() throws {
        let json = #"{"app_id":"gen-abc","runtime":"1","entry":"app.jsx","capabilities":[]}"#
        let artifact = try #require(SpiralAppArtifact.packedHere(manifestJSON: json, source: "")?.artifact)

        #expect(artifact.origin == nil)
    }

    /// The note the client writes, read back as Rust reads a thread's markers (spiral.21: from the server, by
    /// `Room.spiralPostLivePost`, under `spiralLivePostMarker`'s rule): the person's own event only.
    @Test
    func aMarkerSurvivesTheRoundTrip() throws {
        let live = SpiralLivePost(roomID: "!group:spiral.md", eventID: "$post", roomName: "Група")
        let content = try #require(live.markerContent(action: "editing", body: "Changing «Табло» in «Група»", threadRootEventID: "$root"))
        let event = "{\"type\":\"m.room.message\",\"sender\":\"@me:spiral.md\",\"content\":\(content)}"

        let marker = try #require(spiralLivePostMarker(rawEvent: event, ownUserId: "@me:spiral.md"))
        #expect(SpiralLivePost(marker) == live)
        #expect(spiralLivePostMarker(rawEvent: event, ownUserId: "@someone-else:spiral.md") == nil, "another sender's marker is none")

        let object = try #require(try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
        #expect((object["body"] as? String)?.hasPrefix(SpiralLivePost.bodyPrefix) == true,
                "a timeline only asks for the raw JSON of texts that start like a marker")
        let relation = try #require(object["m.relates_to"] as? [String: Any])
        #expect(relation["rel_type"] as? String == "m.thread")
        #expect(relation["event_id"] as? String == "$root")
        #expect((object[SpiralLivePost.contentKey] as? [String: Any])?["action"] as? String == "editing")
    }
}

@MainActor
struct SpiralAppCatalogTests {
    /// The seed the agent answers with Draft v1: code outside the text, in
    /// the thread, under the key the orchestrator reads. AGENT-PLATFORM (1.0.5, SDK spiral.7, large posts): the code
    /// is packed into its own encrypted file, uploaded before the root; the seed names that file.
    @Test
    func aSeedGoesIntoTheThreadWithItsCodesFile() throws {
        let seed = RoomFlowCoordinator.InteractiveSeed(title: "Табло", aspect: "4:3", source: "export default () => null;")
        let packed = try RoomFlowCoordinator.packSeed(seed).get()
        #expect(packed.sha256 == spiralPostDigest(packed: packed.packed))
        let file = try #require(RoomFlowCoordinator.seedFile(sha256: packed.sha256, fileJSON: Self.fileJSON, ownServer: "spiral.md"))
        let content = try #require(RoomFlowCoordinator.seedContent(seed, file: file, threadRootEventID: "$root"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])

        #expect((object["m.relates_to"] as? [String: Any])?["event_id"] as? String == "$root")
        let carried = try #require(object["com.spiral.seed"] as? [String: Any])
        #expect(carried["source"] == nil, "the code is in the file")
        #expect(carried["sha256"] as? String == packed.sha256)
        #expect((carried["file"] as? [String: Any])?["url"] as? String == "mxc://spiral.md/wYxZvUtSrQpOnMlKjIhGfEdC")
        #expect(carried["aspect"] as? String == "4:3")
        #expect(carried["asks"] == nil, "a template that needs nothing asks nothing")

        #expect((object["body"] as? String)?.hasPrefix(spiralPostSeedBodyPrefix()) == true)
        #expect(RoomFlowCoordinator.packSeed(.init(title: "Табло", aspect: "4:3", source: "  ")) == .failure(.notSent), "no code, no seed")
        #expect(RoomFlowCoordinator.packSeed(.init(title: "Табло", aspect: "4:3", source: String(repeating: "x", count: 65537))) == .failure(.tooLarge),
                "past what a seed's file carries")
        #expect(RoomFlowCoordinator.seedFile(sha256: packed.sha256, fileJSON: Self.fileJSON, ownServer: "elsewhere.org") == nil,
                "a file on another server than the sender's is refused before the root")
        #expect(RoomFlowCoordinator.seedFile(sha256: packed.sha256, fileJSON: "{}", ownServer: "spiral.md") == nil)
        #expect(!RoomFlowCoordinator.isThreadPostSent(sent: true, seed: seed, seedContent: nil), "a refused seed is code that didn't go")
        #expect(RoomFlowCoordinator.isThreadPostSent(sent: true, seed: nil, seedContent: nil), "no seed asked, none missing")
        #expect(RoomFlowCoordinator.isThreadPostSent(sent: true, seed: seed, seedContent: content))
        #expect(!RoomFlowCoordinator.isThreadPostSent(sent: false, seed: nil, seedContent: nil))

        var asking = seed
        asking.asks = "Яке питання й які варіанти?"
        let withAsk = try #require(RoomFlowCoordinator.seedContent(asking, file: file, threadRootEventID: "$root"))
        let askObject = try #require(try JSONSerialization.jsonObject(with: Data(withAsk.utf8)) as? [String: Any])
        #expect((askObject["com.spiral.seed"] as? [String: Any])?["asks"] as? String == "Яке питання й які варіанти?")
    }

    /// An encrypted file as the upload answers it (the posts vectors' `seed_content` file), on `spiral.md`.
    private static let fileJSON = #"{"v":"v2","url":"mxc://spiral.md/wYxZvUtSrQpOnMlKjIhGfEdC","key":{"kty":"oct","alg":"A256CTR","ext":true,"k":"yMnKy8zNzs_Q0dLT1NXW19jZ2tvc3d7f4OHi4-Tl5uc","key_ops":["encrypt","decrypt"]},"iv":"8PHy8/T19vcAAAAAAAAAAA","hashes":{"sha256":"MFUx3MUOvKMc8dWzHp/HbtUfZrO23VoDDGU5rmUy+Xk"}}"#

    /// The root says the app's language, for the words that do not (§ 5.60).
    @Test
    func aRequestRootCarriesTheAppsLanguage() throws {
        let json = try #require(RoomFlowCoordinator.interactivePostRequestContent(targetRoomID: "!r:spiral.md",
                                                                                   targetRoomName: "Public 0067",
                                                                                   members: [(userID: "@bob:spiral.md", name: "Bob")],
                                                                                   language: "ru",
                                                                                   ownUserID: "@alice:spiral.md"))
        let content = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        // Rust writes the record (P3b; its rules are the posts vectors): the app's ids, words and language reach it.
        #expect(content["body"] as? String == UntranslatedL10n.screenRoomInteractivePostRequestBody("Public 0067"))
        let request = try #require(content["com.spiral.interactive"] as? [String: Any])
        #expect(request["language"] as? String == "ru")
        #expect(request["target_room_id"] as? String == "!r:spiral.md")
        #expect((request["members"] as? [[String: Any]])?.first?["user_id"] as? String == "@bob:spiral.md")
        #expect(RoomFlowCoordinator.interactivePostRequestContent(targetRoomID: " ", targetRoomName: "x", members: [], ownUserID: "@alice:spiral.md") == nil,
                "a blank target is refused")

        defer { Bundle.overrideLocalizations = nil }
        Bundle.overrideLocalizations = ["uk"]
        #expect(SpiralAppMount.appLanguage == "uk")
        Bundle.overrideLocalizations = ["pt-BR"]
        #expect(SpiralAppMount.appLanguage == "pt", "a primary subtag")
    }

    // MARK: - Where a draft goes (P3b): the timeline's state into Rust

    /// The thread's state as a draft's row reads it: here, the person, and what the thread carries.
    private func draftState(live: SpiralLivePost? = nil, publishRoom: SpiralPublishRoom? = nil) -> TimelineViewState {
        var state = TimelineViewModel.mock.context.viewState
        state.roomID = "!thread-dm:spiral.md"
        state.ownUserID = "@me:spiral.md"
        state.spiralDraftLivePost = live.map { .live($0) } ?? .unread
        state.spiralPublishRoom = publishRoom
        return state
    }

    private let livePost = SpiralLivePost(roomID: "!game-room:spiral.md", eventID: "$post", roomName: "Game room")

    @Test
    func aThreadWithALivePostUpdatesIt() {
        let state = draftState(live: livePost)
        let destination = state.spiralDraftDestination(draftTargetRoomID: nil, draftSender: "@assistant-me:spiral.md")
        #expect(destination.update == SpiralLivePostMarker(roomId: "!game-room:spiral.md", eventId: "$post", roomName: "Game room"))
        #expect(state.spiralDraftPreviewRoomID(draftTargetRoomID: nil, draftSender: "@assistant-me:spiral.md") == "!game-room:spiral.md",
                "the preview's room is the post's")
        #expect(TimelineRowContextInputs(state).draftOffer == .update)
    }

    @Test
    func asNewMakesANewPost() {
        let destination = draftState(live: livePost).spiralDraftDestination(asNew: true, draftSender: "@assistant-me:spiral.md")
        #expect(destination.update == nil)
        #expect(destination.publishRoomId == "!thread-dm:spiral.md")
    }

    /// The thread was opened from the catalogue in another room than the live post's: a new post goes there, and the
    /// row offers «Send», not «Update the post».
    @Test
    func aPublishRoomOtherThanTheLivePostsMakesANewPostThere() {
        let state = draftState(live: livePost, publishRoom: SpiralPublishRoom(id: "!other:spiral.md", name: "Other"))
        let destination = state.spiralDraftDestination(draftTargetRoomID: "!target:spiral.md", draftSender: "@assistant-me:spiral.md")
        #expect(destination.update == nil)
        #expect(destination.publishRoomId == "!other:spiral.md", "the catalogue's room wins over the draft's target")
        #expect(state.spiralDraftPreviewRoomID(draftTargetRoomID: "!target:spiral.md", draftSender: "@assistant-me:spiral.md")
            == "!other:spiral.md", "the preview reads the people of the room the post goes into")
        #expect(TimelineRowContextInputs(state).draftOffer == .send)
    }

    /// A draft's own target is a local agent's word only: the preview and the publish read the same answer.
    @Test
    func onlyALocalAgentsDraftAimsAtItsTarget() {
        let state = draftState()
        #expect(state.spiralDraftDestination(draftTargetRoomID: "!target:spiral.md", draftSender: "@assistant-me:spiral.md").publishRoomId
            == "!target:spiral.md")
        #expect(state.spiralDraftDestination(draftTargetRoomID: "!target:spiral.md", draftSender: "@mallory:spiral.md").publishRoomId
            == "!thread-dm:spiral.md", "a person can't aim the owner's tap at a room")
        #expect(state.spiralDraftPreviewRoomID(draftTargetRoomID: "!target:spiral.md", draftSender: "@assistant-me:spiral.md")
            == "!target:spiral.md")
        #expect(state.spiralDraftPreviewRoomID(draftTargetRoomID: "!target:spiral.md", draftSender: "@mallory:spiral.md")
            == "!thread-dm:spiral.md")
        #expect(state.spiralDraftDestination(draftTargetRoomID: "!target:spiral.md", draftSender: "@assistant-x:elsewhere.org").publishRoomId
            == "!thread-dm:spiral.md", "another server's agent is a stranger")
        #expect(state.spiralDraftDestination(draftTargetRoomID: "  ", draftSender: "@assistant-me:spiral.md").publishRoomId
            == "!thread-dm:spiral.md", "a blank target is none")
    }
}
