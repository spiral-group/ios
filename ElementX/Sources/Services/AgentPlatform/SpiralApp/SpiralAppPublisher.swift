//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, § 5.56): putting a post into a room, from
// whatever it came from — a draft the agent wrote, or a catalogue template.
//
// The bytes are encrypted with a fresh attachment key and uploaded; the post
// carries the `EncryptedFile`, which is what lets it be forwarded into any
// room — receivers decrypt with the key IN the event, not the room's. It goes
// out raw, for its event id: a generation thread is told which post it now
// edits, and a timeline send does not say.
//

import Foundation
import MatrixRustSDK
import Synchronization

/// How the post's content goes out, when the caller wants a say (§ 5.87:
/// asking the user when encryption refuses a verified user's devices). The
/// upload is done by then and is not repeated.
typealias RawSend = (String) async -> RawSendOutcome<String>

enum SpiralAppPublishError: Error {
    /// Past what every reader opens (Rust's pack refuses it, `spiralPostPackTemplate`): a
    /// post nobody could open. Nothing was encrypted or uploaded.
    case tooLarge(Int)
    case upload
    /// A manifest Rust packs no post from, or (a draft) bytes that aren't the agent's digest.
    case content
    /// AGENT-PLATFORM (1.0.5, SDK spiral.34): Rust refuses the post's content, as past the encrypted budget or as no
    /// post: asked before the upload (`spiralPostContentCheck`), and again once the upload's file is known.
    case contentRefused(SpiralPostContentRefusal)
    /// The person said «Not now» on the resolve sheet: nothing was sent.
    case notNow
    case send(RoomProxyError)
}

enum SpiralAppPublisher {
    /// Publish packed bytes as a post in `room`; the new event's id.
    /// AGENT-PLATFORM (1.0.5): `post` is Rust's, from its pack (`spiralPostPackTemplate`), as on Android.
    static func publish(packed: Data,
                        post: InteractivePostContent,
                        into room: JoinedRoomProxyProtocol,
                        clientProxy: ClientProxyProtocol,
                        send: RawSend? = nil) async -> Result<String, SpiralAppPublishError> {
        if let refusal = contentRefusal(of: post) { return .failure(refusal) }
        let upload: EncryptedUpload
        switch await self.upload(packed, clientProxy: clientProxy) {
        case .success(let uploaded):
            upload = uploaded
        case .failure(let error):
            return .failure(error)
        }
        let raw: String
        switch content(of: post, fileJSON: upload.fileJson) {
        case .success(let content):
            raw = content
        case .failure(let refusal):
            return .failure(.contentRefused(refusal))
        }
        let send = send ?? { await RawSendOutcome(room.sendSpiralRawEventReturningEventID(type: "m.room.message", content: $0, transactionID: nil)) }
        switch await send(raw) {
        case .sent(let eventID):
            return .success(eventID)
        case .notNow:
            return .failure(.notNow)
        case .failed(let error):
            return .failure(.send(error))
        }
    }

    /// AGENT-PLATFORM (1.0.4, post budget): a new post's content, as Rust writes it (`spiralPostContentJson`, the same
    /// call as Android's), carrying the upload's `EncryptedFile`. Refused past the encrypted budget, Rust's
    /// `MAX_POST_CONTENT_BYTES`, and for content no reader's SDK reads as a post: nothing may be sent then.
    nonisolated static func content(of post: InteractivePostContent, fileJSON: String) -> Result<String, SpiralPostContentRefusal> {
        refusable(post) { try spiralPostContentJson(post: post, fileJson: fileJSON) }
    }

    /// AGENT-PLATFORM (1.0.5, SDK spiral.34): why `content(of:fileJSON:)` would refuse a new post, asked before its
    /// artifact is uploaded. One within the last few hundred bytes of the bound passes here and is refused after it.
    nonisolated static func contentRefusal(of post: InteractivePostContent) -> SpiralAppPublishError? {
        guard case .failure(let refusal) = refusable(post, { try spiralPostContentCheck(post: post) }) else { return nil }
        return .contentRefused(refusal)
    }

    private nonisolated static func refusable<Value>(_ post: InteractivePostContent, _ body: () throws -> Value) -> Result<Value, SpiralPostContentRefusal> {
        do {
            return try .success(body())
        } catch {
            MXLog.error("[SpiralApp] Rust refused the content of a post titled with \(post.title.utf8.count) bytes: \(error); nothing is sent")
            return .failure(error as? SpiralPostContentRefusal ?? .NotAPost)
        }
    }

