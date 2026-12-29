//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (Brief 0066, ADR-0007 § 5.12): does this app read what the
// packer wrote?
//
// AGENT-PLATFORM (1.0.5, `fix/1.0.5-post-reader-in-rust`): the reader is Rust's
// (`spiralPostOpen`), and which manifest runs is Rust's verdict
// (`spiralPostMountVerdict`), as on Android. These tests hold the app to them:
// the TypeScript packer's real artifacts open, the refusals stay refusals, and
// every verdict reaches the app's own outcome. The vectors themselves are the
// posts crate's (`crates/spiral-app-artifact/tests`); this is the app's side.
//

import CryptoKit
import Foundation
import MatrixRustSDK
@testable import Spiral
import SpiralAppTestArtifacts
import Testing

struct SpiralAppContainerTests {
    // MARK: - Against the real packer

    #if DEBUG
    @Test
    func everyShippedArtifactOpens() throws {
        let shipped: [(String, SpiralAppTestArtifacts.PackedArtifact?)] = [
            ("counter", SpiralAppTestArtifacts.counter),
            ("conformance", SpiralAppTestArtifacts.conformance),
            ("probe", SpiralAppTestArtifacts.probe)
        ]

        for (name, artifact) in shipped {
            let packed = try #require(artifact, "\(name) is not in the bundle")
            let opened = try SpiralAppArtifact.open(packed: packed.bytes, claimedDigest: packed.digest).get()

            #expect(opened.manifest.appId == name)
            #expect(opened.manifest.entry == "app.jsx")
            #expect(!opened.source.isEmpty)
            #expect(opened.digest == packed.digest)
        }
    }

    @Test
    func theDigestBesideEachArtifactIsTheDigestOfItsBytes() throws {
        // The packer writes the digest; this recomputes it. If they ever
        // disagree the mount refuses, which is right — but silently, so the
        // disagreement is worth catching here instead.
        let artifact = try #require(SpiralAppTestArtifacts.conformance)
        let actual = SHA256.hash(data: artifact.bytes).map { String(format: "%02x", $0) }.joined()

        #expect(actual == artifact.digest)
        #expect(spiralPostDigest(packed: artifact.bytes) == artifact.digest)
    }

    @Test
    func aShippedArtifactMountsWithWhatItAsks() throws {
        let packed = try #require(SpiralAppTestArtifacts.counter)
        let artifact = try SpiralAppArtifact.open(packed: packed.bytes, claimedDigest: packed.digest.uppercased()).get()

        #expect(artifact.manifest.appId == "counter")
        guard case .mount(_, let runtime) = artifact.mountVerdict(.event("1")) else {
            Issue.record("the counter doesn't mount")
            return
        }
        #expect(runtime == "1")
    }

    /// The probe asks for the spike channel, which no post is granted: Rust refuses the whole mount.
    @Test
    func theProbesSpikeChannelIsRefusedByProduction() throws {
        let probe = try #require(SpiralAppTestArtifacts.probe)
        let artifact = try SpiralAppArtifact.open(packed: probe.bytes, claimedDigest: probe.digest).get()

        #expect(artifact.mountVerdict(.event("1")) == .refused(reason: .notGranted))
    }
    #endif

    // MARK: - Refusing what it should refuse

    private static func packed(manifest: String, entry: String = "app.jsx", source: String) -> Data {
        var bytes = Data("SPIRALv1\n".utf8)
        bytes.append(Data("manifest.json\n\(manifest.utf8.count)\n".utf8))
        bytes.append(Data(manifest.utf8))
        bytes.append(Data("\(entry)\n\(source.utf8.count)\n".utf8))
        bytes.append(Data(source.utf8))
        return bytes
    }

