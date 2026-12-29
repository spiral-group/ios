// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.

import Compound
import SwiftUI

/// The Aura round the face in the floating window: the call screen's ring (`NativeCallAuraRing`, its shape and its voice), drawn
/// by layers of its own instead of a `Canvas`. The window is seen over other apps, where a SwiftUI timeline is told to stop.
struct NativeCallWindowAura: UIViewRepresentable {
    enum Look: Equatable {
        /// Bends with this person's voice.
        case voice(userID: String)
        /// The faint circle of silence.
        case rest
        /// Turns while the connection is being found again.
        case arc
        case none
    }
    
    let look: Look
    let diameter: CGFloat
    let levels: NativeCallVoiceLevelReading?
    let isShowing: Bool
    let stillFrame: NativeCallVoiceMotion.Frame
    
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    func makeUIView(context: Context) -> NativeCallWindowAuraView {
        NativeCallWindowAuraView()
    }
    
    func updateUIView(_ view: NativeCallWindowAuraView, context: Context) {
        view.update(look: look, diameter: diameter, levels: levels, isShowing: isShowing, isStill: reduceMotion, stillFrame: stillFrame)
    }
    
    static func dismantleUIView(_ view: NativeCallWindowAuraView, coordinator: ()) {
        view.stop()
    }
}

final class NativeCallWindowAuraView: UIView {
    /// How the Aura is being drawn; for tests and the log.
    enum Drive: Equatable {
        /// Nothing to draw: silence, a covered card or a window that is down.
        case resting
        case frames
        /// The screen gives no frames here: a still circle that brightens, ten times a second.
        case steps
    }
    
    private(set) var drive = Drive.resting
    
    private var look = NativeCallWindowAura.Look.none
    private var diameter: CGFloat = 0
    private weak var levels: NativeCallVoiceLevelReading?
    private var isStill = false
    private var stillFrame = NativeCallVoiceMotion.Frame(energy: 0, time: 0, travel: 0)
    
    private var motion = makeMotion()
    private var link: CADisplayLink?
    private var lastFrameTime: Double?
    /// The screen gave no frames the last time they were asked for: the next voice isn't kept waiting for one.
    private var isWithoutFrames = false
    @CancellableTask private var pulseTask: Task<Void, Never>?
    
    private let back = CAShapeLayer()
    private let front = CAShapeLayer()
    
    /// The call screen's ring is drawn for a 120 pt face and is finer round a small one; the window's is that of its 83 pt face
    /// and grows with the window.
    private static let drawnDiameter: CGFloat = 83
    /// Half of the call screen's rate: enough for a ring this small.
    private static let framesPerSecond: Float = 30
    static let pulse = Duration.milliseconds(100)
    /// A display link that hasn't answered for this long gives no frames here.
    private static let patience = 0.4
    private static let arcTurn = 1.2
    
