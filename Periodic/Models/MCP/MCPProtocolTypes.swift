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

    let jsonrpc: String
    let id: Identifier?
    let method: String
    let params: [String: MCPJSONValue]?

    var protocolVersion: String? {
        guard case .object(let metadata)? = params?["_meta"],
              case .string(let version)? = metadata["io.modelcontextprotocol/protocolVersion"] else {
            return nil
        }
        return version
    }

    var toolName: String? {
        guard case .string(let value)? = params?["name"] else { return nil }
        return value
    }

    var arguments: [String: MCPJSONValue] {
        guard case .object(let value)? = params?["arguments"] else { return [:] }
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
