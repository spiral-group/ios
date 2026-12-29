//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, operator 2026-12-18, «Лист із файлом»): a build with no rageshake server (`Secrets.rageshakeURL`
// is nil) sends its logs to support by email, as one archive; on a phone without Mail set up, the share sheet takes it.
// A build that has a rageshake server keeps Element's report screen.
//

import MessageUI
import SwiftUI

/// The app's log files in one archive, and the way it leaves the phone.
struct SpiralLogReport: Identifiable, Equatable {
    enum Delivery: Equatable {
        /// Mail's composer, to this address, with the archive's bytes attached (read before the composer opens).
        case mail(recipient: String, attachment: Data)
        /// The share sheet with the archive: Mail isn't set up on this phone.
        case share
    }
    
    let archiveURL: URL
    let delivery: Delivery
    
    var id: URL {
        archiveURL
    }
}

extension SpiralLogReport {
    static var mailSubject: String {
        UntranslatedL10n.screenReportProblemMailSubject
    }
    
    /// Room for the person's words, then the build and the system, for support. No account or device ID: the logs carry
    /// what support needs.
    static var mailBody: String {
        let build = "\(InfoPlistReader.main.bundleDisplayName) \(InfoPlistReader.main.bundleShortVersionString) (\(InfoPlistReader.main.bundleVersion))"
        return "\(UntranslatedL10n.screenReportProblemMailBody)\n\n\n—\n\(build), \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    }
}

/// What a log report needs from the phone, injected so a test needs neither Mail nor log files.
struct SpiralLogReporter {
    /// Whether Mail can send from this phone.
    var canSendMail: () -> Bool
    /// The archive of the app's log files.
    var makeArchive: () async throws -> URL
    /// The archive's bytes for Mail, read off the main thread.
    var readArchive: (URL) async throws -> Data
    
    static let live = SpiralLogReporter(canSendMail: { MFMailComposeViewController.canSendMail() },
                                        makeArchive: makeLiveArchive,
                                        readArchive: readLiveArchive)
    
    private static func makeLiveArchive() async throws -> URL {
        try await SpiralLogArchive.make(from: Tracing.logFilesToMail)
    }
    
