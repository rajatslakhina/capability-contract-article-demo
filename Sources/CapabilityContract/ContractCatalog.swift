import Foundation

/// Realistic envelopes for the three backend shapes a 2026 iOS app actually has
/// behind one `LanguageModel` call site. The numbers are illustrative defaults
/// for the demo, not vendor specifications — the point of the type is that your
/// team writes these down and tests against them.
public enum ContractCatalog {
    public static let onDevice = CapabilityEnvelope(
        backend: BackendIdentity(id: "on-device", displayName: "On-device model"),
        privacyTier: .onDevice,
        contextBudgetTokens: 4_096,
        maxOutputTokens: 1_024,
        toolCalling: .multiRound(maxRounds: 2),
        structuredOutput: .constrainedDecoding,
        streaming: .token,
        refusal: .typed,
        tokenizer: TokenizerProfile(name: "on-device-bpe", charactersPerToken: 3.6)
    )

    public static let privateCloud = CapabilityEnvelope(
        backend: BackendIdentity(id: "private-cloud", displayName: "Private Cloud Compute"),
        privacyTier: .privateCloud,
        contextBudgetTokens: 32_768,
        maxOutputTokens: 4_096,
        toolCalling: .multiRound(maxRounds: 4),
        structuredOutput: .constrainedDecoding,
        streaming: .token,
        refusal: .typed,
        tokenizer: TokenizerProfile(name: "server-bpe", charactersPerToken: 3.9)
    )

    public static let hostedFrontier = CapabilityEnvelope(
        backend: BackendIdentity(id: "hosted-frontier", displayName: "Hosted frontier endpoint"),
        privacyTier: .thirdPartyHosted,
        contextBudgetTokens: 128_000,
        maxOutputTokens: 8_192,
        toolCalling: .singleRound,
        structuredOutput: .bestEffort,
        streaming: .chunk,
        refusal: .inBandText,
        tokenizer: TokenizerProfile(name: "vendor-sentencepiece", charactersPerToken: 4.4)
    )

    /// Most-private-first, which is the order most iOS teams actually want.
    public static let preferenceOrder: [CapabilityEnvelope] = [onDevice, privateCloud, hostedFrontier]
}

/// Sample call sites, each with a different shape of demand.
public enum SampleRequests {
    public static let inlineSummary = RequestRequirements(
        name: "Inline thread summary",
        renderedPromptCharacters: 9_000,
        reservedOutputTokens: 300,
        minimumStructuredOutput: .bestEffort,
        minimumStreaming: .token
    )

    public static let structuredExtraction = RequestRequirements(
        name: "Structured receipt extraction",
        renderedPromptCharacters: 26_000,
        reservedOutputTokens: 900,
        minimumStructuredOutput: .constrainedDecoding,
        minimumStreaming: .wholeResponse,
        requiresTypedRefusal: true
    )

    public static let agenticTriage = RequestRequirements(
        name: "Agentic inbox triage",
        renderedPromptCharacters: 140_000,
        reservedOutputTokens: 1_200,
        toolRounds: 3,
        minimumStructuredOutput: .constrainedDecoding,
        minimumStreaming: .chunk,
        requiresTypedRefusal: true
    )

    public static let pinnedHealthNote = RequestRequirements(
        name: "Health note rewrite (pinned on-device)",
        renderedPromptCharacters: 21_000,
        reservedOutputTokens: 600,
        minimumStructuredOutput: .bestEffort,
        minimumStreaming: .token,
        maximumPrivacyTier: .onDevice
    )

    public static let all: [RequestRequirements] = [
        inlineSummary, structuredExtraction, agenticTriage, pinnedHealthNote
    ]
}
