//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 4.2): the native end of the shell's
// bridge.
//
// Shape reused verbatim from the retired Element Call bridge
// (`attic/element-call/src/spiral/bridge.ts`): a reply-style handler whose
// `postMessage` returns a Promise, answering with `{ok:true,data}` or
// `{ok:false,code,message}` over a small closed set of codes. The team
// already reads those codes, and `conflict` already means what a state
// collision means here.
//
// The untrusted app never reaches this. It lives in a sandboxed
// opaque-origin subframe with no `window.webkit`; only the shell — the main
// frame — can call, and `isMainFrame` is checked on every message rather
// than assumed.
//
// AGENT-PLATFORM (1.0.4, posts crate P5, SDK spiral.22): the envelope and the
// `time.read` answer are Rust's (`spiralPostBridgeOk`, `spiralPostBridgeFailure`,
// `spiralPostTime`), the same text on both apps; what a request asks is read
// there too (`SpiralAppSessionProtocol.answer`). This end caps a request's
// arguments before they go anywhere, and pairs each reply with its request
// through WebKit's reply handler: no envelope carries a request id.
//

import Foundation
import MatrixRustSDK
import WebKit

/// Answers one method call from the shell: the method, its arguments as the
/// frame wrote them (JSON text), and the frame's own `userActivation`.
///
/// Returns the JSON string the shell will parse. Implementations must not
/// throw: a refusal is a value, not an error, so a hostile caller cannot
/// distinguish "denied" from "crashed".
typealias SpiralAppMethodHandler = @MainActor (String, String, Bool) async -> String

final class SpiralAppBridge: NSObject, WKScriptMessageHandlerWithReply {
    /// Handler name, reachable only from ``SpiralAppContentWorld/host``.
    static let handlerName = "spiralAppRequest"

    private let handler: SpiralAppMethodHandler

    init(handler: @escaping SpiralAppMethodHandler) {
        self.handler = handler
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        // The shell is the main frame; the app is a subframe. A call from
        // anywhere else means the two-document design has been broken, and
        // the only safe response is to refuse and say so loudly.
        guard message.frameInfo.isMainFrame else {
            MXLog.error("[SpiralApp] bridge call from a subframe — refusing")
            replyHandler(spiralPostBridgeFailure(code: .rejected, message: "not callable from this frame"), nil)
            return
        }

        guard message.name == Self.handlerName,
              let body = message.body as? [String: Any],
              let method = body["method"] as? String,
              let argsJSON = body["args"] as? String else {
            replyHandler(spiralPostBridgeFailure(code: .rejected, message: "malformed request"), nil)
            return
        }

        let userActivation = body["userActivation"] as? Bool ?? false
        let handler = handler

        Task { @MainActor in
            let reply = await Self.handle(method: method, argsJSON: argsJSON, userActivation: userActivation, by: handler)
            replyHandler(reply, nil)
        }
    }

    /// One request off the wire, capped before anything else reads it: Rust
    /// caps the arguments too, but only after they crossed the FFI and were
    /// copied, so the transport caps them first (as Android's relay does).
    static func handle(method: String, argsJSON: String, userActivation: Bool, by handler: SpiralAppMethodHandler) async -> String {
        if let tooLarge = tooLargeReply(argsJSON) {
            return tooLarge
        }
        return await handler(method, argsJSON, userActivation)
    }

    // MARK: - The cap

    /// The most a request's arguments may hold, in UTF-8 bytes: Rust's
    /// limit (the vectors' `max_bridge_request_bytes`), which the shell
    /// holds its frames to as well.
    static let maxRequestBytes = 64 * 1024

    /// The refusal of a request past the cap, or nil: Rust's own words,
    /// taken from Rust once, by asking it about one byte more.
    static func tooLargeReply(_ argsJSON: String) -> String? {
        argsJSON.utf8.count > maxRequestBytes ? tooLarge : nil
    }

    private static let tooLarge: String = {
        let past = String(repeating: " ", count: maxRequestBytes + 1)
        guard case .refused(let reply) = spiralPostBridgeRequest(method: "", argsJson: past, granted: []) else {
            // Only an SDK with a larger limit: the vectors' test says so first.
            assertionFailure("Rust took \(past.utf8.count) bytes of arguments")
            return spiralPostBridgeFailure(code: .rejected, message: "request too large")
        }
        return reply
    }()

    // MARK: - Replies

    /// The reply to a request that succeeded, with `value` as its data
    /// (Rust's envelope). A value JSON can't hold (a number that isn't
    /// finite) goes as no JSON at all, which Rust answers `unavailable`
    /// «could not encode the reply».
    static func ok(_ value: Any?) -> String {
        spiralPostBridgeOk(dataJson: value.map { SpiralAppWireJSON.text($0) ?? "" })
    }

    /// The reply to `time.read`: the wall clock, never earlier than `floor`
    /// (the newest `origin_server_ts` the post has seen). Rust holds both to
    /// 0…2^53 − 1; here they only have to reach it as signed numbers.
    static func time(floor: UInt64, now: Date = .now) -> String {
        let wall = (now.timeIntervalSince1970 * 1000).rounded(.down)
        // Out of range only for a clock no phone has; not a number, never.
        let wallMS = Int64(exactly: wall) ?? (wall > 0 ? .max : 0)
        return spiralPostTime(wallMs: wallMS, floorMs: Int64(clamping: floor))
    }

    /// The mount's grant as Rust names the capabilities: each of the nine
    /// by its wire name. DEBUG's `spike.report` is no capability of a post's,
    /// and Rust doesn't know it.
    static func granted(_ capabilities: [SpiralAppCapability]) -> [SpiralPostCapability] {
        let names = Set(capabilities.map(\.rawValue))
        return spiralPostCapabilities().filter { names.contains(spiralPostCapabilityName(capability: $0)) }
    }
}
