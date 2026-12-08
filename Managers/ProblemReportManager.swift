import Foundation

private struct ProblemReportSubmitResponse: Decodable {
    let ok: Bool?
    let error: String?
}

// MARK: - Manager

/// Coordinates the in-app "Report a Problem" flow: validates input, assembles the
/// multipart payload (user fields + optional diagnostics + recent log), and
/// submits it to the report Worker. Follows the app's manager-singleton pattern
/// (cf. `LyricsManager`); transient form state lives in the view.
///
/// Genuinely `Sendable`, not `@unchecked`: every stored property is a `static
/// let`, and both instance properties are computed reads of `Bundle` (itself
/// thread-safe) - there is no mutable instance state to race on.
final class ProblemReportManager: Sendable {
    static let shared = ProblemReportManager()

    private init() {}

    // Field size caps, mirrored by the Worker's validation.
    static let maxSummaryLength = 200
    static let maxDescriptionLength = 5000

    /// Report Worker endpoint, read from Info.plist (populated from
    /// `Secrets.xcconfig`). When absent, `submit` throws `.notConfigured`.
    private var reportEndpoint: URL? {
        guard let string = Bundle.main.object(forInfoDictionaryKey: "REPORT_ENDPOINT_URL") as? String,
              !string.isEmpty else {
            return nil
        }
        guard let url = URL(string: string), url.scheme?.lowercased() == "https" else {
            // Enforced here rather than left to ATS, which the radio feature turns off
            // process-wide: a mistyped http endpoint would carry the key and report in clear.
            Logger.error("REPORT_ENDPOINT_URL must be an https URL; reporting is disabled")
            return nil
        }
        return url
    }

    /// Embedded app key sent with each report (light anti-spam).
    private var appKey: String? {
        Bundle.main.object(forInfoDictionaryKey: "REPORT_APP_KEY") as? String
    }

    // MARK: - Validation

