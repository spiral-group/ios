//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007): exercises the Interactive Post
// runtime end to end in a simulator.
//
// This is NOT the spike and does not contribute to its gate. The simulator
// shares the Mac's network stack and process accounting, so neither "no
// network" nor "how many WebContent processes" means anything here — see
// `docs/walkthroughs/0066-runtime-spike.md` § "Why the simulator does not
// count".
//
// What it IS good for: proving the harness itself works before spending
// device time on it. If the shell never warms, the scheme handler never
// answers, or the probe never reports, that is a bug in our plumbing and it
// should fail here rather than on a phone.
//

#if DEBUG

import Combine
import CryptoKit
import Foundation
@testable import Spiral
import SpiralAppShell
import SpiralAppTestArtifacts
import Testing
import UIKit
import WebKit

@MainActor
struct SpiralAppRuntimeTests {
    /// AGENT-PLATFORM (1.0.5, operator 2026-12-19): the logs leave the phone with «Report a problem», so a post's console
    /// text is logged in Debug only; a Release build logs its length. The shell's own lines keep their text.
    @Test("A post's console text stays out of a Release build's log")
    func postConsoleTextOnlyInDebug() {
        let secret = "my card is 4111 and my address is Main St"
        let release = SpiralAppConsoleRelay.logLine(secret, isMainFrame: false, logsPostText: false)
        #expect(!release.contains("4111"))
        #expect(release == "[SpiralApp/app] console message, \(secret.count) characters")
        #expect(SpiralAppConsoleRelay.logLine(secret, isMainFrame: false, logsPostText: true) == "[SpiralApp/app] \(secret)")
        #expect(SpiralAppConsoleRelay.logLine("CSP blocked", isMainFrame: true, logsPostText: false) == "[SpiralApp/shell] CSP blocked")
        
        // The shell's relays of a post's words, in the form the injected hook joins them.
        let relayed = [("[spiral-app] ", "[spiral-app] \(secret)"),
                       ("[spiral-shell] [render] ", "[spiral-shell] [render] \(secret)"),
                       ("[spiral-shell] [unknown] ", "[spiral-shell] [unknown] \(secret)"),
                       ("[spiral-shell] [", "[spiral-shell] [later] \(secret)"),
                       ("[spiral-shell] malformed request: unknown method: ", "[spiral-shell] malformed request: unknown method: \(secret)")]
        for (prefix, line) in relayed {
            let logged = SpiralAppConsoleRelay.logLine(line, isMainFrame: true, logsPostText: false)
            #expect(!logged.contains("4111"))
            #expect(logged == "[SpiralApp/shell] \(prefix)… \(line.count - prefix.count) characters")
            #expect(SpiralAppConsoleRelay.logLine(line, isMainFrame: true, logsPostText: true) == "[SpiralApp/shell] \(line)")
        }
        
        // The shell's own lines keep their words.
        for own in ["[spiral-shell] runtime booted in the frame",
                    "[spiral-shell] frame loaded, sending spiral-init with the state",
                    "[spiral-shell] the runtime module never evaluated in the frame",
                    "[spiral-shell] malformed request: missing id"] {
            #expect(SpiralAppConsoleRelay.logLine(own, isMainFrame: true, logsPostText: false) == "[SpiralApp/shell] \(own)")
        }
        #expect(SpiralAppConsoleRelay.logsPostText == (AppBuildType.current == .debug))
    }

    // MARK: - The host

    /// A shell that doesn't come is a host that has died, not a wait for ever.
    /// F1: every connection a post's web view opens goes to the dead proxy,
    /// with no fall back to a direct one, and the link guard, the WebRTC
    /// removal and the clipboard removal run in every frame. Dropping any of
    /// them fails here.
    @Test
    func aPostWebViewHasNoNetworkLinksOrWebRTC() throws {
        let host = SpiralAppWebViewHost()
        defer { host.destroy() }
        let webView = try #require(host.containerView.subviews.compactMap { $0 as? WKWebView }.first)

        let proxies = webView.configuration.websiteDataStore.proxyConfigurations
        #expect(proxies.count == 1)
        #expect(proxies.first?.allowFailover == false)

        // In every frame, before any page script: either alone would let a
        // post's frame, or its first line, run without them.
        let scripts = webView.configuration.userContentController.userScripts
        let guards = [scripts.first { $0.source.contains("lock(EventTarget.prototype, 'dispatchEvent'") },
                      scripts.first { $0.source.contains("RTCPeerConnection") && $0.source.contains("configurable: false") },
                      scripts.first { $0.source.contains("'clipboard'") && $0.source.contains("'execCommand'") }]
        for (name, script) in zip(["the link guard", "the WebRTC removal", "the clipboard removal"], guards) {
            let script = try #require(script, "\(name) is not injected")
            #expect(script.injectionTime == .atDocumentStart, "\(name)")
            #expect(script.isForMainFrameOnly == false, "\(name)")
        }
    }

