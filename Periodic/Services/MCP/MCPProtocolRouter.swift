import Foundation

@MainActor
final class MCPProtocolRouter {
    nonisolated static let protocolVersion = "2026-07-28"
    nonisolated static let legacyProtocolVersion = "2025-06-18"

    nonisolated static func supportsProtocolVersion(_ value: String?) -> Bool {
        value == protocolVersion || value == legacyProtocolVersion
    }

    private let services: AppServices
    private let tools: MCPToolCallService
    private let encoder: JSONEncoder
    private let limiter = MCPRequestLimiter()

    init(services: AppServices) {
        self.services = services
        tools = MCPToolCallService(services: services)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
    }

    func route(
        _ request: MCPProtocolRequest,
        bearerToken: String
    ) async -> MCPProtocolResponse {
        guard request.jsonrpc == "2.0" else {
            return errorResponse(id: request.id, status: 400, code: -32600, message: "Invalid JSON-RPC request")
        }
        let context: MCPAccessContext
        do {
            context = try await services.mcpAuthorization.authenticate(bearerToken: bearerToken)
        } catch {
            return errorResponse(
                id: request.id,
                status: 401,
                code: 1001,
                message: "Authentication required",
                headers: ["WWW-Authenticate": "Bearer realm=\"Periodic\""]
            )
        }
        guard let identifier = request.id else {
            return MCPProtocolResponse(status: 202)
        }

        let isProposal = request.method == "tools/call"
            && (request.toolName?.hasPrefix("periodic_prepare_") == true)
        if let rejection = await limiter.acquire(
            credentialID: context.credential.id,
            isProposal: isProposal
        ) {
            return errorResponse(
                id: identifier,
                status: 429,
                code: 1003,
                message: "MCP request rate limit exceeded",
                data: .object([
                    "code": .string(MCPBusinessErrorCode.rateLimited.rawValue),
                    "retryAfterMilliseconds": .int(rejection.retryAfterMilliseconds)
                ]),
                headers: ["Retry-After": String(max(1, rejection.retryAfterMilliseconds / 1_000))]
            )
        }

        let response: MCPProtocolResponse
        switch request.method {
        case "initialize":
            response = successResponse(
                id: identifier,
                result: initializeResult(requestedVersion: request.protocolVersion)
            )
        case "server/discover":
            response = successResponse(id: identifier, result: discoverResult())
        case "tools/list":
            response = successResponse(id: identifier, result: toolsListResult(context: context))
        case "tools/call":
            response = await callTool(
                request,
                id: identifier,
                context: context,
                bearerToken: bearerToken
            )
        default:
            response = errorResponse(id: identifier, status: 404, code: -32601, message: "Method not found")
        }
        await limiter.release(credentialID: context.credential.id)
        return response
    }

    func unsupportedVersionResponse(
        id: MCPProtocolRequest.Identifier?,
        requested: String?
    ) -> MCPProtocolResponse {
        errorResponse(
            id: id,
            status: 400,
            code: -32022,
            message: "Unsupported protocol version",
            data: .object([
                "supported": .array([
                    .string(Self.protocolVersion),
                    .string(Self.legacyProtocolVersion)
                ]),
                "requested": requested.map(MCPJSONValue.string) ?? .null
            ])
        )
    }

    func headerMismatchResponse(
        id: MCPProtocolRequest.Identifier?,
        message: String
    ) -> MCPProtocolResponse {
        errorResponse(id: id, status: 400, code: -32020, message: message)
    }

    func protocolErrorResponse(
        id: MCPProtocolRequest.Identifier?,
        status: Int,
        code: Int,
        message: String
    ) -> MCPProtocolResponse {
        errorResponse(id: id, status: status, code: code, message: message)
    }

    private func callTool(
        _ request: MCPProtocolRequest,
        id: MCPProtocolRequest.Identifier,
        context: MCPAccessContext,
        bearerToken: String
    ) async -> MCPProtocolResponse {
        guard let rawName = request.toolName, let name = MCPToolName(rawValue: rawName) else {
            return errorResponse(id: id, status: 400, code: -32602, message: "Unknown tool name")
        }
        do {
            let output = try await tools.call(
                tool: name,
                arguments: request.arguments,
                context: context,
                bearerToken: bearerToken
            )
            return toolResponse(id: id, value: output, isError: false)
        } catch let error as MCPBusinessError {
            let value = MCPJSONValue.object([
                "error": .object([
                    "code": .string(error.code.rawValue),
                    "message": .string(error.message),
                    "retryAfterMilliseconds": error.retryAfterMilliseconds.map(MCPJSONValue.int) ?? .null
                ])
            ])
            return toolResponse(id: id, value: value, isError: true)
        } catch {
            let value = MCPJSONValue.object([
                "error": .object([
                    "code": .string(MCPBusinessErrorCode.internalError.rawValue),
                    "message": .string("Periodic 无法完成此工具调用。")
                ])
            ])
            return toolResponse(id: id, value: value, isError: true)
        }
    }

