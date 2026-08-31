import XCTest
@testable import CapabilityContract

final class TokenizerProfileTests: XCTestCase {

    func testSamePromptCostsDifferentTokensOnDifferentBackends() {
        // The load-bearing claim of the whole library: one rendered prompt is not
        // one token count. A shared call site does not share a tokenizer.
        let characters = 26_000
        let onDevice = ContractCatalog.onDevice.tokenizer.estimatedTokens(forCharacters: characters)
        let hosted = ContractCatalog.hostedFrontier.tokenizer.estimatedTokens(forCharacters: characters)

        XCTAssertEqual(onDevice, 7_223)
        XCTAssertEqual(hosted, 5_910)
        XCTAssertNotEqual(onDevice, hosted)
    }

    func testDegenerateRatiosAreClampedRatherThanCrashing() {
        XCTAssertEqual(TokenizerProfile(name: "zero", charactersPerToken: 0).charactersPerToken, 0.5)
        XCTAssertEqual(TokenizerProfile(name: "negative", charactersPerToken: -4).charactersPerToken, 0.5)
        XCTAssertEqual(TokenizerProfile(name: "nan", charactersPerToken: .nan).charactersPerToken, 4.0)
        XCTAssertEqual(
            TokenizerProfile(name: "inf", charactersPerToken: .infinity).charactersPerToken, 4.0
        )
    }

    func testEmptyPromptCostsNothing() {
        XCTAssertEqual(TokenizerProfile(name: "t", charactersPerToken: 4).estimatedTokens(forCharacters: 0), 0)
        XCTAssertEqual(TokenizerProfile(name: "t", charactersPerToken: 4).estimatedTokens(forCharacters: -10), 0)
    }
}

final class ContractCheckerTests: XCTestCase {

    private func envelope(
        context: Int = 4_096,
        maxOutput: Int = 1_024,
        tools: ToolCallingSemantics = .multiRound(maxRounds: 2),
        structured: StructuredOutputGuarantee = .constrainedDecoding,
        streaming: StreamingGranularity = .token,
        refusal: RefusalReporting = .typed,
        tier: PrivacyTier = .onDevice,
        charactersPerToken: Double = 4.0
    ) -> CapabilityEnvelope {
        CapabilityEnvelope(
            backend: BackendIdentity(id: "test", displayName: "Test"),
            privacyTier: tier,
            contextBudgetTokens: context,
            maxOutputTokens: maxOutput,
            toolCalling: tools,
            structuredOutput: structured,
            streaming: streaming,
            refusal: refusal,
            tokenizer: TokenizerProfile(name: "test", charactersPerToken: charactersPerToken)
        )
    }

    func testExactBudgetBoundaryIsSatisfied() {
        // 4000 characters at 4.0 chars/token = 1000 tokens; budget = 2000 - 1000.
        let request = RequestRequirements(
            name: "boundary", renderedPromptCharacters: 4_000, reservedOutputTokens: 1_000
        )
        let evaluation = ContractChecker.evaluate(request, against: envelope(context: 2_000))
        XCTAssertEqual(evaluation.estimatedPromptTokens, 1_000)
        XCTAssertEqual(evaluation.promptBudget, 1_000)
        XCTAssertTrue(evaluation.isSatisfied)
    }

    func testOneCharacterPastTheBoundaryOverflows() {
        let request = RequestRequirements(
            name: "over", renderedPromptCharacters: 4_001, reservedOutputTokens: 1_000
        )
        let evaluation = ContractChecker.evaluate(request, against: envelope(context: 2_000))
        XCTAssertEqual(evaluation.estimatedPromptTokens, 1_001)
        XCTAssertEqual(evaluation.violations.count, 1)
        guard case .contextOverflow(let estimated, let budget, _) = evaluation.violations[0] else {
            return XCTFail("expected a context overflow, got \(evaluation.violations)")
        }
        XCTAssertEqual(estimated - budget, 1)
    }

    func testReservationLargerThanTheWholeWindowClampsBudgetToZero() {
        let request = RequestRequirements(
            name: "greedy", renderedPromptCharacters: 100, reservedOutputTokens: 99_999
        )
        let evaluation = ContractChecker.evaluate(request, against: envelope())
        XCTAssertEqual(evaluation.promptBudget, 0, "prompt budget must never go negative")
        XCTAssertNil(evaluation.budgetUtilisation)
        XCTAssertTrue(evaluation.violations.contains { if case .outputReservationTooLarge = $0 { return true }; return false })
    }

