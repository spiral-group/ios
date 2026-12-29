//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation
@testable import Spiral
import Testing

/// AGENT-PLATFORM (1.0.5 cold start): the upgrade's clean-up of the temporary directories, deleted once the app has started.
struct LaunchTemporaryFilesTests {
    private let directory = URL.temporaryDirectory.appending(path: "LaunchTemporaryFilesTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func write(_ text: String, _ path: String) throws -> URL {
        let url = directory.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test("A leftover leaves its place at once, and a file that takes its name before the deletion stays")
    func aNewFileUnderALeftoversName() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let photo = try write("old", "IMG_0001.jpeg")
        try LaunchTemporaryFiles.setAside(photo, in: directory)
        #expect(!FileManager.default.fileExists(atPath: photo.path(percentEncoded: false)))

        _ = try write("new", "IMG_0001.jpeg")
        await LaunchTemporaryFiles.deleteSetAside(in: directory)

        #expect(try String(contentsOf: photo, encoding: .utf8) == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) == ["IMG_0001.jpeg"])
    }

    @Test("Folders go whole, two leftovers of one name too, and so does what a launch cut short had set aside")
    func everythingSetAsideIsDeleted() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try write("voice", "media/voice-message/1.ogg")
        try LaunchTemporaryFiles.setAside(directory.appending(path: "media"), in: directory)
        // The next upgrade finds that folder still there, and sets it aside with the rest.
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            try LaunchTemporaryFiles.setAside(url, in: directory)
        }
        try LaunchTemporaryFiles.setAside(write("shared", "shared.pdf"), in: directory)
        try LaunchTemporaryFiles.setAside(write("shared again", "shared.pdf"), in: directory)

        await LaunchTemporaryFiles.deleteSetAside(in: directory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)).isEmpty)
    }

    @Test("What isn't there is an error, as a deletion's is")
    func nothingThere() {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(throws: (any Error).self) {
            try LaunchTemporaryFiles.setAside(directory.appending(path: "gone"), in: directory)
        }
    }
}