    /// Encrypt and upload a post's packed bytes, for every way a post goes
    /// out (a template here, an agent's draft from its card).
    static func upload(_ packed: Data, clientProxy: ClientProxyProtocol) async -> Result<EncryptedUpload, SpiralAppPublishError> {
        guard case .success(let upload) = await clientProxy.uploadEncryptedMedia(packed) else {
            return .failure(.upload)
        }
        return .success(upload)
    }

    /// What the person is told when a post is refused as too large. The
    /// string names «2 MB» itself, the same on Android (operator, 2026-12-07).
    nonisolated static var tooLargeMessage: String {
        UntranslatedL10n.screenRoomInteractivePostTooLarge
    }

    /// AGENT-PLATFORM (1.0.4, post budget): what the person is told when a new post's content is past the encrypted
    /// budget, so nothing was sent.
    nonisolated static var contentTooLargeMessage: String {
        UntranslatedL10n.screenRoomInteractivePostPublishTooLarge
    }

    /// AGENT-PLATFORM (1.0.5): what the person is told when Rust refuses a new post's content. Only `TooLarge` says the
    /// post is too large; `NotAPost` is an app or SDK bug, no draft or template a person has makes one: logged, and
    /// the person gets the ordinary error.
    nonisolated static func message(for refusal: SpiralPostContentRefusal) -> String {
        switch refusal {
        case .TooLarge:
            return contentTooLargeMessage
        case .NotAPost:
            MXLog.error("[SpiralApp] Rust read a new post's content as no post: an app or SDK bug; nothing was sent")
            return L10n.errorUnknown
        }
    }

    /// The same refusal said up front, beside a Send that is off before
    /// anything was tapped: nothing «wasn't published» yet. «2 MB» is
    /// written into both strings, as the operator approved for the first.
    nonisolated static var tooLargeToSendMessage: String {
        UntranslatedL10n.screenRoomInteractivePostTooLargeToSend
    }

    /// Pack a template's manifest TEXT and source and publish them — the
    /// digest is the client's own here, as there is no agent to claim one.
    /// AGENT-PLATFORM (1.0.5): Rust packs it and writes its post from the manifest (`spiralPostPackTemplate`), as on
    /// Android: a manifest with a blank `app_id`, or none of `runtime` or `capabilities`, is refused before the upload.
    static func publish(template manifestJSON: String,
                        source: String,
                        title: String,
                        into room: JoinedRoomProxyProtocol,
                        clientProxy: ClientProxyProtocol,
                        send: RawSend? = nil) async -> Result<String, SpiralAppPublishError> {
        let packed: SpiralPackedPost
        switch pack(manifestJSON: manifestJSON, module: source, title: title) {
        case .success(let template):
            packed = template
        case .failure(let refusal):
            return .failure(refusal)
        }
        return await publish(packed: packed.packed, post: packed.post, into: room, clientProxy: clientProxy, send: send)
    }

    /// AGENT-PLATFORM (1.0.5): a draft packed as Android packs it: Rust's pack of its manifest and source, with the
    /// post naming them (the manifest's `app_id`, `runtime` and `aspect`, the draft's title), opened by Rust under the
    /// agent's digest (`spiralPostOpen`). `tooLarge` past what readers open, `content` for anything else Rust refuses.
    /// A draft whose code is a file (1.0.5, large posts) publishes the bytes its file was read as (`read`, from
    /// `SpiralAppDraftFiles`), never packed anew; without them it is `content`.
    nonisolated static func pack(draft: SpiralAppDraft, read: Data? = nil) -> Result<SpiralPackedPost, SpiralAppPublishError> {
        open(draft: draft, read: read).map { $0.packed }
    }

