//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 4.3): the only source of bytes for
// an Interactive Post's web view.
//
// Everything the WebView can load comes through here, and the default is
// refusal. That is the whole point: with a custom scheme, WebKit cannot
// reach the network on its own behalf for these origins, so "no network" is
// a property of what we choose to answer rather than a policy we hope holds.
//
// Two origins, deliberately different:
//
//   spiral-app://shell/…      the TRUSTED document. A real file, because it
//                             is ours.
//   spiral-app://a-<digest>/… one untrusted artifact. Its `index.html` is
//                             SYNTHESISED here — never read from the
//                             artifact — so a generated app can never
//                             control its own <head>, its CSP, or what
//                             scripts the document loads.
//
// AGENT-PLATFORM (1.0.4, posts crate P5, SDK spiral.22): the artifact's
// document and both policies are Rust's (`spiralPostArtifactDocument`,
// `spiralPostShellCsp`), the same bytes Android serves: written from the
// module and the two origins, never read from the artifact. They now carry
// `webrtc 'block'`. The guard scripts stay outside the document, added by the
// host at the document's start (`SpiralAppWebViewHost`).
//
// AGENT-PLATFORM (1.0.4, the write path's costs): a registered artifact keeps
// its module (shared with the mount) and its policy, not its page: the page
// carries the module again, escaped, up to ~4 MB beside a 2 MiB post. It is
// written from the module whenever it is asked for, once per mount.
//

import Foundation
import MatrixRustSDK
import SpiralAppShell
import WebKit

/// Serves `spiral-app://` for one web view.
///
/// Registered per `WKWebViewConfiguration`. The registry of artifacts is
/// mutable because a pooled web view serves one app after another; the
/// handler holds no per-app state beyond it.
final class SpiralAppSchemeHandler: NSObject, WKURLSchemeHandler {
    /// Artifacts this handler may serve, keyed by origin host.
    ///
    /// Registering is what makes an artifact reachable at all. An unknown
    /// host is refused, so a frame cannot ask for an artifact that was never
    /// approved for it.
    private var artifactsByHost: [String: Registered] = [:]

    /// An artifact and its document's policy, which also covers every runtime
    /// file served on its origin. The page itself isn't kept: it is written
    /// from `artifact.source` each time a frame asks for it, and the policy
    /// is kept from the last time it was written (the same value each time:
    /// the document is built the same way from the same artifact).
    private struct Registered {
        let artifact: SpiralAppArtifact
        var csp: String?
    }

    /// The bundle's files, read once per process: they can't change, and each
    /// was read from disk on the main thread for every frame of every post.
    private static var bundledFiles: [URL: Data] = [:]

    #if DEBUG
    /// What frames have asked for, so a test can see what WebKit really did.
    static var requestedPathsForTesting: [String] = []
    /// How often a bundled file came off the disk.
    static var diskReadsForTesting = 0
    #endif

    /// Whether the Brief 0066 probe may be served. Debug builds only; a
    /// release build must never hand an adversary to a user.
    private let allowsSpikeProbe: Bool

    init(allowsSpikeProbe: Bool = false) {
        #if DEBUG
        self.allowsSpikeProbe = allowsSpikeProbe
        #else
        self.allowsSpikeProbe = false
        #endif
        super.init()
    }

    func register(_ artifact: SpiralAppArtifact) {
        artifactsByHost[artifact.originHost] = Registered(artifact: artifact)
    }

    /// Whether `host` is an artifact this handler serves right now.
    func isServing(host: String) -> Bool {
        artifactsByHost[host] != nil
    }

    func unregister(host: String) {
        artifactsByHost.removeValue(forKey: host)
    }

    func unregisterAll() {
        artifactsByHost.removeAll()
    }

