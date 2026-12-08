import AppKit
import SwiftUI

/// Contents of the dedicated "Report a Problem" window, opened from the Help
/// menu. Collects a problem description plus a required contact email, and
/// (optionally) attaches the diagnostic snapshot and recent log. Submitting
/// hands off to `ProblemReportManager`; on failure it suggests reporting on
/// GitHub.
struct ReportProblemView: View {
    @Environment(\.dismiss)
    var dismiss

    let manager = ProblemReportManager.shared

    @State var draft = ProblemReportDraft()
    @State var phase: Phase = .editing
    @State var showDiagnosticDetails = true
    @State var diagnosticPreview = ""
    @State private var showSendFailure = false

    enum Phase: Equatable {
        case editing
        case submitting
        case sent(reportId: String)
    }

    var body: some View {
        Group {
            switch phase {
            case .editing, .submitting:
                formContent
            case .sent(let reportId):
                sentContent(reportId: reportId)
            }
        }
        .frame(
            minWidth: 480,
            idealWidth: 560,
            maxWidth: 780,
            minHeight: 560,
            idealHeight: 680,
            maxHeight: 940
        )
        // On failure we keep the user on the form (their input is preserved) and
        // nudge them toward filing on GitHub.
        .alert(
            String(localized: "Couldn't send your report"),
            isPresented: $showSendFailure
        ) {
            Button("Report on GitHub") {
                NSWorkspace.shared.open(manager.gitHubIssueURL(for: draft))
            }
            Button("Not Now", role: .cancel) { }
        } message: {
            Text("Try again, or report it on GitHub.")
        }
    }

    var contactSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How can we reach you?")
                .font(.headline)

            labeledField("Email") {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("", text: $draft.email, prompt: Text("you@example.com"))
                        .textFieldStyle(.plain)
                        .textContentType(.emailAddress)
                        .disableAutocorrection(true)
                        .font(.body)
                        .fieldBox()
                    // swiftlint:disable:next line_length
                    Text("A real address lets us follow up if we need more detail to fix your issue. It's used only for that. Your email is never shared, sold, or published anywhere.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    var diagnosticsDetailsContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            // swiftlint:disable:next line_length
            Text("App and macOS version, your Mac's hardware, library statistics, and your app settings. No file names, no account passwords, and no personal content. Only whether integrations are connected, never their credentials.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("The exact diagnostic data attached to your report:")
                .font(.caption)
                .foregroundColor(.secondary)

            ScrollView {
                Text(diagnosticPreview)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(height: 180)
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )

            Label(
                "Your most recent app log is attached as well, so we can see what happened around the issue.",
                systemImage: "doc.text"
            )
            .font(.caption)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    var footer: some View {
        HStack {
            Button("Report on GitHub instead") {
                NSWorkspace.shared.open(manager.gitHubIssueURL(for: draft))
            }
            .buttonStyle(.link)
            // swiftlint:disable:next line_length
            .help("Opens a pre-filled GitHub issue with your summary and description. Your email and diagnostics are not included, since GitHub issues are public.")

            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)

            Button {
                submit()
            } label: {
                if phase == .submitting {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 60)
                } else {
                    Text("Send Report")
                        .frame(minWidth: 60)
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(phase == .submitting || !manager.isSubmittable(draft))
        }
        .padding(16)
    }

    // MARK: - Actions

    private func submit() {
        phase = .submitting
        showSendFailure = false
        // Gather diagnostics on the main actor (the snapshot reads app managers);
        // reuse the cached preview, computing only if the .task hasn't run yet.
        let diagnostics = draft.includeDiagnostics
            ? (diagnosticPreview.isEmpty ? DiagnosticSnapshot.prettyJSON(phase: "report") : diagnosticPreview)
            : nil
        Task {
            do {
                let reportId = try await manager.submit(draft, diagnostics: diagnostics)
                phase = .sent(reportId: reportId)
            } catch {
                // Stay on the form (input preserved); the alert suggests GitHub.
                Logger.error("Report submission failed: \(error.localizedDescription)")
                phase = .editing
                showSendFailure = true
            }
        }
    }
}