    /// A draft packed and opened, as `pack(draft:read:)`: the bytes and post to publish, and the artifact its preview
    /// runs (`fix/1.0.5-post-reader-in-rust`: the draft card's pack, digest and size are Rust's, as Android's verdicts).
    nonisolated static func open(draft: SpiralAppDraft, read: Data? = nil) -> Result<(packed: SpiralPackedPost, artifact: SpiralAppArtifact), SpiralAppPublishError> {
        let packed: SpiralPackedPost
        switch draft.code {
        case .inline(let manifestJSON, let source):
            switch pack(manifestJSON: manifestJSON, module: source, title: draft.title) {
            case .success(let draftPost):
                packed = draftPost
            case .failure(let refusal):
                return .failure(refusal)
            }
        case .file:
            guard let read else { return .failure(.content) }
            switch post(fromFile: read, of: draft) {
            case .success(let post):
                packed = SpiralPackedPost(packed: read, post: post)
            case .failure(let refusal):
                return .failure(refusal)
            }
        }
        switch SpiralAppArtifact.open(packed: packed.packed, claimedDigest: draft.sha256) {
        case .success(let artifact):
            return .success((packed, artifact))
        case .failure(.TooLarge(let byteCount)):
            return .failure(.tooLarge(Int(clamping: byteCount)))
        case .failure:
            MXLog.error("[SpiralApp] draft v\(draft.version) — \(draft.sha256.prefix(12)) doesn't open under the agent's digest; nothing was uploaded")
            return .failure(.content)
        }
    }

    /// AGENT-PLATFORM (1.0.5, large posts): the post a file draft publishes as, from the bytes its file was read as
    /// (`spiralPostFromDraft`: opened under the agent's digest again, the post from the container's manifest).
    private nonisolated static func post(fromFile packed: Data, of draft: SpiralAppDraft) -> Result<InteractivePostContent, SpiralAppPublishError> {
        do {
            return try .success(spiralPostFromDraft(packed: packed, claimedSha256: draft.sha256, title: draft.title, aspect: draft.aspect))
        } catch SpiralArtifactRefusal.TooLarge(let byteCount) {
            return .failure(.tooLarge(Int(clamping: byteCount)))
        } catch {
            MXLog.error("[SpiralApp] Rust didn't make a post of draft \(draft.version): \(error); nothing was uploaded")
            return .failure(.content)
        }
    }

    /// Rust's pack (`spiralPostPackTemplate`), its refusal as the publish's own.
    private nonisolated static func pack(manifestJSON: String, module: String, title: String) -> Result<SpiralPackedPost, SpiralAppPublishError> {
        do {
            return try .success(spiralPostPackTemplate(manifestJson: manifestJSON, module: module, title: title))
        } catch SpiralPackRefusal.TooLarge(let byteCount) {
            MXLog.error("[SpiralApp] a post's artifact would be \(byteCount) bytes, past what any reader opens; nothing was uploaded")
            return .failure(.tooLarge(Int(clamping: byteCount)))
        } catch {
            MXLog.error("[SpiralApp] Rust didn't pack a post: \(error); nothing was uploaded")
            return .failure(.content)
        }
    }
}

/// A catalogue template is Rust's `SpiralCatalogItem` (P4): `/catalog/index.json` read in the
/// app's languages, its title, description, ask, still and facts already chosen there.
nonisolated extension SpiralCatalogItem: @retroactive Identifiable { }

/// A shelf: one of the catalogue's sections, with the templates this build runs of it.
nonisolated extension SpiralCatalogSection: @retroactive Identifiable {
    /// Whether the shelf holds this template.
    func holds(_ templateID: String) -> Bool {
        items.contains { $0.id == templateID }
    }
}

/// AGENT-PLATFORM (1.0.5): a catalogue template as Rust packed it for its preview and Send (`SpiralAppCatalog.artifact(of:)`).
nonisolated enum SpiralAppTemplatePacking: Equatable {
    /// It packs and opens: the post the room would get.
    case ready(SpiralAppArtifact)
    /// Past what every reader opens: Send stays off and says so.
    case tooLarge
}

