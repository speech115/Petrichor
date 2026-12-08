//
//  LogFileManager.swift
//  Petrichor
//
//  On-disk log file management and log rotation for Logger.
//

import Foundation
import os

/// Genuinely `Sendable`: no stored `var` at all - `logFileURL` recomputes the
/// path on every call instead of caching it, and every write opens its own
/// `FileHandle`. Safe to call from `Logger`'s serial `logQueue` from any thread.
final class LogFileManager: Sendable {
    private let maxLogAge: TimeInterval = 7 * 24 * 60 * 60 // 7 days
    private let logFileName: String = {
        let bundleID = Bundle.main.bundleIdentifier ?? About.bundleIdentifier
        return bundleID.hasSuffix(".debug") ? "petrichor-debug.log" : "petrichor.log"
    }()

    private var logFileURL: URL? {
        guard let supportDirectory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }

        let bundleID = Bundle.main.bundleIdentifier ?? About.bundleIdentifier
        let appDirectory = supportDirectory.appendingPathComponent(bundleID)
        let logsDirectory = appDirectory.appendingPathComponent("Logs")
        return logsDirectory.appendingPathComponent(logFileName)
    }

    func createLogDirectoryIfNeeded() {
        guard let logFileURL else { return }
        let logsDirectory = logFileURL.deletingLastPathComponent()

        guard !FileManager.default.fileExists(atPath: logsDirectory.path) else { return }
        do {
            try FileManager.default.createDirectory(
                at: logsDirectory,
                withIntermediateDirectories: true,
                attributes: nil
            )
        } catch {
            // Can't use Logger here as it would cause recursion
            os_log(
                "Failed to create logs directory: %{public}@",
                log: .default,
                type: .error,
                error.localizedDescription
            )
        }
    }

    func write(_ entry: LogEntry) {
        writeRaw(entry.formattedMessage + "\n")
    }

    /// Appends `text` to the log file verbatim (no added formatting). Used by
    /// diagnostic snapshots that ship their own multi-line content.
    func writeRaw(_ text: String) {
        guard let logFileURL, let data = text.data(using: .utf8) else { return }

        if !FileManager.default.fileExists(atPath: logFileURL.path) {
            FileManager.default.createFile(atPath: logFileURL.path, contents: data, attributes: nil)
            return
        }

        do {
            let fileHandle = try FileHandle(forWritingTo: logFileURL)
            defer { try? fileHandle.close() }
            fileHandle.seekToEndOfFile()
            fileHandle.write(data)
        } catch {
            os_log(
                "Failed to write to log file: %{public}@",
                log: .default,
                type: .error,
                error.localizedDescription
            )
        }
    }

    func performLogRotation() {
        guard let logFileURL,
              FileManager.default.fileExists(atPath: logFileURL.path),
              let logContent = try? String(contentsOf: logFileURL, encoding: .utf8) else {
            return
        }

        let cutoffDate = Date().addingTimeInterval(-maxLogAge)
        let filteredLines = Self.retainRecentLines(
            logContent.components(separatedBy: .newlines),
            cutoffDate: cutoffDate
        )
        let newContent = filteredLines.joined(separator: "\n") + "\n"
        do {
            try newContent.write(to: logFileURL, atomically: true, encoding: .utf8)
        } catch {
            os_log(
                "Failed to perform log rotation: %{public}@",
                log: .default,
                type: .error,
                error.localizedDescription
            )
        }
    }

    private static func retainRecentLines(_ lines: [String], cutoffDate: Date) -> [String] {
        var filteredLines: [String] = []
        var keepingCurrentEntry = false
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let pattern = #"^\[([\d-]+ [\d:.]+)\]"#

        for line in lines where !line.isEmpty {
            if let entryDate = parseEntryDate(line, pattern: pattern, formatter: dateFormatter) {
                keepingCurrentEntry = entryDate > cutoffDate
            }
            if keepingCurrentEntry {
                filteredLines.append(line)
            }
        }
        return filteredLines
    }

    private static func parseEntryDate(_ line: String, pattern: String, formatter: DateFormatter) -> Date? {
        guard let match = line.range(of: pattern, options: .regularExpression),
              let dateString = line[match]
                  .dropFirst()
                  .dropLast()
                  .split(separator: "]")
                  .first else {
            return nil
        }
        return formatter.date(from: String(dateString))
    }

    static func getLogFileURL() -> URL? {
        LogFileManager().logFileURL
    }
}
