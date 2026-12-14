//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.4, posts crate P5, SDK spiral.22): what iOS still owes
// around the bridge Rust reads (`spiralPostBridgeRequest`). Rust's rules are
// held by the shared vectors (`SpiralPostArtifactVectorsTests`); these pin the
// app's side of the contract:
// - the transport caps a request's arguments before they cross into Rust, in
//   UTF-8 bytes, with Rust's own refusal;
// - the clock and the floor reach Rust clamped, never trapping;
// - a call is checked against what this post was granted, not all nine;
// - the page a web view is served is Rust's document, under Rust's policy.
//

import Combine
import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing
import WebKit

@MainActor
struct SpiralAppBridgeTests {
    // MARK: - The cap

    private static let tooLarge = #"{"ok":false,"code":"rejected","message":"request too large"}"#

    /// `"` + n bytes + `"`.
    private static func args(_ filler: String, count: Int, tail: String = "") -> String {
        "\"" + String(repeating: filler, count: count) + tail + "\""
    }

    @Test
    func aRequestPastTheCapNeverReachesTheHandler() async {
        var reached: [String] = []
        let handler: SpiralAppMethodHandler = { method, _, _ in
            reached.append(method)
            return spiralPostBridgeOk(dataJson: nil)
        }

        let atTheCap = await SpiralAppBridge.handle(method: "at", argsJSON: Self.args("x", count: 65534), userActivation: false, by: handler)
        let past = await SpiralAppBridge.handle(method: "past", argsJSON: Self.args("x", count: 65535), userActivation: false, by: handler)

        #expect(atTheCap == #"{"ok":true,"data":null}"#)
        #expect(past == Self.tooLarge)
        #expect(reached == ["at"], "a request past 64 KiB was handed on")
    }

    /// Counted in UTF-8 bytes, as Rust and Android count them: 32,768 two-byte
    /// characters are 65,538 bytes, not 32,770 characters.
    @Test
    func theCapCountsBytesNotCharacters() async {
        var reached = 0
        let handler: SpiralAppMethodHandler = { _, _, _ in
            reached += 1
            return spiralPostBridgeOk(dataJson: nil)
        }

        let fits = await SpiralAppBridge.handle(method: "m", argsJSON: Self.args("é", count: 32767), userActivation: false, by: handler)
        let byOne = await SpiralAppBridge.handle(method: "m", argsJSON: Self.args("é", count: 32767, tail: "x"), userActivation: false, by: handler)

        #expect(fits != Self.tooLarge)
        #expect(byOne == Self.tooLarge)
        #expect(reached == 1)
    }

    /// The refusal is Rust's, word for word: what the decoder itself answers
    /// one byte past its limit.
    @Test
    func theRefusalIsRustsOwn() throws {
        let past = Self.args("x", count: SpiralAppBridge.maxRequestBytes - 1)
        guard case .refused(let reply) = spiralPostBridgeRequest(method: "time.read", argsJson: past, granted: spiralPostCapabilities()) else {
            Issue.record("Rust took \(past.utf8.count) bytes")
            return
        }
        #expect(SpiralAppBridge.tooLargeReply(past) == reply)
        #expect(SpiralAppBridge.tooLargeReply(String(past.dropLast(2)) + "\"") == nil)
    }

    // MARK: - The clock

    /// A floor past what a signed 64-bit number holds reaches Rust as the
    /// largest one, and Rust holds both to 2^53 − 1: no trap, no negative time.
    @Test
    func aFloorPastInt64IsClampedNotWrapped() {
        let reply = SpiralAppBridge.time(floor: .max, now: Date(timeIntervalSince1970: 1_733_650_000))

        #expect(reply == #"{"ok":true,"data":{"now":9007199254740991,"floor":9007199254740991}}"#)
    }

    @Test
    func aClockOutOfRangeIsClampedNotTrapped() {
        let beforeTheEpoch = SpiralAppBridge.time(floor: 0, now: Date(timeIntervalSince1970: -5))
        let farAhead = SpiralAppBridge.time(floor: 0, now: Date(timeIntervalSince1970: 1e300))
        let ordinary = SpiralAppBridge.time(floor: 1_733_649_999_000, now: Date(timeIntervalSince1970: 1_733_650_000))

        #expect(beforeTheEpoch == #"{"ok":true,"data":{"now":0,"floor":0}}"#)
        #expect(farAhead == #"{"ok":true,"data":{"now":9007199254740991,"floor":0}}"#)
        #expect(ordinary == #"{"ok":true,"data":{"now":1733650000000,"floor":1733649999000}}"#)
    }