    /// The call screen's ring moves so.
    private static func makeMotion() -> NativeCallVoiceMotion {
        NativeCallVoiceMotion(attack: 0.12, release: 0.5, speechSpeed: 1.6)
    }
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for shape in [back, front] {
            shape.fillColor = nil
            shape.lineCap = .round
            layer.addSublayer(shape)
        }
    }
    
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func update(look: NativeCallWindowAura.Look, diameter: CGFloat, levels: NativeCallVoiceLevelReading?, isShowing: Bool, isStill: Bool,
                stillFrame: NativeCallVoiceMotion.Frame) {
        if look != self.look {
            motion = Self.makeMotion()
        }
        self.look = look
        self.diameter = diameter
        self.levels = levels
        self.isStill = isStill
        self.stillFrame = stillFrame
        
        let moves = switch look {
        case .voice: levels != nil
        case .arc: !isStill
        case .rest, .none: false
        }
        if isShowing, moves {
            start()
        } else {
            stop()
        }
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        if drive == .resting { drawAtRest() }
    }
    
    // MARK: - Moving
    
    private func start() {
        guard pulseTask == nil else { return }
        pulseTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                beat(at: CACurrentMediaTime())
                try? await Task.sleep(for: Self.pulse)
            }
        }
    }
    
    func stop() {
        pulseTask = nil
        rest()
    }
    
    /// Ten times a second while the card shows: wakes the ring when the voice comes back, and draws it itself where the screen
    /// gives no frames, so the ring is never left standing in the middle of a wave.
    func beat(at time: Double) {
        switch drive {
        case .resting:
            guard look == .arc || level > NativeCallVoiceLoudness.silenceAmplitude else { return }
            motion.wake()
            lastFrameTime = time
            drive = isWithoutFrames ? .steps : .frames
            startLink()
        case .frames:
            guard let lastFrameTime, time - lastFrameTime > Self.patience else { return }
            drive = .steps
            isWithoutFrames = true
            MXLog.info("The floating window's ring gets no frames (scene \(sceneState)): it only brightens")
            step(at: time)
        case .steps:
            step(at: time)
        }
    }
    
    /// One frame of the screen.
    func frame(at time: Double) {
        if isWithoutFrames {
            isWithoutFrames = false
            MXLog.info("The floating window's ring gets frames again (scene \(sceneState))")
        }
        lastFrameTime = time
        drive = .frames
        draw(at: time, asCircle: isStill)
    }
    
    private func step(at time: Double) {
        draw(at: time, asCircle: true)
    }
    
    private func draw(at time: Double, asCircle: Bool) {
        if look == .arc {
            drawArc(turn: (time / Self.arcTurn).truncatingRemainder(dividingBy: 1))
            return
        }
        guard !motion.isAtRest else {
            rest()
            return
        }
        drawRing(motion.frame(at: time, amplitude: level, speakingOnly: asCircle), asCircle: asCircle)
    }
    
    private func rest() {
        link?.invalidate()
        link = nil
        lastFrameTime = nil
        drive = .resting
        drawAtRest()
    }
    
    private var level: Double {
        guard case .voice(let userID) = look else { return 0 }
        return levels?.voiceLevel(forUserID: userID) ?? 0
    }
    
    private var sceneState: String {
        switch window?.windowScene?.activationState {
        case .foregroundActive: "active"
        case .foregroundInactive: "inactive"
        case .background: "background"
        case .unattached: "unattached"
        case nil: "none"
        @unknown default: "unknown"
        }
    }
    
    private func startLink() {
        guard link == nil else { return }
        // The target is held weakly: a display link keeps its target, and this view ends it.
        let link = CADisplayLink(target: LinkTarget(self), selector: #selector(LinkTarget.tick))
        link.preferredFrameRateRange = .init(minimum: 15, maximum: Self.framesPerSecond, preferred: Self.framesPerSecond)
        link.add(to: .main, forMode: .common)
        self.link = link
    }
    
    private final class LinkTarget {
        private weak var view: NativeCallWindowAuraView?
        
        init(_ view: NativeCallWindowAuraView) {
            self.view = view
        }
        
        @objc func tick() {
            view?.frame(at: CACurrentMediaTime())
        }
    }
    
    // MARK: - Drawing
    
    private func drawAtRest() {
        switch look {
        case .voice, .rest: drawRing(levels == nil && look != .rest ? stillFrame : .init(energy: 0, time: 0, travel: 0), asCircle: isStill)
        case .arc: drawArc(turn: 0)
        case .none: apply(nil, to: front); apply(nil, to: back)
        }
    }
    
    private func drawRing(_ frame: NativeCallVoiceMotion.Frame, asCircle: Bool) {
        let strokes = NativeCallAuraRing.strokes(frame, diameter: Self.drawnDiameter, isStill: asCircle,
                                                 isLowPower: NativeCallLowPowerMode.shared.isEnabled)
        apply(strokes.last, to: front)
        apply(strokes.count > 1 ? strokes.first : nil, to: back)
    }
    
    /// A quarter of a circle over its faint track.
    private func drawArc(turn: Double) {
        let width: CGFloat = 2.9
        let radius = Self.drawnDiameter / 2 + 6.6 + width / 2
        let start = Angle.degrees(turn * 360 - 90)
        let track = Path { $0.addArc(center: .zero, radius: radius, startAngle: .zero, endAngle: .degrees(360), clockwise: false) }
        let arc = Path { $0.addArc(center: .zero, radius: radius, startAngle: start, endAngle: start + .degrees(90), clockwise: false) }
        let white = Color.compound.iconOnSolidPrimary
        apply(.init(path: track, color: white, fillOpacity: 0, opacity: 0.25, lineWidth: width), to: back)
        apply(.init(path: arc, color: white, fillOpacity: 0, opacity: 1, lineWidth: width), to: front)
    }
    
    private func apply(_ stroke: NativeCallAuraRing.Stroke?, to shape: CAShapeLayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let stroke, diameter > 0 else {
            shape.path = nil
            return
        }
        let scale = diameter / Self.drawnDiameter
        let color = UIColor(stroke.color).resolvedColor(with: .init(userInterfaceStyle: .dark))
        shape.path = stroke.path.applying(.init(translationX: bounds.midX, y: bounds.midY).scaledBy(x: scale, y: scale)).cgPath
        shape.lineWidth = stroke.lineWidth * scale
        shape.strokeColor = color.withAlphaComponent(stroke.opacity).cgColor
        shape.fillColor = stroke.fillOpacity > 0 ? color.withAlphaComponent(stroke.fillOpacity).cgColor : nil
    }
}
