//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
import MatrixRustSDK
@testable import Spiral
import Testing

/// A removal the server never answered, sent again until it does (OE1–OE11), through the Swift binding: scripts of steps, each
/// with what is stored, what is sent and when Rust looks next. Android runs the same file.
struct SpiralOwedEndsVectorsTests {
    @Test
    func rustRunsEveryScriptAsAgreed() throws {
        let vectors = try SpiralCallVectors("owed-end", sha256: "89fc86891dacc1194487366df763e5c49ee99516602abeeaa8f0ac90a17772b5")
        #expect(vectors.cases.count == 90)
        for vector in vectors.cases {
            let problem = run(vector)
            #expect(problem == nil, "\(vector.text("id")) «\(vector.text("what"))»: \(problem ?? "")")
        }
    }
    
    // MARK: - A script
    
    private func run(_ vector: SpiralVectorObject) -> String? {
        var stored = vector.object("given").textOrNil("stored")
        var core = SpiralOwedEnds(stored: stored, clock: clock(vector.object("given")))
        for (index, entry) in vector.objects("steps").enumerated() {
            let what = entry.object("do")
            let clock = clock(what)
            var ownTry: SpiralOwedEndsTry?
            let step: SpiralOwedEndsStep
            switch what.text("op") {
            case "restart":
                core = SpiralOwedEnds(stored: stored, clock: clock)
                continue
            case "sending":
                let sending = core.sending(sessionId: what.text("session"), clock: clock)
                (ownTry, step) = (sending.ownTry, sending.step)
            case "answer":
                step = core.answered(endTry: .init(sessionId: what.text("session"), tryId: what.time("try")),
                                     status: UInt16(what.time("status")), retryAfter: what.textOrNil("retry_after"), clock: clock)
            case "look": step = core.look(clock: clock)
            case "wake": step = core.wake(clock: clock)
            case "used_again": step = core.usedAgain(sessionId: what.text("session"), clock: clock)
            case "sign_out": step = core.signOut()
            case "adding": step = core.adding(clock: clock)
            case "added": step = core.added(status: UInt16(what.time("status")), body: what.text("body"), clock: clock)
            case let op: return "nobody runs «\(op)»"
            }
            if case .write(let data) = step.store { stored = data }
            if case .remove = step.store { stored = nil }
            
            var got: [String: Any?] = ["store": text(of: step.store), "sends": step.sends.map(fields), "next_look_at_ms": step.nextLookAtMs]
            if let ownTry { got["send"] = fields(ownTry) }
            if let problem = spiralDiffers(got, entry["expect"], at: "step \(index) (\(what.text("op")))") { return problem }
        }
        return nil
    }
    
    private func clock(_ fields: SpiralVectorObject) -> SpiralOwedEndsClock {
        .init(nowMs: fields.time("now"), epochMs: (fields["epoch"] as? NSNumber)?.int64Value ?? 0)
    }
    
    private func fields(_ endTry: SpiralOwedEndsTry) -> [String: Any?] {
        ["session": endTry.sessionId, "try": endTry.tryId]
    }
    
    /// Nil: what is stored is left alone; "remove"; or what the text written says.
    private func text(of store: SpiralOwedEndsStore?) -> Any? {
        switch store {
        case .none: nil
        case .remove: "remove"
        case .write(let data): try? JSONSerialization.jsonObject(with: Data(data.utf8))
        }
    }
}
