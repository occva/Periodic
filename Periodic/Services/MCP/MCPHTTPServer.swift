@preconcurrency import Network
import Foundation

actor MCPHTTPServer {
    enum ServerError: LocalizedError {
        case invalidPort
        case listenerFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidPort: "MCP 监听端口无效。"
            case .listenerFailed(let message): "MCP 监听失败：\(message)"
            }
        }
    }

    private struct HTTPRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private static let maximumBodySize = 1_048_576
    private static let maximumHeaderSize = 32_768
    private static let maximumConnections = 32
    private static let ioTimeout: Duration = .seconds(15)

    private let router: MCPProtocolRouter
    private let oauthHandler: MCPOAuthHTTPHandler
    private let networkQueue = DispatchQueue(label: "Periodic.MCP.HTTP")
    private var listener: NWListener?
    private var listenerID: UUID?
    private var listenerStates: AsyncStream<NWListener.State>.Continuation?
    private var shutdownTask: Task<Void, Never>?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var requestTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var configuredPort: Int?

    @MainActor
    init(services: AppServices) {
        router = MCPProtocolRouter(services: services)
        oauthHandler = MCPOAuthHTTPHandler(service: services.mcpOAuth)
    }

    func start(port: Int) async throws {
        if let shutdownTask { await shutdownTask.value }
        guard listener == nil else { return }
        guard let endpointPort = NWEndpoint.Port(rawValue: UInt16(exactly: port) ?? 0), port >= 1024 else {
            throw ServerError.invalidPort
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: endpointPort
        )
        let listener = try NWListener(using: parameters)
        let listenerID = UUID()
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(connection, listenerID: listenerID) }
        }
        self.listener = listener
        self.listenerID = listenerID
        configuredPort = port

        let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
        listenerStates = continuation
        listener.stateUpdateHandler = { state in continuation.yield(state) }
        continuation.onTermination = { _ in listener.stateUpdateHandler = nil }
        defer {
            continuation.finish()
            if self.listener === listener { listenerStates = nil }
        }
        listener.start(queue: networkQueue)
        for await state in states {
            guard self.listener === listener else { throw CancellationError() }
            switch state {
            case .ready:
                return
            case .failed(let error):
                self.listener = nil
                self.listenerID = nil
                configuredPort = nil
                listener.cancel()
                throw ServerError.listenerFailed(error.localizedDescription)
            case .cancelled:
                self.listener = nil
                self.listenerID = nil
                configuredPort = nil
                throw CancellationError()
            default:
                continue
            }
        }
        throw CancellationError()
    }

    func stop() async {
        // Invalidate admission before any await, including queued accepts from this listener.
        listenerID = nil
        listener?.newConnectionHandler = nil
        listenerStates?.finish()
        listenerStates = nil
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
        configuredPort = nil
        let tasks = Array(requestTasks.values)
        for task in tasks { task.cancel() }
        requestTasks.removeAll()
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        let previousShutdown = shutdownTask
        let shutdown = Task {
            if let previousShutdown { await previousShutdown.value }
            for task in tasks { await task.value }
        }
        shutdownTask = shutdown
        await shutdown.value
    }

    private func accept(_ connection: NWConnection, listenerID: UUID) {
        guard self.listenerID == listenerID, connections.count < Self.maximumConnections else {
            connection.cancel()
            return
        }
        let identifier = ObjectIdentifier(connection)
        connections[identifier] = connection
        connection.start(queue: networkQueue)
        let task = Task { [weak self] in
            guard let self else { return }
            let response: MCPProtocolResponse
            do {
                let request = try await readRequest(from: connection)
                try Task.checkCancellation()
                response = await process(request)
            } catch let error as HTTPReadError {
                response = await readErrorResponse(error)
            } catch is CancellationError {
                connection.cancel()
                await removeConnection(identifier)
                return
            } catch {
                response = await router.protocolErrorResponse(
                    id: nil,
                    status: 400,
                    code: -32700,
                    message: "Invalid HTTP request"
                )
            }
            guard !Task.isCancelled else {
                connection.cancel()
                await removeConnection(identifier)
                return
            }
            await send(response, on: connection)
            await removeConnection(identifier)
        }
        requestTasks[identifier] = task
    }

    private func removeConnection(_ identifier: ObjectIdentifier) {
        connections.removeValue(forKey: identifier)
        requestTasks.removeValue(forKey: identifier)
    }

    private enum HTTPReadError: Error {
        case headersTooLarge
        case bodyTooLarge
        case malformed
    }

    private func readRequest(from connection: NWConnection) async throws -> HTTPRequest {
        let deadline = scheduleIOTimeout(for: connection)
        defer { deadline.cancel() }
        var buffer = Data()
        var headerEnd: Range<Data.Index>?
        while headerEnd == nil {
            let (data, complete) = try await receive(from: connection)
            buffer.append(data)
            if buffer.count > Self.maximumHeaderSize + Self.maximumBodySize {
                throw HTTPReadError.bodyTooLarge
            }
            headerEnd = buffer.range(of: Data("\r\n\r\n".utf8))
            if headerEnd == nil, buffer.count > Self.maximumHeaderSize {
                throw HTTPReadError.headersTooLarge
            }
            if complete, headerEnd == nil { throw HTTPReadError.malformed }
        }
        if let headerEnd, headerEnd.lowerBound > Self.maximumHeaderSize {
            throw HTTPReadError.headersTooLarge
        }
        guard let headerEnd,
              let headerText = String(data: buffer[..<headerEnd.lowerBound], encoding: .utf8) else {
            throw HTTPReadError.malformed
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { throw HTTPReadError.malformed }
        let components = requestLine.split(separator: " ")
        guard components.count == 3, components[2].hasPrefix("HTTP/1.") else {
            throw HTTPReadError.malformed
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let separator = line.firstIndex(of: ":") else { throw HTTPReadError.malformed }
            let name = line[..<separator].lowercased()
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        guard headers["transfer-encoding"] == nil else {
            throw HTTPReadError.malformed
        }
        let method = String(components[0])
        let contentLength: Int
        if let contentLengthText = headers["content-length"] {
            guard let parsed = Int(contentLengthText), parsed >= 0 else {
                throw HTTPReadError.malformed
            }
            contentLength = parsed
        } else if method == "GET" {
            contentLength = 0
        } else {
            throw HTTPReadError.malformed
        }
        guard contentLength <= Self.maximumBodySize else { throw HTTPReadError.bodyTooLarge }
        let bodyStart = headerEnd.upperBound
        var body = Data(buffer[bodyStart...])
        while body.count < contentLength {
            let (data, complete) = try await receive(from: connection)
            body.append(data)
            if body.count > Self.maximumBodySize { throw HTTPReadError.bodyTooLarge }
            if complete, body.count < contentLength { throw HTTPReadError.malformed }
        }
        guard body.count == contentLength else { throw HTTPReadError.malformed }
        return HTTPRequest(
            method: method,
            path: String(components[1]),
            headers: headers,
            body: body
        )
    }

    private func scheduleIOTimeout(for connection: NWConnection) -> Task<Void, Never> {
        Task {
            do {
                try await Task.sleep(for: Self.ioTimeout)
                connection.cancel()
            } catch {
                // I/O completed and cancelled its deadline.
            }
        }
    }

    private func receive(from connection: NWConnection) async throws -> (Data, Bool) {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
                data, _, complete, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: (data ?? Data(), complete)) }
            }
        }
    }

    private func process(_ http: HTTPRequest) async -> MCPProtocolResponse {
        guard !Task.isCancelled, listener != nil else {
            return MCPProtocolResponse(status: 503)
        }
        guard let port = configuredPort,
              let host = http.headers["host"]?.lowercased(),
              host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else {
            return MCPProtocolResponse(status: 403)
        }
        let origin = "http://127.0.0.1:\(port)"
        if oauthHandler.handles(path: http.path) {
            guard isAllowedOAuthOrigin(http.headers["origin"], port: port) else {
                return MCPProtocolResponse(status: 403)
            }
            return await oauthHandler.response(
                method: http.method,
                path: http.path,
                headers: http.headers,
                body: http.body,
                origin: origin
            )
        }
        guard http.path == "/mcp" else {
            return MCPProtocolResponse(status: 404)
        }
        guard http.method == "POST" else {
            return MCPProtocolResponse(status: 405, headers: ["Allow": "POST"])
        }
        guard http.headers["origin"] == nil else {
            return MCPProtocolResponse(status: 403)
        }
        guard let bearerToken = bearerToken(from: http.headers["authorization"]) else {
            return unauthorizedResponse(origin: origin)
        }
        guard http.headers["content-type"]?.lowercased().hasPrefix("application/json") == true else {
            return MCPProtocolResponse(status: 415)
        }
        guard let accept = http.headers["accept"]?.lowercased(),
              accept.contains("application/json"), accept.contains("text/event-stream") else {
            return MCPProtocolResponse(status: 406)
        }

        let request: MCPProtocolRequest
        do {
            request = try JSONDecoder().decode(MCPProtocolRequest.self, from: http.body)
        } catch {
            return await router.protocolErrorResponse(
                id: nil,
                status: 400,
                code: -32700,
                message: "Parse error"
            )
        }
        guard let headerVersion = http.headers["mcp-protocol-version"],
              let bodyVersion = request.protocolVersion,
              headerVersion == bodyVersion else {
            return await router.headerMismatchResponse(
                id: request.id,
                message: "MCP-Protocol-Version header is missing or does not match request metadata"
            )
        }
        guard bodyVersion == MCPProtocolRouter.protocolVersion else {
            return await router.unsupportedVersionResponse(id: request.id, requested: bodyVersion)
        }
        guard http.headers["mcp-method"] == request.method else {
            return await router.headerMismatchResponse(
                id: request.id,
                message: "Mcp-Method header is missing or does not match the request method"
            )
        }
        guard requestHasClientCapabilities(request) else {
            return await router.protocolErrorResponse(
                id: request.id,
                status: 400,
                code: -32602,
                message: "Request metadata must include client capabilities"
            )
        }
        if request.method == "tools/call" {
            guard let bodyName = request.toolName,
                  let headerName = decodeHeaderValue(http.headers["mcp-name"]),
                  headerName == bodyName else {
                return await router.headerMismatchResponse(
                    id: request.id,
                    message: "Mcp-Name header is missing or does not match the tool name"
                )
            }
        }
        let response = await router.route(
            request,
            bearerToken: bearerToken
        )
        guard response.status == 401 else { return response }
        var headers = response.headers
        headers["WWW-Authenticate"] = bearerChallenge(origin: origin)
        return MCPProtocolResponse(status: response.status, body: response.body, headers: headers)
    }

    private func isAllowedOAuthOrigin(_ value: String?, port: Int) -> Bool {
        guard let value else { return true }
        return value == "http://127.0.0.1:\(port)"
            || value == "http://localhost:\(port)"
    }

    private func bearerToken(from authorization: String?) -> String? {
        guard let authorization else { return nil }
        let parts = authorization.split(separator: " ", maxSplits: 1)
        guard parts.count == 2,
              String(parts[0]).caseInsensitiveCompare("Bearer") == .orderedSame,
              !parts[1].isEmpty else {
            return nil
        }
        return String(parts[1])
    }

    private func unauthorizedResponse(origin: String) -> MCPProtocolResponse {
        MCPProtocolResponse(
            status: 401,
            headers: ["WWW-Authenticate": bearerChallenge(origin: origin)]
        )
    }

    private func bearerChallenge(origin: String) -> String {
        #"Bearer resource_metadata="\#(origin)/.well-known/oauth-protected-resource/mcp""#
    }

    private func requestHasClientCapabilities(_ request: MCPProtocolRequest) -> Bool {
        guard case .object(let metadata)? = request.params?["_meta"],
              case .object? = metadata["io.modelcontextprotocol/clientCapabilities"] else {
            return false
        }
        return true
    }

    private func decodeHeaderValue(_ value: String?) -> String? {
        guard let value else { return nil }
        let prefix = "=?base64?"
        let suffix = "?="
        guard value.hasPrefix(prefix), value.hasSuffix(suffix) else { return value }
        let encoded = value.dropFirst(prefix.count).dropLast(suffix.count)
        guard let data = Data(base64Encoded: String(encoded)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func readErrorResponse(_ error: HTTPReadError) async -> MCPProtocolResponse {
        switch error {
        case .bodyTooLarge:
            return await router.protocolErrorResponse(
                id: nil,
                status: 413,
                code: 1002,
                message: MCPBusinessErrorCode.requestTooLarge.rawValue
            )
        case .headersTooLarge, .malformed:
            return await router.protocolErrorResponse(
                id: nil,
                status: 400,
                code: -32600,
                message: "Invalid HTTP request"
            )
        }
    }

    private func send(_ response: MCPProtocolResponse, on connection: NWConnection) async {
        let deadline = scheduleIOTimeout(for: connection)
        defer { deadline.cancel() }
        let body = response.body ?? Data()
        var headers = response.headers
        headers["Content-Length"] = String(body.count)
        headers["Connection"] = "close"
        headers["Cache-Control"] = "no-store"
        if !body.isEmpty,
           !headers.keys.contains(where: { $0.caseInsensitiveCompare("Content-Type") == .orderedSame }) {
            headers["Content-Type"] = "application/json; charset=utf-8"
        }
        let reason = Self.reasonPhrase(for: response.status)
        var text = "HTTP/1.1 \(response.status) \(reason)\r\n"
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            text += "\(key): \(value)\r\n"
        }
        text += "\r\n"
        var data = Data(text.utf8)
        data.append(body)
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { _ in
                connection.cancel()
                continuation.resume()
            })
        }
    }

    private static func reasonPhrase(for status: Int) -> String {
        switch status {
        case 200: "OK"
        case 201: "Created"
        case 202: "Accepted"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 406: "Not Acceptable"
        case 413: "Content Too Large"
        case 415: "Unsupported Media Type"
        case 429: "Too Many Requests"
        case 500: "Internal Server Error"
        case 503: "Service Unavailable"
        default: "Internal Server Error"
        }
    }
}
