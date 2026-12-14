//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, decision of 2026-12-07): a post whose artifact is
// past what every reader opens is refused before upload, on both platforms.
// The boundary is the readers' own comparison: exactly the limit goes out.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@MainActor
struct SpiralAppPublisherTests {
    private static let limit = Int(spiralPostArtifactMaxBytes())

    // MARK: - The publisher (a catalogue template)

    @Test
    func anArtifactPastTheReadersLimitIsNeverUploaded() async {
        let clientProxy = Self.clientProxy()
        var sent = false

        let result = await SpiralAppPublisher.publish(packed: Data(count: Self.limit + 1),
                                                      sha256: "ab12",
                                                      appID: "tpl-big",
                                                      runtime: "1",
                                                      title: "Big",
                                                      aspect: "1:1",
                                                      into: JoinedRoomProxyMock(.init(name: "")),
                                                      clientProxy: clientProxy) { _ in
            sent = true
            return .sent("$post")
        }

        guard case .failure(.tooLarge(let byteCount)) = result else {
            Issue.record("expected tooLarge, got \(result)")
            return
        }
        #expect(byteCount == Self.limit + 1)
        #expect(clientProxy.uploadEncryptedMediaCallsCount == 0, "nothing is encrypted or uploaded")
        #expect(!sent)
    }

    @Test
    func anArtifactExactlyAtTheReadersLimitIsUploaded() async {
        let clientProxy = Self.clientProxy()

        let result = await SpiralAppPublisher.publish(packed: Data(count: Self.limit),
                                                      sha256: "ab12",
                                                      appID: "tpl-edge",
                                                      runtime: "1",
                                                      title: "Edge",
                                                      aspect: "1:1",
                                                      into: JoinedRoomProxyMock(.init(name: "")),
                                                      clientProxy: clientProxy) { _ in .sent("$post") }

        guard case .success(let eventID) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(eventID == "$post")
        #expect(clientProxy.uploadEncryptedMediaCallsCount == 1)
        #expect(clientProxy.uploadEncryptedMediaReceivedData?.count == Self.limit)
    }

    /// The limit is the posts crate's, 2 MiB, which the message names as «2 MB».
    @Test
    func theLimitIsTheCratesTwoMebibytes() {
        #expect(Self.limit == 2 * 1024 * 1024)
        #expect(spiralPostArtifactOpens(byteCount: UInt64(Self.limit)))
        #expect(!spiralPostArtifactOpens(byteCount: UInt64(Self.limit) + 1))
    }

    // MARK: - The post's content (1.0.4, post budget)

    /// A template's content is Rust's (`spiralPostContentJson`, as on Android), carrying the upload's own file.
    @Test
    func aTemplatesContentIsRustsWithTheUploadsFile() async {
        let clientProxy = Self.clientProxy()
        var sent: [String] = []

        let result = await SpiralAppPublisher.publish(packed: Data(count: 16),
                                                      sha256: "ab12",
                                                      appID: "tpl-poll",
                                                      runtime: "1",
                                                      title: "Опитування",
                                                      aspect: "1:1",
                                                      into: JoinedRoomProxyMock(.init(name: "")),
                                                      clientProxy: clientProxy) { content in
            sent.append(content)
            return .sent("$post")
        }

        #expect((try? result.get()) == "$post")
        let post = InteractivePostContent(body: "Опитування", appId: "tpl-poll", runtime: "1", title: "Опитування", aspect: "1:1",
                                          stateChannel: "matrix", sha256: "ab12", url: nil, fileJson: nil)
        #expect(sent == [spiralPostContentJson(post: post, fileJson: Self.fileJSON)])
        #expect(sent.first?.contains(#""url":"mxc:\/\/spiral.md\/x""#) == true, "the upload's file, in Rust's own writing")
    }