    func testEveryDimensionIsReportedIndependently() {
        let request = RequestRequirements(
            name: "everything",
            renderedPromptCharacters: 400_000,
            reservedOutputTokens: 99_999,
            toolRounds: 9,
            minimumStructuredOutput: .constrainedDecoding,
            minimumStreaming: .token,
            requiresTypedRefusal: true,
            maximumPrivacyTier: .onDevice
        )
        let hostile = envelope(
            tools: .unsupported,
            structured: .none,
            streaming: .wholeResponse,
            refusal: .inBandText,
            tier: .thirdPartyHosted
        )
        let evaluation = ContractChecker.evaluate(request, against: hostile)
        XCTAssertEqual(evaluation.violations.count, 7, "all seven contract dimensions should report")
    }

    func testUnsupportedToolCallingOffersZeroRounds() {
        XCTAssertEqual(ToolCallingSemantics.unsupported.availableRounds, 0)
        XCTAssertEqual(ToolCallingSemantics.singleRound.availableRounds, 1)
        XCTAssertEqual(ToolCallingSemantics.multiRound(maxRounds: 4).availableRounds, 4)
        XCTAssertEqual(ToolCallingSemantics.multiRound(maxRounds: -3).availableRounds, 0)
    }
}

final class DegradationPlannerTests: XCTestCase {

    private func plan(
        _ request: RequestRequirements,
        _ envelope: CapabilityEnvelope,
        _ policy: DegradationPolicy
    ) -> DegradationOutcome {
        DegradationPlanner.plan(
            for: ContractChecker.evaluate(request, against: envelope),
            requirements: request,
            envelope: envelope,
            policy: policy
        )
    }

    func testPrivacyViolationIsNeverDegradable() {
        let pinned = RequestRequirements(
            name: "pinned",
            renderedPromptCharacters: 100,
            reservedOutputTokens: 10,
            maximumPrivacyTier: .onDevice
        )
        let outcome = plan(pinned, ContractCatalog.hostedFrontier, .pragmatic)
        guard case .blocked(let reason) = outcome else {
            return XCTFail("privacy must be a hard block, got \(outcome)")
        }
        XCTAssertTrue(reason.contains("privacy tier"))
        XCTAssertFalse(
            ContractViolation.privacyTierExceeded(required: .onDevice, offered: .thirdPartyHosted)
                .isDegradable
        )
    }

    func testTruncationIsRefusedOnceItExceedsTheAllowance() {
        let outcome = plan(SampleRequests.pinnedHealthNote, ContractCatalog.onDevice, .pragmatic)
        guard case .blocked(let reason) = outcome else {
            return XCTFail("expected a blocked outcome, got \(outcome)")
        }
        XCTAssertTrue(reason.contains("2338"), reason)
        XCTAssertTrue(reason.contains("1458"), reason)
    }

    func testStrictPolicyRefusesEveryLossyTrade() {
        let outcome = plan(SampleRequests.agenticTriage, ContractCatalog.privateCloud, .strict)
        guard case .blocked(let reason) = outcome else {
            return XCTFail("expected strict policy to block, got \(outcome)")
        }
        XCTAssertTrue(reason.contains("policy forbids lossy truncation"), reason)
    }

    func testProseOnlyBackendCannotBeValidatedIntoASchema() {
        let request = RequestRequirements(
            name: "schema", renderedPromptCharacters: 100, reservedOutputTokens: 10,
            minimumStructuredOutput: .constrainedDecoding
        )
        let proseOnly = CapabilityEnvelope(
            backend: BackendIdentity(id: "prose", displayName: "Prose"),
            privacyTier: .onDevice,
            contextBudgetTokens: 8_000, maxOutputTokens: 1_000,
            toolCalling: .unsupported, structuredOutput: .none,
            streaming: .token, refusal: .typed,
            tokenizer: TokenizerProfile(name: "t", charactersPerToken: 4)
        )
        guard case .blocked(let reason) = plan(request, proseOnly, .pragmatic) else {
            return XCTFail("prose-only structured output must be a wall")
        }
        XCTAssertTrue(reason.contains("cannot manufacture a schema"), reason)
    }

    func testWholeResponseBackendCannotFakeIncrementalStreaming() {
        let request = RequestRequirements(
            name: "stream", renderedPromptCharacters: 100, reservedOutputTokens: 10,
            minimumStreaming: .token
        )
        let batch = CapabilityEnvelope(
            backend: BackendIdentity(id: "batch", displayName: "Batch"),
            privacyTier: .onDevice,
            contextBudgetTokens: 8_000, maxOutputTokens: 1_000,
            toolCalling: .unsupported, structuredOutput: .constrainedDecoding,
            streaming: .wholeResponse, refusal: .typed,
            tokenizer: TokenizerProfile(name: "t", charactersPerToken: 4)
        )
        guard case .blocked(let reason) = plan(request, batch, .pragmatic) else {
            return XCTFail("whole-response streaming must be a wall")
        }
        XCTAssertTrue(reason.contains("no incremental signal"), reason)
    }

