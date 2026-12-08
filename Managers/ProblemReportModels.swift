import Foundation

// MARK: - Category

/// The kind of problem being reported. `rawValue` is a stable wire key sent to
/// the Worker (and used as an issue label); `displayName` is the localized UI
/// label. Don't change raw values without coordinating with the Worker.
enum ProblemReportCategory: String, CaseIterable, Identifiable {
    case bug
    case crash
    case feature
    case other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bug: return String(localized: "Something isn't working")
        case .crash: return String(localized: "App crashed or froze")
        case .feature: return String(localized: "Feature request")
        case .other: return String(localized: "Something else")
        }
    }

    /// GitHub issue-form template this category maps to (in `.github/ISSUE_TEMPLATE/`).
    var gitHubTemplate: String {
        switch self {
        case .feature: return "feature_request.yml"
        case .bug, .crash, .other: return "bug_report.yml"
        }
    }

    /// Title prefix each GitHub issue form expects.
    var gitHubTitlePrefix: String {
        switch self {
        case .feature: return "Feature Request: "
        case .bug, .crash, .other: return "Bug: "
        }
    }
}

// MARK: - Draft

/// The user-entered contents of a problem report. Everything collected
/// automatically (diagnostics, log, installation id) is added at submit time.
struct ProblemReportDraft {
    var category: ProblemReportCategory = .bug
    var summary: String = ""
    var description: String = ""
    var email: String = ""
    var includeDiagnostics: Bool = true

    var trimmedSummary: String { summary.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedDescription: String { description.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Errors

enum ProblemReportError: LocalizedError {
    /// The report endpoint isn't configured (`REPORT_ENDPOINT_URL`/`REPORT_APP_KEY` absent).
    case notConfigured
    /// The network request failed or the server returned a non-success status.
    case transportFailed(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return String(localized: "Automatic sending isn't available yet.")
        case .transportFailed(let detail):
            return detail
        }
    }
}
