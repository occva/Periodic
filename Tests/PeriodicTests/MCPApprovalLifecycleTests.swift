import Foundation
import Testing
@testable import Periodic

@MainActor
struct MCPApprovalLifecycleTests {
    @Test func nativeRejectionReportsStaleMissingAndUnrefreshedRequestedIDs() async throws {
        let suiteName = "PeriodicTests.MCPApprovalLifecycle.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        #expect(services.initializationError == nil)
        let stale = try await register(in: services.mcpProposals)
        let unrequested = try await register(in: services.mcpProposals)
        _ = try await services.mcpProposals.reject(id: stale.id, reason: "External decision")
        await services.mcpServer.refreshPendingOperations()
        let unrefreshed = try await register(in: services.mcpProposals)
        let missingID = UUID()
        let requestedIDs = [stale.id, missingID, unrefreshed.id]

        let results = await services.mcpServer.rejectPending(operationIDs: requestedIDs)

        #expect(results.map(\.operationID) == requestedIDs)
        #expect(results.map(\.status) == [.rejected, .failed, .rejected])
        #expect(results[0].error != nil)
        #expect(results[1].error != nil)
        #expect(results[2].error == nil)
        #expect(services.mcpServer.pendingOperations.map(\.id) == [unrequested.id])
        await services.mcpServer.stop()
    }

    @Test func nativeApprovalReportsEveryRequestedStaleID() async throws {
        let suiteName = "PeriodicTests.MCPApprovalLifecycle.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        #expect(services.initializationError == nil)
        let stale = try await register(in: services.mcpProposals)
        _ = try await services.mcpProposals.reject(id: stale.id, reason: "External decision")
        await services.mcpServer.refreshPendingOperations()
        let requestedIDs = [stale.id, UUID()]

        let results = await services.mcpServer.approvePending(operationIDs: requestedIDs)

        #expect(results.map(\.operationID) == requestedIDs)
        #expect(results.map(\.status) == [.rejected, .failed])
        #expect(results.allSatisfy { $0.error != nil })
        #expect(services.mcpServer.pendingOperations.isEmpty)
    }

    @Test func stoppingWithoutAListenerStillRejectsPendingProposals() async throws {
        let suiteName = "PeriodicTests.MCPApprovalLifecycle.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let services = AppServices(inMemory: true, defaults: defaults)
        #expect(services.initializationError == nil)
        let pending = try await register(in: services.mcpProposals)

        await services.mcpServer.stop()

        let decided = try await services.mcpProposals.operation(id: pending.id)
        #expect(decided.status == .rejected)
        #expect(decided.rejectionReason == "MCP_SERVER_STOPPED")
        #expect(!services.mcpServer.isRunning)
        #expect(services.mcpServer.pendingOperations.isEmpty)
    }

    private func register(in registry: MCPProposalRegistry) async throws -> MCPMutationOperation {
        try await registry.register(
            clientID: UUID(),
            clientName: "Approval Lifecycle Tests",
            tool: .prepareCreateTemplateCategory,
            idempotencyKey: UUID(),
            payload: Data(),
            payloadDigest: UUID().uuidString,
            summary: "Pending test proposal",
            beforeDetails: [],
            afterDetails: [],
            impactDetails: [],
            warnings: [],
            expiresAt: .now.addingTimeInterval(60)
        ).operation
    }
}
