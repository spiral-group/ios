//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, the spiral.19 swap): the shared posts vectors
// (`W9-post-artifact-vectors.json`, the SDK's `crates/spiral-app-artifact/tests/data/`),
// run through the SDK's own Swift bindings. The crate runs every section in
// `cargo test`; the FFI's own tests (`spiral_post.rs`
// `every_thread_vector_crosses_the_ffi`, `spiral_catalog.rs`) are the routes
// these follow. iOS runs the sections whose rules it takes from Rust:
// - the catalogue: `catalog` through `spiralCatalogParse` and the catalogue's
//   reads, `catalog_title` through `spiralCatalogTemplateTitle`,
//   `catalog_digest` through `spiralCatalogDigestMatches`;
// - drafts and the generation thread: `publish_destination`,
//   `request_content`, `seed_content`, `thread_text`, `request_room_name` and
//   its round trip (spiral.30: the members in Rust's order and bound);
//   `seed_check` (spiral.29) through `spiralPostSeedCheck`; since spiral.7 (large posts
//   lane 1) `seed_pack`, `seed_file_check` and `draft_post` through `spiralPostSeedPack`,
//   `spiralPostSeedFileCheck` and `spiralPostFromDraft`. `seed_ref` and `draft_ref`
//   are the timeline's reads, which the crate runs; they are counted here.
// - the bridge (P5, spiral.22): `bridge_request` through
//   `spiralPostBridgeRequest`, `bridge_reply` through `spiralPostBridgeOk` and
//   `spiralPostBridgeFailure`, `bridge_time` through `spiralPostTime`,
//   `artifact_document` through `spiralPostArtifactDocument`, `shell_csp`
//   through `spiralPostShellCsp`, and the names of `haptic_strengths` and
//   `bridge_codes`; the bridge's own cap is held to `limits`.
// The other sections are counted, so a changed file is noticed; they move to
// Rust with the P1–P3 swap. `live_post_newest` (spiral.21) is the rule of
// `Room.spiralPostLivePost`, which reads the server: the crate runs it, and
// the app has no pure route to it.
//

import CryptoKit
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

@Suite
struct SpiralPostArtifactVectorsTests {
    // MARK: - Sections

    @Test
    func theSectionsAreTheCratesCounts() throws {
        let counts = ["container": 170, "pack": 39, "manifest": 42, "grant": 27, "runtime": 19, "aspect": 30, "is_post": 69,
                      "mount": 37, "template": 35, "content": 25, "marker": 28, "marker_content": 4, "live_post_newest": 26,
                      "seed_ref": 104, "draft_ref": 100]
        for (name, count) in counts {
            #expect(try section(name).count == count, "\(name)")
        }
    }

    @Test
    func catalogVectors() throws {
        var indexes: [String: String] = [:]
        try each("catalog", count: 40) { item in
            let name = try text(item["name"])
            let index: String
            if let given = item["index"] {
                index = try json(given)
            } else if let given = item["index_text"] {
                index = try String(decoding: bytes(given), as: UTF8.self)
            } else {
                index = try indexes[text(item["index_of"])].orThrow("no earlier case \(String(describing: item["index_of"]))")
            }
            indexes[name] = index
            try checkCatalog(index: index, languages: texts(item["languages"]), wanted: dictionary(item["expect"]))
        }
    }

    @Test
    func catalogTitleVectors() throws {
        let catalogs = try section("catalog")
        try each("catalog_title", count: 21) { item in
            let stored: String
            if let given = item["stored"] {
                stored = try String(decoding: bytes(given), as: UTF8.self)
            } else {
                let of = try text(item["stored_of"])
                let catalog = try catalogs.first { $0["name"] as? String == of }.orThrow("no catalog case \(of)")
                stored = try spiralCatalogParse(indexJson: json(catalog["index"]), languages: []).titlesJson()
            }
            let title = try spiralCatalogTemplateTitle(storedTitlesJson: stored, appId: text(item["app_id"]),
                                                       languages: texts(item["languages"]))
            try check("title", title, optional(dictionary(item["expect"])["title"]))
        }
    }

