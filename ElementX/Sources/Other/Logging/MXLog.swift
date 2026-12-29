//
// Copyright 2025 Element Creations Ltd.
// Copyright 2024-2025 New Vector Ltd.
// Copyright 2021-2025 The Matrix.org Foundation C.I.C
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRustSDK
import Synchronization

/// Logging utility that provies multiple logging levels as well as file output and rolling.
/// Its purpose is to provide a common entry for customizing logging and should be used throughout the code.
nonisolated enum MXLog {
    private nonisolated(unsafe) static var rootSpan: Span!
    private nonisolated(unsafe) static var currentTarget: String!
    /// AGENT-PLATFORM (Brief 0083, question 359): what's written, so that what isn't costs nothing, not even its message.
    private static let logLevel = Mutex(LogLevel.trace)
    
    static func configure(currentTarget: String, logLevel: LogLevel = .trace) {
        self.currentTarget = currentTarget
        self.logLevel.withLock { $0 = logLevel }
        
        rootSpan = Span(file: #file, line: #line, level: .info, target: self.currentTarget, name: "root", bridgeTraceId: nil)
        rootSpan.enter()
    }
    
    static func verbose(_ message: @autoclosure () -> Any,
                        file: String = #file,
                        function: String = #function,
                        line: Int = #line,
                        column: Int = #column) {
        guard logLevel.withLock({ $0.includes(.trace) }) else { return }
        log(message(), level: .trace, file: file, function: function, line: line, column: column)
    }
    
    static func debug(_ message: @autoclosure () -> Any,
                      file: String = #file,
                      function: String = #function,
                      line: Int = #line,
                      column: Int = #column) {
        guard logLevel.withLock({ $0.includes(.debug) }) else { return }
        log(message(), level: .debug, file: file, function: function, line: line, column: column)
    }
    
    static func info(_ message: Any,
                     file: String = #file,
                     function: String = #function,
                     line: Int = #line,
                     column: Int = #column) {
        log(message, level: .info, file: file, function: function, line: line, column: column)
    }
    
    static func warning(_ message: Any,
                        file: String = #file,
                        function: String = #function,
                        line: Int = #line,
                        column: Int = #column) {
        log(message, level: .warn, file: file, function: function, line: line, column: column)
    }
    
    /// Log error.
    ///
    /// - Parameters:
    ///     - message: Description of the error without any variables (this is to improve error aggregations by type)
    static func error(_ message: Any,
                      file: String = #file,
                      function: String = #function,
                      line: Int = #line,
                      column: Int = #column) {
        log(message, level: .error, file: file, function: function, line: line, column: column)
    }
    
    /// Log failure.
    ///
    /// A failure is any type of programming error which should never occur in production. In `DEBUG` configuration
    /// any failure will raise `assertionFailure`
    ///
    /// - Parameters:
    ///     - message: Description of the error without any variables (this is to improve error aggregations by type)
    static func failure(_ message: Any,
                        file: String = #file,
                        function: String = #function,
                        line: Int = #line,
                        column: Int = #column) {
        log(message, level: .error, file: file, function: function, line: line, column: column)
        
        #if DEBUG
        assertionFailure("\(message)")
        #endif
    }
    
    #if DEBUG
    private static let devPrefix = URL.documentsDirectory.pathComponents[2].uppercased()
    // periphery:ignore - used for debugging
    /// A helper method for print debugging, only available on debug builds.
    ///
    /// When running on the simulator this will log `[USERNAME] message` so that
    /// you can easily filter the Xcode console to see only the logs you're interested in.
    static func dev(_ message: Any,
                    file: String = #file,
                    function: String = #function,
                    line: Int = #line,
                    column: Int = #column) {
        log("[\(devPrefix)] \(message)", level: .info, file: file, function: function, line: line, column: column)
    }
    #endif
    
    #if DEBUG
    /// AGENT-PLATFORM (1.0.4 low defects #20, #32): what a piece of code logs, at info and above unless asked for more, for
    /// the tests that say what a log line may carry. Task-local, so a test hears only its own task's lines (and its child tasks'), never a
    /// test running beside it, and the log file is left where it is.
    final class Capture: Sendable {
        fileprivate let level: LogLevel
        private let lines = Mutex<[String]>([])
        
        init(level: LogLevel = .info) {
            self.level = level
        }
        
        var text: String {
            lines.withLock { $0.joined(separator: "\n") }
        }
        
        fileprivate func append(_ line: String) {
            lines.withLock { $0.append(line) }
        }
    }
    
    @TaskLocal static var capture: Capture?
    #endif
    
    // MARK: - Private
    
    // periphery:ignore:parameters function,column
    private static func log(_ message: Any,
                            level: LogLevel,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line,
                            column: Int = #column) {
        #if DEBUG
        // AGENT-PLATFORM (1.0.4 low defects #20, #32): what a build set to the capture's level would write.
        if let capture, capture.level.includes(level) {
            capture.append("\(message)")
        }
        #endif
        
        guard let rootSpan else {
            return
        }
        
        if Span.current().isNone() {
            rootSpan.enter()
        }
        
        logEvent(file: (file as NSString).lastPathComponent, line: UInt32(line), level: level.rustLogLevel, target: currentTarget, message: "\(message)")
    }
}
