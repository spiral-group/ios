//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
@testable import LiveKit
import LiveKitWebRTC
@testable import Spiral
import Testing

// AGENT-PLATFORM (1.0.5): a key rotation on LiveKit's own key provider, with WebRTC's own cryptor over the transport's
// key ring. The data cryptor stands in for the media one, which needs a live track: both read the ring by the index
// each message carries.

struct LiveKitCallTransportKeysTests {
    /// Left on, LiveKit turns our camera off as the app goes to the background, with the floating window up too. When it goes off
    /// there is ours to say (`NativeCallVisibility`).
    @Test @MainActor
    func theCameraOutsideTheAppIsOursToPause() {
        #expect(!LiveKitCallTransport.roomOptions(encryption: nil).suspendLocalVideoTracksInBackground)
    }

    private let alice = "@alice:matrix.org:DEVICE"
    private let oldKey = Data(repeating: 1, count: 16)
    private let newKey = Data(repeating: 2, count: 16)

    /// The new key is installed everywhere first and our senders move to it later. What they sent in between, and what is
    /// still on the way after the switch, decrypts with the old one: no gap.
    @Test
    func aRotationKeepsTheOldKeyUntilAndAfterTheSwitch() throws {
        let sender = LiveKitCallTransport(encryptMedia: true)
        let receiver = LiveKitCallTransport(encryptMedia: true)
        for transport in [sender, receiver] {
            transport.setEncryptionKey(oldKey, index: 4, identity: alice)
        }
        sender.setSenderKeyIndex(4)

        let before = try encrypt("before", from: sender)
        #expect(before.keyIndex == 4)

        for transport in [sender, receiver] {
            transport.setEncryptionKey(newKey, index: 5, identity: alice)
        }
        let between = try encrypt("between", from: sender)
        #expect(between.keyIndex == 4, "installing the new key moves nobody")
        #expect(try decrypt(between, on: receiver) == "between")

        sender.setSenderKeyIndex(5)
        let after = try encrypt("after", from: sender)
        #expect(after.keyIndex == 5)
        #expect(try decrypt(after, on: receiver) == "after")
        #expect(try decrypt(before, on: receiver) == "before", "a late one still decrypts")
    }

    // MARK: - Private

    private func cryptor(_ transport: LiveKitCallTransport) throws -> LKRTCDataPacketCryptor {
        let provider = try #require(transport.keyProvider)
        return try #require(LKRTCDataPacketCryptor(algorithm: .aesGcm, keyProvider: provider.rtcKeyProvider))
    }

    private func encrypt(_ text: String, from transport: LiveKitCallTransport) throws -> LKRTCEncryptedPacket {
        let index = try #require(transport.keyProvider).getCurrentKeyIndex()
        return try #require(cryptor(transport).encrypt(alice, keyIndex: UInt32(index), data: Data(text.utf8)))
    }

    private func decrypt(_ packet: LKRTCEncryptedPacket, on transport: LiveKitCallTransport) throws -> String? {
        try cryptor(transport).decrypt(alice, encryptedPacket: packet).flatMap { String(data: $0, encoding: .utf8) }
    }
}
