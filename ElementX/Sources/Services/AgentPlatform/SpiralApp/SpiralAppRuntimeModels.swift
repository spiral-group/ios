//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007): the small value types the
// Interactive Post runtime passes around. Deliberately separate from the
// scheme handler and the pool so those two files stay about one thing each.
//

import Foundation
import MatrixRustSDK

/// What a mount verdict reads as the post's runtime (`SpiralAppArtifact.mountVerdict`).
// AGENT-PLATFORM (1.0.5, `fix/1.0.5-post-reader-in-rust`): explicit, so a fetched post can't be judged as a preview.
nonisolated enum SpiralAppJudged: Equatable {
    /// A post someone sent: its event's `runtime`, as the timeline read it.
    case event(String)
    /// A post this phone packed to look at (a draft, a template): no event, so the manifest's runtime stands for it.
    case preview
}

/// An immutable artifact: a manifest and the module a model wrote, addressed
/// by the SHA-256 of the packed bytes.
///
/// The digest is not decoration. Nothing is served to a WebView until the
/// bytes hash to the value the Matrix event claimed, so a compromised media
/// repository cannot swap the code out from under an approved post.
///
/// AGENT-PLATFORM (1.0.5, `fix/1.0.5-post-reader-in-rust`): opened by Rust (`spiralPostOpen`: the size, the digest,
/// only then the container and its manifest), as on Android. Which manifest runs, with what, is Rust's mount verdict
/// (`mountVerdict`); nothing here reads the manifest's fields for a rule.
nonisolated struct SpiralAppArtifact: Equatable {
    /// Lowercase hex SHA-256 of the packed container, as it appears in the event.
    let digest: String
    /// What the artifact declares about itself, as Rust read it. Which of its fields a post must have is the verdict's.
    let manifest: SpiralPostManifest
    /// The entry module, UTF-8.
    let source: Data
    /// Whether the module is compiled already, so the frame need not load
    /// the compiler. Not trust: the frame checks its imports all the same.
    let isCompiled: Bool

    init(_ artifact: SpiralPostArtifact) {
        digest = artifact.digest
        manifest = artifact.manifest
        source = artifact.source
        isCompiled = artifact.isCompiled
    }

    /// Open packed bytes under a claimed digest: Rust's `spiralPostOpen`. Digest first, parse second, so unverified
    /// bytes never reach a reader. Every refusal is final: the same bytes are refused the same way every time.
    static func open(packed: Data, claimedDigest: String) -> Result<SpiralAppArtifact, SpiralArtifactRefusal> {
        do {
            return try .success(SpiralAppArtifact(spiralPostOpen(packed: packed, claimedSha256: claimedDigest)))
        } catch let refusal as SpiralArtifactRefusal {
            MXLog.error("[SpiralApp] an artifact claiming \(claimedDigest) was refused: \(refusal)")
            return .failure(refusal)
        } catch {
            // A Rust panic, not a refusal: the bytes said nothing.
            MXLog.error("[SpiralApp] Rust failed to open an artifact: \(error)")
            return .failure(.ManifestUnreadable)
        }
    }

    /// Packed by Rust (`spiralPostPack`) under its own digest and opened: for a post this phone makes itself to look
    /// at (the layout lab, previews, benches), never for what a reader receives. Nil when Rust packs nothing.
    static func packedHere(manifestJSON: String, entry: String = "app.jsx", source: String) -> (packed: Data, artifact: SpiralAppArtifact)? {
        guard let packed = try? spiralPostPack(manifestJson: manifestJSON, entry: entry, source: Data(source.utf8)),
              case .success(let artifact) = open(packed: packed, claimedDigest: spiralPostDigest(packed: packed)) else {
            return nil
        }
        return (packed, artifact)
    }

    /// Whether this build runs it, and with what: Rust's one rule for the event's runtime, the manifest's runtime,
    /// its `app_id`, its capabilities and the grant (`spiralPostMountVerdict`). A fetched post is judged by its
    /// event's runtime; a preview has no event, and its manifest stands for one (Rust's pack wrote the post's runtime
    /// from it). No default: a caller says which it is.
    func mountVerdict(_ judged: SpiralAppJudged) -> SpiralPostMountVerdict {
        let eventRuntime = switch judged {
        case .event(let runtime): runtime
        case .preview: manifest.runtime ?? ""
        }
        return spiralPostMountVerdict(eventRuntime: eventRuntime, manifest: manifest)
    }

    /// The generation thread the post came from, when its manifest names one (inside the digest).
    var origin: SpiralAppOrigin? {
        manifest.origin.map { SpiralAppOrigin(roomID: $0.roomId, threadRootEventID: $0.threadRoot) }
    }

    /// Host component of the artifact's origin.
    ///
    /// A distinct host per digest gives each app a distinct origin, which is
    /// defence in depth on top of the sandboxed frame's opaque origin: even
    /// if a future change accidentally granted `allow-same-origin`, two apps
    /// would still not share one.
    var originHost: String {
        "a-\(digest)"
    }
}

