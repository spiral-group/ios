//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007): keeping the native bridge out of
// reach of untrusted code.
//
// The problem, confirmed by the Brief 0066 probe rather than assumed: a
// script message handler is defined "in all frames in the specified content
// world" (Apple's `addScriptMessageHandler(_:contentWorld:name:)` docs), so
// a sandboxed, opaque-origin subframe sees `window.webkit.messageHandlers`
// exactly like the main frame does. OWASP MASTG and the WebKit pentest
// literature both call this out: an untrusted iframe "becomes a native-code
// pivot" unless the handler checks `frameInfo` and rejects unexpected
// subframes.
//
// So there are two independent controls, and both are kept:
//
//   1. The handler lives in a NAMED content world. Page-world JavaScript —
//      which is where an artifact runs — has no `window.webkit` for it at
//      all, because worlds do not share globals.
//   2. The handler still verifies `frameInfo.isMainFrame` and refuses
//      anything else. This is the control OWASP asks for, and it holds even
//      if a future change moves the handler back to the page world.
//
// The shell runs in the page world (it is ordinary bundled JavaScript), so
// it cannot call into the isolated world directly. They share the DOM, which
// is the sanctioned bridge: a `CustomEvent` carries a request across, and a
// second one carries the reply back. The relay script that does this is
// injected `forMainFrameOnly: true`, so it does not exist inside an
// artifact's frame either.
//

import Foundation
import WebKit

enum SpiralAppContentWorld {
    /// Isolated world holding every native handler.
    ///
    /// Not `.page`: that is where artifact code runs.
    static let host = WKContentWorld.world(name: "spiral-app-host")

    /// Event the page-world shell dispatches to make a request.
    static let requestEvent = "spiral-host-request"
    /// Event the relay dispatches with the reply.
    static let replyEvent = "spiral-host-reply"

    /// Runs in ``host``, main frame only. Carries requests across the world
    /// boundary and nothing else — it exposes no native object to the page.
    static var relayScript: String {
        """
        (function () {
          document.addEventListener("\(requestEvent)", function (event) {
            var detail = event.detail || {};
            var id = detail.id;
            var reply = function (payload) {
              document.dispatchEvent(new CustomEvent("\(replyEvent)", {
                detail: { id: id, payload: payload }
              }));
            };
        
            if (detail.channel === "console") {
              try {
                window.webkit.messageHandlers.\(SpiralAppConsoleRelay.handlerName)
                  .postMessage(detail.body);
              } catch (e) { /* host went away */ }
              return;
            }
        
            try {
              window.webkit.messageHandlers.\(SpiralAppBridge.handlerName)
                .postMessage(detail.body)
                .then(reply)
                .catch(function (e) {
                  reply(JSON.stringify({
                    ok: false, code: "unavailable", message: String(e)
                  }));
                });
            } catch (e) {
              reply(JSON.stringify({
                ok: false, code: "unavailable", message: String(e)
              }));
            }
          });
        })();
        """
    }

    /// Runs in ``host``, in every frame, before any page script: reports an
    /// activation the web process ran itself to `SpiralAppActivationRelay`
    /// (2026-12-09, option C).
    ///
    /// VoiceOver's double-tap and Switch Control's tap reach a post as a
    /// trusted click that WebKit makes inside the web process, which no
    /// recogniser of this app sees; where the post listens for touches (the
    /// shell does in every frame) WebKit may send simulated touches instead,
    /// so a trusted `touchend` counts too, but only a tap's: by
    /// `spiralActivationRule`, a touch that sent any `touchmove` at all is
    /// never sent. That carries the defence: an assistive press never moves,
    /// a real finger's taps count natively anyway, and a finger scrolling the
    /// timeline always moves, however little (the coordinates are the post's
    /// own, so a slow scroll barely moves inside it). A `touchend` more than
    /// 300 ms old when the listener runs is dropped too, as a cheap second
    /// check. Measured on a post that stalls 1.5 s on `touchstart`: a 1 s
    /// drag's `touchend` arrived 470-530 ms old and was dropped, but a drag
    /// longer than the stall arrived 12 ms old, so the age alone can't carry
    /// the defence. The rule is decided here, in the web process, so no clock
    /// crosses to the host; the relay's scroll guards are a second layer.
    /// The rule tracks each touch by its identifier from trusted events
    /// only. A trusted Enter or Space counts as well; a
    /// hardware key on the post also reaches the recorder. Only `isTrusted`
    /// events count, which no script can make: a script's `click()`, a
    /// dispatched event, the click a label forwards for either and the click
    /// a scripted key makes are all untrusted (measured 2026-12-09). Focus,
    /// scrolling and typing alone never count, nor `input`, `change` or
    /// `submit`, which a script can have the browser send trusted. The listener sits on the
    /// window in the capture phase, registered before the post's first line,
    /// so nothing of the post's runs before it; it lives in this world, so
    /// the post can neither see it nor reach the handler. It sends a constant
    /// at most once every 250 ms; the relay holds the same line itself.
    /// The rule, where a test in this world can call it; not in a release build.
    private static var ruleForTests: String {
        #if DEBUG
        "window.spiralActivationRule = rule;"
        #else
        ""
        #endif
    }

    static var activationScript: String {
        """
        (function () {
          'use strict';
          var now = performance.now.bind(performance);
          // Whether a trusted touch event ends a tap. `open` holds each touch
          // in progress by identifier; pure, so a test can call it here.
          var rule = {
            touch: function (open, type, touches, stamp, time) {
              var tapped = false;
              for (var i = 0; i < touches.length; i++) {
                var touch = touches[i];
                var start = open[touch.identifier];
                if (type === 'touchstart') {
                  open[touch.identifier] = { x: touch.clientX, y: touch.clientY, moved: false };
                } else if (type === 'touchmove') {
                  if (start) start.moved = true;
                } else {
                  delete open[touch.identifier];
                  if (type === 'touchend' && start && !start.moved && time - stamp <= 300) tapped = true;
                }
              }
              return tapped;
            }
          };
          \(ruleForTests)
          var handlers = window.webkit && window.webkit.messageHandlers;
          var handler = handlers && handlers.\(SpiralAppActivationRelay.handlerName);
          if (!handler) return;
          var post = handler.postMessage.bind(handler);
          var sentAt = -Infinity;
          var send = function () {
            var time = now();
            if (time - sentAt < 250) return;
            sentAt = time;
            try { post(0); } catch (gone) { /* the host went away */ }
          };
          var report = function (event) {
            if (event.isTrusted !== true) return;
            if (event.type === 'keydown' && event.key !== 'Enter' && event.key !== ' ') return;
            send();
          };
          var open = {};
          var touched = function (event) {
            if (event.isTrusted !== true) return;
            if (rule.touch(open, event.type, event.changedTouches, event.timeStamp, now())) send();
          };
          window.addEventListener('click', report, true);
          window.addEventListener('keydown', report, true);
          ['touchstart', 'touchmove', 'touchend', 'touchcancel'].forEach(function (type) {
            window.addEventListener(type, touched, { capture: true, passive: true });
          });
        })();
        """
    }
}
