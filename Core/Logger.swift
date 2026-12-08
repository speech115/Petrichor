import Foundation
import os

// MARK: - Logger

/// Genuinely `Sendable`, callable synchronously from any thread (this is the
/// project-wide logging entry point - hundreds of call sites, most of them
/// not `async`). `fileManager`/`logQueue`/`osLog` are `let`s of their own
/// `Sendable` types; the one real piece of mutable state, `minimumLogLevel`,
/// sits behind a checked lock instead of a raw `var` so the checker can see the
/// same safety the file-writing side already had via `logQueue`'s serial
/// confinement.
final class Logger: Sendable {
    static let shared = Logger()

    private let fileManager = LogFileManager()
    private let logQueue: DispatchQueue
    private let osLog: OSLog

    private let minimumLogLevelBox = OSAllocatedUnfairLock(initialState: LogLevel.info)
    private var minimumLogLevel: LogLevel {
        get { minimumLogLevelBox.withLock { $0 } }
        set { minimumLogLevelBox.withLock { $0 = newValue } }
    }
    private let enableConsoleLogging = true
    private let enableFileLogging = true

    private init() {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? About.bundleIdentifier
        self.osLog = OSLog(subsystem: bundleIdentifier, category: "music")
        self.logQueue = DispatchQueue(label: "\(bundleIdentifier).logger", qos: .utility)

        fileManager.createLogDirectoryIfNeeded()
        logQueue.async { [fileManager] in
            fileManager.performLogRotation()
        }
    }

    // MARK: - Public API

    static func info(
        _ message: String,
        file: String = #file,
        line: Int = #line,
        function: String = #function
    ) {
        shared.log(level: .info, message: message, file: file, line: line, function: function)
    }

    static func warning(
        _ message: String,
        file: String = #file,
        line: Int = #line,
        function: String = #function
    ) {
        shared.log(level: .warning, message: message, file: file, line: line, function: function)
    }

    static func error(
        _ message: String,
        file: String = #file,
        line: Int = #line,
        function: String = #function
    ) {
        shared.log(level: .error, message: message, file: file, line: line, function: function)
    }

    static func critical(
        _ message: String,
        file: String = #file,
        line: Int = #line,
        function: String = #function
    ) {
        shared.log(level: .critical, message: message, file: file, line: line, function: function)
    }

    /// Writes a diagnostic snapshot as a single multi-line entry: one
    /// timestamped header line followed by `body` appended verbatim.
    /// Bypasses the configured minimum log level and writes synchronously on
    /// the log queue so the call cannot race with app termination.
    static func diagnostic(header: String, body: String? = nil) {
        shared.writeDiagnosticEntry(header: header, body: body)
    }

    // MARK: - Configuration

    static func setMinimumLogLevel(_ level: LogLevel) {
        shared.minimumLogLevel = level
    }

    // MARK: - Crash Handling

    static func installCrashHandler() {
        NSSetUncaughtExceptionHandler { exception in
            Logger.critical("UNCAUGHT EXCEPTION: \(exception.name.rawValue)")
            if let reason = exception.reason {
                Logger.critical("Reason: \(reason)")
            }
            Logger.critical("Call Stack:\n\(exception.callStackSymbols.joined(separator: "\n"))")
            Logger.shared.flush()
            Thread.sleep(forTimeInterval: 0.5)
        }

        let signals = [SIGABRT, SIGILL, SIGSEGV, SIGFPE, SIGBUS, SIGPIPE, SIGTRAP]
        for sig in signals {
            Darwin.signal(sig) { signum in
                Logger.critical("SIGNAL CRASH: Received signal \(signum)")
                Logger.critical("Signal name: \(Logger.signalName(for: signum))")
                let callstack = Thread.callStackSymbols
                Logger.critical("Call Stack:\n\(callstack.joined(separator: "\n"))")
                Logger.shared.flush()
                Thread.sleep(forTimeInterval: 0.5)
                Darwin.signal(signum, SIG_DFL)
                raise(signum)
            }
        }

        Logger.info("Crash handlers installed successfully")
    }

    private static func signalName(for signum: Int32) -> String {
        let names: [Int32: String] = [
            SIGABRT: "SIGABRT",
            SIGILL: "SIGILL",
            SIGSEGV: "SIGSEGV",
            SIGFPE: "SIGFPE",
            SIGBUS: "SIGBUS",
            SIGPIPE: "SIGPIPE",
            SIGTRAP: "SIGTRAP"
        ]
        return names[signum] ?? "Unknown"
    }

    // MARK: - Private Methods

    private func log(
        level: LogLevel,
        message: String,
        file: String,
        line: Int,
        function: String
    ) {
        guard level >= minimumLogLevel else { return }
        let entry = LogEntry(
            timestamp: Date(),
            level: level,
            message: message,
            file: file,
            line: line,
            function: function
        )

        if enableConsoleLogging {
            logToConsole(entry)
        }
        if enableFileLogging {
            logQueue.async { [weak self] in
                self?.fileManager.write(entry)
            }
        }
    }

    private func writeDiagnosticEntry(header: String, body: String?) {
        let entry = LogEntry(
            timestamp: Date(),
            level: .info,
            message: header,
            file: "Diagnostic",
            line: 0,
            function: "snapshot"
        )

        var output = entry.formattedMessage + "\n"
        if let body, !body.isEmpty {
            output += body
            if !body.hasSuffix("\n") { output += "\n" }
        }

        if enableConsoleLogging {
            let consoleOutput = body.map { "\(entry.consoleMessage)\n\($0)" } ?? entry.consoleMessage
            os_log("%{public}@", log: osLog, type: .info, consoleOutput)
        }
        if enableFileLogging {
            logQueue.sync {
                fileManager.writeRaw(output)
            }
        }
    }

    private func flush() {
        logQueue.sync {}
    }

    private func logToConsole(_ entry: LogEntry) {
        let type: OSLogType
        switch entry.level {
        case .info:
            type = .info
        case .warning:
            type = .default
        case .error:
            type = .error
        case .critical:
            type = .fault
        }
        os_log("%{public}@", log: osLog, type: type, entry.consoleMessage)
    }
}

// MARK: - Convenience Extensions

extension Logger {
    /// Get the URL of the current log file
    static var logFileURL: URL? {
        LogFileManager.getLogFileURL()
    }
}
