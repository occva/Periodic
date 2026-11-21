import Foundation

enum MCPToolName: String, CaseIterable, Codable, Sendable {
    case getCapabilities = "periodic_get_capabilities"
    case getOperation = "periodic_get_operation"
    case approveOperations = "periodic_approve_operations"
    case rejectOperations = "periodic_reject_operations"
    case searchSubscriptions = "periodic_search_subscriptions"
    case getSubscription = "periodic_get_subscription"
    case getUpcoming = "periodic_get_upcoming"
    case getOverview = "periodic_get_overview"
    case listPeriods = "periodic_list_periods"
    case getPeriod = "periodic_get_period"
    case listPayments = "periodic_list_payments"
    case getPayment = "periodic_get_payment"
    case listTemplates = "periodic_list_templates"
    case getTemplate = "periodic_get_template"
    case searchAppleIcons = "periodic_search_apple_icons"
    case listTemplateCategories = "periodic_list_template_categories"
    case listBuiltinCategoryAssignments = "periodic_list_builtin_category_assignments"
    case prepareCreateSubscription = "periodic_prepare_create_subscription"
    case prepareCreateSubscriptionFromTemplate = "periodic_prepare_create_subscription_from_template"
    case prepareUpdateSubscription = "periodic_prepare_update_subscription"
    case prepareSetManagementState = "periodic_prepare_set_management_state"
    case prepareRenewSubscription = "periodic_prepare_renew_subscription"
    case prepareDeleteSubscriptions = "periodic_prepare_delete_subscriptions"
    case prepareCreatePeriod = "periodic_prepare_create_period"
    case prepareUpdatePeriod = "periodic_prepare_update_period"
    case prepareDeletePeriod = "periodic_prepare_delete_period"
    case prepareCreatePayment = "periodic_prepare_create_payment"
    case prepareUpdatePayment = "periodic_prepare_update_payment"
    case prepareDeletePayment = "periodic_prepare_delete_payment"
    case prepareCreateTemplate = "periodic_prepare_create_template"
    case prepareUpdateTemplate = "periodic_prepare_update_template"
    case prepareDeleteTemplate = "periodic_prepare_delete_template"
    case prepareCreateTemplateCategory = "periodic_prepare_create_template_category"
    case prepareUpdateTemplateCategory = "periodic_prepare_update_template_category"
    case prepareDeleteTemplateCategory = "periodic_prepare_delete_template_category"
    case prepareAssignBuiltinTemplateCategory = "periodic_prepare_assign_builtin_template_category"
    case prepareResetBuiltinTemplateCategory = "periodic_prepare_reset_builtin_template_category"
}

struct MCPToolContract: Sendable {
    let name: MCPToolName
    let description: String
    let requiredPermissions: Set<MCPPermission>
    let requiresFullMode: Bool
    let isDestructive: Bool

    var isReadOnly: Bool { !requiresFullMode }

    func isAvailable(under policy: MCPAccessPolicy) -> Bool {
        guard !requiresFullMode || policy.effectiveMode == .full else { return false }
        return requiredPermissions.isSubset(of: policy.effectivePermissions)
    }
}

enum MCPToolContracts {
    static let all: [MCPToolContract] = MCPToolName.allCases.map(contract(for:))

    static func contract(for name: MCPToolName) -> MCPToolContract {
        let readDescription: String
        let permission: Set<MCPPermission>
        let requiresFull: Bool
        let destructive: Bool

        switch name {
        case .getCapabilities:
            (readDescription, permission, requiresFull, destructive) =
                ("Return Periodic MCP capabilities and the current client's effective access.", [], false, false)
        case .getOperation:
            (readDescription, permission, requiresFull, destructive) =
                ("Return the status and receipt of one operation owned by this client.", [], false, false)
        case .approveOperations:
            (readDescription, permission, requiresFull, destructive) =
                ("Approve an exact batch after the user explicitly confirms it in the current conversation.", [.operationsApprove], true, false)
        case .rejectOperations:
            (readDescription, permission, requiresFull, destructive) =
                ("Reject an exact batch after the user explicitly confirms it in the current conversation.", [.operationsApprove], true, false)
        case .searchSubscriptions:
            (readDescription, permission, requiresFull, destructive) =
                ("Search, filter, sort, and page subscriptions.", [.recordsRead], false, false)
        case .getSubscription:
            (readDescription, permission, requiresFull, destructive) =
                ("Return one subscription and authorized detail fields.", [.recordsRead], false, false)
        case .getUpcoming:
            (readDescription, permission, requiresFull, destructive) =
                ("Return subscriptions expiring within 7, 15, or 30 days.", [.recordsRead], false, false)
        case .getOverview:
            (readDescription, permission, requiresFull, destructive) =
                ("Return Periodic overview counts and per-currency forecasts.", [.recordsRead], false, false)
        case .listPeriods, .getPeriod:
            (readDescription, permission, requiresFull, destructive) =
                ("Read subscription period history.", [.recordsRead], false, false)
        case .listPayments, .getPayment:
            (readDescription, permission, requiresFull, destructive) =
                ("Read authorized subscription payment history.", [.paymentsRead], false, false)
        case .listTemplates, .getTemplate:
            (readDescription, permission, requiresFull, destructive) =
                ("Read built-in and user templates.", [.recordsRead], false, false)
        case .searchAppleIcons:
            (readDescription, permission, requiresFull, destructive) =
                ("Search controlled Apple artwork candidates and issue short-lived selection tokens.", [.appleIconsSearch], true, false)
        case .listTemplateCategories, .listBuiltinCategoryAssignments:
            (readDescription, permission, requiresFull, destructive) =
                ("Read template categories and built-in category overrides.", [.recordsRead], false, false)
        case .prepareCreatePayment, .prepareUpdatePayment:
            (readDescription, permission, requiresFull, destructive) =
                ("Prepare a payment mutation for native approval in Periodic.", [.paymentsPropose], true, false)
        case .prepareDeletePayment:
            (readDescription, permission, requiresFull, destructive) =
                ("Prepare payment deletion for native approval in Periodic.", [.paymentsPropose, .destructivePropose], true, true)
        case .prepareDeleteSubscriptions, .prepareDeletePeriod,
             .prepareDeleteTemplate, .prepareDeleteTemplateCategory,
             .prepareResetBuiltinTemplateCategory:
            (readDescription, permission, requiresFull, destructive) =
                ("Prepare a destructive Periodic mutation for native approval.", [.recordsPropose, .destructivePropose], true, true)
        default:
            (readDescription, permission, requiresFull, destructive) =
                ("Prepare a Periodic mutation for native approval in the app.", [.recordsPropose], true, false)
        }

        return MCPToolContract(
            name: name,
            description: readDescription,
            requiredPermissions: permission,
            requiresFullMode: requiresFull,
            isDestructive: destructive
        )
    }
}
