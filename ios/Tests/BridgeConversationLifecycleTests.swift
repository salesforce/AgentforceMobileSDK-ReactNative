/*
 * Copyright (c) 2024-present, salesforce.com, inc. All rights reserved.
 */

import XCTest

final class BridgeConversationLifecycleTests: XCTestCase {
    @MainActor
    func testRejectsOverlappingOperationsAcrossSuspension() async throws {
        let lifecycle = BridgeConversationLifecycle()
        let entered = expectation(description: "First operation suspended")
        var finish: CheckedContinuation<Void, Never>?
        let first = Task { @MainActor in
            try await lifecycle.perform {
                await withCheckedContinuation { continuation in
                    finish = continuation
                    entered.fulfill()
                }
                return "first"
            }
        }
        await fulfillment(of: [entered], timeout: 2)

        var overlappingOperationRan = false
        for _ in 0..<2 {
            do {
                try await lifecycle.perform { overlappingOperationRan = true }
                XCTFail("An overlapping launch, close, or restart must reject")
            } catch {
                XCTAssertEqual((error as NSError).code, 1002)
            }
        }
        XCTAssertFalse(overlappingOperationRan)

        finish?.resume()
        let result = try await first.value
        XCTAssertEqual(result, "first")
        let next = try await lifecycle.perform { "next" }
        XCTAssertEqual(next, "next")
    }

    @MainActor
    func testFailureDoesNotBlockRetry() async throws {
        let lifecycle = BridgeConversationLifecycle()
        do {
            try await lifecycle.perform { throw CancellationError() }
            XCTFail("The original error must propagate")
        } catch is CancellationError {
            // Expected: a failed end operation must reach the caller.
        }
        let result = try await lifecycle.perform { true }
        XCTAssertTrue(result)
    }

    @MainActor
    func testVisiblePresentationRemainsClosableAfterConversationCleanup() async throws {
        let lifecycle = BridgeConversationLifecycle()
        let presentationID = UUID()
        var conversationID: UUID? = UUID()
        lifecycle.setPresentation(presentationID)

        // Reset/reconfiguration releases conversation state without replacing
        // the visible controller. Its close callback must still run afterward.
        try await lifecycle.perform { conversationID = nil }
        XCTAssertNil(conversationID)
        var dismissed = false
        await lifecycle.performForPresentation(presentationID) { dismissed = true }
        XCTAssertTrue(dismissed)
    }

    @MainActor
    func testOutgoingPresentationCannotDismissReplacement() async {
        let lifecycle = BridgeConversationLifecycle()
        let outgoing = UUID()
        let replacement = UUID()
        lifecycle.setPresentation(outgoing)
        lifecycle.setPresentation(nil)
        // Each presentation has a new identity, including a relaunch of the
        // same conversation. A late callback from the old view must be ignored.
        lifecycle.setPresentation(replacement)

        var dismissed = false
        await lifecycle.performForPresentation(outgoing) { dismissed = true }
        XCTAssertFalse(dismissed)
        await lifecycle.performForPresentation(replacement) { dismissed = true }
        XCTAssertTrue(dismissed)
    }

    @MainActor
    func testDismissedPresentationCallbackIsIgnored() async {
        let lifecycle = BridgeConversationLifecycle()
        let presentationID = UUID()
        lifecycle.setPresentation(presentationID)
        lifecycle.setPresentation(nil)

        var dismissed = false
        await lifecycle.performForPresentation(presentationID) { dismissed = true }
        XCTAssertFalse(dismissed)
    }
}
