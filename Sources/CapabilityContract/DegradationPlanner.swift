import Foundation

/// A named, app-side compensation for a capability the backend does not have.
///
/// Every case is work you are choosing to do *instead of* silently discovering
/// the gap in production. The point is not that degradation is free — it is that
/// it is declared.
public enum Degradation: Sendable, Equatable {
    /// Drop `tokens` of prompt before the call. Lossy: something in the prompt goes away.
    case truncatePrompt(tokens: Int)
    /// Lower the output reservation to what the backend will actually emit.
    case reduceOutputReservation(to: Int)
    /// Run the tool loop in the app instead of inside the backend.
    case appDrivenToolLoop(rounds: Int)
    /// Parse and validate the response against the schema in-app, with a retry budget.
    case validateSchemaInApp(retries: Int)
    /// Split a coarser stream unit into finer display units on a timer.
    /// Cosmetic only: it does not move time-to-first-content one millisecond.
    case repaceStreamCosmetically
    /// Classify refusals out of free text because the backend will not type them.
    case classifyRefusalFromText

    /// Whether adopting this degradation changes what the user sees.
    ///
    /// `truncatePrompt` and `classifyRefusalFromText` are the two that can change
    /// the answer itself; the rest move work without moving the result.
    public var isLossy: Bool {
        switch self {
        case .truncatePrompt, .classifyRefusalFromText, .repaceStreamCosmetically: return true
        case .reduceOutputReservation, .appDrivenToolLoop, .validateSchemaInApp:
            return false
        }
    }

    public var summary: String {
        switch self {
        case .truncatePrompt(let tokens): return "truncate prompt by \(tokens) tokens"
        case .reduceOutputReservation(let to): return "reduce output reservation to \(to)"
        case .appDrivenToolLoop(let rounds): return "run \(rounds) tool rounds in-app"
        case .validateSchemaInApp(let retries): return "validate schema in-app (\(retries) retries)"
        case .repaceStreamCosmetically: return "repace stream cosmetically (display only)"
        case .classifyRefusalFromText: return "classify refusal from response text"
        }
    }
}

/// How much the app is willing to compensate for a backend's shortfall.
public struct DegradationPolicy: Sendable {
    /// Allow degradations that can change the answer the user sees.
    public let allowsLossy: Bool
    /// The largest share of the prompt that may be truncated away, 0...1.
    public let maximumTruncationFraction: Double
    /// Retry budget handed to in-app schema validation.
    public let schemaRetryBudget: Int

    public init(
        allowsLossy: Bool,
        maximumTruncationFraction: Double = 0.25,
        schemaRetryBudget: Int = 2
    ) {
        self.allowsLossy = allowsLossy
        self.maximumTruncationFraction = min(1.0, max(0.0, maximumTruncationFraction))
        self.schemaRetryBudget = max(0, schemaRetryBudget)
    }

    /// No lossy trade is permitted: any shortfall that could change the answer
    /// is a routing failure. Lossless compensations — an in-app tool loop,
    /// in-app schema validation, a lowered output reservation — still apply,
    /// because none of them changes what the user ends up reading.
    public static let strict = DegradationPolicy(allowsLossy: false, maximumTruncationFraction: 0)
    /// Compensate where compensation is honest, and say so.
    public static let pragmatic = DegradationPolicy(allowsLossy: true, maximumTruncationFraction: 0.25)
}

public enum DegradationOutcome: Sendable, Equatable {
    case notNeeded
    case degradable([Degradation])
    case blocked(reason: String)
}

/// Turns violations into either a declared list of compensations or an honest refusal.
public enum DegradationPlanner {
    public static func plan(
        for evaluation: ContractEvaluation,
        requirements: RequestRequirements,
        envelope: CapabilityEnvelope,
        policy: DegradationPolicy
    ) -> DegradationOutcome {
        guard !evaluation.violations.isEmpty else { return .notNeeded }

        if let hard = evaluation.violations.first(where: { !$0.isDegradable }) {
            return .blocked(reason: hard.summary)
        }

        var degradations: [Degradation] = []

        for violation in evaluation.violations {
            switch violation {
            case .contextOverflow(let estimated, let budget, _):
                let overflow = estimated - budget
                guard overflow > 0 else { continue }
                guard policy.allowsLossy else {
                    return .blocked(reason: "prompt overflows by \(overflow) tokens and policy forbids lossy truncation")
                }
                let allowance = Int((Double(estimated) * policy.maximumTruncationFraction).rounded(.down))
                guard overflow <= allowance else {
                    return .blocked(reason: "truncating \(overflow) tokens exceeds the \(allowance)-token truncation allowance")
                }
                degradations.append(.truncatePrompt(tokens: overflow))

            case .outputReservationTooLarge:
                degradations.append(.reduceOutputReservation(to: envelope.maxOutputTokens))

            case .insufficientToolRounds(let required, let available):
                degradations.append(.appDrivenToolLoop(rounds: required - available))

            case .weakerStructuredOutput(_, let offered):
                // Validation converts a silent malformation into a typed failure.
                // It cannot manufacture structure out of prose, so `.none` is a wall.
                guard offered >= .bestEffort else {
                    return .blocked(reason: "backend offers \(offered.label) structured output; in-app validation cannot manufacture a schema from prose")
                }
                degradations.append(.validateSchemaInApp(retries: policy.schemaRetryBudget))

            case .coarserStreaming(_, let offered):
                // You can always make a stream coarser and never finer. The only
                // honest option is cosmetic repacing, and only when *some*
                // incremental signal exists to repace.
                guard offered > .wholeResponse else {
                    return .blocked(reason: "backend emits one whole response; there is no incremental signal to repace")
                }
                guard policy.allowsLossy else {
                    return .blocked(reason: "streaming is coarser than required and policy forbids cosmetic repacing")
                }
                degradations.append(.repaceStreamCosmetically)

            case .untypedRefusal:
                guard policy.allowsLossy else {
                    return .blocked(reason: "refusals are untyped and policy forbids text classification")
                }
                degradations.append(.classifyRefusalFromText)

            case .privacyTierExceeded:
                // Unreachable: filtered by the isDegradable guard above. Kept explicit
                // so a new non-degradable case cannot be silently swallowed here.
                return .blocked(reason: violation.summary)
            }
        }

        return .degradable(degradations)
    }
}
