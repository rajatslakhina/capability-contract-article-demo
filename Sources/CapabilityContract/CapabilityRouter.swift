import Foundation

/// Why one candidate backend was or was not chosen.
public struct RoutingAuditEntry: Sendable, Identifiable {
    public enum Verdict: Sendable, Equatable {
        case admittedClean
        case admittedDegraded([Degradation])
        case rejected(violations: [ContractViolation], reason: String)
        /// A backend later in preference order was never measured because an
        /// earlier one already satisfied the contract cleanly.
        case notReached
    }

    public let backend: BackendIdentity
    public let privacyTier: PrivacyTier
    public let estimatedPromptTokens: Int
    public let promptBudget: Int
    public let verdict: Verdict

    public var id: String { backend.id }

    public var isAdmitted: Bool {
        switch verdict {
        case .admittedClean, .admittedDegraded: return true
        case .rejected, .notReached: return false
        }
    }
}

public struct RoutingDecision: Sendable {
    public enum Result: Sendable {
        case admitted(BackendIdentity, degradations: [Degradation])
        case refused(reason: String)
    }

    public let request: String
    public let result: Result
    /// One entry per candidate, in the order they were considered. This is the
    /// artifact that makes a routing decision reviewable after the fact.
    public let audit: [RoutingAuditEntry]

    public var chosenBackend: BackendIdentity? {
        if case .admitted(let backend, _) = result { return backend }
        return nil
    }

    public var degradations: [Degradation] {
        if case .admitted(_, let degradations) = result { return degradations }
        return []
    }
}

/// Routes a request to the first backend in preference order that can honour its
/// contract, cleanly if possible and degraded if the policy allows.
///
/// The ordering rule is deliberate: candidates are tried in the order given, and a
/// clean match always beats a degraded one *further down the list* — but never a
/// degraded match earlier in the list. Preference order is a product decision
/// (usually most-private-first); the checker only says what is possible.
public struct CapabilityRouter: Sendable {
    public let candidates: [CapabilityEnvelope]
    public let policy: DegradationPolicy

    public init(candidates: [CapabilityEnvelope], policy: DegradationPolicy) {
        self.candidates = candidates
        self.policy = policy
    }

    public func route(_ requirements: RequestRequirements) -> RoutingDecision {
        guard !candidates.isEmpty else {
            return RoutingDecision(
                request: requirements.name,
                result: .refused(reason: "no backends registered"),
                audit: []
            )
        }

        var audit: [RoutingAuditEntry] = []
        var admitted: RoutingDecision.Result?

        for envelope in candidates {
            if admitted != nil {
                audit.append(RoutingAuditEntry(
                    backend: envelope.backend,
                    privacyTier: envelope.privacyTier,
                    estimatedPromptTokens: 0,
                    promptBudget: 0,
                    verdict: .notReached
                ))
                continue
            }

            let evaluation = ContractChecker.evaluate(requirements, against: envelope)
            let outcome = DegradationPlanner.plan(
                for: evaluation,
                requirements: requirements,
                envelope: envelope,
                policy: policy
            )

            let verdict: RoutingAuditEntry.Verdict
            switch outcome {
            case .notNeeded:
                verdict = .admittedClean
                admitted = .admitted(envelope.backend, degradations: [])
            case .degradable(let degradations):
                verdict = .admittedDegraded(degradations)
                admitted = .admitted(envelope.backend, degradations: degradations)
            case .blocked(let reason):
                verdict = .rejected(violations: evaluation.violations, reason: reason)
            }

            audit.append(RoutingAuditEntry(
                backend: envelope.backend,
                privacyTier: envelope.privacyTier,
                estimatedPromptTokens: evaluation.estimatedPromptTokens,
                promptBudget: evaluation.promptBudget,
                verdict: verdict
            ))
        }

        let result = admitted ?? .refused(
            reason: "no registered backend can honour this contract under the current policy"
        )
        return RoutingDecision(request: requirements.name, result: result, audit: audit)
    }
}
