//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Combine
import SwiftUI

typealias PhoneNumberScreenViewModelType = StateStoreViewModelV2<PhoneNumberScreenViewState, PhoneNumberScreenViewAction>

class PhoneNumberScreenViewModel: PhoneNumberScreenViewModelType, PhoneNumberScreenViewModelProtocol {
    private let number: OwnPhoneNumberServiceProtocol
    private let links: PhoneLinkServiceProtocol
    private var hasReadFailed = false
    private var alertClosing: Task<Void, Never>?
    /// Each is said once the alert before it has closed.
    private var nextAlerts: [AlertInfo<PhoneNumberScreenAlertType>] = []
    
    private let actionsSubject: PassthroughSubject<PhoneNumberScreenViewModelAction, Never> = .init()
    var actionsPublisher: AnyPublisher<PhoneNumberScreenViewModelAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    init(number: OwnPhoneNumberServiceProtocol, links: PhoneLinkServiceProtocol) {
        self.number = number
        self.links = links
        super.init(initialViewState: .init(content: .init(number.statePublisher.value, hasReadFailed: false)))
        
        number.statePublisher
            .sink { [weak self] _ in self?.updateContent() }
            .store(in: &cancellables)
        links.statePublisher
            .sink { [weak self] in self?.linkChanged($0) }
            .store(in: &cancellables)
    }
    
    override func process(viewAction: PhoneNumberScreenViewAction) {
        switch viewAction {
        case .appeared:
            state.hasPageToContinue = links.hasPageToContinue
            read()
            closeIfUnavailable()
        case .retry:
            hasReadFailed = false
            updateContent()
            read()
        case .setFindable(let isFindable):
            guard !state.isBusy, isFindable != state.isFindable else { return }
            state.askedFindable = isFindable
            change { [number] in await number.setFindable(isFindable) }
        case .confirmNumber:
            guard !state.isBusy else { return }
            state.isConfirming = true
            actionsSubject.send(.confirmNumber)
        case .remove:
            guard !state.isBusy else { return }
            show(AlertInfo(id: .removal,
                           title: UntranslatedL10n.screenPhoneNumberRemoveTitle,
                           message: UntranslatedL10n.screenPhoneNumberRemoveMessage,
                           primaryButton: .init(title: UntranslatedL10n.screenPhoneNumberRemove, role: .destructive) { [weak self] in
                               self?.alertAnswered()
                               self?.removeNumber()
                           },
                           secondaryButton: .init(title: L10n.actionCancel, role: .cancel) { [weak self] in
                               self?.alertAnswered()
                               self?.closeIfUnavailable()
                           }))
        }
    }
    
    func pageClosed(_ outcome: PhoneLinkPresenter.Outcome) {
        state.isConfirming = false
        state.hasPageToContinue = links.hasPageToContinue
        switch outcome {
        case .returned, .cancelled:
            break
        case .failed, .interrupted:
            showAlert(.pageNotOpened, message: L10n.errorUnknown)
        }
    }
    
    // MARK: - Private
    
    private func read() {
        Task { [weak self, number] in
            let isRead = await number.refresh()
            self?.hasReadFailed = !isRead
            self?.updateContent()
        }
    }
    
    /// What is known stays through a reading that failed.
    private func updateContent() {
        let content = PhoneNumberScreenViewState.Content(number.statePublisher.value, hasReadFailed: hasReadFailed)
        guard state.content != content else { return }
        state.content = content
        closeIfUnavailable()
    }
    
    private func closeIfUnavailable() {
        guard state.content == .unavailable, state.bindings.alertInfo == nil, nextAlerts.isEmpty else { return }
        actionsSubject.send(.close)
    }
    
    private func removeNumber() {
        guard !state.isBusy else { return }
        state.isRemoving = true
        change { [number] in await number.remove() }
    }
    
    /// Goes on when the page closes; the service has the server's word after it either way.
    private func change(_ operation: @escaping () async -> Bool) {
        Task { [weak self] in
            let isDone = await operation()
            guard let self else { return }
            state.askedFindable = nil
            state.isRemoving = false
            if !isDone {
                showAlert(.notSaved, message: UntranslatedL10n.screenPhoneNumberSaveFailed)
            }
        }
    }
    
    private func linkChanged(_ link: PhoneLinkState) {
        state.isFinishing = link == .finishing
        state.hasPageToContinue = links.hasPageToContinue
        // The code is on its way again, or has its answer: how it ended before isn't so any more.
        nextAlerts.removeAll(where: Self.saysHowALinkEnded)
        guard case .ended(let end) = link else { return }
        let retry = AlertInfo<PhoneNumberScreenAlertType>.AlertButton(title: L10n.actionTryAgain) { [weak self] in
            self?.alertAnswered()
            self?.links.sendAgain()
        }
        showAlert(.notConfirmed(end), message: end.words, retry: end == .notSent ? retry : nil) { [weak self] in
            // A newer end is still to be said, and its retry needs the code.
            guard let self, !nextAlerts.contains(where: Self.saysHowALinkEnded) else { return }
            links.dismiss()
        }
    }
    
    private static func saysHowALinkEnded(_ alert: AlertInfo<PhoneNumberScreenAlertType>) -> Bool {
        if case .notConfirmed = alert.id { true } else { false }
    }
    
    private func showAlert(_ id: PhoneNumberScreenAlertType, message: String,
                           retry: AlertInfo<PhoneNumberScreenAlertType>.AlertButton? = nil,
                           onDismiss: (() -> Void)? = nil) {
        let dismiss = AlertInfo<PhoneNumberScreenAlertType>.AlertButton(title: retry == nil ? L10n.actionOk : L10n.actionCancel, role: retry == nil ? nil : .cancel) { [weak self] in
            onDismiss?()
            self?.alertAnswered()
            self?.closeIfUnavailable()
        }
        show(AlertInfo(id: id, title: L10n.commonError, message: message,
                       primaryButton: retry ?? dismiss, secondaryButton: retry == nil ? nil : dismiss))
    }
    
    private func show(_ alert: AlertInfo<PhoneNumberScreenAlertType>) {
        if alertClosing == nil, state.bindings.alertInfo == nil {
            state.bindings.alertInfo = alert
        } else {
            nextAlerts.append(alert)
        }
    }
    
    /// SwiftUI drops an alert set while the one before is up or still closing, and then every one after it. Without a network the answer
    /// to a tap on its button comes sooner than that.
    private func alertAnswered() {
        state.bindings.alertInfo = nil
        alertClosing?.cancel()
        alertClosing = Task { [weak self] in
            try? await Task.sleep(for: SpiralNoticeScreenViewModel.alertClosingTime)
            guard !Task.isCancelled, let self else { return }
            alertClosing = nil
            if !nextAlerts.isEmpty {
                state.bindings.alertInfo = nextAlerts.removeFirst()
            }
        }
    }
}

private extension PhoneNumberScreenViewState.Content {
    init(_ number: OwnPhoneNumberState, hasReadFailed: Bool) {
        self = switch number {
        case .unavailable: .unavailable
        case .missing: .missing
        case .added(let number?, _): .added(number)
        // Only that there is one is kept between two launches.
        case .unknown, .added(nil, _): hasReadFailed ? .failed : .loading
        }
    }
}
