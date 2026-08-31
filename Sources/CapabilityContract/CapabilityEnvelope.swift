import Foundation

/// Where a backend physically runs. Ordered from most to least private.
///
/// This is deliberately a total order: a request that declares
/// `maximumPrivacyTier == .privateCloud` may run on-device, but a request
/// pinned to `.onDevice` may never be widened. Privacy is the one dimension
/// in this model with no degradation path — see `DegradationPlanner`.
public enum PrivacyTier: Int, Sendable, Comparable, CaseIterable, Codable {
    case onDevice = 0
    case privateCloud = 1
    case thirdPartyHosted = 2

    public static func < (lhs: PrivacyTier, rhs: PrivacyTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .onDevice: return "On-device"
        case .privateCloud: return "Private Cloud Compute"
        case .thirdPartyHosted: return "Third-party hosted"
        }
    }
}

/// What a backend does when it is handed tools.
public enum ToolCallingSemantics: Sendable, Equatable, Codable {
    /// The backend ignores tools entirely.
    case unsupported
    /// The backend will call a tool once and then must be re-prompted by the app.
    case singleRound
    /// The backend runs its own tool loop, bounded by `maxRounds`.
    case multiRound(maxRounds: Int)

    /// The number of tool rounds the backend can complete without app intervention.
    public var availableRounds: Int {
        switch self {
        case .unsupported: return 0
        case .singleRound: return 1
        case .multiRound(let maxRounds): return max(0, maxRounds)
        }
    }
}

/// How hard a backend's structured-output promise actually is.
public enum StructuredOutputGuarantee: Int, Sendable, Comparable, Codable {
    /// No schema support. You are parsing prose.
    case none = 0
    /// The backend is prompted toward a schema and usually complies.
    case bestEffort = 1
    /// The decoder is constrained by the grammar; non-conforming output is unrepresentable.
    case constrainedDecoding = 2

    public static func < (lhs: StructuredOutputGuarantee, rhs: StructuredOutputGuarantee) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .none: return "none"
        case .bestEffort: return "best-effort"
        case .constrainedDecoding: return "constrained decoding"
        }
    }
}

/// The smallest unit a backend will emit while streaming.
public enum StreamingGranularity: Int, Sendable, Comparable, Codable {
    case wholeResponse = 0
    case chunk = 1
    case token = 2

    public static func < (lhs: StreamingGranularity, rhs: StreamingGranularity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .wholeResponse: return "whole response"
        case .chunk: return "chunk"
        case .token: return "token"
        }
    }
}

/// How a refusal reaches your code.
public enum RefusalReporting: Sendable, Equatable, Codable {
    /// A typed error or metadata flag your code can branch on.
    case typed
    /// A refusal arrives as ordinary generated text and is indistinguishable
    /// from an answer without a classifier.
    case inBandText
}

/// A tokenizer identity plus the average characters-per-token this backend bills at.
///
/// The ratio exists because the same rendered prompt is *not* the same number of
/// tokens on two backends. Sharing one call site across backends does not share
/// their tokenizers, and the difference lands on the context budget.
public struct TokenizerProfile: Sendable, Hashable, Codable {
    public let name: String
    public let charactersPerToken: Double

    /// - Parameter charactersPerToken: clamped to a floor of 0.5 so a malformed
    ///   profile can never produce a divide-by-zero or a negative token estimate.
    public init(name: String, charactersPerToken: Double) {
        self.name = name
        self.charactersPerToken = charactersPerToken.isFinite
            ? Swift.max(0.5, charactersPerToken)
            : 4.0
    }

    /// Token estimate for a rendered prompt of `characters` characters, rounded up.
    public func estimatedTokens(forCharacters characters: Int) -> Int {
        guard characters > 0 else { return 0 }
        return Int((Double(characters) / charactersPerToken).rounded(.up))
    }
}

public struct BackendIdentity: Sendable, Hashable, Codable {
    public let id: String
    public let displayName: String

    public init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

/// The declared, testable capability envelope for one backend.
///
/// This is the artifact the protocol does not give you: a value that states,
/// per backend, what the call site is actually allowed to assume.
public struct CapabilityEnvelope: Sendable, Identifiable {
    public let backend: BackendIdentity
    public let privacyTier: PrivacyTier
    public let contextBudgetTokens: Int
    public let maxOutputTokens: Int
    public let toolCalling: ToolCallingSemantics
    public let structuredOutput: StructuredOutputGuarantee
    public let streaming: StreamingGranularity
    public let refusal: RefusalReporting
    public let tokenizer: TokenizerProfile

    public var id: String { backend.id }

    public init(
        backend: BackendIdentity,
        privacyTier: PrivacyTier,
        contextBudgetTokens: Int,
        maxOutputTokens: Int,
        toolCalling: ToolCallingSemantics,
        structuredOutput: StructuredOutputGuarantee,
        streaming: StreamingGranularity,
        refusal: RefusalReporting,
        tokenizer: TokenizerProfile
    ) {
        self.backend = backend
        self.privacyTier = privacyTier
        self.contextBudgetTokens = max(0, contextBudgetTokens)
        self.maxOutputTokens = max(0, maxOutputTokens)
        self.toolCalling = toolCalling
        self.structuredOutput = structuredOutput
        self.streaming = streaming
        self.refusal = refusal
        self.tokenizer = tokenizer
    }

    /// Input tokens left for the prompt once the reservation for output is taken
    /// out of the shared window. Never negative.
    public func promptBudget(reservingOutputTokens reserved: Int) -> Int {
        max(0, contextBudgetTokens - max(0, reserved))
    }
}