    /// Basic structural email validation. It can't detect fake or throwaway
    /// addresses; it only rejects obviously malformed input.
    func isValidEmail(_ email: String) -> Bool {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 254 else { return false }
        let pattern = "^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$"
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    /// Whether a draft is complete enough to submit (drives the Submit button).
    func isSubmittable(_ draft: ProblemReportDraft) -> Bool {
        !draft.trimmedSummary.isEmpty
            && !draft.trimmedDescription.isEmpty
            && isValidEmail(draft.email)
    }

    // MARK: - Submit

    /// Submits the report and returns a client-generated `reportId` the user can
    /// quote when following up. `diagnostics` is the pre-serialized snapshot JSON
    /// (gathered by the view on the main actor) or nil when the user opted out.
    @discardableResult
    func submit(_ draft: ProblemReportDraft, diagnostics: String?) async throws -> String {
        guard let endpoint = reportEndpoint, let appKey, !appKey.isEmpty else {
            throw ProblemReportError.notConfigured
        }

        let reportId = UUID().uuidString
        let boundary = "petrichor.\(UUID().uuidString)"
        let body = buildMultipartBody(
            reportId: reportId,
            draft: draft,
            diagnostics: diagnostics,
            boundary: boundary
        )
        let request = buildSubmitRequest(
            endpoint: endpoint,
            appKey: appKey,
            boundary: boundary,
            body: body
        )
        let (data, response) = try await performSubmitRequest(request)
        try validateSubmitResponse(data: data, response: response)
        return reportId
    }

    private func buildMultipartBody(
        reportId: String,
        draft: ProblemReportDraft,
        diagnostics: String?,
        boundary: String
    ) -> Data {
        var body = Data()
        let fields: [(String, String)] = [
            ("reportId", reportId),
            ("installationId", DiagnosticSnapshot.installationId),
            ("category", draft.category.rawValue),
            ("summary", draft.trimmedSummary),
            ("description", draft.trimmedDescription),
            ("email", draft.trimmedEmail),
            ("appVersion", AppInfo.versionWithBuild),
            ("osVersion", AppInfo.osVersion),
        ]
        for (name, value) in fields {
            body.appendMultipartField(name: name, value: value, boundary: boundary)
        }
        if let diagnostics, !diagnostics.isEmpty {
            body.appendMultipartField(name: "metadata", value: diagnostics, boundary: boundary)
            if let log = recentLogTail() {
                body.appendMultipartAttachment(
                    name: "attachment",
                    filename: "petrichor-log.txt",
                    data: log,
                    boundary: boundary
                )
            }
        }
        body.append("--\(boundary)--\r\n")
        return body
    }

    private func buildSubmitRequest(
        endpoint: URL,
        appKey: String,
        boundary: String,
        body: Data
    ) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(appKey, forHTTPHeaderField: "X-Report-Key")
        request.setValue(AppInfo.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        return request
    }

    private func performSubmitRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            // No redirects at all: staying on TLS isn't enough when a 307/308 to another
            // origin would replay the body and the key header to it.
            return try await AppInfo.urlSession.data(
                for: request,
                delegate: AppInfo.RedirectPolicy.none
            )
        } catch {
            throw ProblemReportError.transportFailed(error.localizedDescription)
        }
    }

    private func validateSubmitResponse(data: Data, response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw ProblemReportError.transportFailed(String(localized: "No response from the server."))
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProblemReportError.transportFailed(
                String(localized: "The server returned an error (\(http.statusCode)).")
            )
        }
        // Response is { ok, reportId, duplicate }; treat ok:false as a failure.
        if let decoded = try? JSONDecoder().decode(ProblemReportSubmitResponse.self, from: data),
           decoded.ok == false {
            let detail = decoded.error ?? "unknown error"
            throw ProblemReportError.transportFailed(
                String(localized: "The server rejected the report (\(detail)).")
            )
        }
    }

    /// The tail of the current log file (capped) with the diagnostic-snapshot
    /// blocks removed, since the snapshot is already sent as `metadata`. Reads a
    /// copy; the log file on disk is left unchanged.
    private func recentLogTail(maxBytes: Int = 1024 * 1024) -> Data? {
        guard let url = Logger.logFileURL,
              let raw = try? String(contentsOf: url, encoding: .utf8),
              !raw.isEmpty else {
            return nil
        }
        let cleaned = stripDiagnosticBlocks(from: raw)
        guard let data = cleaned.data(using: .utf8), !data.isEmpty else { return nil }
        if data.count <= maxBytes { return data }
        // Start the tail at a line boundary so it doesn't begin mid-line or split
        // a UTF-8 sequence.
        let tail = data.suffix(maxBytes)
        if let newline = tail.firstIndex(of: 0x0A) {
            return Data(tail[tail.index(after: newline)...])
        }
        return Data(tail)
    }

    /// Drops "DIAGNOSTIC SNAPSHOT" blocks (the header line plus the JSON body
    /// under it) from a copy of the log. Real log lines start with a
    /// `[timestamp]` prefix; a snapshot's JSON body lines don't, so once a
    /// snapshot header is seen we skip lines until the next real entry.
    private func stripDiagnosticBlocks(from text: String) -> String {
        var kept: [Substring] = []
        var skipping = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let isEntry = line.first == "[" && (line.dropFirst().first?.isNumber ?? false)
            if skipping && !isEntry { continue }
            skipping = false
            if isEntry && line.contains("DIAGNOSTIC SNAPSHOT") {
                skipping = true
                continue
            }
            kept.append(line)
        }
        return kept.joined(separator: "\n")
    }

    // MARK: - GitHub hand-off

    /// Builds a GitHub "new issue" URL that pre-selects the issue form for the
    /// draft's category and pre-fills the title and description. Email and
    /// diagnostics are deliberately omitted (issues are public). Falls back to
    /// the template chooser if URL assembly fails.
    func gitHubIssueURL(for draft: ProblemReportDraft) -> URL {
        let fallback = URL(string: About.reportIssue) ?? URL(fileURLWithPath: "/")
        guard var components = URLComponents(string: "\(About.appRepository)/issues/new") else {
            return fallback
        }

        var items = [URLQueryItem(name: "template", value: draft.category.gitHubTemplate)]

        let summary = draft.trimmedSummary
        if !summary.isEmpty {
            items.append(URLQueryItem(name: "title", value: draft.category.gitHubTitlePrefix + summary))
        }

        let description = draft.trimmedDescription
        if !description.isEmpty {
            items.append(URLQueryItem(name: "description", value: description))
        }

        if draft.category != .feature {
            items.append(URLQueryItem(name: "version", value: AppInfo.versionWithBuild))
        }

        components.queryItems = items
        return components.url ?? fallback
    }
}

private extension Data {
    /// Append a string's UTF-8 bytes (for multipart/form-data body assembly).
    mutating func append(_ string: String) {
        if let data = string.data(using: .utf8) { append(data) }
    }

    mutating func appendMultipartField(name: String, value: String, boundary: String) {
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        append(value)
        append("\r\n")
    }

    mutating func appendMultipartAttachment(name: String, filename: String, data: Data, boundary: String) {
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: text/plain; charset=utf-8\r\n\r\n")
        append(data)
        append("\r\n")
    }
}