    private func initializeResult(requestedVersion: String?) -> MCPJSONValue {
        let negotiatedVersion = requestedVersion == Self.protocolVersion
            ? Self.protocolVersion
            : Self.legacyProtocolVersion
        return .object([
            "protocolVersion": .string(negotiatedVersion),
            "capabilities": .object([
                "tools": .object(["listChanged": .bool(false)])
            ]),
            "serverInfo": .object([
                "name": .string("Periodic"),
                "version": .string(AppReleaseInfo.current.version)
            ]),
            "instructions": .string(
                "Periodic exposes local subscription queries and user-confirmed CRUD proposals."
            )
        ])
    }

    private func discoverResult() -> MCPJSONValue {
        .object([
            "resultType": .string("complete"),
            "supportedVersions": .array([
                .string(Self.protocolVersion),
                .string(Self.legacyProtocolVersion)
            ]),
            "capabilities": .object(["tools": .object([:])]),
            "instructions": .string("Periodic exposes local subscription queries and user-confirmed CRUD proposals."),
            "ttlMs": .int(300_000),
            "cacheScope": .string("private"),
            "_meta": serverMetadata
        ])
    }

    private func toolsListResult(context: MCPAccessContext) -> MCPJSONValue {
        let values = MCPToolCatalog.tools(for: context.policy).map { descriptor in
            MCPJSONValue.object([
                "name": .string(descriptor.name),
                "title": .string(descriptor.title),
                "description": .string(descriptor.description),
                "inputSchema": descriptor.inputSchema,
                "annotations": .object([
                    "title": .string(descriptor.title),
                    "readOnlyHint": .bool(descriptor.readOnlyHint),
                    "destructiveHint": .bool(descriptor.destructiveHint),
                    "idempotentHint": .bool(descriptor.idempotentHint),
                    "openWorldHint": .bool(descriptor.openWorldHint)
                ])
            ])
        }
        return .object([
            "resultType": .string("complete"),
            "tools": .array(values),
            "ttlMs": .int(0),
            "cacheScope": .string("private"),
            "_meta": serverMetadata
        ])
    }

    private func toolResponse(
        id: MCPProtocolRequest.Identifier,
        value: MCPJSONValue,
        isError: Bool
    ) -> MCPProtocolResponse {
        let text: String
        if let data = try? encoder.encode(value) {
            text = String(decoding: data, as: UTF8.self)
        } else {
            text = "{}"
        }
        return successResponse(
            id: id,
            result: .object([
                "resultType": .string("complete"),
                "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
                "structuredContent": value,
                "isError": .bool(isError),
                "_meta": serverMetadata
            ])
        )
    }

    private func successResponse(
        id: MCPProtocolRequest.Identifier,
        result: MCPJSONValue
    ) -> MCPProtocolResponse {
        response(
            status: 200,
            value: .object([
                "jsonrpc": .string("2.0"),
                "id": jsonValue(id),
                "result": result
            ])
        )
    }

    private func errorResponse(
        id: MCPProtocolRequest.Identifier?,
        status: Int,
        code: Int,
        message: String,
        data: MCPJSONValue? = nil,
        headers: [String: String] = [:]
    ) -> MCPProtocolResponse {
        var error: [String: MCPJSONValue] = [
            "code": .int(code),
            "message": .string(message)
        ]
        if let data { error["data"] = data }
        return response(
            status: status,
            value: .object([
                "jsonrpc": .string("2.0"),
                "id": id.map(jsonValue) ?? .null,
                "error": .object(error)
            ]),
            headers: headers
        )
    }

    private func response(
        status: Int,
        value: MCPJSONValue,
        headers: [String: String] = [:]
    ) -> MCPProtocolResponse {
        guard let data = try? encoder.encode(value) else {
            return MCPProtocolResponse(status: 500)
        }
        guard data.count <= 1_048_576 else {
            let fallback = MCPJSONValue.object([
                "jsonrpc": .string("2.0"),
                "id": .null,
                "error": .object([
                    "code": .int(1002),
                    "message": .string("MCP response exceeds the 1 MiB limit"),
                    "data": .object([
                        "code": .string(MCPBusinessErrorCode.requestTooLarge.rawValue)
                    ])
                ])
            ])
            return MCPProtocolResponse(
                status: 413,
                body: try? encoder.encode(fallback)
            )
        }
        return MCPProtocolResponse(status: status, body: data, headers: headers)
    }

    private func jsonValue(_ id: MCPProtocolRequest.Identifier) -> MCPJSONValue {
        switch id {
        case .string(let value): .string(value)
        case .integer(let value): .int(value)
        }
    }

    private var serverMetadata: MCPJSONValue {
        .object([
            "io.modelcontextprotocol/serverInfo": .object([
                "name": .string("Periodic"),
                "version": .string(AppReleaseInfo.current.version)
            ])
        ])
    }
}