    // MARK: - WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              let host = url.host else {
            fail(urlSchemeTask, reason: "malformed URL")
            return
        }

        let path = url.path.isEmpty ? "/" : url.path

        // Every byte the web view gets is one of these. Tracing them is how
        // a blank frame is told apart from a refused subresource — the
        // sandboxed frame is opaque, so this log is often the only view in.
        MXLog.verbose("[SpiralApp] request \(host)\(path)")
        #if DEBUG
        Self.requestedPathsForTesting.append(path)
        #endif

        switch host {
        case SpiralAppScheme.shellHost:
            serveShell(path: path, task: urlSchemeTask, url: url)
        default:
            guard let registered = artifactsByHost[host] else {
                fail(urlSchemeTask, reason: "unknown artifact origin: \(host)")
                return
            }
            serveArtifact(registered, host: host, path: path, task: urlSchemeTask, url: url)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        // Nothing to cancel: every response is produced synchronously from
        // memory or the app bundle.
    }

    // MARK: - Shell origin

    private func serveShell(path: String, task: any WKURLSchemeTask, url: URL) {
        switch path {
        case "/", "/index.html":
            guard let file = SpiralAppShell.shellDocumentURL,
                  let data = Self.contents(of: file) else {
                fail(task, reason: "shell document missing from the bundle")
                return
            }
            // The shell is ours, but it still gets a policy: it must not be
            // able to reach the network either, and it has no reason to.
            respond(task, url: url, data: data, mime: "text/html", extraHeaders: [
                "Content-Security-Policy": Self.shellPolicy
            ])

        case "/shell.js":
            serveBundled(path: "/shell/shell.js",
                         task: task,
                         url: url,
                         mime: "text/javascript",
                         policy: Self.shellPolicy)

        default:
            // Vite emits a source map reference; refusing it is harmless and
            // keeps the default closed.
            fail(task, reason: "not published on the shell origin: \(path)")
        }
    }

    // MARK: - Artifact origin

    private func serveArtifact(_ registered: Registered, host: String, path: String, task: any WKURLSchemeTask, url: URL) {
        switch path {
        case "/", "/index.html":
            let document = Self.document(for: registered.artifact)
            artifactsByHost[host]?.csp = document.csp
            respond(task, url: url, data: Data(document.html.utf8), mime: "text/html", extraHeaders: [
                "Content-Security-Policy": document.csp
            ])

        case "/app.jsx":
            // The bytes were verified when the artifact was constructed
            // (`SpiralAppArtifact.open`, Rust's `spiralPostOpen`), so anything registered here has
            // already matched its digest.
            respond(task, url: url, data: registered.artifact.source, mime: "text/plain", extraHeaders: [
                "Content-Security-Policy": policy(for: registered, host: host)
            ])

        case "/runtime/v1/bootstrap.js", "/runtime/v1/react.js", "/runtime/v1/sdk.js",
             "/runtime/v1/ui.js", "/runtime/v1/play.js", "/runtime/v1/compile.js":
            serveBundled(path: path,
                         task: task,
                         url: url,
                         mime: "text/javascript",
                         policy: policy(for: registered, host: host))

        case "/runtime/v1/ui.css":
            serveBundled(path: path,
                         task: task,
                         url: url,
                         mime: "text/css",
                         policy: policy(for: registered, host: host))

        default:
            fail(task, reason: "not published on an artifact origin: \(path)")
        }
    }

    /// The artifact's policy: kept from its page, or, for a file asked for
    /// before the page, written as the page would be and kept.
    private func policy(for registered: Registered, host: String) -> String {
        if let csp = registered.csp {
            return csp
        }
        let csp = Self.document(for: registered.artifact).csp
        artifactsByHost[host]?.csp = csp
        return csp
    }

    private func serveBundled(path: String,
                              task: any WKURLSchemeTask,
                              url: URL,
                              mime: String,
                              policy: String) {
        guard let file = SpiralAppShell.bundledResource(forPath: path),
              let data = Self.contents(of: file) else {
            fail(task, reason: "bundled resource missing: \(path)")
            return
        }
        respond(task, url: url, data: data, mime: mime, extraHeaders: [
            "Content-Security-Policy": policy
        ])
    }

    private static func contents(of file: URL) -> Data? {
        if let data = bundledFiles[file] {
            return data
        }
        #if DEBUG
        diskReadsForTesting += 1
        #endif
        let data = try? Data(contentsOf: file)
        bundledFiles[file] = data
        return data
    }

    // MARK: - Documents and policy

    /// The document an artifact runs in, and its policy: Rust's
    /// (`spiralPostArtifactDocument`).
    ///
    /// Synthesised rather than read from the artifact so the app cannot
    /// choose its own policy, inject a script tag, or add an import map. The
    /// only script it loads is our bootstrap; the module travels inside the
    /// document as JSON with every `<` escaped, so `connect-src 'none'` stays
    /// absolute (the bootstrap never fetches its own source). `#root` scrolls
    /// only in the full-screen viewer, which the bootstrap marks from the
    /// host's `viewport.changed`.
    ///
    /// The policy names the artifact's origin and the shell's rather than
    /// `'self'`, which WebKit doesn't resolve for a custom scheme: no network
    /// (`connect-src 'none'`), no nested frame (`frame-src 'none'`), no
    /// WebRTC (`webrtc 'block'`), framed by the shell alone.
    static func document(for artifact: SpiralAppArtifact) -> SpiralPostDocument {
        spiralPostArtifactDocument(source: artifact.source,
                                   isCompiled: artifact.isCompiled,
                                   origin: origin(for: artifact.originHost),
                                   shellOrigin: origin(for: SpiralAppScheme.shellHost))
    }

    /// The shell's policy: Rust's (`spiralPostShellCsp`). Its own scripts, no
    /// network, and frames from `spiral-app:` alone, since artifact origins
    /// are per digest.
    static let shellPolicy = spiralPostShellCsp(shellOrigin: origin(for: SpiralAppScheme.shellHost))

    /// Full origin of a host on our scheme, e.g. `spiral-app://a-9f2c…`.
    private static func origin(for host: String) -> String {
        "\(SpiralAppScheme.scheme)://\(host)"
    }

    // MARK: - Responses

    private func respond(_ task: any WKURLSchemeTask,
                         url: URL,
                         data: Data,
                         mime: String,
                         extraHeaders: [String: String]) {
        var headers = extraHeaders
        headers["Content-Type"] = mime
        headers["Content-Length"] = String(data.count)
        // Nothing here is cacheable across mounts: artifacts are addressed by
        // digest, so a changed app is a different URL anyway.
        headers["Cache-Control"] = "no-store"
        headers["Access-Control-Allow-Origin"] = "*"

        guard let response = HTTPURLResponse(url: url,
                                             statusCode: 200,
                                             httpVersion: "HTTP/1.1",
                                             headerFields: headers) else {
            fail(task, reason: "could not build a response")
            return
        }

        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    /// Refuse a request.
    ///
    /// Logged at info rather than error: a probe deliberately asks for
    /// things it should not get, and in production a refusal is the system
    /// working. A flood of these in a real room would show up as a broken
    /// app, not as a silent failure.
    private func fail(_ task: any WKURLSchemeTask, reason: String) {
        MXLog.info("[SpiralApp] refused: \(reason)")
        task.didFailWithError(NSError(domain: "SpiralAppSchemeHandler",
                                      code: NSURLErrorResourceUnavailable,
                                      userInfo: [NSLocalizedDescriptionKey: reason]))
    }
}
