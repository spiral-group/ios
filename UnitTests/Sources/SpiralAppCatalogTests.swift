//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: what a catalogue link's template id is to this build
// (decisions 96, 111), and the catalogue's files and kept titles. Rust reads
// `index.json` (P4); its rules are the posts crate's vectors
// (`SpiralPostArtifactVectorsTests`). What is tested here is the app's part.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing
import UIKit

// The suite itself is in SpiralLivePostTests.swift.
extension SpiralAppCatalogTests {
    /// One template this build runs, one for a runtime it predates.
    static let index = """
    {"version":1,"runtime":"1",
     "sections":[{"id":"decide","title":"Вирішити","items":["poll","later"]}],
     "items":[{"id":"poll","title":"Голосування","description":"","aspect":"4:3","source":"poll/app.jsx","manifest":"poll/manifest.json","runtime":"1.1"},
              {"id":"later","title":"Потім","description":"","aspect":"1:1","source":"later/app.jsx","manifest":"later/manifest.json","runtime":"9"}]}
    """

    private func catalogue(index: String? = Self.index) throws -> URL {
        try AppSettings.catalogueFixture(index: index)
    }

    /// The catalogue at `base` read for a reader of `languages`, keeping its titles nowhere that lasts.
    private static func load(from base: URL, languages: [String] = ["en"]) async throws -> SpiralCatalog {
        let suite = "SpiralAppCatalogTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        guard case .catalog(let catalog) = await SpiralAppCatalog.fetch(from: base, languages: languages, titles: SpiralAppTemplateTitles(defaults: defaults)) else {
            throw CatalogueUnread()
        }
        return catalog
    }

    private static func item(_ id: String, in catalog: SpiralCatalog) throws -> SpiralCatalogItem {
        try #require(catalog.items().first { $0.id == id })
    }

    /// A file larger than it may be is not read; one of exactly that size is.
    @Test
    func aFileIsReadUpToItsLimit() async throws {
        let base = try catalogue(index: "0123456789")

        #expect(await SpiralAppCatalog.data(at: "index.json", from: base, upTo: 10) == Data("0123456789".utf8))
        #expect(await SpiralAppCatalog.data(at: "index.json", from: base, upTo: 9) == nil)
        #expect(await SpiralAppCatalog.data(at: "missing.json", from: base, upTo: 10) == nil)
    }

    /// The app reads the catalogue in its own languages, best first.
    @Test
    func theCatalogueIsReadInTheAppsLanguages() async throws {
        let base = try catalogue(index: #"{"runtime":"1","sections":[{"id":"decide","title":"Вирішити","titles":{"ru":"Решить","en":"Decide"},"items":["dice"]}],"items":[{"id":"dice","title":"Кубик","titles":{"ru":"Кубик","en":"Dice"},"description":"Кидок d6","descriptions":{"ru":"Бросок d6","en":"Roll a d6"},"aspect":"1:1","source":"dice/app.jsx","manifest":"dice/manifest.json"}]}"#)
        defer { Bundle.overrideLocalizations = nil }

        Bundle.overrideLocalizations = ["ru"]
        #expect(SpiralAppCatalog.appLanguages == ["ru"])
        guard case .catalog(let russian) = await SpiralAppCatalog.fetch(from: base) else {
            Issue.record("the catalogue reads")
            return
        }
        #expect(russian.items().first?.description == "Бросок d6")
        #expect(russian.sections(people: nil).first?.title == "Решить")

        Bundle.overrideLocalizations = ["de"]
        guard case .catalog(let german) = await SpiralAppCatalog.fetch(from: base) else {
            Issue.record("the catalogue reads")
            return
        }
        #expect(german.items().first?.title == "Dice", "any other language reads the English the rest of the app shows")
    }

    @Test
    func aLinkResolvesAgainstTheCatalogue() async throws {
        let base = try catalogue()

        guard case .template(let poll) = await SpiralAppCatalog.resolve("poll", from: base) else {
            Issue.record("a runnable template resolves to itself")
            return
        }
        #expect(poll.id == "poll")
        #expect(await SpiralAppCatalog.resolve("later", from: base) == .needsNewerApp, "decision 96: update, not gone")
        #expect(await SpiralAppCatalog.resolve("nosuch", from: base) == .unknown)
    }

    @Test
    func anUnreadableCatalogueIsUnavailable() async throws {
        #expect(try await SpiralAppCatalog.resolve("poll", from: catalogue(index: nil)) == .unavailable)
        #expect(try await SpiralAppCatalog.resolve("poll", from: catalogue(index: "{")) == .unavailable)
    }

    /// A catalogue format newer than this build is "update the app", even
    /// when the rest of it no longer decodes as this build's (decision 96).
    @Test
    func aNewerCatalogueFormatAsksForAnUpdate() async throws {
        let newer = #"{"runtime":"2","templates":{"poll":{}}}"#
        #expect(try await SpiralAppCatalog.resolve("poll", from: catalogue(index: newer)) == .needsNewerApp)
        guard case .newerFormat = try await SpiralAppCatalog.fetch(from: catalogue(index: newer)) else {
            Issue.record("the carousel shows nothing it can't read, and says to update")
            return
        }
        #expect(try await SpiralAppCatalog.resolve("poll", from: catalogue(index: #"{"sections":[]}"#)) == .unavailable,
                "no format at all is broken, not newer")
    }

    /// A template compiled at `catalog:pack` is previewed and published as
    /// the compiled module, and a thread with the agent starts from its source
    /// (question 374). One packed before has only its source, for both.
    @Test
    func aCompiledTemplateIsPublishedCompiledAndEditedAsSource() async throws {
        let base = try catalogue(index: """
        {"version":1,"runtime":"1","sections":[{"id":"s","title":"S","items":["new","old"]}],
         "items":[{"id":"new","title":"N","description":"","aspect":"1:1","source":"new/app.jsx","module":"new/app.js","manifest":"new/manifest.json","stills":{"uk":"new/still.uk.jpg","ru":"new/still.ru.jpg","en":"new/still.en.jpg"}},
                  {"id":"old","title":"O","description":"","aspect":"1:1","source":"old/app.jsx","manifest":"old/manifest.json"}]}
        """)
        let files = [
            "new/app.jsx": "export default () => <p>new</p>;",
            "new/app.js": #"import { jsx as _jsx } from "react/jsx-runtime"; export default () => _jsx("p", { children: "new" });"#,
            "new/manifest.json": #"{"app_id":"tpl-new","runtime":"1","entry":"app.js","aspect":"1:1","state_channel":"matrix","capabilities":[]}"#,
            "old/app.jsx": "export default () => <p>old</p>;",
            "old/manifest.json": #"{"app_id":"tpl-old","runtime":"1","entry":"app.jsx","aspect":"1:1","state_channel":"matrix","capabilities":[]}"#
        ]
        for (path, text) in files {
            try FileManager.default.createDirectory(at: base.appending(path: path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: base.appending(path: path), atomically: true, encoding: .utf8)
        }
        let catalog = try await Self.load(from: base, languages: ["ru"])
        let new = try Self.item("new", in: catalog)
        let old = try Self.item("old", in: catalog)
        #expect(new.still?.path == "new/still.ru.jpg")
        #expect(old.still == nil)

        guard case .ready(let compiled) = await SpiralAppCatalog.artifact(of: new, from: base),
              case .ready(let source) = await SpiralAppCatalog.artifact(of: old, from: base) else {
            Issue.record("a template didn't pack")
            return
        }
        #expect(compiled.isCompiled)
        #expect(String(decoding: compiled.source, as: UTF8.self) == files["new/app.js"])
        #expect(await SpiralAppCatalog.source(of: new, from: base) == files["new/app.jsx"], "the agent is handed source")

        #expect(!source.isCompiled)
        #expect(String(decoding: source.source, as: UTF8.self) == files["old/app.jsx"])
    }

    /// `index.json` describes each module and each language's still by its
    /// SHA-256: the one it describes is published and shown, a stale one is not.
    @Test
    func aModuleOrStillTheIndexDoesNotDescribeIsRefused() async throws {
        let module = #"import { jsx as _jsx } from "react/jsx-runtime"; export default () => _jsx("p", { children: "new" });"#
        let still = Self.picture(.white)
        // Upper case: Rust's check ignores a digest's case.
        let moduleDigest = spiralPostDigest(packed: Data(module.utf8)).uppercased()
        let stillDigest = spiralPostDigest(packed: still)
        let stills = { (id: String) in #"{"uk":"\#(id)/still.uk.jpg","ru":"\#(id)/still.ru.jpg","en":"\#(id)/still.en.jpg"}"# }
        let digests = #"{"module":"\#(moduleDigest)","stills":{"uk":"\#(stillDigest)","ru":"\#(stillDigest)","en":"\#(stillDigest)"}}"#
        let base = try catalogue(index: """
        {"version":1,"runtime":"1","sections":[{"id":"s","title":"S","items":["good","stale"]}],
         "items":[{"id":"good","title":"G","description":"","aspect":"1:1","source":"good/app.jsx","module":"good/app.js","manifest":"m.json","stills":\(stills("good")),"sha256":\(digests)},
                  {"id":"stale","title":"S","description":"","aspect":"1:1","source":"stale/app.jsx","module":"stale/app.js","manifest":"m.json","stills":\(stills("stale")),"sha256":\(digests)}]}
        """)
        try Self.write([
            "good/app.js": Data(module.utf8),
            "good/still.uk.jpg": still,
            "good/still.ru.jpg": still,
            // Only the English reader's file is stale here: each language is checked against its own digest.
            "good/still.en.jpg": Self.picture(.black),
            "stale/app.js": Data(module.replacingOccurrences(of: "new", with: "old").utf8),
            "stale/still.uk.jpg": Self.picture(.black),
            "stale/still.ru.jpg": Self.picture(.black),
            "stale/still.en.jpg": Self.picture(.black),
            "m.json": Data(#"{"app_id":"tpl-x","runtime":"1","entry":"app.js","aspect":"1:1","state_channel":"matrix","capabilities":[]}"#.utf8)
        ], to: base)
        let ukrainian = try await Self.load(from: base, languages: ["uk"])
        let good = try Self.item("good", in: ukrainian)
        let stale = try Self.item("stale", in: ukrainian)
        #expect(good.moduleSha256?.lowercased() == moduleDigest.lowercased())

        #expect(await SpiralAppCatalog.artifact(of: good, from: base) != nil)
        #expect(await SpiralAppCatalog.artifact(of: stale, from: base) == nil, "a stale module is never published")
        #expect(await InteractivePostCatalogScreenViewModel.still(of: good, from: base) != nil)
        let goodInRussian = try await Self.item("good", in: Self.load(from: base, languages: ["ru"]))
        let goodInEnglish = try await Self.item("good", in: Self.load(from: base, languages: ["en"]))
        #expect(await InteractivePostCatalogScreenViewModel.still(of: goodInRussian, from: base) != nil)
        #expect(await InteractivePostCatalogScreenViewModel.still(of: goodInEnglish, from: base) == nil,
                "the chosen language's stale still is not shown")
        #expect(await InteractivePostCatalogScreenViewModel.still(of: stale, from: base) == nil, "a stale still is not shown")
    }

    /// A still Rust chose is fetched and shown, whichever language it fell back to; no still, no picture.
    @Test
    func theStillRustChoseIsFetched() async throws {
        let base = try catalogue(index: """
        {"runtime":"1","sections":[{"id":"s","title":"S","items":["uk-only","none"]}],
         "items":[{"id":"uk-only","title":"U","description":"","aspect":"1:1","source":"u.jsx","manifest":"m.json","stills":{"uk":"t/still.uk.jpg"}},
                  {"id":"none","title":"N","description":"","aspect":"1:1","source":"n.jsx","manifest":"m.json"}]}
        """)
        try Self.write(["t/still.uk.jpg": Self.picture(.white)], to: base)
        let english = try await Self.load(from: base, languages: ["en"])

        let ukrainianOnly = try Self.item("uk-only", in: english)
        #expect(ukrainianOnly.still?.language == "uk")
        #expect(await InteractivePostCatalogScreenViewModel.still(of: ukrainianOnly, from: base) != nil, "a fallback still is fetched and shown")
        let none = try Self.item("none", in: english)
        #expect(await InteractivePostCatalogScreenViewModel.still(of: none, from: base) == nil)
    }

    private static func picture(_ colour: UIColor) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { context in
            colour.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
    }

    private static func write(_ files: [String: Data], to base: URL) throws {
        for (path, data) in files {
            try FileManager.default.createDirectory(at: base.appending(path: path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: base.appending(path: path))
        }
    }

    /// A catalogue file the server answers with an error is not the file:
    /// a 404 page is never published as a template's module.
    @Test
    func anHTTPErrorIsNotTheFile() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogueURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let base = try #require(URL(string: "https://catalogue.test/catalog"))

        #expect(await SpiralAppCatalog.data(at: "dice/app.js", from: base, session: session) == nil)
        #expect(await SpiralAppCatalog.data(at: "dice/manifest.json", from: base, session: session) == Data("{}".utf8))

        let url = base.appending(path: "dice/app.js")
        let page = Data("<h1>Not Found</h1>".utf8)
        for status in [404, 500, 301] {
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil))
            #expect(SpiralAppCatalog.body(page, response, path: "dice/app.js") == nil, "HTTP \(status)")
        }
        let ok = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil))
        #expect(SpiralAppCatalog.body(page, ok, path: "dice/app.js") == page)
        let file = URLResponse(url: URL(filePath: "/tmp/app.js"), mimeType: nil, expectedContentLength: 4, textEncodingName: nil)
        #expect(SpiralAppCatalog.body(page, file, path: "dice/app.js") == page, "a file has no status")
    }
}

