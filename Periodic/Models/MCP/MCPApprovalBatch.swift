import Foundation

struct MCPApprovalBatchInput: Decodable, Sendable {
    let operationIDs: [UUID]
    let userConfirmation: String
}

struct MCPRejectionBatchInput: Decodable, Sendable {
    let operationIDs: [UUID]
    let userConfirmation: String
    let reason: String?
}

struct MCPBatchOperationResult: Encodable, Sendable {
    let operationID: UUID
    let status: MCPMutationOperationStatus
    let error: MCPErrorEnvelope?
}

struct MCPBatchDecisionOutput: Encodable, Sendable {
    let results: [MCPBatchOperationResult]
}

enum MCPApprovalDecisionSource: String, Codable, Sendable {
    case native
    case agentConfirmed
}
