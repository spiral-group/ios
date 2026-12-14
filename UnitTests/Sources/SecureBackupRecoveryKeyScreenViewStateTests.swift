//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import Spiral
import Testing

@MainActor
struct SecureBackupRecoveryKeyScreenViewStateTests {
    @Test
    func settingUpShowsTheKeyToSave() {
        let state = makeState(mode: .setupRecovery, recoveryKey: "key")
        
        // AGENT-PLATFORM (Brief 0083, decision 314): Spiral's copy.
        #expect(state.title == UntranslatedL10n.screenRecoveryKeySaveTitleSpiral)
        #expect(state.subtitle == UntranslatedL10n.screenRecoveryKeySaveDescriptionSpiral)
        #expect(state.recoveryKeySubtitle == UntranslatedL10n.screenRecoveryKeySaveKeyDescriptionSpiral)
    }
    
    @Test
    func settingUpIntroducesTheKeyUntilThereIsOne() {
        let state = makeState(mode: .setupRecovery)
        
        // AGENT-PLATFORM (Brief 0083, decision 314): Spiral's copy, while the key is still being made.
        #expect(state.title == UntranslatedL10n.screenRecoveryKeySetupTitleSpiral)
        #expect(state.subtitle == UntranslatedL10n.screenRecoveryKeySetupDescriptionSpiral)
        #expect(state.recoveryKeySubtitle == UntranslatedL10n.screenRecoveryKeySetupGenerateKeyDescriptionSpiral)
    }
    
    @Test
    func changingShowsTheKeyToSave() {
        let state = makeState(mode: .changeRecovery, recoveryKey: "key")
        
        // AGENT-PLATFORM (Brief 0083, decision 314): Spiral's copy.
        #expect(state.title == UntranslatedL10n.screenRecoveryKeySaveTitleSpiral)
        #expect(state.subtitle == UntranslatedL10n.screenRecoveryKeySaveDescriptionSpiral)
        #expect(state.recoveryKeySubtitle == UntranslatedL10n.screenRecoveryKeySaveKeyDescriptionSpiral)
    }
    
    @Test
    func changingIntroducesTheKeyUntilThereIsOne() {
        let state = makeState(mode: .changeRecovery)
        
        // AGENT-PLATFORM (Brief 0083, decision 314): Spiral's copy, while the key is still being made.
        #expect(state.title == UntranslatedL10n.screenRecoveryKeyChangeTitleSpiral)
        #expect(state.subtitle == UntranslatedL10n.screenRecoveryKeyChangeDescriptionSpiral)
        #expect(state.recoveryKeySubtitle == UntranslatedL10n.screenRecoveryKeyChangeGenerateKeyDescriptionSpiral)
    }
    
    @Test
    func fixingAsksForTheExistingKey() {
        let state = makeState(mode: .fixRecovery)
        
        // AGENT-PLATFORM (Brief 0083, decision 314): Spiral's copy.
        #expect(state.title == UntranslatedL10n.screenRecoveryKeyConfirmTitleSpiral)
        #expect(state.subtitle == UntranslatedL10n.screenRecoveryKeyConfirmDescriptionSpiral)
        #expect(state.recoveryKeySubtitle == UntranslatedL10n.screenRecoveryKeyConfirmKeyDescriptionSpiral)
    }
    
    @Test
    func checkingAsksForTheExistingKey() {
        let state = makeState(mode: .checkRecovery)
        
        #expect(state.title == L10n.screenRecoveryKeyCheckTitle)
        #expect(state.subtitle == L10n.screenRecoveryKeyCheckSubtitle)
        #expect(state.recoveryKeySubtitle == nil)
    }
    
    @Test
    func completingACheckHasItsOwnTitle() {
        var state = makeState(mode: .checkRecovery)
        state.isCompleted = true
        
        #expect(state.title == L10n.screenRecoveryKeyCheckSuccessTitle)
        #expect(state.subtitle == L10n.screenCustomRecoveryKeySuccessSubtitle)
    }
    
    @Test
    func unknownModeShowsAnError() {
        let state = makeState(mode: .unknown)
        
        // AGENT-PLATFORM (1.0.2, decision 314): Spiral says what it couldn't do, with Retry under it.
        #expect(state.title == UntranslatedL10n.screenRecoveryKeyUnknownTitleSpiral)
        #expect(state.subtitle == UntranslatedL10n.screenRecoveryKeyUnknownDescriptionSpiral)
        #expect(state.recoveryKeySubtitle == nil)
    }
    
    @Test("Completing a change of the recovery key says that the new key is active")
    func completingAChange() {
        var state = makeState(mode: .changeRecovery, recoveryKey: "key")
        #expect(state.icon == \.keySolid)
        
        state.isCompleted = true
        
        #expect(state.title == L10n.screenRecoveryKeySuccessTitle)
        #expect(state.subtitle == L10n.screenCustomRecoveryKeySuccessSubtitle)
        #expect(state.completionNotice == nil)
        #expect(state.icon == \.checkCircleSolid)
    }
    
    @Test("Completing the set up says that the backup is ready and where to change the key")
    func completingTheSetUp() {
        var state = makeState(mode: .setupRecovery, recoveryKey: "key")
        #expect(state.completionNotice == nil)
        
        state.isCompleted = true
        
        #expect(state.title == L10n.screenCustomRecoveryKeySuccessTitle)
        #expect(state.subtitle == L10n.screenCustomRecoveryKeySuccessSubtitle)
        // AGENT-PLATFORM (1.0.4): Spiral shows no notice; upstream's names Element's Settings path.
        #expect(state.completionNotice == nil)
        #expect(state.icon == \.checkCircleSolid)
    }
    
    @Test(arguments: [SecureBackupRecoveryKeyScreenViewMode.fixRecovery, .checkRecovery, .unknown])
    func completingElsewhereHasNoNotice(mode: SecureBackupRecoveryKeyScreenViewMode) {
        var state = makeState(mode: mode)
        state.isCompleted = true
        
        #expect(state.completionNotice == nil)
    }
    
    // MARK: - Helpers
    
    private func makeState(mode: SecureBackupRecoveryKeyScreenViewMode, recoveryKey: String? = nil) -> SecureBackupRecoveryKeyScreenViewState {
        var state = SecureBackupRecoveryKeyScreenViewState(isModallyPresented: false,
                                                           mode: mode,
                                                           presentationContext: .standard,
                                                           bindings: .init())
        state.recoveryKey = recoveryKey
        return state
    }
}
