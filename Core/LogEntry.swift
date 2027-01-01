//
//  LogEntry.swift
//  Petrichor
//
//  Log severity and formatted entry models used by Logger.
//

import Foundation
import os

/// Declared from least to most severe: the synthesized `<` follows case order.
enum LogLevel: Comparable {
    case info
    case warning
    case error
    case critical

    var prefix: String {
        switch self {
        case .info: return "INFO"
        case .warning: return "WARNING"
        case .error: return "ERROR"
        case .critical: return "CRITICAL"
        }
    }

    var emoji: String {
        switch self {
        case .info: return "ℹ️"
        case .warning: return "⚠️"
        case .error: return "❌"
        case .critical: return "🔥"
        }
    }

    var osLogType: OSLogType {
        switch self {
        case .info: .info
        case .warning: .default
        case .error: .error
        case .critical: .fault
        }
    }
}

struct LogEntry {
    let timestamp: Date
    let level: LogLevel
    let message: String
    let file: String
    let line: Int
    let function: String

    private static let fileDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = StringFormat.logEntryFormat
        formatter.timeZone = .autoupdatingCurrent
        return formatter
    }()

    private static let consoleDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        formatter.timeZone = .autoupdatingCurrent
        return formatter
    }()

    var formattedMessage: String {
        let context = extractContext(from: file)
        let funcName = extractFunctionName(from: function)
        let timestamp = Self.fileDateFormatter.string(from: timestamp)
        return "[\(timestamp)] [\(level.prefix)] [\(context) > \(funcName):\(line)] \(message)"
    }

    var consoleMessage: String {
        let context = extractContext(from: file)
        let funcName = extractFunctionName(from: function)
        let timestamp = Self.consoleDateFormatter.string(from: timestamp)
        return "[\(timestamp)] \(level.emoji) [\(level.prefix)] [\(context) > \(funcName):\(line)] \(message)"
    }

    private func extractContext(from filePath: String) -> String {
        let fileName = URL(fileURLWithPath: filePath).lastPathComponent
        let name = fileName.replacingOccurrences(of: ".swift", with: "")
        if name.count > 20 {
            return String(name.prefix(17)) + "..."
        }
        return name
    }

    private func extractFunctionName(from function: String) -> String {
        let funcName = function.components(separatedBy: "(").first ?? function
        if funcName.count > 30 {
            return String(funcName.prefix(27)) + "..."
        }
        return funcName
    }
}
