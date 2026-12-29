//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//

import Foundation

/// AGENT-PLATFORM (1.0.5 cold start): what an upgrade's clean-up finds in the temporary directories is only moved aside in the
/// launch, a rename each, and deleted from `AppCoordinator.start()` on, off the main thread. Moved rather than left in place
/// until then: a shared file, a picked photo or a voice message may take a leftover's name meanwhile, and must not be deleted
/// for it.
nonisolated enum LaunchTemporaryFiles {
    private static let folderPrefix = "cleaned-up-"

    /// Gone from its place at once, as when it was deleted there.
    static func setAside(_ url: URL, in directory: URL = .temporaryDirectory) throws {
        let folder = directory.appending(path: folderPrefix + UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: folder.appending(path: url.lastPathComponent))
        } catch {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Everything set aside, also by a launch that ended before it came to this.
    @concurrent
    static func deleteSetAside(in directory: URL = .temporaryDirectory) async {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.lastPathComponent.hasPrefix(folderPrefix) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                MXLog.warning("Failed to delete what the clean-up set aside: \(error)")
            }
        }
    }
}