    /// Past the encrypted budget Rust builds no content, and nothing is sent: the server used to answer 413.
    @Test
    func aTemplateOverTheBudgetIsNeverSent() async {
        let clientProxy = Self.clientProxy()
        var sent = false

        let result = await SpiralAppPublisher.publish(packed: Data(count: 16),
                                                      sha256: "ab12",
                                                      appID: "tpl-poll",
                                                      runtime: "1",
                                                      title: String(repeating: "x", count: Int(spiralPostContentMaxBytes()) / 2 + 1),
                                                      aspect: "1:1",
                                                      into: JoinedRoomProxyMock(.init(name: "")),
                                                      clientProxy: clientProxy) { _ in
            sent = true
            return .sent("$post")
        }

        guard case .failure(.contentTooLarge) = result else {
            Issue.record("expected contentTooLarge, got \(result)")
            return
        }
        #expect(!sent)
        #expect(clientProxy.uploadEncryptedMediaCallsCount == 1, "the content needs the upload's file")
        #expect(SpiralAppPublisher.contentTooLargeMessage == UntranslatedL10n.screenRoomInteractivePostPublishTooLarge)
    }

    /// «Not now» on the resolve sheet is its own answer, said as nothing; a failed send is a failure.
    @Test
    func notNowIsNotAFailure() async {
        let notNow = await SpiralAppPublisher.publish(packed: Data(count: 16), sha256: "ab12", appID: "tpl-poll", runtime: "1",
                                                      title: "Опитування", aspect: "1:1", into: JoinedRoomProxyMock(.init(name: "")),
                                                      clientProxy: Self.clientProxy()) { _ in .notNow }
        guard case .failure(.notNow) = notNow else {
            Issue.record("expected notNow, got \(notNow)")
            return
        }
        let failed = await SpiralAppPublisher.publish(packed: Data(count: 16), sha256: "ab12", appID: "tpl-poll", runtime: "1",
                                                      title: "Опитування", aspect: "1:1", into: JoinedRoomProxyMock(.init(name: "")),
                                                      clientProxy: Self.clientProxy()) { _ in .failed(.eventNotFound) }
        guard case .failure(.send(.eventNotFound)) = failed else {
            Issue.record("expected the send's failure, got \(failed)")
            return
        }
    }

    // MARK: - An agent's draft, from its card

    @Test
    func aDraftPastTheReadersLimitIsRefusedWithTheMessage() async throws {
        let clientProxy = Self.clientProxy()
        let userIndicatorController = UserIndicatorControllerMock()
        let item = try Self.draftItem(sourceBytes: Self.limit)
        let packed = try #require(item.draft.packed)
        #expect(packed.count > Self.limit)
        let viewModel = Self.viewModel(items: [item], clientProxy: clientProxy, userIndicatorController: userIndicatorController)

        await viewModel.publishInteractiveDraft(itemID: item.id)

        #expect(clientProxy.uploadEncryptedMediaCallsCount == 0, "nothing is encrypted or uploaded")
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(titles.contains(UntranslatedL10n.screenRoomInteractivePostTooLarge))
    }

    @Test
    func aDraftWithinTheReadersLimitIsUploaded() async throws {
        let clientProxy = Self.clientProxy()
        let userIndicatorController = UserIndicatorControllerMock()
        let item = try Self.draftItem(sourceBytes: 16)
        let room = JoinedRoomProxyMock(.init(name: ""))
        room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .success("$post")
        let viewModel = Self.viewModel(items: [item], room: room, clientProxy: clientProxy, userIndicatorController: userIndicatorController)

        await viewModel.publishInteractiveDraft(itemID: item.id)

        #expect(clientProxy.uploadEncryptedMediaCallsCount == 1)
        #expect(room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 1, "and the post goes out")
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(!titles.contains(UntranslatedL10n.screenRoomInteractivePostTooLarge))
    }

    // MARK: - Refused up front, before any tap

    @Test
    func theCountedSizeIsWhatPackWrites() {
        for source in ["", "x", String(repeating: "й", count: 1000)] {
            let packed = SpiralAppContainer.pack(manifestJSON: Self.manifestJSON, entry: "app.jsx", source: source)
            #expect(SpiralAppContainer.packedByteCount(manifestJSON: Self.manifestJSON, entry: "app.jsx", source: source) == packed.count)
        }
    }

