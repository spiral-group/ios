//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0083, question 383): the Aura ring, the operator's pick from the call-motion lab. The ring
// round a speaker's avatar is a living edge: low harmonics bend it with the voice, a second faint stroke follows, and in
// silence it rests as a still, faint circle. One Canvas behind the avatar, redrawn by a TimelineView at display rate
// while a voice moves it; in settled silence and in the background the timeline pauses, and a ten-a-second level read
// wakes it.

import Compound
import SwiftUI

struct NativeCallAuraRing: View {
    /// Whose voice bends the ring.
    let userID: String
    /// The avatar's diameter: the ring is drawn outside it and never changes the layout.
    let diameter: CGFloat
    var tint: Color = .compound.iconAccentPrimary
    /// How far the ring reaches, as a multiple of the 120 pt stage's: the assistant's own page grows it.
    var magnitude: CGFloat = 1
    /// How much of the faint circle stays in silence: the stage's ring rests visible, the pill's halo fades away.
    var restingVisibility: Double = 1

    @Environment(\.nativeCallVoiceLevels) private var levels
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var motion = NativeCallVoiceMotion(attack: 0.12, release: 0.5, speechSpeed: 1.6)
    @State private var lowPower = NativeCallLowPowerMode.shared

    /// Room the ring takes outside a 120 pt avatar on each side.
    static let reach: CGFloat = 30

    /// The same outside an avatar of `diameter`: a small face gets a proportionate ring.
    static func reach(diameter: CGFloat) -> CGFloat {
        reach * min(1, diameter / 120)
    }

    var body: some View {
        Group {
            if levels == nil {
                // Previews and snapshots: the ring at rest, deterministic.
                Canvas { context, size in
                    draw(.init(energy: 0, time: 0, travel: 0), in: &context, size: size, isLowPower: false)
                }
            } else {
                // In settled silence the timeline pauses on the resting picture: a face nobody hears draws nothing.
                SwiftUI.TimelineView(.animation(minimumInterval: frameInterval, paused: motion.isAtRest || scenePhase != .active)) { timeline in
                    Canvas { context, size in
                        let frame = motion.frame(at: timeline.date.timeIntervalSinceReferenceDate,
                                                 amplitude: levels?.voiceLevel(forUserID: userID) ?? 0,
                                                 speakingOnly: reduceMotion)
                        draw(frame, in: &context, size: size, isLowPower: lowPower.isEnabled)
                    }
                }
                .task(id: motion.isAtRest && scenePhase == .active) {
                    guard scenePhase == .active else { return }
                    await motion.pollWhileAtRest { levels?.voiceLevel(forUserID: userID) ?? 0 }
                }
            }
        }
        .frame(width: diameter + 2 * reachHere, height: diameter + 2 * reachHere)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var reachHere: CGFloat {
        Self.reach(diameter: diameter) * magnitude
    }

    private var frameInterval: Double {
        reduceMotion || lowPower.isEnabled ? 1.0 / 30.0 : 1.0 / 60.0
    }

    private func draw(_ frame: NativeCallVoiceMotion.Frame, in context: inout GraphicsContext, size: CGSize, isLowPower: Bool) {
        context.translateBy(x: size.width / 2, y: size.height / 2)
        for stroke in Self.strokes(frame, diameter: diameter, tint: tint, magnitude: magnitude, restingVisibility: restingVisibility,
                                   isStill: reduceMotion, isLowPower: isLowPower) {
            if stroke.fillOpacity > 0 {
                context.fill(stroke.path, with: .color(stroke.color.opacity(stroke.fillOpacity)))
            }
            context.stroke(stroke.path, with: .color(stroke.color.opacity(stroke.opacity)), lineWidth: stroke.lineWidth)
        }
    }

    /// One line of the ring, about the face's centre.
    struct Stroke {
        let path: Path
        let color: Color
        /// How much of the colour fills the line's inside.
        let fillOpacity: Double
        let opacity: Double
        let lineWidth: CGFloat
    }

    /// The ring's shape for one frame of a voice, from the bottom up: the one formula, here and in the floating window
    /// (`NativeCallWindowAura`). `isStill`: no shape, no travel, the ring only brightens while the voice is on.
    static func strokes(_ frame: NativeCallVoiceMotion.Frame,
                        diameter: CGFloat,
                        tint: Color = .compound.iconAccentPrimary,
                        magnitude: CGFloat = 1,
                        restingVisibility: Double = 1,
                        isStill: Bool,
                        isLowPower: Bool) -> [Stroke] {
        let radius = diameter / 2
        let scale = reach(diameter: diameter) * magnitude / reach
        let energy = frame.energy

        if isStill {
            let circle = Path(ellipseIn: CGRect(x: -radius - 6 * scale, y: -radius - 6 * scale,
                                                width: 2 * (radius + 6 * scale), height: 2 * (radius + 6 * scale)))
            return [Stroke(path: circle, color: tint, fillOpacity: 0, opacity: 0.25 * restingVisibility + 0.6 * energy, lineWidth: 2.5)]
        }

        // A small avatar's ring is finer, as the lab's pill halo was.
        let line = max(0.75, min(1, scale))
        return (0..<(isLowPower ? 1 : 2)).reversed().map { layer in
            let seed = Double(layer) * 2.1
            let flutter = isLowPower ? 0 : NativeCallVoiceFlutter.value(at: frame.time, seed: seed)
            let bend = energy * (8 + 4 * flutter) * scale
            let base = radius + (7 + 5 * energy + CGFloat(layer) * 3 * energy) * scale
            var path = Path()
            let steps = 120
            for step in 0...steps {
                let angle = Double(step) / Double(steps) * 2 * .pi
                let shape = 0.55 * sin(3 * angle + frame.travel * 1.3 + seed)
                    + 0.3 * sin(5 * angle - frame.travel * 0.9 + seed * 0.5)
                    + 0.15 * sin(2 * angle + frame.travel * 0.5)
                let distance = base + bend * shape
                let point = CGPoint(x: distance * cos(angle), y: distance * sin(angle))
                step == 0 ? path.move(to: point) : path.addLine(to: point)
            }
            path.closeSubpath()
            return layer == 0
                ? Stroke(path: path, color: tint, fillOpacity: 0.14 * energy, opacity: 0.3 * restingVisibility + 0.6 * energy, lineWidth: (2 + energy) * line)
                : Stroke(path: path, color: tint, fillOpacity: 0, opacity: 0.35 * energy, lineWidth: 4 * line)
        }
    }
}
