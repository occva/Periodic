import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class MCPServerController {
    static var defaultPort: Int {
        defaultPort(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    nonisolated static func defaultPort(bundleIdentifier: String?) -> Int {
        bundleIdentifier == "local.lhg.Periodic.dev" ? 49_374 : 49_373
    }

    private(set) var isRunning = false
    private(set) var error: PresentedError?
    private(set) var pendingOperations: [MCPMutationOperation] = []
    private(set) var pendingAuthorizationRequests: [MCPConnectionAuthorizationRequest] = []
    private(set) var authorizedClients: [MCPClientRecord] = []
    private(set) var port: Int
    private(set) var isEnabled: Bool

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let server: MCPHTTPServer
    @ObservationIgnored private unowned let services: AppServices
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var proposalGuard: ApplicationTerminationGuard.Operation?
    @ObservationIgnored private var lifecycleTask: Task<Void, Never>?
    @ObservationIgnored private var wantsRunning = false
    @ObservationIgnored private var runningPort: Int?
    @ObservationIgnored private var needsShutdown = false

    init(services: AppServices, defaults: UserDefaults) {
        self.defaults = defaults
        self.services = services
        server = MCPHTTPServer(services: services)
        let savedPort = defaults.integer(forKey: PreferenceKey.mcpPort)
        port = (1024...65535).contains(savedPort) ? savedPort : Self.defaultPort
        isEnabled = defaults.bool(forKey: PreferenceKey.mcpEnabled)
    }

    var endpoint: String { "http://127.0.0.1:\(port)/mcp" }
    private var oauthIssuer: String { "http://127.0.0.1:\(port)" }

    func startMonitoring() {
        guard monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshState()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
    }

    func refreshState() async {
        let previousRequestIDs = Set(pendingAuthorizationRequests.map(\.id))
        let authorizationRequests = await services.mcpOAuth.pendingRequests()
        pendingAuthorizationRequests = authorizationRequests
        if authorizationRequests.contains(where: { !previousRequestIDs.contains($0.id) }) {
            NSApp.activate(ignoringOtherApps: true)
        }
        do {
            authorizedClients = try await services.mcpAuthorization.clientRecords()
        } catch {
            authorizedClients = []
            self.error = PresentedError(error, title: "无法读取 MCP 授权应用")
        }
        await refreshPendingOperations()
    }

    func refreshPendingOperations() async {
        do {
            pendingOperations = try await services.mcpMutations.pendingOperations()
        } catch {
            pendingOperations = []
        }
        if pendingOperations.isEmpty, let proposalGuard {
            services.terminationGuard.endOperation(proposalGuard)
            self.proposalGuard = nil
        } else if !pendingOperations.isEmpty, proposalGuard == nil {
            proposalGuard = services.terminationGuard.beginOperation()
        }
    }

    func approve(operationID: UUID) async throws {
        _ = try await services.mcpMutations.approve(id: operationID)
        await refreshPendingOperations()
    }

    func reject(operationID: UUID) async throws {
        _ = try await services.mcpMutations.reject(id: operationID)
        await refreshPendingOperations()
    }

    func approvePending(operationIDs: [UUID]) async -> [MCPBatchOperationResult] {
        let tasks = operationIDs.map { operationID in
            Task { @MainActor [self] in
                do {
                    let decided = try await services.mcpMutations.approve(id: operationID)
                    return MCPBatchOperationResult(
                        operationID: operationID,
                        status: decided.status,
                        error: nil
                    )
                } catch {
                    return await batchFailure(operationID: operationID, error: error)
                }
            }
        }
        let results = await batchResults(from: tasks)
        await refreshPendingOperations()
        return results
    }

    func rejectPending(operationIDs: [UUID]) async -> [MCPBatchOperationResult] {
        let tasks = operationIDs.map { operationID in
            Task { @MainActor [self] in
                do {
                    let decided = try await services.mcpMutations.reject(id: operationID)
                    return MCPBatchOperationResult(
                        operationID: operationID,
                        status: decided.status,
                        error: nil
                    )
                } catch {
                    return await batchFailure(operationID: operationID, error: error)
                }
            }
        }
        let results = await batchResults(from: tasks)
        await refreshPendingOperations()
        return results
    }

    private func batchResults(
        from tasks: [Task<MCPBatchOperationResult, Never>]
    ) async -> [MCPBatchOperationResult] {
        var results: [MCPBatchOperationResult] = []
        results.reserveCapacity(tasks.count)
        for task in tasks { results.append(await task.value) }
        return results
    }

    private func batchFailure(operationID: UUID, error: any Error) async -> MCPBatchOperationResult {
        let businessError = services.mcpMutations.map(error)
        return MCPBatchOperationResult(
            operationID: operationID,
            status: (try? await services.mcpProposals.operation(id: operationID).status) ?? .failed,
            error: MCPErrorEnvelope(
                code: businessError.code,
                message: businessError.message,
                retryAfterMilliseconds: businessError.retryAfterMilliseconds
            )
        )
    }

    func approveAuthorization(requestID: UUID) async throws {
        try await services.mcpOAuth.approve(requestID: requestID, issuer: oauthIssuer)
        await refreshState()
    }

    func rejectAuthorization(requestID: UUID) async throws {
        try await services.mcpOAuth.reject(requestID: requestID, issuer: oauthIssuer)
        await refreshState()
    }

    func revokeClient(id: UUID) async throws {
        try await services.mcpAuthorization.revokeClient(id: id)
        await refreshState()
    }

    func startIfEnabled() async {
        guard isEnabled else { return }
        await start()
    }

    func setEnabled(_ enabled: Bool) async {
        isEnabled = enabled
        defaults.set(enabled, forKey: PreferenceKey.mcpEnabled)
        wantsRunning = enabled
        if !enabled { needsShutdown = true }
        await reconcileLifecycle()
    }

    func setPort(_ newPort: Int) async {
        guard (1024...65535).contains(newPort), newPort != port else { return }
        port = newPort
        defaults.set(newPort, forKey: PreferenceKey.mcpPort)
        wantsRunning = isEnabled
        await reconcileLifecycle()
    }

    func start() async {
        wantsRunning = true
        await reconcileLifecycle()
    }

    func stop() async {
        wantsRunning = false
        needsShutdown = true
        await reconcileLifecycle()
    }

    private func reconcileLifecycle() async {
        if let lifecycleTask {
            await lifecycleTask.value
            return
        }
        let task = Task { @MainActor [self] in
            await applyDesiredLifecycle()
            lifecycleTask = nil
        }
        lifecycleTask = task
        await task.value
    }

    private func applyDesiredLifecycle() async {
        while true {
            if needsShutdown || (runningPort != nil && (!wantsRunning || runningPort != port)) {
                needsShutdown = false
                await shutDownServer()
                continue
            }
            guard wantsRunning, runningPort == nil else { return }
            let requestedPort = port
            do {
                try await server.start(port: requestedPort)
                runningPort = requestedPort
                isRunning = true
                error = nil
                AppLog.lifecycle.info("MCP server started on loopback")
            } catch {
                isRunning = false
                if wantsRunning, port == requestedPort, !needsShutdown {
                    self.error = PresentedError(error, title: "无法启动 MCP 服务")
                    AppLog.lifecycle.error("MCP server failed to start")
                    return
                }
            }
        }
    }

    private func shutDownServer() async {
        let issuer = "http://127.0.0.1:\(runningPort ?? port)"
        isRunning = false
        // Drain admitted requests before the final sweep so none can register afterward.
        await server.stop()
        runningPort = nil
        await services.mcpOAuth.rejectAllPending(issuer: issuer)
        await services.mcpProposals.rejectAllPending(reason: "MCP_SERVER_STOPPED")
        await refreshState()
        AppLog.lifecycle.info("MCP server stopped")
    }
}
