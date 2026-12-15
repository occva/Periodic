import Foundation

struct MCPProtocolRequest: Decodable, Sendable {
    enum Identifier: Hashable, Codable, Sendable {
        case string(String)
        case integer(Int)

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(String.self) { self = .string(value) }
            else if let value = try? container.decode(Int.self) { self = .integer(value) }
            else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "JSON-RPC id must be a string or integer"
                )
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .string(let value): try container.encode(value)
            case .integer(let value): try container.encode(value)
            }
        }
    }
    struct InitializeParams: Sendable {
        struct ClientInfo: Sendable {
            let name: String
            let version: String
        }

        let protocolVersion: String
        let capabilities: [String: MCPJSONValue]
        let clientInfo: ClientInfo
    }

    let jsonrpc: String
    let id: Identifier?
    let method: String
    let params: [String: MCPJSONValue]?

    var protocolVersion: String? {
        if case .string(let version)? = params?["protocolVersion"] {
            return version
        }
        guard case .object(let metadata)? = params?["_meta"],
              case .string(let version)? = metadata["io.modelcontextprotocol/protocolVersion"] else {
            return nil
        }
        return version
    }

    var initializeParams: InitializeParams? {
        guard case .string(let protocolVersion)? = params?["protocolVersion"],
              case .object(let capabilities)? = params?["capabilities"],
              case .object(let clientInfo)? = params?["clientInfo"],
              case .string(let clientName)? = clientInfo["name"],
              case .string(let clientVersion)? = clientInfo["version"] else {
            return nil
        }
        return InitializeParams(
            protocolVersion: protocolVersion,
            capabilities: capabilities,
            clientInfo: InitializeParams.ClientInfo(name: clientName, version: clientVersion)
        )
    }

    var toolName: String? {
        guard case .string(let value)? = params?["name"] else { return nil }
        return value
    }

    var arguments: [String: MCPJSONValue]? {
        guard let arguments = params?["arguments"] else { return [:] }
        guard case .object(let value) = arguments else { return nil }
        return value
    }
}

struct MCPProtocolResponse: Sendable {
    let status: Int
    let body: Data?
    let headers: [String: String]

    init(status: Int, body: Data? = nil, headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.headers = headers
    }
}

struct MCPToolOutputEnvelope<Value: Encodable>: Encodable {
    let schemaVersion = 1
    let datasetID: String
    let datasetRevision: String
    let data: Value
}

struct MCPEmptyOutput: Encodable, Sendable {}
