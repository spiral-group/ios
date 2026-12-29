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

    /// Rust's pack refuses a template past what readers open, before anything is encrypted or uploaded.
    @Test("A template past the readers' limit is never uploaded")
    func templatePastTheLimit() async throws {
        let clientProxy = Self.clientProxy()
        var sent = false

        let source = try String(repeating: "x", count: Self.sourceBytes(packingTo: Self.limit + 1))
        let result = await SpiralAppPublisher.publish(template: Self.manifestJSON, source: source, title: "Big",
                                                      into: JoinedRoomProxyMock(.init(name: "")), clientProxy: clientProxy) { _ in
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

    @Test("A template exactly at the readers' limit is uploaded")
    func templateAtTheLimit() async throws {
        let clientProxy = Self.clientProxy()

        let source = try String(repeating: "x", count: Self.sourceBytes(packingTo: Self.limit))
        let result = await SpiralAppPublisher.publish(template: Self.manifestJSON, source: source, title: "Edge",
                                                      into: JoinedRoomProxyMock(.init(name: "")), clientProxy: clientProxy) { _ in .sent("$post") }

        #expect((try? result.get()) == "$post")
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
    func aTemplatesContentIsRustsWithTheUploadsFile() async throws {
        let clientProxy = Self.clientProxy()
        var sent: [String] = []

        let result = await SpiralAppPublisher.publish(packed: Data(count: 16),
                                                      post: Self.post(appID: "tpl-poll", title: "Опитування"),
                                                      into: JoinedRoomProxyMock(.init(name: "")),
                                                      clientProxy: clientProxy) { content in
            sent.append(content)
            return .sent("$post")
        }

        #expect((try? result.get()) == "$post")
        let post = InteractivePostContent(body: "Опитування", appId: "tpl-poll", runtime: "1", title: "Опитування", aspect: "1:1",
                                          stateChannel: "matrix", sha256: "ab12", url: nil, fileJson: nil)
        #expect(try sent == [spiralPostContentJson(post: post, fileJson: Self.fileJSON)])
        #expect(sent.first?.contains(#""url":"mxc:\/\/spiral.md\/x""#) == true, "the upload's file, in Rust's own writing")
    }

    /// Past the encrypted budget Rust refuses the content, and nothing is uploaded or sent: the server used to answer 413.
    @Test
    func aTemplateOverTheBudgetIsNeverSent() async {
        let clientProxy = Self.clientProxy()
        var sent = false

        let result = await SpiralAppPublisher.publish(packed: Data(count: 16),
                                                      post: Self.post(appID: "tpl-poll", title: String(repeating: "x", count: Int(spiralPostContentMaxBytes()) / 2 + 1)),
                                                      into: JoinedRoomProxyMock(.init(name: "")),
                                                      clientProxy: clientProxy) { _ in
            sent = true
            return .sent("$post")
        }

        guard case .failure(.contentRefused(.TooLarge)) = result else {
            Issue.record("expected contentRefused(TooLarge), got \(result)")
            return
        }
        #expect(!sent)
        #expect(clientProxy.uploadEncryptedMediaCallsCount == 0, "refused before the upload")
        #expect(SpiralAppPublisher.contentTooLargeMessage == UntranslatedL10n.screenRoomInteractivePostPublishTooLarge)
    }

    /// «Not now» on the resolve sheet is its own answer, said as nothing; a failed send is a failure.
    @Test
    func notNowIsNotAFailure() async {
        let notNow = await SpiralAppPublisher.publish(packed: Data(count: 16), post: Self.post(appID: "tpl-poll", title: "Опитування"),
                                                      into: JoinedRoomProxyMock(.init(name: "")),
                                                      clientProxy: Self.clientProxy()) { _ in .notNow }
        guard case .failure(.notNow) = notNow else {
            Issue.record("expected notNow, got \(notNow)")
            return
        }
        let failed = await SpiralAppPublisher.publish(packed: Data(count: 16), post: Self.post(appID: "tpl-poll", title: "Опитування"),
                                                      into: JoinedRoomProxyMock(.init(name: "")),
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
        #expect(Self.packedCount(of: item.draft) > Self.limit)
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

    /// The tests' own count of a container's bytes agrees with what Rust's pack writes.
    @Test
    func theTestsCountIsWhatRustsPackWrites() throws {
        for source in ["", "x", String(repeating: "й", count: 1000)] {
            let packed = try spiralPostPack(manifestJson: Self.manifestJSON, entry: "app.jsx", source: Data(source.utf8))
            #expect(Self.handPacked(source: source) == packed)
        }
    }

    @Test
    func aDraftPastTheReadersLimitSaysSoAndItsSendIsOff() throws {
        let draft = try Self.draftItem(sourceBytes: Self.sourceBytes(packingTo: Self.limit + 1)).draft
        #expect(Self.packedCount(of: draft) == Self.limit + 1)
        #expect(SpiralAppDraftPacking(draft).artifact == nil)
        #expect(SpiralAppDraftPacking(draft).publishRefusal == UntranslatedL10n.screenRoomInteractivePostTooLargeToSend, "the card's line, and Send off")
    }

    @Test
    func aDraftExactlyAtTheReadersLimitKeepsItsSend() throws {
        let draft = try Self.draftItem(sourceBytes: Self.sourceBytes(packingTo: Self.limit)).draft
        #expect(Self.packedCount(of: draft) == Self.limit)
        #expect(SpiralAppDraftPacking(draft).artifact != nil)
        #expect(SpiralAppDraftPacking(draft).publishRefusal == nil)
    }

    /// AGENT-PLATFORM (1.0.5): a draft that is both says it is too large: Rust's pack refuses it before any digest
    /// is taken, as Android's draft verdict does. Within the limit, a digest that isn't the agent's says so.
    @Test
    func aDraftTooLargeSaysSoBeforeItsDigestAndABadDigestWithinTheLimitSaysSo() throws {
        func draft(sourceBytes: Int) -> SpiralAppDraft {
            SpiralAppDraft(InteractiveDraftContent(body: "Табло", title: "Табло", aspect: "1:1",
                                                   source: .inline(manifestJson: Self.manifestJSON, source: String(repeating: "x", count: sourceBytes), sha256: String(repeating: "0", count: 64)),
                                                   version: 1, generatedByAgentId: nil, targetRoomId: nil))
        }
        let both = try draft(sourceBytes: Self.sourceBytes(packingTo: Self.limit + 1))
        #expect(SpiralAppDraftPacking(both).artifact == nil)
        #expect(SpiralAppDraftPacking(both).publishRefusal == UntranslatedL10n.screenRoomInteractivePostTooLargeToSend)

        let badDigest = draft(sourceBytes: 16)
        #expect(SpiralAppDraftPacking(badDigest).artifact == nil)
        #expect(SpiralAppDraftPacking(badDigest).publishRefusal == UntranslatedL10n.screenRoomInteractiveDraftBadDigest)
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

    // MARK: - Each refusal in its own words, and nothing uploaded (1.0.5)

    /// Only `TooLarge` says the post is too large; `NotAPost`, an app or SDK bug, is the ordinary error.
    @Test("Each content refusal maps to its own words")
    func contentRefusalWords() {
        #expect(SpiralAppPublisher.message(for: .TooLarge) == UntranslatedL10n.screenRoomInteractivePostPublishTooLarge)
        #expect(SpiralAppPublisher.message(for: .NotAPost) == L10n.errorUnknown)
        let tooLarge = [UntranslatedL10n.screenRoomInteractivePostPublishTooLarge, UntranslatedL10n.screenRoomInteractivePostTooLarge]
        #expect(!tooLarge.contains(SpiralAppPublisher.message(for: .NotAPost)), "no post is said to be too large unless it is")
    }

    /// Rust reads the manifest (`spiralPostManifest`): an `app_id` of Unicode white space is none, as an empty one.
    @Test("A manifest with a blank app_id is refused through Rust", arguments: ["", " ", "\t", "\u{3000}", "\u{a0}"])
    func blankAppIDManifest(appID: String) throws {
        let json = try Self.manifestJSON(appID: appID)
        #expect(spiralPostManifest(json: json)?.appId == nil)
        #expect(spiralPostManifest(json: Self.manifestJSON)?.appId == "gen-abc")
    }

    @Test("A template whose manifest has a blank app_id uploads nothing")
    func blankAppIDTemplate() async throws {
        let clientProxy = Self.clientProxy()
        var sent = false

        let result = try await SpiralAppPublisher.publish(template: Self.manifestJSON(appID: "\u{3000}"),
                                                          source: "export default () => null;",
                                                          title: "Опитування",
                                                          into: JoinedRoomProxyMock(.init(name: "")),
                                                          clientProxy: clientProxy) { _ in
            sent = true
            return .sent("$post")
        }

        guard case .failure(.content) = result else {
            Issue.record("expected content, got \(result)")
            return
        }
        #expect(clientProxy.uploadEncryptedMediaCallsCount == 0, "refused before the upload")
        #expect(!sent)
    }

    /// The post a template publishes is Rust's pack of it: the manifest's `app_id`, `runtime` and `aspect`.
    @Test("A template's post is Rust's pack of its manifest")
    func templatePostIsRusts() async throws {
        let clientProxy = Self.clientProxy()
        var sent: [String] = []
        let manifest = #"{"app_id":"tpl-poll","runtime":"1.2","entry":"app.js","aspect":"4:3","capabilities":[]}"#
        let module = "export default () => null;"

        let result = await SpiralAppPublisher.publish(template: manifest, source: module, title: "Опитування",
                                                      into: JoinedRoomProxyMock(.init(name: "")), clientProxy: clientProxy) { content in
            sent.append(content)
            return .sent("$post")
        }

        #expect((try? result.get()) == "$post")
        let packed = try spiralPostPackTemplate(manifestJson: manifest, module: module, title: "Опитування")
        #expect(clientProxy.uploadEncryptedMediaReceivedData == packed.packed)
        #expect(try sent == [spiralPostContentJson(post: packed.post, fileJson: Self.fileJSON)])
        #expect(packed.post.appId == "tpl-poll")
        #expect(packed.post.runtime == "1.2")
        #expect(packed.post.aspect == "4:3")
    }

    /// Rust titles a post whose title is blank with the manifest's `app_id`, so no post goes out naming nothing.
    @Test("A template with a blank title goes out titled with its app_id")
    func templateBlankTitle() async throws {
        let clientProxy = Self.clientProxy()
        var sent: [String] = []
        let manifest = #"{"app_id":"tpl-poll","runtime":"1","entry":"app.jsx","capabilities":[]}"#

        let result = await SpiralAppPublisher.publish(template: manifest, source: "export default () => null;", title: " ",
                                                      into: JoinedRoomProxyMock(.init(name: "")), clientProxy: clientProxy) { content in
            sent.append(content)
            return .sent("$post")
        }

        #expect((try? result.get()) == "$post")
        let content = try Self.object(#require(sent.first))
        #expect(content["title"] as? String == "tpl-poll")
        #expect(content["body"] as? String == "tpl-poll")
    }

    /// The post's aspect is the manifest's, as Android's, whatever the draft's event says.
    @Test("A draft's post takes the manifest's aspect, not the event's")
    func draftAspectIsTheManifests() async throws {
        let clientProxy = Self.clientProxy()
        let room = JoinedRoomProxyMock(.init(name: ""))
        room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .success("$post")
        let manifest = #"{"app_id":"gen-abc","runtime":"1","entry":"app.jsx","aspect":"4:3","capabilities":[]}"#
        let source = "export default () => null;"
        let packed = SpiralAppTestContainer.pack(manifestJSON: manifest, entry: "app.jsx", source: source)
        let item = Self.draftItem(InteractiveDraftContent(body: "Табло", title: "Табло", aspect: "16:9", source: .inline(manifestJson: manifest, source: source, sha256: spiralPostDigest(packed: packed)), version: 1,
                                                          generatedByAgentId: nil, targetRoomId: nil))
        let viewModel = Self.viewModel(items: [item], room: room, clientProxy: clientProxy, userIndicatorController: UserIndicatorControllerMock())

        // The log can be mailed to support: a draft is its version and digest there, never its title.
        let log = try await LogCapture.text { await viewModel.publishInteractiveDraft(itemID: item.id) }
        #expect(log.contains("draft v1 — \(item.draft.sha256.prefix(12))"))
        #expect(!log.contains("Табло"), "\(log)")

        let sent = try #require(room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedArguments?.content)
        #expect(try Self.object(sent)["aspect"] as? String == "4:3")
    }

    /// Rust's pack opens a draft under the agent's digest itself: one that isn't it is refused, and nothing goes up.
    @Test("A draft whose bytes aren't the agent's digest is refused by Rust, with nothing uploaded")
    func draftDigestMismatch() async throws {
        let clientProxy = Self.clientProxy()
        let userIndicatorController = UserIndicatorControllerMock()
        let room = JoinedRoomProxyMock(.init(name: ""))
        let item = Self.draftItem(InteractiveDraftContent(body: "Табло", title: "Табло", aspect: "1:1", source: .inline(manifestJson: Self.manifestJSON, source: "export default () => null;", sha256: String(repeating: "0", count: 64)),
                                                          version: 1, generatedByAgentId: nil, targetRoomId: nil))
        guard case .failure(.content) = SpiralAppPublisher.pack(draft: item.draft) else {
            Issue.record("expected content")
            return
        }
        let viewModel = Self.viewModel(items: [item], room: room, clientProxy: clientProxy, userIndicatorController: userIndicatorController)

        // The log can be mailed to support: a draft is its version and digest there, never its title.
        let log = try await LogCapture.text { await viewModel.publishInteractiveDraft(itemID: item.id) }
        #expect(log.contains("draft v1 — \(item.draft.sha256.prefix(12))"))
        #expect(!log.contains("Табло"), "\(log)")

        #expect(clientProxy.uploadEncryptedMediaCallsCount == 0)
        #expect(room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0)
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(titles.contains(UntranslatedL10n.screenRoomInteractiveDraftBadDigest))
    }

    /// A draft whose manifest has a blank `app_id` is refused, and no «generated» post goes out in its place.
    @Test("A draft whose manifest has a blank app_id uploads nothing")
    func blankAppIDDraft() async throws {
        let clientProxy = Self.clientProxy()
        let userIndicatorController = UserIndicatorControllerMock()
        let room = JoinedRoomProxyMock(.init(name: ""))
        let manifest = try Self.manifestJSON(appID: " ")
        let source = "export default () => null;"
        let packed = SpiralAppTestContainer.pack(manifestJSON: manifest, entry: "app.jsx", source: source)
        let item = Self.draftItem(InteractiveDraftContent(body: "Табло", title: "Табло", aspect: "1:1", source: .inline(manifestJson: manifest, source: source, sha256: spiralPostDigest(packed: packed)), version: 1,
                                                          generatedByAgentId: nil, targetRoomId: nil))
        let viewModel = Self.viewModel(items: [item], room: room, clientProxy: clientProxy, userIndicatorController: userIndicatorController)

        await viewModel.publishInteractiveDraft(itemID: item.id)

        #expect(clientProxy.uploadEncryptedMediaCallsCount == 0)
        #expect(room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDCallsCount == 0)
        let titles = userIndicatorController.submitIndicatorDelayReceivedInvocations.map(\.indicator.title)
        #expect(titles.contains(UntranslatedL10n.screenRoomInteractiveDraftBadDigest))
    }

    /// The post a draft publishes is Rust's pack of it, as on Android: the manifest's `app_id` and `runtime`.
    @Test("A draft's post is Rust's pack of its manifest")
    func draftPostIsRusts() async throws {
        let clientProxy = Self.clientProxy()
        let room = JoinedRoomProxyMock(.init(name: ""))
        room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReturnValue = .success("$post")
        let item = try Self.draftItem(sourceBytes: 16)
        let viewModel = Self.viewModel(items: [item], room: room, clientProxy: clientProxy, userIndicatorController: UserIndicatorControllerMock())

        await viewModel.publishInteractiveDraft(itemID: item.id)

        let packed = try spiralPostPackTemplate(manifestJson: item.draft.inlineManifestJSON, module: item.draft.inlineSource, title: item.draft.title)
        #expect(clientProxy.uploadEncryptedMediaReceivedData == packed.packed)
        let content = room.sendSpiralRawEventReturningEventIDTypeContentTransactionIDReceivedArguments?.content
        #expect(try content == spiralPostContentJson(post: packed.post, fileJson: Self.fileJSON))
        #expect(packed.post.appId == "gen-abc")
    }

    // MARK: - Helpers

    private static let manifestJSON = #"{"app_id":"gen-abc","runtime":"1","entry":"app.jsx","capabilities":[]}"#
    private static func manifestJSON(appID: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: ["app_id": appID, "runtime": "1", "entry": "app.jsx", "capabilities": []] as [String: Any])
        return String(decoding: data, as: UTF8.self)
    }

    private static func object(_ content: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
    }

    private static func post(appID: String, title: String) -> InteractivePostContent {
        InteractivePostContent(body: title, appId: appID, runtime: "1", title: title, aspect: "1:1",
                               stateChannel: "matrix", sha256: "ab12", url: nil, fileJson: nil)
    }

    private static func packedCount(of draft: SpiralAppDraft) -> Int {
        handPacked(manifestJSON: draft.inlineManifestJSON, source: draft.inlineSource).count
    }

    /// The container's bytes as the format writes them, here past the readers' limit too, where Rust's pack refuses:
    /// what an agent past the limit would have sent, under an honest digest.
    private static func handPacked(manifestJSON: String = manifestJSON, source: String) -> Data {
        var bytes = Data("SPIRALv1\n".utf8)
        for (name, body) in [("manifest.json", Data(manifestJSON.utf8)), ("app.jsx", Data(source.utf8))] {
            bytes.append(Data("\(name)\n\(body.count)\n".utf8))
            bytes.append(body)
        }
        return bytes
    }

    private static let fileJSON = #"{"url":"mxc://spiral.md/x","key":{"k":"secret"},"iv":"i","hashes":{"sha256":"h"},"v":"v2"}"#

    /// How many source bytes pack, with `manifestJSON`, to exactly `target` bytes.
    private static func sourceBytes(packingTo target: Int) throws -> Int {
        let bare = handPacked(source: "").count
        // The source's length is written in decimal too, so a few digits more than the empty one's.
        for digits in 0...8 {
            let candidate = target - bare - digits
            let source = String(repeating: "x", count: max(candidate, 0))
            if handPacked(source: source).count == target {
                return candidate
            }
        }
        throw CancellationError()
    }

    /// Rust's packing of a template whose container would be `target` bytes (`SpiralAppCatalog.packing`).
    private static func templateArtifact(packingTo target: Int) throws -> SpiralAppTemplatePacking {
        let source = try String(repeating: "x", count: sourceBytes(packingTo: target))
        #expect(handPacked(source: source).count == target)
        return try #require(SpiralAppCatalog.packing(manifestJSON: manifestJSON, module: source, title: "Табло"))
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
        let source = String(repeating: "x", count: sourceBytes)
        let packed = handPacked(source: source)
        let item = draftItem(InteractiveDraftContent(body: "Табло", title: "Табло", aspect: "1:1",
                                                     source: .inline(manifestJson: manifestJSON, source: source, sha256: spiralPostDigest(packed: packed)),
                                                     version: 1, generatedByAgentId: nil, targetRoomId: nil))
        if packed.count <= limit {
            #expect(SpiralAppDraftPacking(item.draft).artifact != nil, "the draft packs to its own digest")
        }
        return item
    }

    private static func draftItem(_ content: InteractiveDraftContent) -> InteractiveDraftRoomTimelineItem {
        InteractiveDraftRoomTimelineItem(id: .randomEvent,
                                         body: content.title,
                                         timestamp: .mock,
                                         isOutgoing: false,
                                         isEditable: false,
                                         canBeRepliedTo: false,
                                         sender: .init(id: "@assistant-aria:spiral.md"),
                                         draft: SpiralAppDraft(content))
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
                          linkMetadataProvider: LinkMetadataProvider(userSession: UserSessionMock(.init())),
                          timelineControllerFactory: TimelineControllerFactoryMock(.init()))
    }
}

/// AGENT-PLATFORM (1.0.5, SDK spiral.7): an inline draft's code, as these tests build every draft.
private extension SpiralAppDraft {
    var inlineManifestJSON: String {
        guard case .inline(let manifestJSON, _) = code else { return "" }
        return manifestJSON
    }

    var inlineSource: String {
        guard case .inline(_, let source) = code else { return "" }
        return source
    }
}
