import Foundation

enum MCPBusinessErrorCode: String, Codable, Sendable {
    case authenticationRequired = "AUTHENTICATION_REQUIRED"
    case clientDisabled = "CLIENT_DISABLED"
    case toolNotAllowed = "TOOL_NOT_ALLOWED"
    case accessModeReadOnly = "ACCESS_MODE_READ_ONLY"
    case accessModeDowngraded = "ACCESS_MODE_DOWNGRADED"
    case sensitiveScopeDenied = "SENSITIVE_SCOPE_DENIED"
    case storeUnavailable = "STORE_UNAVAILABLE"
    case maintenanceLocked = "MAINTENANCE_LOCKED"
    case entityNotFound = "ENTITY_NOT_FOUND"
    case invalidStoredRecord = "INVALID_STORED_RECORD"
    case revisionConflict = "REVISION_CONFLICT"
    case datasetChanged = "DATASET_CHANGED"
    case invalidFieldValue = "INVALID_FIELD_VALUE"
    case invalidDate = "INVALID_DATE"
    case renewalNotDue = "RENEWAL_NOT_DUE"
    case invalidMoney = "INVALID_MONEY"
    case relationshipInvalid = "RELATIONSHIP_INVALID"
    case possibleDuplicate = "POSSIBLE_DUPLICATE"
    case cursorInvalid = "CURSOR_INVALID"
    case cursorStale = "CURSOR_STALE"
    case operationNotFound = "OPERATION_NOT_FOUND"
    case operationExpired = "OPERATION_EXPIRED"
    case operationRejected = "OPERATION_REJECTED"
    case confirmationUnavailable = "CONFIRMATION_UNAVAILABLE"
    case idempotencyKeyReused = "IDEMPOTENCY_KEY_REUSED"
    case rateLimited = "RATE_LIMITED"
    case requestTooLarge = "REQUEST_TOO_LARGE"
    case internalError = "INTERNAL_ERROR"
}

struct MCPBusinessError: LocalizedError, Sendable {
    let code: MCPBusinessErrorCode
    let message: String
    let retryAfterMilliseconds: Int?

    init(
        _ code: MCPBusinessErrorCode,
        message: String,
        retryAfterMilliseconds: Int? = nil
    ) {
        self.code = code
        self.message = message
        self.retryAfterMilliseconds = retryAfterMilliseconds
    }

    var errorDescription: String? { message }
}

struct MCPErrorEnvelope: Codable, Sendable {
    let code: MCPBusinessErrorCode
    let message: String
    let retryAfterMilliseconds: Int?
}
