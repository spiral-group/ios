//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5): what the phone keeps of the check, as the SDK's rule gave it: «passed», the day and the
// rule's revision, or «closed» and the screen to show. The names in the file say nothing of an age. A file of the app's
// own container, so the app's removal takes it, left out of backups.

import Foundation
import MatrixRustSDK

struct AgeRecordStore {
    private struct Stored: Codable {
        enum Page: String, Codable {
            case main, share, verify
        }
        
        var closed: Page?
        var passedOn: UInt32?
        var revision: UInt32?
    }
    
    let fileURL: URL
    
    /// A build with the made-up store keeps its marks apart: a store build installed over it must not read them.
    static var standard: AgeRecordStore {
        #if DEBUG || SPIRAL_STAGING
        let name = "notice-made-up.json"
        #else
        let name = "notice.json"
        #endif
        return AgeRecordStore(fileURL: .applicationSupportDirectory.appending(component: name))
    }
    
    /// What was kept; `nil` for nothing, and for a file that can't be read.
    func read() -> SpiralAgeRecord? {
        guard let data = try? Data(contentsOf: fileURL), let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        return switch (stored.closed, stored.passedOn, stored.revision) {
        case (.main, _, _): .closed(reason: .refused)
        case (.share, _, _): .closed(reason: .notShared)
        case (.verify, _, _): .closed(reason: .verificationNeeded)
        case (nil, let passedOn?, let revision?): .adult(checkedOn: passedOn, revision: revision)
        default: nil
        }
    }
    
    /// A full disk keeps nothing: the answer stands until the app is started again, and the next check asks again.
    func keep(_ record: SpiralAgeRecord?) {
        guard let record else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        let stored = switch record {
        case .adult(let checkedOn, let revision): Stored(passedOn: checkedOn, revision: revision)
        case .closed(.refused): Stored(closed: .main)
        case .closed(.notShared): Stored(closed: .share)
        case .closed(.verificationNeeded): Stored(closed: .verify)
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Read by a launch before the phone's first unlock too, which would otherwise find the app open.
        try? data.write(to: fileURL, options: [.atomic, .noFileProtection])
        var fileURL = fileURL
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? fileURL.setResourceValues(resourceValues)
    }
}
