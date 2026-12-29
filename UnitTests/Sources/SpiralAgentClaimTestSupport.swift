//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import MatrixRustSDK
@testable import Spiral

extension SpiralAgentState {
    /// A document from the few facts a test cares about: one language is a `for_language` intent, two the pocket
    /// interpreter; `speakers` are the lanes it airs; `paused` is the Call translation cap's stop.
    static func make(languages: [String],
                     paused: Bool = false,
                     recording: Bool = false,
                     summaryArmed: Bool = false,
                     conversation: Bool = false,
                     style: SpiralTranslationStyle? = nil,
                     speakers: [String] = [],
                     owner: String? = nil,
                     lifecycle: SpiralAgentLifecycle = .live,
                     callGate: SpiralAgentCallGate? = nil) -> SpiralAgentState {
        let isPocket = languages.count > 1
        let translation: SpiralAgentTranslation = languages.isEmpty
            ? .none
            : .make(isActive: !paused,
                    style: style ?? (isPocket ? .consecutive : .simultaneous),
                    source: .override,
                    forLanguage: isPocket ? nil : languages.first,
                    pocket: isPocket ? Array(languages.prefix(2)) : nil,
                    owner: owner,
                    lanes: paused ? [] : speakers.flatMap { speaker in languages.map { SpiralTranslationLane(speaker: speaker, language: $0) } },
                    stoppedReason: paused ? .translationPaused : nil)
        return .make(translation: translation,
                     recording: recording,
                     summaryArmed: summaryArmed,
                     conversation: conversation,
                     lifecycle: lifecycle,
                     callGate: callGate)
    }
}