    @Test
    func timeReadIsAnsweredWithTheSessionsFloor() async throws {
        let session = FloorSession(timeFloor: .max)

        let reply = await session.answer(method: "time.read", argsJSON: "null", granted: [.timeRead], activation: SpiralAppActivation())

        #expect(reply == #"{"ok":true,"data":{"now":9007199254740991,"floor":9007199254740991}}"#)
    }

    // MARK: - The grant

    /// Checked on every call against the mount's grant (row 12): a method of
    /// the nine that this post wasn't granted is refused.
    @Test
    func aMethodThePostWasNotGrantedIsRefused() async {
        let session = SpiralAppPreviewSession(userID: "@a:spiral.md", members: [:])

        let refused = await session.answer(method: "app.context.read", argsJSON: "null", granted: [.timeRead], activation: SpiralAppActivation())
        let served = await session.answer(method: "app.context.read", argsJSON: "null", granted: [.appContextRead], activation: SpiralAppActivation())

        #expect(refused == #"{"ok":false,"code":"rejected","message":"not granted: app.context.read"}"#)
        #expect(served.contains(#""ok":true"#))
    }

    /// The mount's grant as Rust names it: the nine, never DEBUG's
    /// `spike.report`, which no post has.
    @Test
    func theGrantIsRustsNamesOfTheMounts() {
        let all = SpiralAppBridge.granted(SpiralAppCapability.production)
        #expect(all == spiralPostCapabilities())

        let some = SpiralAppBridge.granted([.timeRead, .uiHaptic])
        #expect(some == [.timeRead, .uiHaptic])

        #expect(SpiralAppBridge.granted([.spikeReport]).isEmpty)
    }

    // MARK: - The page

    /// The artifact's document and every runtime file on its origin are
    /// served as Rust writes them, under Rust's policy: `webrtc 'block'`
    /// included, which iOS's own policy never had.
    @Test
    func anArtifactIsServedRustsDocumentUnderRustsPolicy() throws {
        let artifact = try Self.artifact()
        let handler = SpiralAppSchemeHandler()
        handler.register(artifact)
        let origin = "spiral-app://\(artifact.originHost)"
        let document = spiralPostArtifactDocument(source: artifact.source, isCompiled: artifact.manifest.isCompiled,
                                                  origin: origin, shellOrigin: "spiral-app://shell")

        let page = try Self.serve(handler, "\(origin)/index.html")
        let runtime = try Self.serve(handler, "\(origin)/runtime/v1/sdk.js")
        let source = try Self.serve(handler, "\(origin)/app.jsx")

        #expect(String(decoding: page.data, as: UTF8.self) == document.html)
        #expect(page.policy == document.csp)
        #expect(runtime.policy == document.csp)
        #expect(source.policy == document.csp)
        #expect(document.csp.contains("webrtc 'block'"))
        #expect(document.csp.contains("frame-ancestors spiral-app://shell"))
    }