    @Test
    func catalogDigestVectors() throws {
        try each("catalog_digest", count: 10) { item in
            let matches = try spiralCatalogDigestMatches(bytes: bytes(item["bytes"]), expected: text(item["expected"]))
            try check("matches", matches, bool(dictionary(item["expect"])["matches"]))
        }
    }

    @Test
    func publishDestinationVectors() throws {
        try each("publish_destination", count: 23) { item in
            let destination = try spiralPostPublishDestination(hereRoomId: text(item["here_room_id"]),
                                                               livePost: marker(item["live_post"]),
                                                               publishRoomId: optional(item["publish_room_id"]),
                                                               draftTargetRoomId: optional(item["draft_target_room_id"]),
                                                               draftSender: text(item["draft_sender"]),
                                                               ownUserId: text(item["own_user_id"]))
            let wanted = try dictionary(item["expect"])
            try check("update", destination.update, marker(wanted["update"]))
            try check("publish_room_id", destination.publishRoomId, text(wanted["publish_room_id"]))
        }
    }

    @Test
    func requestContentVectors() throws {
        try each("request_content", count: 25) { item in
            let members = try list(item["members"]).map { member in
                let member = try dictionary(member)
                return try SpiralRequestMember(userId: text(member["user_id"]), name: text(member["name"]))
            }
            let content = try spiralPostRequestContent(body: text(item["body"]),
                                                       targetRoomId: text(item["target_room_id"]),
                                                       targetRoomName: text(item["target_room_name"]),
                                                       members: members,
                                                       language: text(item["language"]),
                                                       ownUserId: text(item["own_user_id"]))
            try checkContent(content, wanted: dictionary(item["expect"]))
        }
    }

    /// AGENT-PLATFORM (1.0.5, SDK spiral.7, large posts lane 1): a seed names its code's encrypted file, which is
    /// checked on the sender's own server; the code itself is in the file.
    @Test
    func seedContentVectors() throws {
        try each("seed_content", count: 85) { item in
            let content = try spiralPostSeedContent(threadRoot: text(item["thread_root"]),
                                                    inReplyTo: text(item["in_reply_to"]),
                                                    body: text(item["body"]),
                                                    title: String(decoding: bytes(item["title"]), as: UTF8.self),
                                                    aspect: text(item["aspect"]),
                                                    sha256: text(item["sha256"]),
                                                    fileJson: String(decoding: bytes(item["file_json"]), as: UTF8.self),
                                                    ownServer: text(item["own_server"]),
                                                    asks: optional(item["asks"]))
            try checkContent(content, wanted: dictionary(item["expect"]))
        }
        let first = try section("seed_content")[0]
        let seed = try spiralPostSeedContent(threadRoot: "$r", inReplyTo: "$r", body: "x", title: "", aspect: "",
                                             sha256: text(first["sha256"]), fileJson: text(first["file_json"]),
                                             ownServer: text(first["own_server"]), asks: nil)
            .orThrow("a seed was refused")
        #expect(seed.contains(#""body":"\#(spiralPostSeedBodyPrefix())x""#))
    }

    /// AGENT-PLATFORM (1.0.5, SDK spiral.7): the code packed into the seed's container, before it is uploaded.
    @Test
    func seedPackVectors() throws {
        try each("seed_pack", count: 14) { item in
            let wanted = try dictionary(item["expect"])
            do {
                let seed = try spiralPostSeedPack(source: String(decoding: bytes(item["source"]), as: UTF8.self))
                try check("refusal", nil, wanted["refusal"] as? String)
                try check("bytes", seed.packed.count, (wanted["bytes"] as? NSNumber)?.intValue)
                try check("sha256", seed.sha256, text(wanted["sha256"]))
                try check("digest", spiralPostDigest(packed: seed.packed), seed.sha256)
                if let packed = wanted["packed"] as? String {
                    try check("packed", seed.packed, Data(packed.utf8))
                }
            } catch SpiralSeedRefusal.NoCode {
                try check("refusal", "no_code", wanted["refusal"] as? String)
            } catch let SpiralSeedRefusal.SourceTooLarge(byteCount) {
                try check("refusal", "source_too_large", wanted["refusal"] as? String)
                try check("byte_count", byteCount, (wanted["byte_count"] as? NSNumber)?.uint64Value)
            }
        }
        let limits = try dictionary(Self.vectors.get()["limits"])
        #expect(spiralPostSeedSourceMaxBytes() == (limits["max_seed_source_bytes"] as? NSNumber)?.uint64Value)
    }

