#if canImport(SwiftUI)
import SwiftUI
import CapabilityContract

/// The demo screen: pick a call site, pick a degradation policy, and read the
/// routing decision plus the full per-candidate audit trail that produced it.
public struct ContractRoutingView: View {
    @State private var selectedRequestIndex: Int = 0
    @State private var allowsLossy: Bool = true

    public init() {}

    private var requirements: RequestRequirements {
        let all = SampleRequests.all
        guard all.indices.contains(selectedRequestIndex) else { return SampleRequests.inlineSummary }
        return all[selectedRequestIndex]
    }

    private var policy: DegradationPolicy { allowsLossy ? .pragmatic : .strict }

    private var decision: RoutingDecision {
        CapabilityRouter(candidates: ContractCatalog.preferenceOrder, policy: policy)
            .route(requirements)
    }

    public var body: some View {
        NavigationStack {
            List {
                Section("Call site") {
                    Picker("Request", selection: $selectedRequestIndex) {
                        ForEach(Array(SampleRequests.all.enumerated()), id: \.offset) { index, request in
                            Text(request.name).tag(index)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section("Policy") {
                    Toggle("Allow lossy degradations", isOn: $allowsLossy)
                    Text(allowsLossy
                         ? "Pragmatic: truncation and text-classified refusals are permitted, and declared."
                         : "Strict: any shortfall that could change the answer is a routing failure.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Decision") {
                    decisionRow
                    ForEach(decision.degradations.indices, id: \.self) { index in
                        let degradation = decision.degradations[index]
                        Label {
                            Text(degradation.summary)
                        } icon: {
                            Image(systemName: degradation.isLossy
                                  ? "exclamationmark.triangle.fill" : "arrow.triangle.branch")
                                .foregroundStyle(degradation.isLossy ? .orange : .blue)
                        }
                        .font(.callout)
                    }
                }

                Section("Audit trail") {
                    ForEach(decision.audit) { entry in
                        auditRow(entry)
                    }
                }
            }
            .navigationTitle("Capability Contract")
        }
    }

    @ViewBuilder
    private var decisionRow: some View {
        switch decision.result {
        case .admitted(let backend, let degradations):
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(backend.displayName).font(.headline)
                    Text(degradations.isEmpty
                         ? "Contract satisfied with no compensation."
                         : "Admitted with \(degradations.count) declared degradation\(degradations.count == 1 ? "" : "s").")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: degradations.isEmpty ? "checkmark.seal.fill" : "checkmark.seal")
                    .foregroundStyle(degradations.isEmpty ? .green : .orange)
            }
        case .refused(let reason):
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Refused").font(.headline)
                    Text(reason).font(.footnote).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "xmark.seal.fill").foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private func auditRow(_ entry: RoutingAuditEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(entry.backend.displayName).font(.subheadline.weight(.semibold))
                Spacer()
                Text(entry.privacyTier.label).font(.caption2).foregroundStyle(.secondary)
            }
            switch entry.verdict {
            case .admittedClean:
                verdictLine("Satisfied", systemImage: "checkmark.circle.fill", tint: .green)
            case .admittedDegraded(let degradations):
                verdictLine("Admitted, degraded: \(degradations.map(\.summary).joined(separator: "; "))",
                            systemImage: "checkmark.circle", tint: .orange)
            case .rejected(let violations, let reason):
                verdictLine(reason, systemImage: "xmark.circle.fill", tint: .red)
                ForEach(violations.indices, id: \.self) { index in
                    Text("• \(violations[index].summary)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            case .notReached:
                verdictLine("Not reached — an earlier candidate was admitted.",
                            systemImage: "minus.circle", tint: .secondary)
            }
            if entry.promptBudget > 0 {
                Text("\(entry.estimatedPromptTokens) prompt tokens / \(entry.promptBudget) budget")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
    }

    private func verdictLine(_ text: String, systemImage: String, tint: Color) -> some View {
        Label {
            Text(text).font(.caption)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(tint)
        }
    }
}

#Preview {
    ContractRoutingView()
}
#endif
