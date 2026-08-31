import Foundation

/// What one call site actually needs, stated once, in backend-neutral terms.
///
/// Note that the prompt is measured in **characters**, not tokens. Tokens are a
/// property of the backend, not of the request — asking the request to declare a
/// token count would bake one backend's tokenizer into every routing decision.
public struct RequestRequirements: Sendable {
    public let name: String
    public let renderedPromptCharacters: Int
    public let reservedOutputTokens: Int
    public let toolRounds: Int
    public let minimumStructuredOutput: StructuredOutputGuarantee
    public let minimumStreaming: StreamingGranularity
    public let requiresTypedRefusal: Bool
    /// The least private tier this request may run on.
    public let maximumPrivacyTier: PrivacyTier

    public init(
        name: String,
        renderedPromptCharacters: Int,
        reservedOutputTokens: Int,
        toolRounds: Int = 0,
        minimumStructuredOutput: StructuredOutputGuarantee = .none,
        minimumStreaming: StreamingGranularity = .wholeResponse,
        requiresTypedRefusal: Bool = false,
        maximumPrivacyTier: PrivacyTier = .thirdPartyHosted
    ) {
        self.name = name
        self.renderedPromptCharacters = max(0, renderedPromptCharacters)
        self.reservedOutputTokens = max(0, reservedOutputTokens)
        self.toolRounds = max(0, toolRounds)
        self.minimumStructuredOutput = minimumStructuredOutput
        self.minimumStreaming = minimumStreaming
        self.requiresTypedRefusal = requiresTypedRefusal
        self.maximumPrivacyTier = maximumPrivacyTier
    }
}

/// A single, specific way a backend fails to honour a request.
///
/// Each case carries both sides of the comparison so a violation is readable in a
/// log without re-deriving it from the envelope.
public enum ContractViolation: Sendable, Equatable {
    case contextOverflow(estimatedPromptTokens: Int, promptBudget: Int, tokenizer: String)
    case outputReservationTooLarge(reserved: Int, maxOutput: Int)
    case insufficientToolRounds(required: Int, available: Int)
    case weakerStructuredOutput(required: StructuredOutputGuarantee, offered: StructuredOutputGuarantee)
    case coarserStreaming(required: StreamingGranularity, offered: StreamingGranularity)
    case untypedRefusal
    case privacyTierExceeded(required: PrivacyTier, offered: PrivacyTier)

    /// Whether this violation can ever be traded away by a degradation.
    ///
    /// Privacy is the deliberate `false`: no amount of app-side work turns a
    /// third-party endpoint into an on-device one, so it is a hard route failure
    /// rather than a quality trade.
    public var isDegradable: Bool {
        switch self {
        case .privacyTierExceeded: return false
        case .contextOverflow, .outputReservationTooLarge, .insufficientToolRounds,
             .weakerStructuredOutput, .coarserStreaming, .untypedRefusal:
            return true
        }
    }

    public var summary: String {
        switch self {
        case .contextOverflow(let estimated, let budget, let tokenizer):
            return "context overflow: \(estimated) prompt tokens (\(tokenizer)) vs \(budget) budget"
        case .outputReservationTooLarge(let reserved, let maxOutput):
            return "output reservation \(reserved) exceeds max output \(maxOutput)"
        case .insufficientToolRounds(let required, let available):
            return "needs \(required) tool rounds, backend runs \(available)"
        case .weakerStructuredOutput(let required, let offered):
            return "structured output \(offered.label) is weaker than required \(required.label)"
        case .coarserStreaming(let required, let offered):
            return "streaming \(offered.label) is coarser than required \(required.label)"
        case .untypedRefusal:
            return "refusals arrive as in-band text, not a typed signal"
        case .privacyTierExceeded(let required, let offered):
            return "privacy tier \(offered.label) exceeds pinned \(required.label)"
        }
    }
}

/// The result of measuring one request against one envelope.
public struct ContractEvaluation: Sendable {
    public let backend: BackendIdentity
    public let estimatedPromptTokens: Int
    public let promptBudget: Int
    public let violations: [ContractViolation]

    public var isSatisfied: Bool { violations.isEmpty }

    /// Fraction of the prompt budget this request consumes. `nil` when the
    /// backend declares no usable budget at all, which is a violation anyway.
    public var budgetUtilisation: Double? {
        guard promptBudget > 0 else { return nil }
        return Double(estimatedPromptTokens) / Double(promptBudget)
    }
}

/// Measures a request against an envelope. Pure, synchronous, and total —
/// every dimension of the envelope is checked on every call, so adding a
/// capability to `CapabilityEnvelope` without checking it here is a compile error
/// waiting in `ContractChecker.evaluate`.
public enum ContractChecker {
    public static func evaluate(
        _ requirements: RequestRequirements,
        against envelope: CapabilityEnvelope
    ) -> ContractEvaluation {
        var violations: [ContractViolation] = []

        let promptTokens = envelope.tokenizer.estimatedTokens(
            forCharacters: requirements.renderedPromptCharacters
        )
        let budget = envelope.promptBudget(reservingOutputTokens: requirements.reservedOutputTokens)

        if promptTokens > budget {
            violations.append(.contextOverflow(
                estimatedPromptTokens: promptTokens,
                promptBudget: budget,
                tokenizer: envelope.tokenizer.name
            ))
        }

        if requirements.reservedOutputTokens > envelope.maxOutputTokens {
            violations.append(.outputReservationTooLarge(
                reserved: requirements.reservedOutputTokens,
                maxOutput: envelope.maxOutputTokens
            ))
        }

        let availableRounds = envelope.toolCalling.availableRounds
        if requirements.toolRounds > availableRounds {
            violations.append(.insufficientToolRounds(
                required: requirements.toolRounds,
                available: availableRounds
            ))
        }

        if envelope.structuredOutput < requirements.minimumStructuredOutput {
            violations.append(.weakerStructuredOutput(
                required: requirements.minimumStructuredOutput,
                offered: envelope.structuredOutput
            ))
        }

        if envelope.streaming < requirements.minimumStreaming {
            violations.append(.coarserStreaming(
                required: requirements.minimumStreaming,
                offered: envelope.streaming
            ))
        }

        if requirements.requiresTypedRefusal && envelope.refusal == .inBandText {
            violations.append(.untypedRefusal)
        }

        if envelope.privacyTier > requirements.maximumPrivacyTier {
            violations.append(.privacyTierExceeded(
                required: requirements.maximumPrivacyTier,
                offered: envelope.privacyTier
            ))
        }

        return ContractEvaluation(
            backend: envelope.backend,
            estimatedPromptTokens: promptTokens,
            promptBudget: budget,
            violations: violations
        )
    }
}