    @Test
    func aDraftPastTheReadersLimitSaysSoAndItsSendIsOff() throws {
        let draft = try Self.draftItem(sourceBytes: Self.sourceBytes(packingTo: Self.limit + 1)).draft
        #expect(draft.packed?.count == Self.limit + 1)
        #expect(!draft.opensForReaders)
        #expect(draft.publishRefusal == UntranslatedL10n.screenRoomInteractivePostTooLargeToSend, "the card's line, and Send off")
    }

    @Test
    func aDraftExactlyAtTheReadersLimitKeepsItsSend() throws {
        let draft = try Self.draftItem(sourceBytes: Self.sourceBytes(packingTo: Self.limit)).draft
        #expect(draft.packed?.count == Self.limit)
        #expect(draft.opensForReaders)
        #expect(draft.publishRefusal == nil)
    }

    /// A draft that is both: the digest line wins, as it did before the size was checked.
    @Test
    func aDraftWithABadDigestSaysSoEvenWhenItIsAlsoTooLarge() throws {
        let source = try String(repeating: "x", count: Self.sourceBytes(packingTo: Self.limit + 1))
        let content = InteractiveDraftContent(body: "Табло", title: "Табло", aspect: "1:1",
                                              manifestJson: Self.manifestJSON, source: source,
                                              sha256: String(repeating: "0", count: 64),
                                              version: 1, generatedByAgentId: nil, targetRoomId: nil)
        let draft = SpiralAppDraft(content)
        #expect(draft.artifact == nil)
        #expect(!draft.opensForReaders)
        #expect(draft.publishRefusal == UntranslatedL10n.screenRoomInteractiveDraftBadDigest)
    }

    @Test
    func aTemplatePastTheReadersLimitSaysSoAndItsSendIsOff() throws {
        let template = Self.template("big")
        var state = Self.catalogState()
        #expect(!state.canSend(template), "off while its files are on their way")
        #expect(state.sendRefusal(for: template) == nil, "with no line yet")

        state.artifacts["big"] = try Self.templateArtifact(packingTo: Self.limit + 1)

        #expect(!state.canSend(template))
        #expect(state.sendRefusal(for: template) == UntranslatedL10n.screenRoomInteractivePostTooLargeToSend)
    }

    @Test
    func aTemplateExactlyAtTheReadersLimitKeepsItsSend() throws {
        let template = Self.template("edge")
        var state = Self.catalogState()

        state.artifacts["edge"] = try Self.templateArtifact(packingTo: Self.limit)

        #expect(state.canSend(template))
        #expect(state.sendRefusal(for: template) == nil)
    }

    /// The same template's files read again, now within the limit: the line goes and Send comes back.
    @Test
    func aTemplatesRefusalClearsWhenItsFilesComeBackWithinTheLimit() throws {
        let template = Self.template("big")
        var state = Self.catalogState()
        state.artifacts["big"] = try Self.templateArtifact(packingTo: Self.limit + 1)
        #expect(state.sendRefusal(for: template) != nil)

        state.artifacts["big"] = try Self.templateArtifact(packingTo: Self.limit)

        #expect(state.sendRefusal(for: template) == nil)
        #expect(state.canSend(template))
    }

    /// Said before anything was tapped, the line doesn't claim a publish failed; the toast after a tap still does.
    @Test
    func theUpFrontLineIsNotTheAfterTapToast() {
        #expect(SpiralAppPublisher.tooLargeToSendMessage != SpiralAppPublisher.tooLargeMessage)
        #expect(SpiralAppPublisher.tooLargeMessage == UntranslatedL10n.screenRoomInteractivePostTooLarge)
    }

    // MARK: - Helpers

    private static let manifestJSON = #"{"app_id":"gen-abc","runtime":"1","entry":"app.jsx","capabilities":[]}"#
    private static let fileJSON = #"{"url":"mxc://spiral.md/x","key":{"k":"secret"},"iv":"i","hashes":{"sha256":"h"},"v":"v2"}"#

