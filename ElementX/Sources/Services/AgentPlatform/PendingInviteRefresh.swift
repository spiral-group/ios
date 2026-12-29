//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM: invite links (Brief 0073 / ADR-0008; Brief 0086).
//

import Foundation

/// Asks the public landing endpoint about the remembered invitation and updates `pendingInvite` with its answer:
/// the inviter for a live one, nothing for a dead one, which `deadInvitation` then says (1.0.5). A tapped link and the App Clip's hand-off both end here,
/// so the inviter the start screen and the first session's welcome use is always the server's.
enum PendingInviteRefresh {
    /// A link tapped with no session. Its token is remembered before the server answers, so the start screen and the OAuth URL
    /// have it even if the answer is slow or never comes (a campaign token has no inviter to show anyway).
    ///
    /// What was said of another link goes. What was said of this one stays, and its token rides on nothing, until the server
    /// says otherwise: an invitation is either pending or dead, never both.
    static func remember(_ link: SpiralInviteLink, appSettings: AppSettings) {
        guard appSettings.deadInvitation?.token != link.token else { return }
        appSettings.deadInvitation = nil
        if appSettings.pendingInvite?.token != link.token {
            appSettings.pendingInvite = PendingInvite(token: link.token)
        }
    }
    
    static func refresh(_ link: SpiralInviteLink, resolver: InviteLinkResolverProtocol, appSettings: AppSettings) async {
        let resolution = await resolver.resolve(link)
        // Replaced meanwhile, or used by a sign-in.
        guard [appSettings.pendingInvite?.token, appSettings.deadInvitation?.token].contains(link.token) else { return }
        
        switch resolution {
        case .success(.valid(let inviter)):
            appSettings.pendingInvite = PendingInvite(token: link.token,
                                                      inviterDisplayName: inviter?.displayName,
                                                      inviterUserID: inviter?.mxid)
            appSettings.deadInvitation = nil
        case .success(.expired):
            drop(link, for: .expired, appSettings: appSettings)
        case .success(.exhausted):
            drop(link, for: .usedUp, appSettings: appSettings)
        case .success(.invalid):
            drop(link, for: .unknown, appSettings: appSettings)
        case .failure:
            break // Could not check; keep it, identity-login decides.
        }
    }
    
    /// Dead link: no banner, no token on the OAuth URL, and the start screen says why.
    private static func drop(_ link: SpiralInviteLink, for reason: DeadInvitation.Reason, appSettings: AppSettings) {
        appSettings.deadInvitation = DeadInvitation(token: link.token, reason: reason)
        appSettings.pendingInvite = nil
    }
}
