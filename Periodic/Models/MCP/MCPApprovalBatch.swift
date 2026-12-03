import Foundation

struct MCPBatchOperationResult: Encodable, Sendable {
    let operationID: UUID
    let status: MCPMutationOperationStatus
    let error: MCPErrorEnvelope?
}
