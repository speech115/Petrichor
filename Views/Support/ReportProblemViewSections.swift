import AppKit
import SwiftUI

extension ReportProblemView {
    // MARK: - Form

    var formContent: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    faqNotice
                    issueFieldsSection
                    Divider()
                    contactSection
                    Divider()
                    diagnosticsSection
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Built after first paint (not in .onAppear) so gathering the
            // snapshot doesn't hitch the window's appearance.
            .task {
                if diagnosticPreview.isEmpty {
                    diagnosticPreview = DiagnosticSnapshot.prettyJSON(phase: "report")
                }
            }

            Divider()
            footer
        }
    }

    private var issueFieldsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What went wrong?")
                .font(.headline)

            labeledField("Type") {
                Picker("", selection: $draft.category) {
                    ForEach(ProblemReportCategory.allCases) { category in
                        Text(category.displayName).tag(category)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            labeledField("Summary") {
                TextField("", text: $draft.summary, prompt: Text("A brief summary of the issue"))
                    .textFieldStyle(.plain)
                    .font(.body)
                    .fieldBox()
                    .onChange(of: draft.summary) { _, value in
                        draft.summary = String(value.prefix(ProblemReportManager.maxSummaryLength))
                    }
            }

            labeledField("Description") {
                VStack(alignment: .leading, spacing: 4) {
                    TextEditor(text: $draft.description)
                        .font(.body)
                        .frame(minHeight: 120)
                        .scrollContentBackground(.hidden)
                        .fieldBox()
                        .onChange(of: draft.description) { _, value in
                            draft.description = String(value.prefix(ProblemReportManager.maxDescriptionLength))
                        }
                    Text("What happened, and what steps lead to it?")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Diagnostics")
                .font(.headline)
            Toggle("Include diagnostic info and recent logs", isOn: $draft.includeDiagnostics)
            if draft.includeDiagnostics {
                diagnosticsDisclosure
            }
        }
    }

    /// Offers the FAQ up front, before the user invests in filling out the form:
    /// a fair share of reports turn out to be answered there already.
    private var faqNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: Icons.questionmarkCircle)
                .font(.title3)
                .foregroundColor(.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Button("Read FAQ before reporting?") {
                    if let url = URL(string: About.appFAQ) {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .font(.subheadline.weight(.medium))
                .help("Opens the FAQ at petrichor.page in your browser")
                .onHover { hovering in
                    if hovering {
                        NSCursor.pointingHand.push()
                    } else {
                        NSCursor.pop()
                    }
                }

                Text("The FAQ covers the questions that come up most often, including the behavior that's intentional.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.accentColor.opacity(0.08))
        )
    }

    /// A field label above its content, left-aligned and full width.
    @ViewBuilder
    func labeledField<Content: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var diagnosticsDisclosure: some View {
        Group {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showDiagnosticDetails.toggle() }
            } label: {
                HStack {
                    Text("What's included?")
                    Spacer()
                    Image(systemName: Icons.chevronRight)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(showDiagnosticDetails ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDiagnosticDetails {
                diagnosticsDetailsContent
            }
        }
    }

    // MARK: - Sent

    func sentContent(reportId: String) -> some View {
        resultContent(
            symbol: "checkmark.circle.fill",
            tint: .green,
            title: "Report sent",
            message: "Thanks for helping improve Petrichor. If we need more detail, we'll reach out to the email you provided."
        ) {
            Text("Reference: \(reportId)")
                .font(.caption.monospaced())
                .foregroundColor(.secondary)
                .textSelection(.enabled)

            Button("Close") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder
    private func resultContent<Actions: View>(
        symbol: String,
        tint: Color,
        title: LocalizedStringKey,
        message: LocalizedStringKey,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: symbol)
                .font(.system(size: 48))
                .foregroundColor(tint)
            Text(title)
                .font(.title2.bold())
            Text(message)
                .font(.body)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
            actions()
            Spacer()
        }
        .padding(24)
    }
}

extension View {
    /// Wraps a field control in the report form's standard bordered input box
    /// (padding + text background + subtle rounded border).
    func fieldBox() -> some View {
        self
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )
    }
}
