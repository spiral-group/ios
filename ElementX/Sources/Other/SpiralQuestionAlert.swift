//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): a question with one «yes» and Cancel, over whatever the app shows.
//

import SwiftUI

/// Asks over the topmost screen, a sheet, an alert's successor or a cover: an alert of the root's own view would close
/// a cover it can't show over.
final class SpiralQuestionAlert {
    private let window: () -> UIWindow?
    private weak var alert: UIAlertController?
    private weak var answer: Answer?
    private var isWithdrawn = false
    
    init(window: @escaping () -> UIWindow?) {
        self.window = window
    }
    
    /// Whether the person agreed. `false` too when nothing could be shown, when another question of this one's is still up,
    /// or when it went without an answer.
    ///
    /// - Parameter confirm: The «yes»; nil for a word that has only its `cancel`.
    func ask(title: String, message: String, confirm: String?, style: UIAlertAction.Style = .destructive, cancel: String = L10n.actionCancel) async -> Bool {
        isWithdrawn = false
        // The alert or the sheet the person acted on may still be closing.
        for _ in 0..<40 where topViewController?.isBeingDismissed == true || topViewController?.isBeingPresented == true {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !isWithdrawn else { return false }
        guard answer?.isAwaited != true, let topViewController else {
            MXLog.error("Nowhere to ask a question, or one is up already.")
            return false
        }
        return await withCheckedContinuation { continuation in
            let answer = Answer(continuation)
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            // The buttons alone hold the answer, so an alert closed with what it was shown over answers too, by going.
            if let confirm {
                alert.addAction(UIAlertAction(title: confirm, style: style) { _ in answer.give(true) })
            }
            alert.addAction(UIAlertAction(title: cancel, style: .cancel) { _ in answer.give(false) })
            self.alert = alert
            self.answer = answer
            topViewController.present(alert, animated: true)
        }
    }
    
    /// Takes the question away, answered with no.
    func withdraw() {
        isWithdrawn = true
        answer?.give(false)
        alert?.presentingViewController?.dismiss(animated: false)
    }
    
    private var topViewController: UIViewController? {
        var top = window()?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
    
    private final class Answer {
        private var continuation: CheckedContinuation<Bool, Never>?
        
        var isAwaited: Bool {
            continuation != nil
        }
        
        init(_ continuation: CheckedContinuation<Bool, Never>) {
            self.continuation = continuation
        }
        
        isolated deinit {
            give(false)
        }
        
        func give(_ isAgreed: Bool) {
            continuation.take()?.resume(returning: isAgreed)
        }
    }
}