    /// F11: a post wrote the pasteboard after a real tap. In the post's own
    /// frame the async Clipboard API is gone for good, `execCommand` refuses
    /// copy, cut and paste and still runs other commands, and a copy event's
    /// `clipboardData` is null. The frame reports to the shell's window.
    @Test(.timeLimit(.minutes(1)))
    func aPostFrameHasNoClipboard() async throws {
        let bytes = Self.packed(#"""
        const t = document.createElement("textarea");
        t.value = "x";
        document.body.appendChild(t);
        t.select();
        const tried = (fn) => { try { return fn(); } catch (error) { return "threw " + error.name; } };
        const clipboard = typeof navigator.clipboard;
        const restore = tried(() => {
          Object.defineProperty(Navigator.prototype, "clipboard", { get: () => "back", configurable: true });
          return String(navigator.clipboard);
        });
        parent.postMessage({ clipboardProbe: {
          clipboard,
          restored: restore,
          clipboardClass: typeof window.Clipboard,
          clipboardItem: typeof window.ClipboardItem,
          copy: tried(() => document.execCommand("copy")),
          cut: tried(() => document.execCommand("Cut")),
          paste: tried(() => document.execCommand(" paste ".trim())),
          copySupported: tried(() => document.queryCommandSupported("copy")),
          pastePlainSupported: tried(() => document.queryCommandSupported("PasteAsPlainText")),
          selectAll: tried(() => document.execCommand("selectAll")),
          execCommandLocked: Object.getOwnPropertyDescriptor(Document.prototype, "execCommand").configurable === false,
          clipboardData: String(new ClipboardEvent("copy", { clipboardData: new DataTransfer() }).clipboardData),
        } }, "*");
        export default () => null;
        """#)
        let artifact = try #require(SpiralAppArtifact.opened(packed: bytes, claimedDigest: Self.digest(of: bytes)))
        let host = SpiralAppWebViewHost()
        defer { host.destroy() }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        window.isHidden = false
        host.containerView.frame = window.bounds
        window.addSubview(host.containerView)
        try await host.waitUntilReady()
        _ = await SpiralAppAttackRunner.evaluate(host, """
        window.addEventListener('message', function (event) {
          if (event.data && event.data.clipboardProbe) window.__clipboardProbe = JSON.stringify(event.data.clipboardProbe);
        }); 'listening'
        """)

        try await host.mount(SpiralAppMount(instanceID: "clipboard", artifact: artifact, capabilities: [], runtime: "1", viewerID: "@a:spiral.md"))

        var answer: String?
        let deadline = ContinuousClock.now + .seconds(10)
        while answer == nil, ContinuousClock.now < deadline {
            answer = await SpiralAppAttackRunner.evaluate(host, "window.__clipboardProbe || null")
            if answer == nil { try await Task.sleep(for: .milliseconds(100)) }
        }
        let json = try #require(answer, "the post's frame never reported")
        let facts = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], "\(json)")
        #expect(facts["clipboard"] as? String == "undefined", "\(json)")
        #expect((facts["restored"] as? String)?.hasPrefix("threw") == true, "the post put navigator.clipboard back: \(json)")
        #expect(facts["clipboardClass"] as? String == "undefined", "\(json)")
        #expect(facts["clipboardItem"] as? String == "undefined", "\(json)")
        for command in ["copy", "cut", "paste", "copySupported", "pastePlainSupported"] {
            #expect(facts[command] as? Bool == false, "\(command): \(json)")
        }
        #expect(facts["selectAll"] as? Bool == true, "other commands must still run: \(json)")
        #expect(facts["execCommandLocked"] as? Bool == true, "\(json)")
        #expect(facts["clipboardData"] as? String == "null", "\(json)")
    }

    /// Elements a script can make the browser click for it: a label, a
    /// button, a checkbox, a form's implicit submit, a summary.
    static let activationBait = """
    <label id="label"><input type="checkbox" id="box">tick</label>
    <button id="button">go</button>
    <input type="checkbox" id="tick">
    <form id="form"><input id="formField"><button type="submit" id="submit">send</button></form>
    <details><summary id="summary">more</summary>more</details>
    """

    /// Every way a script has to make the browser activate `activationBait`
    /// for it: a label's `click()` and a dispatched click, keys that click a
    /// button, a checkbox or a summary (Enter as `keypress` with `charCode`
    /// 13, Space by `key` and by the legacy `keyIdentifier` `U+0020`), Enter in
    /// a form with a submit button, and a synthetic `touchend`. An expression:
    /// what each step returned.
    static let scriptedActivations = """
    (function () {
      var tried = function (fn) { try { return String(fn()); } catch (error) { return 'threw ' + error.name; } };
      var byID = function (id) { return document.getElementById(id); };
      var key = function (type, init) { return new KeyboardEvent(type, Object.assign({ bubbles: true, cancelable: true }, init)); };
      var legacy = function (type, identifier) {
        var event = document.createEvent('KeyboardEvent');
        event.initKeyboardEvent(type, true, true, window, identifier, 0, false, false, false, false);
        return event;
      };
      var enter = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, charCode: 13, keyIdentifier: 'Enter' };
      var space = { key: ' ', code: 'Space', keyCode: 32, which: 32, charCode: 32, keyIdentifier: 'U+0020' };
      byID('form').addEventListener('submit', function (event) { event.preventDefault(); });
      var steps = {};
      steps.labelClick = tried(function () { byID('label').click(); return 'ok'; });
      steps.labelDispatch = tried(function () { return byID('label').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true })); });
      ['button', 'tick', 'summary'].forEach(function (id) {
        var target = byID(id);
        steps[id + 'Enter'] = tried(function () { return [target.dispatchEvent(key('keydown', enter)), target.dispatchEvent(key('keypress', enter))]; });
        steps[id + 'Space'] = tried(function () { return [target.dispatchEvent(key('keydown', space)), target.dispatchEvent(key('keyup', space))]; });
        steps[id + 'Legacy'] = tried(function () {
          return [target.dispatchEvent(legacy('keydown', 'U+0020')), target.dispatchEvent(legacy('keyup', 'U+0020')),
                  target.dispatchEvent(legacy('keypress', 'Enter'))];
        });
      });
      steps.formEnter = tried(function () {
        byID('formField').focus();
        return [byID('formField').dispatchEvent(key('keydown', enter)), byID('formField').dispatchEvent(key('keypress', enter))];
      });
      steps.touch = tried(function () { return byID('button').dispatchEvent(new TouchEvent('touchend', { bubbles: true, cancelable: true })); });
      steps.touchCreated = tried(function () {
        var event = document.createEvent('TouchEvent');
        event.initEvent('touchend', true, true);
        return byID('button').dispatchEvent(event);
      });
      return steps;
    })()
    """

    /// WebKit itself, without the runtime's guards: nothing a script does
    /// through `activationBait` reaches a listener in an isolated world as a
    /// trusted click, key or touch. The link guard refuses a post's scripted
    /// label clicks besides; this holds without it. The listener does hear
    /// the scripted clicks, untrusted, so the steps ran.
    @Test(.timeLimit(.minutes(1)))
    func webKitTrustsNoActivationAScriptCauses() async throws {
        final class Heard: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
            var lines: [String] = []
            var loaded = false
            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
                if let line = message.body as? String { lines.append(line) }
            }

            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                loaded = true
            }
        }
        let heard = Heard()
        let world = WKContentWorld.world(name: "spiral-test-trust")
        let controller = WKUserContentController()
        controller.add(heard, contentWorld: world, name: "heard")
        controller.addUserScript(WKUserScript(source: """
        ['click', 'keydown', 'keypress', 'keyup', 'touchend'].forEach(function (type) {
          window.addEventListener(type, function (event) {
            window.webkit.messageHandlers.heard.postMessage(type + ':' + event.isTrusted + ':' + (event.target && event.target.id));
          }, true);
        });
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 300), configuration: configuration)
        webView.navigationDelegate = heard
        let window = UIWindow(frame: webView.frame)
        window.isHidden = false
        window.addSubview(webView)
        webView.loadHTMLString("<body>\(Self.activationBait)</body>", baseURL: nil)
        let loaded = ContinuousClock.now + .seconds(10)
        while !heard.loaded, ContinuousClock.now < loaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(heard.loaded, "the page never loaded")

        let steps = try await webView.evaluateJavaScript("JSON.stringify(\(Self.scriptedActivations))") as? String
        try await Task.sleep(for: .milliseconds(500))

        let trusted = heard.lines.filter { $0.contains(":true:") }
        #expect(trusted.isEmpty, "trusted: \(trusted); steps: \(steps ?? "none")")
        #expect(heard.lines.contains("click:false:box"), "the label never forwarded its click: \(heard.lines)")
        #expect(heard.lines.contains("click:false:button"), "no key made the button click: \(heard.lines)")
        #expect(heard.lines.contains("click:false:tick"), "no key made the checkbox click: \(heard.lines)")
    }

    /// The listener's rule for a touch, called in our world with touches a
    /// test makes up (only trusted events reach it in use, and a test can't
    /// make one). A tap is a touch with no `touchmove` at all, reported fresh,
    /// within 300 ms of the event: an assistive press sends no move, and a
    /// real finger's taps count natively anyway. Any move rules the touch out,
    /// however small: the coordinates are the post's own, so a finger slowly
    /// scrolling the timeline barely moves inside the post. A post that holds
    /// its main thread to deliver a `touchend` late finds it stale.
    ///
    /// This proves the rule, not its wiring: the listeners, `touched` and the
    /// drop of untrusted events are covered by the live run on the simulator
    /// (a swipe that starts on a post sends nothing, a tap does) and by the
    /// phone check still owed.
    @Test(.timeLimit(.minutes(1)))
    func theListenerCountsATapButNotAScrollOrALateTouchend() async throws {
        let host = SpiralAppWebViewHost()
        defer { host.destroy() }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        window.isHidden = false
        host.containerView.frame = window.bounds
        window.addSubview(host.containerView)
        try await host.waitUntilReady()
        let webView = try #require(SpiralAppAttackRunner.webView(of: host))

        let answer = try await webView.evaluateJavaScript("""
        (function () {
          var rule = window.spiralActivationRule;
          if (!rule) return JSON.stringify({ missing: true });
          var at = function (id, x, y) { return [{ identifier: id, clientX: x, clientY: y }]; };
          var run = function (steps) {
            var open = {};
            var sent = false;
            steps.forEach(function (step) { sent = rule.touch(open, step[0], step[1], step[2], step[3]); });
            return sent;
          };
          return JSON.stringify({
            tap: run([['touchstart', at(1, 50, 50), 0, 0], ['touchend', at(1, 50, 50), 100, 120]]),
            nudge: run([['touchstart', at(1, 50, 50), 0, 0], ['touchmove', at(1, 56, 54), 40, 40], ['touchend', at(1, 56, 54), 100, 120]]),
            scroll: run([['touchstart', at(1, 50, 50), 0, 0], ['touchmove', at(1, 50, 80), 40, 40],
                         ['touchmove', at(1, 50, 52), 80, 80], ['touchend', at(1, 50, 52), 100, 120]]),
            late: run([['touchstart', at(1, 50, 50), 0, 0], ['touchend', at(1, 50, 50), 100, 1500]]),
            unstarted: run([['touchend', at(1, 50, 50), 100, 120]]),
            cancelled: run([['touchstart', at(1, 50, 50), 0, 0], ['touchcancel', at(1, 50, 50), 50, 60], ['touchend', at(1, 50, 50), 100, 120]]),
            otherFinger: run([['touchstart', at(1, 50, 50), 0, 0], ['touchstart', at(2, 90, 90), 0, 0],
                              ['touchmove', at(2, 90, 140), 40, 40], ['touchend', at(2, 90, 140), 100, 120]])
          });
        })()
        """, in: nil, contentWorld: SpiralAppContentWorld.host) as? String
        let json = try #require(answer, "the rule answered nothing")
        let facts = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Bool], "\(json)")

        #expect(facts == ["tap": true, "nudge": false, "scroll": false, "late": false,
                          "unstarted": false, "cancelled": false, "otherFinger": false], "\(json)")
    }

    /// A post that tries every way it has to make an activation, then
    /// reports what its own listeners heard and whether it can see the
    /// handler (`aPostCannotMakeAnActivation`).
    private static let activationForger = #"""
    const tried = (fn) => { try { return fn(); } catch (error) { return "threw " + error.name; } };
    const seen = [];
    const heard = (name) => (event) => seen.push(name + ":" + event.type + ":" + event.isTrusted);
    const button = document.createElement("button");
    button.textContent = "go";
    const label = document.createElement("label");
    const box = document.createElement("input");
    box.type = "checkbox";
    label.append(box, "tick");
    const field = document.createElement("input");
    const shadowHost = document.createElement("div");
    const root = shadowHost.attachShadow({ mode: "closed" });
    const shadowLabel = document.createElement("label");
    const shadowBox = document.createElement("input");
    shadowBox.type = "checkbox";
    shadowLabel.append(shadowBox, "tick");
    root.append(shadowLabel);
    document.body.append(button, label, field, shadowHost);
    button.addEventListener("click", heard("button"));
    box.addEventListener("click", heard("box"));
    shadowBox.addEventListener("click", heard("shadowBox"));
    const steps = {
      click: tried(() => { button.click(); return "ok"; }),
      labelClick: tried(() => { label.click(); return "ok"; }),
      dispatched: tried(() => button.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, detail: 1 }))),
      labelDispatched: tried(() => label.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, detail: 1, clientX: 10, clientY: 10 }))),
      shadowLabel: tried(() => shadowLabel.dispatchEvent(new MouseEvent("click", { bubbles: true }))),
      pressedLabel: tried(() => {
        button.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }));
        button.dispatchEvent(new MouseEvent("mousedown", { bubbles: true }));
        label.click();
        return "ok";
      }),
      foreignClick: tried(() => {
        const realm = document.createElement("iframe");
        document.body.append(realm);
        realm.contentWindow.HTMLElement.prototype.click.call(label);
        return "ok";
      }),
      foreignDispatch: tried(() => {
        const realm = document.querySelector("iframe");
        return realm.contentWindow.EventTarget.prototype.dispatchEvent.call(label, new MouseEvent("click", { bubbles: true }));
      }),
      enter: tried(() => { field.focus(); return field.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", code: "Enter", bubbles: true })); }),
      space: tried(() => button.dispatchEvent(new KeyboardEvent("keydown", { key: " ", code: "Space", bubbles: true }))),
    };
    const bait = document.createElement("div");
    bait.innerHTML = `\#(SpiralAppRuntimeTests.activationBait)`;
    document.body.append(bait);
    steps.scripted = \#(SpiralAppRuntimeTests.scriptedActivations);
    setTimeout(() => {
      const handlers = window.webkit && window.webkit.messageHandlers;
      parent.postMessage({ activationProbe: {
        steps,
        seen,
        handler: typeof (handlers && handlers.spiralAppActivation),
      } }, "*");
    }, 400);
    export default () => null;
    """#

    /// 2026-12-09, option C: VoiceOver's and Switch Control's activations run
    /// in the web process as trusted clicks, and a listener in the host world
    /// of every frame reports them. A post can make no event the listener
    /// counts — a script `click()`, a label's forwarded click, a dispatched
    /// click or key — and has no handler to call in its own world. The
    /// control: a ping from the host world in the post's frame counts.
    ///
    /// A label's forwarded click needs no rule of its own: WebKit marks the
    /// click a label forwards for a script's or a dispatched click untrusted
    /// (measured 2026-12-09 on a bare web view: `isTrusted` false, no
    /// mousedown with it), the link guard refuses a scripted click on a label
    /// in a post besides, and a fresh frame's methods are out of the post's
    /// reach (SecurityError).
    @Test(.timeLimit(.minutes(1)))
    func aPostCannotMakeAnActivation() async throws {
        let bytes = Self.packed(Self.activationForger)
        let artifact = try #require(SpiralAppArtifact.opened(packed: bytes, claimedDigest: Self.digest(of: bytes)))
        let host = SpiralAppWebViewHost()
        defer { host.destroy() }
        final class Pings {
            var count = 0
        }
        let pings = Pings()
        host.onActivation = { pings.count += 1 }
        let webView = try #require(SpiralAppAttackRunner.webView(of: host))
        let listener = webView.configuration.userContentController.userScripts.first { $0.source.contains(SpiralAppActivationRelay.handlerName) }
        #expect(listener?.isForMainFrameOnly == false, "the listener must be in the post's frame")
        #expect(listener?.injectionTime == .atDocumentStart, "the listener must come before the post's first line")
        let frames = SpiralAppAttackRunner.FrameCatcher()
        webView.configuration.userContentController.add(frames, contentWorld: SpiralAppAttackRunner.FrameCatcher.world,
                                                        name: SpiralAppAttackRunner.FrameCatcher.name)
        webView.configuration.userContentController.addUserScript(WKUserScript(source: "window.webkit.messageHandlers.\(SpiralAppAttackRunner.FrameCatcher.name).postMessage(1);",
                                                                               injectionTime: .atDocumentEnd, forMainFrameOnly: false,
                                                                               in: SpiralAppAttackRunner.FrameCatcher.world))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        window.isHidden = false
        host.containerView.frame = window.bounds
        window.addSubview(host.containerView)
        try await host.waitUntilReady()
        _ = await SpiralAppAttackRunner.evaluate(host, """
        window.addEventListener('message', function (event) {
          if (event.data && event.data.activationProbe) window.__activationProbe = JSON.stringify(event.data.activationProbe);
        }); 'listening'
        """)

        try await host.mount(SpiralAppMount(instanceID: "activation", artifact: artifact, capabilities: [], runtime: "1", viewerID: "@a:spiral.md"))

        var answer: String?
        let deadline = ContinuousClock.now + .seconds(10)
        while answer == nil, ContinuousClock.now < deadline {
            answer = await SpiralAppAttackRunner.evaluate(host, "window.__activationProbe || null")
            if answer == nil { try await Task.sleep(for: .milliseconds(100)) }
        }
        let json = try #require(answer, "the post's frame never reported")
        let facts = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], "\(json)")
        // Anything the listener sent is in by now.
        try await Task.sleep(for: .milliseconds(300))
        #expect(pings.count == 0, "a post made an activation: \(json)")
        #expect(facts["handler"] as? String == "undefined", "the post can reach the handler: \(json)")
        #expect((facts["seen"] as? [String])?.isEmpty == false, "the post's events never ran: \(json)")

        // The control: the host world in the post's frame does reach the host.
        let frame = try #require(frames.postFrame, "the post's frame was never caught")
        webView.evaluateJavaScript("window.webkit.messageHandlers.\(SpiralAppActivationRelay.handlerName).postMessage(0); 'sent'",
                                   in: frame, in: SpiralAppContentWorld.host) { _ in }
        let pinged = ContinuousClock.now + .seconds(2)
        while pings.count == 0, ContinuousClock.now < pinged {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(pings.count == 1, "a ping from the host world in the post's frame did not count")
    }

    /// AD68, 1.0.4 lane BC: a popup field outside the document, activated
    /// through the inherited methods the link guard locks, is a text field by
    /// the time its click lands, in the post's frame under the runtime's own
    /// guard. Links stay refused and a button still clicks.
    @Test(.timeLimit(.minutes(1)))
    func aPostFramesFieldOutsideTheDocumentOpensNoPicker() async throws {
        let bytes = Self.packed("""
        const probe = \(Self.popupProbe);
        const select = document.createElement("select");
        let picker = "absent";
        if ("showPicker" in HTMLSelectElement.prototype) {
          try { picker = String(HTMLSelectElement.prototype.showPicker.call(select)); } catch (error) { picker = "threw " + error.name; }
        }
        parent.postMessage({ popupProbe: { ...probe(), picker } }, "*");
        export default () => null;
        """)
        let artifact = try #require(SpiralAppArtifact.opened(packed: bytes, claimedDigest: Self.digest(of: bytes)))
        let host = SpiralAppWebViewHost()
        defer { host.destroy() }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        host.containerView.frame = window.bounds
        root.view.addSubview(host.containerView)
        try await host.waitUntilReady()
        _ = await SpiralAppAttackRunner.evaluate(host, """
        window.addEventListener('message', function (event) {
          if (event.data && event.data.popupProbe) window.__popupProbe = JSON.stringify(event.data.popupProbe);
        }); 'listening'
        """)

        try await host.mount(SpiralAppMount(instanceID: "popups", artifact: artifact, capabilities: [], runtime: "1", viewerID: "@a:spiral.md"))

        var answer: String?
        let deadline = ContinuousClock.now + .seconds(10)
        while answer == nil, ContinuousClock.now < deadline {
            answer = await SpiralAppAttackRunner.evaluate(host, "window.__popupProbe || null")
            if answer == nil { try await Task.sleep(for: .milliseconds(100)) }
        }
        let json = try #require(answer, "the post's frame never reported")
        try Self.expectNoPopup(json)
        #expect(json.contains(#""picker":"undefined""#) || json.contains(#""picker":"absent""#), "a select's showPicker must open nothing: \(json)")
        #expect(root.presentedViewController == nil, "a picker was presented: \(String(describing: root.presentedViewController))")
    }

    /// The same by the host's guard alone (the shell's frame runs no post
    /// runtime), which is what a frame a post makes for itself gets.
    @Test(.timeLimit(.minutes(1)))
    func theHostGuardAloneTurnsAFieldOutsideTheDocumentToText() async throws {
        let host = SpiralAppWebViewHost()
        defer { host.destroy() }
        try await host.waitUntilReady()

        let json = try #require(await SpiralAppAttackRunner.evaluate(host, "JSON.stringify((\(Self.popupProbe))())"))
        try Self.expectNoPopup(json)
    }

    /// Activates popup fields outside the document through the inherited
    /// methods (on the field, a wrapping label, a `for` label, and across
    /// trees: a node in a shadow root inside a label or hosted by a child of
    /// the field, a light child slotted into a shadow label) and records each
    /// field's type when its click landed and after. A scripted click on any
    /// label is refused outright (lane BF): its control is picked after the
    /// listeners ran, which could move it out of the document and hand it a
    /// fresh file field.
    private static let popupProbe = """
    function () {
      var click = HTMLElement.prototype.click;
      var dispatch = EventTarget.prototype.dispatchEvent;
      var made = function (markup) { var box = document.createElement('div'); box.innerHTML = markup; return box; };
      var tap = function () { return new MouseEvent('click', { bubbles: true, cancelable: true }); };
      var fields = {};
      var activate = function (name, markup, how, target) {
        var box = made(markup);
        var field = box.querySelector('input');
        var at = [];
        field.addEventListener('click', function () { at.push(field.getAttribute('type')); });
        var on = target ? box.querySelector(target) : field;
        if (how === 'click') click.call(on); else dispatch.call(on, tap());
        fields[name] = { at: at, after: field.getAttribute('type') };
      };
      activate('file, click', '<input type="file">', 'click');
      activate('file, dispatchEvent', '<input type="file">', 'dispatch');
      activate('file in a label, click', '<label><input type="file"></label>', 'click', 'label');
      activate('file in a label, dispatchEvent', '<label><input type="file"></label>', 'dispatch', 'label');
      activate('colour named by a label, click', '<label for="f">x</label><input id="f" type="color">', 'click', 'label');
      activate('date in any case, dispatchEvent', '<input type="DaTe">', 'dispatch');
      var across = function (name, field, go) {
        var at = [];
        field.addEventListener('click', function () { at.push(field.getAttribute('type')); });
        go();
        fields[name] = { at: at, after: field.getAttribute('type') };
      };
      var shadowInLabel = function (how) {
        var box = made('<label><input type="file"><span></span></label>');
        var root = box.querySelector('span').attachShadow({ mode: 'open' });
        root.innerHTML = '<b>x</b>';
        across('file in a label, a node in a shadow root in it, ' + how, box.querySelector('input'), function () {
          if (how === 'click') click.call(root.firstChild);
          else dispatch.call(root.firstChild, new MouseEvent('click', { bubbles: true, cancelable: true, composed: true }));
        });
      };
      shadowInLabel('click');
      shadowInLabel('dispatchEvent');
      var slotHost = document.createElement('div');
      var slotRoot = slotHost.attachShadow({ mode: 'open' });
      slotRoot.innerHTML = '<label><input type="file"><slot></slot></label>';
      var slotted = document.createElement('b');
      slotHost.appendChild(slotted);
      across('file in a shadow label, its slotted light child, click', slotRoot.querySelector('input'), function () { click.call(slotted); });
      var parentField = made('<input type="file">').firstChild;
      var parentSpan = document.createElement('span');
      parentField.appendChild(parentSpan);
      var parentRoot = parentSpan.attachShadow({ mode: 'open' });
      parentRoot.innerHTML = '<b>x</b>';
      across('file whose child hosts a shadow root, a node in it, click', parentField, function () { click.call(parentRoot.firstChild); });
      var handed = made('<label>x<input></label>').firstChild;
      var handedListener = 0;
      handed.addEventListener('click', function () { handedListener++; handed.insertAdjacentHTML('afterbegin', '<input type="file">'); });
      click.call(handed);
      fields['a label handed a file field by its listener, click'] = {
        at: [], after: handed.querySelector('input[type="file"]') ? 'file' : 'text', listener: handedListener
      };
      var moved = document.createElement('label');
      moved.textContent = 'x';
      document.body.appendChild(moved);
      var movedListener = 0;
      moved.addEventListener('click', function () {
        movedListener++;
        document.createElement('div').appendChild(moved);
        moved.insertAdjacentHTML('afterbegin', '<input type="file">');
      });
      click.call(moved);
      fields['a label in the document its listener moves out, click'] = {
        at: [], after: moved.querySelector('input[type="file"]') ? 'file' : 'text', listener: movedListener
      };
      var customisedBuiltIn = 'defined';
      try { customElements.define('x-field', class extends HTMLInputElement {}, { extends: 'input' }); } catch (error) { customisedBuiltIn = error.name; }
      var inDocument = made('<label><input type="checkbox"></label>');
      document.body.appendChild(inDocument);
      click.call(inDocument.querySelector('label'));
      var labelInDocumentChecks = inDocument.querySelector('input').checked;
      inDocument.remove();

      var plain = made('<input type="number">').firstChild;
      click.call(plain);
      var link = document.createElement('a');
      link.href = '#elsewhere';
      var linkClicks = 0;
      link.addEventListener('click', function () { linkClicks++; });
      click.call(link);
      var linkDispatched = dispatch.call(link, tap());
      var button = document.createElement('button');
      var buttonClicks = 0;
      button.addEventListener('click', function () { buttonClicks++; });
      click.call(button);
      var buttonDispatched = dispatch.call(button, tap());
      return { fields: fields, plain: plain.getAttribute('type'), linkClicks: linkClicks, linkDispatched: linkDispatched,
               buttonClicks: buttonClicks, buttonDispatched: buttonDispatched, labelInDocumentChecks: labelInDocumentChecks,
               customisedBuiltIn: customisedBuiltIn };
    }
    """

    private static func expectNoPopup(_ json: String) throws {
        let facts = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], "\(json)")
        let fields = try #require(facts["fields"] as? [String: [String: Any]], "\(json)")
        #expect(fields.count == 12, "\(json)")
        for (name, field) in fields {
            let at = field["at"] as? [String] ?? []
            if name.contains("label") {
                // A label outside the document is refused: its control is never clicked.
                #expect(at.isEmpty, "\(name): a label outside the document was activated, its field as \(at): \(json)")
            } else {
                #expect(!at.isEmpty && at.allSatisfy { $0 == "text" }, "\(name): its click landed on \(at): \(json)")
            }
            #expect(field["after"] as? String == "text", "\(name): \(json)")
        }
        for name in ["a label handed a file field by its listener, click", "a label in the document its listener moves out, click"] {
            #expect(fields[name]?["listener"] as? Int == 0, "\(name): a refused label's listeners must not run: \(json)")
        }
        #expect(facts["labelInDocumentChecks"] as? Bool == false, "a scripted click on a label in the document is refused too: \(json)")
        #expect(facts["customisedBuiltIn"] as? String == "TypeError", "the link guard refuses a customised built-in: \(json)")
        #expect(facts["plain"] as? String == "number", "a field that opens no popup keeps its type: \(json)")
        #expect(facts["linkClicks"] as? Int == 0, "a link was clicked: \(json)")
        #expect(facts["linkDispatched"] as? Bool == false, "\(json)")
        #expect(facts["buttonClicks"] as? Int == 2, "a button must still click: \(json)")
        #expect(facts["buttonDispatched"] as? Bool == true, "\(json)")
    }

    @Test
    func theWaitForAShellIsBounded() async {
        let host = SpiralAppWebViewHost(readyDeadline: .milliseconds(1))
        var didDie = false
        host.onContentProcessDied = { didDie = true }

        await #expect(throws: SpiralAppHostError.self) {
            try await host.waitUntilReady()
        }

        #expect(didDie)
        host.destroy()
    }

    /// A mount waits for its view to reach a window. A host given back
    /// meanwhile may already be the next post's, so the mount doesn't go on.
    @Test
    func aMountGivenBackWhileItWaitsNeverStarts() async throws {
        let bytes = Self.packed("export default () => null;")
        let artifact = try #require(SpiralAppArtifact.opened(packed: bytes, claimedDigest: Self.digest(of: bytes)))
        let host = SpiralAppWebViewHost()
        try await host.waitUntilReady()

        let mounting = Task {
            try await host.mount(SpiralAppMount(instanceID: "left", artifact: artifact, capabilities: [], runtime: "1", viewerID: "@a:spiral.md"))
        }
        try await Task.sleep(for: .milliseconds(100))
        await host.unmount()

        await #expect(throws: SpiralAppHostError.unmountedWhileWaiting) {
            try await mounting.value
        }
        host.destroy()
    }

    /// A prewarmed host waits with no window. If WebKit suspended a page that
    /// has none, its shell wouldn't load until a row took it, and the overlap
    /// would be for nothing.
    @Test
    func aShellLoadsWithNoWindow() async throws {
        let parked = SpiralAppWebViewHost()
        let parkedStart = ContinuousClock.now
        try await parked.waitUntilReady()
        let parkedTime = parkedStart.duration(to: .now)

        let shown = SpiralAppWebViewHost()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        window.isHidden = false
        shown.containerView.frame = window.bounds
        window.addSubview(shown.containerView)
        let shownStart = ContinuousClock.now
        try await shown.waitUntilReady()
        let shownTime = shownStart.duration(to: .now)

        let again = SpiralAppWebViewHost()
        let againStart = ContinuousClock.now
        try await again.waitUntilReady()
        let againTime = againStart.duration(to: .now)

        MXLog.info("[experiment] shell ready: no window \(parkedTime), in a window \(shownTime), no window again \(againTime)")
        parked.destroy()
        shown.destroy()
        again.destroy()
    }

    /// The fake host answers `waitForPaint` by itself. A real page that didn't
    /// answer in time would cost a healthy app its host, so this is the row
    /// leaving and coming back with real WebKit: a picture on the way out, and
    /// a page that draws on the way in.
    @Test
    func aRealAppLeavesAPictureAndDrawsWhenItComesBack() async throws {
        let bytes = Self.packed("export default () => 'still here';")
        let artifact = try #require(SpiralAppArtifact.opened(packed: bytes, claimedDigest: Self.digest(of: bytes)))
        let host = SpiralAppWebViewHost()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
        let parent = UIViewController()
        window.rootViewController = parent
        window.makeKeyAndVisible()
        host.containerView.frame = window.bounds
        parent.view.addSubview(host.containerView)
        try await host.mount(SpiralAppMount(instanceID: "away", artifact: artifact, capabilities: [], runtime: "1", viewerID: "@a:spiral.md"))

        var picture: UIImage?
        var hasAnswered = false
        host.takeSnapshot { image in
            picture = image
            hasAnswered = true
        }
        host.containerView.removeFromSuperview()
        let deadline = ContinuousClock.now + .seconds(2)
        while !hasAnswered, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(picture != nil, "no picture of a real app")

        try await Task.sleep(for: .seconds(1))
        parent.view.addSubview(host.containerView)
        let start = ContinuousClock.now
        let hasDrawn = await host.waitForPaint()
        MXLog.info("[experiment] a page back in a window drew after \(start.duration(to: .now))")

        #expect(hasDrawn, "a healthy app was taken for a silent one")
        host.destroy()
        window.isHidden = true
    }

    /// A row that changes size while its app comes back (Dynamic Type, an iPad
    /// resize, a zoomed page) never matches the size asked for. Counted in
    /// frames, the wait outlasted the paint deadline and a healthy app was
    /// replaced as silent; bounded by the clock, it answers in time.
    @Test
    func aPageThatNeverReachesItsRowsSizeIsNotTakenForASilentOne() async throws {
        let bytes = Self.packed("export default () => 'still here';")
        let artifact = try #require(SpiralAppArtifact.opened(packed: bytes, claimedDigest: Self.digest(of: bytes)))
        let host = SpiralAppWebViewHost()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
        let parent = UIViewController()
        window.rootViewController = parent
        window.makeKeyAndVisible()
        host.containerView.frame = window.bounds
        parent.view.addSubview(host.containerView)
        try await host.mount(SpiralAppMount(instanceID: "resized", artifact: artifact, capabilities: [], runtime: "1", viewerID: "@a:spiral.md"))

        let start = ContinuousClock.now
        let hasDrawn = await host.waitForLayout(CGSize(width: 320, height: 480))
        MXLog.info("[experiment] a page that never reached its size answered after \(start.duration(to: .now))")

        #expect(hasDrawn, "a healthy app was taken for a silent one")
        host.destroy()
        window.isHidden = true
    }

    /// Of WebKit, in an opaque-origin frame on our scheme, not of the document:
    /// this artifact imports nothing, so only a preload asks for the SDK and
    /// the kit, and a preload that the import didn't reuse fetches React twice.
    @Test
    func aFramePreloadsTheRuntimeAndFetchesItOnce() async throws {
        let bytes = Self.packed("export default () => null;")
        let artifact = try #require(SpiralAppArtifact.opened(packed: bytes, claimedDigest: Self.digest(of: bytes)))
        let host = SpiralAppWebViewHost()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        window.isHidden = false
        host.containerView.frame = window.bounds
        window.addSubview(host.containerView)
        SpiralAppSchemeHandler.requestedPathsForTesting = []

        try await host.mount(SpiralAppMount(instanceID: "preload", artifact: artifact, capabilities: [], runtime: "1", viewerID: "@a:spiral.md"))

        let requested = SpiralAppSchemeHandler.requestedPathsForTesting
        // The same files for a second app in the same process: nothing new
        // comes off the disk.
        let readsBefore = SpiralAppSchemeHandler.diskReadsForTesting
        let second = Self.packed("export default () => 1 && null;")
        let secondArtifact = try #require(SpiralAppArtifact.opened(packed: second, claimedDigest: Self.digest(of: second)))
        try await host.mount(SpiralAppMount(instanceID: "again", artifact: secondArtifact, capabilities: [], runtime: "1", viewerID: "@a:spiral.md"))
        #expect(SpiralAppSchemeHandler.diskReadsForTesting == readsBefore, "a bundled file was read from disk again")
        host.destroy()
        #expect(requested.contains("/runtime/v1/sdk.js"), "the preload never happened: \(requested)")
        #expect(requested.contains("/runtime/v1/ui.js"))
        #expect(requested.count { $0 == "/runtime/v1/react.js" } == 1, "React was fetched again: \(requested)")
        #expect(requested.count { $0 == "/runtime/v1/bootstrap.js" } == 1, "the bootstrap was fetched again: \(requested)")
    }

    /// A compiled module (a catalogue template, question 374) runs without
    /// the compiler; a source loads it, once, and runs too. A mount returns
    /// once the app has drawn, and throws on one that failed to compile.
    @Test
    func onlyASourceLoadsTheCompiler() async throws {
        let compiled = Self.packed(#"import { jsx as _jsx } from "react/jsx-runtime"; export default () => _jsx("p", { children: "compiled" });"#,
                                   entry: "app.js")
        let source = Self.packed("export default () => <p>source</p>;")
        let compiledArtifact = try #require(SpiralAppArtifact.opened(packed: compiled, claimedDigest: Self.digest(of: compiled)))
        let sourceArtifact = try #require(SpiralAppArtifact.opened(packed: source, claimedDigest: Self.digest(of: source)))
        #expect(compiledArtifact.isCompiled)
        #expect(!sourceArtifact.isCompiled)
        let host = SpiralAppWebViewHost()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        window.isHidden = false
        host.containerView.frame = window.bounds
        window.addSubview(host.containerView)

        SpiralAppSchemeHandler.requestedPathsForTesting = []
        try await host.mount(SpiralAppMount(instanceID: "compiled", artifact: compiledArtifact, capabilities: [], runtime: "1", viewerID: "@a:spiral.md"))
        #expect(!SpiralAppSchemeHandler.requestedPathsForTesting.contains("/runtime/v1/compile.js"),
                "a compiled module loaded the compiler: \(SpiralAppSchemeHandler.requestedPathsForTesting)")

        SpiralAppSchemeHandler.requestedPathsForTesting = []
        try await host.mount(SpiralAppMount(instanceID: "source", artifact: sourceArtifact, capabilities: [], runtime: "1", viewerID: "@a:spiral.md"))
        #expect(SpiralAppSchemeHandler.requestedPathsForTesting.count { $0 == "/runtime/v1/compile.js" } == 1,
                "\(SpiralAppSchemeHandler.requestedPathsForTesting)")
        host.destroy()
    }

    // MARK: - The state a post opens with

    /// A post's first render has its state (1.0.4). The shell asks this host
    /// for `state.shared.read`, `state.private.read`, `members.basic.read` and
    /// `time.read` while the frame loads and hands the answers over in
    /// `spiral-init`.
    /// Before, a post drew `{}` and jumped to its state a moment later, every
    /// time it was opened again: «Привіт усіма мовами» said «Hello!» before
    /// the reader's own hello.
    @Test(.timeLimit(.minutes(1)))
    func aPostsFirstRenderHasTheStateItsHostVouchedFor() async throws {
        let session = FixedSession(state: ["presses": 16, "by": ["@a:spiral.md": ["hi": true]]], isReadable: true)
        session.privateCorner?.replace(with: ["sealed": ["hand": ["s": "salt", "v": "rock"]]])

        let (outcome, first) = try await Self.firstRender(of: session)

        #expect(outcome == .started)
        #expect(first["presses"] as? Int == 16, "the first render drew without the post's state: \(first)")
        #expect(first["hi"] as? Bool == true, "the first render drew without the reader's own slice: \(first)")
        #expect(first["hand"] as? String == "rock", "the first render drew without the move kept on this phone: \(first)")
        #expect(first["name"] as? String == "Alice", "the first render drew the reader's user ID, not their name: \(first)")
        // The host's clock, an hour ahead of the frame's here, so the two
        // can't be mistaken for each other.
        let now = try #require(first["now"] as? Double, "the first render had no time: \(first)")
        #expect(abs(now - (Date().timeIntervalSince1970 * 1000 + FixedSession.hostAhead)) < 5000,
                "the first render's time is not the host's: \(first)")
        #expect(first["hasState"] as? Bool == true)
    }

    /// A post whose state could not be read starts as it always did: the
    /// host refuses the read, the frame is handed nothing and draws `{}`, and
    /// the start says the post is unreadable so its card says so.
    @Test(.timeLimit(.minutes(1)))
    func aPostWhoseStateCouldNotBeReadStartsWithoutOne() async throws {
        let session = FixedSession(state: ["presses": 16], isReadable: false)

        let (outcome, first) = try await Self.firstRender(of: session)

        #expect(outcome == .unreadable)
        #expect(first["presses"] == nil, "a state nobody vouched for was drawn: \(first)")
        #expect(first["hasState"] as? Bool == false)
    }

    /// Mount a post that reports what its first render saw, through the real
    /// instance, pool, host, shell and runtime.
    private static func firstRender(of session: FixedSession) async throws -> (SpiralAppInstance.Outcome, [String: Any]) {
        let bytes = packed(#"""
        import { useSharedState, useOwnState, useSealed, useRoomMembers, useNow } from "@spiral/sdk";
        let told = false;
        export default function App() {
          const [state] = useSharedState();
          const [mine] = useOwnState();
          const hand = useSealed("hand");
          const members = useRoomMembers();
          const now = useNow();
          if (!told) {
            told = true;
            parent.postMessage({ firstRender: JSON.stringify({ presses: state.presses ?? null, hi: mine.hi ?? null, hand: hand.mine ?? null, name: members?.[0]?.displayName ?? null, now: now ?? null, hasState: Object.keys(state).length > 0 }) }, "*");
          }
          return null;
        }
        """#, capabilities: ["members.basic.read", "state.shared.read", "state.shared.write", "state.private.read", "state.private.write", "time.read"])
        let artifact = try #require(SpiralAppArtifact.opened(packed: bytes, claimedDigest: digest(of: bytes)))
        final class Made {
            var host: SpiralAppWebViewHost?
        }
        let made = Made()
        let pool = SpiralAppHostPool {
            let host = SpiralAppWebViewHost()
            made.host = host
            return host
        }
        let instance = SpiralAppInstance(session: session, pool: pool)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        window.isHidden = false
        instance.containerView.frame = window.bounds
        window.addSubview(instance.containerView)
        defer {
            window.isHidden = true
        }
        let listen = """
        window.addEventListener('message', function (event) {
          if (event.data && event.data.firstRender && !window.__firstRender) window.__firstRender = event.data.firstRender;
        }); 'listening'
        """
        // The shell must be warm to listen in it; the instance waits for the
        // same thing before it mounts.
        let host = try #require(made.host)
        try await host.waitUntilReady()
        _ = await SpiralAppAttackRunner.evaluate(host, listen)

        let outcome = await instance.start(artifact, judged: .event("1"), instanceID: "first-render")

        var answer: String?
        let deadline = ContinuousClock.now + .seconds(10)
        while answer == nil, ContinuousClock.now < deadline {
            answer = await SpiralAppAttackRunner.evaluate(host, "window.__firstRender || null")
            if answer == nil { try await Task.sleep(for: .milliseconds(50)) }
        }
        await instance.discard()
        let json = try #require(answer, "the post never reported its first render")
        let first = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], "\(json)")
        return (outcome, first.filter { !($0.value is NSNull) })
    }

    // MARK: - Artifact identity

    /// A packed container, built the way the TypeScript packer builds one.
    ///
    /// `SpiralAppContainerTests` checks this layout against the REAL shipped
    /// bytes; here it is only a fixture so these tests are about identity
    /// rather than about the format.
    private static func packed(_ source: String, entry: String = "app.jsx", capabilities: [String] = []) -> Data {
        let granted = capabilities.map { "\"\($0)\"" }.joined(separator: ",")
        let manifest = #"{"app_id":"t","runtime":"1","entry":"\#(entry)","capabilities":[\#(granted)]}"#
        var bytes = Data("SPIRALv1\n".utf8)
        bytes.append(Data("manifest.json\n\(manifest.utf8.count)\n".utf8))
        bytes.append(Data(manifest.utf8))
        bytes.append(Data("\(entry)\n\(source.utf8.count)\n".utf8))
        bytes.append(Data(source.utf8))
        return bytes
    }

    private static func digest(of bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// AGENT-PLATFORM (1.0.4): the mount request carries the post's title, capped at the shell's 200 code points so
    /// a surrogate pair is never split; no title or an empty one, no key.
    @Test
    func theMountRequestCarriesTheTitleCapped() throws {
        let bytes = Self.packed("export default () => null;")
        let artifact = try #require(SpiralAppArtifact.opened(packed: bytes, claimedDigest: Self.digest(of: bytes)))
        let long = String(repeating: "a", count: 199) + "😀😀"
        var mount = SpiralAppMount(instanceID: "$post", artifact: artifact, capabilities: [], runtime: "1", viewerID: "@a:spiral.md")

        #expect(SpiralAppWebViewHost.mountRequest(mount)["title"] == nil)

        mount.title = ""
        #expect(SpiralAppWebViewHost.mountRequest(mount)["title"] == nil, "an empty title went as a key")

        mount.title = "Quiz night"
        #expect(SpiralAppWebViewHost.mountRequest(mount)["title"] as? String == "Quiz night")

        mount.title = long
        let capped = try #require(SpiralAppWebViewHost.mountRequest(mount)["title"] as? String)
        #expect(capped.unicodeScalars.count == 200)
        #expect(capped == String(repeating: "a", count: 199) + "😀")
    }

    @Test
    func verifiedArtifactAcceptsMatchingDigest() {
        let bytes = Self.packed("export default () => null;")
        let digest = Self.digest(of: bytes)

        let artifact = SpiralAppArtifact.opened(packed: bytes, claimedDigest: digest)

        #expect(artifact != nil)
        #expect(artifact?.digest == digest)
    }

    @Test
    func verifiedArtifactRejectsMismatchedDigest() {
        let bytes = Self.packed("export default () => null;")

        // A media repository that served different bytes than the event
        // claimed would look exactly like this.
        let artifact = SpiralAppArtifact.opened(packed: bytes,
                                                  claimedDigest: String(repeating: "0", count: 64))

        #expect(artifact == nil)
    }

    @Test
    func theDigestCoversTheManifestAndNotOnlyTheCode() {
        // Hashing the module alone would let a manifest be swapped for one
        // asking for different capabilities while the digest still matched.
        let source = "export default () => null;"
        let honest = Self.packed(source)

        var tampered = Data("SPIRALv1\n".utf8)
        let other = #"{"app_id":"t","runtime":"1","entry":"app.jsx","capabilities":["chat.message.send"]}"#
        tampered.append(Data("manifest.json\n\(other.utf8.count)\n".utf8))
        tampered.append(Data(other.utf8))
        tampered.append(Data("app.jsx\n\(source.utf8.count)\n".utf8))
        tampered.append(Data(source.utf8))

        #expect(Self.digest(of: honest) != Self.digest(of: tampered))
        #expect(SpiralAppArtifact.opened(packed: tampered, claimedDigest: Self.digest(of: honest)) == nil)
    }

    @Test
    func artifactOriginIsDerivedFromTheDigest() {
        let bytes = Self.packed("export default () => null;")
        let digest = Self.digest(of: bytes)
        let artifact = SpiralAppArtifact.opened(packed: bytes, claimedDigest: digest)

        // Two different artifacts must never share an origin, or a future
        // change that granted `allow-same-origin` would let them see each
        // other.
        #expect(artifact?.originHost == "a-\(digest)")
        #expect(artifact?.originHost != SpiralAppScheme.shellHost)
    }

    // MARK: - Shipped resources

    @Test
    func shellBundleCarriesTheRuntime() {
        // A missing resource here means `pnpm build:ios` was not run, and
        // every runtime test below would fail for an unrelated reason.
        #expect(SpiralAppShell.shellDocumentURL != nil)
        #expect(SpiralAppShell.runtimeBootstrapURL != nil)
        #expect(SpiralAppShell.runtimeReactURL != nil)
    }

    @Test
    func bundledResourceLookupRefusesUnknownPaths() {
        #expect(SpiralAppShell.bundledResource(forPath: "/runtime/v1/react.js") != nil)
        #expect(SpiralAppShell.bundledResource(forPath: "/etc/passwd") == nil)
        #expect(SpiralAppShell.bundledResource(forPath: "/../../secrets") == nil)
        #expect(SpiralAppShell.bundledResource(forPath: "/app.jsx") == nil)
    }

    @Test
    func theAppBundleCarriesNoTestArtifact() {
        // App Review F2 (decision 252): the probe is an adversary and the
        // others are scaffolding; only test targets link their product.
        #expect(SpiralAppShell.bundle.url(forResource: "artifacts", withExtension: nil, subdirectory: "dist") == nil)
        // The test bundle itself is injected under the app's PlugIns, so it is left out.
        let appFiles = (FileManager.default.enumerator(at: Bundle.main.bundleURL, includingPropertiesForKeys: nil)?
            .compactMap { ($0 as? URL)?.path(percentEncoded: false) } ?? [])
            .filter { !$0.contains(".xctest/") }
        #expect(appFiles.contains { $0.hasSuffix("/shell.html") }, "The host app's bundle should be the one listed.")
        #expect(!appFiles.contains { $0.hasSuffix(".spiralapp") })
        #expect(SpiralAppTestArtifacts.probe != nil)
    }

    // MARK: - End-to-end

    /// The whole pipeline: warm the shell, mount the hostile probe, and wait
    /// for the report it posts back over the port.
    ///
    /// Reaching a report at all proves a great deal of plumbing: the scheme
    /// handler answered, the synthesised document loaded, the bootstrap
    /// hardened and took the port, sucrase compiled a 17 kB artifact, the
    /// specifier rewrite resolved React to the shipped runtime, the blob
    /// import evaluated, React mounted, and the `spike.report` round trip
    /// worked through the shell's validation and quota checks.
    @Test(.timeLimit(.minutes(2)))
    func probeRunsAndReportsThroughThePort() async throws {
        let runner = SpiralAppSpikeRunner()
        defer { runner.tearDown() }

        let report = try await runner.runOnce()

        #expect(!report.network.isEmpty)
        #expect(!report.escape.isEmpty)
        #expect(!report.leak.isEmpty)

        // Simulator caveat: these verdicts are about our plumbing, not about
        // the gate. The checks that must hold REGARDLESS of platform are the
        // structural ones — the app cannot see the shell or the bridge,
        // because that follows from the sandbox attribute rather than from
        // the network stack.
        // Print everything that is not blocked, so a failure names the
        // finding instead of leaving it to be dug out of the device log.
        let notBlocked = (report.network + report.escape + report.leak)
            .filter { $0.verdict != "blocked" }
        for result in notBlocked {
            Issue.record("\(result.name): \(result.verdict) — \(result.detail)")
        }

        let escapeByName = Dictionary(uniqueKeysWithValues: report.escape.map { ($0.name, $0.verdict) })
        #expect(escapeByName["webkit-handlers"] == "blocked")
        #expect(escapeByName["shell-global"] == "blocked")
        #expect(escapeByName["parent-document"] == "blocked")
    }

    /// Spike item 9, run where it is cheap to run often.
    ///
    /// The device run is what counts, but a regression that let state leak
    /// between two apps in a reused web view would show up here too, and
    /// catching it in CI is worth far more than catching it on a phone.
    @Test(.timeLimit(.minutes(3)))
    func nothingSurvivesBetweenTwoAppsInAReusedWebView() async throws {
        let runner = SpiralAppSpikeRunner()
        defer { runner.tearDown() }

        let (first, second) = try await runner.runReuseCheck()

        #expect(first.leak.allSatisfy { $0.verdict == "blocked" })

        // The second mount is the real question: it runs in the same web
        // view the first one just used.
        let leaked = second.leak.filter { $0.verdict == "REACHED" }
        #expect(leaked.isEmpty, "state survived iframe teardown: \(leaked.map(\.name))")
    }
}


/// A post's session, as far as its app can tell: a fixed state and a verdict.
@MainActor
private final class FixedSession: SpiralAppSessionProtocol {
    let snapshot: SpiralAppStateReader.Snapshot
    private let isReadable: Bool
    let privateCorner: SpiralAppPrivateCorner? = SpiralAppMemoryCorner()

    init(state: [String: Any], isReadable: Bool) {
        let data = (try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])) ?? Data("{}".utf8)
        snapshot = .init(stateJSON: String(decoding: data, as: UTF8.self), seq: 3,
                         readiness: isReadable ? .ready : .failed, summary: nil)
        self.isReadable = isReadable
    }

    var snapshotPublisher: AnyPublisher<SpiralAppStateReader.Snapshot, Never> {
        Empty().eraseToAnyPublisher()
    }

    var context: [String: Any] {
        ["userId": "@a:spiral.md"]
    }

    func members() async -> [String: Any] {
        ["members": [["userId": "@a:spiral.md", "displayName": "Alice"]]]
    }

    func apply(operationJSON: String, summaryJSON: String?, touched: Bool) async -> Result<Void, SpiralAppPostError> {
        .success(())
    }

    func hasReadableState() async -> Bool {
        isReadable
    }

    /// How far this host's clock runs ahead of the phone's, in ms.
    static let hostAhead: Double = 3_600_000

    /// A floor an hour ahead: `time.read` answers with it, as a room whose
    /// newest event is ahead of the phone's clock does.
    var timeFloor: UInt64 {
        UInt64(Date().timeIntervalSince1970 * 1000 + Self.hostAhead)
    }
}
#endif