/// The catalogue, from the homeserver host (Caddy, like /brand/). Rust reads it
/// (`spiralCatalogParse`): which templates this build runs, the shelves and their
/// order, search, the introduction, what is new, the facts and every language
/// choice. What stays here is reading the files and keeping the titles.
nonisolated enum SpiralAppCatalog {
    /// The app's languages, best first: what the catalogue is read in. Rust adds
    /// English and the base Ukrainian after them itself.
    static var appLanguages: [String] {
        Bundle.overrideLocalizations ?? Bundle.app.preferredLocalizations
    }

    /// What reading `index.json` gave.
    enum Fetched {
        case catalog(SpiralCatalog)
        /// A catalogue format newer than this build: update, not an error (decision 96).
        case newerFormat
        case unavailable
    }

    /// The catalogue in the app's languages. Every read keeps its titles, so a
    /// template's post is titled in the reader's language (`SpiralAppTemplateTitles`).
    static func fetch(from base: URL) async -> Fetched {
        await fetch(from: base, languages: appLanguages, titles: .standard)
    }

    static func fetch(from base: URL, languages: [String], titles: SpiralAppTemplateTitles) async -> Fetched {
        guard let index = await data(at: "index.json", from: base, upTo: Int(clamping: spiralCatalogMaxBytes())) else { return .unavailable }
        do {
            let catalog = try spiralCatalogParse(indexJson: String(decoding: index, as: UTF8.self), languages: languages)
            titles.store(titlesJSON: catalog.titlesJson())
            return .catalog(catalog)
        } catch SpiralCatalogRefusal.NewerFormat {
            return .newerFormat
        } catch {
            MXLog.error("[SpiralApp] catalogue index.json can't be read: \(error)")
            return .unavailable
        }
    }

    /// What a catalogue link's template id is to this build (decision 111).
    enum Resolution: Equatable {
        case template(SpiralCatalogItem)
        /// In the catalogue, for a runtime this build doesn't carry.
        case needsNewerApp
        /// Not in the catalogue (any more).
        case unknown
        /// The catalogue couldn't be read. A newer catalogue format is
        /// `needsNewerApp`, whatever the id.
        case unavailable
    }

    static func resolve(_ id: String, from base: URL) async -> Resolution {
        switch await fetch(from: base) {
        case .catalog(let catalog):
            switch catalog.resolve(id: id) {
            case .template(let item): .template(item)
            case .needsNewerApp: .needsNewerApp
            case .unknown: .unknown
            }
        case .newerFormat: .needsNewerApp
        case .unavailable: .unavailable
        }
    }

    /// A template packed exactly as `publish(template:)` will pack it, for a
    /// preview that is the post the room would get (§ 5.60): Rust's pack (`spiralPostPackTemplate`), opened by Rust
    /// under the digest its post names (AGENT-PLATFORM 1.0.5, as Android's catalogue). Nil while its files aren't here
    /// or when Rust packs no post from them.
    static func artifact(of template: SpiralCatalogItem, from base: URL) async -> SpiralAppTemplatePacking? {
        guard let files = await files(of: template, from: base) else { return nil }
        return packing(manifestJSON: files.manifestJSON, module: files.module, title: template.title)
    }

    /// A template's files as Rust packs and opens them (`artifact(of:)` once they are here).
    nonisolated static func packing(manifestJSON: String, module: String, title: String) -> SpiralAppTemplatePacking? {
        let packed: SpiralPackedPost
        do {
            packed = try spiralPostPackTemplate(manifestJson: manifestJSON, module: module, title: title)
        } catch SpiralPackRefusal.TooLarge {
            return .tooLarge
        } catch {
            MXLog.error("[SpiralApp] Rust didn't pack the template \(title): \(error)")
            return nil
        }
        switch SpiralAppArtifact.open(packed: packed.packed, claimedDigest: packed.post.sha256) {
        case .success(let artifact): return .ready(artifact)
        case .failure(.TooLarge): return .tooLarge
        case .failure: return nil
        }
    }

    /// A template's module and manifest text, as they are published: the
    /// compiled module when the catalogue has one (question 374).
    /// A module that is not the one the catalogue describes is nil.
    static func files(of template: SpiralCatalogItem, from base: URL) async -> (module: String, manifestJSON: String)? {
        guard let module = await data(at: template.module, from: base),
              let manifest = await data(at: template.manifest, from: base) else {
            return nil
        }
        if let expected = template.moduleSha256, !spiralCatalogDigestMatches(bytes: module, expected: expected) {
            MXLog.error("[SpiralApp] catalogue \(template.module) is not the module its index describes")
            return nil
        }
        return (String(decoding: module, as: UTF8.self), String(decoding: manifest, as: UTF8.self))
    }

    /// A template's source, for a thread with the agent: the agent edits
    /// source, never the compiled module.
    static func source(of template: SpiralCatalogItem, from base: URL) async -> String? {
        await data(at: template.source, from: base).map { String(decoding: $0, as: UTF8.self) }
    }

    /// A catalogue file's bytes, or nil when it couldn't be read.
    static func data(at path: String, from base: URL, session: URLSession = .shared) async -> Data? {
        guard let (data, response) = try? await session.data(from: base.appending(path: path)) else {
            MXLog.error("[SpiralApp] catalogue \(path) could not be read")
            return nil
        }
        return body(data, response, path: path)
    }

    /// A catalogue file's bytes, or nil when it couldn't be read or is larger than `maxBytes`: the download stops there.
    @concurrent static func data(at path: String, from base: URL, upTo maxBytes: Int, session: URLSession = .shared) async -> Data? {
        do {
            let (bytes, response) = try await session.bytes(from: base.appending(path: path))
            defer { bytes.task.cancel() }
            var data = Data()
            for try await byte in bytes {
                guard data.count < maxBytes else {
                    MXLog.error("[SpiralApp] catalogue \(path) is larger than \(maxBytes) bytes")
                    return nil
                }
                data.append(byte)
            }
            return body(data, response, path: path)
        } catch {
            MXLog.error("[SpiralApp] catalogue \(path) could not be read")
            return nil
        }
    }

    /// The bytes of a response that is the file: an HTTP status other than
    /// 2xx is the server's error page, never a module or a still. A file URL
    /// (tests, a catalogue on disk) has no status.
    static func body(_ data: Data, _ response: URLResponse, path: String) -> Data? {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            MXLog.error("[SpiralApp] catalogue \(path) answered HTTP \(http.statusCode)")
            return nil
        }
        return data
    }
}

