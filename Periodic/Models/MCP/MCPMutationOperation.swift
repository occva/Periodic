import Foundation

enum MCPMutationOperationStatus: String, Codable, CaseIterable, Sendable {
    case preparing
    case awaitingUserConfirmation
    case executing
    case committed
    case rejected
    case failed
    case expired
    case conflicted

    var isTerminal: Bool {
        switch self {
        case .committed, .rejected, .failed, .expired, .conflicted: true
        case .preparing, .awaitingUserConfirmation, .executing: false
        }
    }
}

struct MCPPreviewDetail: Codable, Equatable, Sendable, ExpressibleByStringInterpolation {
    let text: String
    let requiredPermissions: Set<MCPPermission>

    init(_ text: String, requiring permissions: Set<MCPPermission> = []) {
        self.text = text
        requiredPermissions = permissions
    }

    init(stringLiteral value: String) {
        self.init(value)
    }
}

struct MCPMutationOperation: Codable, Identifiable, Sendable {
    let id: UUID
    let clientID: UUID
    let clientName: String
    let toolName: MCPToolName
    let idempotencyKey: UUID
    let summary: String
    let beforePreview: [MCPPreviewDetail]
    let afterPreview: [MCPPreviewDetail]
    let impactDetails: [String]
    let warnings: [String]
    let status: MCPMutationOperationStatus
    let createdAt: Date
    let expiresAt: Date
    let decidedAt: Date?
    let decisionSource: MCPApprovalDecisionSource?
    let confirmationDigest: String?
    let rejectionReason: String?
    let resultData: Data?
    let errorCode: MCPBusinessErrorCode?
    let errorMessage: String?

    var beforeDetails: [String] { beforePreview.map(\.text) }
    var afterDetails: [String] { afterPreview.map(\.text) }
    var changeDetails: [String] { afterDetails + impactDetails + warnings }
}

struct MCPOperationReceipt: Codable, Sendable {
    let operationID: UUID
    let status: MCPMutationOperationStatus
    let summary: String
    let changeDetails: [String]
    let beforeDetails: [String]
    let afterDetails: [String]
    let impactDetails: [String]
    let warnings: [String]
    let expiresAt: Date
    let decisionSource: MCPApprovalDecisionSource?
    let confirmationDigest: String?
    let result: MCPJSONValue?
    let error: MCPErrorEnvelope?
}