    /// How many source bytes pack, with `manifestJSON`, to exactly `target` bytes.
    private static func sourceBytes(packingTo target: Int) throws -> Int {
        let bare = SpiralAppContainer.packedByteCount(manifestJSON: manifestJSON, entry: "app.jsx", source: "")
        // The source's length is written in decimal too, so a few digits more than the empty one's.
        for digits in 0...8 {
            let candidate = target - bare - digits
            let source = String(repeating: "x", count: max(candidate, 0))
            if SpiralAppContainer.packedByteCount(manifestJSON: manifestJSON, entry: "app.jsx", source: source) == target {
                return candidate
            }
        }
        throw CancellationError()
    }

    private static func templateArtifact(packingTo target: Int) throws -> SpiralAppArtifact {
        let source = try String(repeating: "x", count: sourceBytes(packingTo: target))
        let packed = SpiralAppContainer.pack(manifestJSON: manifestJSON, entry: "app.jsx", source: source)
        #expect(packed.count == target)
        return try #require(SpiralAppArtifact.verified(packed: packed, claimedDigest: SpiralAppArtifact.digest(of: packed)))
    }

    private static func template(_ id: String) -> SpiralCatalogItem {
        SpiralCatalogItem(id: id, title: id, description: "", ask: nil, aspect: "1:1", runtime: "1", source: "\(id).jsx",
                          module: "\(id).jsx", moduleSha256: nil, manifest: "\(id).json", still: nil, facts: [], isNew: false)
    }

    private static func catalogState() -> InteractivePostCatalogScreenViewState {
        InteractivePostCatalogScreenViewState(roomName: "Група",
                                              catalogURL: URL.temporaryDirectory,
                                              ownUserID: "@me:spiral.md",
                                              livePreview: DraftPreview())
    }

    private static func clientProxy() -> ClientProxyMock {
        let clientProxy = ClientProxyMock(.init())
        clientProxy.uploadEncryptedMediaReturnValue = .success(EncryptedUpload(mxcUri: "mxc://spiral.md/x", fileJson: fileJSON))
        return clientProxy
    }

    /// A draft whose digest is honest, so only its size can refuse it.
    private static func draftItem(sourceBytes: Int) throws -> InteractiveDraftRoomTimelineItem {
        let manifest = try #require(SpiralAppManifest(json: Data(manifestJSON.utf8)))
        let source = String(repeating: "x", count: sourceBytes)
        let packed = SpiralAppContainer.pack(manifestJSON: manifestJSON, entry: manifest.entry, source: source)
        let content = InteractiveDraftContent(body: "Табло", title: "Табло", aspect: "1:1",
                                              manifestJson: manifestJSON, source: source,
                                              sha256: SpiralAppArtifact.digest(of: packed),
                                              version: 1, generatedByAgentId: nil, targetRoomId: nil)
        let item = InteractiveDraftRoomTimelineItem(id: .randomEvent,
                                                    body: "Табло",
                                                    timestamp: .mock,
                                                    isOutgoing: false,
                                                    isEditable: false,
                                                    canBeRepliedTo: false,
                                                    sender: .init(id: "@assistant-aria:spiral.md"),
                                                    draft: SpiralAppDraft(content))
        #expect(item.draft.artifact != nil, "the draft packs to its own digest")
        return item
    }

    private static func viewModel(items: [RoomTimelineItemProtocol],
                                  room: JoinedRoomProxyMock = JoinedRoomProxyMock(.init(name: "")),
                                  clientProxy: ClientProxyMock,
                                  userIndicatorController: UserIndicatorControllerMock) -> TimelineViewModel {
        TimelineViewModel(roomProxy: room,
                          timelineController: TimelineControllerMock(.init(timelineItems: items)),
                          userSession: UserSessionMock(.init(clientProxy: clientProxy)),
                          mediaPlayerProvider: MediaPlayerProviderMock(),
                          userIndicatorController: userIndicatorController,
                          appMediator: AppMediatorMock(.init()),
                          analyticsService: AnalyticsServiceMock(.init()),
                          emojiProvider: EmojiProvider(userSettings: .mock()),
                          linkMetadataProvider: LinkMetadataProvider(),
                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
    }
}