    /// AGENT-PLATFORM (1.0.5, SDK spiral.7): the uploaded file, checked on the sender's own server before the root.
    @Test
    func seedFileCheckVectors() throws {
        try each("seed_file_check", count: 66) { item in
            let refusal: String?
            do {
                try spiralPostSeedFileCheck(fileJson: String(decoding: bytes(item["file_json"]), as: UTF8.self),
                                            ownServer: text(item["own_server"]))
                refusal = nil
            } catch SpiralSeedRefusal.BadFile {
                refusal = "bad_file"
            }
            try check("refusal", refusal, dictionary(item["expect"])["refusal"] as? String)
        }
    }

    /// AGENT-PLATFORM (1.0.5, SDK spiral.7): a fetched draft's container, published as it is (`SpiralAppPublisher`).
    @Test
    func draftPostVectors() throws {
        try each("draft_post", count: 14) { item in
            let packed = try bytes(item["packed"])
            let wanted = try dictionary(item["expect"])
            let claim = try (item["claim"] as? String) ?? text(item["sha256"])
            do {
                let post = try spiralPostFromDraft(packed: packed, claimedSha256: claim, title: text(item["title"]), aspect: "")
                let expected = try dictionary(wanted["post"])
                try check("sha256", post.sha256, text(expected["sha256"]))
                try check("app_id", post.appId, text(expected["app_id"]))
                try check("runtime", post.runtime, text(expected["runtime"]))
                try check("title", post.title, text(expected["title"]))
            } catch let refusal as SpiralArtifactRefusal {
                let (name, reason): (String, String?) = switch refusal {
                case .TooLarge: ("too_large", nil)
                case .DigestMismatch: ("digest_mismatch", nil)
                case let .NotAContainer(fault): ("not_a_container", Self.faultName(fault))
                case .ManifestUnreadable: ("manifest_unreadable", nil)
                }
                try check("refused", name, wanted["refused"] as? String)
                try check("reason", reason, wanted["reason"] as? String)
            }
        }
    }

    private static func faultName(_ fault: SpiralContainerFault) -> String {
        String(describing: fault).unicodeScalars.reduce(into: "") { name, scalar in
            if CharacterSet.uppercaseLetters.contains(scalar) {
                name += "_" + String(scalar).lowercased()
            } else {
                name.unicodeScalars.append(scalar)
            }
        }
    }

    /// AGENT-PLATFORM (1.0.4, post budget): a new post's content from `spiralPostContentJson`, the Rust call
    /// `SpiralAppPublisher.content` wraps: the shape every reader's SDK reads, the file as an object, the budget.
    @Test
    func contentVectors() throws {
        try each("content", count: 25) { item in
            let post = try dictionary(item["post"])
            // A refusal's reason is typed since spiral.34; the shared vectors say only that nothing is built.
            let content: String?
            do {
                content = try spiralPostContentJson(post: InteractivePostContent(body: text(post["body"]),
                                                                                 appId: text(post["app_id"]),
                                                                                 runtime: text(post["runtime"]),
                                                                                 title: text(post["title"]),
                                                                                 aspect: text(post["aspect"]),
                                                                                 stateChannel: text(post["state_channel"]),
                                                                                 sha256: text(post["sha256"]),
                                                                                 url: optional(post["url"]),
                                                                                 fileJson: optional(post["file_json"])),
                                                    fileJson: text(item["file_json"]))
            } catch is SpiralPostContentRefusal {
                content = nil
            }
            try checkContent(content, wanted: dictionary(item["expect"]))
        }
    }