    func testLosslessCompensationsSurviveAStrictPolicy() {
        // 2_000 exceeds the on-device max output of 1_024 without exhausting the
        // 4_096-token window, so this isolates the two lossless compensations.
        let request = RequestRequirements(
            name: "tools", renderedPromptCharacters: 100, reservedOutputTokens: 2_000,
            toolRounds: 3
        )
        guard case .degradable(let degradations) = plan(request, ContractCatalog.onDevice, .strict) else {
            return XCTFail("lossless compensations must survive a strict policy")
        }
        XCTAssertEqual(degradations.count, 2)
        XCTAssertTrue(degradations.contains(.reduceOutputReservation(to: 1_024)))
        XCTAssertTrue(degradations.contains(.appDrivenToolLoop(rounds: 1)))
        XCTAssertTrue(degradations.allSatisfy { !$0.isLossy })
    }

    func testCleanRequestNeedsNoDegradation() {
        XCTAssertEqual(plan(SampleRequests.inlineSummary, ContractCatalog.onDevice, .strict), .notNeeded)
    }
}

final class CapabilityRouterTests: XCTestCase {

    func testEmptyRegistryRefusesInsteadOfCrashing() {
        let decision = CapabilityRouter(candidates: [], policy: .pragmatic)
            .route(SampleRequests.inlineSummary)
        XCTAssertNil(decision.chosenBackend)
        XCTAssertTrue(decision.audit.isEmpty)
        guard case .refused(let reason) = decision.result else { return XCTFail("expected refusal") }
        XCTAssertEqual(reason, "no backends registered")
    }

    func testMostPrivateBackendWinsWhenItFits() {
        let decision = CapabilityRouter(candidates: ContractCatalog.preferenceOrder, policy: .pragmatic)
            .route(SampleRequests.inlineSummary)
        XCTAssertEqual(decision.chosenBackend?.id, "on-device")
        XCTAssertTrue(decision.degradations.isEmpty)
        XCTAssertEqual(decision.audit.count, 3)
        XCTAssertEqual(decision.audit[0].verdict, .admittedClean)
        XCTAssertEqual(decision.audit[1].verdict, .notReached)
        XCTAssertEqual(decision.audit[2].verdict, .notReached)
    }

    func testOverflowFallsThroughToTheNextTierWithAFullAuditTrail() {
        let decision = CapabilityRouter(candidates: ContractCatalog.preferenceOrder, policy: .pragmatic)
            .route(SampleRequests.structuredExtraction)
        XCTAssertEqual(decision.chosenBackend?.id, "private-cloud")
        guard case .rejected(let violations, _) = decision.audit[0].verdict else {
            return XCTFail("on-device should have been rejected and recorded")
        }
        XCTAssertEqual(violations.count, 1)
        XCTAssertEqual(decision.audit[0].estimatedPromptTokens, 7_223)
        XCTAssertEqual(decision.audit[0].promptBudget, 3_196)
    }

    func testTheSameRequestGetsOppositeAnswersUnderTwoPolicies() {
        let pragmatic = CapabilityRouter(candidates: ContractCatalog.preferenceOrder, policy: .pragmatic)
            .route(SampleRequests.agenticTriage)
        XCTAssertEqual(pragmatic.chosenBackend?.id, "private-cloud")
        XCTAssertEqual(pragmatic.degradations, [.truncatePrompt(tokens: 4_330)])
        XCTAssertTrue(pragmatic.degradations.contains { $0.isLossy })

        let strict = CapabilityRouter(candidates: ContractCatalog.preferenceOrder, policy: .strict)
            .route(SampleRequests.agenticTriage)
        XCTAssertNil(strict.chosenBackend)
        XCTAssertEqual(strict.audit.count, 3)
        XCTAssertTrue(strict.audit.allSatisfy { !$0.isAdmitted })
    }

    func testAPinnedRequestThatDoesNotFitIsRefusedRatherThanWidened() {
        let decision = CapabilityRouter(candidates: ContractCatalog.preferenceOrder, policy: .pragmatic)
            .route(SampleRequests.pinnedHealthNote)
        XCTAssertNil(decision.chosenBackend, "a privacy-pinned request must never silently widen")
        for entry in decision.audit.dropFirst() {
            guard case .rejected(let violations, _) = entry.verdict else {
                return XCTFail("expected every wider tier to be rejected")
            }
            XCTAssertTrue(violations.contains { if case .privacyTierExceeded = $0 { return true }; return false })
        }
    }
}