/// A catalogue server that has `manifest.json` files and nothing else.
private nonisolated final class CatalogueURLProtocol: URLProtocol {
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
        let found = url.lastPathComponent == "manifest.json"
        guard let response = HTTPURLResponse(url: url, statusCode: found ? 200 : 404, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/html"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((found ? "{}" : "<h1>Not Found</h1>").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { }
}

// AGENT-PLATFORM (412): a catalogue template's post is titled in the reader's language.
extension SpiralAppCatalogTests {
    /// A uk phone publishes the tug of war: the post stores «Перетягування каната». An en reader whose app has read the
    /// catalogue sees the template's en title; a post the catalogue doesn't know keeps the title it stored.
    @Test
    func aTemplatesPostIsTitledInTheReadersLanguage() async throws {
        let suite = "SpiralAppTemplateTitlesTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let index = """
        {"runtime":"1","sections":[{"id":"play","title":"Грати","items":["tug-of-war"]}],
         "items":[{"id":"tug-of-war","title":"Перетягування каната","titles":{"en":"Tug of war","ru":"Перетягивание каната"},
                   "description":"","aspect":"1:1","source":"tug-of-war/app.jsx","manifest":"tug-of-war/manifest.json"}]}
        """
        let titles = SpiralAppTemplateTitles(defaults: defaults)
        #expect(titles.title(forAppID: "tpl-tug-of-war", languages: ["en"]) == nil, "nothing kept yet: the stored title stands")

        guard case .catalog = try await SpiralAppCatalog.fetch(from: AppSettings.catalogueFixture(index: index), languages: ["uk"], titles: titles) else {
            Issue.record("the catalogue reads")
            return
        }

        #expect(titles.title(forAppID: "tpl-tug-of-war", languages: ["en-US"]) == "Tug of war", "a read keeps every language, not the reader's")
        #expect(titles.title(forAppID: "tpl-tug-of-war", languages: ["uk"]) == "Перетягування каната")
        #expect(titles.title(forAppID: "tpl-nosuch", languages: ["en"]) == nil, "a template the catalogue doesn't list keeps its stored title")
        #expect(titles.title(forAppID: "a1b2c3", languages: ["en"]) == nil, "an agent's own post isn't a template")

        let relaunched = SpiralAppTemplateTitles(defaults: defaults)
        #expect(relaunched.title(forAppID: "tpl-tug-of-war", languages: ["en"]) == "Tug of war", "kept across launches")
    }

    /// The titles are kept as Rust writes them, under a key of their own: the dictionary an earlier build kept
    /// goes and is never read (decision 97), and an answer from the old text never outlives a new read.
    @Test
    func theTitlesAreKeptAsRustWritesThem() throws {
        let suite = "SpiralAppTemplateTitlesTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["dice": ["uk": "Кубик", "en": "Old dice"]], forKey: "spiralCatalogTemplateTitles")

        let titles = SpiralAppTemplateTitles(defaults: defaults)
        #expect(titles.title(forAppID: "tpl-dice", languages: ["en"]) == nil, "the old dictionary is not read")

        let first = try spiralCatalogParse(indexJson: Self.titled("Dice"), languages: ["en"]).titlesJson()
        titles.store(titlesJSON: first)
        #expect(defaults.object(forKey: "spiralCatalogTemplateTitles") == nil, "the old dictionary goes")
        #expect(defaults.string(forKey: "spiralCatalogTemplateTitlesJSON") == first)
        #expect(titles.title(forAppID: "tpl-dice", languages: ["en"]) == "Dice")

        titles.store(titlesJSON: try spiralCatalogParse(indexJson: Self.titled("A die"), languages: ["en"]).titlesJson())
        #expect(titles.title(forAppID: "tpl-dice", languages: ["en"]) == "A die", "a new read answers anew")
    }

    /// A post names its own app id: rows of posts that aren't templates are answered, and not remembered without end.
    @Test
    func untitledAppIDsAreRememberedWithinABound() throws {
        let suite = "SpiralAppTemplateTitlesTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let titles = SpiralAppTemplateTitles(defaults: defaults)
        titles.store(titlesJSON: try spiralCatalogParse(indexJson: Self.titled("Dice"), languages: ["en"]).titlesJson())

        #expect(titles.title(forAppID: "tpl-dice", languages: ["en"]) == "Dice")
        for index in 0..<500 {
            #expect(titles.title(forAppID: "app-\(index)", languages: ["en"]) == nil)
        }
        #expect(titles.rememberedCount <= 17, "the template's title and at most 16 untitled ids")
        #expect(titles.title(forAppID: "tpl-dice", languages: ["en"]) == "Dice", "a template's title outlives the untitled ones")
    }

    private static func titled(_ english: String) -> String {
        #"{"runtime":"1","sections":[],"items":[{"id":"dice","title":"Кубик","titles":{"en":"\#(english)"},"description":"","aspect":"1:1","source":"d.jsx","manifest":"m.json"}]}"#
    }
}

private struct CatalogueUnread: Error { }