    /// AGENT-PLATFORM (1.0.4, the write path's costs): pinned before the page
    /// stopped being kept beside its module. Whatever a frame asks for first,
    /// and however often: the same page, the module's own bytes, one policy
    /// for every file on the origin; two artifacts on one web view each get
    /// their own; an unregistered origin is refused, and registered again
    /// serves the same page.
    @Test
    func anArtifactOriginServesTheSameBytesInAnyOrder() throws {
        let artifact = try Self.artifact()
        let compiled = try Self.artifact(source: "export default () => null;", entry: "app.js")
        #expect(compiled.manifest.isCompiled)
        let handler = SpiralAppSchemeHandler()
        handler.register(artifact)
        handler.register(compiled)
        let origin = "spiral-app://\(artifact.originHost)"
        let compiledOrigin = "spiral-app://\(compiled.originHost)"
        let document = spiralPostArtifactDocument(source: artifact.source, isCompiled: false,
                                                  origin: origin, shellOrigin: "spiral-app://shell")
        let compiledDocument = spiralPostArtifactDocument(source: compiled.source, isCompiled: true,
                                                          origin: compiledOrigin, shellOrigin: "spiral-app://shell")

        let runtimeFirst = try Self.serve(handler, "\(origin)/runtime/v1/ui.css")
        let page = try Self.serve(handler, "\(origin)/index.html")
        let again = try Self.serve(handler, "\(origin)/")
        let source = try Self.serve(handler, "\(origin)/app.jsx")
        let compiledPage = try Self.serve(handler, "\(compiledOrigin)/index.html")
        let compiledRuntime = try Self.serve(handler, "\(compiledOrigin)/runtime/v1/bootstrap.js")

        #expect(runtimeFirst.policy == document.csp, "a runtime file asked for before the page")
        #expect(String(bytes: page.data, encoding: .utf8) == document.html)
        #expect(page.header("Content-Type") == "text/html")
        #expect(page.header("Content-Length") == String(Data(document.html.utf8).count))
        #expect(again.data == page.data, "asked for again, at `/`")
        #expect(again.policy == document.csp)
        #expect(source.data == artifact.source)
        #expect(source.policy == document.csp)
        #expect(String(bytes: compiledPage.data, encoding: .utf8) == compiledDocument.html)
        #expect(compiledDocument.html.contains("data-compiled"))
        #expect(compiledPage.policy == compiledDocument.csp)
        #expect(compiledRuntime.policy == compiledDocument.csp)

        handler.unregister(host: artifact.originHost)
        let refused = try CapturingTask(#require(URL(string: "\(origin)/index.html")))
        handler.webView(WKWebView(), start: refused)
        #expect(refused.error != nil, "an unregistered origin is served nothing")
        #expect(try Self.serve(handler, "\(compiledOrigin)/index.html").data == compiledPage.data, "the other artifact stays")

        handler.register(artifact)
        let registeredAgain = try Self.serve(handler, "\(origin)/index.html")
        #expect(registeredAgain.data == page.data)
        #expect(registeredAgain.policy == document.csp)
    }

    /// The shell's policy is Rust's for `spiral-app://shell`, and it still
    /// frames every artifact origin (`spiral-app:`).
    @Test
    func theShellIsServedRustsPolicyAndFramesArtifacts() throws {
        let shell = try Self.serve(SpiralAppSchemeHandler(), "spiral-app://shell/index.html")

        #expect(shell.policy == spiralPostShellCsp(shellOrigin: "spiral-app://shell"))
        #expect(shell.policy?.contains("frame-src spiral-app:;") == true)
        #expect(shell.policy?.contains("webrtc 'block'") == true)
    }

    // MARK: - A write's log line

    /// AGENT-PLATFORM (1.0.4, the write path's costs): a refused write's line
    /// names the operation's kind and path, never a value.
    @Test
    func aRefusedWritesLineNamesItsKindAndPathOnly() {
        #expect(SpiralAppWireJSON.describe(operationJSON: #"{"set":{"path":"board.e4","value":"secret"}}"#) == "set board.e4")
        #expect(SpiralAppWireJSON.describe(operationJSON: #"{"incr":{"path":["by","@a:b.c","n"],"by":1}}"#) == "incr by.@a:b.c.n")
        #expect(SpiralAppWireJSON.describe(operationJSON: #"{"batch":{"ops":[]}}"#) == "batch ")
        #expect(SpiralAppWireJSON.describe(operationJSON: #"{"set":{"path":"a"},"del":{"path":"b"}}"#) == "?")
        #expect(SpiralAppWireJSON.describe(operationJSON: "not json") == "?")
    }

    /// A write that went through is logged without parsing its operation: a
    /// drag writes a stream. Its kind as its text starts, when that is a plain
    /// word, and its size in bytes; never a value, never another key.
    @Test
    func aWriteThatWentThroughIsLoggedByItsKindAndSizeUnparsed() {
        #expect(SpiralAppWireJSON.brief(operationJSON: #"{"set":{"path":"board.e4","value":"secret"}}"#) == "set (44 B)")
        #expect(SpiralAppWireJSON.brief(operationJSON: #"{"set":{"path":"a","value":"é"}}"#) == "set (33 B)", "UTF-8 bytes")
        #expect(SpiralAppWireJSON.brief(operationJSON: " \n{ \"listAppend\" : {}}") == "listAppend (22 B)", "spaced")
        #expect(SpiralAppWireJSON.brief(operationJSON: #"{"setIfAbsent":{}}"#) == "setIfAbsent (18 B)")
        #expect(SpiralAppWireJSON.brief(operationJSON: #"{"s\u0065t":{}}"#).hasPrefix("? "), "an escaped key")
        #expect(SpiralAppWireJSON.brief(operationJSON: #"{"my secret":1}"#).hasPrefix("? "), "not a plain word")
        #expect(SpiralAppWireJSON.brief(operationJSON: #"{"abcdefghijklmnopq":1}"#).hasPrefix("? "), "past 16 letters")
        #expect(SpiralAppWireJSON.brief(operationJSON: #"{"abcdefghijklmnop":1}"#).hasPrefix("abcdefghijklmnop "), "16 letters")
        #expect(SpiralAppWireJSON.brief(operationJSON: #"{"":1}"#).hasPrefix("? "))
        #expect(SpiralAppWireJSON.brief(operationJSON: #"{"set"#).hasPrefix("? "), "cut short")
        #expect(SpiralAppWireJSON.brief(operationJSON: "[1]") == "? (3 B)")
        #expect(SpiralAppWireJSON.brief(operationJSON: "") == "? (0 B)")
    }

    // MARK: - Helpers

    private static func artifact(source: String = "export default () => '</script><b>';",
                                 entry: String = "app.jsx") throws -> SpiralAppArtifact {
        let manifest = #"{"app_id":"bridge-test","runtime":"1","entry":"\#(entry)","capabilities":["time.read"]}"#
        let packed = SpiralAppContainer.pack(manifestJSON: manifest, entry: entry, source: source)
        return try #require(SpiralAppArtifact.verified(packed: packed, claimedDigest: SpiralAppArtifact.digest(of: packed)))
    }

    private static func serve(_ handler: SpiralAppSchemeHandler, _ address: String) throws -> CapturingTask {
        let task = try CapturingTask(#require(URL(string: address), "not a URL: \(address)"))
        handler.webView(WKWebView(), start: task)
        #expect(task.error == nil, "\(address): \(String(describing: task.error))")
        #expect(task.isFinished, "\(address) was not answered")
        return task
    }

    /// What the scheme handler answers, as WebKit would receive it.
    private final class CapturingTask: NSObject, WKURLSchemeTask {
        let request: URLRequest
        private(set) var response: URLResponse?
        private(set) var data = Data()
        private(set) var isFinished = false
        private(set) var error: Error?

        var policy: String? {
            header("Content-Security-Policy")
        }

        func header(_ name: String) -> String? {
            (response as? HTTPURLResponse)?.value(forHTTPHeaderField: name)
        }

        init(_ url: URL) {
            request = URLRequest(url: url)
        }

        func didReceive(_ response: URLResponse) {
            self.response = response
        }

        func didReceive(_ data: Data) {
            self.data.append(data)
        }

        func didFinish() {
            isFinished = true
        }

        func didFailWithError(_ error: Error) {
            self.error = error
        }
    }

    /// A session answering only the clock, with the floor it is given.
    private final class FloorSession: SpiralAppSessionProtocol {
        let timeFloor: UInt64
        var snapshotPublisher: AnyPublisher<SpiralAppStateReader.Snapshot, Never> {
            Empty().eraseToAnyPublisher()
        }

        var context: [String: Any] {
            [:]
        }

        var snapshot: SpiralAppStateReader.Snapshot {
            .init(stateJSON: "{}", seq: 0, readiness: .ready, summary: nil)
        }

        init(timeFloor: UInt64) {
            self.timeFloor = timeFloor
        }

        func members() async -> [String: Any] {
            [:]
        }

        func apply(operationJSON: String, summaryJSON: String?, touched: Bool) async -> Result<Void, SpiralAppPostError> {
            .failure(.notApplicable)
        }
    }
}