    private static let validManifest = #"""
    {"app_id":"t","runtime":"1","entry":"app.jsx","aspect":"4:3","state_channel":"matrix","capabilities":["state.shared.read"],"limits":{"max_state_bytes":16384}}
    """#

    /// What opening these bytes under their own digest answers.
    private static func opening(_ bytes: Data) -> Result<SpiralAppArtifact, SpiralArtifactRefusal> {
        SpiralAppArtifact.open(packed: bytes, claimedDigest: spiralPostDigest(packed: bytes))
    }

    private static func refusal(_ bytes: Data) -> SpiralArtifactRefusal? {
        if case .failure(let refusal) = opening(bytes) { refusal } else { nil }
    }

    /// Bytes that aren't the ones the post names are refused before anything reads them, however readable they are.
    @Test
    func aDigestMismatchIsRefused() {
        let bytes = Self.packed(manifest: Self.validManifest, source: "x")
        let other = Self.packed(manifest: Self.validManifest, source: "y")

        guard case .failure(.DigestMismatch) = SpiralAppArtifact.open(packed: bytes, claimedDigest: spiralPostDigest(packed: other)) else {
            Issue.record("another post's digest opened these bytes")
            return
        }
        #expect(Self.refusal(bytes) == nil, "the same bytes under their own digest open")
    }

    @Test
    func somethingThatIsNotAContainerSaysSo() {
        #expect(Self.refusal(Data("PK\u{03}\u{04}".utf8)) == .NotAContainer(reason: .wrongMagic))
        #expect(Self.refusal(Data()) == .NotAContainer(reason: .wrongMagic))
    }

    @Test
    func aByteCountLongerThanTheContainerIsRefused() {
        var bytes = Data("SPIRALv1\n".utf8)
        bytes.append(Data("manifest.json\n999\n{}".utf8))

        #expect(Self.refusal(bytes) == .NotAContainer(reason: .truncated))
    }

    @Test
    func bytesAfterTheLastEntryAreRefused() {
        // A digest cannot catch a writer that appends: both sides agree on
        // the hash of the whole thing and disagree about its contents.
        var bytes = Self.packed(manifest: Self.validManifest, source: "x")
        bytes.append(0x41)

        #expect(Self.refusal(bytes) == .NotAContainer(reason: .trailingBytes))
    }

    @Test
    func anEntryTheManifestDoesNotNameIsRefused() {
        let bytes = Self.packed(manifest: Self.validManifest, entry: "other.jsx", source: "x")
        #expect(Self.refusal(bytes) == .NotAContainer(reason: .entryNotNamed))
    }

    @Test
    func aManifestWithoutAnEntryIsUnreadable() {
        let bytes = Self.packed(manifest: #"{"app_id":"t","runtime":"1","capabilities":[]}"#, source: "x")
        #expect(Self.refusal(bytes) == .ManifestUnreadable)
    }

    @Test
    func aSourceContainingTheFormatsOwnSyntaxSurvives() throws {
        // A generated app can contain anything, including something shaped
        // like an entry header. Byte counts are what makes that safe; a
        // reader that scanned for names would be fooled by exactly this.
        let trap = "const t = \"app.jsx\\n999\\n\";\nexport default () => t;"
        let artifact = try Self.opening(Self.packed(manifest: Self.validManifest, source: trap)).get()

        #expect(String(data: artifact.source, encoding: .utf8) == trap)
    }

    // MARK: - The verdict

    /// Opened as a reader would: these exact manifest fields, packed and opened under their own digest.
    private static func artifact(_ fields: [String: Any]) throws -> SpiralAppArtifact {
        var object = fields
        object["entry"] = "app.jsx"
        let json = try #require(String(data: JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), encoding: .utf8))
        return try Self.opening(Self.packed(manifest: json, source: "export default () => null;")).get()
    }

    @Test
    func whatTheManifestAsksForIsGrantedWhole() throws {
        let artifact = try Self.artifact(["app_id": "t", "runtime": "1.3", "capabilities": ["state.shared.read", "time.read"]])
        #expect(artifact.mountVerdict(.event("1.3")) == .mount(granted: [.stateSharedRead, .timeRead], runtime: "1.3"))
    }

    @Test
    func askingForMoreThanTheNineRefusesTheWholeMount() throws {
        // Not the intersection: an app written against a capability it will
        // not get runs half-working, which is harder to diagnose than one
        // that did not start — especially in a frame whose console reaches
        // nothing.
        let artifact = try Self.artifact(["app_id": "t", "runtime": "1", "capabilities": ["state.shared.read", "chat.message.send"]])
        #expect(artifact.mountVerdict(.event("1")) == .refused(reason: .notGranted))
    }

    @Test
    func aManifestMissingWhatAPostMustHaveIsRefused() throws {
        #expect(try Self.artifact(["runtime": "1", "capabilities": [String]()]).mountVerdict(.event("1"))
            == .refused(reason: .noAppId))
        #expect(try Self.artifact(["app_id": "t", "capabilities": [String]()]).mountVerdict(.event("1"))
            == .refused(reason: .noRuntime))
        #expect(try Self.artifact(["app_id": "t", "runtime": "1"]).mountVerdict(.event("1"))
            == .refused(reason: .noCapabilities))
    }

    /// Decision 96, forward tolerance: a post for a newer runtime asks for an update, whatever else its manifest
    /// leaves out. Swift's reader refused this one at `unpack` as unreadable.
    @Test
    func aNewerRuntimeWithoutCapabilitiesAsksForAnUpdate() throws {
        let artifact = try Self.artifact(["app_id": "t", "runtime": "9"])

        #expect(artifact.manifest.capabilities == nil, "opened, though the manifest names no capabilities")
        #expect(artifact.mountVerdict(.event("1")) == .needsNewerApp)
        #expect(artifact.mountVerdict(.event("9")) == .needsNewerApp, "the event's runtime first")
    }

    @Test
    func anEventForANewerRuntimeAsksForAnUpdateWhateverItsManifestSays() throws {
        let artifact = try Self.artifact(["app_id": "t", "runtime": "1", "capabilities": [String]()])
        #expect(artifact.mountVerdict(.event("2")) == .needsNewerApp)
    }

    /// A preview has no event: its manifest stands for one.
    @Test
    func aPreviewIsJudgedByItsManifestAlone() throws {
        #expect(try Self.artifact(["app_id": "t", "runtime": "1", "capabilities": [String]()]).mountVerdict(.preview)
            == .mount(granted: [], runtime: "1"))
        #expect(try Self.artifact(["app_id": "t", "runtime": "9", "capabilities": [String]()]).mountVerdict(.preview) == .needsNewerApp)
        #expect(try Self.artifact(["app_id": "t", "capabilities": [String]()]).mountVerdict(.preview) == .refused(reason: .noRuntime))
    }

    // MARK: - Packing

    /// The one property the packer exists for: given the manifest text and
    /// the source a shipped artifact carries, it produces that artifact's
    /// bytes — and so its digest — exactly. The fixtures were packed by the
    /// TypeScript packer; Rust's reproduces them.
    #if DEBUG
    @Test
    func packingAShippedArtifactsContentsReproducesItsBytesAndDigest() throws {
        for (name, packed) in [("counter", SpiralAppTestArtifacts.counter),
                               ("conformance", SpiralAppTestArtifacts.conformance)] {
            let packed = try #require(packed, "\(name) is not in the bundle")
            let artifact = try SpiralAppArtifact.open(packed: packed.bytes, claimedDigest: packed.digest).get()

            let repacked = try spiralPostPack(manifestJson: artifact.manifest.json, entry: artifact.manifest.entry, source: artifact.source)

            #expect(repacked == packed.bytes, "\(name): bytes differ from the shipped artifact")
            #expect(spiralPostDigest(packed: repacked) == packed.digest, "\(name): digest differs")
        }
    }
    #endif
}
