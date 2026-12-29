//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (operator, 2026-12-03: «Питати перед увімкненням»): the AI consent sheet, Brief 0078's own screen, over
// a screen that arms a room tool, with one line naming the tool on top.
// AGENT-PLATFORM (1.0.4 hardening): closed with its screen, so a 409 that lands after asks nobody.

import Combine
import SwiftUI

/// The consent sheet a tool screen shows: its view state holds it, and a `.sheet(item:)` presents it.
struct ToolAIConsentPrompt: Identifiable {
    let id = UUID()
    let viewModel: AIConsentPromptScreenViewModel
}

/// Asks through the sheet: `present` puts it up (and takes it down with nil), and the answer comes back to the arm.
@MainActor
final class ToolAIConsentPrompter: ToolAIConsentAsking {
    private let store: AgentsStore
    private let privacyURL: URL
    private let present: @MainActor (ToolAIConsentPrompt?) -> Void
    private var continuation: CheckedContinuation<ToolAIConsentAnswer, Never>?
    /// The sheet up now, so a late dismissal of an earlier one answers nothing.
    private var promptID: UUID?
    /// Its screen went away: nothing is asked again.
    private var isClosed = false
    private var cancellable: AnyCancellable?

    init(store: AgentsStore,
         privacyURL: URL = SpiralEnvironment.current.privacyURL,
         present: @escaping @MainActor (ToolAIConsentPrompt?) -> Void) {
        self.store = store
        self.privacyURL = privacyURL
        self.present = present
    }

    isolated deinit {
        continuation?.resume(returning: .notAsked)
    }

    func askToAllowAI(toolName: String) async -> ToolAIConsentAnswer {
        // One sheet at a time: an arm already waiting on the person keeps it.
        guard continuation == nil, !isClosed else { return .notAsked }
        let viewModel = AIConsentPromptScreenViewModel(store: store, privacyURL: privacyURL, toolName: toolName)
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            cancellable = viewModel.actionsPublisher.sink { [weak self] action in
                switch action {
                case .done(let isAllowed): self?.finish(isAllowed ? .allowed : .notNow)
                }
            }
            let prompt = ToolAIConsentPrompt(viewModel: viewModel)
            promptID = prompt.id
            present(prompt)
        }
    }

    /// The screen that asks went away: the question of the sheet up goes unanswered, and nothing is put up for a later ask.
    /// A 409 that lands after its screen closed would otherwise wait for good on a sheet nobody sees (1.0.4 hardening).
    func close() {
        isClosed = true
        finish(.notAsked)
    }

    /// The sheet `id` went away without an answer. A person can't swipe it away (`interactiveDismissDisabled`), so a route or a
    /// call took it down, and that is no «Not now».
    func sheetDismissed(id: UUID) {
        guard id == promptID else { return }
        finish(.notAsked)
    }

    private func finish(_ answer: ToolAIConsentAnswer) {
        guard let continuation else { return }
        self.continuation = nil
        promptID = nil
        cancellable = nil
        present(nil)
        continuation.resume(returning: answer)
    }
}

extension View {
    /// The consent sheet over a tool screen; `onDismiss` names the sheet that went away, answered or not.
    func toolAIConsentSheet(_ prompt: Binding<ToolAIConsentPrompt?>, onDismiss: @escaping (UUID) -> Void) -> some View {
        sheet(item: prompt) { prompt in
            AIConsentPromptScreen(context: prompt.viewModel.context)
                .onDisappear { onDismiss(prompt.id) }
        }
    }
}
