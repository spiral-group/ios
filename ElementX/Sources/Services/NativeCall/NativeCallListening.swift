//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0063 Slice 4, Brief 0085; 1.0.5, SDK spiral.10): personal listening is a language choice over the
// Live lanes that exist (`lt:<lang>:<speaker>`), or the original voices — the default (question 403, model point 1). It
// is made entirely in the client as a media-subscription selection and never persisted; the backend learns only the
// language a person publishes as theirs with their call membership (ADR-0094 A.1, D10). What the choice means for each
// track, who is covered, whose translation faltered and how loud everyone plays is Rust's (`spiral_call_listening`,
// `spiral_call_audio_track`).

import Foundation

/// The one thing a listener chooses: the original voices, or the call in one language. "Off" was the same thing as the
/// original, so it is not a choice of its own.
nonisolated enum NativeCallListeningChoice: Hashable {
    case original
    case language(String)

    var language: String? {
        if case .language(let language) = self { return language }
        return nil
    }
}
