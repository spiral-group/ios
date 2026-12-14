//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Compound
import SwiftUI

struct RoomCallControlsToolbar: ToolbarContent {
    let viewState: RoomScreenViewState
    let onCallTap: (_ isVoiceCall: Bool) -> Void
    
    // AGENT-PLATFORM (operator 2026-12-12, replacing decision 344 in 1:1 chats): a 1:1 chat has a voice and a video
    // button side by side in one capsule, and one tap starts that call. A group keeps one quiet call button whose menu
    // asks which call, so a stray tap can't ring everyone. A call on in the room is Join, in their place.
    var body: some ToolbarContent {
        if viewState.hasOngoingCall {
            ToolbarItem(placement: .primaryAction) {
                JoinCallButton(isVoiceCall: viewState.activeRoomCallIntent == .audio) {
                    onCallTap(viewState.activeRoomCallIntent == .audio)
                }
                .accessibilityIdentifier(A11yIdentifiers.roomScreen.joinCall)
                .disabled(!viewState.canJoinCall)
            }
        } else if viewState.isDM {
            // On iOS 26+ two items of one group share the bar's glass capsule; before it, the pair draws its own.
            ToolbarItemGroup(placement: .primaryAction) {
                if #available(iOS 26, *) {
                    voiceCallButton
                    videoCallButton
                } else {
                    PreGlassCallPair { voiceCallButton } video: { videoCallButton }
                }
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                groupCallMenu
            }
        }
    }
    
    private var voiceCallButton: some View {
        Button {
            onCallTap(true)
        } label: {
            callButtonLabel(\.voiceCall)
        }
        .accessibilityLabel(L10n.actionVoiceCall)
        // AGENT-PLATFORM (operator 2026-12-12): a long press at the accessibility text sizes shows it large, as a
        // system bar item does; before iOS 26 the pair is a custom view, which gets nothing on its own.
        .accessibilityShowsLargeContentViewer {
            Label(L10n.actionVoiceCall, icon: \.voiceCall)
        }
        .accessibilityIdentifier(A11yIdentifiers.roomScreen.startVoiceCall)
        .disabled(!viewState.canJoinCall)
    }
    
    private var videoCallButton: some View {
        Button {
            onCallTap(false)
        } label: {
            callButtonLabel(\.videoCall)
        }
        .accessibilityLabel(L10n.actionVideoCall)
        // AGENT-PLATFORM (operator 2026-12-12): a long press at the accessibility text sizes shows it large, as a
        // system bar item does; before iOS 26 the pair is a custom view, which gets nothing on its own.
        .accessibilityShowsLargeContentViewer {
            Label(L10n.actionVideoCall, icon: \.videoCall)
        }
        .accessibilityIdentifier(A11yIdentifiers.roomScreen.startVideoCall)
        .disabled(!viewState.canJoinCall)
    }
    
    /// Before iOS 26 the label itself is the half's 44 pt target; on iOS 26+ the bar sizes its glass items.
    @ViewBuilder
    private func callButtonLabel(_ icon: KeyPath<CompoundIcons, Image>) -> some View {
        if #available(iOS 26, *) {
            CompoundIcon(icon)
        } else {
            CompoundIcon(icon)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
    }
    
    private var groupCallMenu: some View {
        Menu {
            // AGENT-PLATFORM (Brief 0063): native group voice call button.
            if viewState.canStartGroupVoiceCall {
                Button {
                    onCallTap(true)
                } label: {
                    Label(L10n.actionVoiceCall, icon: \.voiceCallSolid)
                }
                .accessibilityIdentifier(A11yIdentifiers.roomScreen.startVoiceCall)
            }
            
            Button {
                onCallTap(false)
            } label: {
                Label(L10n.actionVideoCall, icon: \.videoCallSolid)
            }
            .accessibilityIdentifier(A11yIdentifiers.roomScreen.startVideoCall)
        } label: {
            CompoundIcon(\.voiceCall)
        }
        .accessibilityLabel(L10n.a11yStartCall)
        .disabled(!viewState.canJoinCall)
    }
}

/// AGENT-PLATFORM (operator 2026-12-12): the 1:1 chat's voice and video buttons as one pill before iOS 26, where the
/// bar has no glass to group them. Each half keeps a 44 pt target; the pill is drawn 36 pt tall inside the bar.
private struct PreGlassCallPair<Voice: View, Video: View>: View {
    @ViewBuilder let voice: Voice
    @ViewBuilder let video: Video
    
    var body: some View {
        HStack(spacing: 0) {
            voice
            video
        }
        .background {
            Capsule()
                .fill(.compound.bgSubtleSecondary)
                .frame(height: 36)
        }
    }
}

// MARK: - Previews

// AGENT-PLATFORM (operator 2026-12-12): its states are recorded, the 1:1 pair and the group menu alike.
struct RoomCallControlsToolbar_Previews: PreviewProvider, TestablePreview, SpiralGatedPreview {
    static var previews: some View {
        VStack(spacing: 0) {
            ElementNavigationStack {
                Color.clear.toolbar { RoomCallControlsToolbar(viewState: .mock(hasOngoingCall: true)) { _ in } }
            }
            ElementNavigationStack {
                Color.clear.toolbar { RoomCallControlsToolbar(viewState: .mock(hasOngoingCall: false, isDM: true)) { _ in } }
            }
            
            ElementNavigationStack {
                Color.clear.toolbar { RoomCallControlsToolbar(viewState: .mock(hasOngoingCall: false)) { _ in } }
            }
            ElementNavigationStack { // AGENT-PLATFORM (Brief 0063)
                Color.clear.toolbar { RoomCallControlsToolbar(viewState: .mock(hasOngoingCall: false, canStartGroupVoiceCall: true)) { _ in } }
            }
            ElementNavigationStack { // AGENT-PLATFORM (operator 2026-12-12): a 1:1 chat's pair, disabled.
                Color.clear.toolbar { RoomCallControlsToolbar(viewState: .mock(hasOngoingCall: false, isDM: true, canJoinCall: false)) { _ in } }
            }
            ElementNavigationStack {
                Color.clear.toolbar { RoomCallControlsToolbar(viewState: .mock(hasOngoingCall: false, canJoinCall: false)) { _ in } }
            }
            ElementNavigationStack {
                Color.clear.toolbar { RoomCallControlsToolbar(viewState: .mock(hasOngoingCall: true, activeRoomCallIntent: .audio)) { _ in } }
            }
        }
        .previewDisplayName("All states")
    }
}

private extension RoomScreenViewState {
    // AGENT-PLATFORM (Brief 0063): `canStartGroupVoiceCall` knob added to the preview mock.
    static func mock(hasOngoingCall: Bool,
                     isDM: Bool = false,
                     canJoinCall: Bool = true,
                     activeRoomCallIntent: CallIntent? = nil,
                     canStartGroupVoiceCall: Bool = false) -> RoomScreenViewState {
        var state = RoomScreenViewState(roomAvatar: .room(id: "mock", name: "Mock Room", avatarURL: nil),
                                        canJoinCall: canJoinCall,
                                        hasOngoingCall: hasOngoingCall,
                                        activeRoomCallIntent: activeRoomCallIntent,
                                        isDM: isDM,
                                        hasSuccessor: false)
        state.canStartGroupVoiceCall = canStartGroupVoiceCall
        return state
    }
}