    /// AGENT-PLATFORM (1.0.4, SDK spiral.29; 1.0.5, spiral.7): whether a seed is written on any root, asked before
    /// its file is uploaded; the code is no longer in it (`seedPackVectors`).
    @Test
    func seedCheckVectors() throws {
        try each("seed_check", count: 12) { item in
            let refusal: String?
            do {
                try spiralPostSeedCheck(body: text(item["body"]),
                                        title: String(decoding: bytes(item["title"]), as: UTF8.self),
                                        aspect: text(item["aspect"]),
                                        asks: optional(item["asks"]))
                refusal = nil
            } catch SpiralSeedRefusal.TooLarge {
                refusal = "too_large"
            }
            let wanted = try dictionary(item["expect"])
            try check("refusal", refusal, wanted["refusal"] as? String)
        }
        let limits = try dictionary(Self.vectors.get()["limits"])
        #expect(spiralPostContentMaxBytes() == (limits["max_post_content_bytes"] as? NSNumber)?.uint64Value)
        // spiral.30: the «Change» wording's bound, which `SpiralChangeWordingTests` holds every translation to.
        #expect(spiralPostChangeWordingMaxBytes() == (limits["max_change_wording_bytes"] as? NSNumber)?.uint64Value)
    }

    @Test
    func threadTextVectors() throws {
        try each("thread_text", count: 18) { item in
            let content = try spiralPostThreadText(threadRoot: text(item["thread_root"]),
                                                   inReplyTo: text(item["in_reply_to"]),
                                                   text: text(item["text"]))
            try checkContent(content, wanted: dictionary(item["expect"]))
        }
    }

    @Test
    func requestRoomNameVectors() throws {
        try each("request_room_name", count: 41) { item in
            let name = try spiralPostRequestRoomName(rootText: text(item["root_text"]), formats: texts(item["formats"]))
            try check("name", name, optional(dictionary(item["expect"])["name"]))
        }
    }

    /// The request root's formats the app reads names back with are the ones the vectors were written for, every
    /// language's: a translation edited here and not there would stop the room's name being read back.
    @Test @MainActor
    func theAppsRequestFormatsAreTheVectors() throws {
        let formats = try texts(dictionary(Self.vectors.get()["request_room_name_round_trip"])["formats"])
        #expect(Set(InteractivePostCatalogScreenViewModel.requestBodyFormats) == Set(formats))
        #expect(InteractivePostCatalogScreenViewModel.requestBodyFormats.count == formats.count)
    }