    private static func readLiveArchive(_ url: URL) async throws -> Data {
        try await SpiralLogArchive.read(url)
    }
}

nonisolated extension Tracing {
    /// The log files, newest first, without one from before that couldn't be deleted.
    static var logFilesToMail: [URL] {
        logFiles.filter { !isRetired($0) }
    }
}

/// The app's log files zipped into one file, for a person to send.
nonisolated enum SpiralLogArchive {
    enum ArchiveError: Error {
        /// No log file, or none could be copied: an empty archive is never sent.
        case noLogFiles
        case nothingZipped
    }
    
    /// The most an archive may weigh: Mail's usual attachment limit is about 20 MB, and over it Mail asks for Mail Drop.
    static let maxArchiveBytes = 18 * 1024 * 1024
    /// The prefix of every folder `make` creates in the temporary directory.
    static let workDirectoryPrefix = "spiral-log-report-"
    
    /// Zips copies of `logFiles` (newest first, as `Tracing.logFiles` lists them) into one archive in a folder of its own in
    /// the temporary directory. A file that can't be copied (rotated away meanwhile) is left out, as the rageshake upload
    /// leaves out a file it can't compress. Over `maxBytes`, the oldest files are left out until it fits; the newest one
    /// always stays. Earlier archives left behind (the app was killed while Mail was open) are removed first.
    @concurrent
    static func make(from logFiles: [URL], maxBytes: Int = maxArchiveBytes) async throws -> URL {
        removeLeftovers()
        
        let fileManager = FileManager.default
        let workDirectory = URL.temporaryDirectory.appending(path: "\(workDirectoryPrefix)\(UUID().uuidString)", directoryHint: .isDirectory)
        // The archive takes the folder's name.
        let folder = workDirectory.appending(path: "Spiral-logs-\(Date.now.formatted(.iso8601.year().month().day()))", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: folder) }
        
        var copies: [(url: URL, size: Int)] = []
        for url in logFiles {
            let copy = folder.appending(path: url.lastPathComponent)
            do {
                try fileManager.copyItem(at: url, to: copy)
                copies.append((copy, (try? copy.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
            } catch {
                MXLog.error("Failed to copy a log file for the report: \(error)")
            }
        }
        guard !copies.isEmpty else {
            try? fileManager.removeItem(at: workDirectory)
            throw ArchiveError.noLogFiles
        }
        
        let archiveURL = workDirectory.appending(path: "\(folder.lastPathComponent).zip")
        do {
            var size = try zip(folder, to: archiveURL)
            while size > maxBytes, copies.count > 1 {
                // Keep the newest files that should fit at this archive's compression, and at least one fewer than now.
                let ratio = Double(size) / Double(max(1, copies.reduce(0) { $0 + $1.size }))
                var budget = Double(maxBytes) * 0.9
                var keep = 0
                while keep < copies.count - 1, budget >= Double(copies[keep].size) * ratio {
                    budget -= Double(copies[keep].size) * ratio
                    keep += 1
                }
                keep = max(1, keep)
                for dropped in copies[keep...] {
                    try fileManager.removeItem(at: dropped.url)
                }
                MXLog.info("The log report left out the \(copies.count - keep) oldest of \(copies.count) files to fit \(maxBytes) bytes")
                copies.removeSubrange(keep...)
                try fileManager.removeItem(at: archiveURL)
                size = try zip(folder, to: archiveURL)
            }
        } catch {
            try? fileManager.removeItem(at: workDirectory)
            throw error
        }
        return archiveURL
    }
    
    /// The archive's bytes, read off the main thread.
    @concurrent
    static func read(_ archiveURL: URL) async throws -> Data {
        try Data(contentsOf: archiveURL)
    }
    
    /// Removes an archive `make` returned, with its folder; a file anywhere else is removed alone.
    static func remove(_ archiveURL: URL) {
        let folder = archiveURL.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: folder.lastPathComponent.hasPrefix(workDirectoryPrefix) ? folder : archiveURL)
    }
    
    /// Removes every folder `make` left in the temporary directory.
    static func removeLeftovers() {
        let fileManager = FileManager.default
        let leftovers = (try? fileManager.contentsOfDirectory(at: URL.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in leftovers where url.lastPathComponent.hasPrefix(workDirectoryPrefix) {
            try? fileManager.removeItem(at: url)
        }
    }
    
    /// The system zips a folder read "for uploading"; the zip lives only for the block, so it is moved out. Returns its size.
    private static func zip(_ folder: URL, to archiveURL: URL) throws -> Int {
        let fileManager = FileManager.default
        var coordinatorError: NSError?
        var moveError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinatorError) { zipURL in
            do {
                try fileManager.moveItem(at: zipURL, to: archiveURL)
            } catch {
                moveError = error
            }
        }
        if let error = coordinatorError ?? moveError {
            throw error
        }
        guard let size = try? archiveURL.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw ArchiveError.nothingZipped }
        return size
    }
}

/// Mail's composer, to one address with the log archive attached.
struct SpiralLogMailView: UIViewControllerRepresentable {
    let recipient: String
    let subject: String
    let body: String
    let archiveURL: URL
    let attachment: Data
    /// Called when the person sends, saves or cancels.
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let composer = MFMailComposeViewController()
        composer.mailComposeDelegate = context.coordinator
        composer.setToRecipients([recipient])
        composer.setSubject(subject)
        composer.setMessageBody(body, isHTML: false)
        composer.addAttachmentData(attachment, mimeType: "application/zip", fileName: archiveURL.lastPathComponent)
        return composer
    }

    func updateUIViewController(_ uiViewController: MFMailComposeViewController, context: Context) { }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        private let onFinish: () -> Void

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
        }

        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            if let error {
                MXLog.error("The log report's mail failed: \(error)")
            }
            onFinish()
        }
    }
}
