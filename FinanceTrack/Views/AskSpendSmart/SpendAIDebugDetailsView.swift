#if DEBUG
import SwiftUI
import UIKit

/// DEBUG-ONLY. Shows how the last SpendAI answer was produced. Everything above the "Sensitive details"
/// section is structural (names of tools, counts, operators, timings) and contains no payee, memo, balance,
/// account name or amount. The actual tool arguments and results — which do — stay hidden until the user taps
/// Reveal, are never written to disk or logs, and cannot be revealed while Privacy Mode is on. Nothing here
/// leaves the device except what the user explicitly copies. Compiled out of Release builds.
struct SpendAIDebugDetailsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PrivacyModeManager.self) private var privacyMode
    @State private var revealed = false
    @State private var copied = false

    var body: some View {
        let report = SpendAIDiagnostics.shared.history.last
        NavigationStack {
            List {
                if let report {
                    overview(report)
                    ForEach(Array(report.traces.enumerated()), id: \.offset) { index, trace in
                        queryTrace(index + 1, trace)
                    }
                    validation(report)
                    Section("Share") {
                        Button(copied ? "Copied" : "Copy redacted summary") {
                            UIPasteboard.general.string = SpendAIDiagnostics.redactedSummary(for: report)
                            copied = true
                        }
                        Text("The copied text contains no payees, memos, balances, account names or amounts.").font(.caption).foregroundStyle(.secondary)
                    }
                    sensitive(report)
                } else {
                    Text("Ask SpendAI a question first.")
                }
            }
            .navigationTitle("SpendAI diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onDisappear { revealed = false }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(v).font(.system(.footnote, design: .monospaced)).multilineTextAlignment(.trailing)
        }
    }

    private func overview(_ r: SpendAIExecutionReport) -> some View {
        Section("Answer") {
            row("Route", r.route.label)
            row("Model availability", r.modelAvailability)
            row("Model invoked", r.modelInvoked ? "yes" : "no")
            row("Tools invoked", r.toolCalls.isEmpty ? "none" : r.toolCalls.map(\.tool).joined(separator: ", "))
            row("Duration", "\(r.totalMilliseconds) ms (model \(r.modelMilliseconds), tools \(r.toolMilliseconds))")
            if case .fallback(let reason) = r.route { row("Fallback reason", reason) }
        }
    }

    private func queryTrace(_ n: Int, _ t: SpendAIQueryTrace) -> some View {
        Section("Record query \(n)") {
            row("Operation selected", t.operation)
            row("Data source requested", t.requestedSource)
            row("Data source resolved", t.resolvedSource)
            row("Source status", t.sourceStatus)
            row("Authorized accounts", "\(t.authorizedAccounts)")
            row("Manual register records", "\(t.manualRegisterRecords)")
            row("Connected transactions", "\(t.connectedRecords)")
            row("Records searched", "\(t.recordsSearched)")
            row("Records matched", "\(t.recordsMatched)")
            row("Amount operator", t.amountOperator ?? "none")
            row("Date scope", t.dateScope)
            row("Direction", t.direction)
            row("Other filters", t.otherFilters.isEmpty ? "none" : t.otherFilters.joined(separator: ", "))
            row("Validation", t.validation)
        }
    }

    private func validation(_ r: SpendAIExecutionReport) -> some View {
        Section("Validation") {
            row("Query validation", r.queryValidation)
            row("Correction attempts", "\(r.correctionAttempts)")
            row("Notes", r.validationFailures.isEmpty ? "none" : r.validationFailures.joined(separator: " | "))
        }
    }

    private func sensitive(_ r: SpendAIExecutionReport) -> some View {
        Section("Sensitive details (this device only)") {
            if privacyMode.isEnabled {
                Text("Privacy Mode is on, so sensitive details cannot be shown.").font(.caption).foregroundStyle(.secondary)
            } else if !revealed {
                Button("Reveal tool arguments and results") { revealed = true }
                Text("Shows the model-selected arguments and the tool output, which can include payees, memos and amounts. Never copied or saved.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(Array(r.traces.enumerated()), id: \.offset) { index, t in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Query \(index + 1) arguments").font(.caption).foregroundStyle(.secondary)
                        Text(t.sensitiveArguments.isEmpty ? "(none)" : t.sensitiveArguments).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                        Text("Query \(index + 1) result").font(.caption).foregroundStyle(.secondary)
                        Text(t.sensitiveResult.isEmpty ? "(none)" : t.sensitiveResult).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                    }
                }
                Button("Hide") { revealed = false }
            }
        }
    }
}
#endif