/// The catalogue templates' titles in every language, kept from the last
/// catalogue read, so a template's post shows its title in the READER'S
/// language. A post stores its title in the publisher's language («Перетягування
/// каната» from a uk phone); until the post writes its first summary line,
/// that is all an en reader would see on its card.
///
/// Read synchronously, where a post's row is built. Every successful catalogue
/// read refreshes it (`SpiralAppCatalog.fetch`), and the session's start reads
/// the catalogue once in the background (`ChatsTabFlowCoordinator.start`), so a
/// reader who never opened the catalogue gets the titles too. Nothing kept, or
/// a template the catalogue no longer lists: the post's stored title. Rust picks
/// the title (`spiralCatalogTemplateTitle`).
nonisolated final class SpiralAppTemplateTitles: Sendable {
    /// Thread-safe, as Foundation documents; not marked `Sendable`.
    nonisolated(unsafe) let defaults: UserDefaults
    /// The kept text and the answers given from it: a row's build asks, and Rust
    /// parses the text on each call. A cache, not a rule; a new catalogue read resets it.
    private let memo = Mutex(Memo())

    /// How many app ids with no title are remembered. A post names its own app id, so
    /// the untitled ones are bounded here; the titled ones are the catalogue's, bounded by it.
    private static let maxUntitled = 16

    static let standard = SpiralAppTemplateTitles(defaults: .standard)

    /// The titles as Rust writes them (`SpiralCatalog.titlesJson`).
    private static let key = "spiralCatalogTemplateTitlesJSON"
    /// The dictionary the app kept before Rust read the catalogue: removed, never read (decision 97).
    private static let formerKey = "spiralCatalogTemplateTitles"

    private nonisolated struct Memo {
        /// Nil until first read.
        var json: String?
        /// Titles found: only a template the kept titles hold has one.
        var titles: [Question: String] = [:]
        /// Questions with no title, at most `maxUntitled`: emptied when full.
        var untitled: Set<Question> = []
    }

    private nonisolated struct Question: Hashable {
        let appID: String
        let languages: [String]
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Keeps every template's titles, those this build can't run too: their posts are still titled.
    func store(titlesJSON: String) {
        defaults.set(titlesJSON, forKey: Self.key)
        defaults.removeObject(forKey: Self.formerKey)
        memo.withLock { $0 = Memo(json: titlesJSON) }
    }

    /// The card's title for a post: a catalogue template's (`app_id` `tpl-<id>`)
    /// in the first of `languages` the catalogue carries, else nil and the post's
    /// own title stands.
    func title(forAppID appID: String, languages: [String] = SpiralAppCatalog.appLanguages) -> String? {
        memo.withLock { memo in
            let question = Question(appID: appID, languages: languages)
            if let title = memo.titles[question] {
                return title
            }
            if memo.untitled.contains(question) {
                return nil
            }
            let json = memo.json ?? defaults.string(forKey: Self.key) ?? ""
            memo.json = json
            guard !json.isEmpty, let title = spiralCatalogTemplateTitle(storedTitlesJson: json, appId: appID, languages: languages) else {
                if memo.untitled.count >= Self.maxUntitled {
                    memo.untitled.removeAll()
                }
                memo.untitled.insert(question)
                return nil
            }
            memo.titles[question] = title
            return title
        }
    }

    /// How many answers are remembered, titled and not: for the tests of the bound.
    var rememberedCount: Int {
        memo.withLock { $0.titles.count + $0.untitled.count }
    }
}