    /// Every shipped format, with iOS's hole and with Android's, and every name: the name read back is the name
    /// written, none for the empty one.
    @Test
    func requestRoomNameRoundTrip() throws {
        let roundTrip = try dictionary(Self.vectors.get()["request_room_name_round_trip"])
        let names = try texts(roundTrip["names"])
        #expect(names.count == 53)
        var failures: [String] = []
        for hole in ["%1$@", "%1$s"] {
            let formats = try texts(roundTrip["formats"]).map { $0.replacingFirst("%1$@", with: hole) }
            #expect(formats.count == 40)
            for format in formats {
                for name in names {
                    let root = format.replacingFirst(hole, with: name)
                    let read = spiralPostRequestRoomName(rootText: root, formats: formats)
                    if read != (name.isEmpty ? nil : name) {
                        failures.append("\(format) / \(name.debugDescription): read \(read.debugDescription)")
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failed:\n\(failures.prefix(20).joined(separator: "\n"))")
    }

    // MARK: - The bridge (P5)

    /// iOS caps a request's arguments before Rust does, at Rust's limit; the
    /// rest of the file's limits are Rust's alone.
    @Test
    func theBridgeCapIsTheCrates() throws {
        let limits = try dictionary(Self.vectors.get()["limits"])
        #expect(SpiralAppBridge.maxRequestBytes == (limits["max_bridge_request_bytes"] as? NSNumber)?.intValue)
    }

    @Test
    func hapticStrengthAndCodeNames() throws {
        let strengths: [SpiralBridgeHapticStrength] = [.light, .medium, .heavy, .success, .warning]
        let codes: [SpiralBridgeCode] = [.conflict, .gone, .rejected, .unavailable, .full]
        #expect(try texts(Self.vectors.get()["haptic_strengths"]) == strengths.map(Self.strengthName))
        #expect(try texts(Self.vectors.get()["bridge_codes"]) == codes.map(Self.codeName))
    }

    @Test
    func bridgeRequestVectors() throws {
        try each("bridge_request", count: 108) { item in
            let args = try String(decoding: bytes(item["args"]), as: UTF8.self)
            if let count = item["args_bytes"] as? NSNumber {
                try check("args_bytes", args.utf8.count, count.intValue)
            }
            let granted = try texts(item["granted"]).map { name in
                try spiralPostCapabilities().first { spiralPostCapabilityName(capability: $0) == name }.orThrow("no capability \(name)")
            }
            let request = try spiralPostBridgeRequest(method: text(item["method"]), argsJson: args, granted: granted)
            let wanted = try dictionary(item["expect"])
            if let refused = wanted["refused"] {
                guard case .refused(let reply) = request else { throw VectorFailure("not refused: \(request)") }
                try check("reply", reply, text(wanted["reply"]))
                try check("reply", reply, spiralPostBridgeFailure(code: Self.code(text(refused)), message: text(wanted["message"])))
                return
            }
            try check("request", Self.requestName(request), text(wanted["request"]))
            switch request {
            case .sharedWrite(let operation, let summary):
                try checkText("op_json", operation, wanted, "op_json")
                try check("summary_json", summary, optional(wanted["summary_json"]))
            case .privateWrite(let state):
                try checkText("state_json", state, wanted, "state_json")
            case .haptic(let strength):
                try check("strength", Self.strengthName(strength), text(wanted["strength"]))
            default:
                break
            }
        }
    }

    @Test
    func bridgeReplyVectors() throws {
        try each("bridge_reply", count: 22) { item in
            let reply = if let code = item["code"] {
                try spiralPostBridgeFailure(code: Self.code(text(code)), message: text(item["message"]))
            } else {
                spiralPostBridgeOk(dataJson: optional(item["data"]))
            }
            try check("text", reply, text(dictionary(item["expect"])["text"]))
        }
    }

    @Test
    func bridgeTimeVectors() throws {
        try each("bridge_time", count: 12) { item in
            let wall = try Int64((item["wall_ms"] as? Int).orThrow("no wall_ms"))
            let floor = try Int64((item["floor_ms"] as? Int).orThrow("no floor_ms"))
            try check("text", spiralPostTime(wallMs: wall, floorMs: floor), text(dictionary(item["expect"])["text"]))
        }
    }

    @Test
    func artifactDocumentVectors() throws {
        try each("artifact_document", count: 22) { item in
            let document = try spiralPostArtifactDocument(source: bytes(item["source"]), isCompiled: bool(item["is_compiled"]),
                                                          origin: text(item["origin"]), shellOrigin: text(item["shell_origin"]))
            let wanted = try dictionary(item["expect"])
            try check("csp", document.csp, text(wanted["csp"]))
            try checkText("html", document.html, wanted, "html")
        }
    }

    @Test
    func shellCSPVectors() throws {
        try each("shell_csp", count: 19) { item in
            let csp = try spiralPostShellCsp(shellOrigin: text(item["shell_origin"]))
            let wanted = try dictionary(item["expect"])
            try check("csp", csp, text(wanted["csp"]))
            let frames = csp.split(separator: "; ").first { $0.hasPrefix("frame-src ") }.map { String($0.dropFirst("frame-src ".count)) }
            try check("frame_source", frames == "'none'" ? nil : frames, optional(wanted["frame_source"]))
        }
    }

    /// A text given exactly, or by its UTF-8 `<name>_bytes` and `<name>_sha256`.
    private func checkText(_ what: String, _ got: String, _ wanted: [String: Any], _ name: String) throws {
        if let count = wanted["\(name)_bytes"] as? NSNumber {
            try check("\(what) bytes", got.utf8.count, count.intValue)
            try check("\(what) sha256", SHA256.hash(data: Data(got.utf8)).map { String(format: "%02x", $0) }.joined(), text(wanted["\(name)_sha256"]))
            return
        }
        try check(what, got, text(wanted[name]))
    }

    private static func requestName(_ request: SpiralBridgeRequest) -> String {
        switch request {
        case .appContext: "app_context"
        case .members: "members"
        case .sharedRead: "shared_read"
        case .sharedWrite: "shared_write"
        case .privateRead: "private_read"
        case .privateWrite: "private_write"
        case .time: "time"
        case .haptic: "haptic"
        case .expand: "expand"
        case .refused: "refused"
        }
    }

    private static func strengthName(_ strength: SpiralBridgeHapticStrength) -> String {
        switch strength {
        case .light: "light"
        case .medium: "medium"
        case .heavy: "heavy"
        case .success: "success"
        case .warning: "warning"
        }
    }

    private static func codeName(_ code: SpiralBridgeCode) -> String {
        switch code {
        case .conflict: "conflict"
        case .gone: "gone"
        case .rejected: "rejected"
        case .unavailable: "unavailable"
        case .full: "full"
        }
    }

    private static func code(_ name: String) throws -> SpiralBridgeCode {
        try [.conflict, .gone, .rejected, .unavailable, .full].first { codeName($0) == name }.orThrow("no code \(name)")
    }

    // MARK: - The catalogue

    private func checkCatalog(index: String, languages: [String], wanted: [String: Any]) throws {
        let catalog: SpiralCatalog
        do {
            catalog = try spiralCatalogParse(indexJson: index, languages: languages)
        } catch let refusal as SpiralCatalogRefusal {
            let name = switch refusal {
            case .NewerFormat: "newer_format"
            case .Unreadable: "unreadable"
            }
            try check("refused", name, optional(wanted["refused"]))
            return
        }
        try check("refused", nil, optional(wanted["refused"]))

        let items = catalog.items()
        try check("item_ids", items.map(\.id), texts(wanted["item_ids"]))
        for record in try list(wanted["items"]) {
            let record = try dictionary(record)
            let id = try text(record["id"])
            let item = try items.first { $0.id == id }.orThrow("no item \(id)")
            try checkItem(item, record)
        }
        for id in try texts(wanted["needs_newer_build"]) {
            try check("resolve \(id)", resolution(catalog.resolve(id: id)), "needs_newer_app")
        }
        for (id, answer) in try dictionary(wanted["resolve"]) {
            try check("resolve \(id)", resolution(catalog.resolve(id: id)), text(answer))
        }
        for shelves in try list(wanted["sections"]) {
            let shelves = try dictionary(shelves)
            let people = try people(shelves["people"])
            let got = catalog.sections(people: people).map { [$0.id, $0.title] + $0.items.map(\.id) }
            let expected = try list(shelves["sections"]).map { section in
                let section = try dictionary(section)
                return try [text(section["id"]), text(section["title"])] + texts(section["items"])
            }
            try check("sections for \(String(describing: people))", got, expected)
        }
        for search in try list(wanted["search"]) {
            let search = try dictionary(search)
            let query = try text(search["query"])
            let found = try catalog.search(query: query, people: people(search["people"]), sectionId: optional(search["section_id"]))
            let expected = try search["found"].flatMap { $0 is NSNull ? nil : try texts($0) }
            try check("search \(query.debugDescription)", found?.map(\.id), expected)
        }
        try check("introduction", catalog.introduction().map(\.id), texts(wanted["introduction"]))
        try check("new_items", catalog.newItems().map(\.id), texts(wanted["new_items"]))
        if let titles = wanted["titles_json"] {
            try check("titles_json", catalog.titlesJson(), text(titles))
        }
    }

    private func checkItem(_ item: SpiralCatalogItem, _ record: [String: Any]) throws {
        let id = item.id
        try check("\(id) title", item.title, text(record["title"]))
        try check("\(id) description", item.description, text(record["description"]))
        try check("\(id) ask", item.ask, optional(record["ask"]))
        try check("\(id) aspect", item.aspect, text(record["aspect"]))
        try check("\(id) runtime", item.runtime, text(record["runtime"]))
        try check("\(id) source", item.source, text(record["source"]))
        try check("\(id) module", item.module, text(record["module"]))
        try check("\(id) module_sha256", item.moduleSha256, optional(record["module_sha256"]))
        try check("\(id) manifest", item.manifest, text(record["manifest"]))
        let still: [String?]? = try (record["still"] as? [String: Any]).map {
            try [text($0["path"]), optional($0["sha256"]), text($0["language"])]
        }
        try check("\(id) still", item.still.map { [$0.path, $0.sha256, $0.language] }, still)
        try check("\(id) facts", item.facts.map(Self.factName), texts(record["facts"]))
        try check("\(id) is_new", item.isNew, bool(record["is_new"]))
    }

    private func resolution(_ resolution: SpiralCatalogResolution) -> String {
        switch resolution {
        case .template: "template"
        case .needsNewerApp: "needs_newer_app"
        case .unknown: "unknown"
        }
    }

    private static func factName(_ fact: SpiralCatalogFact) -> String {
        switch fact {
        case .playersSolo: "players_solo"
        case .playersTwo: "players_two"
        case .playersGroup: "players_group"
        case .sealed: "sealed"
        case .sealedTwo: "sealed_two"
        case .secret: "secret"
        case .turns: "turns"
        case .live: "live"
        case .sameForAll: "same_for_all"
        case .score: "score"
        case .names: "names"
        case .agentFills: "agent_fills"
        case .shown: "shown"
        case .together: "together"
        }
    }

    // MARK: - Contents

    /// A content case's answer: none, the exact text, or a large text's byte count and digest.
    private func checkContent(_ content: String?, wanted: [String: Any]) throws {
        if wanted["content"] is NSNull {
            try check("refused", content, nil)
            return
        }
        let content = try content.orThrow("refused")
        if let count = wanted["bytes"] as? NSNumber {
            try check("bytes", content.utf8.count, count.intValue)
            try check("sha256", SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined(), text(wanted["sha256"]))
            return
        }
        try check("text", content, text(wanted["text"]))
    }

    private func marker(_ value: Any?) throws -> SpiralLivePostMarker? {
        guard let value, !(value is NSNull) else { return nil }
        let marker = try dictionary(value)
        return try SpiralLivePostMarker(roomId: text(marker["room_id"]), eventId: text(marker["event_id"]), roomName: text(marker["room_name"]))
    }

    // MARK: - Helpers

    /// `crates/spiral-app-artifact/tests/data/SHA256` of the SDK the components were built from.
    private static let vectorsSHA256 = "e67f80b4d1ccf4938e9cbbd048cbcbe551901a7ab8082806e04db1b865ab12a0"

    private static let vectors: Result<[String: Any], Error> = Result {
        let url = try Bundle(for: PostArtifactVectorsBundleToken.self).url(forResource: "W9-post-artifact-vectors", withExtension: "json")
            .orThrow("W9-post-artifact-vectors.json is not in the test bundle")
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == vectorsSHA256 else { throw VectorFailure("the vectors are not the crate's: \(digest)") }
        // Not `JSONSerialization`: Darwin's drops a string's leading U+FEFF (`"\\ufeff"` reads as ""), which
        // two thread-text cases are about. Swift's `JSONDecoder` keeps every character.
        return try (JSONDecoder().decode(VectorJSON.self, from: data).value as? [String: Any]).orThrow("the vectors are not an object")
    }

    private func section(_ name: String) throws -> [[String: Any]] {
        try (Self.vectors.get()[name] as? [[String: Any]]).orThrow("no section \(name)")
    }

    /// Section by section: every failure of a section, then the count.
    private func each(_ name: String, count: Int, _ check: ([String: Any]) throws -> Void) throws {
        let cases = try section(name)
        #expect(cases.count == count, "\(name)")
        var failures: [String] = []
        for item in cases {
            do {
                try check(item)
            } catch {
                failures.append("\(item["name"] as? String ?? "?"): \(error)")
            }
        }
        #expect(failures.isEmpty, "\(name): \(failures.count) failed:\n\(failures.joined(separator: "\n"))")
    }

    /// Parts as the file writes bytes: `{"text"}`, `{"hex"}`, `{"base64"}`, `{"repeat", "count"}`; a string is its text.
    private func bytes(_ value: Any?) throws -> Data {
        if let text = value as? String { return Data(text.utf8) }
        var out = Data()
        for part in try list(value) {
            let part = try dictionary(part)
            if let text = part["text"] as? String {
                out.append(Data(text.utf8))
            } else if let hex = part["hex"] as? String {
                var bytes: [UInt8] = []
                var index = hex.startIndex
                while index < hex.endIndex {
                    let next = hex.index(index, offsetBy: 2)
                    try bytes.append(UInt8(hex[index..<next], radix: 16).orThrow("not hex: \(hex)"))
                    index = next
                }
                out.append(contentsOf: bytes)
            } else if let base64 = part["base64"] as? String {
                try out.append(Data(base64Encoded: base64).orThrow("not base64"))
            } else {
                let repeated = try text(part["repeat"])
                let count = try (part["count"] as? NSNumber).orThrow("no count").intValue
                out.append(Data(String(repeating: repeated, count: count).utf8))
            }
        }
        return out
    }

    private func json(_ value: Any?) throws -> String {
        let value = try value.orThrow("no JSON")
        return try String(decoding: JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }

    private func people(_ value: Any?) throws -> UInt32? {
        guard let value, !(value is NSNull) else { return nil }
        return try UInt32((value as? NSNumber).orThrow("people not a number").intValue)
    }

    private func dictionary(_ value: Any?) throws -> [String: Any] {
        try (value as? [String: Any]).orThrow("not an object: \(String(describing: value))")
    }

    private func list(_ value: Any?) throws -> [Any] {
        try (value as? [Any]).orThrow("not a list: \(String(describing: value))")
    }

    private func text(_ value: Any?) throws -> String {
        try (value as? String).orThrow("not a string: \(String(describing: value))")
    }

    private func texts(_ value: Any?) throws -> [String] {
        try (value as? [String]).orThrow("not a list of strings: \(String(describing: value))")
    }

    private func optional(_ value: Any?) -> String? {
        value as? String
    }

    private func bool(_ value: Any?) throws -> Bool {
        try (value as? Bool).orThrow("not a boolean: \(String(describing: value))")
    }

    private func check<T: Equatable>(_ what: String, _ got: T, _ wanted: T) throws {
        if got != wanted { throw VectorFailure("\(what): got \(String(describing: got)), wanted \(String(describing: wanted))") }
    }
}

private final class PostArtifactVectorsBundleToken { }

/// A JSON value read by `JSONDecoder`, handed on as the Foundation shapes the runners read: objects, lists,
/// strings, numbers, booleans and `NSNull`. Not `JSONSerialization`, which drops a string's leading U+FEFF on
/// Darwin. Shared by the vector runners.
struct VectorJSON: Decodable {
    let value: Any

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = NSNull()
        } else if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = double
        } else if let string = try? container.decode(String.self) {
            value = string
        } else if let list = try? container.decode([VectorJSON].self) {
            value = list.map(\.value)
        } else {
            value = try container.decode([String: VectorJSON].self).mapValues(\.value)
        }
    }
}

private struct VectorFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) {
        self.description = description
    }
}

private extension Optional {
    func orThrow(_ message: String) throws -> Wrapped {
        guard let self else { throw VectorFailure(message) }
        return self
    }
}

private extension String {
    /// The text with the first `hole` replaced, matched by Unicode scalars: no grapheme rule may move the cut.
    func replacingFirst(_ hole: String, with replacement: String) -> String {
        let scalars = Array(unicodeScalars)
        let needle = Array(hole.unicodeScalars)
        guard needle.count <= scalars.count else { return self }
        for start in 0...(scalars.count - needle.count) where Array(scalars[start..<start + needle.count]) == needle {
            var out = String.UnicodeScalarView()
            out.append(contentsOf: scalars[..<start])
            out.append(contentsOf: replacement.unicodeScalars)
            out.append(contentsOf: scalars[(start + needle.count)...])
            return String(out)
        }
        return self
    }
}