/// One app instance being mounted into a pooled web view.
nonisolated struct SpiralAppMount: Equatable {
    /// Identifies the post this instance belongs to; the Matrix event id in
    /// production, a synthetic value in the spike.
    let instanceID: String
    let artifact: SpiralAppArtifact
    /// AGENT-PLATFORM (1.0.5): the wire names of what Rust's verdict granted (`spiralPostCapabilityName`); a test
    /// harness may add its own channel (`spike.report`), which no post is ever granted.
    let capabilities: [String]
    /// The runtime the frame is told it runs on: the verdict's (the manifest's, a blank one read as `1`).
    let runtime: String
    /// Whose phone this is. Handed to the app at mount rather than through a
    /// round trip, because it needs it in render to find its own namespace
    /// under `by.<viewerID>` (owned paths). The spike and the harness pass
    /// a placeholder; a post passes the session's user.
    var viewerID = "@spike:local"
    /// The language the app is shown in, as a primary subtag — "uk", "ru",
    /// "en". Handed over at mount like the viewer, so a post can speak it
    /// from the first frame: a catalogue template is read by a whole room,
    /// each member in their own app language (§ 5.60).
    var language = SpiralAppMount.appLanguage
    /// AGENT-PLATFORM (1.0.4, shell `fix/1.0.4-shell-post-title`): the post's title, which the shell sets as its
    /// page's title, so a screen reader names the post rather than the shell. Nil for none.
    var title: String?

    /// The most of a title the mount carries, in Unicode code points: the shell's own cap (and Android's), counted
    /// so a surrogate pair is never split.
    static let maxTitleCodePoints = 200

    /// The title as the mount request carries it: at most `maxTitleCodePoints`; nil for none or an empty one, so the
    /// request leaves the key out rather than send an empty title.
    var cappedTitle: String? {
        guard let title, !title.isEmpty else { return nil }
        return String(String.UnicodeScalarView(title.unicodeScalars.prefix(Self.maxTitleCodePoints)))
    }

    /// The first of the app's own languages, reduced to its primary subtag.
    static var appLanguage: String {
        let preferred = Bundle.overrideLocalizations?.first ?? Bundle.app.preferredLocalizations.first ?? "en"
        return preferred.split(separator: "-").first.map { $0.lowercased() } ?? "en"
    }

    /// URL of the document the scheme handler synthesises for this artifact.
    var documentURL: URL {
        // Force-unwrap is safe: the components are a fixed scheme and a
        // hex digest, so this cannot fail to parse.
        URL(string: "\(SpiralAppScheme.scheme)://\(artifact.originHost)/index.html")!
    }
}

nonisolated enum SpiralAppScheme {
    /// Custom scheme so WebKit routes every load through our handler. It must
    /// not be `http`/`https`: those are reserved and cannot be intercepted.
    static let scheme = "spiral-app"

    /// Origin host of the trusted shell. Distinct from every artifact host.
    static let shellHost = "shell"

    static var shellDocumentURL: URL {
        URL(string: "\(scheme)://\(shellHost)/index.html")!
    }
}
