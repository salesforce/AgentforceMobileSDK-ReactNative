/*
 * Copyright (c) 2024-present, salesforce.com, inc. All rights reserved.
 */

import Foundation

/// Main-actor isolation alone permits another bridge call to enter while an
/// operation awaits the SDK or a UIKit transition. Reject that overlapping work
/// rather than ending or presenting a conversation that is being replaced.
@MainActor
final class BridgeConversationLifecycle {
    private var isBusy = false
    private var presentationID: UUID?

    nonisolated init() {}

    /// Presentation ownership is independent of the client/conversation, which
    /// reset or reconfiguration can release while its controller remains visible.
    func setPresentation(_ id: UUID?) {
        presentationID = id
    }

    func performForPresentation(_ id: UUID, operation: () async -> Void) async {
        guard presentationID == id else { return }
        await operation()
    }

    func perform<T>(_ operation: () async throws -> T) async throws -> T {
        guard !isBusy else {
            throw NSError(
                domain: "AgentforceModule",
                code: 1002,
                userInfo: [NSLocalizedDescriptionKey: "A conversation operation is already in progress. Await it before trying again."]
            )
        }
        isBusy = true
        defer { isBusy = false }
        return try await operation()
    }
}
